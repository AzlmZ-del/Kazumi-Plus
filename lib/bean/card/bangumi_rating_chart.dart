import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';

class BangumiRatingChart extends StatefulWidget {
  const BangumiRatingChart({
    super.key,
    required this.bangumiItem,
    this.personalRating,
  });

  final BangumiItem bangumiItem;
  final int? personalRating;

  @override
  State<BangumiRatingChart> createState() => _BangumiRatingChartState();
}

class _BangumiRatingChartState extends State<BangumiRatingChart> {
  int touchedIndex = -1;

  @override
  Widget build(BuildContext context) {
    final item = widget.bangumiItem;
    final personal = widget.personalRating;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final counts = List.generate(
      10,
      (i) => i < item.votesCount.length ? item.votesCount[i] : 0,
    );
    final total = item.votes;
    final maxCount = counts.reduce((a, b) => a > b ? a : b);
    final chartMaxY = maxCount <= 0 ? 1.0 : maxCount * 1.24;
    return LayoutBuilder(
      builder: (context, constraints) {
        final slot = constraints.maxWidth / 10;
        final barWidth = (slot * 0.6).clamp(5.0, 20.0).toDouble();
        final countFontSize = (slot * 0.42).clamp(6.5, 9.0).toDouble();
        final percentFontSize = (slot * 0.34).clamp(5.5, 7.5).toDouble();
        final axisStyle = TextStyle(
          fontSize: countFontSize,
          color: colors.onSurfaceVariant,
        );
        return BarChart(
          duration: const Duration(milliseconds: 80),
          BarChartData(
            maxY: chartMaxY,
            borderData: FlBorderData(show: false),
            gridData: FlGridData(show: false),
            barTouchData: BarTouchData(
              touchCallback: (FlTouchEvent event, barTouchResponse) {
                setState(() {
                  touchedIndex = event.isInterestedForInteractions
                      ? barTouchResponse?.spot?.touchedBarGroupIndex ?? -1
                      : -1;
                });
              },
              touchTooltipData: BarTouchTooltipData(
                getTooltipColor: (_) => colors.inverseSurface,
                getTooltipItem: (group, groupIndex, rod, rodIndex) {
                  final count = counts[groupIndex];
                  final percentage = total > 0 ? count / total * 100 : 0.0;
                  return BarTooltipItem(
                    '${percentage.toStringAsFixed(1)}% ($count人)',
                    TextStyle(color: colors.onInverseSurface),
                  );
                },
              ),
            ),
            barGroups: List<BarChartGroupData>.generate(
              10,
              (i) => BarChartGroupData(
                x: i + 1,
                barRods: [
                  BarChartRodData(
                    toY: counts[i].toDouble(),
                    color: touchedIndex == i
                        ? colors.primary
                        : personal == i + 1
                            ? colors.tertiary
                            : theme.disabledColor,
                    width: barWidth,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(3),
                    ),
                    label: BarChartRodLabel(
                      show: counts[i] > 0,
                      text: '${counts[i]}',
                      offset: const Offset(0, 4),
                      style: axisStyle.copyWith(
                        fontWeight: FontWeight.w600,
                        color: colors.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            titlesData: FlTitlesData(
              bottomTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize:
                      (countFontSize * 1.8 + percentFontSize * 1.5 + 8)
                          .clamp(30.0, 46.0)
                          .toDouble(),
                  getTitlesWidget: (value, meta) {
                    final score = value.toInt();
                    final scoreText = Text(
                      '$score${personal == score ? '★' : ''}',
                      style: axisStyle,
                    );
                    if (score < 1 || score > counts.length) {
                      return SideTitleWidget(
                        meta: meta,
                        space: 10,
                        child: scoreText,
                      );
                    }
                    final percentage =
                        total > 0 ? counts[score - 1] / total * 100 : 0.0;
                    return SideTitleWidget(
                      meta: meta,
                      space: 6,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${percentage.toStringAsFixed(1)}%',
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.visible,
                            style: TextStyle(
                              fontSize: percentFontSize,
                              height: 1.1,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 2),
                          scoreText,
                        ],
                      ),
                    );
                  },
                ),
              ),
              topTitles: const AxisTitles(),
              leftTitles: const AxisTitles(),
              rightTitles: const AxisTitles(),
            ),
          ),
        );
      },
    );
  }
}
