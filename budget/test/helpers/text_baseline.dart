import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';

// Returns where the first baseline of the text in `finder` is drawn on the screen, with every shift and
// scaling around it. The text engine draws glyphs on the baseline rounded to a whole logical pixel.
double drawnBaseline(WidgetTester tester, Finder finder) {
  RenderParagraph paragraph = tester.renderObject<RenderParagraph>(
    find.descendant(of: finder, matching: find.byType(RichText), matchRoot: true).first,
  );
  double baseline = paragraph
      .getDryBaseline(paragraph.constraints, TextBaseline.alphabetic)!
      .roundToDouble();
  return paragraph.localToGlobal(Offset(0, baseline)).dy;
}

// Checks that two texts beside each other stand on one baseline.
void expectSameBaseline(WidgetTester tester, Finder label, Finder beside) => expect(
      drawnBaseline(tester, beside),
      closeTo(drawnBaseline(tester, label), 0.1),
    );
