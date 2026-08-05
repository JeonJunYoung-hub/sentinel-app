import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../config.dart';
import '../data/api_client.dart';
import '../data/db.dart';
import '../data/models.dart';
import '../data/packet.dart';
import 'ble_service.dart';
import 'nfc_service.dart';
import 'uploader.dart';

enum SyncPhase {
  /// 대기 — 시작 전.
  idle,

  /// 주변 노드를 훑는 중 (블루투스 진입점).
  scanning,

  /// NFC 세션이 열려 태그를 기다리는 중.
  ///
  /// ⚠ NFC 는 유료 Apple Developer 계정이 있어야 켜진다. 지금은
  ///   [startBle] 로 들어오므로 이 단계를 지나지 않는다.
  waitingTag,

  /// 태그를 읽고 노드에 접속하는 중.
  connecting,

  /// 바이너리 프레임 수신 중.
  downloading,

  /// 파싱 후 SQLite 저장 중.
  saving,

  /// 서버(MongoDB)로 올리는 중. 실패해도 저장은 이미 끝나 있다.
  uploading,
  done,
  failed,
}

/// NFC 태깅 → BLE 다운로드 → 파싱 → SQLite 저장을 한 줄로 엮는다.
///
/// 태그가 프레임을 통째로 담고 있으면 BLE 단계는 건너뛴다.
class SyncController extends ChangeNotifier {
  SyncController({
    required SentinelDb db,
    NfcService? nfc,
    BleService? ble,
    Uploader? uploader,
  }) : _db = db,
       _uploader = uploader,
       _nfc = nfc ?? NfcService(),
       _ble = ble ?? BleService();

  final SentinelDb _db;
  final NfcService _nfc;
  final BleService _ble;

  /// null 이면 서버 업로드를 건너뛴다 (SQLite 만 쓰는 구성).
  final Uploader? _uploader;

  BleService get ble => _ble;
  NfcService get nfc => _nfc;

  SyncPhase _phase = SyncPhase.idle;
  SyncPhase get phase => _phase;

  BleTransferProgress? _progress;
  BleTransferProgress? get progress => _progress;

  String? _deviceId;
  String? get deviceId => _deviceId;

  InsertResult? _result;
  InsertResult? get result => _result;

  String? _error;
  String? get error => _error;

  bool get isBusy =>
      _phase != SyncPhase.idle &&
      _phase != SyncPhase.done &&
      _phase != SyncPhase.failed;

  void _set(SyncPhase phase, {String? error}) {
    _phase = phase;
    _error = error;
    notifyListeners();
  }

  /// 주변 노드를 훑는다. 사용자가 목록에서 고르면 [connect] 로 넘긴다.
  ///
  /// NFC 대신 쓰는 진입점 — iOS 무료 계정으로는 NFC entitlement 를
  /// 프로비저닝할 수 없어 블루투스로만 붙는다.
  Future<List<ScanResult>> scan() async {
    if (isBusy) return const [];
    _reset();
    _set(SyncPhase.scanning);
    try {
      final found = await _ble.findNodes();
      _set(SyncPhase.idle);
      return found;
    } catch (e) {
      _set(SyncPhase.failed, error: '$e');
      return const [];
    }
  }

  /// 고른 노드에 붙어 프레임을 받고 저장한다.
  ///
  /// [bleId] 는 [ScanResult.device.remoteId] 문자열.
  /// [advertisedName] 이 노드의 기기 ID 면 이어받기 시작점을 정확히 잡는다.
  /// 몰라도 동작한다 — 저장이 멱등이라 처음부터 다시 받아도 중복이 안 생긴다.
  Future<void> connect({required String bleId, String? advertisedName}) async {
    if (isBusy) return;
    _reset();
    _cancelled = false;
    _set(SyncPhase.connecting);

    try {
      // 광고 이름을 기기 ID 로 본다. 틀렸으면 sinceSeq 가 0 이 될 뿐이다.
      final key = advertisedName?.isNotEmpty == true ? advertisedName! : bleId;
      _deviceId = advertisedName;
      final sinceSeq = await _db.lastSeq(key);

      final bytes = await _ble.download(
        sinceSeq: sinceSeq,
        bleId: bleId,
        onProgress: _onProgress,
      );
      if (_cancelled) return;
      await _ingest(bytes);
    } catch (e) {
      // 사용자가 취소한 것을 실패로 표시하지 않는다.
      if (_cancelled) {
        _set(SyncPhase.idle);
      } else {
        _set(SyncPhase.failed, error: '$e');
      }
    }
  }

  bool _cancelled = false;

