import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:sentinel_app/data/db.dart';
import 'package:sentinel_app/data/models.dart';
import 'package:sentinel_app/data/packet.dart';
import 'package:sentinel_app/data/reading_repository.dart';
import 'package:sentinel_app/services/ble_service.dart';
import 'package:sentinel_app/services/sync_controller.dart';

/// 거치형 기기 경로. 같은 SNTL 프레임인데 레코드가 18바이트로 늘어나고
/// 그 뒤에 인원·체류시간이 붙는다.
class _FakeBle implements BleService {
  _FakeBle(this.frame);

  final Uint8List frame;

  @override
  Future<Uint8List> download({
    required int sinceSeq,
    String? bleId,
    void Function(BleTransferProgress progress)? onProgress,
    Duration scanTimeout = const Duration(seconds: 15),
    Duration transferTimeout = const Duration(seconds: 60),
  }) async => frame;

  @override
  noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  final base = DateTime.utc(2026, 8, 5, 4);

  Reading recordAt(int seq, {int? people, int? dwell}) => Reading(
    deviceId: 'SL-GATE1',
    seq: seq,
    ts: base.add(Duration(minutes: seq)),
    pm25: 24,
    pm10: 61,
    people: people,
    dwellMinutes: dwell,
  );

  group('프레임', () {
    test('24바이트 v3 레코드면 인원·체류가 실려 온다', () {
      final frame = SentinelPacket.encode(
        'SL-GATE1',
        [recordAt(0, people: 7, dwell: 46), recordAt(1, people: 3, dwell: 22)],
        stationary: true,
      );

      // 헤더의 version·recordSize 가 펌웨어(src/frame.h)와 맞아야 한다.
      // 18바이트 형식은 실제 펌웨어가 낸 적이 없는 추정 스펙이었고 v3 로 대체됐다.
      expect(frame[4], 3);
      expect(frame[5], 24);
      expect(frame.length, 16 + 2 * 24 + 2);

      final packet = SentinelPacket.parse(frame, now: base);
      expect(packet.stationary, isTrue);
      expect(packet.readings.map((r) => r.people), [7, 3]);
      expect(packet.readings.map((r) => r.dwellMinutes), [46, 22]);
      // 공기질은 그대로 읽혀야 한다 — 오프셋이 밀리면 여기서 걸린다.
      expect(packet.readings.first.pm10, 61);
    });

    test('14바이트 레코드는 재실 정보가 없다', () {
      final packet = SentinelPacket.parse(
        SentinelPacket.encode('SL-A3F9', [recordAt(0)]),
        now: base,
      );

      expect(packet.stationary, isFalse);
      expect(packet.readings.first.people, isNull);
      expect(packet.readings.first.hasOccupancy, isFalse);
    });

    test('모르는 레코드 크기는 프레임으로 안 본다', () {
      final frame = SentinelPacket.encode('SL-A3F9', [recordAt(0)]);
      frame[5] = 15; // 14 도 18 도 아니다

      expect(SentinelPacket.expectedLength(frame), isNull);
      expect(
        () => SentinelPacket.parse(frame, now: base),
        throwsA(isA<PacketException>()),
      );
    });
  });

