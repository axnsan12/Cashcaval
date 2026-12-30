import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/transactionSort.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/chipLine.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/connectorLine.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryAmount.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryExpandedActions.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:budget/pages/transactionFilters.dart' show SearchFilters;
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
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
      {double scale = 1,
      SearchFilters? filters,
      TransactionSort? sort,
      AllWallets? wallets,
      Map<String, List<Tag>> Function()? tags}) async {
    phoneScreen(tester, width: 360, height: 2000);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (String c in ["0", "phone", "tv", "fees", "games"]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(c), name: c == "0" ? "Transfer" : c == "fees" ? "Bank fees" : c, order: 1));
      }
      await seed(db);
    });
    Widget list = WatchAllComposites(
      child: WatchAllLinks(
        child: Scaffold(
          body: SingleChildScrollView(
            child: TransactionEntries(
              null,
              null,
              renderType: TransactionEntriesRenderType.nonSlivers,
              listID: "links",
              searchFilters: filters,
              sort: sort,
            ),
          ),
        ),
      ),
    );
    await pumpExternalApp(
      tester,
      tags == null
          ? list
          : Provider<AllTags>.value(
              value: AllTags(list: [], byTransactionPk: tags()), child: list),
      textScale: scale,
      allWallets: wallets,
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
  // The chip of what came back for a row, for a whole composite or for an item.
  Finder backChip(Finder row) => find.descendant(
      of: row,
      matching: find.byWidgetPredicate((w) =>
          const [ValueKey("back-chip"), ValueKey("composite-back-chip"), ValueKey("item-back-chip")].contains(w.key)));
  void expectBack(WidgetTester tester, Finder row, String? text, {String? reason}) {
    expect(backChip(row), text == null ? findsNothing : findsOneWidget, reason: reason);
    if (text == null) return;
    expect(find.descendant(of: backChip(row), matching: find.text("↩ $text back")), findsOneWidget, reason: reason);
  }

  // Returns where the pieces of the line of `row` are on the screen. An elbow is as high as its line and ends at
  // the icon.
  List<Rect> linesOf(WidgetTester tester, Finder row) {
    RenderBox box = tester.renderObject(find.ancestor(of: row, matching: find.byType(LinkedRowLine)));
    List<Rect> lines = [];
    if (box.size.isEmpty) {
      expect(box, paintsNothing);
      return lines;
    }
    expect(
        box,
        paints
          ..everything((method, arguments) {
            if (arguments.isEmpty || arguments.last is! Paint) return true;
            Paint paint = arguments.last as Paint;
            if (paint.style != PaintingStyle.stroke || paint.strokeWidth != 1.5) return true;
            if (method == #drawLine) lines.add(Rect.fromPoints(arguments[0] as Offset, arguments[1] as Offset));
            if (method == #drawPath) lines.add((arguments[0] as Path).getBounds());
            return true;
          }));
    return [for (Rect line in lines) line.shift(box.localToGlobal(Offset.zero))];
  }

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
      expectBack(tester, find.byType(CompositeHeaderRow), "2 RON", reason: "the money for the item has its own row");
      toggleCompositeExpanded(bill);
      await settle(tester);
      expect(tester.takeException(), isNull);
      expectBack(tester, itemOf("TV"), null);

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
        // The line from the row above ends at the icon's middle.
        expect(linesOf(tester, r).last.bottom, closeTo(icon(tester, r).center.dy, 0.5));
      }
      // Only the row for an item names it. The one of another day stands alone and has the day of the bill.
      Finder chip(String pk) => find.descendant(of: entryOf(pk), matching: find.byKey(const ValueKey("link-chip")));
      expect(chip("card fee"), findsNothing);
      expect(find.descendant(of: chip("tv back"), matching: find.text("↩ TV")), findsOneWidget);
      expect(find.descendant(of: chip("late back"), matching: find.textContaining("↩ Jan 28")), findsOneWidget);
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
      expect(find.descendant(of: entryOf("late fee"), matching: find.textContaining("% Jan 28")), findsOneWidget);
    });
  }

  for (double scale in [1.0, 1.3]) {
    testWidgets('a side of a transfer has its account and not the cashback of its own group, at text scale $scale',
        (tester) async {
      TransactionWallet card = testWallet("card", "Meridian Visa", 0);
      // Larger text leaves no room for an account beside the pay circle and the note.
      bool due = scale == 1;
      await pumpList(
          tester,
          scale: scale,
          wallets: AllWallets(list: [card, testWallets.last], indexedByPk: {"card": card, "cash": testWallets.last}),
          (db) async {
        await addTransfer(db, repeats: due);
        if (due) {
          await (db.update(db.transactions)..where((t) => t.transactionPk.equals("out")))
              .write(const TransactionsCompanion(note: Value("Monthly")));
        }
        await addRow(db, "fee", -1.99, category: "fees", to: "out", repeats: due);
        await addRow(db, "cashback", 2.29, category: "games", to: "out", type: TransactionLinkType.cashback, repeats: due);
      });
      expect(tester.takeException(), isNull);
      List<Finder> rows = [for (String pk in ["out", "cashback", "fee", "in"]) entryOf(pk)];
      List<double> tops = [for (Finder r in rows) top(tester, r)];
      expect(tops, [...tops]..sort());
      expectBack(tester, entryOf("out"), null);
      Finder account = find.descendant(of: entryOf("out"), matching: find.widgetWithText(AccountTag, "Meridian Visa"));
      expect(tester.getSize(account).width, greaterThan(minShrunkChipWidth));
      expect(find.descendant(of: entryOf("out"), matching: find.textContaining("+")), findsNothing);
      expect(tester.getRect(account).right, lessThan(amount(tester, entryOf("out")).left));
      expect(tester.getRect(account).left,
          closeTo(tester.getRect(find.descendant(of: entryOf("in"), matching: find.byType(AccountTag))).left, 0.5));
      // The other row of the account starts with the same chip.
      expect(find.descendant(of: entryOf("cashback"), matching: find.widgetWithText(AccountTag, "Meridian Visa")),
          findsOneWidget);
    });

    testWidgets('a purchase has the money that came back on other days, at text scale $scale', (tester) async {
      DateTime later = dueDay.add(const Duration(days: 6));
      FinanceDatabase db = await pumpList(tester, scale: scale, (db) async {
        await addRow(db, "shoes", -120, repeats: false);
        await addRow(db, "shoes cashback", 1.2, to: "shoes", type: TransactionLinkType.cashback, repeats: false);
        await addRow(db, "shoes voucher", 5, to: "shoes", type: TransactionLinkType.refund, repeats: false);
        await addRow(db, "shoes refund", 40, to: "shoes", type: TransactionLinkType.refund, repeats: false, date: later);
        await addRow(db, "socks", -10, repeats: false);
        await addRow(db, "socks refund", 10, to: "socks", type: TransactionLinkType.refund, repeats: false);
        await addRow(db, "hat", -30, repeats: false);
        await addRow(db, "hat refund", 30, to: "hat", type: TransactionLinkType.refund, repeats: false, date: later);
      });
      expect(tester.takeException(), isNull);
      expectBack(tester, entryOf("shoes"), "40 RON");
      expectBack(tester, entryOf("socks"), null);
      expectBack(tester, entryOf("hat"), "30 RON");
      // With larger text, only the row without the chip has room for the account.
      for (String pk in ["socks", if (scale == 1) ...["shoes", "hat"]]) {
        expect(find.descendant(of: entryOf(pk), matching: find.widgetWithText(AccountTag, "Card")), findsOneWidget);
      }

      // Money back that moves to another day joins the amount on the chip, although the purchase keeps a row under it.
      await dbRun(
          tester,
          () => (db.update(db.transactions)..where((t) => t.transactionPk.equals("shoes voucher")))
              .write(TransactionsCompanion(dateCreated: Value(later))));
      await settle(tester);
      expect(find.byKey(const ValueKey("linked-child-shoes cashback")), findsOneWidget);
      expectBack(tester, entryOf("shoes"), "45 RON");
    });
  }

  group('the chip of what came back counts', () {
    testWidgets('money that the list leaves out', (tester) async {
      await pumpList(tester, filters: SearchFilters(categoryPks: ["games"]), (db) async {
        await addRow(db, "shoes", -120, repeats: false);
        await addRow(db, "cashback", 1.2, category: "fees", to: "shoes", type: TransactionLinkType.cashback, repeats: false);
        await addRow(db, "refund", 40, to: "shoes", type: TransactionLinkType.refund, repeats: false);
      });
      expect(entryOf("cashback"), findsNothing);
      expect(entryOf("refund"), findsOneWidget);
      expectBack(tester, entryOf("shoes"), "1.20 RON");
    });

    testWidgets('an itemized refund of the same day, which stands beside the purchase', (tester) async {
      await pumpList(tester, (db) async {
        await addRow(db, "game", -480, repeats: false);
        await addBill(db, repeats: false, items: [
          for (String name in ["Box", "Voucher"])
            billItem(name, 30, "games")
              ..linkedTransactionFk = "game"
              ..linkType = TransactionLinkType.refund,
        ]);
      });
      expect(find.byType(CompositeHeaderRow), findsOneWidget);
      expectBack(tester, entryOf("game"), "60 RON");
    });

    testWidgets('nothing of another day in a list that is not sorted by date', (tester) async {
      Future<void> seed(FinanceDatabase db) async {
        await addRow(db, "shoes", -120, repeats: false);
        await addRow(db, "refund", 40, to: "shoes", type: TransactionLinkType.refund, repeats: false,
            date: dueDay.add(const Duration(days: 6)));
      }

      await pumpList(tester, sort: const TransactionSort(TransactionSortField.amount, descending: true), seed);
      expect(find.byKey(const ValueKey("linked-child-refund")), findsOneWidget);
      expectBack(tester, entryOf("shoes"), null);
    });

    testWidgets('for an item, what came back for it on other days', (tester) async {
      late String bill;
      await pumpList(tester, (db) async {
        bill = await addBill(db, repeats: false);
        String tv = (await itemsOf(db, bill)).last.transactionPk;
        await addRow(db, "tv back", 5, category: "tv", to: tv, type: TransactionLinkType.refund, repeats: false);
        await addRow(db, "late back", 2, category: "tv", to: tv, type: TransactionLinkType.refund, repeats: false,
            date: dueDay.add(const Duration(days: 3)));
      });
      toggleCompositeExpanded(bill);
      await settle(tester);
      expectBack(tester, find.byType(CompositeHeaderRow), "2 RON");
      expectBack(tester, itemOf("TV"), "2 RON");
      expectBack(tester, itemOf("Plan"), null);
    });
  });

  // The name, the icon and the amount of `row` stand in its middle. The time over an amount belongs to it.
  void expectOneLine(WidgetTester tester, Finder row, String name) {
    double middle = tester.getRect(row).center.dy;
    expect(icon(tester, row).center.dy, closeTo(middle, 0.5), reason: "the icon of $name");
    expect(tester.getRect(find.descendant(of: row, matching: find.text(name))).center.dy, closeTo(middle, 1),
        reason: name);
    Rect end = amount(tester, row);
    Finder time = find.descendant(of: row, matching: find.textContaining(":"));
    if (time.evaluate().isNotEmpty) end = end.expandToInclude(tester.getRect(time));
    expect(end.center.dy, closeTo(middle, 0.5), reason: "the amount of $name");
  }

  // The name stands over the chips, and the icon and the amount in the middle of the row.
  void expectOverChips(WidgetTester tester, Finder row, String name, {required int lines}) {
    double middle = tester.getRect(row).center.dy;
    Finder chips = find.descendant(of: row, matching: find.byType(ChipLine));
    expect(chips, findsNWidgets(lines));
    expect(tester.getRect(find.descendant(of: row, matching: find.text(name))).bottom,
        lessThanOrEqualTo(tester.getRect(chips.first).top + 0.5));
    expect(icon(tester, row).center.dy, closeTo(middle, 0.5), reason: "the icon of $name");
  }

  // The line that joins the items ends in the middle of its own height, so that has to be the icon's.
  void expectConnected(WidgetTester tester, Finder row, String name) {
    Rect line = tester
        .getRect(find.descendant(of: row, matching: find.byKey(const ValueKey("composite-connector"))));
    expect(line.center.dy, closeTo(icon(tester, row).center.dy, 0.5), reason: "the line of $name");
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets('an item without a chip has its icon, name and amount on one line, at text scale $scale',
        (tester) async {
      await loadTestSettings({
        "selectedWalletPk": "card",
        "transactionEntryLayoutType": 2,
        "compositeItemsExpanded": true,
      });
      Tag tag = Tag(tagPk: "t", name: "home", dateCreated: dueDay, order: 0, archived: false);
      Map<String, List<Tag>> tags = {};
      await pumpList(tester, scale: scale, tags: () => tags, (db) async {
        String bill = await addBill(db, repeats: false, items: [
          billItem("Plan", -45, "phone"),
          billItem("TV", -20, "tv"),
          billItem("Boxes", -10, "tv"),
          billItem("Case", -5, "phone"),
          billItem("Cable", -2, "phone"),
        ]);
        List<Transaction> items = await itemsOf(db, bill);
        tags[items[2].transactionPk] = [tag];
        tags[items[3].transactionPk] = [tag];
      });
      expect(tester.takeException(), isNull);
      expectOneLine(tester, itemOf("Plan"), "Plan");
      expectOverChips(tester, itemOf("TV"), "TV", lines: 1);
      expectOverChips(tester, itemOf("Boxes"), "Boxes", lines: 2);
      expectOverChips(tester, itemOf("Case"), "Case", lines: 1);
      // The last item, where the line ends in a corner.
      expectOneLine(tester, itemOf("Cable"), "Cable");
      for (String name in ["Plan", "TV", "Boxes", "Case", "Cable"]) {
        expectConnected(tester, itemOf(name), name);
      }
      double plain = tester.getSize(itemOf("Plan")).height;
      expect(plain, closeTo(tester.getSize(itemOf("TV")).height, 0.01));
      expect(tester.getSize(itemOf("Boxes")).height, greaterThan(plain + 10));
      // The line starts behind the icon of the header, also in a header that large text makes higher.
      Finder header = find.byType(CompositeHeaderRow);
      Finder column = find.ancestor(
          of: find.descendant(of: header, matching: find.byType(CategoryIcon)).first,
          matching: find.byType(CustomPaint));
      Rect headerIcon = icon(tester, header).shift(-tester.getTopLeft(column.first));
      expect(
          tester.renderObject(column.first),
          paints
            ..something((method, arguments) =>
                method == #drawLine &&
                (arguments[0] as Offset).dy > headerIcon.top &&
                (arguments[0] as Offset).dy < headerIcon.bottom));
    });

    testWidgets('a linked fee without a chip has its icon, name and amount on one line, at text scale $scale',
        (tester) async {
      Future<void> pump({required bool accounts, bool time = false}) async {
        await loadTestSettings({
          "selectedWalletPk": "card",
          "showAccountLabelTagInTransactionEntry": accounts,
          "transactionEntryShowTime": time,
        });
        await pumpList(tester, scale: scale, (db) async {
          await addTransfer(db, repeats: false);
          await addRow(db, "sent fee", -0.51, category: "fees", to: "out", repeats: false);
          await addRow(db, "game", -480, repeats: false, date: dueDay.subtract(const Duration(days: 4)));
          await addRow(db, "game fee", -1.2, category: "fees", to: "game", repeats: false,
              date: dueDay.subtract(const Duration(days: 4)));
        });
        expect(tester.takeException(), isNull);
      }

      await pump(accounts: false);
      expectOneLine(tester, entryOf("game fee"), "game fee");
      double plain = tester.getSize(entryOf("game fee")).height;
      // The fee of a transfer has its category in the place of a name.
      Finder sent = entryOf("sent fee");
      expect(
          tester.getRect(find.descendant(of: sent, matching: find.widgetWithText(TransactionTag, "Bank fees"))).center.dy,
          closeTo(amount(tester, sent).center.dy, 1));
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));

      await pump(accounts: false, time: true);
      expectOneLine(tester, entryOf("game fee"), "game fee");
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));

      await pump(accounts: true);
      expectOverChips(tester, entryOf("game fee"), "game fee", lines: 1);
      expect(tester.getSize(entryOf("game fee")).height, closeTo(plain, 0.01));
    });
  }

  // The line starts at the bottom of the icon of `main`, goes on into `linked`, and ends at the middle of its icon.
  void expectJoined(WidgetTester tester, Finder main, Finder linked) {
    Rect start = icon(tester, main), end = icon(tester, linked);
    List<Rect> stem = linesOf(tester, main);
    Rect elbow = linesOf(tester, linked).last;
    expect(stem.first.top, closeTo(start.bottom, 0.5));
    expect(stem.last.bottom, closeTo(tester.getRect(main).bottom, 0.5));
    for (Rect line in stem) expect(line.left, closeTo(start.center.dx, 0.5));
    expect(elbow.top, closeTo(stem.last.bottom, 0.5));
    expect(elbow.left, closeTo(start.center.dx, 0.5));
    expect(elbow.bottom, closeTo(end.center.dy, 0.5));
    expect(end.left - elbow.right, inInclusiveRange(0, 3));
  }

  for (double scale in [1.0, 1.5]) {
    for (int layout in [0, 1, 2]) {
      testWidgets('the line of a linked row joins the two icons, in layout $layout at text scale $scale',
          (tester) async {
        await loadTestSettings({
          "selectedWalletPk": "card",
          "transactionEntryLayoutType": layout,
          "transactionActionType": 1,
        });
        await pumpList(tester, scale: scale, (db) async {
          await addRow(db, "game", -480, repeats: false);
          await addRow(db, "game fee", -1.2, category: "fees", to: "game", repeats: false);
          await addRow(db, "other", -5, repeats: false);
        });
        expect(tester.takeException(), isNull);
        expect(find.byType(LinkedRowLine), findsNWidgets(2));
        Finder main = entryOf("game"), linked = entryOf("game fee");
        expectJoined(tester, main, linked);
        // An open row shows its actions under its first line, and is higher for it.
        for (Finder row in [main, linked]) {
          double closed = tester.getSize(row).height;
          await tester.tap(find.descendant(of: row, matching: find.byType(CategoryIcon)).first);
          await settle(tester);
          expect(tester.getSize(row).height, greaterThan(closed + 20));
          expectJoined(tester, main, linked);
        }
      });
    }
  }

  testWidgets('the line goes around the action of an open row', (tester) async {
    await loadTestSettings({"selectedWalletPk": "card", "transactionActionType": 1});
    await pumpList(tester, (db) async {
      await addRow(db, "game", -480);
      await addRow(db, "game fee", -1.2, category: "fees", to: "game", repeats: false);
    });
    Finder main = entryOf("game");
    expect(linesOf(tester, main), hasLength(1));
    await tester.tap(find.descendant(of: main, matching: find.byType(CategoryIcon)).first);
    await settle(tester);
    Rect action = tester.getRect(find.descendant(of: main, matching: find.byType(TransactionEntryActionPill)));
    List<Rect> lines = linesOf(tester, main);
    expect(lines, hasLength(2));
    expect(lines.first.bottom, closeTo(action.top, 0.5));
    expect(lines.last.top, closeTo(action.bottom, 0.5));
    expectJoined(tester, main, entryOf("game fee"));
  });

  for (int layout in [0, 1, 2]) {
    testWidgets('the line goes when the future payments collapse, in layout $layout', (tester) async {
      await loadTestSettings({"selectedWalletPk": "card", "transactionEntryLayoutType": layout});
      DateTime later = DateTime.now().add(const Duration(days: 40));
      await pumpList(tester, (db) async {
        await addRow(db, "game", -480, repeats: false, date: later);
        await addRow(db, "game fee", -1.2, category: "fees", to: "game", repeats: false, date: later);
        await addRow(db, "other", -5, repeats: false, date: later);
      });
      addTearDown(() => globalCollapsedFutureID.value = {});
      expect(linesOf(tester, entryOf("game")), isNotEmpty);
      toggleFutureTransactionsSection("links");
      // Every step of the way, the line stays inside its row.
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 40));
        expect(tester.takeException(), isNull);
      }
      await settle(tester);
      for (String pk in ["game", "game fee"]) {
        expect(tester.getSize(entryOf(pk)).height, 0);
        expect(linesOf(tester, entryOf(pk)), isEmpty);
      }
      toggleFutureTransactionsSection("links");
      await settle(tester);
      expect(tester.takeException(), isNull);
      expectJoined(tester, entryOf("game"), entryOf("game fee"));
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
