import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/deleteExternalSheet.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart' show PayerLine;
import 'package:budget/widgets/transactionItems/deleteItemized.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// What the app says about a purchase that several accounts paid when one of its rows is deleted, how it counts them, and
// how the page of a bank transaction shows them. Garden Depot is 340: 300 from the card and 40 from cash.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late MatchingFixture f;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    currenciesJSON = jsonDecode(File("assets/static/generated/currencies.json").readAsStringSync());
    await loadAppFonts();
  });
  tearDownAll(() => currenciesJSON = {});

  CompositeItemDraft bought(double amount, [String name = ""]) =>
      CompositeItemDraft(name: name, amount: amount, kind: CompositeItemKind.expense, categoryPk: "food");
  CompositeItemDraft paidFrom(String wallet, double amount, {double? leg}) => CompositeItemDraft(
      amount: amount, kind: CompositeItemKind.transfer, transferWalletPk: wallet, legAmount: leg);

  // Saves the purchase and returns the row of the cash account.
  Future<(CompositeDraft, Transaction)> seed(WidgetTester tester, {List<CompositeItemDraft>? items}) async {
    f = await openReviewFixture(tester);
    CompositeDraft draft = CompositeDraft(
      name: "Garden Depot",
      walletPk: "card",
      date: daysAgo(3),
      total: -300,
      categoryPk: "food",
      items: items ?? [bought(-340), paidFrom("cash", 40)],
    );
    Transaction leg = await dbWork(tester, () async {
      appStateSettings.addAll({
        "customNumberFormat": true,
        "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.5},
      });
      await f.db.update(f.db.categories).write(const CategoriesCompanion(iconName: Value("image.png")));
      await saveComposite(f.db, draft);
      return f.db.getTransactionFromPk(draft.items.firstWhere((item) => item.isTransfer).legPk!);
    });
    return (draft, leg);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder.first);
    await settle(tester);
  }

  Future<Map<String, double>> balances(WidgetTester tester) => dbWork(tester, () async {
        Map<String, double> sums = {};
        for (Transaction t in await f.db.select(f.db.transactions).get()) {
          sums[t.walletFk] = sumOf([sums[t.walletFk] ?? 0, t.amount]);
        }
        return sums;
      });

  for (double textScale in [1.0, 1.3]) {
    for (var (String button, Map<String, double> after) in [
      ("Lower the Price", {"card": -300.0}),
      ("Keep the Price", {"card": -340.0}),
    ]) {
      testWidgets("deleting what an account paid asks about the price: $button, at $textScale", (tester) async {
        var (_, Transaction leg) = await seed(tester);
        await pumpAndRun(
            tester,
            (context) => deleteTransactionPopup(context,
                transaction: leg, category: null, routesToPopAfterDelete: RoutesToPopAfterDelete.None),
            size: const Size(360, 900),
            textScale: textScale);
        await settleIo(tester, until: () async => find.text("Lower the Price").evaluate().isNotEmpty);
        expect(find.text("Garden Depot: the price goes from lei340 to lei300, or Card pays lei340"), findsOneWidget);
        expect(find.text("Delete"), findsNothing);
        expect(tester.takeException(), isNull);
        await tap(tester, find.text(button));
        await settleIo(tester, until: () async => (await balances(tester)).length == 1);
        expect(await balances(tester), after);
        await dismissSnackbars(tester);
      });
    }
  }

  for (var (String what, List<CompositeItemDraft> items, String title) in [
    ("without items", <CompositeItemDraft>[], "Delete Transaction?"),
    ("with one", [bought(-90, "Pots")], "Delete transaction with 1 item?"),
    ("with two", [bought(-90, "Pots"), bought(-50, "Shovel")], "Delete transaction with 2 items?"),
  ]) {
    testWidgets("the question about the whole purchase counts its items as lists do, $what", (tester) async {
      double rest = -340 - sumOf(items.map((item) => item.amount));
      var (CompositeDraft draft, _) = await seed(tester, items: [...items, bought(rest), paidFrom("cash", 40)]);
      Transaction whole = await dbWork(tester, () async => (await storedTransaction(f.db, wholeCompositeKey(draft.compositePk!)))!);
      await pumpAndRun(
          tester,
          (context) => deleteItemizedPopup(context, whole,
              linked: const [], routesToPopAfterDelete: RoutesToPopAfterDelete.None));
      await settleIo(tester, until: () async => find.text("Delete").evaluate().isNotEmpty);
      expect(find.text(title), findsOneWidget);
    });
  }

  testWidgets("a selection counts a purchase as the rows that lists show", (tester) async {
    var (CompositeDraft draft, Transaction leg) = await seed(tester);
    AllComposites composites = await dbWork(tester, () async {
      await saveComposite(
          f.db,
          CompositeDraft(name: "Peak Sports", walletPk: "card", date: daysAgo(2), total: -200, categoryPk: "food", items: [
            bought(-60, "Gloves"),
            bought(-50, "Scarf"),
            bought(-120),
            paidFrom("cash", 30),
          ]));
      return loadAllComposites(f.db);
    });
    List<String> all = await dbWork(tester,
        () async => [for (Transaction t in await f.db.select(f.db.transactions).get()) t.transactionPk]);
    expect(all, hasLength(3 + 5));
    // Garden Depot, the gloves and the scarf.
    expect(composites.rowsAmong(all), 3);
    // The row of the cash account alone, in its own list.
    expect(composites.rowsAmong([leg.transactionPk]), 1);
    expect(composites.rowsAmong([for (CompositeItemDraft item in draft.items) item.transactionPk!, leg.transactionPk]), 1);
  });

  // A bank row of `wallet` that is linked to `entry`.
  Future<(ExternalTransaction, ExternalAccount)> linkedRow(
      WidgetTester tester, String wallet, double amount, CashcavalEntryRef entry) =>
      dbWork(tester, () async {
        ExternalAccount bank = await f.db.externalAccountsDao.accountOfWallet(wallet) ??
            await f.db.externalAccountsDao.createAccount(
                walletPk: wallet, currency: "ron", name: "Southbank card", kind: ExternalAccountKind.card,
                matchFrom: daysAgo(60));
        ExternalSource source = await f.db.externalAccountsDao
            .sourceOfKind(bank.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
        await ExternalImporter(f.db).apply(ExternalImportRequest(
            accountPk: bank.externalAccountPk,
            sourcePk: source.externalSourcePk,
            rows: [MatchingFixture.row(daysAgo(3), amount, "Garden Depot")]));
        ExternalTransaction row =
            (await f.db.select(f.db.externalTransactions).get()).firstWhere((x) => x.amount == amount);
        await linkExternal(f.db, row.externalTransactionPk, entry);
        return (row, bank);
      });

  for (double textScale in [1.0, 1.5]) {
    testWidgets("deleting a bank transaction with the row of an account says what the price becomes, at $textScale",
        (tester) async {
      var (_, Transaction leg) = await seed(tester);
      var (ExternalTransaction row, ExternalAccount bank) =
          await linkedRow(tester, "cash", -40, CashcavalEntryRef(transactionPk: leg.transactionPk));
      await pumpAndRun(tester, (context) => openDeleteExternals(context, [(row, bank)]),
          size: const Size(360, 900), textScale: textScale);
      await settleIo(tester, until: () async => find.byType(DeleteExternalSheet).evaluate().isNotEmpty);
      expect(find.text("The price of Garden Depot goes from lei340 to lei300"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap(tester, find.byKey(const ValueKey("external-delete-entries")));
      await tap(tester, find.byKey(const ValueKey("external-delete-confirm")));
      await settleIo(tester, until: () async => (await balances(tester)).length == 1);
      expect(await balances(tester), {"card": -300});
      await dismissSnackbars(tester);
    });

    testWidgets("the page of a bank transaction shows who paid, as lists do, at $textScale", (tester) async {
      var (CompositeDraft draft, _) = await seed(tester, items: [bought(-90, "Pots"), bought(-250), paidFrom("cash", 40)]);
      var (ExternalTransaction row, _) =
          await linkedRow(tester, "card", -300, CashcavalEntryRef(compositePk: draft.compositePk));
      await pumpAndRun(tester,
          (context) => pushRoute(context, ExternalTransactionPage(externalTransactionPk: row.externalTransactionPk)),
          size: const Size(360, 1600), textScale: textScale);
      Finder linked = find.byKey(const ValueKey("external-in-cashcaval-linked"));
      await settleIo(tester, until: () async => linked.evaluate().isNotEmpty);
      Finder within(String text) => find.descendant(of: linked, matching: find.textContaining(text));
      expect(within("340"), findsOneWidget);
      expect(find.descendant(of: linked, matching: find.byType(PayerLine)), findsNWidgets(2));
      for (String text in ["Garden Depot", "Card", "300", "Cash", "40", "Pots"]) {
        expect(within(text), findsWidgets, reason: text);
      }
      expect(within("Balance Correction"), findsNothing);
      expect(within("250"), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
