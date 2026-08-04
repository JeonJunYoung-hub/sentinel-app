import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:sentinel_app/data/db.dart';
import 'package:sentinel_app/data/models.dart';
import 'package:sentinel_app/data/packet.dart';
import 'package:sentinel_app/services/ble_service.dart';
import 'package:sentinel_app/services/sync_controller.dart';

/// NFC 없이 블루투스로만 들어오는 경로. iOS 무료 계정에서는 이게 유일한
/// 진입점이라 여기가 깨지면 앱이 데이터를 아예 못 받는다.
class _FakeBle implements BleService {
  _FakeBle(this.frame);

  final Uint8List frame;
  int? sawSinceSeq;
  String? sawBleId;

  @override
  Future<Uint8List> download({
    required int sinceSeq,
    String? bleId,
    void Function(BleTransferProgress progress)? onProgress,
    Duration scanTimeout = const Duration(seconds: 15),
    Duration transferTimeout = const Duration(seconds: 60),
  }) async {
    sawSinceSeq = sinceSeq;
    sawBleId = bleId;
    onProgress?.call(
      BleTransferProgress(received: frame.length, expected: frame.length),
    );
    return frame;
  }

  @override
  noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} 은 이 테스트에서 안 쓴다');
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late SentinelDb db;

  setUp(() async => db = await SentinelDb.open(path: inMemoryDatabasePath));
  tearDown(() async => db.close());

  final base = DateTime.utc(2026, 8, 3, 4);

  Uint8List frameOf(List<int> seqs) => SentinelPacket.encode(
    'SL-A3F9',
    [
      for (final seq in seqs)
        Reading(
          deviceId: 'SL-A3F9',
          seq: seq,
          ts: base.add(Duration(minutes: seq)),
          pm25: 26,
          pm10: 68,
        ),
    ],
  );

  test('노드를 고르면 받아서 저장까지 끝난다', () async {
    final ble = _FakeBle(frameOf([0, 1, 2]));
    final controller = SyncController(db: db, ble: ble);

    await controller.connect(bleId: 'AA:BB:CC', advertisedName: 'SL-A3F9');

    expect(controller.phase, SyncPhase.done);
    expect(controller.result!.inserted, 3);
    // 프레임 안의 기기 ID 가 정본이다 — 광고 이름이 아니라.
    expect(controller.deviceId, 'SL-A3F9');
    expect(ble.sawBleId, 'AA:BB:CC');
    expect(await db.lastSeq('SL-A3F9'), 2);
  });

  test('이어받기 시작점을 저장된 마지막 seq 로 잡는다', () async {
    final first = SyncController(db: db, ble: _FakeBle(frameOf([0, 1, 2])));
    await first.connect(bleId: 'AA:BB:CC', advertisedName: 'SL-A3F9');

    final ble = _FakeBle(frameOf([3, 4]));
    await SyncController(
      db: db,
      ble: ble,
    ).connect(bleId: 'AA:BB:CC', advertisedName: 'SL-A3F9');

    expect(ble.sawSinceSeq, 2, reason: '이미 받은 2번까지는 다시 안 받는다');
    expect(await db.lastSeq('SL-A3F9'), 4);
  });

  test('광고 이름을 몰라도 동작한다 — 저장이 멱등이라 처음부터 다시 받는다', () async {
    final ble = _FakeBle(frameOf([0, 1]));
    final controller = SyncController(db: db, ble: ble);

    await controller.connect(bleId: 'AA:BB:CC');

    expect(ble.sawSinceSeq, -1, reason: '기록이 없으면 lastSeq 는 -1');
    expect(controller.phase, SyncPhase.done);
    expect(controller.result!.inserted, 2);
  });

  test('같은 프레임을 다시 받아도 중복이 안 쌓인다', () async {
    await SyncController(
      db: db,
      ble: _FakeBle(frameOf([0, 1])),
    ).connect(bleId: 'AA:BB:CC', advertisedName: 'SL-A3F9');

    final again = SyncController(db: db, ble: _FakeBle(frameOf([0, 1])));
    await again.connect(bleId: 'AA:BB:CC', advertisedName: 'SL-A3F9');

    expect(again.result!.inserted, 0);
    expect(again.result!.duplicated, 2);
  });

  test('CRC 가 깨진 프레임은 저장하지 않고 실패로 끝난다', () async {
    final broken = frameOf([0, 1]);
    broken[20] ^= 0xFF; // 레코드 본문만 뒤집는다 — CRC 는 그대로

    final controller = SyncController(db: db, ble: _FakeBle(broken));
    await controller.connect(bleId: 'AA:BB:CC', advertisedName: 'SL-A3F9');

    expect(controller.phase, SyncPhase.failed);
    expect(controller.error, contains('CRC'));
    expect(await db.lastSeq('SL-A3F9'), -1, reason: '한 건도 들어가면 안 된다');
  });

  test('새로 붙인 노드를 계측 화면이 따라간다', () async {
    // 알파벳 순으로 고르면 SL-A3F92C 가 SLBC0001 을 이겨서, 방금 받아온
    // 데이터를 두고 옛날 기기를 계속 보여주게 된다. 실제로 그랬던 버그다.
    await db.upsertDevice(
      DeviceInfo(
        deviceId: 'SL-A3F92C',
        lastSyncAt: DateTime.utc(2026, 8, 1),
      ),
    );
    await db.upsertDevice(
      DeviceInfo(
        deviceId: 'SLBC0001',
        lastSyncAt: DateTime.utc(2026, 8, 4),
      ),
    );

    expect((await db.latestDevice())!.deviceId, 'SLBC0001');
  });

  test('한 번도 동기화 안 한 기기는 뒤로 밀린다', () async {
    await db.upsertDevice(const DeviceInfo(deviceId: 'AAA-NEVER'));
    await db.upsertDevice(
      DeviceInfo(deviceId: 'ZZZ-SYNCED', lastSyncAt: DateTime.utc(2026, 8, 1)),
    );

    expect((await db.latestDevice())!.deviceId, 'ZZZ-SYNCED');
  });

  test('기기가 없으면 null 이다', () async {
    expect(await db.latestDevice(), isNull);
  });

  test('기기를 지우면 그 측정값도 같이 사라진다', () async {
    await SyncController(
      db: db,
      ble: _FakeBle(frameOf([0, 1, 2])),
    ).connect(bleId: 'AA:BB:CC', advertisedName: 'SL-A3F9');
    await db.upsertDevice(
      DeviceInfo(deviceId: 'KEEP-ME', lastSyncAt: DateTime.utc(2026, 8, 1)),
    );

    expect(await db.deleteDevice('SL-A3F9'), 3, reason: '측정 3건이 지워진다');

    expect(await db.lastSeq('SL-A3F9'), -1);
    expect(
      (await db.devices()).map((d) => d.deviceId),
      ['KEEP-ME'],
      reason: '다른 기기는 건드리면 안 된다',
    );
  });

  _commandTests();

  test('연결이 끊기면 실패로 끝나고 앱은 살아 있다', () async {
    final controller = SyncController(db: db, ble: _ThrowingBle());
    await controller.connect(bleId: 'AA:BB:CC');

    expect(controller.phase, SyncPhase.failed);
    expect(controller.error, contains('노드를 찾지 못했습니다'));
  });
}

