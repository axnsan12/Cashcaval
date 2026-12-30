import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show AccountColorDot;
import 'package:flutter_test/flutter_test.dart';

// Returns an `AccountText`'s text as the screen shows it, with "●" for each circle.
String shownAccountText(String text) => text.replaceAll(RegExp("\uE000[^\uE001]*\uE001"), "● ");

// Finds the `AccountText` that reads `text`, such as "Into ● Card".
Finder findAccountText(String text) => find.byWidgetPredicate(
      (widget) => widget is AccountText && shownAccountText(widget.text) == text,
      description: 'AccountText "$text"',
    );

// Checks that each `accountName` of the texts in `finder` has its circle.
void expectCircles(Finder finder) {
  for (var element in finder.evaluate()) {
    AccountText text = element.widget as AccountText;
    expect(
      find.descendant(of: find.byElementPredicate((e) => e == element), matching: find.byType(AccountColorDot)),
      findsNWidgets("\uE000".allMatches(text.text).length),
    );
  }
}
