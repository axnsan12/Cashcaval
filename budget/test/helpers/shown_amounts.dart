import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Finds the amounts that show on the screen although private mode is on.

/// An amount beside a currency, on either side, or a number with two decimals that isn't a percentage. A rate has four.
final RegExp _amount = RegExp(
  r"(?:[€$£¥]|\blei|\b(?:RON|EUR|USD|GBP)\s?)[-−]?\d|\d\s?(?:[€£¥]|lei\b|RON\b|EUR\b|USD\b|GBP\b)|(?<![\d.,])\d[\d,]*\.\d\d(?![\d%])",
);

/// The 0 of an empty amount field, which private mode doesn't hide.
final RegExp _emptyField = RegExp(r"^\D*0(?:\.0+)?\D*$");

/// Returns the texts that are laid out and show an amount, also in text fields. A hidden amount counts as its label for
/// screen readers, not as the digits under the fog. Texts that match `except` don't count.
List<String> shownAmounts(WidgetTester tester, {RegExp? except}) {
  List<String> found = [];
  void visit(Element element) {
    Widget widget = element.widget;
    String? text = widget is RichText
        ? widget.text.toPlainText()
        : widget is EditableText
            ? widget.controller.text
            : null;
    if (text != null &&
        _amount.hasMatch(text) &&
        !_emptyField.hasMatch(text) &&
        !(except?.hasMatch(text) ?? false)) {
      found.add(text);
    }
    element.visitChildren(visit);
  }

  visit(tester.binding.rootElement!);
  return found;
}
