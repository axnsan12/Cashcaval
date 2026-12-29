import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/widgets/pieChart.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

/// One coloured part of a [StackedBarRow].
class StackedBarSegment {
  const StackedBarSegment({
    required this.key,
    required this.value,
    required this.color,
    required this.label,
  });

  final String key;
  final double value;
  final Color color;
  final String label;
}

/// One horizontal bar of a [StackedBarGraph], drawn after [leading].
class StackedBarRow {
  const StackedBarRow({
    required this.key,
    required this.segments,
    this.leading,
  });

  final String key;
  final List<StackedBarSegment> segments;
  final Widget? leading;

  double get total =>
      segments.fold(0.0, (double sum, segment) => sum + segment.value.abs());
}

/// Returns the total of the longest of [rows].
double stackedBarPeak(List<StackedBarRow> rows) =>
    rows.fold(0.0, (double peak, row) => max(peak, row.total));

/// Returns the values the amount axis labels: zero, then one value per
/// interval up to, but not including, [maxValue].
List<double> stackedBarAxisValues(double maxValue, {int intervals = 4}) {
  if (maxValue <= 0 || intervals <= 0) return [0];
  return [for (int i = 0; i < intervals; i++) maxValue * i / intervals];
}

/// Returns the share of [value] in [total] as a percentage, or 0 when [total]
/// is 0.
double stackedBarPercent(double value, double total) {
  if (total == 0) return 0;
  return value.abs() / total.abs() * 100;
}

/// Builds one segment per category of [data] with a non-zero total. The
/// segments keep the pie chart's order and colours, so a bar and a pie of the
/// same data match.
List<StackedBarSegment> categoryStackedBarSegments(
  BuildContext context,
  List<CategoryWithTotal> data,
) {
  List<CategoryWithTotal> nonZero = data
      .where((CategoryWithTotal c) => c.total != 0)
      .toList();
  return [
    for (int i = 0; i < nonZero.length; i++)
      StackedBarSegment(
        key: nonZero[i].category.categoryPk,
        value: nonZero[i].total.abs(),
        color: categoryPieSectionColor(context, nonZero, i),
        label: nonZero[i].category.name,
      ),
  ];
}

/// Returns the key used to find the segment [segmentKey] of the row [rowKey]
/// in the widget tree.
ValueKey<String> stackedBarSegmentKey(String rowKey, String segmentKey) =>
    ValueKey("stacked-bar-segment-" + rowKey + "-" + segmentKey);

/// Draws each row of [rows] as a horizontal bar split into its segments, on a
/// shared amount axis. The longest row spans the full width. Rows with a zero
/// total are left out, and the graph takes no space when every row is empty.
///
/// The segment named by [selectedRowKey] and [selectedSegmentKey] is drawn in
/// a lighter tone, with a label above it that shows its name and its share of
/// the row.
class StackedBarGraph extends StatelessWidget {
  const StackedBarGraph({
    required this.rows,
    required this.axisLabel,
    this.selectedRowKey,
    this.selectedSegmentKey,
    this.onSegmentTap,
    this.barHeight = 20,
    this.rowSpacing = 12,
    this.leadingWidth = 28,
    super.key,
  });

  final List<StackedBarRow> rows;
  final String Function(double value) axisLabel;
  final String? selectedRowKey;
  final String? selectedSegmentKey;
  final void Function(StackedBarRow row, StackedBarSegment segment)?
  onSegmentTap;
  final double barHeight;
  final double rowSpacing;
  final double leadingWidth;

  static const double axisGap = 8;
  static const double axisHeight = 18;

