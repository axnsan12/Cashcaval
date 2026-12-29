import 'dart:collection';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:budget/struct/privateMode.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

// Draws the hidden amounts of private mode (docs/features/private-mode.md PM-3): fog over digits.

/// The digits under the fog. They are the same for every amount, so neither their shapes nor their width tells its size.
const String fogDigits = "285.40";

/// Returns a text as it takes up room on the screen, with the digits under the fog in place of each hidden amount.
String textWithFogDigits(String text) =>
    hasHiddenAmount(text) ? text.replaceAll(hiddenAmount, fogDigits) : text;

/// Whether spans have a hidden amount in them.
bool hasHiddenAmountIn(Iterable<InlineSpan>? spans) =>
    spans != null && privateMode.value.isOn && spans.any((span) => hasHiddenAmount(span.toPlainText(includeSemanticsLabels: false)));

/// Where a hidden amount stands in a text, and the style of the text there.
typedef FogRange = ({TextSelection digits, TextStyle style});

/// The spans of a text with the digits under the fog in place of its hidden amounts, and where those stand.
class FogSpans {
  /// `base` is the style of the text around the spans. The digits are transparent, unless `digitsStyle` draws them.
  FogSpans(Iterable<InlineSpan> source, {required TextStyle base, this.digitsStyle}) {
    for (InlineSpan span in source) {
      spans.add(_fogged(span, base));
    }
  }

  final TextStyle Function(TextStyle style)? digitsStyle;
  final List<InlineSpan> spans = [];
  final List<FogRange> ranges = [];
  int _offset = 0;

  InlineSpan _fogged(InlineSpan span, TextStyle around) {
    if (span is! TextSpan) {
      // A widget counts as one character.
      _offset += 1;
      return span;
    }
    TextStyle style = around.merge(span.style);
    String text = span.text ?? "";
    if (!hasHiddenAmount(text)) {
      _offset += text.length;
      if (span.children == null) return span;
      return TextSpan(
        text: span.text,
        style: span.style,
        recognizer: span.recognizer,
        semanticsLabel: span.semanticsLabel,
        children: [for (InlineSpan child in span.children!) _fogged(child, style)],
      );
    }
    return TextSpan(style: span.style, recognizer: span.recognizer, children: [
      for (var (int index, String part) in text.split(hiddenAmount).indexed) ...[
        if (index > 0) _digits(style),
        if (part != "") _plain(part),
      ],
      for (InlineSpan child in span.children ?? const []) _fogged(child, style),
    ]);
  }

  TextSpan _plain(String text) {
    _offset += text.length;
    return TextSpan(text: text);
  }

  TextSpan _digits(TextStyle style) {
    TextSelection digits = TextSelection(baseOffset: _offset, extentOffset: _offset + fogDigits.length);
    ranges.add((digits: digits, style: style));
    _offset = digits.extentOffset;
    return TextSpan(
      text: fogDigits,
      semanticsLabel: "hidden-amount".tr(),
      style: digitsStyle?.call(style) ?? const TextStyle(color: Colors.transparent),
    );
  }
}

/// Returns the spans of a text for a painter that takes no widgets, such as the bubble of a chart. The digits are
/// blurred by their shadow alone.
List<TextSpan> blurredSpans(String text, TextStyle base) => FogSpans(
      [TextSpan(text: text)],
      base: base,
      digitsStyle: (style) => TextStyle(
        color: Colors.transparent,
        shadows: [
          for (int i = 0; i < 2; i++)
            Shadow(color: style.color ?? Colors.black, blurRadius: (style.fontSize ?? 14) * 0.42),
        ],
      ),
    ).spans.cast();

/// A Text.rich that draws the hidden amounts of its spans as fog. TextFont does the same by itself.
class FogRichText extends StatelessWidget {
  const FogRichText(this.span, {super.key});
  final TextSpan span;

  @override
  Widget build(BuildContext context) {
    if (!hasHiddenAmountIn([span])) return Text.rich(span);
    FogSpans fog = FogSpans([span], base: DefaultTextStyle.of(context).style);
    return FogPaint(ranges: fog.ranges, child: Text.rich(fog.spans.single));
  }
}

