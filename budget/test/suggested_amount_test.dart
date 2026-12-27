import 'package:budget/database/tables.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/openBottomSheet.dart' show bottomSheetControllerGlobal;
import 'package:budget/widgets/selectAmount.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sliding_sheet/sliding_sheet.dart' show SheetController;

import 'helpers/review_harness.dart' show reviewWallets;
import 'helpers/widget_harness.dart';

// The first key on a number pad that opens with an amount.
void main() {
  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  // Opens a pad on `amount`, types `keys` and returns what the pad hands over.
  Future<double?> type(WidgetTester tester, String amount, List<String> keys, {required bool suggested}) async {
    bottomSheetControllerGlobal = SheetController();
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    double? selected;
    await tester.pumpWidget(Provider<AllWallets>.value(
      value: reviewWallets,
      child: cashcavalTestApp(SelectAmount(
        key: UniqueKey(),
        amountPassed: amount,
        amountIsSuggested: suggested,
        walletPkForCurrency: "card",
        selectedWalletPk: "card",
        setSelectedAmount: (amount, _) => selected = amount,
        nextLabel: "Set",
        next: () {},
      )),
    ));
    await tester.pumpAndSettle();
    for (String key in keys) {
      await tester.tap(key == "<"
          ? find.byIcon(Icons.backspace_rounded)
          : find.descendant(of: find.byType(CalculatorButton), matching: find.text(key)));
      await tester.pumpAndSettle();
    }
    return selected;
  }

  for (var (String what, String amount, List<String> keys, double suggested, double typed) in [
    ("a digit", "42", ["1", "2"], 12.0, 4212.0),
    // No digit fits behind two decimals.
    ("a digit after two decimals", "42.51", ["1", "2"], 12.0, 42.51),
    ("a decimal point", "42", [".", "5"], 0.5, 42.5),
    ("an operator", "42", ["+", "3"], 45.0, 45.0),
    ("backspace", "42", ["<", "5"], 45.0, 45.0),
    ("a zero", "42", ["0", "7"], 7.0, 4207.0),
  ]) {
    testWidgets("$what replaces or goes on with a suggested amount, and goes behind another one", (tester) async {
      expect(await type(tester, amount, keys, suggested: true), suggested);
      expect(await type(tester, amount, keys, suggested: false) ?? double.parse(amount), typed);
    });
  }

  testWidgets("with automatic decimals, the first digit starts a new amount", (tester) async {
    appStateSettings["autoDecimals"] = true;
    expect(await type(tester, "42", ["1", "2", "5"], suggested: true), 1.25);
    expect(await type(tester, "42", ["1", "2", "5"], suggested: false), 42001.25);
  });
}