class _ThrowingBle implements BleService {
  @override
  Future<Uint8List> download({
    required int sinceSeq,
    String? bleId,
    void Function(BleTransferProgress progress)? onProgress,
    Duration scanTimeout = const Duration(seconds: 15),
    Duration transferTimeout = const Duration(seconds: 60),
  }) async => throw const BleException('노드를 찾지 못했습니다');

  @override
  noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

// ── 다운로드 명령 인코딩 ────────────────────────────────────
// 펌웨어와 맞춰야 하는 바이트라 여기서 못 박는다.
// 의미: "seq >= firstSeq 인 레코드를 전부 보내라" (초과가 아니라 이상)
void _commandTests() {
  int firstSeqOf(Uint8List cmd) =>
      ByteData.sublistView(cmd).getUint32(1, Endian.little);

  test('저장된 게 없으면 0번부터 달라고 한다', () {
    final cmd = NodeGatt.dumpSince(-1);

    expect(cmd.length, 5);
    expect(cmd[0], 0x01);
    expect(firstSeqOf(cmd), 0, reason: 'seq 0 레코드가 유실되면 안 된다');
  });

  test('마지막으로 받은 다음 번호를 요구한다', () {
    expect(firstSeqOf(NodeGatt.dumpSince(2)), 3);
    expect(firstSeqOf(NodeGatt.dumpSince(0)), 1);
    expect(firstSeqOf(NodeGatt.dumpSince(719)), 720);
  });
}