/// Paints fog over the hidden amounts of the text below it, which keeps their digits transparent.
class FogPaint extends SingleChildRenderObjectWidget {
  const FogPaint({required this.ranges, required Widget super.child, super.key});

  final List<FogRange> ranges;

  @override
  RenderFog createRenderObject(BuildContext context) => RenderFog(ranges, MediaQuery.devicePixelRatioOf(context));

  @override
  void updateRenderObject(BuildContext context, RenderFog renderObject) =>
      renderObject.update(ranges, MediaQuery.devicePixelRatioOf(context));
}

class RenderFog extends RenderProxyBox {
  RenderFog(this._ranges, this._pixelRatio);

  List<FogRange> _ranges;
  double _pixelRatio;

  void update(List<FogRange> ranges, double pixelRatio) {
    _ranges = ranges;
    _pixelRatio = pixelRatio;
    markNeedsPaint();
  }

  // The text can lie below other render objects, such as those that fit its size.
  RenderParagraph? _paragraph(RenderObject? from) {
    if (from is RenderParagraph?) return from;
    RenderParagraph? found;
    from.visitChildren((child) => found ??= _paragraph(child));
    return found;
  }

  /// The boxes of the hidden amounts, in the coordinates of this render object.
  @visibleForTesting
  List<Rect> fogBoxes() => [for (var (Rect box, _) in _hidden(_paragraph(child))) box];

  List<(Rect, TextStyle)> _hidden(RenderParagraph? paragraph) {
    if (paragraph == null) return const [];
    Matrix4 toThis = paragraph.getTransformTo(this);
    return [
      for (FogRange range in _ranges)
        for (TextBox box in paragraph.getBoxesForSelection(range.digits))
          if (box.right > box.left) (MatrixUtils.transformRect(toThis, box.toRect()), range.style),
    ];
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    RenderParagraph? paragraph = _paragraph(child);
    if (paragraph == null) return;
    for (var (Rect box, TextStyle style) in _hidden(paragraph)) {
      _fogFor(style, box.height, _pixelRatio).paint(context.canvas, box.shift(offset), style.color ?? Colors.black);
    }
  }
}

/// A picture of the fog for one size of text. Each text that shows it gives it its colour. Lists draw many of them in
/// every frame, and blurring each one again would cost too much.
class _Fog {
  _Fog(this.image, this.origin, this.pixelRatio);

  final ui.Image image;

  /// Where the picture starts, seen from the top left corner of the digits.
  final Offset origin;
  final double pixelRatio;

  void paint(Canvas canvas, Rect box, Color color) {
    canvas.drawImageRect(
      image,
      Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
      (box.topLeft + origin) & Size(image.width / pixelRatio, image.height / pixelRatio),
      Paint()
        ..colorFilter = ColorFilter.mode(color, BlendMode.srcIn)
        ..filterQuality = FilterQuality.low,
    );
  }
}

typedef _FogKey = (String? family, FontWeight? weight, double? letterSpacing, double size, double pixelRatio);

const int _maxFogs = 40;
final LinkedHashMap<_FogKey, _Fog> _fogs = LinkedHashMap();

TextPainter _digitsIn(TextStyle style, double size) => TextPainter(
      text: TextSpan(
        text: fogDigits,
        style: TextStyle(
          color: Colors.white,
          fontSize: size,
          fontWeight: style.fontWeight,
          fontFamily: style.fontFamily,
          fontFamilyFallback: style.fontFamilyFallback,
          letterSpacing: style.letterSpacing,
        ),
      ),
      textDirection: ui.TextDirection.ltr,
    )..layout();

// The height of a line for each unit of the font size, by the font's family and weight.
final Map<(String?, FontWeight?), double> _lineHeights = {};

double _lineHeight(TextStyle style) => _lineHeights.putIfAbsent((style.fontFamily, style.fontWeight), () {
      TextPainter digits = _digitsIn(style, 100);
      double height = digits.height / 100;
      digits.dispose();
      return height;
    });

