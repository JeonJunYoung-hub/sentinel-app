import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../data/air_quality.dart';
import '../data/api_client.dart';
import '../data/db.dart';
import '../data/models.dart';
import '../data/reading_repository.dart';
import '../theme.dart';
import '../widgets/status_badge.dart';
import '../widgets/trend_chart.dart';
import 'monthly_report_view.dart';

/// 설계 문서 3.4 앱 화면 구성 — 모바일 앱 계측 화면.
///
/// 서버(MongoDB) 요약을 먼저 그리고, 실패하면 SQLite 로 떨어진다.
class DashboardScreen extends StatefulWidget {
  const DashboardScreen({
    super.key,
    required this.repository,
    required this.db,
    this.api,
  });

  final ReadingRepository repository;

  /// 어느 기기를 볼지 화면이 직접 정한다 — 앱 시작 시점에 고정하면
  /// 나중에 붙인 노드를 두고 옛날 기기를 계속 보여주게 된다.
  final SentinelDb db;

  /// null 이면 서버 없이 SQLite 만으로 동작한다.
  final ApiClient? api;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

/// 계측 화면이 보여주는 기간.
enum DashboardRange {
  today('오늘'),
  daily('일간'),
  monthly('월간');

  const DashboardRange(this.label);
  final String label;
}

class _DashboardScreenState extends State<DashboardScreen> {
  DashboardRange _range = DashboardRange.today;

  /// 보고 있는 기기. null 이면 아직 못 정했다 — 가장 최근 동기화한 걸 쓴다.
  String? _deviceId;
  List<DeviceInfo> _devices = const [];

  /// 일간에서 보고 있는 날 / 월간에서 보고 있는 달.
  late DateTime _day = _todayStart();
  late DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);

  late Future<DashboardData> _daily;
  late Future<MonthlyReport> _monthly;

  /// 화면 아래 거치형 구역. 등록된 거치형 기기가 없으면 null 로 온다.
  late Future<StationarySnapshot?> _stationary;

  static DateTime _todayStart() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  @override
  void initState() {
    super.initState();
    _loadDevices();
    _loadDaily();
    _loadMonthly();
  }

  /// 선택 목록을 채운다. 아직 고른 기기가 없으면 가장 최근 동기화한 것으로.
  Future<void> _loadDevices() async {
    final devices = await widget.db.devices();
    if (!mounted) return;
    setState(() {
      _devices = devices;
      // 고른 기기가 사라졌으면(삭제 등) 다시 최근 것으로 돌아간다.
      if (_deviceId == null ||
          !devices.any((d) => d.deviceId == _deviceId)) {
        _deviceId = devices.isEmpty ? null : devices.first.deviceId;
      }
    });
  }

  /// 사용자가 고른 기기. 안 골랐으면 가장 최근에 동기화한 것.
  Future<String> _activeDeviceId() async =>
      _deviceId ?? (await widget.db.latestDevice())?.deviceId ?? '';

