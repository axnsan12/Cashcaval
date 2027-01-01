import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/pages/transactionsListPage.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/futureRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Where the rows after today start collapsed under "Future Transactions", and what opens them. Data is invented.

DateTime noon(int daysFromToday) {
  DateTime now = DateTime.now();
  return DateTime(now.year, now.month, now.day + daysFromToday, 12);
}

Future<void> addRow(FinanceDatabase db, String name, int daysFromToday, {double amount = -10, bool paid = true}) =>
    db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value(name),
          name: name,
          amount: amount,
          note: "",
          categoryFk: "food",
          walletFk: const Value("card"),
          paid: Value(paid),
          dateCreated: Value(noon(daysFromToday)),
        ));

final Finder header = find.text("Future Transactions");
final Finder pastHeader = find.text("Past Transactions");

// The rows of the transactions that take up space.
Set<String> shownRows(WidgetTester tester) => {
      for (Element e in find.byType(TransactionEntryBox).evaluate())
        if ((e.renderObject as RenderBox).size.height > 1) (e.widget as TransactionEntryBox).transactionKey,
    };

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
    globalCollapsedFutureID.value = {};
    globalSelectedID.value = {};
    recentlyAddedTransactionInfo.value = RecentlyAddedTransactionInfo(null, false);
    await global.sharedPreferences.remove("globalCollapsedFutureID");
  });

  // Two rows after today and two up to today.
  Future<FinanceDatabase> seed(WidgetTester tester, {int future = 2, int past = 2}) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (int i = 1; i <= future; i++) await addRow(db, "Later $i", i * 2);
      for (int i = 0; i < past; i++) await addRow(db, "Done $i", -i);
    });
    return db;
  }

  Future<void> openSearch(
    WidgetTester tester, {
    SearchFilters? filters,
    String? query,
    SearchPageTarget? scrollTo,
    double textScale = 1,
  }) async {
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        TransactionsSearchPage(
          initialFilters: filters ?? SearchFilters(),
          initialSearchQuery: query,
          scrollTo: scrollTo,
        ),
      ),
      textScale: textScale,
    );
    await settle(tester, rounds: 8);
  }

  TransactionsSearchPageState search(WidgetTester tester) => tester.state(find.byType(TransactionsSearchPage));

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(find.descendant(of: find.byType(TextInput), matching: find.byType(EditableText)), text);
    // The page searches half a second after the last key.
    await tester.pump(const Duration(seconds: 1));
    await settle(tester, rounds: 8);
  }

  Future<void> toggle(WidgetTester tester) async {
    await tester.tap(header);
    await settle(tester);
  }

  test("the header comes with one future row above past ones, and with three where the choice is kept", () {
    for (FutureRowsStart start in [FutureRowsStart.collapsed, FutureRowsStart.open]) {
      expect(start.showsHeader(future: 0, past: 5), isFalse);
      expect(start.showsHeader(future: 1, past: 1), isTrue);
      expect(start.showsHeader(future: 2, past: 0), isFalse);
      expect(start.showsHeader(future: 3, past: 0), isTrue);
    }
    expect(FutureRowsStart.asLeft.showsHeader(future: 2, past: 5), isFalse);
    expect(FutureRowsStart.asLeft.showsHeader(future: 3, past: 0), isTrue);
  });

  group("Search", () {
    for (String animations in ["slivers", "sliversNotSticky"]) {
      testWidgets("starts collapsed and never shows a future row while it loads ($animations)", (tester) async {
        if (animations == "sliversNotSticky") appStateSettings["appAnimations"] = 1;
        phoneScreen(tester, width: 360, height: 800);
        await seed(tester);
        await pumpAndOpen(tester, (context) => pushRoute(context, TransactionsSearchPage(initialFilters: SearchFilters())));
        for (int i = 0; i < 40; i++) {
          await settle(tester, rounds: 1, step: const Duration(milliseconds: 16));
          expect(shownRows(tester).where((name) => name.startsWith("Later")), isEmpty);
        }
        await settle(tester);
        expect(shownRows(tester), {"Done 0", "Done 1"});
        expect(header, findsOneWidget);
        expect(pastHeader, findsOneWidget);
        expect(find.textContaining("×2 hidden"), findsOneWidget);

        await toggle(tester);
        expect(shownRows(tester), {"Later 1", "Later 2", "Done 0", "Done 1"});
      });
    }

    testWidgets("collapses a single future row", (tester) async {
      phoneScreen(tester);
      await seed(tester, future: 1);
      await openSearch(tester);
      expect(shownRows(tester), {"Done 0", "Done 1"});
    });

    testWidgets("a row of today counts as past", (tester) async {
      phoneScreen(tester);
      await seed(tester, past: 1);
      await openSearch(tester);
      expect(shownRows(tester), {"Done 0"});
    });

    testWidgets("shows future rows that are alone", (tester) async {
      phoneScreen(tester);
      await seed(tester, future: 3, past: 0);
      await openSearch(tester);
      expect(header, findsOneWidget);
      expect(shownRows(tester), {"Later 1", "Later 2", "Later 3"});
    });

    testWidgets("the totals and Select All count the collapsed rows", (tester) async {
      phoneScreen(tester);
      await seed(tester);
      await openSearch(tester);
      Finder totals = find.textContaining("Total cash flow");
      String collapsed = tester.widget<Text>(totals).data!;
      expect(collapsed, contains("-40 RON"));
      expect(collapsed, contains("4 transactions"));
      await tester.longPress(find.text("Done 0"));
      await settle(tester);
      setSelectedTransactions(
          "TransactionsSearch", List.of(globalTransactionsListedOnPageID["TransactionsSearch"]!));
      await settle(tester);
      expect(globalSelectedID.value["TransactionsSearch"], hasLength(4));
      expect(find.textContaining("×2 selected"), findsOneWidget);
      expect(
          find.descendant(of: find.byType(SelectedTransactionsAppBar), matching: find.textContaining("-40 RON")),
          findsOneWidget);
      await toggle(tester);
      expect(tester.widget<Text>(totals).data, collapsed);
    });

    testWidgets("a text opens the future rows, and clearing it collapses them again", (tester) async {
      phoneScreen(tester);
      await seed(tester);
      await openSearch(tester);
      await type(tester, "Later");
      expect(shownRows(tester), {"Later 1", "Later 2"});
      await type(tester, "");
      expect(shownRows(tester), {"Done 0", "Done 1"});
      // Also after the user opened them, and after a text that nothing has.
      await toggle(tester);
      await type(tester, "Nothing like this");
      expect(shownRows(tester), isEmpty);
      await type(tester, "");
      expect(shownRows(tester), {"Done 0", "Done 1"});
    });

    testWidgets("starts open with a text or a title filter", (tester) async {
      phoneScreen(tester);
      await seed(tester);
      await dbRun(tester, () async {
        await addRow(global.database, "Rent now", -1);
        await addRow(global.database, "Rent next", 20);
      });
      await openSearch(tester, query: "Rent");
      expect(header, findsOneWidget);
      expect(shownRows(tester), {"Rent now", "Rent next"});
      Navigator.of(tester.element(find.byType(TransactionsSearchPage))).pop();
      await settle(tester);
      await openSearch(tester, filters: SearchFilters(titleContains: "Rent"));
      expect(shownRows(tester), {"Rent now", "Rent next"});
    });

    testWidgets("a choice holds over other filters, until the page closes", (tester) async {
      phoneScreen(tester);
      await seed(tester);
      globalCollapsedFutureID.value = {"TransactionsSearch": false};
      await openSearch(tester);
      expect(shownRows(tester), {"Done 0", "Done 1"});
      await toggle(tester);
      search(tester).searchFilters.dateTimeRange = DateTimeRange(start: noon(-30), end: noon(30));
      search(tester).refreshState();
      await settle(tester, rounds: 8);
      expect(shownRows(tester), {"Later 1", "Later 2", "Done 0", "Done 1"});
      expect(globalCollapsedFutureID.value, {"TransactionsSearch": false});

      Navigator.of(tester.element(find.byType(TransactionsSearchPage))).pop();
      await settle(tester);
      await openSearch(tester);
      expect(shownRows(tester), {"Done 0", "Done 1"});
    });

    testWidgets("opens for a future row that flashes, and not for another one", (tester) async {
      phoneScreen(tester);
      FinanceDatabase db = await seed(tester);
      await openSearch(tester);
      flashTransaction("Done 1", flashCount: 1);
      await settle(tester);
      expect(shownRows(tester), {"Done 0", "Done 1"});

      // The row comes after its flash, as when it was just added.
      flashTransaction("Added", flashCount: 1);
      await dbRun(tester, () => addRow(db, "Added", 5));
      await settle(tester, rounds: 10);
      expect(shownRows(tester), {"Later 1", "Later 2", "Added", "Done 0", "Done 1"});
      expect(recentlyAddedTransactionInfo.value.shouldAnimate, isFalse);

      await toggle(tester);
      expect(shownRows(tester), {"Done 0", "Done 1"});
      flashTransaction("Later 1", flashCount: 1);
      await settle(tester, rounds: 10);
      expect(shownRows(tester), contains("Later 1"));
    });

    testWidgets("opened at a future row shows it", (tester) async {
      phoneScreen(tester);
      await seed(tester);
      await openSearch(
        tester,
        scrollTo: SearchPageTarget(date: noon(2), transactionPks: const ["Later 1"], newerRows: 2),
      );
      expect(shownRows(tester), contains("Later 1"));
    });

    for (double scale in [1.0, 1.5]) {
      testWidgets("the collapsed header fits a narrow screen at text scale $scale", (tester) async {
        phoneScreen(tester, width: 360, height: 800);
        await seed(tester, future: 12);
        await openSearch(tester, textScale: scale);
        expect(tester.takeException(), isNull);
        Rect title = tester.getRect(header);
        Rect count = tester.getRect(find.textContaining("×12 hidden"));
        expect(title.left, greaterThanOrEqualTo(0));
        expect(count.left, greaterThanOrEqualTo(title.right));
        expect(count.right, lessThan(360));
        // The collapsed rows leave no gap above the past ones.
        double gap = tester.getTopLeft(pastHeader).dy - title.bottom;
        expect(gap, inInclusiveRange(0, 40));
      });
    }
  });

  testWidgets("other lists keep the stored choice, and a header from three future rows on", (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await seed(tester);
    await pumpExternalApp(
      tester,
      const Scaffold(
        body: CustomScrollView(slivers: [TransactionEntries(null, null, listID: "budget")]),
      ),
    );
    await settle(tester);
    expect(header, findsNothing);
    await dbRun(tester, () => addRow(db, "Later 3", 6));
    await settle(tester, rounds: 10);
    expect(shownRows(tester), hasLength(5));
    await toggle(tester);
    expect(shownRows(tester), {"Done 0", "Done 1"});
    expect(jsonDecode(global.sharedPreferences.getString("globalCollapsedFutureID")!), {"budget": true});
  });

  group("the Transactions tab", () {
    // A month that has days after today: the current one, unless today is its last day.
    bool lastDay = noon(1).day == 1;

    testWidgets("starts this month collapsed and keeps a choice over other months", skip: lastDay, (tester) async {
      phoneScreen(tester, width: 360, height: 800);
      FinanceDatabase db = await openTestDatabase(tester);
      int toNextMonth = DateTime.utc(noon(0).year, noon(0).month + 1)
          .difference(DateTime.utc(noon(0).year, noon(0).month, noon(0).day))
          .inDays;
      await dbRun(tester, () async {
        await addRow(db, "Today", 0);
        await addRow(db, "Later", 1);
        for (int i = 0; i < 3; i++) await addRow(db, "Next month $i", toNextMonth + i);
      });
      await pumpExternalApp(tester, const TransactionsListPage());
      await settle(tester);
      expect(shownRows(tester), {"Today"});

      Future<void> swipe(double dx) async {
        // Below the rows, because a swipe on a row splits it.
        await tester.flingFrom(const Offset(180, 760), Offset(dx, 0), 2000);
        await settle(tester, rounds: 12);
      }

      await toggle(tester);
      expect(shownRows(tester), {"Today", "Later"});
      await swipe(-300);
      // A month with future rows only starts open.
      expect(header, findsOneWidget);
      expect(shownRows(tester), {"Next month 0", "Next month 1", "Next month 2"});
      await swipe(-300);
      await swipe(300);
      await swipe(300);
      expect(shownRows(tester), {"Today", "Later"});
      expect(globalCollapsedFutureID.value, isEmpty);
    });
  });
}
