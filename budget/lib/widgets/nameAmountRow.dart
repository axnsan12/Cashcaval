import 'dart:math';

import 'package:budget/widgets/fogText.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

// Returns the width of a TextFont that shows `text` whole on one line, at the current text scale.
double textFontWidth(BuildContext context, String text, double fontSize,
    {FontWeight fontWeight = FontWeight.normal}) {
  TextPainter painter = TextPainter(
    text: TextSpan(
      text: textWithFogDigits(text),
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: fontWeight,
        fontFamily: textFontFamily(),
        fontFamilyFallback: const ['Inter'],
      ),
    ),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  double width = painter.width;
  painter.dispose();
  return width;
}

// Shows a name with an amount at the end of its line. When the amount leaves too little of the name
// to read, which happens with large text on a narrow screen, the amount goes on a line of its own
// below, at the same edge. An amount wider than the whole row shrinks to fit.
class NameAmountRow extends StatelessWidget {
  const NameAmountRow({
    required this.name,
    required this.nameWidth,
    required this.nameFontSize,
    this.nameInset = 0,
    required this.amount,
    required this.amountWidth,
    super.key,
  });

  // Fills the room it gets, and cuts off a name that doesn't fit.
  final Widget name;
  // The width of the whole name on one line.
  final double nameWidth;
  final double nameFontSize;
  // The part of `name` that isn't text, such as an icon before the name.
  final double nameInset;
  final Widget amount;
  // The width of `amount` once it has finished counting up, so the row doesn't change its layout
  // while the number grows.
  final double amountWidth;

  // How much of a long name stays beside the amount, in font sizes. It holds about seven letters.
  static const double _readableName = 4;

  @override
  Widget build(BuildContext context) {
    double neededWidth = min(
        nameWidth,
        MediaQuery.textScalerOf(context).scale(nameFontSize) *
            _readableName);
    return LayoutBuilder(
      builder: (context, constraints) {
        bool twoLines =
            constraints.maxWidth - nameInset - amountWidth < neededWidth;
        // One Flex serves both layouts, so the amount doesn't count up again when a new amount or
        // text size changes the layout.
        return Flex(
          direction: twoLines ? Axis.vertical : Axis.horizontal,
          mainAxisSize: twoLines ? MainAxisSize.min : MainAxisSize.max,
          crossAxisAlignment: twoLines
              ? CrossAxisAlignment.stretch
              : CrossAxisAlignment.center,
          children: [
            Flexible(
              flex: twoLines ? 0 : 1,
              fit: FlexFit.tight,
              child: name,
            ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              widthFactor: 1,
              heightFactor: 1,
              child: FittedBox(fit: BoxFit.scaleDown, child: amount),
            ),
          ],
        );
      },
    );
  }
}
