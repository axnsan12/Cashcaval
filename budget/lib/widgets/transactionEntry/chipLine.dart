import 'dart:math' as math;

import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart' show TransactionTag;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// The most chips a line shows. A "+N" chip counts the others.
const int maxChipsPerLine = 4;

/// The gap between two chip lines, the same as between two chips.
const double chipLineGap = 3;

/// The narrowest a chip gets beside a "+N" chip: room for its icon and a few letters.
const double minShrunkChipWidth = 60;

/// The narrowest line that shows a chip. A chip's margin, padding and icon need this much room.
const double minChipLineWidth = 32;

/// Returns the chip lines of a list row: [chips], and [labels] under them. A line without chips takes
/// no room.
List<Widget> chipLines(List<Widget> chips, List<Widget> labels) => [
      if (chips.isNotEmpty) ChipLine(chips: chips),
      if (chips.isNotEmpty && labels.isNotEmpty) const SizedBox(height: chipLineGap),
      if (labels.isNotEmpty) ChipLine(chips: labels),
    ];

/// Draws the chips of a list row on one line, each at its natural width.
///
/// Shows the first [maxChipsPerLine] chips, or fewer when they don't fit, then a neutral "+N" chip that
/// counts the others. When not even one chip fits beside the "+N" chip, the first one shrinks and its
/// text ends in an ellipsis. Where it would get narrower than [minShrunkChipWidth], the "+N" chip stands
/// alone and counts every chip. A line too short even for that stays empty, so nothing is ever drawn
/// past its end. A chip without content, such as one that waits for its name, takes no space and is not
/// counted.
class ChipLine extends StatelessWidget {
  const ChipLine({required this.chips, super.key});
  final List<Widget> chips;

  @override
  Widget build(BuildContext context) {
    return _ChipLineLayout(
      textDirection: Directionality.of(context),
      children: [
        ...chips,
        // Only the layout knows how many chips are left out. This builder runs when the layout asks for
        // the "+N" chip, so a line whose chips all fit has none. A count of zero removes the chip.
        LayoutBuilder(
          builder: (context, constraints) {
            int count = (constraints as _CounterConstraints).count;
            return count == 0
                ? const SizedBox.shrink()
                : TransactionTag(color: Colors.grey, name: "+$count");
          },
        ),
      ],
    );
  }
}

// Tells the "+N" chip what to count, and lets it take the width it needs.
class _CounterConstraints extends BoxConstraints {
  const _CounterConstraints(this.count);
  final int count;

  @override
  bool operator ==(Object other) => other is _CounterConstraints && other.count == count;

  @override
  int get hashCode => count.hashCode;
}

// Lays out its children on one line. The last child is the "+N" chip.
class _ChipLineLayout extends MultiChildRenderObjectWidget {
  const _ChipLineLayout({required this.textDirection, required super.children});
  final TextDirection textDirection;

  @override
  MultiChildRenderObjectElement createElement() => _ChipLineElement(this);

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderChipLine(textDirection);

  @override
  void updateRenderObject(BuildContext context, _RenderChipLine renderObject) =>
      renderObject.textDirection = textDirection;
}

class _ChipLineElement extends MultiChildRenderObjectElement {
  _ChipLineElement(_ChipLineLayout super.widget);

  // Reports the drawn children only, so test finders skip the chips that are left out.
  @override
  void debugVisitOnstageChildren(ElementVisitor visitor) {
    List<RenderBox> line = (renderObject as _RenderChipLine)._line;
    children.where((child) => line.contains(child.renderObject)).forEach(visitor);
  }
}

class _ChipLineParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderChipLine extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ChipLineParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ChipLineParentData> {
  _RenderChipLine(this._textDirection);

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  // The children on the line, in order. The others are not drawn.
  List<RenderBox> _line = const [];

  // Every chip, without the "+N" chip.
  List<RenderBox> get _chips => getChildrenAsList()..removeLast();

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ChipLineParentData) child.parentData = _ChipLineParentData();
  }

  double _widthOf(List<RenderBox> line) => line.fold(0, (sum, child) => sum + child.size.width);

  // Returns the "+N" chip, laid out to show [count].
  RenderBox _counter(int count) =>
      lastChild!..layout(_CounterConstraints(count), parentUsesSize: true);

  // Chooses the children that go on a line of [maxWidth].
  List<RenderBox> _chooseLine(List<RenderBox> chips, double maxWidth) {
    if (chips.isEmpty || maxWidth < minChipLineWidth) return const [];
    for (int shown = math.min(chips.length, maxChipsPerLine); shown > 0; shown--) {
      List<RenderBox> line = [
        ...chips.take(shown),
        if (shown < chips.length) _counter(chips.length - shown),
      ];
      if (_widthOf(line) <= maxWidth + precisionErrorTolerance) return line;
      if (shown > 1) continue;
      // One chip is never wider than the line, so here a "+N" chip follows it.
      double room = maxWidth - line.last.size.width;
      if (room < minShrunkChipWidth) continue;
      chips.first.layout(BoxConstraints(maxWidth: room), parentUsesSize: true);
      return line;
    }
    RenderBox counter = _counter(chips.length);
    return [if (counter.size.width <= maxWidth) counter];
  }

  @override
  void performLayout() {
    double maxWidth = constraints.maxWidth;
    List<RenderBox> chips = _chips;
    for (RenderBox chip in chips) {
      chip.layout(BoxConstraints(maxWidth: maxWidth), parentUsesSize: true);
    }
    _line = _chooseLine(chips.where((chip) => !chip.size.isEmpty).toList(), maxWidth);
    // Flutter reports later changes inside a child only while each layout includes it. A "+N" chip that
    // an earlier layout asked for is therefore laid out again, as empty.
    if (!_line.contains(lastChild) && lastChild!.hasSize) _counter(0);
    size = constraints.constrain(Size(
      _widthOf(_line),
      _line.fold(0, (height, child) => math.max(height, child.size.height)),
    ));
    double start = 0;
    for (RenderBox child in _line) {
      double left =
          _textDirection == TextDirection.ltr ? start : size.width - start - child.size.width;
      (child.parentData as _ChipLineParentData).offset =
          Offset(left, (size.height - child.size.height) / 2);
      start += child.size.width;
    }
  }

  // The intrinsic sizes leave out the "+N" chip, which exists only after a layout asked for it.
  @override
  double computeMinIntrinsicWidth(double height) => 0;

  @override
  double computeMaxIntrinsicWidth(double height) => _chips
      .take(maxChipsPerLine)
      .fold(0, (sum, chip) => sum + chip.getMaxIntrinsicWidth(height));

  @override
  double computeMinIntrinsicHeight(double width) => computeMaxIntrinsicHeight(width);

  @override
  double computeMaxIntrinsicHeight(double width) => _chips.fold(
      0, (height, chip) => math.max(height, chip.getMaxIntrinsicHeight(width)));

  Offset _offsetOf(RenderBox child) => (child.parentData as _ChipLineParentData).offset;

  @override
  void paint(PaintingContext context, Offset offset) {
    for (RenderBox child in _line) {
      context.paintChild(child, offset + _offsetOf(child));
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return _line.any((child) => result.addWithPaintOffset(
          offset: _offsetOf(child),
          position: position,
          hitTest: (result, position) => child.hitTest(result, position: position),
        ));
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) => _line.forEach(visitor);
}
