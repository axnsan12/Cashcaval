import 'package:budget/colors.dart';
import 'package:budget/struct/fonts.dart';
import 'package:budget/struct/privateMode.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/fogText.dart';
import 'package:budget/widgets/util/contextMenu.dart';
import 'package:flutter/material.dart';
import 'package:auto_size_text/auto_size_text.dart';

// Locales whose text TextFont draws in DM Sans when the default font is selected.
Set<String> fallbackFontLocales = {
  "zh",
  "zh_Hant",
  "ja",
};

// Returns the font family to draw the app's text with, from the "font" setting and the locale.
// Every widget that draws text in the app's font takes its family from here.
String? textFontFamily() =>
    fallbackFontLocales.contains(appStateSettings["locale"]) &&
            appStateSettings["font"] == defaultFontSetting
        ? "DMSans"
        : fontFamilyOfSetting(appStateSettings["font"]);

// How far TextFont draws the glyphs of each family below where the text layout puts them, as a
// fraction of the font size. Each shift moves the middle of the capital letters to the middle of
// the line. The line's middle lies (descent - ascent) / 2 below the baseline, with the ascent and
// descent the font files declare. A capital's middle lies capHeight / 2 above the baseline, so the
// shift is (capHeight + descent - ascent) / 2. Nunito Sans sets its capitals high in a tall line,
// and Mulish sets them a little low. TextFont draws other families where the layout puts them.
const Map<String, double> _glyphShifts = {
  "NunitoSans": 0.0235,
  "Mulish": -0.025,
};

// Returns how far TextFont draws its glyphs below where the text layout puts them, for text drawn at
// [scaledFontSize], the font size after the text scale.
double _textFontGlyphShift(double scaledFontSize) =>
    scaledFontSize * (_glyphShifts[textFontFamily()] ?? 0);

// The height of a capital letter in each bundled family, as a fraction of the font size, from the
// OS/2 table of the font files.
const Map<String, double> _capHeights = {
  "NunitoSans": 0.705,
  "Figtree": 0.7,
  "Mulish": 0.705,
  "DMSans": 0.7,
  "Inter": 0.727,
  "Metropolis": 0.687,
  "RobotoCondensed": 0.711,
  "Inconsolata": 0.623,
};

// The height of a lowercase x in each bundled family, as a fraction of the font size, from the OS/2
// table of the font files.
const Map<String, double> _xHeights = {
  "NunitoSans": 0.486,
  "Figtree": 0.5,
  "Mulish": 0.502,
  "DMSans": 0.496,
  "Inter": 0.545,
  "Metropolis": 0.517,
  "RobotoCondensed": 0.528,
  "Inconsolata": 0.457,
};

// Returns how far an icon that stands in the text, such as the link after an account's name, moves
// down from the middle of the line to look level with it. The text has capitals and lowercase letters, so
// the icon goes halfway between the middle of the one and the middle of the other. Takes 0.5 of the font
// size as the height of a lowercase x in a family it doesn't know.
double textFontIconOffset(BuildContext context, double fontSize,
    {FontWeight fontWeight = FontWeight.normal}) {
  double capMiddle = textFontCapOffset(context, fontSize, fontWeight: fontWeight);
  double lowercaseMiddle = textFontBaselineOffset(context, fontSize, fontWeight: fontWeight) -
      (_xHeights[textFontFamily()] ?? 0.5) *
          MediaQuery.textScalerOf(context).scale(fontSize) /
          2;
  return (capMiddle + lowercaseMiddle) / 2;
}

// Returns how far below the middle of its line TextFont draws the middle of its capital letters.
// A widget centered beside the text, such as a colored dot, moves down by this amount to sit
// level with the capitals. The offset changes with the font, its size and the text scale, by up
// to a logical pixel either way, because the text engine draws glyphs on the baseline rounded to
// a whole logical pixel. It lays out a capital letter in TextFont's style to read the line's
// height and baseline, and takes the capital's height from the family, or as 0.71 of the font size
// in a family it doesn't know.
double textFontCapOffset(BuildContext context, double fontSize,
    {FontWeight fontWeight = FontWeight.normal}) {
  double capHeight = _capHeights[textFontFamily()] ?? 0.71;
  return textFontBaselineOffset(context, fontSize, fontWeight: fontWeight) -
      capHeight * MediaQuery.textScalerOf(context).scale(fontSize) / 2;
}