  Future<void> _pickDevice() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: SentinelColors.surface,
      builder: (context) => _DevicePicker(
        devices: _devices,
        selected: _deviceId,
        onDelete: _deleteDevice,
      ),
    );
    if (picked == null || picked == _deviceId) return;
    setState(() {
      _deviceId = picked;
      _loadDaily();
      _loadMonthly();
    });
  }

  Future<void> _deleteDevice(String deviceId) async {
    final removed = await widget.db.deleteDevice(deviceId);
    if (!mounted) return;
    // 지운 게 보고 있던 기기면 _loadDevices 가 다른 기기로 옮겨 준다.
    if (_deviceId == deviceId) _deviceId = null;
    await _loadDevices();
    if (!mounted) return;
    setState(() {
      _loadDaily();
      _loadMonthly();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$deviceId 삭제 — 측정 $removed건')),
    );
  }

  void _loadDaily() {
    // '오늘'은 서버 요약(집계 포함)을 쓰도록 day 를 넘기지 않는다.
    final isToday = _day == _todayStart();
    _daily = _activeDeviceId().then(
      (id) => widget.repository.loadDashboard(id, day: isToday ? null : _day),
    );
    // 거치형은 기기 선택과 무관하다 — 위에서 어떤 웨어러블을 보든 아래
    // 구역은 같은 구역을 계속 보여준다. 날짜만 따라간다.
    _stationary = widget.repository.loadStationary(day: isToday ? null : _day);
  }

  void _loadMonthly() {
    _monthly = _activeDeviceId().then(
      (id) => widget.repository.loadMonthly(id, month: _month),
    );
  }

  void _reload() {
    // 동기화 후 새 노드가 생겼을 수 있으니 목록도 같이 갱신한다.
    _loadDevices();
    setState(() {
      _loadDaily();
      _loadMonthly();
    });
  }

  void _shiftDay(int days) => setState(() {
    final next = _day.add(Duration(days: days));
    // 미래는 볼 수 없다.
    if (next.isAfter(_todayStart())) return;
    _day = next;
    _loadDaily();
  });

  void _shiftMonth(int months) => setState(() {
    final next = DateTime(_month.year, _month.month + months);
    final thisMonth = DateTime(DateTime.now().year, DateTime.now().month);
    if (next.isAfter(thisMonth)) return;
    _month = next;
    _loadMonthly();
  });

  @override
  Widget build(BuildContext context) {
    // 앱바를 두지 않는다 — 하단 탭이 이미 어느 화면인지 알려주고,
    // 그만큼 세로가 차트로 간다. 노치는 SafeArea 가 피한다.
    return Scaffold(
      backgroundColor: SentinelColors.surface,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            if (_deviceId != null)
              _DeviceBar(
                deviceId: _deviceId!,
                count: _devices.length,
                onTap: _devices.length > 1 ? _pickDevice : null,
              ),
            _RangeSelector(
              range: _range,
              onChanged: (next) => setState(() => _range = next),
            ),
            if (_range == DashboardRange.daily)
              _PeriodStepper(
                label: DateFormat('yyyy년 M월 d일 (E)', 'ko').format(_day),
                onPrevious: () => _shiftDay(-1),
                onNext: _day == _todayStart() ? null : () => _shiftDay(1),
              ),
            if (_range == DashboardRange.monthly)
              _PeriodStepper(
                label: DateFormat('yyyy년 M월').format(_month),
                onPrevious: () => _shiftMonth(-1),
                onNext:
                    _month ==
                        DateTime(DateTime.now().year, DateTime.now().month)
                    ? null
                    : () => _shiftMonth(1),
              ),
            const Divider(),
            Expanded(
              child: _range == DashboardRange.monthly
                  ? _monthlyBody()
                  : _dailyBody(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dailyBody() {
    return FutureBuilder<DashboardData>(
      future: _daily,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return _Message(
            icon: Icons.error_outline,
            text: '데이터를 읽지 못했습니다\n${snapshot.error}',
            actionLabel: '다시 시도',
            onAction: _reload,
          );
        }

        final data = snapshot.data!;
        final emptyText = _range == DashboardRange.today
            ? '아직 받은 측정 데이터가 없습니다.\n'
                  '아래 [블루투스] 탭에서 노드를 검색해 연결하세요.'
            : '이 날에 수집된 데이터가 없습니다.';

        return FutureBuilder<StationarySnapshot?>(
          future: _stationary,
          builder: (context, stationary) {
            // 웨어러블도 거치형도 없으면 화면 전체를 안내로 채운다.
            if (data.isEmpty && stationary.data == null) {
              return _Message(icon: Icons.sensors_off, text: emptyText);
            }
            return RefreshIndicator(
              onRefresh: () async => _reload(),
              child: MeasurementCard(
                data: data,
                stationary: stationary.data,
                emptyText: emptyText,
              ),
            );
          },
        );
      },
    );
  }

  Widget _monthlyBody() {
    return FutureBuilder<MonthlyReport>(
      future: _monthly,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return _Message(
            icon: Icons.error_outline,
            text: '리포트를 만들지 못했습니다\n${snapshot.error}',
            actionLabel: '다시 시도',
            onAction: _reload,
          );
        }

        final report = snapshot.data!;
        if (report.isEmpty) {
          return const _Message(
            icon: Icons.event_busy,
            text: '이 달에 수집된 데이터가 없습니다.',
          );
        }

        return RefreshIndicator(
          onRefresh: () async => _reload(),
          child: MonthlyReportView(report: report),
        );
      },
    );
  }
}

