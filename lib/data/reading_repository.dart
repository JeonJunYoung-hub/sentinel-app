import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'air_quality.dart';
import 'api_client.dart';
import 'db.dart';
import 'models.dart';

/// 화면에 그려진 데이터가 어디서 왔는지.
enum DashboardSource {
  /// 서버(MongoDB) 집계 결과.
  remote('클라우드'),

  /// 서버에 못 붙어 기기에 저장된 값으로 그림.
  local('오프라인');

  const DashboardSource(this.label);
  final String label;
}

/// 노드 측정 주기.
///
/// ⚠ exceed_minutes 를 '초과 레코드 수 × 측정 주기' 로 환산하므로
/// 펌웨어 측정 주기가 바뀌면 이 값을 함께 고쳐야 한다.
const samplePeriod = Duration(minutes: 1);

class HourBucket {
  const HourBucket({
    required this.hour,
    required this.avgPm25,
    required this.maxPm25,
    required this.avgPm10,
    required this.maxPm10,
  });

  /// 버킷 시작 시각 (로컬).
  final DateTime hour;
  final double avgPm25;
  final int maxPm25;
  final double avgPm10;
  final int maxPm10;
}

/// 하루치를 한 점으로 묶은 값. 월간 리포트 차트·표가 이걸 쓴다.
class DayBucket {
  const DayBucket({
    required this.day,
    required this.avgPm25,
    required this.maxPm25,
    required this.avgPm10,
    required this.maxPm10,
  });

  /// 로컬 시간대 기준 그 날 00:00.
  final DateTime day;
  final double avgPm25;
  final int maxPm25;
  final double avgPm10;
  final int maxPm10;

  bool get exceeded => maxPm10 >= AirKorea.pm10Watch;
}

/// 월간 리포트 한 장.
class MonthlyReport {
  const MonthlyReport({
    required this.month,
    required this.days,
    required this.exceedDays,
    required this.exceedHours,
    required this.alerts,
    required this.alertLevel,
    this.source = DashboardSource.local,
  });

  /// 대상 월의 1일 00:00 (로컬).
  final DateTime month;
  final List<DayBucket> days;

  /// 일 최고 PM10 이 주의보 기준(150)을 넘은 날 수.
  final int exceedDays;

  /// 시간당 평균 PM10 이 기준을 넘은 시간 수.
  /// 발령 판정과 같은 기준(법령상 시간당 평균)이라 일 단위 초과와 값이 다르다.
  final int exceedHours;

  final List<AlertEvent> alerts;

  /// 이 달에 도달한 가장 높은 발령 단계.
  final AirAlertLevel alertLevel;

  final DashboardSource source;

  bool get isEmpty => days.isEmpty;

  int get maxPm10 =>
      days.fold(0, (a, d) => d.maxPm10 > a ? d.maxPm10 : a);

  double get avgPm10 => days.isEmpty
      ? 0
      : days.map((d) => d.avgPm10).reduce((a, b) => a + b) / days.length;

  double get avgPm25 => days.isEmpty
      ? 0
      : days.map((d) => d.avgPm25).reduce((a, b) => a + b) / days.length;
}

class AlertEvent {
  const AlertEvent({
    required this.peakAt,
    required this.peakPm10,
    required this.duration,
  });

  final DateTime peakAt;
  final int peakPm10;
  final Duration duration;
}

class DashboardData {
  const DashboardData({
    required this.device,
    required this.latest,
    required this.todayMaxPm10,
    required this.exceedDuration,
    required this.buckets,
    required this.alerts,
    required this.alertLevel,
    this.source = DashboardSource.local,
  });

  final DashboardSource source;

  final DeviceInfo device;
  final Reading? latest;
  final int todayMaxPm10;

  /// 오늘 PM10 이 주의보 기준(150) 이상이었던 누적 시간.
  final Duration exceedDuration;
  final List<HourBucket> buckets;
  final List<AlertEvent> alerts;

  /// 시간당 평균 기준으로 판정한 발령 단계 (대기환경보전법).
  final AirAlertLevel alertLevel;

  bool get isEmpty => latest == null;

  /// 현재 값의 에어코리아 예보등급. PM2.5/PM10 중 나쁜 쪽을 따른다.
  AirGrade? get currentGrade {
    final now = latest;
    if (now == null) return null;
    final a = AirKorea.gradePm25(now.pm25);
    final b = AirKorea.gradePm10(now.pm10);
    return a.index >= b.index ? a : b;
  }
}