// Returns the fog for a line of the given height. The height tells the size that the text is drawn at, after the text
// scale and after a text has shrunk to fit its line.
_Fog _fogFor(TextStyle style, double height, double pixelRatio) {
  // Half a pixel more or less doesn't show, and an animated size would need a picture for each frame.
  double size = max(1, (height / _lineHeight(style) * 2).round() / 2);
  _FogKey key = (style.fontFamily, style.fontWeight, style.letterSpacing, size, pixelRatio);
  _Fog? known = _fogs.remove(key);
  if (known == null) {
    known = _drawFog(style, size, pixelRatio);
    if (_fogs.length >= _maxFogs) _fogs.remove(_fogs.keys.first)?.image.dispose();
  }
  // The one drawn last stands at the end.
  return _fogs[key] = known;
}

/// The picture of the fog for a line of text, and where it starts, seen from the top left corner of the digits.
@visibleForTesting
(ui.Image, Offset) fogPicture(TextStyle style, double height, double pixelRatio) {
  _Fog fog = _fogFor(style, height, pixelRatio);
  return (fog.image, fog.origin);
}

// The puffs that the fog is made of: how far along the digits, how far down from their top, and the radius in font sizes.
// They are uneven, so that the fog has no outline.
const List<(double, double, double)> _puffs = [
  (0.06, 0.60, 0.30),
  (0.16, 0.40, 0.42),
  (0.27, 0.60, 0.50),
  (0.40, 0.34, 0.44),
  (0.52, 0.62, 0.52),
  (0.66, 0.42, 0.50),
  (0.79, 0.60, 0.42),
  (0.87, 0.42, 0.38),
  (0.94, 0.58, 0.26),
];

// Draws blurred digits that fade out through a cloud of puffs, over a haze of the same cloud. The picture ends where the
// haze does, because a slow phone takes time for its empty pixels too.
_Fog _drawFog(TextStyle style, double size, double pixelRatio) {
  TextPainter digits = _digitsIn(style, size);
  // A digit is about 0.71 of the font size high.
  double digitHeight = size * 0.71;
  double top = digits.computeDistanceToActualBaseline(TextBaseline.alphabetic) - digitHeight;
  Path cloud = Path();
  for (var (double along, double down, double radius) in _puffs) {
    cloud.addOval(Rect.fromCircle(
      center: Offset(along * digits.width, top + down * digitHeight),
      radius: radius * size,
    ));
  }
  double haze = size * 0.14;
  Rect bounds = cloud.getBounds().inflate(2 * haze);
  Paint blurred(double sigma) =>
      Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.decal);

  ui.PictureRecorder recorder = ui.PictureRecorder();
  Canvas canvas = Canvas(recorder)
    ..scale(pixelRatio)
    ..translate(-bounds.left, -bounds.top);
  canvas.saveLayer(bounds, blurred(haze));
  canvas.drawPath(cloud, Paint()..color = Colors.white.withValues(alpha: 0.3));
  canvas.restore();
  canvas.saveLayer(bounds, Paint());
  canvas.saveLayer(bounds, blurred(size * 0.14 + 0.3));
  // Drawn twice, because the blur makes thin digits faint.
  digits.paint(canvas, Offset.zero);
  digits.paint(canvas, Offset.zero);
  canvas.restore();
  // Keeps the digits only as far as the cloud covers them.
  canvas.saveLayer(bounds, blurred(size * 0.11)..blendMode = BlendMode.dstIn);
  canvas.drawPath(cloud, Paint()..color = Colors.white);
  canvas.restore();
  canvas.restore();
  digits.dispose();
  ui.Picture picture = recorder.endRecording();
  ui.Image image = picture.toImageSync(max(1, (bounds.width * pixelRatio).ceil()), max(1, (bounds.height * pixelRatio).ceil()));
  picture.dispose();
  return _Fog(image, bounds.topLeft, pixelRatio);
}