/// 지금 보고 있는 기기. 여러 대가 있으면 눌러서 바꾼다.
class _DeviceBar extends StatelessWidget {
  const _DeviceBar({
    required this.deviceId,
    required this.count,
    required this.onTap,
  });

  final String deviceId;
  final int count;

  /// null 이면 기기가 하나뿐이라 고를 게 없다 — 눌러도 반응하지 않는다.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
          child: Row(
            children: [
              const Icon(
                Icons.sensors,
                size: 18,
                color: SentinelColors.pm25,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  deviceId,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (onTap != null) ...[
                const SizedBox(width: 4),
                const Icon(
                  Icons.expand_more,
                  size: 20,
                  color: SentinelColors.textSecondary,
                ),
                const Spacer(),
                Text(
                  '기기 $count대',
                  style: const TextStyle(
                    fontSize: 11,
                    color: SentinelColors.textMuted,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 기기 선택 시트. 최근 동기화 순으로 뜬다.
class _DevicePicker extends StatelessWidget {
  const _DevicePicker({
    required this.devices,
    required this.selected,
    required this.onDelete,
  });

  final List<DeviceInfo> devices;
  final String? selected;
  final Future<void> Function(String deviceId) onDelete;

  Future<void> _confirmDelete(BuildContext context, DeviceInfo device) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('${device.deviceId} 삭제'),
        content: const Text(
          '이 기기의 측정 데이터를 이 휴대폰에서 지웁니다.\n'
          '서버에 이미 올라간 데이터는 남습니다.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('취소'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(
              foregroundColor: SentinelColors.dangerFg,
            ),
            child: const Text('삭제'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    Navigator.of(context).pop(); // 시트를 닫고
    await onDelete(device.deviceId);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 18, 20, 12),
            child: Text(
              '기기 선택',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
          ),
          const Divider(),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: devices.length,
              itemBuilder: (context, i) {
                final d = devices[i];
                final isSelected = d.deviceId == selected;
                final parts = [
                  if (d.siteName != null) d.siteName!,
                  _syncLabel(d.lastSyncAt),
                ];

                return ListTile(
                  leading: Icon(
                    d.stationary
                        ? Icons.storefront_outlined
                        : Icons.watch_outlined,
                    size: 20,
                    color: isSelected
                        ? SentinelColors.pm25
                        : SentinelColors.textMuted,
                  ),
                  title: Text(
                    d.deviceId,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: isSelected
                          ? FontWeight.w700
                          : FontWeight.w500,
                    ),
                  ),
                  subtitle: Text(
                    parts.join(' · '),
                    style: const TextStyle(
                      fontSize: 12,
                      color: SentinelColors.textSecondary,
                    ),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isSelected)
                        const Icon(
                          Icons.check,
                          size: 20,
                          color: SentinelColors.pm25,
                        ),
                      IconButton(
                        onPressed: () => _confirmDelete(context, d),
                        icon: const Icon(Icons.delete_outline, size: 20),
                        color: SentinelColors.textMuted,
                        tooltip: '이 휴대폰에서 삭제',
                      ),
                    ],
                  ),
                  onTap: () => Navigator.of(context).pop(d.deviceId),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// 동기화 시각을 사람이 읽는 형태로. 헤더와 선택 시트가 함께 쓴다.
String _syncLabel(DateTime? at) {
  if (at == null) return '동기화 기록 없음';
  final diff = DateTime.now().toUtc().difference(at);
  if (diff.inMinutes < 1) return '방금 동기화';
  if (diff.inMinutes < 60) return '${diff.inMinutes}분 전 동기화';
  if (diff.inHours < 24) return '${diff.inHours}시간 전 동기화';
  return '${DateFormat('M월 d일 HH:mm').format(at.toLocal())} 동기화';
}

class _RangeSelector extends StatelessWidget {
  const _RangeSelector({required this.range, required this.onChanged});

  final DashboardRange range;
  final ValueChanged<DashboardRange> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: SegmentedButton<DashboardRange>(
        segments: [
          for (final r in DashboardRange.values)
            ButtonSegment(value: r, label: Text(r.label)),
        ],
        selected: {range},
        showSelectedIcon: false,
        onSelectionChanged: (s) => onChanged(s.first),
        style: const ButtonStyle(
          visualDensity: VisualDensity.compact,
          textStyle: WidgetStatePropertyAll(
            TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
      ),
    );
  }
}

/// ‹ 기간 › 로 하루/한 달씩 옮긴다. 달력 팝업보다 빠르다.
class _PeriodStepper extends StatelessWidget {
  const _PeriodStepper({
    required this.label,
    required this.onPrevious,
    required this.onNext,
  });

  final String label;
  final VoidCallback onPrevious;

  /// null 이면 더 최근으로 갈 수 없다 (미래는 볼 수 없다).
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            onPressed: onPrevious,
            icon: const Icon(Icons.chevron_left),
            visualDensity: VisualDensity.compact,
          ),
          Text(
            label,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          IconButton(
            onPressed: onNext,
            icon: const Icon(Icons.chevron_right),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}

/// 계측 화면 본문. 화면을 꽉 채우는 전체 폭 레이아웃이다.
///
/// 카드 하나를 가운데 띄우지 않는다 — 폰에서 그러면 화면 사진을 붙여놓은
/// 것처럼 보인다. 구역을 화면 끝까지 늘리고 실선으로만 나눈다.
///
/// 데이터만 주면 그려지므로 위젯 테스트로 검증한다.
class MeasurementCard extends StatelessWidget {
  const MeasurementCard({
    super.key,
    required this.data,
    this.stationary,
    this.emptyText,
  });

  final DashboardData data;

  /// 화면 아래로 이어 붙는 거치형 구역. null 이면 거치형 기기가 없다.
  final StationarySnapshot? stationary;

  /// 웨어러블 쪽에 데이터가 없을 때 그 자리에 넣을 안내 문구.
  final String? emptyText;

  @override
  Widget build(BuildContext context) {
    final latest = data.latest;
    final below = stationary;

    return LayoutBuilder(
      builder: (context, constraints) {
        // 남는 세로를 차트가 먹는다. 경보 이력이 길어도 최소 높이는 지킨다.
        final chartHeight = (constraints.maxHeight * 0.36).clamp(200.0, 380.0);

        // 폭을 제한하지 않는다 — 가운데로 몰면 넓은 창에서 양옆이 비어
        // 화면이 안 찬 것처럼 보인다. 바탕도 흰색으로 깔아 끝까지 채운다.
        return ColoredBox(
          color: SentinelColors.surface,
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const _SectionLabel(
                    icon: Icons.watch_outlined,
                    text: '웨어러블',
                  ),
                  if (latest == null)
                    _InlineMessage(
                      icon: Icons.sensors_off,
                      text: emptyText ?? '이 기간에 수집된 데이터가 없습니다.',
                    )
                  else ...[
                    _Header(data: data),
                    const Divider(),
                    _Hero(latest: latest, source: data.source),
                    const Divider(),
                    _SecondaryStats(data: data),
                    const Divider(),
                    Container(
                      color: SentinelColors.surface,
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
                      child: TrendChart(
                        buckets: data.buckets,
                        height: chartHeight,
                      ),
                    ),
                    if (data.alerts.isNotEmpty) ...[
                      const Divider(),
                      _Alerts(alerts: data.alerts),
                    ],
                  ],
                  if (below != null)
                    StationarySection(
                      snapshot: below,
                      chartHeight: chartHeight,
                    ),
                  SizedBox(height: 16 + MediaQuery.paddingOf(context).bottom),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 구역 머리표. 웨어러블/거치형이 한 화면에 이어 붙어서, 스크롤하다 보면
/// 지금 보는 숫자가 누구 것인지 헷갈린다 — 그걸 막는 줄이다.
class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.icon, required this.text, this.trailing});

  final IconData icon;
  final String text;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: SentinelColors.page,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Row(
        children: [
          Icon(icon, size: 15, color: SentinelColors.textSecondary),
          const SizedBox(width: 7),
          Text(
            text,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              color: SentinelColors.textSecondary,
            ),
          ),
          if (trailing != null) ...[
            const Spacer(),
            Flexible(
              child: Text(
                trailing!,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  color: SentinelColors.textMuted,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 거치형 기기 구역. 웨어러블과 같은 순서로 읽히도록 값 → 누적 → 추이로 둔다.
///
/// 웨어러블에 없는 건 인원·체류시간이다. 거치형은 한 자리에 붙박여 있어
/// 레이더로 그 구역에 몇 명이 얼마나 머물렀는지까지 잰다.
class StationarySection extends StatelessWidget {
  const StationarySection({
    super.key,
    required this.snapshot,
    this.chartHeight = 220,
  });

  final StationarySnapshot snapshot;
  final double chartHeight;

  @override
  Widget build(BuildContext context) {
    final latest = snapshot.latest;
    final dwell = snapshot.dwell;
    final dwellLabel = dwell.inHours > 0
        ? '${dwell.inHours}시간 ${dwell.inMinutes % 60}분'
        : '${dwell.inMinutes}분';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionLabel(
          icon: Icons.storefront_outlined,
          text: '거치형 기기',
          trailing: snapshot.device.siteName ?? snapshot.device.deviceId,
        ),
        Container(
          color: SentinelColors.surface,
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
          child: Row(
            children: [
              Expanded(
                child: _Stat(
                  label: '현재 인원',
                  value: '${snapshot.people}',
                  unit: '명',
                  emphasize: false,
                ),
              ),
              Container(width: 1, height: 34, color: SentinelColors.border),
              Expanded(
                child: _Stat(
                  label: '평균 체류',
                  value: dwellLabel,
                  unit: '',
                  emphasize: false,
                ),
              ),
            ],
          ),
        ),
        const Divider(),
        Container(
          color: SentinelColors.surface,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Row(
            children: [
              Expanded(
                child: _Stat(
                  label: 'PM2.5',
                  value: '${latest.pm25}',
                  unit: 'µg/m³',
                  emphasize:
                      AirKorea.gradePm25(latest.pm25).index >=
                      AirGrade.bad.index,
                ),
              ),
              Container(width: 1, height: 34, color: SentinelColors.border),
              Expanded(
                child: _Stat(
                  label: 'PM10',
                  value: '${latest.pm10}',
                  unit: 'µg/m³',
                  emphasize:
                      AirKorea.gradePm10(latest.pm10).index >=
                      AirGrade.bad.index,
                ),
              ),
            ],
          ),
        ),
        const Divider(),
        Container(
          color: SentinelColors.surface,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Row(
            children: [
              Expanded(
                child: _Stat(
                  label: '오늘 최대 인원',
                  value: '${snapshot.peakPeople}',
                  unit: '명',
                  emphasize: false,
                ),
              ),
              Container(width: 1, height: 34, color: SentinelColors.border),
              Expanded(
                child: _Stat(
                  label: '오늘 최고 PM10',
                  value: '${snapshot.maxPm10}',
                  unit: 'µg/m³',
                  emphasize: snapshot.maxPm10 >= AirKorea.pm10Watch,
                ),
              ),
            ],
          ),
        ),
        const Divider(),
        Container(
          color: SentinelColors.surface,
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
          child: TrendChart(
            buckets: snapshot.buckets,
            height: chartHeight * 0.8,
          ),
        ),
        const Divider(),
        Container(
          color: SentinelColors.surface,
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
          // 거치형은 SQLite 로만 그린다 — 서버 요약에 인원/체류가 아직 없다.
          child: _MeasuredAt(at: latest.ts, source: DashboardSource.local),
        ),
      ],
    );
  }
}

/// 스크롤 안에 끼워 넣는 안내. 화면 전체를 잡아먹는 [_Message] 와 달리
/// 아래에 거치형 구역이 이어질 자리를 남긴다.
class _InlineMessage extends StatelessWidget {
  const _InlineMessage({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: SentinelColors.surface,
      padding: const EdgeInsets.fromLTRB(24, 28, 24, 28),
      child: Column(
        children: [
          Icon(icon, size: 30, color: SentinelColors.textMuted),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 13,
              color: SentinelColors.textSecondary,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.data});

  final DashboardData data;

  @override
  Widget build(BuildContext context) {
    final parts = [
      if (data.device.siteName != null) data.device.siteName!,
      _syncLabel(data.device.lastSyncAt),
    ];

    return Container(
      color: SentinelColors.surface,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Row(
        children: [
          // 기기 ID 는 화면 맨 위 선택 줄이 보여준다 — 여기서 또 쓰지 않는다.
          Expanded(
            child: Text(
              parts.join(' · '),
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                color: SentinelColors.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 12),
          StatusBadge(alertLevel: data.alertLevel, grade: data.currentGrade),
        ],
      ),
    );
  }
}

/// 현재 값 두 개. 화면에서 가장 먼저 읽혀야 하는 숫자다.
class _Hero extends StatelessWidget {
  const _Hero({required this.latest, required this.source});

  final Reading latest;
  final DashboardSource source;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: SentinelColors.surface,
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 18),
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _HeroValue(
                  label: 'PM2.5',
                  value: latest.pm25,
                  accent: SentinelColors.pm25,
                  grade: AirKorea.gradePm25(latest.pm25),
                ),
              ),
              Container(width: 1, height: 66, color: SentinelColors.border),
              Expanded(
                child: _HeroValue(
                  label: 'PM10',
                  value: latest.pm10,
                  accent: SentinelColors.pm10,
                  grade: AirKorea.gradePm10(latest.pm10),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // 이 값이 언제 측정된 건지. 방금 받아온 데이터인지 어제 것인지를
          // 이 줄 하나로 구분한다.
          _MeasuredAt(at: latest.ts, source: source),
        ],
      ),
    );
  }
}

/// 마지막 측정 시각 + 데이터 출처.
class _MeasuredAt extends StatelessWidget {
  const _MeasuredAt({required this.at, required this.source});

  final DateTime at;
  final DashboardSource source;

  @override
  Widget build(BuildContext context) {
    final local = at.toLocal();
    final now = DateTime.now();
    final diff = now.difference(local);
    final isToday =
        local.year == now.year &&
        local.month == now.month &&
        local.day == now.day;

    final when = switch (diff) {
      _ when diff.isNegative || diff.inMinutes < 2 => '방금 측정',
      _ when diff.inMinutes < 60 => '${diff.inMinutes}분 전 측정',
      _ when isToday => '${DateFormat('HH:mm').format(local)} 측정',
      _ => '${DateFormat('M월 d일 HH:mm').format(local)} 측정',
    };

    // 3분 넘게 지난 값은 흐리게 — 실시간이 아니라는 신호.
    final fresh = diff.inMinutes < 3;

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: fresh ? SentinelColors.okFg : SentinelColors.textMuted,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          when,
          style: TextStyle(
            fontSize: 12,
            fontWeight: fresh ? FontWeight.w600 : FontWeight.w400,
            color: fresh
                ? SentinelColors.okFg
                : SentinelColors.textSecondary,
          ),
        ),
        const SizedBox(width: 8),
        Icon(
          source == DashboardSource.remote ? Icons.cloud_done : Icons.cloud_off,
          size: 12,
          color: SentinelColors.textMuted,
        ),
        const SizedBox(width: 3),
        Text(
          source.label,
          style: const TextStyle(
            fontSize: 11,
            color: SentinelColors.textMuted,
          ),
        ),
      ],
    );
  }
}

class _HeroValue extends StatelessWidget {
  const _HeroValue({
    required this.label,
    required this.value,
    required this.accent,
    required this.grade,
  });

  final String label;
  final int value;
  final Color accent;
  final AirGrade grade;

  @override
  Widget build(BuildContext context) {
    final bad = grade.index >= AirGrade.bad.index;

    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: SentinelColors.textSecondary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        // PM10 은 세 자리(214)·네 자리도 나온다. 폭이 모자라면 넘치지 말고
        // 줄어들어야 한다 — 폰 반쪽 폭에 46pt 세 자리는 안 들어간다.
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                '$value',
                style: TextStyle(
                  fontSize: 46,
                  fontWeight: FontWeight.w700,
                  height: 1.0,
                  letterSpacing: -1,
                  color: bad
                      ? SentinelColors.dangerFg
                      : SentinelColors.textPrimary,
                ),
              ),
              const SizedBox(width: 5),
              const Text(
                'µg/m³',
                style: TextStyle(
                  fontSize: 12,
                  color: SentinelColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Text(
          grade.label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: grade.fg,
          ),
        ),
      ],
    );
  }
}

/// 오늘 누적 지표. 현재 값보다 한 단계 작게 둔다.
class _SecondaryStats extends StatelessWidget {
  const _SecondaryStats({required this.data});

  final DashboardData data;

  @override
  Widget build(BuildContext context) {
    final exceedHours = data.exceedDuration.inMinutes / 60;

    return Container(
      color: SentinelColors.surface,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Expanded(
            child: _Stat(
              label: '오늘 최고 PM10',
              value: '${data.todayMaxPm10}',
              unit: 'µg/m³',
              emphasize: data.todayMaxPm10 >= AirKorea.pm10Watch,
            ),
          ),
          Container(width: 1, height: 34, color: SentinelColors.border),
          Expanded(
            child: _Stat(
              label: '기준 초과',
              value: exceedHours.toStringAsFixed(1),
              unit: '시간',
              emphasize: exceedHours > 0,
            ),
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({
    required this.label,
    required this.value,
    required this.unit,
    required this.emphasize,
  });

  final String label;
  final String value;
  final String unit;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 11,
            color: SentinelColors.textSecondary,
          ),
        ),
        const SizedBox(height: 5),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              value,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                height: 1.1,
                color: emphasize
                    ? SentinelColors.dangerFg
                    : SentinelColors.textPrimary,
              ),
            ),
            const SizedBox(width: 4),
            Text(
              unit,
              style: const TextStyle(
                fontSize: 11,
                color: SentinelColors.textSecondary,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _Alerts extends StatelessWidget {
  const _Alerts({required this.alerts});

  final List<AlertEvent> alerts;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: SentinelColors.surface,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '경보 이력',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: SentinelColors.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          ...alerts.take(3).map((e) => _AlertRow(event: e)),
        ],
      ),
    );
  }
}

class _AlertRow extends StatelessWidget {
  const _AlertRow({required this.event});

  final AlertEvent event;

  @override
  Widget build(BuildContext context) {
    final h = event.duration.inHours;
    final m = event.duration.inMinutes % 60;
    final span = h > 0 ? '$h시간 $m분' : '$m분';

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.warning_amber_rounded,
            size: 15,
            color: SentinelColors.textMuted,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '${DateFormat('HH:mm').format(event.peakAt)} '
              'PM10 ${event.peakPm10} µg/m³ · $span 주의보 기준 초과',
              style: const TextStyle(
                fontSize: 12,
                color: SentinelColors.textSecondary,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({
    required this.icon,
    required this.text,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: SentinelColors.textMuted),
            const SizedBox(height: 14),
            Text(
              text,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: SentinelColors.textSecondary,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 18),
            if (onAction != null)
              FilledButton(onPressed: onAction, child: Text(actionLabel ?? '')),
          ],
        ),
      ),
    );
  }
}
