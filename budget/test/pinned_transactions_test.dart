import 'package:budget/colors.dart';
import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/editHomePage.dart';
import 'package:budget/pages/pinnedTransactionsPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/pinnedTransactions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/pinnedTransactionsList.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

Transaction transaction(
  String pk, {
  String name = "",
  double amount = -1,
  String categoryFk = "1",
  String walletFk = "0",
}) {
  return Transaction(
    transactionPk: pk,
    name: name,
    amount: amount,
    note: "",
    categoryFk: categoryFk,
    walletFk: walletFk,
    dateCreated: DateTime(2026, 12, 14),
    income: amount > 0,
    paid: true,
    skipPaid: false,
  );
}

List<String> pks(List<Transaction> transactions) =>
    transactions.map((t) => t.transactionPk).toList();

Future<void> insert(
  FinanceDatabase db,
  String pk, {
  required String name,
  required double amount,
  required int daysAgo,
  String categoryFk = "1",
  TransactionSpecialType? type,
  String note = "",
}) async {
  await db.into(db.transactions).insert(TransactionsCompanion.insert(
        transactionPk: Value(pk),
        name: name,
        amount: amount,
        note: note,
        categoryFk: categoryFk,
        dateCreated:
            Value(DateTime.now().subtract(Duration(days: daysAgo, hours: 1))),
        type: Value(type),
      ));
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('pin list helpers', () {
    test('pinning appends and keeps an existing pin in place', () {
      expect(pinsAfterPin(["a", "b"], "c"), ["a", "b", "c"]);
      expect(pinsAfterPin(["a", "b"], "a"), ["a", "b"]);
    });
    test('unpinning removes the key and keeps the order', () {
      expect(pinsAfterUnpin(["a", "b", "c"], "b"), ["a", "c"]);
      expect(pinsAfterUnpin(["a"], "x"), ["a"]);
    });
    test('moving puts the pin at the target index', () {
      expect(pinsAfterMove(["a", "b", "c"], 0, 2), ["b", "c", "a"]);
      expect(pinsAfterMove(["a", "b", "c"], 2, 0), ["c", "a", "b"]);
      expect(pinsAfterMove(["a", "b", "c"], 1, 1), ["a", "b", "c"]);
      expect(pinsAfterMove(["a", "b"], 0, 5), ["a", "b"]);
    });
    test('pruning drops deleted and repeated keys', () {
      expect(prunePins(["a", "gone", "b", "a"], {"a", "b"}), ["a", "b"]);
      expect(prunePins([], {"a"}), isEmpty);
    });
    test('stored pins read the settings list', () {
      expect(storedPins({"pinnedTransactionPks": ["a", 2, null]}), ["a", "2"]);
      expect(storedPins({"pinnedTransactionPks": null}), isEmpty);
      expect(storedPins({}), isEmpty);
    });
    test('the display type falls back to chips', () {
      expect(pinnedTransactionsDisplay({"pinnedTransactionsDisplayType": 1}),
          PinnedTransactionsDisplay.rows);
      expect(pinnedTransactionsDisplay({"pinnedTransactionsDisplayType": 2}),
          PinnedTransactionsDisplay.full);
      expect(pinnedTransactionsDisplay({"pinnedTransactionsDisplayType": 7}),
          PinnedTransactionsDisplay.chips);
      expect(pinnedTransactionsDisplay({}), PinnedTransactionsDisplay.chips);
    });
  });

  group('combinePinnedAndFrequent', () {
    Transaction pinnedCoffee = transaction("coffee-new", name: "Coffee");
    Transaction olderCoffee = transaction("coffee-old", name: "Coffee");
    Transaction lunch = transaction("lunch", name: "Lunch");
    Transaction bus = transaction("bus", name: "Bus");

    test('puts pins first, in their stored order', () {
      PinnedAndFrequent result = combinePinnedAndFrequent(
        pinnedPks: ["lunch", "coffee-new"],
        pinned: [pinnedCoffee, lunch],
        frequent: [bus],
      );
      expect(pks(result.pinned), ["lunch", "coffee-new"]);
      expect(pks(result.all), ["lunch", "coffee-new", "bus"]);
    });
    test('drops a pinned key from frequent but keeps a look-alike', () {
      PinnedAndFrequent result = combinePinnedAndFrequent(
        pinnedPks: ["coffee-new"],
        pinned: [pinnedCoffee],
        frequent: [pinnedCoffee, olderCoffee, lunch],
      );
      expect(pks(result.frequent), ["coffee-old", "lunch"]);
    });
    test('skips pins of deleted transactions', () {
      PinnedAndFrequent result = combinePinnedAndFrequent(
        pinnedPks: ["gone", "lunch"],
        pinned: [lunch],
        frequent: [],
      );
      expect(pks(result.pinned), ["lunch"]);
    });
    test('leaves frequent entries out when switched off', () {
      PinnedAndFrequent result = combinePinnedAndFrequent(
        pinnedPks: ["lunch"],
        pinned: [lunch],
        frequent: [bus],
        includeFrequent: false,
      );
      expect(pks(result.all), ["lunch"]);
      expect(
          combinePinnedAndFrequent(
                  pinnedPks: [], pinned: [], frequent: [bus], includeFrequent: false)
              .isEmpty,
          isTrue);
    });
  });

  group('fixHomePageOrder', () {
    test('keeps pinnedTransactions from a Cashew order', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      appStateSettings = {
        "homePageOrder": [
          "wallets",
          "transactionsList",
          "pinnedTransactions",
          "budgets",
        ],
      };
      fixHomePageOrder(defaults, "homePageOrder");
      List<String> order = List<String>.from(appStateSettings["homePageOrder"]);
      expect(order.indexOf("pinnedTransactions"),
          order.indexOf("transactionsList") + 1);
    });
    test('inserts pinnedTransactions after reviewQueue in an older Cashcaval order',
        () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      List<String> older = List<String>.from(defaults["homePageOrder"])
        ..remove("pinnedTransactions");
      List<String> olderFullScreen =
          List<String>.from(defaults["homePageOrderFullScreen"])
            ..remove("pinnedTransactions");
      appStateSettings = {
        "homePageOrder": older,
        "homePageOrderFullScreen": olderFullScreen,
      };
      fixHomePageOrder(defaults, "homePageOrder");
      fixHomePageOrder(defaults, "homePageOrderFullScreen");
      List<String> order = List<String>.from(appStateSettings["homePageOrder"]);
      expect(order.sublist(0, 4),
          ["wallets", "externalAccounts", "reviewQueue", "pinnedTransactions"]);
      List<String> fullScreen =
          List<String>.from(appStateSettings["homePageOrderFullScreen"]);
      expect(fullScreen.indexOf("pinnedTransactions"),
          fullScreen.indexOf("reviewQueue") + 1);
    });
  });

  group('database', () {
    late FinanceDatabase db;

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      global.sharedPreferences = await SharedPreferences.getInstance();
    });

    setUp(() {
      db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
      global.database = db;
    });
    tearDown(() => db.close());

    Future<void> addCommonData() async {
      await insert(db, "coffee-1", name: "Coffee", amount: -3, daysAgo: 10);
      await insert(db, "coffee-2", name: "Coffee", amount: -4, daysAgo: 5);
      await insert(db, "coffee-3", name: "Coffee", amount: -5, daysAgo: 1);
      await insert(db, "coffee-old", name: "Coffee", amount: -9, daysAgo: 70);
      await insert(db, "lunch-1",
          name: "Lunch", amount: -10, daysAgo: 3, categoryFk: "2");
      await insert(db, "lunch-2",
          name: "Lunch", amount: -12, daysAgo: 2, categoryFk: "2");
      await insert(db, "lunch-typed",
          name: "Lunch",
          amount: -12,
          daysAgo: 1,
          categoryFk: "2",
          type: TransactionSpecialType.subscription);
      // Same title as Coffee, other category: a group of its own.
      await insert(db, "coffee-beans-1",
          name: "Coffee", amount: -20, daysAgo: 20, categoryFk: "3");
      await insert(db, "coffee-beans-2",
          name: "Coffee", amount: -21, daysAgo: 15, categoryFk: "3");
      await insert(db, "old", name: "Old", amount: -1, daysAgo: 80);
      await insert(db, "e", name: "E", amount: -1, daysAgo: 4);
      await insert(db, "f", name: "F", amount: -1, daysAgo: 6);
      await insert(db, "g", name: "G", amount: -1, daysAgo: 7);
      await insert(db, "h", name: "H", amount: -1, daysAgo: 8);
    }

    test('getCommonTransactions groups, orders, limits and keeps the latest',
        () async {
      await addCommonData();
      List<TransactionWithCount> common =
          await db.getCommonTransactions().first;
      expect(common.map((entry) => entry.transaction.transactionPk), [
        "coffee-3",
        "lunch-2",
        "coffee-beans-2",
        "e",
        "f",
      ]);
      expect(common.map((entry) => entry.count), [3, 2, 2, 1, 1]);
      expect(common.first.transaction.amount, -5);
    });

    test('getCommonTransactions leaves out excluded rows before grouping',
        () async {
      await addCommonData();
      List<TransactionWithCount> common =
          await db.getCommonTransactions(excludePks: ["coffee-3"]).first;
      expect(common.map((entry) => entry.transaction.transactionPk), [
        "lunch-2",
        "coffee-2",
        "coffee-beans-2",
        "e",
        "f",
      ]);
      expect(common[1].count, 2);
      expect(common[1].transaction.amount, -4);
      expect(
          (await db.getCommonTransactions(limit: 2).first).length, 2);
    });

    test('watchTransactionsByPks returns the listed transactions', () async {
      await addCommonData();
      List<Transaction> found =
          await db.watchTransactionsByPks(["e", "lunch-1", "gone"]).first;
      expect(pks(found)..sort(), ["e", "lunch-1"]);
    });

    test('watchRecentTransactions orders by date and searches', () async {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value("2"), name: "Food", order: 0));
      await insert(db, "a", name: "Coffee", amount: -1, daysAgo: 3);
      await insert(db, "b", name: "Bus", amount: -1, daysAgo: 1, note: "to work");
      await insert(db, "c", name: "Lunch", amount: -1, daysAgo: 2, categoryFk: "2");
      expect(pks(await db.watchRecentTransactions().first), ["b", "c", "a"]);
      expect(pks(await db.watchRecentTransactions(limit: 1).first), ["b"]);
      expect(pks(await db.watchRecentTransactions(search: "coff").first), ["a"]);
      expect(pks(await db.watchRecentTransactions(search: "WORK").first), ["b"]);
      expect(pks(await db.watchRecentTransactions(search: "food").first), ["c"]);
    });

    test('pin, unpin and move write the settings and prune deleted keys',
        () async {
      await loadTestSettings();
      await insert(db, "a", name: "A", amount: -1, daysAgo: 1);
      await insert(db, "b", name: "B", amount: -1, daysAgo: 1);
      await insert(db, "c", name: "C", amount: -1, daysAgo: 1);
      appStateSettings["pinnedTransactionPks"] = ["gone"];

      await pinTransaction("a");
      await pinTransaction("b");
      await pinTransaction("c");
      expect(storedPins(), ["a", "b", "c"]);

      await movePin(["a", "b", "c"], 2, 0);
      expect(storedPins(), ["c", "a", "b"]);

      await unpinTransaction("a");
      expect(storedPins(), ["c", "b"]);

      await db.deleteTransaction("c");
      await pinTransaction("a");
      expect(storedPins(), ["b", "a"]);
    });
  });

  group('PinnedTransactionsList', () {
    TransactionWallet wallet = TransactionWallet(
      walletPk: "0",
      name: "Wallet",
      dateCreated: DateTime(2026),
      order: 0,
      currency: "usd",
      decimals: 2,
      archived: false,
    );
    TransactionCategory category = TransactionCategory(
      categoryPk: "1",
      name: "Food",
      dateCreated: DateTime(2026),
      order: 0,
      income: false,
      archived: false,
    );
    PinnedAndFrequent entries = PinnedAndFrequent(
      pinned: [transaction("p", name: "Rent", amount: -500)],
      frequent: [
        transaction("f1", name: "Coffee", amount: -3.5),
        transaction("f2", name: "Salary", amount: 2000),
      ],
    );

    Future<void> pumpList(WidgetTester tester, PinnedTransactionsDisplay display,
        {void Function(Transaction)? onTap,
        void Function(Transaction)? onLongPress}) async {
      await loadTestSettings();
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<AllWallets>.value(
              value: AllWallets(list: [wallet], indexedByPk: {"0": wallet})),
          Provider<AllTags>.value(
              value: AllTags(list: [], byTransactionPk: {})),
          Provider<AllPeople>.value(
            value: AllPeople(list: [], byTransactionPk: {}),
          ),
        ],
        child: cashcavalTestApp(PinnedTransactionsList(
          entries: entries,
          categoriesIndexed: {"1": category},
          display: display,
          onTap: onTap ?? (_) {},
          onLongPress: onLongPress ?? (_) {},
        )),
      ));
      await tester.pump();
    }

    String label(Transaction t) => pinnedTransactionLabel(
        AllWallets(list: [wallet], indexedByPk: {"0": wallet}), t, category);

    testWidgets('chips wrap pins and frequent entries together',
        (tester) async {
      await pumpList(tester, PinnedTransactionsDisplay.chips);
      List<SelectChips<Transaction>> chips = tester
          .widgetList<SelectChips<Transaction>>(
              find.byType(SelectChips<Transaction>))
          .toList();
      expect(chips.length, 1);
      expect(chips.single.wrapped, isTrue);
      expect(pks(chips.single.items), ["p", "f1", "f2"]);
      expect(label(entries.pinned.single), startsWith("Rent • "));
      expect(label(entries.pinned.single), contains("500"));
      expect(label(entries.pinned.single), contains("-"));
      expect(find.text(label(entries.frequent.first)), findsOneWidget);
    });

    testWidgets('a tap and a long-press report the transaction',
        (tester) async {
      List<String> tapped = [];
      List<String> longPressed = [];
      await pumpList(tester, PinnedTransactionsDisplay.chips,
          onTap: (t) => tapped.add(t.transactionPk),
          onLongPress: (t) => longPressed.add(t.transactionPk));
      // SelectChips keeps an invisible copy of its first chip to measure the
      // row height, so only hit-testable labels are tapped.
      await tester.tap(find.text(label(entries.frequent.first)).hitTestable());
      await tester
          .longPress(find.text(label(entries.pinned.first)).hitTestable());
      await tester.pumpAndSettle();
      expect(tapped, ["f1"]);
      expect(longPressed, ["p"]);
    });

    testWidgets('rows show pins and frequent entries in two scrolling rows',
        (tester) async {
      await pumpList(tester, PinnedTransactionsDisplay.rows);
      List<SelectChips<Transaction>> rows = tester
          .widgetList<SelectChips<Transaction>>(
              find.byType(SelectChips<Transaction>))
          .toList();
      expect(rows.length, 2);
      expect(rows.every((row) => row.wrapped == false), isTrue);
      expect(pks(rows[0].items), ["p"]);
      expect(pks(rows[1].items), ["f1", "f2"]);
      // Lets the scrolling rows finish their start-up timers.
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('full rows show tiles with a labelled divider',
        (tester) async {
      await pumpList(tester, PinnedTransactionsDisplay.full);
      expect(find.byType(TransactionEntry), findsNWidgets(3));
      expect(find.byType(LabeledHorizontalBreak), findsOneWidget);
      expect(find.text("frequent-transactions"), findsOneWidget);
      expect(find.byType(SelectChips<Transaction>), findsNothing);
    });
  });

  testWidgets('the (+) sheet has a pin button and edit and add buttons per card',
      (tester) async {
    await loadTestSettings();
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    global.database = db;
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<AllWallets>.value(
            value: AllWallets(list: [], indexedByPk: {})),
        Provider<AllTags>.value(value: AllTags(list: [], byTransactionPk: {})),
        Provider<AllPeople>.value(
          value: AllPeople(list: [], byTransactionPk: {}),
        ),
      ],
      child: cashcavalTestApp(AddMoreThingsPopup()),
    ));
    await tester.pump();
    expect(find.byTooltip("pinned-transactions"), findsOneWidget);
    expect(find.byTooltip("edit"), findsNWidgets(6));
    expect(find.byTooltip("add"), findsNWidgets(6));
    // Unmounts the streams and closes the database inside the fake clock, so
    // drift's cleanup timers run before the test ends.
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 1));
    db.close();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('the Pin Transactions page lists pins and frequent entries',
      (tester) async {
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    global.database = db;
    await tester.runAsync(() async {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value("1"), name: "Food", order: 0));
      await insert(db, "rent", name: "Rent", amount: -500, daysAgo: 1);
      await insert(db, "bus", name: "Bus", amount: -2, daysAgo: 1);
      await insert(db, "coffee", name: "Coffee", amount: -3, daysAgo: 2);
    });
    await loadTestSettings({
      "pinnedTransactionPks": ["bus", "rent"],
      "pinnedTransactionsDisplayType": 2,
    });
    // A tall view, so the lazily built lists below the settings get built.
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<AllWallets>.value(
            value: AllWallets(list: [], indexedByPk: {})),
        Provider<AllTags>.value(value: AllTags(list: [], byTransactionPk: {})),
        Provider<AllPeople>.value(
          value: AllPeople(list: [], byTransactionPk: {}),
        ),
      ],
      child: MaterialApp(
        theme: getLightTheme(),
        home: PinnedTransactionsPage(),
      ),
    ));
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text("Rent"), findsOneWidget);
    expect(find.text("Bus"), findsOneWidget);
    expect(find.text("Coffee"), findsOneWidget);
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top("Bus"), lessThan(top("Rent")));
    expect(top("Rent"), lessThan(top("Coffee")));
    // The example tile of the preview.
    expect(find.text("example-transaction"), findsOneWidget);
    expect(find.byTooltip("unpin"), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 1));
    db.close();
    await tester.pump(const Duration(seconds: 1));
  });
}