// Returns how far below the middle of its line TextFont draws its baseline. Two texts of different
// sizes that are centered beside each other share a baseline when one of them moves by the
// difference of their offsets.
double textFontBaselineOffset(BuildContext context, double fontSize,
    {FontWeight fontWeight = FontWeight.normal}) {
  TextScaler scaler = MediaQuery.textScalerOf(context);
  String? family = textFontFamily();
  TextPainter painter = TextPainter(
    text: TextSpan(
      text: "H",
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: fontWeight,
        fontFamily: family,
        fontFamilyFallback: const ['Inter'],
      ),
    ),
    textDirection: TextDirection.ltr,
    textScaler: scaler,
  )..layout();
  double baseline = painter
      .computeDistanceToActualBaseline(TextBaseline.alphabetic)
      .roundToDouble();
  double offset = baseline -
      painter.height / 2 +
      _textFontGlyphShift(scaler.scale(fontSize));
  painter.dispose();
  return offset;
}

// Returns how far below the top of its line TextFont draws the top of its capital letters, for text
// drawn at [fontSize] before the text scale. It builds on textFontCapOffset, so it carries the same
// error of up to a logical pixel.
double textFontCapTop(BuildContext context, double fontSize,
    {FontWeight fontWeight = FontWeight.normal}) {
  TextScaler scaler = MediaQuery.textScalerOf(context);
  String? family = textFontFamily();
  TextPainter painter = TextPainter(
    text: TextSpan(
      text: "H",
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: fontWeight,
        fontFamily: family,
        fontFamilyFallback: const ['Inter'],
      ),
    ),
    textDirection: TextDirection.ltr,
    textScaler: scaler,
  )..layout();
  double lineHeight = painter.height;
  painter.dispose();
  double capHeight = (_capHeights[family] ?? 0.71) * scaler.scale(fontSize);
  return lineHeight / 2 +
      textFontCapOffset(context, fontSize, fontWeight: fontWeight) -
      capHeight / 2;
}

// Moves a smaller text that is centered beside a one-line label to the label's baseline. `child` draws its
// text in [textSize], and the label is a TextFont in [labelSize]. A Wrap has no baseline alignment, so the
// text of a Wrap that moves under the label keeps this small shift there.
class BesideLabel extends StatelessWidget {
  const BesideLabel({
    required this.labelSize,
    required this.textSize,
    required this.child,
    super.key,
  });

  final double labelSize;
  final double textSize;
  final Widget child;

  @override
  Widget build(BuildContext context) => Transform.translate(
        offset: Offset(
          0,
          textFontBaselineOffset(context, labelSize) - textFontBaselineOffset(context, textSize),
        ),
        child: child,
      );
}

class TextFont extends StatelessWidget {
  final String text;
  final double fontSize;
  final FontWeight fontWeight;
  final Color? textColor;
  final TextAlign textAlign;
  final int? maxLines;
  final bool fixParagraphMargin;
  final bool? shadow;
  final bool autoSizeText;
  final double? minFontSize;
  final double? maxFontSize;
  final TextOverflow? overflow;
  final Widget? overflowReplacement;
  final bool? softWrap;
  final List<TextSpan>? richTextSpan;
  final bool selectableText;
  final double? letterSpacing;

