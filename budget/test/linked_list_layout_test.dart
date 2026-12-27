import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryAmount.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:budget/pages/transactionFilters.dart' show SearchFilters;
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// Fees in the group of a transfer, and linked transactions under a bill and a purchase. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    globalExpandedComposites.value = {};
    globalSelectedID.value = {};
  });

  // Shows the list of all transactions, or of one account, on a screen that is 360 dp wide.
  Future<FinanceDatabase> pumpList(WidgetTester tester, Future<void> Function(FinanceDatabase db) seed,
      {double scale = 1, SearchFilters? filters}) async {
    phoneScreen(tester, width: 360, height: 2000);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (String c in ["0", "phone", "tv", "fees", "games"]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(c), name: c == "0" ? "Transfer" : c == "fees" ? "Bank fees" : c, order: 1));
      }
      await seed(db);
    });
    await pumpExternalApp(
      tester,
      WatchAllComposites(
        child: WatchAllLinks(
          child: Scaffold(
            body: SingleChildScrollView(
              child: TransactionEntries(
                null,
                null,
                renderType: TransactionEntriesRenderType.nonSlivers,
                listID: "links",
                searchFilters: filters,
              ),
            ),
          ),
        ),
      ),
      textScale: scale,
    );
    await settle(tester);
    await settle(tester);
    return db;
  }

  Finder entryOf(String pk) =>
      find.byWidgetPredicate((w) => w is TransactionEntry && w.transaction.transactionPk == pk);
  Finder itemOf(String name) => find.byWidgetPredicate((w) => w is CompositeItemRow && w.item.name == name);
  Rect icon(WidgetTester tester, Finder row) =>
      tester.getRect(find.descendant(of: row, matching: find.byType(CategoryIcon)).first);
  Rect amount(WidgetTester tester, Finder row) =>
      tester.getRect(find.descendant(of: row, matching: find.byType(TransactionEntryAmount)).first);
  double top(WidgetTester tester, Finder row) => tester.getRect(row).top;

  for (double scale in [1.0, 1.5]) {
    testWidgets('linked rows of a bill have the layout of its items, at text scale $scale', (tester) async {
      late String bill;
      await pumpList(tester, scale: scale, (db) async {
        bill = await addBill(db, repeats: false);
        String tv = (await itemsOf(db, bill)).last.transactionPk;
        await addRow(db, "card fee", -1.2, category: "fees", to: wholeCompositeKey(bill), repeats: false,
            date: dueDay.add(const Duration(hours: 1)));
        await addRow(db, "tv back", 5, category: "tv", to: tv, type: TransactionLinkType.refund, repeats: false);
        await addRow(db, "late back", 2, category: "phone", to: wholeCompositeKey(bill),
            type: TransactionLinkType.refund, repeats: false, date: dueDay.add(const Duration(days: 3)));
      });
      // They stay visible while the items are collapsed.
      expect(find.byType(CompositeHeaderRow), findsOneWidget);
      expect(tester.getSize(entryOf("card fee")).height, greaterThan(30));
      expect(find.descendant(of: find.byType(CompositeHeaderRow), matching: find.textContaining("7 RON back")),
          findsOneWidget, reason: "the whole bill and its item together");
      toggleCompositeExpanded(bill);
      await settle(tester);
      expect(tester.takeException(), isNull);

      List<Finder> rows = [itemOf("Plan"), itemOf("TV"), entryOf("card fee"), entryOf("tv back")];
      List<double> tops = [for (Finder r in rows) top(tester, r)];
      expect(tops, [...tops]..sort());
      Rect item = icon(tester, itemOf("TV"));
      for (Finder r in [entryOf("card fee"), entryOf("tv back")]) {
        expect(icon(tester, r).width, closeTo(item.width, 0.01));
        expect(icon(tester, r).height, closeTo(item.height, 0.01));
        // Both icons are level with the middle of their rows, where the connector ends.
        expect(icon(tester, r).center.dy, closeTo(tester.getRect(r).center.dy, 1.5));
        expect(item.center.dy, closeTo(tester.getRect(itemOf("TV")).center.dy, 1.5));
        expect(icon(tester, r).left, closeTo(item.left, 0.5));
        expect(amount(tester, r).right, closeTo(amount(tester, itemOf("TV")).right, 0.5));
        expect(tester.getSize(r).height, closeTo(tester.getSize(itemOf("TV")).height, 1));
      }
      // Only the row for an item names it. The one of another day stands alone and names the bill.
      Finder chip(String pk) => find.descendant(of: entryOf(pk), matching: find.byKey(const ValueKey("link-chip")));
      expect(chip("card fee"), findsNothing);
      expect(find.descendant(of: chip("tv back"), matching: find.textContaining("↩ TV")), findsOneWidget);
      expect(find.descendant(of: chip("late back"), matching: find.textContaining("↩ Phone bill")), findsOneWidget);
      expect(icon(tester, entryOf("late back")).width, greaterThan(item.width));
    });

    testWidgets('the fees of a transfer are rows like its amounts, at text scale $scale', (tester) async {
      // Beside the chip of the account, larger text can leave the one of the category to the counter.
      appStateSettings["showAccountLabelTagInTransactionEntry"] = false;
      await pumpList(tester, scale: scale, (db) async {
        await addTransfer(db, repeats: false);
        await addRow(db, "sent fee", -0.51, category: "fees", to: "out", repeats: false);
        await addRow(db, "received fee", -5, category: "fees", wallet: "cash", to: "in", repeats: false);
        await addRow(db, "late fee", -2, category: "fees", to: "out", repeats: false,
            date: dueDay.add(const Duration(days: 2)));
      });
      expect(tester.takeException(), isNull);
      List<Finder> rows = [entryOf("out"), entryOf("sent fee"), entryOf("in"), entryOf("received fee")];
      List<double> tops = [for (Finder r in rows) top(tester, r)];
      expect(tops, [...tops]..sort());
      for (Finder fee in [entryOf("sent fee"), entryOf("received fee")]) {
        expect(find.descendant(of: fee, matching: find.widgetWithText(TransactionTag, "Bank fees")), findsOneWidget);
        expect(find.descendant(of: fee, matching: find.byKey(const ValueKey("link-chip"))), findsNothing);
        expect(find.descendant(of: fee, matching: find.byType(CategoryIcon)), findsNothing);
        expect(amount(tester, fee).right, closeTo(amount(tester, entryOf("in")).right, 0.5));
        expect(amount(tester, fee).height, amount(tester, entryOf("in")).height);
      }
      double line(String pk) => tester
          .getRect(find.descendant(of: entryOf(pk), matching: find.byType(TransactionEntryTag)))
          .left;
      expect(line("sent fee"), line("in"));
      expect(find.descendant(of: entryOf("late fee"), matching: find.textContaining("↪ out, Jan 28")), findsOneWidget);
    });
  }

  testWidgets('a fee names its account before its category when the rows show accounts', (tester) async {
    await loadTestSettings({"selectedWalletPk": "card", "showAccountLabelTagInTransactionEntry": true});
    await pumpList(tester, (db) async {
      await addTransfer(db, repeats: false);
      await addRow(db, "fee", -0.51, category: "fees", to: "out", repeats: false);
    });
    double left(String text) => tester
        .getRect(find.descendant(of: entryOf("fee"), matching: find.widgetWithText(TransactionTag, text)).first)
        .left;
    expect(left("Card"), lessThan(left("Bank fees")));
  });

  testWidgets('a list of one account has the fee under its side', (tester) async {
    await pumpList(tester, filters: SearchFilters(walletPks: ["card"]), (db) async {
      await addTransfer(db, repeats: false);
      await addRow(db, "fee", -0.51, category: "fees", to: "out", repeats: false);
    });
    expect(entryOf("in"), findsNothing);
    expect(top(tester, entryOf("fee")), greaterThan(top(tester, entryOf("out"))));
    expect(icon(tester, entryOf("fee")).width, lessThan(icon(tester, entryOf("out")).width));
    expect(find.descendant(of: entryOf("fee"), matching: find.byKey(const ValueKey("link-chip"))), findsNothing);
  });

  testWidgets('an itemized refund names its purchase once, in the header', (tester) async {
    late String refund;
    await pumpList(tester, (db) async {
      await addRow(db, "game", -480, repeats: false, date: dueDay.subtract(const Duration(days: 4)));
      refund = await addBill(db, repeats: false, items: [
        for (String name in ["Box", "Voucher"])
          billItem(name, 30, "games")
            ..linkedTransactionFk = "game"
            ..linkType = TransactionLinkType.refund,
      ]);
    });
    toggleCompositeExpanded(refund);
    await settle(tester);
    expect(find.byKey(const ValueKey("composite-link-chip")), findsOneWidget);
    expect(find.byKey(const ValueKey("item-link-chip")), findsNothing);
    expect(find.descendant(of: entryOf("game"), matching: find.textContaining("60 RON back")), findsOneWidget);
  });
}
