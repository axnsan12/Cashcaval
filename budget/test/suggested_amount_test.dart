import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart' show openPayDebtCreditPopup;
import 'package:budget/widgets/accountPicker.dart' show AccountChips;
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/openBottomSheet.dart' show bottomSheetControllerGlobal;
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/textWidgets.dart' show TextFont;
import 'package:budget/widgets/transactionLinksSection.dart' show openAddRefund;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sliding_sheet/sliding_sheet.dart' show SheetController;

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The first key on a number pad that opens with an amount, and the places that open one with a suggestion.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    currenciesJSON = jsonDecode(File("assets/static/generated/currencies.json").readAsStringSync());
  });
  tearDownAll(() => currenciesJSON = {});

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

  testWidgets("another account leaves the amount a suggestion", (tester) async {
    bottomSheetControllerGlobal = SheetController();
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    double? selected;
    int changed = 0;
    await tester.pumpWidget(Provider<AllWallets>.value(
      value: reviewWallets,
      child: cashcavalTestApp(SelectAmount(
        amountPassed: "42",
        amountIsSuggested: true,
        onSuggestionChanged: () => changed++,
        enableWalletPicker: true,
        walletPkForCurrency: "card",
        selectedWalletPk: "card",
        setSelectedAmount: (amount, _) => selected = amount,
        nextLabel: "Set",
        next: () {},
      )),
    ));
    await tester.pumpAndSettle();
    tester.widget<AccountChips>(find.byType(AccountChips)).onSelected(reviewWallets.indexedByPk["euro"]);
    await tester.pumpAndSettle();
    expect((selected, changed), (42, 0));
    await tester.tap(find.descendant(of: find.byType(CalculatorButton), matching: find.text("7")));
    await tester.pumpAndSettle();
    expect((selected, changed), (7, 1));
  });

  Future<MatchingFixture> open(
    WidgetTester tester,
    Future<void> Function(BuildContext context, MatchingFixture f) open,
  ) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings.addAll({
      "customNumberFormat": true,
      "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.5},
    });
    await dbWork(tester, () async {
      await f.db.update(f.db.categories).write(const CategoriesCompanion(iconName: Value("image.png")));
      await f.cashcaval("shoes", "Shoes", -480, daysAgo(3));
      await f.cashcaval("lent", "Lunch for Ana", -100, daysAgo(3), type: TransactionSpecialType.credit);
    });
    await pumpAndRun(tester, (context) => open(context, f));
    return f;
  }

  // Types on the number pad that is open, and closes it.
  Future<void> typeAndSet(WidgetTester tester, String keys) async {
    for (String key in keys.split("")) {
      await tester.tap(find.descendant(of: find.byType(CalculatorButton), matching: find.text(key)));
      await tester.pump();
    }
    await tester.tap(find.text("Set Amount"));
    await settle(tester);
  }

  testWidgets("a digit replaces the open amount of Add Refund, and goes behind a typed one", (tester) async {
    await open(tester, (context, f) async => openAddRefund(context, await f.db.getTransactionFromPk("shoes")));
    expect(find.byType(AddTransactionPage), findsOneWidget);
    await tester.tap(find.text("lei480"));
    await settle(tester);
    await typeAndSet(tester, "12");
    expect(find.text("lei12"), findsOneWidget);
    await tester.tap(find.text("lei12"));
    await settle(tester);
    await typeAndSet(tester, "5");
    expect(find.text("lei125"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets("a digit goes behind the saved amount of a transaction", (tester) async {
    await open(
        tester,
        (context, f) async => pushRoute(
            context,
            AddTransactionPage(
              transaction: await f.db.getTransactionFromPk("shoes"),
              routesToPopAfterDelete: RoutesToPopAfterDelete.None,
            )));
    await tester.tap(find.text("lei480"));
    await settle(tester);
    await typeAndSet(tester, "5");
    expect(find.text("lei4,805"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets("a digit replaces the whole amount in Partially Collect", (tester) async {
    MatchingFixture f = await open(tester,
        (context, f) async => openPayDebtCreditPopup(context, await f.db.getTransactionFromPk("lent")));
    await tester.tap(find.text("Partially Collect"));
    await settle(tester);
    expect(find.text("lei100"), findsWidgets);
    await typeAndSet(tester, "30");
    List<double> amounts = await dbWork(
        tester,
        () async => [
              for (Transaction t in await (f.db.select(f.db.transactions)
                    ..where((t) => t.objectiveLoanFk.isNotNull()))
                  .get())
                t.amount
            ]);
    expect(amounts, unorderedEquals([-100, 30]));
    expect(tester.takeException(), isNull);
  });

  // A receipt in dollars, whose account is in lei. The other account's amount has a pad of its own there.
  for (var (String what, double? saved, List<(String, String)> steps) in [
    ("the converted amount of the other account", null, [("12", "€12"), ("5", "€125")]),
    // Saved at a rate of its own, so it stays.
    ("nothing of a saved amount of the other account", 11, [("2", "€112")]),
  ]) {
    testWidgets("a digit replaces $what", (tester) async {
      await open(
          tester,
          (context, f) => openCompositeItemSheet(context,
              item: CompositeItemDraft(
                amount: -50,
                kind: CompositeItemKind.transfer,
                transferWalletPk: "euro",
                savedAmount: saved == null ? null : -50,
                savedCurrency: "usd",
                savedLegAmount: saved,
                savedLegWalletPk: "euro",
              ),
              draft: CompositeDraft(
                walletPk: "card",
                date: daysAgo(1),
                items: [],
                currency:
                    TransactionCurrency.atRate(originalAmount: -50, originalCurrency: "usd", rate: 4.5),
              ),
              isNew: false));
      Finder other(String amount) =>
          find.byWidgetPredicate((w) => w.key == const ValueKey("item-other-amount") && (w as TextFont).text == amount);
      expect(other(saved == null ? "€45" : "€11"), findsOneWidget);
      for ((String, String) step in steps) {
        await tester.tap(find.byKey(const ValueKey("item-rate-line")));
        await settle(tester);
        await typeAndSet(tester, step.$1);
        expect(other(step.$2), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }
}
