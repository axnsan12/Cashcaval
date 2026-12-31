import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/navigationFramework.dart' show snackbarKey;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/itemized_page.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/widget_harness.dart';

// Bank rows and a due bill, which waits as one entry with its total, and the fee of a due transfer. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  DateTime noon(int days) => daysAgo(days).add(const Duration(hours: 12));

  Future<MatchingFixture> open(WidgetTester tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings["notificationsUpcomingTransactions"] = false;
    appStateSettings["canShowTransactionActionButtonTip"] = false;
    return f;
  }

  // Adds a phone bill of 65 that is due on `date` and repeats each month.
  Future<String> addBill(MatchingFixture f, DateTime date, {List<CompositeItemDraft>? items, double? total, TransactionCurrency? currency}) async =>
      (await saveComposite(
      f.db,
      CompositeDraft(
        name: "Voltmobile",
        walletPk: "card",
        date: date,
        paid: false,
        total: total,
        currency: currency,
        schedule: CompositeSchedule(
          type: TransactionSpecialType.repetitive,
          reoccurrence: BudgetReoccurence.monthly,
          periodLength: 1,
          repeatDay: followsDate,
          createdAnotherFutureTransaction: false,
        ),
        items: items ?? [
          CompositeItemDraft(name: "Plan", amount: -45, kind: CompositeItemKind.expense, categoryPk: "food"),
          CompositeItemDraft(name: "TV", amount: -20, kind: CompositeItemKind.expense, categoryPk: "transport"),
        ],
      )))!;

  Future<List<double>> amounts(WidgetTester tester, MatchingFixture f, String pk) => dbWork(
      tester, () async => [for (Transaction t in await itemsOf(f.db, pk)) t.amount]);

  Future<List<bool>> paid(WidgetTester tester, MatchingFixture f, String pk) =>
      dbWork(tester, () async => [for (Transaction t in await itemsOf(f.db, pk)) t.paid]);

  Future<String?> linkedTo(WidgetTester tester, MatchingFixture f, String text) => dbWork(
      tester, () async => (await linkOf(f.db, (await f.external(text)).externalTransactionPk))?.key);

  for ((double, List<double>) c in [
    (-65, [-45, -20]),
    (-66.2, [-45, -20, -1.2]),
    (-63, [-43, -20]),
  ]) {
    testWidgets("a row of ${c.$1} is suggested for the bill, pays it, and Undo takes it back", (tester) async {
      MatchingFixture f = await open(tester);
      late String bill;
      await dbWork(tester, () async {
        bill = await addBill(f, noon(-3));
        await f.notify([MatchingFixture.row(daysAgo(1), c.$1, "VOLTMOBILE")]);
        await f.run();
      });
      ExternalMatch match = (await dbWork(tester, () => f.matchOf("VOLTMOBILE")))!;
      expect((match.kind, entryKey(match.entryRef!)), (ExternalMatchKind.markPaidSuggested, "c:$bill"));

      await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk), size: const Size(400, 2000));
      expect(find.text("Voltmobile"), findsWidgets);
      expect(tester.takeException(), isNull);
      await tapKey(tester, "review-card-primary");
      expect(await amounts(tester, f, bill), c.$2);
      expect(await paid(tester, f, bill), everyElement(isTrue));
      expect(await linkedTo(tester, f, "VOLTMOBILE"), "c:$bill");
      String next = updatePredictableKey(bill);
      expect((await amounts(tester, f, next), await paid(tester, f, next)).toString(), "([-45.0, -20.0], [false, false])");

      snackbarKey.currentState!.currentQueue.single.onTap!();
      await settleLong(tester);
      expect(await amounts(tester, f, bill), [-45, -20]);
      expect(await paid(tester, f, bill), [false, false]);
      expect(await amounts(tester, f, next), isEmpty);
      expect(await linkedTo(tester, f, "VOLTMOBILE"), isNull);
      await dismissSnackbars(tester);
    });
  }

  testWidgets("the picker offers a due bill once, as one entry that the row pays", (tester) async {
    MatchingFixture f = await open(tester);
    late String bill;
    await dbWork(tester, () async {
      bill = await addBill(f, noon(-3));
      await f.notify([
        MatchingFixture.row(daysAgo(1), -65, "PAYPOINT"),
        MatchingFixture.row(daysAgo(1), 65, "TUDOR SAVA"),
      ]);
      await f.run();
    });
    await dbWork(tester, () async {
      List<ReviewEntryChoice> out = await cashcavalEntriesNear(f.db, f.account, [await f.external("PAYPOINT")]);
      expect([for (ReviewEntryChoice c in out) (c.entry.key, c.pending, c.entry.resolved.total)], [("c:$bill", true, -65)]);
      // Money that came in can't pay it.
      expect(await cashcavalEntriesNear(f.db, f.account, [await f.external("TUDOR")]), isEmpty);
    });
    // The item of a bill never waits on its own.
    expect(await dbWork(tester, () async => [for (Transaction t in await itemsOf(f.db, bill)) entryKey(entryRefOf(t))]),
        everyElement("c:$bill"));
  });

  testWidgets("Use Bank Amount changes a paid bill by the same rule", (tester) async {
    MatchingFixture f = await open(tester);
    late String bill;
    await dbWork(tester, () async {
      bill = await addBill(f, noon(2));
      CompositeDraft draft = (await loadCompositeDraft(f.db, bill))!
        ..paid = true
        ..schedule = const CompositeSchedule();
      await saveComposite(f.db, draft);
      await f.notify([MatchingFixture.row(daysAgo(2), -66.2, "VOLTMOBILE")]);
      String row = (await f.external("VOLTMOBILE")).externalTransactionPk;
      await linkExternal(f.db, row, CashcavalEntryRef(compositePk: bill));
      expect(await useBankAmount(f.db, [row]), isTrue);
    });
    expect(await amounts(tester, f, bill), [-45, -20, -1.2]);
  });

  testWidgets("Use Bank Amount keeps a rest that nothing is left for", (tester) async {
    MatchingFixture f = await open(tester);
    late String bill;
    await dbWork(tester, () async {
      bill = await addBill(f, noon(2), total: -1850, items: [
        CompositeItemDraft(name: "Rent", amount: -1700, kind: CompositeItemKind.expense, categoryPk: "food"),
        CompositeItemDraft(amount: -150, kind: CompositeItemKind.expense, categoryPk: "food"),
      ]);
      await f.notify([MatchingFixture.row(daysAgo(2), -1700, "VOLTMOBILE")]);
      String row = (await f.external("VOLTMOBILE")).externalTransactionPk;
      await linkExternal(f.db, row, CashcavalEntryRef(compositePk: bill));
      expect(await useBankAmount(f.db, [row]), isTrue);
    });
    expect(await amounts(tester, f, bill), [-1700, 0]);
    expect(await linkedTo(tester, f, "VOLTMOBILE"), "c:$bill");
  });

  // Opens a fixture where one euro is 5.00 lei, with a bill of 14 euros: 10 and 4.
  Future<(MatchingFixture, String)> openEuroBill(WidgetTester tester, {bool paid = false}) async {
    MatchingFixture f = await open(tester);
    late String bill;
    await dbWork(tester, () async {
      appStateSettings["cachedCurrencyExchange"] = {"eur": 0.9, "ron": 4.5, "usd": 1.0};
      currentDatedRates = await loadDatedRates(f.db);
      bill = await addBill(f, noon(-3), items: [
        for ((String, double) item in [("Server", -10), ("Domain", -4)])
          CompositeItemDraft(name: item.$1, amount: item.$2, kind: CompositeItemKind.expense, categoryPk: "food"),
      ], total: -14, currency: TransactionCurrency.atRate(originalAmount: -14, originalCurrency: "eur", rate: 5));
      if (!paid) return;
      await saveComposite(f.db, (await loadCompositeDraft(f.db, bill))!
        ..paid = true
        ..schedule = const CompositeSchedule());
    });
    addTearDown(() => currentDatedRates = DatedRates.empty());
    return (f, bill);
  }

  Future<List<double?>> euros(WidgetTester tester, MatchingFixture f, String pk) => dbWork(
      tester, () async => [for (Transaction t in await itemsOf(f.db, pk)) t.originalAmount]);

  testWidgets("a row in lei pays a bill in euros, which keeps its euros", (tester) async {
    var (MatchingFixture f, String bill) = await openEuroBill(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(1), -71.4, "VOLTMOBILE", originalAmount: -14, originalCurrency: "EUR")]);
      await f.run();
    });
    ExternalMatch match = (await dbWork(tester, () => f.matchOf("VOLTMOBILE")))!;
    expect((match.kind, entryKey(match.entryRef!)), (ExternalMatchKind.markPaidSuggested, "c:$bill"));
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk), size: const Size(400, 2000));
    await tapKey(tester, "review-card-primary");
    expect(await euros(tester, f, bill), [-10, -4]);
    expect(await amounts(tester, f, bill), [-51, -20.4]);
    expect(await paid(tester, f, bill), everyElement(isTrue));
    // The next one costs what its day says, not what the bank charged for this one.
    String next = updatePredictableKey(bill);
    expect((await euros(tester, f, next), await amounts(tester, f, next)).toString(), "([-10.0, -4.0], [-50.0, -20.0])");

    snackbarKey.currentState!.currentQueue.single.onTap!();
    await settleLong(tester);
    expect((await euros(tester, f, bill), await amounts(tester, f, bill)).toString(), "([-10.0, -4.0], [-50.0, -20.0])");
    expect(await paid(tester, f, bill), [false, false]);
    expect(await amounts(tester, f, next), isEmpty);
    await dismissSnackbars(tester);
  });

  testWidgets("Use Bank Amount gives a bill in euros what the bank says, in both currencies", (tester) async {
    var (MatchingFixture f, String bill) = await openEuroBill(tester, paid: true);
    late String row;
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(-3), -76.5, "VOLTMOBILE", originalAmount: -15, originalCurrency: "EUR")]);
      row = (await f.external("VOLTMOBILE")).externalTransactionPk;
      await linkExternal(f.db, row, CashcavalEntryRef(compositePk: bill));
    });
    // The bank says another amount in euros, so it doesn't settle the bill by itself.
    expect(await amounts(tester, f, bill), [-50, -20]);
    expect(await dbWork(tester, () => useBankAmount(f.db, [row])), isTrue);
    expect(await euros(tester, f, bill), [-10, -4, -1]);
    expect(await amounts(tester, f, bill), [-51, -20.4, -5.1]);
    await dbWork(tester, () async {
      CompositeDraft draft = (await loadCompositeDraft(f.db, bill))!;
      expect((draft.total, draft.payment!.accountAmount, draft.notItemized), (-15, -76.5, 0));
      expect(await repairComposites(f.db), isFalse);
      expect(await repairTransactionCurrencies(f.db), isFalse);
    });
  });

  for (CompositeItemKind kind in [CompositeItemKind.expense, CompositeItemKind.income]) {
    testWidgets("a bill that is due at 0 waits for money of its own direction: ${kind.name}", (tester) async {
      MatchingFixture f = await open(tester);
      late String bill;
      await dbWork(tester, () async {
        bill = await addBill(f, noon(-1), items: [
          for (String name in ["Power", "Water"])
            CompositeItemDraft(name: name, amount: 0, kind: kind, categoryPk: "food"),
        ]);
        await f.notify([
          MatchingFixture.row(daysAgo(1), -65, "VOLTMOBILE OUT"),
          MatchingFixture.row(daysAgo(1), 40, "VOLTMOBILE IN"),
        ]);
        await f.run();
      });
      await dbWork(tester, () async {
        for ((String, CompositeItemKind) c in [("OUT", CompositeItemKind.expense), ("IN", CompositeItemKind.income)]) {
          bool fits = c.$2 == kind;
          expect((await f.matchOf(c.$1))?.kind == ExternalMatchKind.markPaidSuggested, fits, reason: c.$1);
          List<ReviewEntryChoice> near = await cashcavalEntriesNear(f.db, f.account, [await f.external(c.$1)]);
          expect([for (ReviewEntryChoice e in near) e.entry.key], fits ? ["c:$bill"] : [], reason: c.$1);
        }
      });
    });
  }

  testWidgets("a transfer paid by its row pays the fee too, and the fee's row then links to it", (tester) async {
    MatchingFixture f = await open(tester);
    const TransactionSpecialType repetitive = TransactionSpecialType.repetitive;
    await dbWork(tester, () async {
      await f.cashcaval("in", "Savings plan", 1000, noon(-2), wallet: "savings", category: "0", paid: false, type: repetitive);
      await f.cashcaval("out", "Savings plan", -1000, noon(-2), category: "0", paired: "in", paid: false, type: repetitive);
      await f.cashcaval("fee", "", -0.51, noon(-2), category: "fees", paid: false, type: repetitive);
      Transaction fee = await f.db.getTransactionFromPk("fee");
      expect(await linkTransaction(f.db, fee, await f.db.getTransactionFromPk("out"), TransactionLinkType.fee), isTrue);
      await f.notify([
        MatchingFixture.row(daysAgo(0), -1000, "OWN TRANSFER"),
        MatchingFixture.row(daysAgo(0), -0.51, "TRANSFER CHARGE"),
      ]);
      await f.run();
    });
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk), size: const Size(400, 2400));
    // The card of a fee without a title shows its category.
    expect(find.text("Fees"), findsOneWidget);
    expect(find.text("Receipt"), findsNothing);
    ExternalMatch match = (await dbWork(tester, () => f.matchOf("OWN TRANSFER")))!;
    expect(entryKey(match.entryRef!), "t:out");
    await dbWork(tester, () async {
      String row = (await f.external("OWN TRANSFER")).externalTransactionPk;
      await reviewLinkRows([row], match.entryRef!, name: "Savings plan");
    });
    await settleLong(tester);
    await dbWork(tester, () async {
      for (String pk in ["in", "out", "fee"]) {
        expect((await f.db.getTransactionFromPk(pk)).paid, isTrue, reason: pk);
      }
      expect((await f.db.getTransactionFromPk("fee")).amount, -0.51);
      expect(mainKeyOf(await f.db.getTransactionFromPk(updatePredictableKey("fee"))), updatePredictableKey("out"));
    });
    ExternalMatch charge = (await dbWork(tester, () => f.matchOf("TRANSFER CHARGE")))!;
    expect(entryKey(charge.entryRef!), "t:fee");
    expect(charge.kind, isNot(ExternalMatchKind.markPaidSuggested));
    await dismissSnackbars(tester);
  });

  testWidgets("picking a row in the editor saves the bill first, then pays it", (tester) async {
    MatchingFixture f = await open(tester);
    late String bill;
    late CompositeDraft draft;
    await dbWork(tester, () async {
      bill = await addBill(f, noon(-3));
      await f.notify([MatchingFixture.row(daysAgo(1), -90, "PAYPOINT")]);
      await f.run();
      draft = (await loadCompositeDraft(f.db, bill))!;
    });
    ExternalTransaction row = await dbWork(tester, () => f.external("PAYPOINT"));
    await pumpAndRun(tester, (context) => openDraft(context, draft), size: const Size(400, 2600));
    await tester.enterText(find.widgetWithText(TextFormField, "Voltmobile").first, "Phone");
    await tester.pump();
    await tapKey(tester, "external-transaction-ghost-chip");
    expect(find.textContaining("Linking marks the transaction paid."), findsOneWidget);
    await tapKey(tester, "external-pick-row-" + row.externalTransactionPk);
    await tapKey(tester, "external-pick-link");
    expect(find.byType(AddTransactionPage), findsNothing);
    expect(await amounts(tester, f, bill), [-45, -20, -25]);
    expect(await paid(tester, f, bill), everyElement(isTrue));
    expect((await dbWork(tester, () => mainTransaction(f.db, wholeCompositeKey(bill))))!.name, "Phone");
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });
}
