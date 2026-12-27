import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/pages/transactionsListPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionSort.dart';
import 'package:budget/widgets/accountFilterChips.dart';
import 'package:budget/widgets/dateDivider.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/transferPairHeader.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

TransactionWallet wallet(String pk, {bool archived = false}) {
  return TransactionWallet(
    walletPk: pk,
    name: "Account " + pk,
    colour: "#ff0000",
    dateCreated: DateTime(2026),
    order: 0,
    currency: "usd",
    decimals: 2,
    archived: archived,
  );
}

AllWallets allWalletsOf(List<TransactionWallet> wallets) {
  return AllWallets(
    list: wallets,
    indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w},
  );
}

// Noon of a day, so that a second later is still the same day, whenever the test runs.
DateTime daysAgo(int days) {
  DateTime now = DateTime.now();
  return DateTime(now.year, now.month, now.day - days, 12);
}

Future<void> insertTransaction(
  FinanceDatabase db,
  String pk, {
  required String name,
  required double amount,
  required DateTime date,
  DateTime? modified,
  String categoryFk = "1",
  String walletFk = "0",
  String? pairedPk,
}) async {
  await db.into(db.transactions).insert(TransactionsCompanion.insert(
        transactionPk: Value(pk),
        pairedTransactionFk: Value(pairedPk),
        name: name,
        amount: amount,
        note: "",
        categoryFk: categoryFk,
        walletFk: Value(walletFk),
        income: Value(amount > 0),
        paid: Value(true),
        dateCreated: Value(date),
        dateTimeModified: Value(modified ?? date),
      ));
}

Future<void> insertCategories(FinanceDatabase db) async {
  await db.into(db.categories).insert(CategoriesCompanion.insert(
      categoryPk: Value("0"), name: "Balance Correction", order: 0));
  await db.into(db.categories).insert(CategoriesCompanion.insert(
      categoryPk: Value("1"), name: "Food", order: 1));
  await db.into(db.categories).insert(CategoriesCompanion.insert(
      categoryPk: Value("2"), name: "Bills", order: 2));
}

