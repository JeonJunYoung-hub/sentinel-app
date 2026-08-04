import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../data/air_quality.dart';
import '../data/reading_repository.dart';
import '../theme.dart';

/// 월간 리포트 본문. 데이터만 주면 그려지므로 위젯 테스트로 검증한다.
class MonthlyReportView extends StatelessWidget {
  const MonthlyReportView({super.key, required this.report});

  final MonthlyReport report;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final chartHeight = (constraints.maxHeight * 0.30).clamp(180.0, 300.0);

        // 계측 화면과 같은 이유로 폭을 제한하지 않는다.
        return ColoredBox(
          color: SentinelColors.surface,
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _Summary(report: report),
                  const Divider(),
                  Container(
                    color: SentinelColors.surface,
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const _SectionTitle('일별 최고 PM10'),
                        const SizedBox(height: 12),
                        DailyMaxChart(
                          days: report.days,
                          height: chartHeight,
                        ),
                      ],
                    ),
                  ),
                  const Divider(),
                  _AlertHistory(alerts: report.alerts),
                  const Divider(),
                  _DailyTable(days: report.days),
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

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: const TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      color: SentinelColors.textSecondary,
    ),
  );
}

class _Summary extends StatelessWidget {
  const _Summary({required this.report});

  final MonthlyReport report;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: SentinelColors.surface,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                DateFormat('yyyy년 M월').format(report.month),
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '측정 ${report.days.length}일',
                style: const TextStyle(
                  fontSize: 12,
                  color: SentinelColors.textSecondary,
                ),
              ),
              const Spacer(),
              if (report.alertLevel != AirAlertLevel.none)
                _Pill(
                  label: report.alertLevel.label!,
                  fg: report.alertLevel == AirAlertLevel.alert
                      ? SentinelColors.dangerFg
                      : SentinelColors.warnFg,
                  bg: report.alertLevel == AirAlertLevel.alert
                      ? SentinelColors.dangerBg
                      : SentinelColors.warnBg,
                ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _Stat(
                  label: '최고 PM10',
                  value: '${report.maxPm10}',
                  unit: 'µg/m³',
                  emphasize: report.maxPm10 >= AirKorea.pm10Watch,
                ),
              ),
              const _VLine(),
              Expanded(
                child: _Stat(
                  label: '기준 초과',
                  value: '${report.exceedDays}',
                  unit: '일',
                  emphasize: report.exceedDays > 0,
                ),
              ),
              const _VLine(),
              Expanded(
                child: _Stat(
                  label: '초과 시간',
                  value: '${report.exceedHours}',
                  unit: '시간',
                  emphasize: report.exceedHours > 0,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _Stat(
                  label: '일평균 PM2.5',
                  value: report.avgPm25.toStringAsFixed(1),
                  unit: 'µg/m³',
                  emphasize: false,
                ),
              ),
              const _VLine(),
              Expanded(
                child: _Stat(
                  label: '일평균 PM10',
                  value: report.avgPm10.toStringAsFixed(1),
                  unit: 'µg/m³',
                  emphasize: false,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _VLine extends StatelessWidget {
  const _VLine();

  @override
  Widget build(BuildContext context) =>
      Container(width: 1, height: 34, color: SentinelColors.border);
}

class _Pill extends StatelessWidget {
  const _Pill({required this.label, required this.fg, required this.bg});

  final String label;
  final Color fg;
  final Color bg;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      label,
      style: TextStyle(
        color: fg,
        fontSize: 12,
        fontWeight: FontWeight.w600,
        height: 1.2,
      ),
    ),
  );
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
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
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
        ),
      ],
    );
  }
}

/// 일별 최고 PM10 막대. 주의보 기준을 넘은 날은 색으로 구분한다.
class DailyMaxChart extends StatelessWidget {
  const DailyMaxChart({super.key, required this.days, this.height});

  final List<DayBucket> days;
  final double? height;

