import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:sentinel_app/data/air_quality.dart';
import 'package:sentinel_app/data/db.dart';
import 'package:sentinel_app/data/models.dart';
import 'package:sentinel_app/data/reading_repository.dart';

/// 월간 리포트 집계. 안전관리 보고에 쓰이는 숫자라 규칙이 어긋나면 안 된다.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late SentinelDb db;
  late ReadingRepository repository;

  setUp(() async {
    db = await SentinelDb.open(path: inMemoryDatabasePath);
    repository = ReadingRepository(db);
  });

  tearDown(() async => db.close());

  const device = 'SL-A3F92C';
  final month = DateTime(2026, 6);

  /// [hourly] 는 (날, 시, pm10) 목록. 그 시간대를 1분 간격 60건으로 채운다.
  /// 시간 버킷의 평균과 최대가 모두 pm10 이 되도록 같은 값을 넣는다.
  Future<void> seed(List<(int, int, int)> hourly) async {
    var seq = 0;
    final readings = <Reading>[];
    for (final (day, hour, pm10) in hourly) {
      for (var m = 0; m < 60; m++) {
        readings.add(
          Reading(
            deviceId: device,
            seq: seq++,
            ts: DateTime(2026, 6, day, hour, m).toUtc(),
            pm25: pm10 ~/ 3,
            pm10: pm10,
          ),
        );
      }
    }
    await db.upsertDevice(const DeviceInfo(deviceId: device));
    await db.insertReadings(readings);
  }

  test('시간 버킷을 날짜별로 묶는다', () async {
    await seed([
      (1, 9, 40), (1, 10, 80),
      (2, 9, 100),
    ]);

    final report = await repository.loadMonthly(device, month: month);

    expect(report.days.length, 2);
    expect(report.days.first.day, DateTime(2026, 6, 1));
    expect(report.days.first.maxPm10, 80);
    expect(report.days.first.avgPm10, 60); // (40 + 80) / 2
    expect(report.days.last.maxPm10, 100);
  });

  test('일 최고가 기준을 넘은 날만 초과일로 센다', () async {
    await seed([
      (1, 9, 149), // 아슬하게 미달
      (2, 9, 150), // 기준값은 포함
      (3, 9, 300),
    ]);

    final report = await repository.loadMonthly(device, month: month);

    expect(report.exceedDays, 2);
    expect(report.maxPm10, 300);
  });

  test('시간 평균이 기준을 넘은 시간 수를 따로 센다', () async {
    await seed([
      (1, 9, 200), (1, 10, 200), (1, 11, 40),
      (2, 9, 200),
    ]);

    final report = await repository.loadMonthly(device, month: month);

    expect(report.exceedHours, 3);
    // 초과 '일'과 초과 '시간'은 기준이 달라 값이 같지 않다.
    expect(report.exceedDays, 2);
  });

  test('한 시간만 넘으면 발령이 아니다', () async {
    // 법령: 시간당 평균이 2시간 이상 지속돼야 발령.
    await seed([(1, 9, 200), (1, 10, 40), (1, 11, 200)]);

    final report = await repository.loadMonthly(device, month: month);

    expect(report.alerts, isEmpty);
    expect(report.alertLevel, AirAlertLevel.none);
    expect(report.exceedHours, 2, reason: '초과 시간은 그래도 2시간이다');
  });

  test('2시간 이상 지속되면 발령 이력에 들어간다', () async {
    await seed([(1, 9, 200), (1, 10, 260), (1, 11, 40)]);

    final report = await repository.loadMonthly(device, month: month);

    expect(report.alerts.length, 1);
    expect(report.alerts.single.peakPm10, 260);
    expect(report.alerts.single.duration, const Duration(hours: 2));
    expect(report.alertLevel, AirAlertLevel.watch);
  });

  test('시간이 끊기면 지속이 깨진 것으로 본다', () async {
    // 9시·11시만 초과. 10시가 비었으므로 연속 2시간이 아니다.
    await seed([(1, 9, 200), (1, 11, 200)]);

    final report = await repository.loadMonthly(device, month: month);

    expect(report.alerts, isEmpty);
  });

  test('경보 기준(300)을 2시간 지속하면 경보로 올라간다', () async {
    await seed([(1, 9, 320), (1, 10, 340)]);

    final report = await repository.loadMonthly(device, month: month);

    expect(report.alertLevel, AirAlertLevel.alert);
  });

  test('다른 달 데이터는 섞이지 않는다', () async {
    await seed([(1, 9, 100)]);
    await db.insertReadings([
      Reading(
        deviceId: device,
        seq: 99999,
        ts: DateTime(2026, 7, 1, 9).toUtc(),
        pm25: 200,
        pm10: 600,
      ),
    ]);

    final report = await repository.loadMonthly(device, month: month);

    expect(report.days.length, 1);
    expect(report.maxPm10, 100);
  });

  test('데이터가 없으면 빈 리포트를 돌려준다', () async {
    final report = await repository.loadMonthly(device, month: month);

    expect(report.isEmpty, isTrue);
    expect(report.exceedDays, 0);
    expect(report.alerts, isEmpty);
    expect(report.avgPm10, 0);
  });
}
