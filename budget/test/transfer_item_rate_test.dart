import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:budget/widgets/accountPicker.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// What the other account of a transfer item gets, in the sheet and after the save. One euro is five lei or two dollars,
// and nothing is known about the points.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  // Saves a bill of 100 lei with a transfer item of `amount` for the account `other`, whose side is `leg` when it isn't
  // at the known rate. Returns the bill as the editor loads it.
  Future<CompositeDraft> savedBill(WidgetTester tester, double amount, String other, {double? leg}) async {
    await loadTestSettings({
      "selectedWalletPk": "card",
      "exchangeRatesByDate": false,
      "cachedCurrencyExchange": {"eur": 0.5, "ron": 2.5},
    });
    await tester.runAsync(() async {
      db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
      global.database = db;
      for (var (int i, (String pk, String name, String currency)) in [
        ("card", "Card", "ron"),
        ("cash", "Cash", "ron"),
        ("euro", "Euro", "eur"),
        ("dollar", "Dollar", "usd"),
        ("points", "Points", "pts"),
      ].indexed) {
        await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value(pk), name: name, order: i, currency: Value(currency), decimals: const Value(2)));
      }
      for (String pk in ["0", "food"]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(pk), name: pk, order: 0, iconName: const Value("image.png")));
      }
    });
    addTearDown(() async {
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(() => db.close());
    });
    return dbWork(tester, () async {
      String? pk = await saveComposite(
          db,
          CompositeDraft(name: "Bakery", walletPk: "card", date: daysAgo(1), items: [
            CompositeItemDraft(name: "Cake", amount: -100, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(
                amount: amount, kind: CompositeItemKind.transfer, transferWalletPk: other, legAmount: leg),
          ]));
      return (await loadCompositeDraft(db, pk!))!;
    });
  }

  // Opens the sheet of the transfer item, switches its account to each of `accounts`, and returns what it says about the
  // other side after each switch: the amount and the rate in its heading, or the line under the accounts.
  Future<List<String>> linesAfter(WidgetTester tester, CompositeDraft draft, List<String> accounts) async {
    AllWallets wallets = await dbWork(tester, () => allWalletsOf(db));
    await pumpAndRun(tester, (context) async {
      CompositeItemSheetResult? result = await openCompositeItemSheet(context,
          item: draft.items[1], draft: draft, isNew: false);
      if (result?.item != null) draft.items[1] = result!.item!;
    }, wallets: wallets);
    List<String> lines = [];
    for (String pk in accounts) {
      tester
          .widget<AccountChips>(find.descendant(
              of: find.byType(CompositeItemSheet), matching: find.byType(AccountChips)))
          .onSelected(wallets.indexedByPk[pk]);
      await settle(tester);
      Finder line =
          find.byWidgetPredicate((w) => w is TextFont && w.text.startsWith(RegExp("Cash (sends|receives)")));
      lines.add([
        for (Finder part in [
          line,
          find.byKey(const ValueKey("item-other-amount")),
          find.descendant(of: find.byKey(const ValueKey("item-rate-line")), matching: find.byType(TextFont)),
        ])
          if (part.evaluate().isNotEmpty) tester.widget<TextFont>(part).text,
      ].join(" · "));
    }
    return lines;
  }

  // Saves the bill with the item as the sheet leaves it, and returns the other side.
  Future<(String, double)> savedSide(WidgetTester tester, CompositeDraft draft) async {
    await tester.tap(find.text("Done"));
    await settle(tester);
    Transaction leg = await dbWork(tester, () async {
      await saveComposite(db, draft);
      return db.getTransactionFromPk(draft.items[1].legPk!);
    });
    return (leg.walletFk, leg.amount);
  }

  for (var (String what, double amount, String other, double? leg, List<(String, String)> switches, double saved) in [
    ("from an account in the bill's currency to one in euro", 20, "cash", null,
        [("euro", "4 EUR · 1 EUR = 5.0000 RON on Yesterday")], -4),
    ("and back", 20, "cash", null, [
      ("euro", "4 EUR · 1 EUR = 5.0000 RON on Yesterday"),
      ("cash", "Cash sends −20 RON"),
    ], -20),
    ("between two other currencies", 20, "euro", 4.4,
        [("dollar", "8 USD · 1 USD = 2.5000 RON on Yesterday")], -8),
    ("and back to the rate that was saved", 20, "euro", 4.4, [
      ("dollar", "8 USD · 1 USD = 2.5000 RON on Yesterday"),
      ("euro", "4.40 EUR · 1 EUR = 4.5455 RON"),
    ], -4.4),
    ("for money that goes to the other account", -20, "cash", null,
        [("euro", "4 EUR · 1 EUR = 5.0000 RON on Yesterday")], 4),
  ]) {
    testWidgets("another account gets its amount at its own rate: $what", (tester) async {
      CompositeDraft draft = await savedBill(tester, amount.toDouble(), other, leg: leg);
      expect(await linesAfter(tester, draft, [for (var (String pk, _) in switches) pk]),
          [for (var (_, String line) in switches) line]);
      expect(await savedSide(tester, draft), (switches.last.$1, saved));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("another account gets its amount at the rate of the bill's day", (tester) async {
    CompositeDraft draft = await savedBill(tester, 20, "cash");
    String day = dayOf(draft.date);
    currentDatedRates =
        DatedRates.fromRows(snapshotRows: [("eur", day, 1), ("ron", day, 4)], customRows: const []);
    addTearDown(() => currentDatedRates = DatedRates.empty());
    expect(await linesAfter(tester, draft, ["euro"]), ["5 EUR · 1 EUR = 4.0000 RON on Yesterday"]);
    expect(await savedSide(tester, draft), ("euro", -5));
  });

  testWidgets("a bill that moves to an account in another currency takes that one's rate", (tester) async {
    CompositeDraft draft = await savedBill(tester, 20, "euro");
    draft.walletPk = "dollar";
    expect(await linesAfter(tester, draft, ["euro"]), ["10 EUR · 1 EUR = 2.0000 USD on Yesterday"]);
    expect(await savedSide(tester, draft), ("euro", -10));
  });

  for (double textScale in [1.0, 1.3]) {
    testWidgets("the heading has the other account's amount and the rate, at $textScale", (tester) async {
      CompositeDraft draft = await savedBill(tester, 20, "euro");
      AllWallets wallets = await dbWork(tester, () => allWalletsOf(db));
      await pumpAndRun(tester, (context) async {
        await openCompositeItemSheet(context, item: draft.items[1], draft: draft, isNew: false);
      }, wallets: wallets, textScale: textScale, size: const Size(360, 800));
      Rect amount = tester.getRect(find.byKey(const ValueKey("item-amount")));
      Rect other = tester.getRect(find.byKey(const ValueKey("item-other-amount")));
      Rect rate = tester.getRect(find.byKey(const ValueKey("item-rate-line")));
      expect(other.top, greaterThanOrEqualTo(amount.bottom - 1));
      expect(rate.top, greaterThanOrEqualTo(other.bottom));
      // Both amounts end at the same edge.
      expect(other.right, closeTo(amount.right - 6, 1));
      expect(tester.takeException(), isNull);
      // A tap opens the two sides.
      await tester.tap(find.byKey(const ValueKey("item-rate-line")));
      await settle(tester);
      expect(find.byKey(const ValueKey("transfer-amounts-done")), findsOneWidget);
    });
  }

  testWidgets("without a known rate the sheet asks for the amount", (tester) async {
    CompositeDraft draft = await savedBill(tester, 20, "cash");
    expect(await linesAfter(tester, draft, ["points"]), ["No rate for PTS"]);
    expect(find.text("Done"), findsNothing);
    await tester.tap(find.text("Enter Amount"));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("transfer-amounts-done")));
    await settle(tester);
    expect(find.byKey(const ValueKey("transfer-amounts-done")), findsOneWidget, reason: "one amount is missing");
    await tester.tap(find.descendant(
        of: find.byKey(const ValueKey("transfer-amount-from")), matching: find.text("0 PTS")));
    await settle(tester);
    await tester.tap(find.descendant(of: find.byType(CalculatorButton), matching: find.text("7")));
    await settle(tester);
    await tester.tap(find.text("Set Amount"));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("transfer-amounts-done")));
    await settle(tester);
    expect(await savedSide(tester, draft), ("points", -7));
    expect(tester.takeException(), isNull);
  });

  Finder side(String key, String text) => find.descendant(of: find.byKey(ValueKey(key)), matching: find.text(text));

  Future<void> type(WidgetTester tester, Finder at, String digits) async {
    await tester.tap(at);
    await settle(tester);
    for (String digit in digits.split("")) {
      await tester.tap(find.descendant(of: find.byType(CalculatorButton), matching: find.text(digit)));
      await settle(tester);
    }
    await tester.tap(find.text("Set Amount"));
    await settle(tester);
  }

  // A new item starts with what is not itemized, 20, which isn't what the user wants to send.
  for (var (String what, String key, String shown, String digits, double saved, String rate) in [
    // The amount that wasn't typed goes on following the other one.
    ("the other account's amount", "transfer-amount-to", "4 EUR", "10", -100, "× 0.2"),
    ("the purchase's amount", "transfer-amount-from", "20 RON", "50", -50, "× 0.4"),
  ]) {
    testWidgets("typing $what of a new item converts it at the rate of the day", (tester) async {
      CompositeDraft draft = await savedBill(tester, 20, "cash");
      CompositeItemDraft item =
          CompositeItemDraft(amount: -20, kind: CompositeItemKind.transfer, transferWalletPk: "euro");
      AllWallets wallets = await dbWork(tester, () => allWalletsOf(db));
      await pumpAndRun(tester, (context) async {
        CompositeItemSheetResult? result =
            await openCompositeItemSheet(context, item: item, draft: draft, isNew: true);
        if (result?.item != null) item = result!.item!;
      }, wallets: wallets);
      await tester.tap(find.byKey(const ValueKey("item-rate-line")));
      await settle(tester);
      await type(tester, side(key, shown), digits);
      expect(side("transfer-amount-from", "50 RON"), findsOneWidget);
      expect(side("transfer-amount-to", "10 EUR"), findsOneWidget);
      expect(side("transfer-rate", "× 0.2"), findsOneWidget);
      await type(tester, side("transfer-amount-to", "10 EUR"), "20");
      expect(side("transfer-rate", rate), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("transfer-amounts-done")));
      await settle(tester);
      await tester.tap(find.text("Done"));
      await settle(tester);
      expect((item.amount, item.legAmount), (saved, 20));
    });
  }

  testWidgets("nothing saves a transfer at a rate that nobody knows", (tester) async {
    CompositeDraft draft = await savedBill(tester, 20, "cash");
    draft.items[1].transferWalletPk = "points";
    await dbWork(tester, () async {
      await expectLater(saveComposite(db, draft),
          throwsA(isA<CompositeError>().having((e) => e.reason, "reason", "transfer-item-rate-missing")));
    });
  });
}

Future<AllWallets> allWalletsOf(FinanceDatabase db) async {
  List<TransactionWallet> list = await db.select(db.wallets).get();
  return AllWallets(list: list, indexedByPk: {for (TransactionWallet w in list) w.walletPk: w});
}
