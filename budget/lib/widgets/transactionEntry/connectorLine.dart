import 'dart:math' as math;

import 'package:budget/colors.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

// The connector's colour: opaque, so the strokes of adjoining rows meet without darker overlaps.
Color connectorColor(BuildContext context) => Color.alphaBlend(
  getColor(context, "textInactive").withOpacity(0.35),
  Theme.of(context).colorScheme.background,
);

Paint _connectorPaint(Color color) => Paint()
  ..color = color
  ..strokeWidth = 1.5
  ..style = PaintingStyle.stroke
  ..strokeCap = StrokeCap.round;

// Draws a straight piece of a connector at `x`.
void drawConnectorLine(Canvas canvas, Color color, double x, double top, double bottom) =>
    canvas.drawLine(Offset(x, top), Offset(x, bottom), _connectorPaint(color));

// Draws a connector that comes from the top at `x` and turns at `y` in a rounded elbow to `end`.
void drawConnectorElbow(Canvas canvas, Color color, double x, double y, double end) {
  double radius = end > x ? 8 : -8;
  canvas.drawPath(
    Path()
      ..moveTo(x, 0)
      ..lineTo(x, y - radius.abs())
      ..quadraticBezierTo(x, y, x + radius, y)
      ..lineTo(end, y),
    _connectorPaint(color),
  );
}

// Marks what the line of LinkedRowLine goes around in a row: first the icon that it starts or ends at, then what
// stands below the icon.
class RowLineMark extends SingleChildRenderObjectWidget {
  const RowLineMark({required super.child, super.key});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderRowLineMark();
}

class _RenderRowLineMark extends RenderProxyBox {}

enum LinkedRowPart {
  // The row that the others are linked to.
  main,
  linked,
  lastLinked,
}

// Draws the line that hangs linked rows, such as a refund, from the row that they are linked to: from the bottom of the
// icon of the main row, down past the linked ones, and into an elbow at the middle of the icon of each.
//
// Looks the icon up while it paints. A row that shows its actions is higher than its first line, and a row that
// collapses is lower, so the height of the row doesn't tell where the icon stands.
class LinkedRowLine extends SingleChildRenderObjectWidget {
  const LinkedRowLine({
    required this.part,
    required this.start,
    required super.child,
    super.key,
  });

  final LinkedRowPart part;
  // The distance of the line from the start edge of the row.
  final double start;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderLinkedRowLine(
        part,
        start,
        connectorColor(context),
        Directionality.of(context),
      );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderLinkedRowLine).update(
        part,
        start,
        connectorColor(context),
        Directionality.of(context),
      );
}

class _RenderLinkedRowLine extends RenderProxyBox {
  _RenderLinkedRowLine(this.part, this.start, this.color, this.textDirection);

  LinkedRowPart part;
  double start;
  Color color;
  TextDirection textDirection;

  void update(LinkedRowPart part, double start, Color color, TextDirection textDirection) {
    if (part == this.part &&
        start == this.start &&
        color == this.color &&
        textDirection == this.textDirection) {
      return;
    }
    this.part = part;
    this.start = start;
    this.color = color;
    this.textDirection = textDirection;
    markNeedsPaint();
  }

  // Returns where the marks of the row are, in the order of the row.
  List<Rect> _marks() {
    List<Rect> marks = [];
    void visit(RenderObject object) {
      if (object is _RenderRowLineMark) {
        marks.add(MatrixUtils.transformRect(object.getTransformTo(this), Offset.zero & object.size));
      } else {
        object.visitChildren(visit);
      }
    }

    visitChildren(visit);
    return marks;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (size.isEmpty) return;
    List<Rect> marks = _marks();
    bool leftToRight = textDirection == TextDirection.ltr;
    double x = leftToRight ? start : size.width - start;
    Canvas canvas = context.canvas;
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    // Cuts the line off with the row while the row collapses. The round ends reach into the rows above and below.
    canvas.clipRect((Offset.zero & size).inflate(0.75));
    if (part == LinkedRowPart.main) {
      if (marks.isNotEmpty) _paintAround(canvas, x, marks);
    } else {
      if (part == LinkedRowPart.linked) drawConnectorLine(canvas, color, x, 0, size.height);
      Rect icon = marks.isEmpty
          ? Rect.fromCenter(center: Offset(x + (leftToRight ? 38.5 : -38.5), size.height / 2), width: 30, height: 30)
          : marks.first;
      drawConnectorElbow(canvas, color, x, icon.center.dy, leftToRight ? icon.left - 2 : icon.right + 2);
    }
    canvas.restore();
  }

  // Draws the line from the bottom of the icon to the end of the row, and leaves out what stands in its way.
  void _paintAround(Canvas canvas, double x, List<Rect> marks) {
    double y = marks.first.bottom;
    for (Rect mark in marks.skip(1)) {
      if (x < mark.left || x > mark.right) continue;
      if (mark.top > y) drawConnectorLine(canvas, color, x, y, mark.top);
      y = math.max(y, mark.bottom);
    }
    if (y < size.height) drawConnectorLine(canvas, color, x, y, size.height);
  }
}
