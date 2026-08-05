// 화면 확인 전용 진입점. 플러그인(NFC/BLE/SQLite) 없이 고정 데이터로 그린다.
//   flutter run -d chrome -t lib/main_demo.dart
import 'package:flutter/material.dart';

import 'data/air_quality.dart';
import 'data/models.dart';
import 'data/reading_repository.dart';
import 'screens/dashboard_screen.dart';
import 'services/sync_controller.dart';
import 'theme.dart';
import 'widgets/nfc_scan_dialog.dart';

const _hourly = <int, (int, int)>{
  7: (20, 45), 8: (24, 62), 9: (29, 88), 10: (35, 112),
  11: (43, 132), 12: (57, 162), 13: (70, 214), 14: (64, 152),
  15: (50, 120), 16: (41, 100), 17: (33, 80), 18: (26, 68),
};

DashboardData _demoData() {
  final today = DateTime(2026, 8, 3);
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
      pm25: 26,
      pm10: 68,
    ),
    todayMaxPm10: 214,
    exceedDuration: const Duration(minutes: 148),
    buckets: [
      for (final e in _hourly.entries)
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
    alertLevel: AirAlertLevel.watch,
    source: DashboardSource.remote,
  );
}

StationarySnapshot _demoStationary() {
  final today = DateTime(2026, 8, 3);
  return StationarySnapshot(
    device: const DeviceInfo(
      deviceId: 'SL-GATE01',
      siteName: '3공구 자재반입구',
      stationary: true,
    ),
    latest: Reading(
      deviceId: 'SL-GATE01',
      seq: 719,
      ts: today.add(const Duration(hours: 18, minutes: 59)).toUtc(),
      pm25: 18,
      pm10: 47,
      people: 6,
      dwellMinutes: 42,
    ),
    peakPeople: 11,
    maxPm10: 133,
    buckets: [
      for (final e in _hourly.entries)
        HourBucket(
          hour: today.add(Duration(hours: e.key)),
          avgPm25: e.value.$1 * 0.7,
          maxPm25: (e.value.$1 * 0.7).round(),
          avgPm10: e.value.$2 * 0.7,
          maxPm10: (e.value.$2 * 0.7).round(),
        ),
    ],
  );
}

void main() => runApp(const DemoApp());

class DemoApp extends StatelessWidget {
  const DemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sentinel Labs — 데모',
      debugShowCheckedModeBanner: false,
      theme: buildSentinelTheme(),
      home: const _DemoShell(),
    );
  }
}

class _DemoShell extends StatefulWidget {
  const _DemoShell();

  @override
  State<_DemoShell> createState() => _DemoShellState();
}

class _DemoShellState extends State<_DemoShell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: [
          _Page(
            title: '계측',
            // 계측 화면은 스스로 스크롤하는 전체화면 레이아웃이다.
            fill: true,
            child: MeasurementCard(
              data: _demoData(),
              stationary: _demoStationary(),
            ),
          ),
          const _BleDemoPage(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.show_chart), label: '계측'),
          NavigationDestination(icon: Icon(Icons.bluetooth), label: '블루투스'),
        ],
      ),
    );
  }
}

class _Page extends StatelessWidget {
  const _Page({required this.title, required this.child, this.fill = false});

  final String title;
  final Widget child;

  /// child 가 스스로 스크롤하고 화면을 꽉 채우면 true — 감싸지 않는다.
  final bool fill;

  @override
  Widget build(BuildContext context) {
    final appBar = AppBar(
      title: Text(
        title,
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
      ),
    );
    if (fill) return Scaffold(appBar: appBar, body: child);

    return Scaffold(
      appBar: appBar,
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 실제 화면과 같은 구성. 스캔 대신 가짜 노드 목록을 보여준다.
///
/// ⚠ ble_setup_screen.dart 의 markup 을 베껴 온 것이라 한쪽만 고치면 어긋난다.
///   실제 화면은 SentinelDb 가 필요해서 웹 데모에 그대로 못 올린다.
class _BleDemoPage extends StatelessWidget {
  const _BleDemoPage();

  void _showDialog(BuildContext context, SyncPhase phase) {
    showDialog<void>(
      context: context,
      builder: (_) => NfcScanDialog(
        phase: phase,
        progress: phase == SyncPhase.downloading ? 0.62 : null,
        onCancel: () => Navigator.of(context).pop(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _Page(
      title: '블루투스',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _Tile(
            icon: Icons.bluetooth,
            title: '블루투스',
            subtitle: '켜짐 — 노드에서 데이터를 받을 수 있습니다',
            ok: true,
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: () => _showDialog(context, SyncPhase.scanning),
            icon: const Icon(Icons.bluetooth_searching, size: 18),
            label: const Text('노드 검색'),
          ),
          const SizedBox(height: 16),
          // 스캔 결과 예시. 실제로는 광고 이름과 RSSI 가 들어온다.
          _NodeRow(
            name: 'SL-A3F92C',
            detail: '-58 dBm · 3C:A1:9F:02:BB:41',
            onTap: () => _showDialog(context, SyncPhase.downloading),
          ),
          const SizedBox(height: 8),
          _NodeRow(
            name: 'SL-B71D04',
            detail: '-79 dBm · 3C:A1:9F:02:C4:07',
            onTap: () => _showDialog(context, SyncPhase.connecting),
          ),
          const SizedBox(height: 24),
          const Divider(),
          const SizedBox(height: 12),
          const Text(
            '창 미리보기 (데모 전용)',
            style: TextStyle(fontSize: 12, color: SentinelColors.textMuted),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final phase in [
                SyncPhase.scanning,
                SyncPhase.connecting,
                SyncPhase.downloading,
                SyncPhase.uploading,
                SyncPhase.done,
                SyncPhase.failed,
              ])
                OutlinedButton(
                  onPressed: () => _showDialog(context, phase),
                  child: Text(NfcScanDialog.labelsFor(phase).$1),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _NodeRow extends StatelessWidget {
  const _NodeRow({
    required this.name,
    required this.detail,
    required this.onTap,
  });

  final String name;
  final String detail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          decoration: cardDecoration(),
          child: Row(
            children: [
              const Icon(Icons.sensors, size: 20, color: SentinelColors.pm25),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      detail,
                      style: const TextStyle(
                        fontSize: 11,
                        color: SentinelColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right,
                size: 20,
                color: SentinelColors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.ok,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool ok;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: cardDecoration(),
      child: Row(
        children: [
          Icon(
            icon,
            size: 20,
            color: ok ? SentinelColors.pm25 : SentinelColors.textMuted,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 12,
                    color: SentinelColors.textSecondary,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