  /// 접속·수신 중에 사용자가 그만두는 경우. 실수로 눌렀을 때 빠져나갈 길이
  /// 없으면 타임아웃(최대 60초)까지 갇힌다.
  ///
  /// 이미 저장 단계(saving)로 넘어갔으면 되돌리지 않는다 — 받은 데이터를
  /// 버릴 이유가 없고, 저장은 어차피 금방 끝난다.
  Future<void> cancelTransfer() async {
    if (_phase != SyncPhase.connecting &&
        _phase != SyncPhase.downloading &&
        _phase != SyncPhase.scanning) {
      return;
    }
    _cancelled = true;
    await _ble.abort();
    _set(SyncPhase.idle);
  }

  void _reset() {
    _progress = null;
    _result = null;
    _deviceId = null;
    _uploadOutcome = null;
  }

  void _onProgress(BleTransferProgress p) {
    _progress = p;
    if (_phase != SyncPhase.downloading) _phase = SyncPhase.downloading;
    notifyListeners();
  }

  /// NFC 세션을 열고 태그를 기다린다.
  ///
  /// ⚠ 유료 Apple Developer 계정 + entitlement 가 있어야 동작한다.
  ///   지금 빌드는 [scan]/[connect] 로 들어온다.
  Future<void> start() async {
    if (isBusy) return;
    _reset();
    _set(SyncPhase.waitingTag);

    await _nfc.startSession(
      onResult: (scan) async {
        try {
          await _handle(scan);
        } catch (e) {
          _set(SyncPhase.failed, error: '$e');
        }
      },
      onError: (e) {
        // 사용자가 iOS 팝업을 닫은 경우까지 실패로 표시하지는 않는다.
        if (_phase == SyncPhase.waitingTag) {
          _set(SyncPhase.idle);
        } else {
          _set(SyncPhase.failed, error: '$e');
        }
      },
    );
  }

  Future<void> cancel() async {
    await _nfc.stopSession();
    _set(SyncPhase.idle);
  }

  Future<void> _handle(NfcScanResult scan) async {
    await _ingest(switch (scan) {
      // 태그 자체에 프레임이 들어 있던 경우 — BLE 없이 바로 저장.
      NfcFrameResult(bytes: final b) => b,
      NfcHandshakeResult(handshake: final h) => await _downloadOverBle(h),
    });
  }

  /// 받은 프레임을 검증·저장하고 서버로 올린다. NFC/블루투스 공통 꼬리.
  Future<void> _ingest(Uint8List bytes) async {
    _set(SyncPhase.saving);
    final packet = SentinelPacket.parse(bytes);
    _deviceId = packet.deviceId;

    // 프레임이 재실 정보를 실었으면 거치형이다. 기기가 이미 등록돼 있어도
    // 그 표시만은 갱신한다 — 안 그러면 처음 한 번 웨어러블로 잡힌 기기가
    // 계속 웨어러블로 남아 아래 거치형 구역에 영영 안 뜬다.
    final existing = await _db.device(packet.deviceId);
    if (existing == null || existing.stationary != packet.stationary) {
      await _db.upsertDevice(
        (existing ?? DeviceInfo(deviceId: packet.deviceId)).copyWith(
          stationary: packet.stationary,
        ),
      );
    }
    _result = await _db.insertReadings(packet.readings);
    await _db.touchLastSync(packet.deviceId, DateTime.now().toUtc());

    await _upload(packet.deviceId);
    _set(SyncPhase.done);
  }

  /// 서버로 밀어 올린다. 실패해도 SQLite 에는 이미 저장돼 있으므로
  /// 동기화 자체는 성공으로 본다 — 다음 기회에 다시 올린다.
  Future<void> _upload(String deviceId) async {
    final uploader = _uploader;
    if (uploader == null) return;

    _set(SyncPhase.uploading);
    try {
      await uploader.registerIfNeeded(
        await _db.device(deviceId) ?? DeviceInfo(deviceId: deviceId),
        siteId: AppConfig.defaultSiteId,
      );
    } on ApiException catch (e) {
      debugPrint('기기 등록 보류: $e');
    }
    _uploadOutcome = await uploader.flush();
  }

  UploadOutcome? _uploadOutcome;

  /// 마지막 업로드 결과. null 이면 서버를 쓰지 않는 구성이다.
  UploadOutcome? get uploadOutcome => _uploadOutcome;

  Future<Uint8List> _downloadOverBle(NodeHandshake handshake) async {
    _deviceId = handshake.deviceId;
    _set(SyncPhase.connecting);

    await _db.upsertDevice(
      DeviceInfo(
        deviceId: handshake.deviceId,
        siteName: handshake.siteName,
        bleId: handshake.bleId,
      ),
    );

    final sinceSeq = await _db.lastSeq(handshake.deviceId);
    return _ble.download(
      sinceSeq: sinceSeq,
      bleId: handshake.bleId,
      onProgress: _onProgress,
    );
  }

  @override
  void dispose() {
    _nfc.stopSession();
    super.dispose();
  }
}