  const TextFont({
    Key? key,
    required this.text,
    this.fontSize = 20,
    this.fontWeight = FontWeight.normal,
    this.textAlign = TextAlign.start,
    this.textColor,
    this.maxLines = null,
    this.fixParagraphMargin = false,
    this.shadow = false,
    this.selectableText = false,
    this.richTextSpan,
    this.autoSizeText = false,
    this.maxFontSize,
    this.minFontSize,
    this.overflow,
    this.softWrap,
    this.overflowReplacement,
    this.letterSpacing,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    Color finalTextColor = textColor ?? getColor(context, "black");
    if (appStateSettings["increaseTextContrast"] == true) {
      double threshold =
          Theme.of(context).brightness == Brightness.light ? 0.7 : 0.65;
      if (finalTextColor.alpha.toDouble() < (255 * threshold)) {
        finalTextColor = finalTextColor.withOpacity(1 * threshold);
      }
    }

    final TextStyle textStyle = TextStyle(
      letterSpacing: letterSpacing,
      fontWeight: this.fontWeight,
      fontSize: this.fontSize,
      fontFamily: textFontFamily(),
      fontFamilyFallback: ['Inter'],
      color: finalTextColor,
      decoration: TextDecoration.underline,
      decorationStyle: TextDecorationStyle.double,
      decorationColor: Color(0x00FFFFFF),
      overflow: overflow,
      shadows: shadow == true
          ? [
              Shadow(
                offset: Offset(0.0, 0.5),
                blurRadius: 8.0,
                color: Color(0x65000000),
              ),
            ]
          : [],
    );
    // Draws the amounts that private mode hides as fog. Such a text can't be selected.
    Widget foggedText(String textPassed, TextStyle style) {
      FogSpans fog = FogSpans(
        [TextSpan(text: textPassed), ...?richTextSpan],
        base: style,
      );
      TextSpan span = TextSpan(children: fog.spans);
      return FogPaint(
        ranges: fog.ranges,
        child: autoSizeText
            ? AutoSizeText.rich(
                span,
                maxLines: maxLines,
                textAlign: textAlign,
                overflow: overflowReplacement != null
                    ? null
                    : overflow ?? TextOverflow.ellipsis,
                minFontSize: minFontSize ?? fontSize - 10,
                maxFontSize: maxFontSize ?? fontSize + 10,
                softWrap: softWrap,
                overflowReplacement: overflowReplacement,
              )
            : Text.rich(
                span,
                maxLines: maxLines,
                textAlign: textAlign,
                overflow: overflow ?? TextOverflow.ellipsis,
                softWrap: softWrap,
              ),
      );
    }

    Widget textWidget(textPassed) {
      return AnimatedDefaultTextStyle(
        duration: Duration(milliseconds: 200),
        style: textStyle,
        child: Transform.translate(
          offset: Offset(
              0,
              _textFontGlyphShift(
                  MediaQuery.textScalerOf(context).scale(this.fontSize))),
          child: hasHiddenAmount(textPassed) || hasHiddenAmountIn(richTextSpan)
              ? foggedText(textPassed, textStyle)
              : selectableText == true
              ? SelectableText(
                  textPassed,
                  maxLines: maxLines,
                  textAlign: textAlign,
                  contextMenuBuilder: contextMenuBuilder,
                )
              : richTextSpan != null
                  ? RichText(
                      textAlign: textAlign,
                      maxLines: maxLines,
                      overflow: overflow ?? TextOverflow.ellipsis,
                      text: TextSpan(
                        text: textPassed,
                        children: richTextSpan,
                      ),
                      textScaler: TextScaler.linear(
                          MediaQuery.textScaleFactorOf(context)),
                    )
                  : autoSizeText
                      ? AutoSizeText(
                          textPassed,
                          maxLines: maxLines,
                          textAlign: textAlign,
                          overflow: overflowReplacement != null
                              ? null
                              : overflow ?? TextOverflow.ellipsis,
                          minFontSize: minFontSize ?? fontSize - 10,
                          maxFontSize: maxFontSize ?? fontSize + 10,
                          softWrap: softWrap,
                          overflowReplacement: overflowReplacement,
                        )
                      : Text(
                          textPassed,
                          maxLines: maxLines,
                          textAlign: textAlign,
                          overflow: overflow ?? TextOverflow.ellipsis,
                          softWrap: softWrap,
                        ),
        ),
      );
    }

    return textWidget(text);
  }
}

// Returns the text with every occurrence of `boldedText` in bold, ignoring case. The spans always hold
// `mainText` as it is.
List<TextSpan> generateSpans({
  required BuildContext context,
  required String mainText,
  required String? boldedText,
  required double fontSize,
}) {
  TextStyle textStyle = TextStyle(
    color: getColor(context, "black"),
    fontFamily: textFontFamily(),
    fontFamilyFallback: ['Inter'],
    fontSize: fontSize,
  );
  if (boldedText == null || boldedText.isEmpty)
    return [TextSpan(text: mainText, style: textStyle)];

  List<TextSpan> spans = [];
  mainText.splitMapJoin(
    RegExp(RegExp.escape(boldedText), caseSensitive: false),
    onMatch: (match) {
      spans.add(TextSpan(
        text: match[0],
        style: textStyle.copyWith(fontWeight: FontWeight.bold),
      ));
      return "";
    },
    onNonMatch: (text) {
      spans.add(TextSpan(text: text, style: textStyle));
      return "";
    },
  );
  return spans;
}
