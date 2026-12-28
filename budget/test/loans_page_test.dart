import 'dart:async';

import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addButton.dart';
import 'package:budget/pages/creditDebtTransactionsPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/loansPage.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/colors.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

TransactionWallet wallet(String pk) {
  return TransactionWallet(
    walletPk: pk,
    name: "Account " + pk,
    colour: "#ff0000",
    dateCreated: DateTime(2026),
    order: 0,
    currency: "usd",
    decimals: 2,
    archived: false,
  );
}

AllWallets allWalletsOf(List<TransactionWallet> wallets) {
  return AllWallets(
    list: wallets,
    indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w},
  );
}

Objective loan(
  String pk, {
  required String name,
  double amount = 100,
  bool lent = false,
  int order = 0,
  DateTime? date,
  bool archived = false,
  String walletFk = "0",
}) {
  return Objective(
    objectivePk: pk,
    type: ObjectiveType.loan,
    name: name,
    amount: amount,
    order: order,
    dateCreated: date ?? DateTime(2026, 6, 1),
    income: lent,
    pinned: false,
    archived: archived,
    walletFk: walletFk,
  );
}

Future<void> insertTransaction(
  FinanceDatabase db,
  String pk, {
  required String name,
  required double amount,
  TransactionSpecialType? type,
  String? loanPk,
  bool paid = true,
  int daysAgo = 1,
}) async {
  await db.into(db.transactions).insert(TransactionsCompanion.insert(
        transactionPk: Value(pk),
        name: name,
        amount: amount,
        note: "",
        categoryFk: "1",
        walletFk: Value("0"),
        income: Value(amount > 0),
        paid: Value(paid),
        type: Value(type),
        objectiveLoanFk: Value(loanPk),
        dateCreated: Value(DateTime.now().subtract(Duration(days: daysAgo))),
      ));
}