/// 거치형 기기 한 대의 하루치. 계측 화면 아래 구역이 이걸 그린다.
///
/// 웨어러블은 작업자를 따라다니므로 '이 사람이 마신 공기' 를 재고, 거치형은
/// 한 구역에 붙박여 있으므로 '그 구역의 공기 + 그 안에 몇 명이 얼마나
/// 있었는지' 를 함께 잰다. 그래서 화면도 둘로 나뉜다.
class StationarySnapshot {
  const StationarySnapshot({
    required this.device,
    required this.latest,
    required this.peakPeople,
    required this.maxPm10,
    required this.buckets,
  });

  final DeviceInfo device;
  final Reading latest;

  /// 오늘 동시에 가장 많았던 인원.
  final int peakPeople;
  final int maxPm10;
  final List<HourBucket> buckets;

  /// 지금 구역 안 인원. 레이더가 아직 값을 안 준 레코드면 0.
  int get people => latest.people ?? 0;

  /// 지금 구역의 평균 체류 시간.
  Duration get dwell => Duration(minutes: latest.dwellMinutes ?? 0);
}

class ReadingRepository {
  ReadingRepository(this._db, {ApiClient? api}) : _api = api;

  final SentinelDb _db;

  /// null 이면 서버를 쓰지 않고 SQLite 만 읽는다.
  final ApiClient? _api;

  /// 화면 데이터를 서버(MongoDB)에서 먼저 가져오고, 실패하면 SQLite 로 떨어진다.
  ///
  /// 설계 문서 3.4 의 '클라우드 연결 상태와 무관하게 동작한다' 를 지키면서
  /// 평상시에는 MongoDB 집계 결과를 그린다. 어느 쪽으로 그렸는지는
  /// [DashboardData.source] 에 담겨 화면에 표시된다.
  Future<DashboardData> loadDashboard(String deviceId, {DateTime? day}) async {
    final api = _api;
    // 과거 날짜 조회는 서버 요약 엔드포인트가 '오늘' 만 다루므로 로컬로 간다.
    if (api != null && day == null) {
      try {
        return _fromRemote(await api.deviceSummary(deviceId));
      } on ApiException catch (e) {
        debugPrint('서버 조회 실패 — 로컬 데이터로 그립니다: $e');
      }
    }
    return loadLocalDashboard(deviceId, day: day);
  }

  DashboardData _fromRemote(RemoteSummary summary) {
    final buckets = [
      for (final p in summary.hourly)
        HourBucket(
          hour: p.ts.toLocal(),
          avgPm25: p.pm25Avg,
          maxPm25: p.pm25Max,
          avgPm10: p.pm10Avg,
          maxPm10: p.pm10Max,
        ),
    ];

    return DashboardData(
      device: summary.device,
      latest: summary.latest,
      todayMaxPm10: summary.todayMaxPm10,
      exceedDuration: Duration(minutes: summary.exceedMinutes),
      buckets: buckets,
      alerts: _alertsFromBuckets(buckets),
      alertLevel: summary.alertLevel,
      source: DashboardSource.remote,
    );
  }

  /// 서버 요약에는 경보 이력이 없어 시간 버킷에서 되만든다.
  /// 로컬(분 단위)보다 거칠지만 화면에 쓰기에는 충분하다.
  List<AlertEvent> _alertsFromBuckets(List<HourBucket> buckets) {
    final events = <AlertEvent>[];
    HourBucket? peak;
    var hours = 0;

    void flush() {
      if (peak != null) {
        events.add(
          AlertEvent(
            peakAt: peak!.hour,
            peakPm10: peak!.maxPm10,
            duration: Duration(hours: hours),
          ),
        );
      }
      peak = null;
      hours = 0;
    }

    for (final b in buckets) {
      if (b.maxPm10 >= AirKorea.pm10Watch) {
        hours++;
        if (peak == null || b.maxPm10 > peak!.maxPm10) peak = b;
      } else {
        flush();
      }
    }
    flush();
    return events.reversed.toList();
  }

