import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/packet.dart';

/// 노드의 GATT 정의.
///
/// ⚠ 펌웨어 확정 전 임시 UUID. 실제 값이 나오면 여기만 고치면 된다.
class NodeGatt {
  static final service = Guid('6e400001-b5a3-f393-e0a9-e50e24dcca9e');

  /// 앱 → 노드. 다운로드 명령을 쓴다.
  static final control = Guid('6e400002-b5a3-f393-e0a9-e50e24dcca9e');

  /// 노드 → 앱. 프레임을 조각내어 notify 로 흘려 보낸다.
  static final data = Guid('6e400003-b5a3-f393-e0a9-e50e24dcca9e');

  /// 명령 0x01: `seq >= firstSeq` 인 레코드를 모두 보내라 (uint32 LE).
  ///
  /// **'초과'가 아니라 '이상'이다.** [lastSeq] 는 앱이 이미 가진 마지막 번호라
  /// 그 다음 번호를 실어 보낸다. 저장된 게 없으면 -1 이 들어와 0 이 되고,
  /// 그래야 seq 0 번 레코드가 유실되지 않는다.
  static Uint8List dumpSince(int lastSeq) {
    final firstSeq = lastSeq < 0 ? 0 : lastSeq + 1;
    final cmd = Uint8List(5);
    cmd[0] = 0x01;
    ByteData.sublistView(cmd).setUint32(1, firstSeq, Endian.little);
    return cmd;
  }
}

class BleTransferProgress {
  const BleTransferProgress({required this.received, required this.expected});

  final int received;

  /// 헤더를 받기 전에는 총 길이를 알 수 없어 null.
  final int? expected;

  double? get fraction =>
      (expected == null || expected == 0) ? null : received / expected!;
}

class BleService {
  /// dart:io 를 쓰지 않는다 — 나중에 웹 빌드를 켜도 컴파일이 깨지지 않도록.
  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  // 런타임 권한(BLUETOOTH_SCAN/CONNECT, 구형은 위치)은 flutter_blue_plus 가
  // startScan 시점에 직접 요청한다. 따로 permission_handler 를 두지 않는다.

  Stream<BluetoothAdapterState> get adapterState =>
      FlutterBluePlus.adapterState;

  Future<bool> get isSupported => FlutterBluePlus.isSupported;

  /// 앱이 블루투스를 직접 켤 수 있는가.
  ///
  /// 안드로이드만 가능하다. iOS·macOS 는 Apple 이 막아 놔서 어떤 API 로도
  /// 라디오를 켤 수 없고, 설정을 열어 주는 것까지가 전부다.
  static bool get canTurnOn => _isAndroid;

  /// 안드로이드에서만 앱이 직접 켤 수 있다.
  Future<void> turnOn() async {
    if (_isAndroid) await FlutterBluePlus.turnOn();
  }

  /// 블루투스를 켤 수 있는 설정 화면을 연다.
  ///
  /// macOS 는 시스템 설정의 블루투스 창이 바로 열린다.
  /// iOS 는 블루투스 설정으로 바로 보내는 공개 URL 이 없어서
  /// (`App-Prefs:` 는 비공개 API 라 심사에서 걸린다) 앱 설정 화면을 연다 —
  /// 거기서 이 앱의 블루투스 권한을 켤 수 있다.
  Future<bool> openBluetoothSettings() async {
    final uri = switch (defaultTargetPlatform) {
      TargetPlatform.macOS => Uri.parse(
        'x-apple.systempreferences:com.apple.Bluetooth-Settings.extension',
      ),
      TargetPlatform.iOS => Uri.parse('app-settings:'),
      _ => null,
    };
    if (uri == null) return false;
    return launchUrl(uri);
  }

  /// 광고에 센티널 서비스가 실려 있으면 우리 노드다.
  static bool isNode(ScanResult result) =>
      result.advertisementData.serviceUuids.contains(NodeGatt.service);