  @override
  Widget build(BuildContext context) {
    List<StackedBarRow> shownRows = rows
        .where((StackedBarRow row) => row.total > 0)
        .toList();
    if (shownRows.isEmpty) return SizedBox.shrink();

    double maxValue = shownRows
        .map((StackedBarRow row) => row.total)
        .reduce(max);
    List<double> axisValues = stackedBarAxisValues(maxValue);
    double barsHeight =
        shownRows.length * barHeight + (shownRows.length - 1) * rowSpacing;
    double height = barsHeight + axisGap + axisHeight;
    bool rtl = Directionality.of(context) == TextDirection.rtl;
    Offset centerOnStart = Offset(rtl ? 0.5 : -0.5, 0);

    return LayoutBuilder(
      builder: (context, constraints) {
        double trackWidth = max(0.0, constraints.maxWidth - leadingWidth);
        List<Widget> children = [
          PositionedDirectional(
            start: leadingWidth,
            top: -rowSpacing / 2,
            width: trackWidth,
            height: barsHeight + rowSpacing,
            child: CustomPaint(
              painter: _StackedBarGridPainter(
                fractions: [
                  for (double value in axisValues) value / maxValue,
                  1,
                ],
                color: getColor(context, "black").withValues(alpha: 0.12),
                rtl: rtl,
              ),
            ),
          ),
        ];
        Widget? tooltip;

        for (int i = 0; i < shownRows.length; i++) {
          StackedBarRow row = shownRows[i];
          double top = i * (barHeight + rowSpacing);
          double rowWidth = trackWidth * row.total / maxValue;
          if (row.leading != null)
            children.add(
              PositionedDirectional(
                start: 0,
                top: top,
                width: leadingWidth,
                height: barHeight,
                child: Center(child: row.leading),
              ),
            );
          children.add(
            PositionedDirectional(
              start: leadingWidth,
              top: top,
              width: rowWidth,
              height: barHeight,
              child: _StackedBar(
                row: row,
                width: rowWidth,
                selectedSegmentKey: row.key == selectedRowKey
                    ? selectedSegmentKey
                    : null,
                onSegmentTap: onSegmentTap,
              ),
            ),
          );

          if (row.key != selectedRowKey) continue;
          double offset = 0;
          for (StackedBarSegment segment in row.segments) {
            double segmentWidth = rowWidth * segment.value.abs() / row.total;
            if (segment.key == selectedSegmentKey) {
              tooltip = PositionedDirectional(
                start: leadingWidth + offset + segmentWidth / 2,
                bottom: height - top + 6,
                child: FractionalTranslation(
                  translation: centerOnStart,
                  child: IgnorePointer(
                    child: _StackedBarTooltip(
                      label: segment.label,
                      percent: convertToPercent(
                        stackedBarPercent(segment.value, row.total),
                      ),
                    ),
                  ),
                ),
              );
            }
            offset += segmentWidth;
          }
        }

        for (double value in axisValues) {
          children.add(
            PositionedDirectional(
              start: leadingWidth + trackWidth * value / maxValue,
              top: barsHeight + axisGap,
              child: FractionalTranslation(
                translation: centerOnStart,
                child: TextFont(
                  text: axisLabel(value),
                  fontSize: 13,
                  maxLines: 1,
                  textColor: getColor(context, "textLight"),
                ),
              ),
            ),
          );
        }
        if (tooltip != null) children.add(tooltip);

        return SizedBox(
          height: height,
          child: Stack(clipBehavior: Clip.none, children: children),
        );
      },
    );
  }
}

class _StackedBar extends StatelessWidget {
  const _StackedBar({
    required this.row,
    required this.width,
    required this.selectedSegmentKey,
    required this.onSegmentTap,
  });

  final StackedBarRow row;
  final double width;
  final String? selectedSegmentKey;
  final void Function(StackedBarRow row, StackedBarSegment segment)?
  onSegmentTap;

  @override
  Widget build(BuildContext context) {
    double offset = 0;
    List<Widget> segments = [];
    for (StackedBarSegment segment in row.segments) {
      double segmentWidth = width * segment.value.abs() / row.total;
      bool selected = segment.key == selectedSegmentKey;
      segments.add(
        PositionedDirectional(
          start: offset,
          top: 0,
          bottom: 0,
          width: segmentWidth,
          child: GestureDetector(
            key: stackedBarSegmentKey(row.key, segment.key),
            behavior: HitTestBehavior.opaque,
            onTap: onSegmentTap == null
                ? null
                : () => onSegmentTap!(row, segment),
            child: AnimatedContainer(
              duration: Duration(milliseconds: 250),
              color: selected
                  ? dynamicPastel(
                      context,
                      segment.color,
                      amount: 0.35,
                      inverse: true,
                    )
                  : segment.color,
            ),
          ),
        ),
      );
      offset += segmentWidth;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Stack(children: segments),
    );
  }
}

class _StackedBarTooltip extends StatelessWidget {
  const _StackedBarTooltip({required this.label, required this.percent});

  final String label;
  final String percent;

  @override
  Widget build(BuildContext context) {
    Color textColor = Theme.of(context).colorScheme.onSecondaryContainer;
    return Container(
      constraints: BoxConstraints(maxWidth: 180),
      padding: EdgeInsetsDirectional.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextFont(
            text: label,
            fontSize: 13,
            fontWeight: FontWeight.bold,
            textColor: textColor,
            maxLines: 1,
            textAlign: TextAlign.center,
          ),
          TextFont(
            text: percent,
            fontSize: 13,
            fontWeight: FontWeight.bold,
            textColor: textColor,
            maxLines: 1,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

/// Paints a dotted vertical line at each of [fractions] of the width.
class _StackedBarGridPainter extends CustomPainter {
  _StackedBarGridPainter({
    required this.fractions,
    required this.color,
    required this.rtl,
  });

  final List<double> fractions;
  final Color color;
  final bool rtl;

  @override
  void paint(Canvas canvas, Size size) {
    Paint paint = Paint()..color = color;
    for (double fraction in fractions) {
      double x = size.width * (rtl ? 1 - fraction : fraction);
      for (double y = 1; y < size.height; y += 6) {
        canvas.drawCircle(Offset(x, y), 1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _StackedBarGridPainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.rtl != rtl ||
        listEquals(oldDelegate.fractions, fractions) == false;
  }
}