  /// 거치형 기기의 하루치. 등록된 거치형 기기가 없으면 null.
  ///
  /// ponytail: 서버 요약에 인원/체류가 아직 없어 SQLite 만 읽는다. 프레임은
  ///           어차피 SQLite 에 먼저 떨어지므로 값은 최신이고, 서버 집계가
  ///           필요해지면 /v1/devices/{id}/summary 에 필드를 늘리면 된다.
  Future<StationarySnapshot?> loadStationary({DateTime? day}) async {
    final device = await _db.latestStationaryDevice();
    if (device == null) return null;

    final base = day ?? DateTime.now();
    final from = DateTime(base.year, base.month, base.day);
    final to = from.add(const Duration(days: 1));

    final latestRows = await _db.raw.query(
      'readings',
      where: 'device_id = ?',
      whereArgs: [device.deviceId],
      orderBy: 'ts DESC',
      limit: 1,
    );
    if (latestRows.isEmpty) return null;

    final today = await _db.raw.rawQuery(
      '''
      SELECT MAX(people) AS peak_people, MAX(pm10) AS max_pm10
      FROM readings
      WHERE device_id = ? AND ts >= ? AND ts < ?
      ''',
      [
        device.deviceId,
        from.millisecondsSinceEpoch ~/ 1000,
        to.millisecondsSinceEpoch ~/ 1000,
      ],
    );

    return StationarySnapshot(
      device: device,
      latest: Reading.fromRow(latestRows.first),
      peakPeople: (today.first['peak_people'] as int?) ?? 0,
      maxPm10: (today.first['max_pm10'] as int?) ?? 0,
      buckets: await _localHourly(device.deviceId, from, to),
    );
  }

  /// 한 달치 리포트. 시간 버킷을 받아 앱에서 일 단위로 다시 묶는다.
  ///
  /// 서버에 1시간 간격으로 한 번만 요청한다 (한 달 ≈ 720점). 일별 집계와
  /// 발령 판정을 같은 원본에서 뽑아야 둘이 어긋나지 않는다.
  Future<MonthlyReport> loadMonthly(String deviceId, {DateTime? month}) async {
    final base = month ?? DateTime.now();
    final from = DateTime(base.year, base.month);
    final to = DateTime(base.year, base.month + 1);

    final api = _api;
    if (api != null) {
      try {
        final points = await api.series(
          deviceId: deviceId,
          from: from,
          to: to,
          intervalSeconds: 3600,
        );
        return _monthlyFrom(
          from,
          [
            for (final p in points)
              HourBucket(
                hour: p.ts.toLocal(),
                avgPm25: p.pm25Avg,
                maxPm25: p.pm25Max,
                avgPm10: p.pm10Avg,
                maxPm10: p.pm10Max,
              ),
          ],
          DashboardSource.remote,
        );
      } on ApiException catch (e) {
        debugPrint('월간 서버 조회 실패 — 로컬 데이터로 그립니다: $e');
      }
    }

    return _monthlyFrom(
      from,
      await _localHourly(deviceId, from, to),
      DashboardSource.local,
    );
  }

