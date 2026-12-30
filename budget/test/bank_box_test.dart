import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/entryCallbacks.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart' show mainKeyOf;
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/externalTransactionChip.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart' show snackbarKey;
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/tappable.dart' show Tappable;
import 'package:budget/widgets/transactionItems/pageItems.dart' show StartWithItems;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/linked_edits_harness.dart' show enterAmount;
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// The bank box on the page of a transaction (EA-30): where it stands, what it links before the first save and while the
// items aren't saved, and what a tap and a long press do. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await setUpStatementTests();
    registerExternalEntryCallbacks(() => global.database);
  });

  Finder key(String key) => find.byKey(ValueKey(key));
  final Finder empty = key("external-transaction-ghost-chip");
  final Finder linked = key("external-transaction-chip");
  DateTime noon(int days) => daysAgo(days).add(const Duration(hours: 12));

  // Opens the fixture without the notifications of upcoming transactions, which tests have no plugin for.
  Future<MatchingFixture> open(WidgetTester tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings["notificationsUpcomingTransactions"] = false;
    appStateSettings["canShowTransactionActionButtonTip"] = false;
    return f;
  }

  Future<void> openStored(WidgetTester tester, MatchingFixture f, String pk) async {
    Transaction t = await dbWork(tester, () => f.db.getTransactionFromPk(pk));
    await pumpAndPush(
      tester,
      AddTransactionPage(transaction: t, routesToPopAfterDelete: RoutesToPopAfterDelete.One),
      size: const Size(400, 2600),
    );
  }

  // Opens the page of a new transaction. Without a title, amount and category, its fields are empty.
  Future<void> openNew(WidgetTester tester, MatchingFixture f,
      {String? title, double? amount, bool category = true, TransactionSpecialType? type, String? currency}) async {
    TransactionCategory food = await dbWork(tester, () => f.db.getCategoryInstance("food"));
    await pumpAndPush(
      tester,
      AddTransactionPage(
        selectedTitle: title,
        selectedAmount: amount,
        selectedCategory: category ? food : null,
        selectedType: type,
        selectedOriginalCurrency: currency,
        startInitialAddTransactionSequence: false,
        routesToPopAfterDelete: RoutesToPopAfterDelete.None,
      ),
      size: const Size(400, 2600),
    );
  }

  Future<String> pkOf(WidgetTester tester, MatchingFixture f, String text) async =>
      (await dbWork(tester, () => f.external(text))).externalTransactionPk;

  // Picks the bank transactions of the names in the sheet that `box` opens.
  Future<void> pick(WidgetTester tester, MatchingFixture f, Finder box, List<String> names) async {
    await tester.ensureVisible(box);
    await tester.tap(box);
    await settleLong(tester);
    expect(find.text("Link Bank Transactions"), findsOneWidget);
    for (String name in names) {
      await tapKey(tester, "external-pick-row-" + await pkOf(tester, f, name));
    }
    await tapKey(tester, "external-pick-link");
  }

  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.tap(find.text(text).last);
    await settleLong(tester);
  }

  Future<String?> linkedTo(WidgetTester tester, MatchingFixture f, String text) => dbWork(
      tester, () async => (await linkOf(f.db, (await f.external(text)).externalTransactionPk))?.key);

  Future<List<Transaction>> rows(WidgetTester tester, MatchingFixture f) =>
      dbWork(tester, () => f.db.select(f.db.transactions).get());

  List<SnackbarMessage> snackbars() => [...snackbarKey.currentState!.currentQueue];

  testWidgets("before the clean slate, the empty box stands under More Options until something is linked",
      (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(55), -18.5, "OLD MILL")]);
      await f.cashcaval("old", "Bakery", -18.5, daysAgo(70));
      await f.cashcaval("new", "Lunch", -11, daysAgo(3));
      await f.run();
    });
    await openStored(tester, f, "new");
    expect(empty, findsOneWidget);
    await tapText(tester, "More Options");
    expect(empty, findsOneWidget, reason: "one of the two places has it");
    await tester.pumpWidget(Container());

    await openStored(tester, f, "old");
    expect(empty, findsNothing);
    await tapText(tester, "More Options");
    expect(empty, findsOneWidget);
    expect(tester.getTopLeft(empty).dy, greaterThan(tester.getTopLeft(find.text("More Options")).dy));
    await pick(tester, f, empty, ["OLD MILL"]);
    expect(await linkedTo(tester, f, "OLD MILL"), "t:old");
    expect(empty, findsNothing);
    expect(linked, findsOneWidget);
    expect(tester.getTopLeft(linked).dy, lessThan(tester.getTopLeft(find.text("More Options")).dy));
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets("a new transaction links what the user chose with its save, and nothing else", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.notify([
        MatchingFixture.row(noon(1), -23.80, "CORNER CAFE"),
        // The engine would link this one, which has the same title and amount.
        MatchingFixture.row(noon(0), -21.80, "LUNCH"),
      ]);
      await f.run();
    });
    await openNew(tester, f, title: "Lunch", amount: -21.80);
    expect(empty, findsNothing);
    await tapText(tester, "More Options");
    await pick(tester, f, empty, ["CORNER CAFE"]);
    expect(find.descendant(of: linked, matching: find.text("Linked to Northbank card")), findsOneWidget);
    expect(empty, findsNothing);
    expect(await linkedTo(tester, f, "CORNER CAFE"), isNull, reason: "nothing is linked before the save");
    // What the user had typed stays.
    expect(find.text("Lunch"), findsWidgets);
    await tapKey(tester, "save-transaction");
    Transaction saved = (await rows(tester, f)).single;
    expect((saved.name, saved.amount), ("Lunch", -21.80));
    expect(await linkedTo(tester, f, "CORNER CAFE"), "t:" + saved.transactionPk);
    await dbWork(tester, f.run);
    expect(await linkedTo(tester, f, "LUNCH"), isNull);
    ReviewQueue queue = await dbWork(tester, () => loadReviewQueue(f.db, f.account));
    expect(queue.conflicts.single.kind, ExternalConflict.amountsDiffer);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets("a choice fills only the fields that are empty", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("before", "Corner Cafe", -9, daysAgo(20));
      await f.db.into(f.db.associatedTitles).insert(
          AssociatedTitlesCompanion.insert(title: "Corner Cafe", categoryFk: "food", order: 0));
      await f.notify([MatchingFixture.row(noon(1), -23.80, "CORNER CAFE")]);
      await f.run();
    });
    await openNew(tester, f, category: false);
    await tapText(tester, "More Options");
    await pick(tester, f, empty, ["CORNER CAFE"]);
    await tapKey(tester, "save-transaction");
    Transaction saved = (await rows(tester, f)).firstWhere((t) => t.transactionPk != "before");
    expect((saved.name, saved.amount, saved.income, saved.categoryFk, saved.dateCreated),
        ("Corner Cafe", -23.80, false, "food", noon(1)));
    expect(await linkedTo(tester, f, "CORNER CAFE"), "t:" + saved.transactionPk);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets("another choice takes the place of the first one's values, and not of the user's", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.notify([
        MatchingFixture.row(noon(1), -23.80, "CORNER CAFE"),
        MatchingFixture.row(noon(2), -40, "BOOK SHOP"),
      ]);
      await f.run();
    });
    await openNew(tester, f);
    Finder title = find.descendant(of: find.byType(TitleInput), matching: find.byType(TextField)).first;
    String shownTitle() => tester.widget<TextField>(title).controller!.text;
    await tapText(tester, "More Options");
    await pick(tester, f, empty, ["CORNER CAFE"]);
    expect(find.text("23.80 RON"), findsWidgets);
    expect(shownTitle(), "Corner Cafe");
    // Without a bank transaction, the fields are empty again.
    await pick(tester, f, linked, ["CORNER CAFE"]);
    expect(empty, findsOneWidget);
    expect(find.text("23.80 RON"), findsNothing);
    expect(shownTitle(), "");

    await pick(tester, f, empty, ["CORNER CAFE"]);
    await tester.enterText(title, "Lunch");
    await settleLong(tester);
    await pick(tester, f, linked, ["CORNER CAFE", "BOOK SHOP"]);
    await tapKey(tester, "save-transaction");
    Transaction saved = (await rows(tester, f)).single;
    expect((saved.name, saved.amount, saved.dateCreated), ("Lunch", -40, noon(2)));
    expect(await linkedTo(tester, f, "BOOK SHOP"), "t:" + saved.transactionPk);
    expect(await linkedTo(tester, f, "CORNER CAFE"), isNull);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  for (bool splits in [false, true]) {
    testWidgets("another choice leaves the sign of ${splits ? "the items" : "an amount that the user typed"} alone",
        (tester) async {
      MatchingFixture f = await open(tester);
      await dbWork(tester, () async {
        await f.notify([
          MatchingFixture.row(noon(1), 100, "ANA POP"),
          MatchingFixture.row(noon(2), 130, "DAN POP"),
        ]);
        await f.run();
      });
      await openNew(tester, f);
      await tapText(tester, "More Options");
      await pick(tester, f, empty, ["ANA POP"]);
      if (splits) {
        await tapText(tester, "Split into Items");
        await tapKey(tester, "add-item");
        Finder sheet = find.byType(CompositeItemSheet);
        await tester.enterText(find.descendant(of: sheet, matching: find.byType(TextField)).first, "Lunch");
        await enterAmount(tester, key("item-amount"), "40");
        await tester.tap(find.descendant(of: sheet, matching: find.text("Done")));
        await settleLong(tester);
        await pick(tester, f, linked, ["ANA POP"]);
      } else {
        await enterAmount(tester, find.text("100 RON").first, "5");
        await pick(tester, f, linked, ["ANA POP", "DAN POP"]);
      }
      await tapKey(tester, "save-transaction");
      List<Transaction> saved = await rows(tester, f);
      expect({for (Transaction t in saved) (t.amount, t.income)},
          splits ? {(40.0, true), (60.0, true)} : {(1005.0, true)});
      if (!splits) expect(await linkedTo(tester, f, "DAN POP"), "t:" + saved.single.transactionPk);
      await dismissSnackbars(tester);
    });
  }

  testWidgets("the bank's amount is in the currency of the account, whatever the user had picked", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(noon(1), -23.80, "CORNER CAFE")]);
      await f.run();
    });
    await openNew(tester, f, currency: "eur");
    await tapText(tester, "More Options");
    await pick(tester, f, empty, ["CORNER CAFE"]);
    await tapKey(tester, "save-transaction");
    Transaction saved = (await rows(tester, f)).single;
    expect((saved.amount, saved.originalAmount, saved.originalCurrency), (-23.80, null, null));
    await dismissSnackbars(tester);
  });

  testWidgets("a choice belongs to its account, and leaving the page asks about it", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(noon(1), -23.80, "CORNER CAFE")]);
      await f.run();
    });
    await openNew(tester, f, title: "Lunch", amount: -21.80);
    await tapText(tester, "More Options");
    await pick(tester, f, empty, ["CORNER CAFE"]);
    await tapText(tester, "Cash");
    expect(linked, findsNothing);
    expect(empty, findsNothing, reason: "this account has no external account");
    // The row of the accounts moved to the chosen one.
    await tester.drag(find.text("Cash").last, const Offset(300, 0));
    await settleLong(tester);
    await tapText(tester, "Card");
    expect(linked, findsOneWidget);
    await tester.binding.handlePopRoute();
    await settleLong(tester);
    expect(find.text("Discard Changes?"), findsOneWidget);
    await tapText(tester, "Discard");
    expect(find.byType(AddTransactionPage), findsNothing);
    expect(await linkedTo(tester, f, "CORNER CAFE"), isNull);
    expect(await rows(tester, f), isEmpty);
  });

  testWidgets("a bank transaction that was linked elsewhere in the meantime stays there", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(noon(1), -23.80, "CORNER CAFE")]);
      await f.cashcaval("other", "Coffee", -23, daysAgo(1));
      await f.run();
    });
    await openNew(tester, f, title: "Lunch", amount: -21.80);
    await tapText(tester, "More Options");
    await pick(tester, f, empty, ["CORNER CAFE"]);
    await dbWork(tester, () async => linkExternal(f.db, (await f.external("CORNER CAFE")).externalTransactionPk,
        const CashcavalEntryRef(transactionPk: "other")));
    await tapKey(tester, "save-transaction");
    expect((await rows(tester, f)).map((t) => t.name), unorderedEquals(["Coffee", "Lunch"]));
    expect(await linkedTo(tester, f, "CORNER CAFE"), "t:other");
    expect(snackbars().map((s) => (s.title, s.description)),
        contains(("Not linked", "Corner Cafe was linked or ignored in the meantime")));
    await dismissSnackbars(tester);
  });

  testWidgets("a new upcoming transaction is paid with the bank's amount and day", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(noon(1), -131.50, "VOLTIX")]);
      await f.run();
    });
    await openNew(tester, f, title: "Electricity", amount: -120, type: TransactionSpecialType.upcoming);
    await tapText(tester, "More Options");
    await pick(tester, f, empty, ["VOLTIX"]);
    expect(find.descendant(of: linked, matching: find.text("Saving marks the transaction paid")), findsOneWidget);
    await tapKey(tester, "save-transaction");
    Transaction paid = (await rows(tester, f)).single;
    expect((paid.paid, paid.amount, paid.dateCreated), (true, -131.50, noon(1)));
    expect(await linkedTo(tester, f, "VOLTIX"), "t:" + paid.transactionPk);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets("the box stays while the transaction is split, and the save moves its links", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(noon(3), -90, "PIZZERIA NAPOLI")]);
      await f.cashcaval("pizza", "Pizzeria Napoli", -90, daysAgo(3));
      await f.run();
    });
    expect(await linkedTo(tester, f, "NAPOLI"), "t:pizza");
    Transaction pizza = await dbWork(tester, () => f.db.getTransactionFromPk("pizza"));
    CompositeDraft draft = draftFromTransaction(pizza)
      ..items = [
        CompositeItemDraft(name: "Pizza", amount: -30, kind: CompositeItemKind.expense, categoryPk: "food"),
        CompositeItemDraft(name: "Drinks", amount: -70, kind: CompositeItemKind.expense, categoryPk: "food"),
      ]
      ..total = -100;
    await pumpAndPush(
      tester,
      AddTransactionPage(
        transaction: pizza,
        startWithItems: StartWithItems(draft: draft),
        routesToPopAfterDelete: RoutesToPopAfterDelete.One,
      ),
      size: const Size(400, 2600),
    );
    expect(linked, findsOneWidget);
    await tapKey(tester, "save-transaction");
    CompositeTransaction whole = await dbWork(tester, () => f.db.select(f.db.compositeTransactions).getSingle());
    expect(whole.total, -100);
    expect(await linkedTo(tester, f, "NAPOLI"), "c:" + whole.compositePk);
    // The link was an automatic one, and the total differs now.
    await dbWork(tester, f.run);
    expect(await linkedTo(tester, f, "NAPOLI"), "c:" + whole.compositePk);
    ReviewQueue queue = await dbWork(tester, () => loadReviewQueue(f.db, f.account));
    expect(queue.conflicts.single.kind, ExternalConflict.amountsDiffer);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets("a new fee has a bank transaction of its own, linked with the save of its purchase", (tester) async {
    MatchingFixture f = await open(tester);
    await dbWork(tester, () async {
      await f.notify([
        MatchingFixture.row(noon(1), -249, "GADGETHUB"),
        MatchingFixture.row(noon(1), -2.49, "CARD FEE"),
      ]);
      await f.cashcaval("old", "Taxi", -10, daysAgo(40));
      await f.db.into(f.db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: const Value("old fee"),
            name: "",
            amount: -1,
            note: "",
            categoryFk: "fees",
            walletFk: const Value("cash"),
            dateCreated: Value(daysAgo(40)),
            paid: const Value(true),
            linkedTransactionFk: const Value("old"),
            linkType: const Value(TransactionLinkType.fee),
          ));
      await f.run();
    });
    await openNew(tester, f, title: "Headphones", amount: -249);
    await tapText(tester, "More Options");
    await tapKey(tester, "linked-add-fee");
    await tapText(tester, "More Options");
    await pick(tester, f, empty.last, ["CARD FEE"]);
    await tapText(tester, "Done");
    expect(await linkedTo(tester, f, "CARD FEE"), isNull);
    await tapKey(tester, "save-transaction");
    Transaction fee = (await rows(tester, f))
        .firstWhere((t) => t.linkType == TransactionLinkType.fee && t.transactionPk != "old fee");
    Transaction main = (await rows(tester, f)).firstWhere((t) => t.name == "Headphones");
    expect((fee.amount, mainKeyOf(fee)), (-2.49, main.transactionPk));
    expect(await linkedTo(tester, f, "CARD FEE"), "t:" + fee.transactionPk);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("the sheet that opens one of two bank transactions lines up at text scale $scale", (tester) async {
      MatchingFixture f = await open(tester);
      await dbWork(tester, () async {
        await f.notify([
          MatchingFixture.row(noon(5), -480, "LAKESIDE CABINS"),
          MatchingFixture.row(noon(4), -160, "BOATS"),
        ]);
        await f.cashcaval("trip", "Weekend", -640, daysAgo(5));
        await linkGroup(
          f.db,
          [for (String x in ["CABINS", "BOATS"]) (await f.external(x)).externalTransactionPk],
          const CashcavalEntryRef(transactionPk: "trip"),
        );
      });
      await pumpAndPush(
        tester,
        Scaffold(
          body: ListView(children: const [
            ExternalTransactionChip(entry: CashcavalEntryRef(transactionPk: "trip")),
          ]),
        ),
        size: const Size(360, 800),
        textScale: scale,
      );
      expect(find.text("2 bank transactions"), findsOneWidget);
      await tester.longPress(linked);
      await settleLong(tester);
      double title = tester.getTopLeft(find.text("Open Bank Transaction")).dx;
      for (String name in ["Lakeside Cabins", "Boats"]) {
        expect(tester.getTopLeft(find.text(name)).dx, closeTo(title, 0.5), reason: name);
      }
      String cabins = await pkOf(tester, f, "CABINS");
      Tappable row = tester.widget(
          find.descendant(of: key("external-chip-row-" + cabins), matching: find.byType(Tappable)).first);
      expect(row.borderRadius, greaterThan(0));
      Rect box = tester.getRect(find.descendant(of: key("external-chip-row-" + cabins), matching: find.byType(Tappable)).first);
      expect((box.left, box.right), (8, 352));
      expect(tester.takeException(), isNull);
      await tester.tap(find.text("Boats"));
      await settleLong(tester);
      expect(tester.widget<ExternalTransactionPage>(find.byType(ExternalTransactionPage)).externalTransactionPk,
          await pkOf(tester, f, "BOATS"));
    });
  }
}