  /// 주변 BLE 기기를 훑는다. NFC 태깅 대신 쓰는 진입점이라
  /// 사용자가 목록에서 직접 고른다.
  ///
  /// 서비스 UUID 로 거르지 **않는다.** 거르면 노드 펌웨어가 광고를 정확히
  /// 맞추기 전까지 목록이 늘 비어서, 스캔이 도는지 안 도는지조차 알 수 없다.
  /// 대신 [isNode] 로 표시만 하고 판단은 사용자에게 맡긴다.
  /// 신호 센 것부터 위로 올린다 — 손에 든 노드가 보통 제일 세다.
  Future<List<ScanResult>> findNodes({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    // 이미 붙어 있는 기기는 광고를 하지 않아 스캔에 안 잡힌다.
    final connected = await FlutterBluePlus.systemDevices([NodeGatt.service]);

    await FlutterBluePlus.startScan(timeout: timeout);
    await FlutterBluePlus.isScanning.where((scanning) => !scanning).first;

    final results = [...FlutterBluePlus.lastScanResults]
      ..sort((a, b) => b.rssi.compareTo(a.rssi));
    final seen = results.map((r) => r.device.remoteId).toSet();

    return [
      // 연결돼 있던 기기는 ScanResult 가 없으므로 껍데기를 만들어 맨 위에 붙인다.
      for (final device in connected)
        if (!seen.contains(device.remoteId))
          ScanResult(
            device: device,
            advertisementData: AdvertisementData(
              advName: device.platformName,
              txPowerLevel: null,
              appearance: null,
              connectable: true,
              manufacturerData: const {},
              serviceData: const {},
              serviceUuids: [NodeGatt.service],
            ),
            rssi: 0,
            timeStamp: DateTime.now(),
          ),
      ...results,
    ];
  }

  /// 진행 중인 스캔·접속을 끊는다. 사용자가 취소를 누르면 불린다.
  ///
  /// 스캔을 멈추고 붙어 있던 기기를 끊으면 [download] 안의 대기가 예외로
  /// 풀린다 — 그래야 타임아웃(최대 60초)까지 안 기다린다.
  Future<void> abort() async {
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {
      // 스캔 중이 아니었으면 무시한다.
    }
    for (final device in FlutterBluePlus.connectedDevices) {
      try {
        await device.disconnect();
      } catch (_) {
        // 이미 끊겼으면 무시한다.
      }
    }
  }

  /// 노드에 붙어 프레임 한 벌을 받아 온다.
  ///
  /// [bleId] 는 NFC 핸드셰이크에서 받은 광고 이름 또는 remoteId.
  /// 없으면 서비스 UUID 만으로 찾는다.
  Future<Uint8List> download({
    required int sinceSeq,
    String? bleId,
    void Function(BleTransferProgress progress)? onProgress,
    Duration scanTimeout = const Duration(seconds: 15),
    Duration transferTimeout = const Duration(seconds: 60),
  }) async {
    final device = await _find(bleId: bleId, timeout: scanTimeout);
    // ⚠ flutter_blue_plus 2.x 는 라이선스 종류를 명시해야 한다.
    // 설계 검토 단계라 nonprofit 으로 두었으나, 상용 납품 시점에는
    // 유료 커머셜 라이선스 구매 또는 다른 BLE 패키지로 교체가 필요하다.
    await device.connect(
      license: License.nonprofit,
      timeout: const Duration(seconds: 15),
    );
    try {
      if (_isAndroid) {
        await device.requestMtu(247);
      }
      final services = await device.discoverServices();
      final service = services.firstWhere(
        (s) => s.uuid == NodeGatt.service,
        orElse: () => throw const BleException('노드 서비스를 찾지 못했습니다'),
      );
      final control = _characteristic(service, NodeGatt.control, '제어');
      final data = _characteristic(service, NodeGatt.data, '데이터');

      final buffer = BytesBuilder(copy: false);
      final done = Completer<Uint8List>();
      int? expected;

      final sub = data.onValueReceived.listen(
        (chunk) {
          if (done.isCompleted) return;
          buffer.add(chunk);
          expected ??= SentinelPacket.expectedLength(buffer.toBytes());
          onProgress?.call(
            BleTransferProgress(received: buffer.length, expected: expected),
          );
          if (expected != null && buffer.length >= expected!) {
            done.complete(buffer.toBytes());
          }
        },
        onError: (Object e) {
          if (!done.isCompleted) done.completeError(e);
        },
      );

      try {
        await data.setNotifyValue(true);
        await control.write(NodeGatt.dumpSince(sinceSeq), withoutResponse: false);
        return await done.future.timeout(
          transferTimeout,
          onTimeout: () => throw BleException(
            '전송이 끊겼습니다 (${buffer.length}/${expected ?? '?'} 바이트)',
          ),
        );
      } finally {
        await sub.cancel();
      }
    } finally {
      await device.disconnect();
    }
  }

  BluetoothCharacteristic _characteristic(
    BluetoothService service,
    Guid uuid,
    String label,
  ) => service.characteristics.firstWhere(
    (c) => c.uuid == uuid,
    orElse: () => throw BleException('$label 캐릭터리스틱이 없습니다'),
  );

  Future<BluetoothDevice> _find({
    String? bleId,
    required Duration timeout,
  }) async {
    // 이미 붙어 있는 기기가 있으면 스캔을 건너뛴다.
    final connected = await FlutterBluePlus.systemDevices([NodeGatt.service]);
    final already = connected.where(_matcher(bleId));
    if (already.isNotEmpty) return already.first;

    final found = Completer<BluetoothDevice>();
    final sub = FlutterBluePlus.onScanResults.listen((results) {
      if (found.isCompleted) return;
      for (final r in results) {
        if (_matcher(bleId)(r.device) ||
            (bleId != null && r.advertisementData.advName == bleId)) {
          found.complete(r.device);
          return;
        }
      }
    });

    try {
      // 고른 기기를 지목해 찾을 때는 서비스로 거르지 않는다 — 사용자가
      // 목록에서 아무 기기나 고를 수 있고, 서비스가 없으면 접속한 뒤
      // '노드 서비스를 찾지 못했습니다' 로 알려주는 편이 낫다.
      await FlutterBluePlus.startScan(
        withServices: bleId == null ? [NodeGatt.service] : const [],
        timeout: timeout,
      );
      return await found.future.timeout(
        timeout + const Duration(seconds: 2),
        onTimeout: () => throw const BleException(
          '노드를 찾지 못했습니다. 기기 전원과 거리를 확인하세요',
        ),
      );
    } finally {
      await sub.cancel();
      await FlutterBluePlus.stopScan();
    }
  }

  bool Function(BluetoothDevice) _matcher(String? bleId) => (device) =>
      bleId == null ||
      device.remoteId.str == bleId ||
      device.platformName == bleId;
}

class BleException implements Exception {
  const BleException(this.message);
  final String message;
  @override
  String toString() => message;
}
