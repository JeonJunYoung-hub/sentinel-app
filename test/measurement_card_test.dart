import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sentinel_app/data/air_quality.dart';
import 'package:sentinel_app/data/models.dart';
import 'package:sentinel_app/data/reading_repository.dart';
import 'package:sentinel_app/screens/dashboard_screen.dart';
import 'package:sentinel_app/theme.dart';
import 'package:sentinel_app/widgets/status_badge.dart';

/// 설계 문서 그림 3 과 같은 값이 화면에 나오는지 본다.
void main() {
  final today = DateTime(2026, 8, 3);

  DashboardData build({
    int pm25 = 26,
    int pm10 = 68,
    int maxPm10 = 214,
    AirAlertLevel level = AirAlertLevel.watch,
  }) {
    const hourly = <int, (int, int)>{
      7: (20, 45), 8: (24, 62), 9: (29, 88), 10: (35, 112),
      11: (43, 132), 12: (57, 162), 13: (70, 214), 14: (64, 152),
      15: (50, 120), 16: (41, 100), 17: (33, 80), 18: (26, 68),
    };

    return DashboardData(
      device: DeviceInfo(
        deviceId: 'SL-A3F92C',
        siteName: '3공구',
        lastSyncAt: DateTime.now().toUtc().subtract(const Duration(minutes: 2)),
      ),
      latest: Reading(
        deviceId: 'SL-A3F92C',
        seq: 719,
        ts: today.add(const Duration(hours: 18, minutes: 59)).toUtc(),
        pm25: pm25,
        pm10: pm10,
      ),
      todayMaxPm10: maxPm10,
      exceedDuration: const Duration(minutes: 148),
      buckets: [
        for (final e in hourly.entries)
          HourBucket(
            hour: today.add(Duration(hours: e.key)),
            avgPm25: e.value.$1.toDouble(),
            maxPm25: e.value.$1,
            avgPm10: e.value.$2.toDouble(),
            maxPm10: e.value.$2,
          ),
      ],
      alerts: [
        AlertEvent(
          peakAt: today.add(const Duration(hours: 13, minutes: 30)),
          peakPm10: 214,
          duration: const Duration(minutes: 148),
        ),
      ],
      alertLevel: level,
    );
  }

  StationarySnapshot stationaryData() => StationarySnapshot(
    device: const DeviceInfo(
      deviceId: 'SL-GATE01',
      siteName: '3공구 자재반입구',
      stationary: true,
    ),
    latest: Reading(
      deviceId: 'SL-GATE01',
      seq: 719,
      ts: DateTime.now().toUtc(),
      pm25: 18,
      pm10: 47,
      people: 6,
      dwellMinutes: 42,
    ),
    peakPeople: 11,
    maxPm10: 133,
    buckets: const [],
  );

  Future<void> pump(
    WidgetTester tester,
    DashboardData data, {
    StationarySnapshot? stationary,
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    // 전체화면 레이아웃이라 스스로 스크롤한다 — 감싸면 높이가 무한해져 깨진다.
    await tester.pumpWidget(
      MaterialApp(
        theme: buildSentinelTheme(),
        home: Scaffold(
          body: MeasurementCard(data: data, stationary: stationary),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('공구·동기화 시각과 상태 배지를 보여준다', (tester) async {
    await pump(tester, build());

    expect(find.text('3공구 · 2분 전 동기화'), findsOneWidget);
    expect(find.text('주의보'), findsOneWidget);
    // 기기 ID 는 화면 맨 위 선택 줄(_DeviceBar)이 담당한다 — 여기서 또
    // 보여주면 같은 값이 두 번 뜬다.
    expect(find.text('SL-A3F92C'), findsNothing);
  });

  testWidgets('요약 지표 카드 4종을 보여준다', (tester) async {
    await pump(tester, build());

    expect(find.text('PM2.5'), findsWidgets);
    expect(find.text('26'), findsOneWidget);
    expect(find.text('68'), findsOneWidget);
    expect(find.text('오늘 최고 PM10'), findsOneWidget);
    expect(find.text('214'), findsOneWidget);
    expect(find.text('기준 초과'), findsOneWidget);
    expect(find.text('2.5'), findsOneWidget); // 148분 → 2.5시간
  });

  testWidgets('차트 범례에 에어코리아 주의보 기준 150 이 나온다', (tester) async {
    await pump(tester, build());

    expect(find.text('PM10 (점선)'), findsOneWidget);
    expect(find.text('주의보 기준 150'), findsOneWidget);
  });

  testWidgets('경보 이력 줄을 보여준다', (tester) async {
    await pump(tester, build());

    expect(
      find.textContaining('PM10 214 µg/m³ · 2시간 28분'),
      findsOneWidget,
    );
  });

  testWidgets('발령이 없으면 배지에 예보등급이 나온다', (tester) async {
    await pump(
      tester,
      build(pm25: 10, pm10: 20, maxPm10: 40, level: AirAlertLevel.none),
    );

    // 히어로 영역이 PM2.5/PM10 각각의 등급도 보여주므로 배지를 콕 집어 본다.
    expect(
      find.descendant(
        of: find.byType(StatusBadge),
        matching: find.text('좋음'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('오염물질별로 등급을 따로 보여준다', (tester) async {
    // PM2.5 는 보통(16~35), PM10 은 나쁨(81~150) 인 값.
    await pump(tester, build(pm25: 30, pm10: 120, maxPm10: 120));

    expect(find.text('보통'), findsOneWidget);
    expect(find.text('나쁨'), findsOneWidget);
  });

  testWidgets('거치형 기기가 없으면 아래 구역이 안 생긴다', (tester) async {
    await pump(tester, build());

    expect(find.text('거치형 기기'), findsNothing);
    expect(find.text('웨어러블'), findsOneWidget);
  });

  testWidgets('거치형 구역을 웨어러블 아래에 이어 붙인다', (tester) async {
    await pump(tester, build(), stationary: stationaryData());

    // 이어 붙이는 구역이라 스크롤해야 나온다.
    await tester.scrollUntilVisible(find.text('거치형 기기'), 300);
    await tester.pumpAndSettle();

    // 차트 축 눈금에도 같은 숫자가 뜨므로 구역 안으로 좁혀서 본다.
    Finder inSection(String text) => find.descendant(
      of: find.byType(StationarySection),
      matching: find.text(text),
    );

    expect(find.text('3공구 자재반입구'), findsOneWidget);
    expect(find.text('현재 인원'), findsOneWidget);
    expect(inSection('6'), findsOneWidget);
    expect(find.text('평균 체류'), findsOneWidget);
    expect(find.text('42분'), findsOneWidget);
    expect(find.text('오늘 최대 인원'), findsOneWidget);
    expect(inSection('11'), findsOneWidget);
  });

  testWidgets('웨어러블 데이터가 없어도 거치형은 보인다', (tester) async {
    // 작업자가 아직 노드를 안 붙였어도 현장 거치형은 이미 재고 있다.
    // 예전엔 화면 전체가 '데이터 없음' 이라 아래가 통째로 가려졌다.
    final empty = DashboardData(
      device: const DeviceInfo(deviceId: 'SL-A3F92C'),
      latest: null,
      todayMaxPm10: 0,
      exceedDuration: Duration.zero,
      buckets: const [],
      alerts: const [],
      alertLevel: AirAlertLevel.none,
    );

    await pump(tester, empty, stationary: stationaryData());

    expect(find.textContaining('아직 받은 측정 데이터가 없습니다'), findsNothing);
    expect(find.text('거치형 기기'), findsOneWidget);
    expect(find.text('현재 인원'), findsOneWidget);
  });
}
