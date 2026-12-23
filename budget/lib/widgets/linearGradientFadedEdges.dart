import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

// Fades the child out at its edges. The fade lowers the opacity of the child itself, so whatever is
// behind it shows through: a page, a sheet, a popup or a card, in any theme.
class LinearGradientFadedEdges extends StatelessWidget {
  const LinearGradientFadedEdges({
    required this.child,
    this.enableStart = true,
    this.enableEnd = true,
    this.enableTop = true,
    this.enableBottom = true,
    this.gradientSize = 12,
    super.key,
  });
  final Widget child;
  final bool enableStart;
  final bool enableEnd;
  final bool enableTop;
  final bool enableBottom;
  final double gradientSize;

  @override
  Widget build(BuildContext context) {
    bool ltr = Directionality.of(context) == TextDirection.ltr;
    return _FadedEdges(
      axis: Axis.vertical,
      fadeFirst: enableTop,
      fadeLast: enableBottom,
      gradientSize: gradientSize,
      child: _FadedEdges(
        axis: Axis.horizontal,
        fadeFirst: ltr ? enableStart : enableEnd,
        fadeLast: ltr ? enableEnd : enableStart,
        gradientSize: gradientSize,
        // Lets a child that is smaller than the available space keep its size and sit at the start.
        child: Stack(children: [child]),
      ),
    );
  }
}

// Fades the left and right edges, or the top and bottom ones. One gradient covers both edges of an axis.
class _FadedEdges extends SingleChildRenderObjectWidget {
  const _FadedEdges({
    required this.axis,
    required this.fadeFirst,
    required this.fadeLast,
    required this.gradientSize,
    required super.child,
  });
  final Axis axis;
  // The left or top edge.
  final bool fadeFirst;
  // The right or bottom edge.
  final bool fadeLast;
  final double gradientSize;

  @override
  _RenderFadedEdges createRenderObject(BuildContext context) =>
      _RenderFadedEdges(axis, fadeFirst, fadeLast, gradientSize);

  @override
  void updateRenderObject(
          BuildContext context, _RenderFadedEdges renderObject) =>
      renderObject.update(axis, fadeFirst, fadeLast, gradientSize);
}

// Works like RenderShaderMask, but paints the child directly while no edge fades. The mask needs an
// offscreen layer, and most rows have no fade. Turning an edge on or off keeps the child's state, such
// as its scroll position, because the widget tree stays the same.
class _RenderFadedEdges extends RenderProxyBox {
  _RenderFadedEdges(
      this._axis, this._fadeFirst, this._fadeLast, this._gradientSize);

  Axis _axis;
  bool _fadeFirst;
  bool _fadeLast;
  double _gradientSize;

  bool get _fades => _fadeFirst || _fadeLast;

  void update(Axis axis, bool fadeFirst, bool fadeLast, double gradientSize) {
    if (axis == _axis &&
        fadeFirst == _fadeFirst &&
        fadeLast == _fadeLast &&
        gradientSize == _gradientSize) return;
    bool fadedBefore = _fades;
    _axis = axis;
    _fadeFirst = fadeFirst;
    _fadeLast = fadeLast;
    _gradientSize = gradientSize;
    if (_fades != fadedBefore) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => child != null && _fades;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || !_fades || size.isEmpty) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    // The mask reaches one pixel past the edges, so that an edge between two device pixels leaves no line.
    Rect maskRect = (offset & size).inflate(1);
    ShaderMaskLayer mask =
        (layer as ShaderMaskLayer?) ?? (layer = ShaderMaskLayer());
    mask
      ..shader = _gradient(maskRect.size)
      ..maskRect = maskRect
      ..blendMode = BlendMode.dstIn;
    context.pushLayer(mask, super.paint, offset);
  }

  // The first tenth of the gradient hides the child completely.
  Shader _gradient(Size maskSize) {
    const Color hidden = Color(0x00FFFFFF);
    const Color shown = Color(0xFFFFFFFF);
    bool horizontal = _axis == Axis.horizontal;
    double length = horizontal ? maskSize.width : maskSize.height;
    double full = min(_gradientSize / length, 0.5);
    double start = full * 0.1;
    return LinearGradient(
      begin: horizontal ? Alignment.centerLeft : Alignment.topCenter,
      end: horizontal ? Alignment.centerRight : Alignment.bottomCenter,
      colors: [
        _fadeFirst ? hidden : shown,
        shown,
        shown,
        _fadeLast ? hidden : shown,
      ],
      stops: [start, full, 1 - full, 1 - start],
    ).createShader(Offset.zero & maskSize);
  }
}