  group('저장·조회', () {
    late SentinelDb db;
    setUp(() async => db = await SentinelDb.open(path: inMemoryDatabasePath));
    tearDown(() async => db.close());

    test('거치형 프레임을 받으면 기기가 거치형으로 표시된다', () async {
      final controller = SyncController(
        db: db,
        ble: _FakeBle(
          SentinelPacket.encode(
            'SL-GATE1',
            [recordAt(0, people: 5, dwell: 40)],
            stationary: true,
          ),
        ),
      );
      await controller.connect(bleId: 'AA:BB:CC', advertisedName: 'SL-GATE1');

      expect(controller.phase, SyncPhase.done);
      expect((await db.device('SL-GATE1'))!.stationary, isTrue);
    });

    test('웨어러블로 잡혀 있던 기기도 거치형으로 바뀐다', () async {
      // 처음엔 재실 정보 없이 붙었다가 나중에 레이더가 붙는 경우.
      // 여기서 갱신 안 하면 아래 거치형 구역에 영영 안 뜬다.
      await db.upsertDevice(const DeviceInfo(deviceId: 'SL-GATE1'));

      await SyncController(
        db: db,
        ble: _FakeBle(
          SentinelPacket.encode(
            'SL-GATE1',
            [recordAt(0, people: 5, dwell: 40)],
            stationary: true,
          ),
        ),
      ).connect(bleId: 'AA:BB:CC', advertisedName: 'SL-GATE1');

      expect((await db.device('SL-GATE1'))!.stationary, isTrue);
    });

    test('계측 본문은 거치형보다 웨어러블을 먼저 고른다', () async {
      // 거치형을 더 최근에 동기화해도 화면 위쪽 주인공은 웨어러블이다.
      await db.upsertDevice(
        DeviceInfo(
          deviceId: 'SL-WEAR1',
          lastSyncAt: DateTime.utc(2026, 8, 1),
        ),
      );
      await db.upsertDevice(
        DeviceInfo(
          deviceId: 'SL-GATE1',
          stationary: true,
          lastSyncAt: DateTime.utc(2026, 8, 5),
        ),
      );

      expect((await db.latestDevice())!.deviceId, 'SL-WEAR1');
      expect((await db.latestStationaryDevice())!.deviceId, 'SL-GATE1');
    });

    test('거치형이 없으면 아래 구역은 그리지 않는다', () async {
      await db.upsertDevice(const DeviceInfo(deviceId: 'SL-WEAR1'));

      expect(await db.latestStationaryDevice(), isNull);
      expect(await ReadingRepository(db).loadStationary(), isNull);
    });

    group('데모 거치형', () {
      test('거치형이 없으면 한 대 넣는다', () async {
        final repository = ReadingRepository(db);
        await repository.seedStationaryDemoIfNone();

        final snapshot = await repository.loadStationary();
        expect(snapshot, isNotNull);
        expect(snapshot!.device.stationary, isTrue);
        expect(snapshot.device.siteName, contains('(데모)'));
        expect(snapshot.peakPeople, greaterThan(0));
        expect(snapshot.dwell, greaterThan(Duration.zero));
      });

      test('서버로 안 올라간다', () async {
        // 전에 데모 값이 그대로 MongoDB 로 새어 나간 적이 있다.
        await ReadingRepository(db).seedStationaryDemoIfNone();

        expect(await db.pendingCount(), 0);
        expect(await db.pendingUploads(), isEmpty);
      });

      test('진짜 거치형이 있으면 넣지 않는다', () async {
        await db.upsertDevice(
          const DeviceInfo(deviceId: 'SL-GATE1', stationary: true),
        );
        await ReadingRepository(db).seedStationaryDemoIfNone();

        expect(await db.device('SL-DEMO1'), isNull);
      });

      test('두 번 켜도 한 대만 남는다', () async {
        final repository = ReadingRepository(db);
        await repository.seedStationaryDemoIfNone();
        await repository.seedStationaryDemoIfNone();

        final devices = await db.devices();
        expect(devices.where((d) => d.stationary), hasLength(1));
      });

      test('위쪽 본문은 계속 웨어러블이 맡는다', () async {
        await db.upsertDevice(const DeviceInfo(deviceId: 'SL-WEAR1'));
        await ReadingRepository(db).seedStationaryDemoIfNone();

        expect((await db.latestDevice())!.deviceId, 'SL-WEAR1');
      });

      test('진짜 거치형이 나중에 붙으면 데모를 밀어낸다', () async {
        await ReadingRepository(db).seedStationaryDemoIfNone();
        await db.upsertDevice(
          DeviceInfo(
            deviceId: 'SL-GATE1',
            stationary: true,
            lastSyncAt: DateTime.now().toUtc(),
          ),
        );

        expect((await db.latestStationaryDevice())!.deviceId, 'SL-GATE1');
      });
    });

    test('오늘 최대 인원은 지금 인원과 따로 센다', () async {
      final today = DateTime.now();
      final morning = DateTime(today.year, today.month, today.day, 8);

      await db.upsertDevice(
        const DeviceInfo(
          deviceId: 'SL-GATE1',
          siteName: '3공구 자재반입구',
          stationary: true,
        ),
      );
      await db.insertReadings([
        Reading(
          deviceId: 'SL-GATE1',
          seq: 0,
          ts: morning.toUtc(),
          pm25: 20,
          pm10: 55,
          people: 9,
          dwellMinutes: 50,
        ),
        Reading(
          deviceId: 'SL-GATE1',
          seq: 1,
          ts: morning.add(const Duration(hours: 2)).toUtc(),
          pm25: 22,
          pm10: 160,
          people: 2,
          dwellMinutes: 26,
        ),
      ]);

      final snapshot = await ReadingRepository(db).loadStationary();

      expect(snapshot, isNotNull);
      expect(snapshot!.people, 2, reason: '지금은 2명');
      expect(snapshot.peakPeople, 9, reason: '오늘 한때는 9명이었다');
      expect(snapshot.dwell, const Duration(minutes: 26));
      expect(snapshot.maxPm10, 160);
      expect(snapshot.device.siteName, '3공구 자재반입구');
      expect(snapshot.buckets, hasLength(2));
    });
  });
}