  MonthlyReport _monthlyFrom(
    DateTime month,
    List<HourBucket> hourly,
    DashboardSource source,
  ) {
    // 시간 버킷을 로컬 날짜로 접는다.
    final byDay = <DateTime, List<HourBucket>>{};
    for (final h in hourly) {
      byDay.putIfAbsent(DateTime(h.hour.year, h.hour.month, h.hour.day), () => [])
          .add(h);
    }

    final days = <DayBucket>[];
    for (final entry in byDay.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key))) {
      final hours = entry.value;
      // 시간 버킷의 평균을 다시 평균낸다. 시간마다 표본 수가 달라도
      // 리포트 용도(추세)에는 충분하고, 원시 데이터를 다시 받지 않아도 된다.
      // ponytail: 표본 가중 평균이 필요해지면 서버 응답의 count 를 쓰면 된다.
      days.add(
        DayBucket(
          day: entry.key,
          avgPm25:
              hours.map((h) => h.avgPm25).reduce((a, b) => a + b) / hours.length,
          maxPm25: hours.map((h) => h.maxPm25).reduce((a, b) => a > b ? a : b),
          avgPm10:
              hours.map((h) => h.avgPm10).reduce((a, b) => a + b) / hours.length,
          maxPm10: hours.map((h) => h.maxPm10).reduce((a, b) => a > b ? a : b),
        ),
      );
    }

    return MonthlyReport(
      month: month,
      days: days,
      exceedDays: days.where((d) => d.exceeded).length,
      exceedHours:
          hourly.where((h) => h.avgPm10 >= AirKorea.pm10Watch).length,
      alerts: _alertsFromHours(hourly),
      alertLevel: _alertLevel(hourly),
      source: source,
    );
  }

  /// 시간 버킷에서 연속 초과 구간을 발령 이력으로 묶는다.
  /// 한 시간이라도 끊기면 별개 구간으로 본다 (지속이 깨진 것으로 본다).
  List<AlertEvent> _alertsFromHours(List<HourBucket> hourly) {
    final events = <AlertEvent>[];
    HourBucket? peak;
    HourBucket? previous;
    var hours = 0;

    void flush() {
      // 법령 기준은 2시간 이상 지속이다. 1시간짜리는 발령이 아니다.
      if (peak != null && hours >= AirKorea.sustained.inHours) {
        events.add(
          AlertEvent(
            peakAt: peak!.hour,
            peakPm10: peak!.maxPm10,
            duration: Duration(hours: hours),
          ),
        );
      }
      peak = null;
      hours = 0;
    }

    for (final h in hourly) {
      final last = previous;
      if (last != null &&
          h.hour.difference(last.hour) != const Duration(hours: 1)) {
        flush();
      }
      previous = h;

      if (h.avgPm10 >= AirKorea.pm10Watch) {
        hours++;
        if (peak == null || h.maxPm10 > peak!.maxPm10) peak = h;
      } else {
        flush();
      }
    }
    flush();
    return events.reversed.toList();
  }

  /// SQLite 에서 임의 구간의 시간 버킷을 뽑는다.
  Future<List<HourBucket>> _localHourly(
    String deviceId,
    DateTime from,
    DateTime to,
  ) async {
    final fromTs = from.millisecondsSinceEpoch ~/ 1000;
    final toTs = to.millisecondsSinceEpoch ~/ 1000;
    // 로컬 시간대로 버킷을 나누기 위한 오프셋. SQLite 에는 시간대 개념이 없다.
    final offset = from.timeZoneOffset.inSeconds;

    final rows = await _db.raw.rawQuery(
      '''
      SELECT ((ts + ?) / 3600) AS bucket,
             AVG(pm25) AS avg_pm25, MAX(pm25) AS max_pm25,
             AVG(pm10) AS avg_pm10, MAX(pm10) AS max_pm10
      FROM readings
      WHERE device_id = ? AND ts >= ? AND ts < ?
      GROUP BY bucket
      ORDER BY bucket
      ''',
      [offset, deviceId, fromTs, toTs],
    );

    return rows.map((r) {
      final bucket = (r['bucket']! as num).toInt();
      return HourBucket(
        hour: DateTime.fromMillisecondsSinceEpoch(
          (bucket * 3600 - offset) * 1000,
        ),
        avgPm25: (r['avg_pm25']! as num).toDouble(),
        maxPm25: (r['max_pm25']! as num).toInt(),
        avgPm10: (r['avg_pm10']! as num).toDouble(),
        maxPm10: (r['max_pm10']! as num).toInt(),
      );
    }).toList();
  }

  /// SQLite 만 읽는 경로. 오프라인이거나 과거 날짜를 볼 때 쓴다.
  Future<DashboardData> loadLocalDashboard(
    String deviceId, {
    DateTime? day,
  }) async {
    final device =
        await _db.device(deviceId) ?? DeviceInfo(deviceId: deviceId);

    final base = day ?? DateTime.now();
    final from = DateTime(base.year, base.month, base.day);
    final to = from.add(const Duration(days: 1));
    final fromTs = from.millisecondsSinceEpoch ~/ 1000;
    final toTs = to.millisecondsSinceEpoch ~/ 1000;

    final latestRows = await _db.raw.query(
      'readings',
      where: 'device_id = ?',
      whereArgs: [deviceId],
      orderBy: 'ts DESC',
      limit: 1,
    );

    final todayRows = await _db.raw.rawQuery(
      '''
      SELECT MAX(pm10) AS max_pm10,
             SUM(CASE WHEN pm10 >= ? THEN 1 ELSE 0 END) AS exceed_count
      FROM readings
      WHERE device_id = ? AND ts >= ? AND ts < ?
      ''',
      [AirKorea.pm10Watch, deviceId, fromTs, toTs],
    );

    final buckets = await _localHourly(deviceId, from, to);
    final exceedCount = (todayRows.first['exceed_count'] as int?) ?? 0;

    return DashboardData(
      device: device,
      latest: latestRows.isEmpty ? null : Reading.fromRow(latestRows.first),
      todayMaxPm10: (todayRows.first['max_pm10'] as int?) ?? 0,
      exceedDuration: samplePeriod * exceedCount,
      buckets: buckets,
      alerts: await _alerts(deviceId, fromTs, toTs),
      alertLevel: _alertLevel(buckets),
    );
  }

  /// 발령 판정은 '시간당 평균 농도가 2시간 이상 지속' 이므로
  /// 시간이 끊긴 구간은 별개 구간으로 끊어서 넘긴다.
  AirAlertLevel _alertLevel(List<HourBucket> buckets) {
    var worst = AirAlertLevel.none;
    var run = <double>[];

    void flush() {
      if (run.isEmpty) return;
      final level = AirKorea.alertLevelPm10(run);
      if (level.index > worst.index) worst = level;
      run = [];
    }

    for (var i = 0; i < buckets.length; i++) {
      if (i > 0 &&
          buckets[i].hour.difference(buckets[i - 1].hour) !=
              const Duration(hours: 1)) {
        flush();
      }
      run.add(buckets[i].avgPm10);
    }
    flush();
    return worst;
  }

  /// 임계치를 넘은 연속 구간을 하나의 경보 이력으로 묶는다.
  /// 측정 주기의 3배 이상 끊기면 별개 이력으로 본다.
  Future<List<AlertEvent>> _alerts(String deviceId, int fromTs, int toTs) async {
    final rows = await _db.raw.query(
      'readings',
      columns: ['ts', 'pm10'],
      where: 'device_id = ? AND ts >= ? AND ts < ? AND pm10 >= ?',
      whereArgs: [deviceId, fromTs, toTs, AirKorea.pm10Watch],
      orderBy: 'ts',
    );
    if (rows.isEmpty) return const [];

    final gap = samplePeriod.inSeconds * 3;
    final events = <AlertEvent>[];
    var startTs = rows.first['ts']! as int;
    var prevTs = startTs;
    var peakTs = startTs;
    var peak = rows.first['pm10']! as int;

    void flush() {
      events.add(
        AlertEvent(
          peakAt: DateTime.fromMillisecondsSinceEpoch(peakTs * 1000),
          peakPm10: peak,
          duration: Duration(seconds: prevTs - startTs) + samplePeriod,
        ),
      );
    }

    for (final row in rows.skip(1)) {
      final ts = row['ts']! as int;
      final pm10 = row['pm10']! as int;
      if (ts - prevTs > gap) {
        flush();
        startTs = ts;
        peakTs = ts;
        peak = pm10;
      } else if (pm10 > peak) {
        peak = pm10;
        peakTs = ts;
      }
      prevTs = ts;
    }
    flush();

    // 최근 이력이 위로 오도록.
    return events.reversed.toList();
  }

  /// 설계 검토용 예시 데이터.
  ///
  /// 설계 문서 그림 3 과 같은 화면이 나오도록 07:00~18:59 구간을
  /// 1분 주기로 채운다. 실제 노드 데이터가 한 건이라도 있으면 아무것도 하지 않는다.
  /// 데모가 끝나면 이 메서드와 호출부만 지우면 된다.
  Future<void> seedSampleDataIfEmpty({String deviceId = 'SL-A3F92C'}) async {
    final existing = await _db.raw.rawQuery(
      'SELECT COUNT(*) AS c FROM readings',
    );
    if (((existing.first['c'] as int?) ?? 0) > 0) return;

    // 시각별 앵커 (매시 30분 기준). 시간 단위 평균이 이 값이 된다.
    const pm25Anchors = <int, int>{
      7: 20, 8: 24, 9: 29, 10: 35, 11: 43, 12: 57,
      13: 70, 14: 64, 15: 50, 16: 41, 17: 33, 18: 26,
    };
    const pm10Anchors = <int, int>{
      7: 45, 8: 62, 9: 88, 10: 112, 11: 132, 12: 162,
      13: 214, 14: 152, 15: 120, 16: 100, 17: 80, 18: 68,
    };

    double interpolate(Map<int, int> anchors, double hour) {
      final first = anchors.keys.first;
      final last = anchors.keys.last;
      // 앵커는 매시 30분이므로 07:30 이전 / 18:30 이후는 양 끝 값을 유지한다.
      if (hour <= first + 0.5) return anchors[first]!.toDouble();
      if (hour >= last + 0.5) return anchors[last]!.toDouble();
      final h = (hour - 0.5).floor();
      final t = (hour - 0.5) - h;
      final a = anchors[h]!.toDouble();
      final b = anchors[h + 1]!.toDouble();
      return a + (b - a) * t;
    }

    // 날짜별 농도 배율. [0] 이 오늘이고 1.0 이라 오늘 값은 위 앵커 그대로다.
    // 월간 리포트가 볼 만하도록 초과일과 평온한 날을 섞어 뒀다.
    // 난수를 쓰지 않는다 — 실행할 때마다 화면이 바뀌면 눈으로 비교가 안 된다.
    const dayFactors = <double>[
      1.00, 0.62, 0.55, 0.81, 1.18, 0.47, 0.40,
      0.73, 0.95, 1.32, 0.58, 0.44, 0.66, 0.88,
      1.05, 0.51, 0.43, 0.77, 1.22, 0.60, 0.49,
    ];

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 7);
    final readings = <Reading>[];
    var seq = 0;

    // 오래된 날부터 넣어야 seq 가 시간 순으로 증가한다.
    for (var d = dayFactors.length - 1; d >= 0; d--) {
      final factor = dayFactors[d];
      final start = today.subtract(Duration(days: d));
      for (var i = 0; i < 12 * 60; i++) {
        final at = start.add(Duration(minutes: i));
        final hour = 7 + i / 60.0;
        final pm10 = (interpolate(pm10Anchors, hour) * factor).round();
        readings.add(
          Reading(
            deviceId: deviceId,
            seq: seq++,
            ts: at.toUtc(),
            pm25: (interpolate(pm25Anchors, hour) * factor).round(),
            pm10: pm10,
            flags: pm10 >= AirKorea.pm10Watch ? NodeFlags.thresholdExceeded : 0,
            battery: math.max(60, 100 - i ~/ 30),
          ),
        );
      }
    }

    await _db.upsertDevice(
      DeviceInfo(
        deviceId: deviceId,
        siteName: '3공구',
        lastSyncAt: DateTime.now().toUtc().subtract(const Duration(minutes: 2)),
      ),
    );
    await _db.insertReadings(readings);
  }

  /// 거치형 기기 한 대를 예시로 넣는다. 거치형이 한 대라도 있으면 아무것도
  /// 안 한다 — 진짜 노드가 붙는 순간 이 함수는 조용히 물러난다.
  ///
  /// 서버를 붙였을 때도 넣는다. 거치형 펌웨어가 아직 없어서 화면 아래 구역을
  /// 볼 방법이 이것뿐이기 때문이다. 대신 **서버로는 절대 안 올라간다** —
  /// 넣자마자 uploaded 로 찍어 업로드 큐에서 빼고, 공구 이름에 (데모) 를
  /// 박아 화면에서도 진짜 값과 구분되게 한다.
  ///
  /// 지울 때는 계측 화면의 기기 선택 시트에서 삭제하면 된다.
  Future<void> seedStationaryDemoIfNone({
    String deviceId = 'SL-DEMO1',
  }) async {
    if (await _db.latestStationaryDevice() != null) return;

    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day, 7);
    final readings = <Reading>[];

    for (var i = 0; i < 12 * 60; i++) {
      final hour = 7 + i / 60.0;
      // 점심(12~13시)에 사람이 빠지는 현장 패턴. 난수를 쓰지 않는다 —
      // 실행할 때마다 화면이 바뀌면 눈으로 비교가 안 된다.
      final lunch = hour >= 12 && hour < 13;
      final people = lunch ? 2 : 4 + (i ~/ 90) % 5;
      // 오전에 서서히 오르고 오후에 내려가는 완만한 곡선.
      final swing = 1 - ((hour - 13) / 6).abs();
      readings.add(
        Reading(
          deviceId: deviceId,
          seq: i,
          ts: start.add(Duration(minutes: i)).toUtc(),
          pm25: (14 + 26 * swing).round(),
          pm10: (38 + 62 * swing).round(),
          people: people,
          dwellMinutes: 18 + people * 4,
        ),
      );
    }

    await _db.upsertDevice(
      DeviceInfo(
        deviceId: deviceId,
        siteName: '3공구 자재반입구 (데모)',
        stationary: true,
        // 동기화한 적 없는 것으로 둔다. 진짜 거치형이 붙으면 그쪽이
        // latestStationaryDevice() 에서 이걸 이긴다.
      ),
    );
    await _db.insertReadings(readings);

    // 업로드 큐에서 빼둔다. 이게 없으면 다음 동기화 때 데모 값이 통째로
    // MongoDB 로 올라간다 — 전에 한 번 그렇게 새어 나갔다.
    await _db.raw.update(
      'readings',
      {'uploaded': 1},
      where: 'device_id = ?',
      whereArgs: [deviceId],
    );
  }
}
