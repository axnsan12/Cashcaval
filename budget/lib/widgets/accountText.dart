import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show AccountColorDot;
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

// Texts about shadow accounts that name a Cashcaval account. The two often have the same name, so the circle in the
// color of the Cashcaval account stands before its name.

// Characters of a private use area, which no name has. They enclose the color.
const String _open = "\uE000";
const String _close = "\uE001";
final RegExp _mark = RegExp("$_open([^$_close]*)$_close");
// The start of a name up to its first space.
final RegExp _word = RegExp(r"^\S+");

// Returns the name of a Cashcaval account with its color, for a text that an `AccountText` draws. Such as
// "review-transfer-into".tr(args: [accountName(wallet)]). Any other widget would show the color as text.
String accountName(TransactionWallet? wallet) =>
    wallet == null ? "" : _open + (wallet.colour ?? "") + _close + wallet.name;

// Draws a text with a circle before each `accountName` in it.
class AccountText extends StatelessWidget {
  const AccountText({
    required this.text,
    required this.fontSize,
    this.fontWeight = FontWeight.normal,
    this.maxLines,
    this.textColor,
    this.textAlign = TextAlign.start,
    this.overflow,
    super.key,
  });

  final String text;
  final double fontSize;
  final FontWeight fontWeight;
  // The most lines of a text without an `accountName`.
  final int? maxLines;
  final Color? textColor;
  final TextAlign textAlign;
  final TextOverflow? overflow;

  // The size of the circle beside text of 14.
  static const double _dotShare = 9 / 14;

  @override
  Widget build(BuildContext context) {
    TextStyle style = TextStyle(
      color: textColor ?? getColor(context, "black"),
      fontFamily: textFontFamily(),
      fontFamilyFallback: const ['Inter'],
      fontSize: fontSize,
      fontWeight: fontWeight,
    );
    List<InlineSpan> spans = [];
    int end = 0;
    for (RegExpMatch mark in _mark.allMatches(text)) {
      spans.add(TextSpan(text: text.substring(end, mark.start)));
      // The circle and the first word of the name are one widget, so a line never breaks between them.
      String word = _word.stringMatch(text.substring(mark.end)) ?? "";
      spans.add(WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: _CircledWord(colour: mark[1] == "" ? null : mark[1], word: word, style: style),
      ));
      end = mark.end + word.length;
    }
    return TextFont(
      text: spans.isEmpty ? text : "",
      fontSize: fontSize,
      fontWeight: fontWeight,
      // A text that is cut off loses the circle and the name together, so one with a name takes the lines it needs.
      maxLines: spans.isEmpty ? maxLines : null,
      textColor: textColor,
      textAlign: textAlign,
      overflow: spans.isEmpty ? overflow : TextOverflow.clip,
      richTextSpan: spans.isEmpty
          ? null
          : [
              TextSpan(style: style, children: [...spans, TextSpan(text: text.substring(end))]),
            ],
    );
  }
}

class _CircledWord extends StatelessWidget {
  const _CircledWord({required this.colour, required this.word, required this.style});

  final String? colour;
  final String word;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    double fontSize = style.fontSize!;
    // The text around it scales it as a whole.
    return MediaQuery.withNoTextScaling(
      child: Builder(
        builder: (context) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Level with the capitals of the name.
            Transform.translate(
              offset: Offset(0, textFontCapOffset(context, fontSize, fontWeight: style.fontWeight!)),
              child: AccountColorDot.of(colour: colour, size: fontSize * AccountText._dotShare),
            ),
            SizedBox(width: fontSize * 0.28),
            Flexible(child: Text(word, style: style, maxLines: 1, overflow: TextOverflow.ellipsis)),
          ],
        ),
      ),
    );
  }
}