Future<void> pumpFrames(WidgetTester tester) async {
  for (int i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  group('TransactionSort', () {
    test('encodes and decodes every field and direction', () {
      for (TransactionSortField field in TransactionSortField.values) {
        for (bool descending in [true, false]) {
          TransactionSort sort = TransactionSort(field, descending: descending);
          expect(TransactionSort.decode(sort.encode()), sort);
        }
      }
      expect(TransactionSort(TransactionSortField.amount, descending: true)
          .encode(), "amount:desc");
      expect(TransactionSort.defaultSort.encode(), "dateCreated:desc");
    });

    test('decodes unknown values to the default', () {
      for (Object? value in [
        null,
        3,
        "",
        "amount",
        "amount:up",
        "price:desc",
        "amount:desc:extra",
        ["amount", "desc"],
      ]) {
        expect(TransactionSort.decode(value), TransactionSort.defaultSort,
            reason: value.toString());
      }
    });

    test('reads the page sort from the settings', () {
      expect(
          TransactionSort.ofTransactionsListPage(
              {"transactionsListPageSort": "title:asc"}),
          TransactionSort(TransactionSortField.title, descending: false));
      expect(TransactionSort.ofTransactionsListPage({}),
          TransactionSort.defaultSort);
    });

    test('a tap on the selected field flips it, another field starts fresh',
        () {
      TransactionSort sort = TransactionSort.defaultSort;
      sort = sort.afterTap(TransactionSortField.dateCreated);
      expect(sort,
          TransactionSort(TransactionSortField.dateCreated, descending: false));
      sort = sort.afterTap(TransactionSortField.amount);
      expect(
          sort, TransactionSort(TransactionSortField.amount, descending: true));
      sort = sort.afterTap(TransactionSortField.title);
      expect(
          sort, TransactionSort(TransactionSortField.title, descending: false));
      sort = sort.afterTap(TransactionSortField.dateModified);
      expect(sort,
          TransactionSort(TransactionSortField.dateModified, descending: true));
    });

    test('only date created order keeps day groups', () {
      expect(TransactionSort.defaultSort.groupsByDay, isTrue);
      expect(TransactionSort.defaultSort.newestFirst, isTrue);
      TransactionSort oldestFirst =
          TransactionSort(TransactionSortField.dateCreated, descending: false);
      expect(oldestFirst.groupsByDay, isTrue);
      expect(oldestFirst.newestFirst, isFalse);
      for (TransactionSortField field in [
        TransactionSortField.dateModified,
        TransactionSortField.amount,
        TransactionSortField.title,
      ]) {
        expect(TransactionSort(field, descending: true).groupsByDay, isFalse);
      }
    });
  });

  group('account chip helpers', () {
    test('All clears the selection and an account toggles its key', () {
      expect(walletPksAfterChipTap(["a", "b"], null), isEmpty);
      expect(walletPksAfterChipTap([], "a"), ["a"]);
      expect(walletPksAfterChipTap(["a"], "b"), ["a", "b"]);
      expect(walletPksAfterChipTap(["a", "b"], "a"), ["b"]);
    });

    test('archived accounts get a chip only while selected', () {
      List<TransactionWallet> wallets = [
        wallet("a"),
        wallet("old", archived: true),
        wallet("b"),
      ];
      expect(accountFilterChipWallets(wallets, []).map((w) => w.walletPk),
          ["a", "b"]);
      expect(accountFilterChipWallets(wallets, ["old"]).map((w) => w.walletPk),
          ["a", "old", "b"]);
    });

    test('the row needs the setting and more than one account', () {
      expect(showAccountFilterChips({"pinAccountFilters": true}, 2), isTrue);
      expect(showAccountFilterChips({}, 2), isTrue);
      expect(showAccountFilterChips({"pinAccountFilters": false}, 2), isFalse);
      expect(showAccountFilterChips({"pinAccountFilters": true}, 1), isFalse);
    });
  });

  group('getTransactionCategoryWithDay', () {
    late FinanceDatabase db;

    setUp(() async {
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      await insertCategories(db);
      await insertTransaction(db, "a",
          name: "banana", amount: -5, date: daysAgo(3), modified: daysAgo(1));
      // A blank name shows, and sorts as, the category's name.
      await insertTransaction(db, "b",
          name: "",
          amount: -50,
          date: daysAgo(2),
          modified: daysAgo(5),
          categoryFk: "2");
      await insertTransaction(db, "c",
          name: "Apple", amount: 20, date: daysAgo(1), modified: daysAgo(4));
      await insertTransaction(db, "d",
          name: "cherry",
          amount: -12.5,
          date: daysAgo(4),
          modified: daysAgo(2),
          walletFk: "w2");
      // The same size as "a" but older, so "a" comes first in either
      // direction.
      await insertTransaction(db, "e",
          name: "Date", amount: 5, date: daysAgo(6), modified: daysAgo(6));
    });
    tearDown(() => db.close());

    Future<List<String>> pksSortedBy(TransactionSort? sort,
        {List<String> walletPks = const []}) async {
      List<TransactionWithCategory> rows = await db
          .getTransactionCategoryWithDay(
            null,
            null,
            budgetTransactionFilters: null,
            memberTransactionFilters: null,
            searchFilters: SearchFilters(walletPks: walletPks),
            sort: sort,
          )
          .first;
      return rows.map((row) => row.transaction.transactionPk).toList();
    }

    TransactionSort by(TransactionSortField field, bool descending) =>
        TransactionSort(field, descending: descending);

    test('keeps date created, newest first, without a sort', () async {
      expect(await pksSortedBy(null), ["c", "b", "a", "d", "e"]);
      expect(await pksSortedBy(TransactionSort.defaultSort),
          ["c", "b", "a", "d", "e"]);
      expect(await pksSortedBy(by(TransactionSortField.dateCreated, false)),
          ["e", "d", "a", "b", "c"]);
    });

    test('sorts by the last edit', () async {
      expect(await pksSortedBy(by(TransactionSortField.dateModified, true)),
          ["a", "d", "c", "b", "e"]);
      expect(await pksSortedBy(by(TransactionSortField.dateModified, false)),
          ["e", "b", "c", "d", "a"]);
    });

    test('sorts by the amount\'s size, newest first among equals', () async {
      expect(await pksSortedBy(by(TransactionSortField.amount, true)),
          ["b", "c", "d", "a", "e"]);
      expect(await pksSortedBy(by(TransactionSortField.amount, false)),
          ["a", "e", "d", "c", "b"]);
    });

    test('sorts by the shown title, ignoring case', () async {
      expect(await pksSortedBy(by(TransactionSortField.title, false)),
          ["c", "a", "b", "d", "e"]);
      expect(await pksSortedBy(by(TransactionSortField.title, true)),
          ["e", "d", "b", "a", "c"]);
    });

    test('sorts within the accounts the chips select', () async {
      expect(
          await pksSortedBy(by(TransactionSortField.amount, true),
              walletPks: ["w2"]),
          ["d"]);
      expect(
          await pksSortedBy(by(TransactionSortField.amount, true),
              walletPks: ["0", "w2"]),
          ["b", "c", "d", "a", "e"]);
      expect(await pksSortedBy(null, walletPks: ["0"]), ["c", "b", "a", "e"]);
    });
  });

  group('AccountFilterChips', () {
    Future<List<List<String>>> pumpChips(
      WidgetTester tester, {
      required List<TransactionWallet> wallets,
      List<String> selected = const [],
      Map<String, dynamic> settings = const {},
    }) async {
      await loadTestSettings(settings);
      List<List<String>> changes = [];
      await tester.pumpWidget(Provider<AllWallets>.value(
        value: allWalletsOf(wallets),
        child: cashcavalTestApp(AccountFilterChips(
          selectedWalletPks: selected,
          onChanged: changes.add,
        )),
      ));
      await tester.pump();
      return changes;
    }

    testWidgets('an account chip adds its key and All clears them',
        (tester) async {
      List<List<String>> changes = await pumpChips(tester,
          wallets: [wallet("a"), wallet("b"), wallet("c")], selected: ["a"]);
      SelectChips<TransactionWallet?> chips =
          tester.widget(find.byType(SelectChips<TransactionWallet?>));
      expect(chips.items.map((w) => w?.walletPk), [null, "a", "b", "c"]);
      expect(chips.getSelected(null), isFalse);
      expect(chips.getSelected(wallet("a")), isTrue);
      // SelectChips keeps an invisible copy of its first chip to measure the
      // row height, so only hit-testable labels are tapped.
      await tester.tap(find.text("Account b").hitTestable());
      await tester.tap(find.text("all").hitTestable());
      await tester.tap(find.text("Account a").hitTestable());
      expect(changes, [
        ["a", "b"],
        [],
        [],
      ]);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('All is selected when no account is', (tester) async {
      await pumpChips(tester, wallets: [wallet("a"), wallet("b")]);
      SelectChips<TransactionWallet?> chips =
          tester.widget(find.byType(SelectChips<TransactionWallet?>));
      expect(chips.getSelected(null), isTrue);
      expect(chips.getSelected(wallet("a")), isFalse);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('the row is absent with the setting off', (tester) async {
      await pumpChips(tester,
          wallets: [wallet("a"), wallet("b")],
          settings: {"pinAccountFilters": false});
      expect(find.byType(SelectChips<TransactionWallet?>), findsNothing);
    });

    testWidgets('the row is absent with one account', (tester) async {
      await pumpChips(tester,
          wallets: [wallet("a"), wallet("old", archived: true)]);
      expect(find.byType(SelectChips<TransactionWallet?>), findsNothing);
    });
  });

  group('TransactionSortSheet', () {
    Future<List<TransactionSort>> pumpSheet(
        WidgetTester tester, TransactionSort initial) async {
      await loadTestSettings();
      List<TransactionSort> applied = [];
      await tester.pumpWidget(cashcavalTestApp(TransactionSortSheet(
        initial: initial,
        onApply: applied.add,
      )));
      await tester.pump();
      return applied;
    }

    testWidgets('shows the four fields with an arrow on the selected one',
        (tester) async {
      await pumpSheet(tester, TransactionSort.defaultSort);
      for (String label in [
        "sort-date-created",
        "sort-date-modified",
        "sort-amount",
        "sort-title",
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.byTooltip("sort-descending"), findsOneWidget);
      expect(find.byTooltip("sort-ascending"), findsNothing);
    });

    testWidgets('a tap picks a field and a second tap flips it',
        (tester) async {
      List<TransactionSort> applied =
          await pumpSheet(tester, TransactionSort.defaultSort);
      await tester.tap(find.text("sort-amount"));
      await tester.pumpAndSettle();
      expect(find.byTooltip("sort-descending"), findsOneWidget);
      await tester.tap(find.text("sort-amount"));
      await tester.pumpAndSettle();
      expect(find.byTooltip("sort-ascending"), findsOneWidget);
      await tester.tap(find.text("apply"));
      await tester.pumpAndSettle();
      expect(applied,
          [TransactionSort(TransactionSortField.amount, descending: false)]);
    });

    testWidgets('Reset hands back the default sort', (tester) async {
      List<TransactionSort> applied = await pumpSheet(tester,
          TransactionSort(TransactionSortField.title, descending: false));
      expect(find.byTooltip("sort-ascending"), findsOneWidget);
      await tester.tap(find.text("reset"));
      await tester.pumpAndSettle();
      expect(applied, [TransactionSort.defaultSort]);
    });
  });

  testWidgets('the page settings sheet switches the account chips',
      (tester) async {
    await loadTestSettings();
    await tester.pumpWidget(cashcavalTestApp(TransactionsPageSettingsSheet()));
    await tester.pump();
    expect(find.text("monthly-spending-summary"), findsOneWidget);
    expect(find.text("account-chips"), findsOneWidget);
    expect(appStateSettings["pinAccountFilters"], isTrue);
    await tester.tap(find.text("account-chips"));
    await tester.pumpAndSettle();
    expect(appStateSettings["pinAccountFilters"], isFalse);
  });

  testWidgets('the page menu sorts and the chips filter by account',
      (tester) async {
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    await loadTestSettings();
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<AllWallets>.value(
            value: allWalletsOf([wallet("0"), wallet("w2")])),
        Provider<AllTags>.value(value: AllTags(list: [], byTransactionPk: {})),
        Provider<AllPeople>.value(
          value: AllPeople(list: [], byTransactionPk: {}),
        ),
      ],
      child: MaterialApp(
        theme: getLightTheme(),
        home: TransactionsListPage(),
      ),
    ));
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(AccountFilterChips), findsOneWidget);
    expect(find.text("Account w2").hitTestable(), findsOneWidget);
    expect(find.byTooltip("filters"), findsNothing);
    // The page framework builds its actions twice, for the expanded and the
    // collapsed app bar.
    await tester.tap(find.byIcon(Icons.more_vert_rounded).hitTestable().first);
    // The menu items breathe without end, so the test pumps frames instead of
    // waiting for the animations to settle.
    await pumpFrames(tester);
    expect(find.text("filters"), findsOneWidget);
    expect(find.text("sort"), findsOneWidget);
    expect(find.text("settings"), findsOneWidget);

    await tester.tap(find.text("sort"));
    await pumpFrames(tester);
    expect(find.byType(TransactionSortSheet), findsOneWidget);
    await tester.tap(find.text("sort-amount"));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text("apply"));
    await pumpFrames(tester);
    expect(appStateSettings["transactionsListPageSort"], "amount:desc");

    await tester.tap(find.text("Account w2").hitTestable());
    await tester.pump(const Duration(milliseconds: 500));
    SearchFilters saved = SearchFilters()
      ..loadFilterString(
          appStateSettings["transactionsListPageSetFiltersString"]);
    expect(saved.walletPks, ["w2"]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 2));
    db.close();
    await tester.pump(const Duration(seconds: 1));
  });

  group('TransactionEntries', () {
    Future<void> pumpEntries(WidgetTester tester, TransactionSort sort,
        {Map<String, dynamic> settings = const {}}) async {
      FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      await tester.runAsync(() async {
        await insertCategories(db);
        DateTime transferTime = daysAgo(2);
        await insertTransaction(db, "out",
            name: "",
            amount: -30,
            date: transferTime,
            categoryFk: "0",
            pairedPk: "in");
        await insertTransaction(db, "in",
            name: "",
            amount: 30,
            date: transferTime.add(Duration(seconds: 1)),
            categoryFk: "0",
            walletFk: "w2",
            pairedPk: "out");
        await insertTransaction(db, "small",
            name: "Small", amount: -2, date: daysAgo(1));
        await insertTransaction(db, "large",
            name: "Large", amount: -90, date: daysAgo(3));
      });
      await loadTestSettings(settings);
      tester.view.physicalSize = const Size(800, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<AllWallets>.value(
              value: allWalletsOf([wallet("0"), wallet("w2")])),
          Provider<AllTags>.value(
              value: AllTags(list: [], byTransactionPk: {})),
          Provider<AllPeople>.value(
            value: AllPeople(list: [], byTransactionPk: {}),
          ),
        ],
        child: cashcavalTestApp(TransactionEntries(
          null,
          null,
          renderType: TransactionEntriesRenderType.nonSlivers,
          listID: "test",
          sort: sort,
        )),
      ));
      for (int i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      addTearDown(() async {
        await tester.pumpWidget(Container());
        await tester.pump(const Duration(seconds: 1));
        db.close();
        await tester.pump(const Duration(seconds: 1));
      });
    }

    double top(WidgetTester tester, String text) =>
        tester.getTopLeft(find.text(text)).dy;

    testWidgets('date order keeps the day banners', (tester) async {
      await pumpEntries(tester, TransactionSort.defaultSort);
      expect(find.byType(DateDivider), findsNWidgets(3));
      expect(find.byType(TransferPairHeader), findsOneWidget);
      expect(top(tester, "Small"), lessThan(top(tester, "Large")));
      expect(tester.takeException(), isNull);
    });

    testWidgets('net banners follow the order of the days', (tester) async {
      Future<List<String>> bannerInfos(TransactionSort sort) async {
        await pumpEntries(tester, sort,
            settings: {"netSpendingDayTotal": true});
        List<String> infos = tester
            .widgetList<DateDivider>(find.byType(DateDivider))
            .map((divider) => divider.info ?? "")
            .toList();
        await tester.pumpWidget(Container());
        await tester.pump(const Duration(seconds: 1));
        return infos;
      }

      List<String> newestFirst = await bannerInfos(TransactionSort.defaultSort);
      List<String> oldestFirst = await bannerInfos(
          TransactionSort(TransactionSortField.dateCreated, descending: false));
      expect(newestFirst.length, 3);
      expect(newestFirst.first, isNot(newestFirst.last));
      expect(oldestFirst, newestFirst.reversed.toList());
    });

    testWidgets('amount order draws one flat list and keeps transfer pairs',
        (tester) async {
      await pumpEntries(tester,
          TransactionSort(TransactionSortField.amount, descending: true));
      expect(find.byType(DateDivider), findsNothing);
      expect(find.byType(TransferPairHeader), findsOneWidget);
      double pairTop = tester.getTopLeft(find.byType(TransferPairHeader)).dy;
      expect(top(tester, "Large"), lessThan(pairTop));
      expect(pairTop, lessThan(top(tester, "Small")));
      expect(tester.takeException(), isNull);
    });
  });
}
