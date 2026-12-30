import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/correctBalancePage.dart';
import 'package:budget/pages/external/reviewActions.dart' show askReviewAmount;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart' show openPayDebtCreditPopup;
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/openBottomSheet.dart' show bottomSheetControllerGlobal;
import 'package:budget/widgets/paidAmountsSheet.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/textWidgets.dart';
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

// The currency and the decimals of the number pad's amount, on pads that name only the account whose amount they show.
// The account selected on Home is in lei, with two decimals. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    currenciesJSON = jsonDecode(File("assets/static/generated/currencies.json").readAsStringSync());
  });
  tearDownAll(() => currenciesJSON = {});

  setUp(() => loadTestSettings({"selectedWalletPk": "card", "customNumberFormat": true}));

  // The amount that the open pad shows.
  String shown(WidgetTester tester) => tester
      .widgetList<TextFont>(find.descendant(of: find.byType(SelectAmount), matching: find.byType(TextFont)))
      .firstWhere((text) => text.fontSize == 35)
      .text;

  Future<void> press(WidgetTester tester, String keys) async {
    for (String key in keys.split("")) {
      await tester.tap(key == "<"
          ? find.byIcon(Icons.backspace_rounded).last
          : find.descendant(of: find.byType(CalculatorButton), matching: find.text(key)));
      await tester.pump();
    }
  }

  group("the pad", () {
    TransactionWallet account(String pk, String currency, int decimals) => TransactionWallet(
          walletPk: pk,
          name: pk,
          dateCreated: DateTime(2026),
          order: 0,
          currency: currency,
          decimals: decimals,
          archived: false,
        );
    List<TransactionWallet> accounts = [
      account("card", "ron", 2),
      account("euro", "eur", 2),
      account("yen", "jpy", 0),
      account("coins", "btc", 8),
    ];
    AllWallets wallets =
        AllWallets(list: accounts, indexedByPk: {for (TransactionWallet w in accounts) w.walletPk: w});

    // Opens a pad that names the account `pk`, and returns what it hands over.
    Future<double? Function()> open(WidgetTester tester, String pk, String amount) async {
      bottomSheetControllerGlobal = SheetController();
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      double? selected;
      await tester.pumpWidget(Provider<AllWallets>.value(
        value: wallets,
        child: cashcavalTestApp(SelectAmount(
          amountPassed: amount,
          walletPkForCurrency: pk,
          setSelectedAmount: (amount, _) => selected = amount,
          nextLabel: "Set",
          next: () {},
        )),
      ));
      await tester.pumpAndSettle();
      return () => selected;
    }

    for (var (String pk, String amount, String opened, String keys, String text, double typed) in [
      ("euro", "150", "€150", ".257", "€150.25", 150.25),
      // Yen have no decimals, so no digit fits behind the point.
      ("yen", "1500", "¥1,500", ".5", "¥1,500", 1500),
      ("coins", "0.00123456", "₿0.00123456", "789", "₿0.00123456", 0.00123456),
      ("coins", "0.001", "₿0.001", "23456789", "₿0.00123456", 0.00123456),
    ]) {
      testWidgets("shows $opened in the account's currency, and takes as many decimals as it has", (tester) async {
        double? Function() selected = await open(tester, pk, amount);
        expect(shown(tester), opened);
        await press(tester, keys);
        expect(shown(tester), text);
        expect(selected() ?? double.parse(amount), typed);
        expect(tester.takeException(), isNull);
      });
    }
  });

  // Opens a sheet or a page on the review fixture, whose account "euro" is in euros.
  Future<MatchingFixture> open(
    WidgetTester tester,
    FutureOr<void> Function(BuildContext context, MatchingFixture f) open, {
    Future<void> Function(MatchingFixture f)? fill,
  }) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings.addAll({
      "customNumberFormat": true,
      "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.5},
    });
    await dbWork(tester, () async {
      await f.db.update(f.db.categories).write(const CategoriesCompanion(iconName: Value("image.png")));
      await fill?.call(f);
    });
    await pumpAndRun(tester, (context) async => await open(context, f));
    return f;
  }

  testWidgets("a review question asks in the currency of the other account", (tester) async {
    Future<double?>? answer;
    await open(tester, (context, f) {
      answer = askReviewAmount(context, walletPk: "euro", title: "Amount in Euro", initial: 20);
    });
    expect(shown(tester), "€20");
    await press(tester, ".5");
    expect(shown(tester), "€20.50");
    await tester.tap(find.text("Set Amount"));
    await settle(tester);
    expect(await answer, 20.5);
  });

  testWidgets("Correct Balance asks for the total in the account's currency", (tester) async {
    await open(
        tester,
        (context, f) => pushRoute(
            context, CorrectBalancePage(wallet: reviewWallets.indexedByPk["euro"]!)));
    expect(shown(tester), "€0");
    await press(tester, "75");
    expect(shown(tester), "€75");
    expect(tester.takeException(), isNull);
  });

  CompositeDraft receipt(List<CompositeItemDraft> items) =>
      CompositeDraft(walletPk: "euro", date: daysAgo(1), items: items);

  testWidgets("the sheet for what was paid asks in the account's currency", (tester) async {
    await open(
        tester,
        (context, f) => openPaidAmountsSheet(
            context,
            receipt([
              CompositeItemDraft(
                  transactionPk: "plan", name: "Plan", amount: -45, kind: CompositeItemKind.expense, categoryPk: "food"),
            ]),
            "Phone"));
    for (String row in ["paid-item-plan", "paid-total"]) {
      await tapKey(tester, row);
      expect(shown(tester), "€45");
      await tester.tap(find.text("Set Amount"));
      await settle(tester);
    }
    expect(tester.takeException(), isNull);
  });

  for (var (String what, double unitPrice, String text, String shorter) in [
    ("a price with more decimals than the account", 1.2345, "€1.2345", "€1.234"),
    ("a price", 1.5, "€1.50", "€1"),
  ]) {
    testWidgets("the item sheet asks in the account's currency, and keeps all decimals of $what", (tester) async {
      await open(
          tester,
          (context, f) => openCompositeItemSheet(context,
              item: CompositeItemDraft(
                name: "Apples",
                amount: -(unitPrice * 200).roundToDouble() / 100,
                quantity: 2,
                unitPrice: unitPrice,
                kind: CompositeItemKind.expense,
                categoryPk: "food",
              ),
              draft: receipt([]),
              isNew: false));
      await tapKey(tester, "item-amount");
      expect(shown(tester), unitPrice == 1.5 ? "€3" : "€2.47");
      await tester.tap(find.text("Set Amount"));
      await settle(tester);
      await tapKey(tester, "item-unit-price");
      expect(shown(tester), text);
      await press(tester, unitPrice == 1.5 ? "<<" : "<");
      expect(shown(tester), shorter);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("Partially Collect shows every decimal of the amount that it hands over", (tester) async {
    await open(
      tester,
      (context, f) async => openPayDebtCreditPopup(context, await f.db.getTransactionFromPk("lent")),
      fill: (f) => f.cashcaval("lent", "Lunch for Ana", -33.335, daysAgo(3),
          wallet: "euro", type: TransactionSpecialType.credit),
    );
    await tester.tap(find.text("Partially Collect"));
    await settle(tester);
    expect(shown(tester), "€33.335");
    expect(tester.takeException(), isNull);
  });
}