  @override
  Widget build(BuildContext context) {
    if (days.isEmpty) {
      return SizedBox(
        height: height ?? 200,
        child: const Center(
          child: Text(
            '이 달에 수집된 데이터가 없습니다',
            style: TextStyle(color: SentinelColors.textMuted, fontSize: 13),
          ),
        ),
      );
    }

    final peak = days
        .map((d) => d.maxPm10.toDouble())
        .fold<double>(AirKorea.pm10Watch.toDouble(), (a, b) => a > b ? a : b);
    // 주의보 기준선이 항상 보이도록 여유를 두고 50 단위로 올림한다.
    final maxY = ((peak * 1.12) / 50).ceil() * 50.0;

    return SizedBox(
      height: height ?? 200,
      child: BarChart(
        BarChartData(
          minY: 0,
          maxY: maxY,
          alignment: BarChartAlignment.spaceBetween,
          barTouchData: BarTouchData(
            touchTooltipData: BarTouchTooltipData(
              getTooltipItem: (group, _, rod, _) {
                final day = days[group.x];
                return BarTooltipItem(
                  '${DateFormat('M월 d일').format(day.day)}\n',
                  const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                  children: [
                    TextSpan(
                      text:
                          '최고 ${day.maxPm10} · 평균 ${day.avgPm10.toStringAsFixed(0)} µg/m³',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          gridData: FlGridData(
            show: true,
            drawVerticalLine: false,
            horizontalInterval: 50,
            getDrawingHorizontalLine: (_) =>
                const FlLine(color: Color(0xFFEDEBE6), strokeWidth: 1),
          ),
          borderData: FlBorderData(
            show: true,
            border: const Border(
              bottom: BorderSide(color: SentinelColors.border),
            ),
          ),
          extraLinesData: ExtraLinesData(
            horizontalLines: [
              HorizontalLine(
                y: AirKorea.pm10Watch.toDouble(),
                color: SentinelColors.threshold,
                strokeWidth: 1,
                dashArray: [4, 3],
              ),
            ],
          ),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(),
            rightTitles: const AxisTitles(),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 34,
                interval: 50,
                getTitlesWidget: (value, meta) => value % 50 == 0
                    ? Text(
                        '${value.toInt()}',
                        style: const TextStyle(
                          fontSize: 10,
                          color: SentinelColors.textMuted,
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 22,
                getTitlesWidget: (value, meta) {
                  final i = value.toInt();
                  if (i < 0 || i >= days.length) return const SizedBox.shrink();
                  // 날이 많으면 5일 간격으로만 라벨을 단다.
                  final step = days.length > 12 ? 5 : 1;
                  final dayOfMonth = days[i].day.day;
                  if (dayOfMonth % step != 0) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '$dayOfMonth',
                      style: const TextStyle(
                        fontSize: 10,
                        color: SentinelColors.textMuted,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          barGroups: [
            for (var i = 0; i < days.length; i++)
              BarChartGroupData(
                x: i,
                barRods: [
                  BarChartRodData(
                    toY: days[i].maxPm10.toDouble(),
                    width: days.length > 20 ? 5 : 9,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(2),
                    ),
                    color: days[i].exceeded
                        ? SentinelColors.dangerFg
                        : SentinelColors.pm10,
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _AlertHistory extends StatelessWidget {
  const _AlertHistory({required this.alerts});

  final List<AlertEvent> alerts;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: SentinelColors.surface,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SectionTitle('주의보·경보 발령 이력'),
          const SizedBox(height: 10),
          if (alerts.isEmpty)
            const Text(
              '이 달에는 발령 기준을 넘은 구간이 없습니다.',
              style: TextStyle(
                fontSize: 12,
                color: SentinelColors.textMuted,
              ),
            )
          else
            ...alerts.map(
              (e) => Padding(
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
                        '${DateFormat('M월 d일 HH:mm').format(e.peakAt)} '
                        'PM10 ${e.peakPm10} µg/m³ · '
                        '${e.duration.inHours}시간 지속',
                        style: const TextStyle(
                          fontSize: 12,
                          color: SentinelColors.textSecondary,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DailyTable extends StatelessWidget {
  const _DailyTable({required this.days});

  final List<DayBucket> days;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: SentinelColors.surface,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SectionTitle('일평균'),
          const SizedBox(height: 10),
          const _TableRow(
            day: '날짜',
            pm25: 'PM2.5',
            pm10: 'PM10',
            max: '최고',
            header: true,
          ),
          const SizedBox(height: 4),
          for (final d in days)
            _TableRow(
              day: DateFormat('M/d').format(d.day),
              pm25: d.avgPm25.toStringAsFixed(0),
              pm10: d.avgPm10.toStringAsFixed(0),
              max: '${d.maxPm10}',
              emphasize: d.exceeded,
            ),
        ],
      ),
    );
  }
}

class _TableRow extends StatelessWidget {
  const _TableRow({
    required this.day,
    required this.pm25,
    required this.pm10,
    required this.max,
    this.header = false,
    this.emphasize = false,
  });

  final String day;
  final String pm25;
  final String pm10;
  final String max;
  final bool header;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: header ? 11 : 12,
      fontWeight: header ? FontWeight.w600 : FontWeight.w400,
      color: header
          ? SentinelColors.textSecondary
          : SentinelColors.textPrimary,
    );
    final maxStyle = style.copyWith(
      fontWeight: emphasize ? FontWeight.w700 : style.fontWeight,
      color: emphasize ? SentinelColors.dangerFg : style.color,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(width: 56, child: Text(day, style: style)),
          Expanded(child: Text(pm25, style: style, textAlign: TextAlign.end)),
          Expanded(child: Text(pm10, style: style, textAlign: TextAlign.end)),
          Expanded(child: Text(max, style: maxStyle, textAlign: TextAlign.end)),
        ],
      ),
    );
  }
}
