import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/compositeExport.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/exportCSV.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionLabel.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/throwaway_database.dart';
import 'helpers/widget_harness.dart';

// The other side of a transfer item is titled like its purchase wherever the app names it.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  // Saves a purchase of `card` with 20 from or to `cash`, and returns the key of the side in `cash`.
  Future<String> purchase(FinanceDatabase db,
      {String name = "FreshMart", String item = "", double amount = 20, DateTime? date}) async {
    CompositeDraft draft = CompositeDraft(name: name, walletPk: "card", date: date ?? daysAgo(3), items: [
      CompositeItemDraft(amount: -100, kind: CompositeItemKind.expense, categoryPk: "food"),
      CompositeItemDraft(
          name: item, amount: amount, kind: CompositeItemKind.transfer, transferWalletPk: "cash"),
    ]);
    await saveComposite(db, draft);
    return draft.items[1].legPk!;
  }

  Future<void> pumpCashAccount(WidgetTester tester, MatchingFixture f, {int layout = 0, double textScale = 1}) async {
    appStateSettings["transactionEntryLayoutType"] = layout;
    AllComposites composites = await dbWork(tester, () => loadAllComposites(f.db));
    await pumpAndRun(
      tester,
      (context) => Navigator.of(context).push(MaterialPageRoute(
        builder: (context) => Provider<AllComposites>.value(
          value: composites,
          child: const Scaffold(
            body: SingleChildScrollView(
              child: TransactionEntries(null, null,
                  walletFks: ["cash"], renderType: TransactionEntriesRenderType.nonSlivers, listID: "cash"),
            ),
          ),
        ),
      )),
      size: const Size(360, 800),
      textScale: textScale,
    );
  }

  for (int layout in [0, 1]) {
    for (var (String what, String item, double amount, String title, List<String> chips) in [
      ("money from the account", "", 20, "FreshMart", ["Cash", "→ Card"]),
      ("money to the account", "", -20, "FreshMart", ["Cash", "← Card"]),
      ("an item with a name", "Friends' share", -20, "Friends' share", ["Cash", "← Card", "FreshMart"]),
    ]) {
      testWidgets("the page of the other account names the purchase in layout $layout: $what", (tester) async {
        MatchingFixture f = await openReviewFixture(tester);
        await dbWork(tester, () async {
          await f.db.update(f.db.categories).write(const CategoriesCompanion(iconName: Value("image.png")));
          return purchase(f.db, item: item, amount: amount);
        });
        await pumpCashAccount(tester, f, layout: layout, textScale: layout == 0 ? 1.3 : 1);
        expect(find.byType(CompositeHeaderRow), findsNothing);
        Finder row = find.byType(TransactionEntry);
        expect(find.descendant(of: row, matching: find.text(title)), findsOneWidget);
        // The account of the row comes first, then the one at the other end. Larger text leaves room for these two.
        bool fits = layout == 1 || chips.length < 3;
        List<double> places = [
          for (String chip in fits ? chips : [...chips.take(2), "+1"])
            tester.getTopLeft(find.descendant(of: row, matching: find.text(chip))).dx,
        ];
        expect(places, orderedEquals([...places]..sort()));
        expect(tester.takeException(), isNull);
      });
    }
  }

  group("without widgets", () {
    late MatchingFixture f;
    setUp(() async => await (f = MatchingFixture()).setUp(matchFrom: daysAgo(60)));
    tearDown(() => f.tearDown());

    Future<Set<String>> found(String query) async => {
          for (TransactionWithCategory t in await f.db
              .getTransactionCategoryWithDay(null, null,
                  search: query, budgetTransactionFilters: null, memberTransactionFilters: null)
              .first)
            t.transaction.walletFk
        };

    test("the search finds it by the name that its row shows", () async {
      await purchase(f.db);
      await f.cashcaval("coffee", "Coffee", -3, daysAgo(3), wallet: "savings");
      expect(await found("freshmart"), {"card", "cash"});
      expect(await found("coffee"), {"savings"});
    });

    test("cards, messages and the balance check call it like its purchase", () async {
      String leg = await purchase(f.db);
      String named = await purchase(f.db, item: "Friends' share");
      String unnamed = await purchase(f.db, name: "");
      Map<String, String> titles = {
        for (var MapEntry(:key, :value) in (await resolveEntries(f.db, {
          for (String pk in [leg, named, unnamed]) CashcavalEntryRef(transactionPk: pk)
        })).entries)
          key.transactionPk!: value.title
      };
      expect(titles, {leg: "FreshMart", named: "Friends' share", unnamed: "Balance Correction"});
      expect(await getTransactionLabel(await f.db.getTransactionFromPk(leg)), "FreshMart");
      expect(await getTransactionLabel(await f.db.getTransactionFromPk(named)), "Friends' share");
      expect(await getTransactionLabel(await f.db.getTransactionFromPk(unnamed)), "Balance Correction");
    });

    test("a bank row of the other account links by the name of the purchase", () async {
      ExternalAccount cash = await f.db.externalAccountsDao.createAccount(
        walletPk: "cash",
        currency: "ron",
        name: "Southbank card",
        kind: ExternalAccountKind.card,
        matchFrom: daysAgo(60),
      );
      ExternalSource source = await f.db.externalAccountsDao
          .sourceOfKind(cash.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
      String leg = await purchase(f.db);
      await f.cashcaval("other", "Garage", -20, daysAgo(3), wallet: "cash", category: "transport");
      await ExternalImporter(f.db).apply(ExternalImportRequest(
        accountPk: cash.externalAccountPk,
        sourcePk: source.externalSourcePk,
        rows: [MatchingFixture.row(daysAgo(3), -20, "FreshMart")],
      ));
      await runMatchingForAccount(f.db, cash.externalAccountPk);
      expect([
        for (ExternalMatch m in await f.db.select(f.db.externalMatches).get())
          if (m.kind == ExternalMatchKind.autoLinked) m.entryRef!.transactionPk
      ], [leg]);
    });

    test("when the items are merged, both sides of the transfer keep one title", () async {
      String leg = await purchase(f.db);
      String composite = (await itemOfLeg(f.db, leg))!.compositeFk!;
      await mergeComposite(f.db, composite, "food");
      expect((await f.db.getTransactionFromPk(leg)).name, "FreshMart");
    });

    test("a purchase that is left with its transfer alone gives both sides its name", () async {
      String leg = await purchase(f.db);
      Transaction transfer = (await itemOfLeg(f.db, leg))!;
      await (f.db.delete(f.db.transactions)
            ..where((t) => t.compositeFk.equals(transfer.compositeFk!) & t.categoryFk.equals("food")))
          .go();
      await repairComposites(f.db);
      expect([
        for (String pk in [leg, transfer.transactionPk]) (await f.db.getTransactionFromPk(pk)).name
      ], ["FreshMart", "FreshMart"]);
    });

    test("the CSV file says which purchase it belongs to", () async {
      await purchase(f.db);
      List<TransactionWithCategory> rows = await f.db
          .getTransactionCategoryWithDay(null, null, budgetTransactionFilters: null, memberTransactionFilters: null)
          .first;
      String csv = utf8.decode(transactionsCsv(rows,
              composites: await loadAllComposites(f.db), categoryNames: const {}, driveFileIds: const {})
          .toBytes());
      List<String> legLines = [for (String line in csv.split("\n")) if (line.contains(",leg,")) line];
      expect(legLines.single, contains("FreshMart"));
    });
  });

  test("Cashew gets the same name for both sides", () async {
    Directory folder = Directory.systemTemp.createTempSync("cashcaval-other-side");
    addTearDown(() => folder.deleteSync(recursive: true));
    MatchingFixture f = MatchingFixture();
    await f.setUp(executor: throwawayDatabase(File("${folder.path}/cashcaval.sqlite")));
    await purchase(f.db);
    await purchase(f.db, name: "Bistro", item: "Friends' share", amount: -20);
    await f.db.customStatement("VACUUM INTO ?", ["${folder.path}/snapshot.sqlite"]);
    await f.tearDown();
    sqlite.Database snapshot = sqlite.sqlite3.open("${folder.path}/snapshot.sqlite");
    prepareCashewExport(snapshot, steps: [compositesExportStep]);
    expect([
      for (sqlite.Row row
          in snapshot.select("SELECT name FROM transactions WHERE wallet_fk = 'cash' ORDER BY name"))
        row["name"]
    ], ["Bistro: Friends' share", "FreshMart"]);
    snapshot.dispose();
  });
}