/// Fills [db] with one-time loans, two active long-term loans and an archived
/// one. With every filter off the page total is 550 (owed) over four paid
/// transactions.
Future<void> insertLoans(FinanceDatabase db) async {
  await db.into(db.categories).insert(CategoriesCompanion.insert(
      categoryPk: Value("1"), name: "Food", order: 0));
  await insertTransaction(db, "lend",
      name: "Lunch money",
      amount: -100,
      type: TransactionSpecialType.credit,
      daysAgo: 2);
  await insertTransaction(db, "borrow",
      name: "Rent help",
      amount: 250,
      type: TransactionSpecialType.debt,
      daysAgo: 1);
  await insertTransaction(db, "settled",
      name: "Settled loan",
      amount: 999,
      type: TransactionSpecialType.debt,
      paid: false,
      daysAgo: 3);
  await insertTransaction(db, "expense", name: "Groceries", amount: -40);
  await db
      .into(db.objectives)
      .insert(loan("car", name: "Car loan", amount: 1000, order: 0));
  await db.into(db.objectives).insert(
      loan("bike", name: "Bike loan", amount: 400, lent: true, order: 1));
  await db.into(db.objectives).insert(
      loan("old", name: "Old loan", amount: 5000, order: 2, archived: true));
  await insertTransaction(db, "repay", name: "", amount: -300, loanPk: "car");
  await insertTransaction(db, "collect", name: "", amount: 100, loanPk: "bike");
  await insertTransaction(db, "oldRepay",
      name: "", amount: -700, loanPk: "old");
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  group('LoanFilter', () {
    test('maps the isCredit argument both ways', () {
      expect(LoanFilter.ofIsCredit(null), LoanFilter.all);
      expect(LoanFilter.ofIsCredit(true), LoanFilter.lent);
      expect(LoanFilter.ofIsCredit(false), LoanFilter.borrowed);
      for (LoanFilter filter in LoanFilter.values) {
        expect(LoanFilter.ofIsCredit(filter.isCredit), filter);
      }
    });

    test('lent loans are the ones marked as income', () {
      Objective lent = loan("a", name: "A", lent: true);
      Objective borrowed = loan("b", name: "B");
      expect(LoanFilter.all.includesLongTermLoan(lent), isTrue);
      expect(LoanFilter.all.includesLongTermLoan(borrowed), isTrue);
      expect(LoanFilter.lent.includesLongTermLoan(lent), isTrue);
      expect(LoanFilter.lent.includesLongTermLoan(borrowed), isFalse);
      expect(LoanFilter.borrowed.includesLongTermLoan(lent), isFalse);
      expect(LoanFilter.borrowed.includesLongTermLoan(borrowed), isTrue);
    });
  });

  group('LoanSort', () {
    test('stores the default order as null and the others as an entry', () {
      expect(LoanSort.defaultOrder.encode(), isNull);
      expect(LoanSort.dateCreated.encode(), "loanSort:-:dateCreated:-:");
      expect(LoanSort.title.encode(), "loanSort:-:title:-:");
      for (LoanSort sort in LoanSort.values) {
        expect(LoanSort.decode(sort.encode()), sort);
      }
    });

    test('finds its entry among others and ignores unknown values', () {
      expect(LoanSort.decode("searchQuery:-:null:-:loanSort:-:title:-:"),
          LoanSort.title);
      for (Object? value in [
        null,
        3,
        "",
        "title",
        "loanSort",
        "loanSort:-:",
        "loanSort:-:price:-:",
        "sortBy:-:title:-:",
        ["loanSort", "title"],
      ]) {
        expect(LoanSort.decode(value), LoanSort.defaultOrder,
            reason: value.toString());
      }
    });

    test('reads the page sort from Cashew\'s key', () {
      expect(LoanSort.settingsKey, "creditDebtPageSortFiltersString");
      expect(
          LoanSort.ofLoansPage(
              {"creditDebtPageSortFiltersString": "loanSort:-:dateCreated:-:"}),
          LoanSort.dateCreated);
      expect(LoanSort.ofLoansPage({}), LoanSort.defaultOrder);
    });
  });

  group('arrangeLongTermLoans', () {
    DateTime now = DateTime(2026, 12, 14);
    List<Objective> loans = [
      loan("a", name: "Car", order: 2, date: now.subtract(Duration(days: 1))),
      loan("b",
          name: "house",
          order: 0,
          lent: true,
          date: now.subtract(Duration(days: 30))),
      loan("c",
          name: "Apartment", order: 1, date: now.subtract(Duration(days: 5))),
      loan("d",
          name: "bike",
          order: 3,
          lent: true,
          date: now.subtract(Duration(days: 20))),
    ];
    List<String> pksOf(List<Objective> objectives) =>
        objectives.map((o) => o.objectivePk).toList();

    test('keeps the Edit Loans order by default', () {
      expect(pksOf(arrangeLongTermLoans(loans)), ["b", "c", "a", "d"]);
    });

    test('sorts by date, newest first, and by title, ignoring case', () {
      expect(pksOf(arrangeLongTermLoans(loans, sort: LoanSort.dateCreated)),
          ["a", "c", "d", "b"]);
      expect(pksOf(arrangeLongTermLoans(loans, sort: LoanSort.title)),
          ["c", "d", "a", "b"]);
    });

    test('ties keep the Edit Loans order', () {
      List<Objective> twins = [
        loan("x", name: "Same", order: 5, date: now),
        loan("y", name: "same", order: 1, date: now),
      ];
      expect(
          pksOf(arrangeLongTermLoans(twins, sort: LoanSort.title)), ["y", "x"]);
      expect(pksOf(arrangeLongTermLoans(twins, sort: LoanSort.dateCreated)),
          ["y", "x"]);
    });

    test('filters lent and borrowed loans', () {
      expect(pksOf(arrangeLongTermLoans(loans, filter: LoanFilter.lent)),
          ["b", "d"]);
      expect(pksOf(arrangeLongTermLoans(loans, filter: LoanFilter.borrowed)),
          ["c", "a"]);
    });

    test('searches names, ignoring case and surrounding spaces', () {
      expect(pksOf(arrangeLongTermLoans(loans, search: "  CAR ")), ["a"]);
      expect(pksOf(arrangeLongTermLoans(loans, search: "a")), ["c", "a"]);
      expect(
          pksOf(arrangeLongTermLoans(loans, search: "")), ["b", "c", "a", "d"]);
      expect(pksOf(arrangeLongTermLoans(loans, search: "   ")),
          ["b", "c", "a", "d"]);
      expect(pksOf(arrangeLongTermLoans(loans, search: "boat")), isEmpty);
    });

    test('combines the filter, the search and the sort', () {
      expect(
          pksOf(arrangeLongTermLoans(loans,
              filter: LoanFilter.borrowed, search: "a", sort: LoanSort.title)),
          ["c", "a"]);
    });
  });

  group('total helpers', () {
    test('a borrowed loan adds its amount and a lent loan takes it away',
        () async {
      await loadTestSettings({"longTermLoansDifferenceFeature": true});
      AllWallets wallets = allWalletsOf([wallet("0")]);
      expect(
          longTermLoansPrincipal([
            loan("a", name: "A", amount: 1000),
            loan("b", name: "B", amount: 400, lent: true),
          ], wallets),
          600);
      // Difference-only loans (amount -1) and loans on unknown accounts add
      // nothing.
      expect(
          longTermLoansPrincipal([
            loan("c", name: "C", amount: -1),
            loan("d", name: "D", amount: 50, walletFk: "gone"),
          ], wallets),
          0);
    });

    test('labels a positive total as owed and a negative one as owed to you',
        () {
      expect(loansTotalLabelKey(10), "you-owe");
      expect(loansTotalLabelKey(-10), "you-are-owed");
      expect(loansTotalLabelKey(0), isNull);
      expect(loansTotalLabelKey(0.0000001), isNull);
    });

    test('loanSearchQuery trims and drops blank queries', () {
      expect(loanSearchQuery(null), isNull);
      expect(loanSearchQuery("  "), isNull);
      expect(loanSearchQuery(" rent "), "rent");
    });

    test('switchToLatest follows the latest inner stream only', () async {
      StreamController<int> source = StreamController<int>();
      Map<int, StreamController<String>> inner = {
        1: StreamController<String>(),
        2: StreamController<String>(),
      };
      List<String> events = [];
      StreamSubscription<String> subscription =
          switchToLatest(source.stream, (int key) => inner[key]!.stream)
              .listen(events.add);
      source.add(1);
      await Future<void>.delayed(Duration.zero);
      inner[1]!.add("one-a");
      await Future<void>.delayed(Duration.zero);
      source.add(2);
      await Future<void>.delayed(Duration.zero);
      inner[2]!.add("two-a");
      await Future<void>.delayed(Duration.zero);
      expect(inner[1]!.hasListener, isFalse);
      expect(events, ["one-a", "two-a"]);
      await subscription.cancel();
      expect(source.hasListener, isFalse);
      expect(inner[2]!.hasListener, isFalse);
    });
  });

  group('database', () {
    late FinanceDatabase db;
    AllWallets wallets = allWalletsOf([wallet("0")]);

    setUp(() async {
      await loadTestSettings();
      db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
      global.database = db;
      await insertLoans(db);
    });
    tearDown(() => db.close());

    Future<TotalWithCount> totalOf(
        {LoanFilter filter = LoanFilter.all, String? search}) {
      return db
          .watchLoansPageTotal(
              allWallets: wallets, filter: filter, search: search)
          .first;
    }

    test('the total covers paid one-time and active long-term loans', () async {
      // One-time: -100 + 250. Car loan: 1000 - 300. Bike loan: -400 + 100.
      TotalWithCount total = await totalOf();
      expect(total.total, 550);
      expect(total.count, 4);
    });

    test('the toggle narrows the total to lent or borrowed loans', () async {
      TotalWithCount lent = await totalOf(filter: LoanFilter.lent);
      expect(lent.total, -400);
      expect(lent.count, 2);
      TotalWithCount borrowed = await totalOf(filter: LoanFilter.borrowed);
      expect(borrowed.total, 950);
      expect(borrowed.count, 2);
    });

    test('the search narrows one-time loans by text and long-term by name',
        () async {
      TotalWithCount car = await totalOf(search: "car");
      expect(car.total, 700);
      expect(car.count, 1);
      TotalWithCount rent = await totalOf(search: " rent ");
      expect(rent.total, 250);
      expect(rent.count, 1);
      TotalWithCount blank = await totalOf(search: "  ");
      expect(blank.total, 550);
    });

    test('the total follows changes to loans and transactions', () async {
      List<TotalWithCount> totals = [];
      StreamSubscription<TotalWithCount> subscription =
          db.watchLoansPageTotal(allWallets: wallets).listen(totals.add);
      await pumpEventQueue();
      expect(totals.last.total, 550);
      await (db.update(db.objectives)
            ..where((o) => o.objectivePk.equals("car")))
          .write(ObjectivesCompanion(amount: Value(2000)));
      await pumpEventQueue();
      expect(totals.last.total, 1550);
      await insertTransaction(db, "lend2",
          name: "Taxi", amount: -50, type: TransactionSpecialType.credit);
      await pumpEventQueue();
      expect(totals.last.total, 1500);
      expect(totals.last.count, 5);
      await subscription.cancel();
    });

    test('the total stream can be listened to again', () async {
      Stream<TotalWithCount> stream =
          db.watchLoansPageTotal(allWallets: wallets);
      expect((await stream.first).total, 550);
      expect((await stream.first).total, 550);
    });

    test('the One Time list follows the toggle and the search', () async {
      Future<List<String>> pksOf(bool? isCredit, String? search) async =>
          (await db.watchAllCreditDebtTransactions(isCredit, search).first)
              .map((t) => t.transactionPk)
              .toList();
      expect(await pksOf(null, null), ["borrow", "lend", "settled"]);
      expect(await pksOf(true, null), ["lend"]);
      expect(await pksOf(false, null), ["borrow", "settled"]);
      expect(await pksOf(null, "rent"), ["borrow"]);
    });
  });

  group('LoanSortSheet', () {
    Future<List<LoanSort>> pumpSheet(
        WidgetTester tester, LoanSort initial) async {
      await loadTestSettings();
      List<LoanSort> applied = [];
      await tester.pumpWidget(cashcavalTestApp(LoanSortSheet(
        initial: initial,
        onApply: applied.add,
      )));
      await tester.pump();
      return applied;
    }

    testWidgets('lists Default, Date and Title', (tester) async {
      await pumpSheet(tester, LoanSort.defaultOrder);
      for (String label in ["sort-default", "sort-date-created", "sort-title"])
        expect(find.text(label), findsOneWidget);
      expect(find.text("reset"), findsOneWidget);
      expect(find.text("apply"), findsOneWidget);
    });

    testWidgets('Apply hands back the picked order', (tester) async {
      List<LoanSort> applied = await pumpSheet(tester, LoanSort.defaultOrder);
      await tester.tap(find.text("sort-title"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("apply"));
      await tester.pumpAndSettle();
      expect(applied, [LoanSort.title]);
    });

    testWidgets('Reset hands back the default order', (tester) async {
      List<LoanSort> applied = await pumpSheet(tester, LoanSort.dateCreated);
      await tester.tap(find.text("reset"));
      await tester.pumpAndSettle();
      expect(applied, [LoanSort.defaultOrder]);
    });
  });

  group('Loans page', () {
    late FinanceDatabase db;

    Future<void> pumpPage(
      WidgetTester tester, {
      Map<String, dynamic> settings = const {},
      bool? isCredit,
      Future<void> Function(FinanceDatabase db)? seed,
    }) async {
      await loadTestSettings(settings);
      db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
      global.database = db;
      await tester.runAsync(() async {
        await (seed ?? insertLoans)(db);
      });
      tester.view.physicalSize = const Size(500, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<AllWallets>.value(value: allWalletsOf([wallet("0")])),
          Provider<AllTags>.value(
              value: AllTags(list: [], byTransactionPk: {})),
          Provider<AllPeople>.value(
            value: AllPeople(list: [], byTransactionPk: {}),
          ),
        ],
        child: MaterialApp(
          theme: getLightTheme(),
          home: CreditDebtTransactions(isCredit: isCredit),
        ),
      ));
      await pumpFrames(tester);
    }

    Future<void> closePage(WidgetTester tester) async {
      // Unmounts the streams and closes the database inside the fake clock,
      // so drift's cleanup timers run before the test ends.
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
      db.close();
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('shows both tabs, with sort and edit only on Long Term',
        (tester) async {
      await pumpPage(tester, seed: (db) async {
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value("1"), name: "Food", order: 0));
        await insertTransaction(db, "lend",
            name: "Lunch money",
            amount: -100,
            type: TransactionSpecialType.credit);
      });
      expect(find.text("one-time"), findsOneWidget);
      expect(find.text("long-term"), findsOneWidget);
      expect(find.byTooltip("sort-loans"), findsNothing);
      expect(find.byTooltip("edit-loans"), findsNothing);
      await tester.tap(find.text("long-term"));
      await pumpFrames(tester);
      expect(find.byTooltip("sort-loans"), findsOneWidget);
      expect(find.byTooltip("edit-loans"), findsOneWidget);
      expect(appStateSettings["loansLastPage"], 1);
      // With no long-term loans the tab holds only the add card.
      expect(find.byType(AddButton), findsOneWidget);
      await tester.tap(find.text("one-time"));
      await pumpFrames(tester);
      expect(find.byTooltip("sort-loans"), findsNothing);
      expect(appStateSettings["loansLastPage"], 0);
      expect(tester.takeException(), isNull);
      await closePage(tester);
    });

    testWidgets('the total is the same on both tabs and follows the toggle',
        (tester) async {
      await pumpPage(tester);
      expect(find.text("you-owe"), findsOneWidget);
      expect(find.text("4 transactions"), findsOneWidget);
      await tester.tap(find.text("long-term"));
      await pumpFrames(tester);
      expect(find.text("you-owe"), findsOneWidget);
      expect(find.text("4 transactions"), findsOneWidget);
      await tester.tap(find.text("loans-filter-lent"));
      await pumpFrames(tester);
      expect(find.text("you-are-owed"), findsOneWidget);
      expect(find.text("2 transactions"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await closePage(tester);
    });

    testWidgets('the toggle filters both lists', (tester) async {
      await pumpPage(tester);
      expect(find.text("Lunch money"), findsOneWidget);
      expect(find.text("Rent help"), findsOneWidget);
      await tester.tap(find.text("loans-filter-borrowed"));
      await pumpFrames(tester);
      expect(find.text("Lunch money"), findsNothing);
      expect(find.text("Rent help"), findsOneWidget);
      await tester.tap(find.text("long-term"));
      await pumpFrames(tester);
      expect(find.text("Car loan"), findsOneWidget);
      expect(find.text("Bike loan"), findsNothing);
      expect(find.text("Old loan"), findsNothing);
      await closePage(tester);
    });

    testWidgets('a preset filter comes from the page argument', (tester) async {
      await pumpPage(tester, isCredit: true);
      expect(find.text("Lunch money"), findsOneWidget);
      expect(find.text("Rent help"), findsNothing);
      expect(find.text("you-are-owed"), findsOneWidget);
      await closePage(tester);
    });

    testWidgets('the search button opens the Search loans field',
        (tester) async {
      await pumpPage(tester);
      Finder field = find.byType(TextField);
      bool fieldOpen() => tester
          .widget<AnimatedExpanded>(
              find.ancestor(of: field, matching: find.byType(AnimatedExpanded)))
          .expand;
      expect(field, findsNothing);
      await tester.tap(find.byTooltip("search"));
      await pumpFrames(tester);
      expect(find.byTooltip("search"), findsNothing);
      expect(fieldOpen(), isTrue);
      // The user can type right away.
      expect(tester.testTextInput.isVisible, isTrue);
      expect(
          tester.widget<TextField>(field).decoration?.hintText ??
              tester.widget<TextField>(field).decoration?.labelText,
          "search-loans-placeholder");
      await tester.enterText(field, "rent");
      await pumpFrames(tester);
      expect(find.text("Rent help"), findsOneWidget);
      expect(find.text("Lunch money"), findsNothing);
      expect(find.text("1 transaction"), findsOneWidget);
      await tester.tap(find.text("long-term"));
      await pumpFrames(tester);
      expect(find.text("Car loan"), findsNothing);
      expect(find.text("1 transaction"), findsOneWidget);
      // An emptied field stays open and shows everything again.
      await tester.enterText(field, "");
      await pumpFrames(tester);
      expect(fieldOpen(), isTrue);
      expect(find.text("Car loan"), findsOneWidget);
      expect(find.text("4 transactions"), findsOneWidget);
      await closePage(tester);
    });

    testWidgets('the Long Term tab follows the stored sort', (tester) async {
      Future<void> seed(FinanceDatabase db) async {
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value("1"), name: "Food", order: 0));
        await db.into(db.objectives).insert(
            loan("z", name: "Zebra", order: 0, date: DateTime(2026, 3, 1)));
        await db.into(db.objectives).insert(
            loan("a", name: "apple", order: 1, date: DateTime(2026, 1, 1)));
        await db.into(db.objectives).insert(
            loan("m", name: "Mango", order: 2, date: DateTime(2026, 5, 1)));
      }

      double top(String text) => tester.getTopLeft(find.text(text)).dy;

      await pumpPage(tester, settings: {"loansLastPage": 1}, seed: seed);
      expect(top("Zebra"), lessThan(top("apple")));
      expect(top("apple"), lessThan(top("Mango")));
      await closePage(tester);

      await pumpPage(tester,
          settings: {
            "loansLastPage": 1,
            "creditDebtPageSortFiltersString": LoanSort.title.encode(),
          },
          seed: seed);
      expect(top("apple"), lessThan(top("Mango")));
      expect(top("Mango"), lessThan(top("Zebra")));
      await closePage(tester);

      await pumpPage(tester,
          settings: {
            "loansLastPage": 1,
            "creditDebtPageSortFiltersString": LoanSort.dateCreated.encode(),
          },
          seed: seed);
      expect(top("Mango"), lessThan(top("Zebra")));
      expect(top("Zebra"), lessThan(top("apple")));
      await closePage(tester);
    });

    testWidgets('the sort button opens Sort Loans, which saves the order',
        (tester) async {
      await pumpPage(tester, settings: {"loansLastPage": 1}, seed: (db) async {
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value("1"), name: "Food", order: 0));
        await db.into(db.objectives).insert(loan("z", name: "Zebra", order: 0));
        await db.into(db.objectives).insert(loan("a", name: "apple", order: 1));
      });
      double top(String text) => tester.getTopLeft(find.text(text).first).dy;
      expect(top("Zebra"), lessThan(top("apple")));
      await tester.tap(find.byTooltip("sort-loans"));
      await pumpFrames(tester);
      expect(find.byType(LoanSortSheet), findsOneWidget);
      await tester.tap(find.text("sort-title"));
      await pumpFrames(tester);
      await tester.tap(find.text("apply"));
      await pumpFrames(tester);
      expect(find.byType(LoanSortSheet), findsNothing);
      expect(appStateSettings["creditDebtPageSortFiltersString"],
          "loanSort:-:title:-:");
      expect(top("apple"), lessThan(top("Zebra")));
      await tester.tap(find.byTooltip("sort-loans"));
      await pumpFrames(tester);
      await tester.tap(find.text("reset"));
      await pumpFrames(tester);
      expect(appStateSettings["creditDebtPageSortFiltersString"], isNull);
      expect(top("Zebra"), lessThan(top("apple")));
      expect(tester.takeException(), isNull);
      await closePage(tester);
    });
  });
}

Future<void> pumpFrames(WidgetTester tester) async {
  for (int i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
