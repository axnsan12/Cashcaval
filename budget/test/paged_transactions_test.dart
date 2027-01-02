import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/privateMode.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionDays.dart';
import 'package:budget/struct/transactionSort.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/futureRows.dart';
import 'package:budget/widgets/transactionEntry/pagedTransactions.dart';
import 'package:budget/widgets/transactionEntry/passingRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/util/scrollToRow.dart';
import 'package:budget/widgets/util/skippingList.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// A list without a limit reads its transactions in pages, and shows the same as a list that reads them all. Data is
// invented.

DateTime _noon(int daysAgo) {
  DateTime now = DateTime.now();
  return DateTime(now.year, now.month, now.day - daysAgo, 12);
}

TransactionsCompanion _row(
  String pk,
  int daysAgo, {
  double amount = -10,
  String category = "food",
  String wallet = "card",
  bool paid = true,
  String? pairedWith,
  int minute = 0,
}) => TransactionsCompanion.insert(
  transactionPk: Value(pk),
  name: pk,
  amount: amount,
  note: "",
  categoryFk: category,
  walletFk: Value(wallet),
  income: Value(amount > 0),
  paid: Value(paid),
  pairedTransactionFk: Value(pairedWith),
  dateCreated: Value(_noon(daysAgo).subtract(Duration(minutes: minute))),
);

/// Holds the reads of more than [most] rows back until [release].
class _HeldReads extends QueryInterceptor {
  _HeldReads(this.most);
  final int most;
  final Completer<void> _released = Completer();
  int held = 0;

  /// The transactions that came with all of their columns.
  int whole = 0;

  void release() => _released.complete();

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    List<Map<String, Object?>> rows = await executor.runSelect(statement, args);
    if (statement.contains('"transactions"."note" AS')) whole += rows.length;
    if (rows.length > most && !_released.isCompleted) {
      held++;
      await _released.future;
    }
    return rows;
  }
}

final ScrollController _scroll = ScrollController();

Future<void> _pumpList(
  WidgetTester tester, {
  required int? limit,
  String search = "",
  DateTime? start,
  DateTime? end,
  TransactionWallet? account,
  TransactionSort? sort,
  FutureRowsStart futureRowsStart = FutureRowsStart.open,
  bool settled = true,
  ListOpening? opening,
}) =>
    pumpExternalApp(
      tester,
      Scaffold(
        body: CustomScrollView(
          controller: _scroll,
          slivers: [
            TransactionEntries(
              start,
              end,
              key: const ValueKey("list"),
              account: account,
              walletFks: [if (account != null) account.walletPk],
              sort: sort,
              opening: opening,
              listID: "list",
              renderType: TransactionEntriesRenderType.slivers,
              limit: limit,
              search: search,
              enableFutureTransactionsCollapse: true,
              futureRowsStart: futureRowsStart,
              showTotalCashFlow: true,
            ),
          ],
        ),
      ),
      settled: settled,
    );

/// The texts of the list from top to bottom.
List<String> _texts(WidgetTester tester) {
  List<(double, double, String)> texts = [
    for (Element e in find.byType(TextFont).evaluate())
      if (e.renderObject case RenderBox box when box.hasSize && box.size.height > 1)
        (box.localToGlobal(Offset.zero).dy, box.localToGlobal(Offset.zero).dx, (e.widget as TextFont).text),
  ];
  texts.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
  return [for (var (_, _, String text) in texts) text];
}

Finder _rowOf(String pk) =>
    find.byWidgetPredicate((widget) => widget is TransactionEntryBox && widget.transactionKey == pk);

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
  });

  Future<FinanceDatabase> open(
    WidgetTester tester,
    List<TransactionsCompanion> rows, {
    QueryInterceptor? interceptor,
  }) async {
    FinanceDatabase db = await openTestDatabase(tester, interceptor: interceptor);
    await dbRun(tester, () async {
      await db.into(db.categories).insertOnConflictUpdate(
        CategoriesCompanion.insert(categoryPk: const Value("0"), name: "Balance Correction", order: 1),
      );
      await db.batch((batch) => batch.insertAll(db.transactions, rows));
    });
    return db;
  }

  for (bool net in [false, true]) {
    testWidgets("shows the same rows, days and totals as a list that reads everything${net ? ", with net totals" : ""}",
        (tester) async {
      appStateSettings["netSpendingDayTotal"] = net;
      phoneScreen(tester, height: 9000);
      Random random = Random(7);
      await open(tester, [
        for (int i = 0; i < 70; i++)
          _row(
            "Row $i",
            random.nextInt(30) - 4,
            amount: (random.nextInt(9000) - 6000) / 100,
            category: i % 9 == 0 ? "0" : "food",
            paid: i % 7 != 0,
          ),
        _row("Out", 3, amount: -50, category: "0", pairedWith: "In"),
        _row("In", 3, amount: 50, category: "0", wallet: "cash", pairedWith: "Out"),
      ]);
      await _pumpList(tester, limit: 2500);
      await settle(tester);
      expect(find.byType(PagedTransactions), findsNothing);
      List<String> whole = _texts(tester);
      expect(whole.length, greaterThan(150));
      await tester.pumpWidget(Container());
      await _pumpList(tester, limit: null);
      await settle(tester);
      expect(find.byType(PagedTransactions), findsOneWidget);
      expect(_texts(tester), whole);
    });
  }

  for (bool allTime in [true, false]) {
    testWidgets("shows an account ${allTime ? "of all time" : "in a period"} as a list that reads everything does", (tester) async {
      phoneScreen(tester, height: 9000);
      Random random = Random(11);
      await open(tester, [
        for (int i = 0; i < 150; i++)
          _row("Row $i", random.nextInt(40) - 4,
              amount: (random.nextInt(9000) - 6000) / 100, wallet: i % 3 == 0 ? "cash" : "card"),
      ]);
      Future<List<String>> texts(int? limit) async {
        await tester.pumpWidget(Container());
        await _pumpList(
          tester,
          limit: limit,
          account: testWallets.firstWhere((wallet) => wallet.walletPk == "card"),
          start: allTime ? null : _noon(20),
          end: allTime ? null : _noon(2),
        );
        await settle(tester);
        expect(find.byType(PagedTransactions), limit == null ? findsOneWidget : findsNothing);
        return _texts(tester);
      }

      List<String> whole = await texts(2500);
      expect(whole.length, greaterThan(allTime ? 200 : 80));
      expect(await texts(null), whole);
    });
  }

  testWidgets("another order than by date still has a limit", (tester) async {
    phoneScreen(tester, height: 800);
    await open(tester, [for (int i = 0; i < 40; i++) _row("Row $i", i, amount: -1.0 - i)]);
    await _pumpList(tester, limit: null, sort: const TransactionSort(TransactionSortField.amount, descending: true));
    await settle(tester);
    expect(find.byType(PagedTransactions), findsNothing);
    expect(find.byType(TransactionEntry), findsWidgets);
  });

  testWidgets("more future rows than the first read stay collapsed from the first frame, and count", (tester) async {
    phoneScreen(tester, height: 800);
    // The first rows arrive well before the days of the whole list.
    _HeldReads reads = _HeldReads(100);
    await open(tester, [
      for (int i = 0; i < 260; i++) _row("Later $i", -1 - i, amount: -1),
      for (int i = 0; i < 400; i++) _row("Done $i", i, amount: -1),
    ], interceptor: reads);
    await _pumpList(tester, limit: null, futureRowsStart: FutureRowsStart.collapsed, settled: false);
    for (int i = 0; i < 30; i++) {
      if (i == 15) {
        expect(reads.held, 1);
        reads.release();
      }
      await settle(tester, rounds: 1, step: const Duration(milliseconds: 16));
      for (Element row in find.byType(TransactionEntryBox).evaluate()) {
        expect((row.widget as TransactionEntryBox).transactionKey, startsWith("Done"));
      }
    }
    expect(find.textContaining("×260"), findsOneWidget);
    expect(_rowOf("Done 0").hitTestable(), findsOneWidget);
    List<String> listed = globalTransactionsListedOnPageID["list"]!;
    expect(listed, hasLength(660));
    expect(listed, containsAll(["Later 259", "Done 399"]));
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
    await settle(tester);
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
    await settle(tester);
    expect(find.textContaining("660 transactions"), findsOneWidget);
  });

  testWidgets("counts and selects matches that aren't read, and reads them on the way down", (tester) async {
    phoneScreen(tester, height: 800);
    await open(tester, [for (int i = 0; i < 6000; i++) _row("Row $i", i ~/ 5, amount: -1, minute: i % 5)]);
    await _pumpList(tester, limit: null);
    await settle(tester);
    expect(_rowOf("Row 0"), findsOneWidget);
    expect(
      globalTransactionsListedOnPageID["list"],
      hasLength(maxSelectableTransactionsListedOnPage),
    );
    for (double part in [0.3, 0.7, 1]) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent * part);
      await settle(tester);
      expect(find.byType(TransactionEntry).hitTestable(), findsWidgets);
    }
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
    await settle(tester);
    expect(_rowOf("Row 5999").hitTestable(), findsOneWidget);
    expect(find.textContaining("6000 transactions"), findsOneWidget);
    expect(find.textContaining("6,000"), findsOneWidget);
  });

  testWidgets("the days read in chunks are the same as those read at once", (tester) async {
    Random random = Random(3);
    FinanceDatabase db = await open(tester, [
      // Many rows have the same time, in one case more than a chunk.
      for (int i = 0; i < 300; i++) _row("Row $i", i < 40 ? 50 : random.nextInt(90), minute: random.nextInt(2)),
    ]);
    List<TransactionInList> atOnce =
        await dbRun(tester, () => db.readTransactionsInList(const TransactionListFilter()));
    expect(atOnce, hasLength(300));
    for (int chunk in [1, 7, 100, 299, 300, 301]) {
      List<TransactionInList> chunks =
          await dbRun(tester, () => db.readTransactionsInList(const TransactionListFilter(), chunk: chunk));
      expect(chunks.map((entry) => entry.date), atOnce.map((entry) => entry.date));
      expect({for (var entry in chunks) entry.pk}, {for (var entry in atOnce) entry.pk});
    }
  });

  testWidgets("follows writes far down without moving the page", (tester) async {
    phoneScreen(tester, height: 800);
    FinanceDatabase db = await open(tester, [for (int i = 0; i < 2000; i++) _row("Row $i", i ~/ 5, amount: -1, minute: i % 5)]);
    await _pumpList(tester, limit: null);
    await settle(tester);
    _scroll.jumpTo(_scroll.position.maxScrollExtent / 2);
    await settle(tester);
    String shown = (find.byType(TransactionEntryBox).hitTestable().evaluate().elementAt(3).widget as TransactionEntryBox)
        .transactionKey;
    double y = tester.getTopLeft(_rowOf(shown)).dy;
    Future<void> write(TransactionsCompanion change, String pk) => dbRun(
      tester,
      () => (db.update(db.transactions)..where((t) => t.transactionPk.equals(pk))).write(change),
    );
    await write(const TransactionsCompanion(name: Value("Renamed"), amount: Value(-101)), shown);
    await settle(tester);
    expect(find.text("Renamed"), findsOneWidget);
    expect(tester.getTopLeft(_rowOf(shown)).dy, y);

    await dbRun(tester, () => (db.delete(db.transactions)..where((t) => t.transactionPk.equals(shown))).go());
    await settle(tester);
    expect(_rowOf(shown), findsNothing);
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
    await settle(tester);
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
    await settle(tester);
    expect(find.textContaining("1999 transactions"), findsOneWidget);
  });

  for (int target in [3, 400, 3000, 5994]) {
    testWidgets("opens at row $target of 6000, and reads only what is around it", (tester) async {
      phoneScreen(tester, height: 800);
      _HeldReads reads = _HeldReads(1 << 30);
      await open(tester, [
        for (int i = 0; i < 6000; i++) _row("Row $i", i ~/ 5, amount: -1, minute: i % 5),
      ], interceptor: reads);
      reads.whole = 0;
      ListOpening opening = ListOpening(_noon(target ~/ 5));
      addTearDown(opening.dispose);
      await _pumpList(tester, limit: null, opening: opening, settled: false);
      for (int i = 0; i < 20 && find.byType(Scaffold).evaluate().isEmpty; i++) await tester.pump();
      bool? found;
      scrollToRow(
        page: tester.element(find.byType(Scaffold)),
        controller: _scroll,
        date: _noon(target ~/ 5),
        isRow: (key) => key == ValueKey("Row $target"),
        opening: opening,
      ).then((value) => found = value);
      for (int i = 0; i < 20 && found == null; i++) {
        await settle(tester, rounds: 1, step: const Duration(milliseconds: 16));
      }
      await settle(tester);
      expect(found, isTrue);
      expect(_rowOf("Row $target").hitTestable(), findsOneWidget);
      if (target > 10 && target < 5990) {
        expect(tester.getTopLeft(_rowOf("Row $target")).dy, closeTo(240, 20));
      }
      expect(reads.whole, lessThan(600));

      // The rows above and below are there, each once, in their order.
      for (double way in [-700, -700, -700, 700, 700, 700, 700]) {
        _scroll.jumpTo((_scroll.offset + way).clamp(0, _scroll.position.maxScrollExtent));
        await settle(tester);
        List<(double, int)> rows = [
          for (Element e in find.byType(TransactionEntryBox).hitTestable().evaluate())
            (
              (e.renderObject! as RenderBox).localToGlobal(Offset.zero).dy,
              int.parse((e.widget as TransactionEntryBox).transactionKey.substring(4)),
            ),
        ]..sort((a, b) => a.$1.compareTo(b.$1));
        expect(rows.length, greaterThan(5));
        for (int i = 1; i < rows.length; i++) expect(rows[i].$2, rows[i - 1].$2 + 1);
      }
      for (int i = 0; i < 8; i++) {
        _scroll.jumpTo(0);
        await settle(tester, rounds: 2);
      }
      expect(_rowOf("Row 0").hitTestable(), findsOneWidget);
    });
  }

  testWidgets("opens at the next older day when the day has no rows, and finds nothing there", (tester) async {
    phoneScreen(tester, height: 800);
    await open(tester, [
      for (int i = 0; i < 1000; i++)
        if (i ~/ 5 != 100) _row("Row $i", i ~/ 5, minute: i % 5),
    ]);
    ListOpening opening = ListOpening(_noon(100));
    addTearDown(opening.dispose);
    await _pumpList(tester, limit: null, opening: opening);
    await settle(tester);
    expect(await dbRun(tester, () => opening.shown), isFalse);
    expect(_rowOf("Row 505"), findsOneWidget);
  });

  testWidgets("shows the matches of a new search, and says when there are none", (tester) async {
    phoneScreen(tester, height: 800);
    await open(tester, [for (int i = 0; i < 600; i++) _row(i % 200 == 7 ? "Needle $i" : "Row $i", i ~/ 5)]);
    await _pumpList(tester, limit: null);
    await settle(tester);
    await _pumpList(tester, limit: null, search: "needle");
    await settle(tester);
    expect(find.byType(TransactionEntry), findsNWidgets(3));
    expect(find.textContaining("3 transactions"), findsOneWidget);
    await _pumpList(tester, limit: null, search: "haystack");
    await settle(tester);
    expect(find.byType(TransactionEntry), findsNothing);
  });

  // Opens a page with nothing on it, and returns what flies by between two of its days.
  Future<PassingDays> passingDays(WidgetTester tester, FinanceDatabase db, {required int from, required int to}) async {
    late BuildContext context;
    await pumpExternalApp(tester, Builder(builder: (c) => SizedBox(key: ValueKey((context = c).hashCode))));
    TransactionPages pages =
        TransactionPages((days) => db.watchTransactionList(const TransactionListFilter(), days: days));
    List<TransactionInList> entries =
        await dbRun(tester, () => db.readTransactionsInList(const TransactionListFilter()));
    TransactionDays days = TransactionDays.of(entries, (entry) => entry.amount);
    pages.follow(days);
    pages.prepare(from);
    await settle(tester);
    PassingDays passing = PassingDays(context, days: days, pages: pages, composites: const AllComposites.empty(), from: from, to: to);
    addTearDown(() {
      passing.dispose();
      pages.dispose();
    });
    return passing;
  }

  for (bool up in [false, true]) {
    testWidgets("the next days fly by first, then some from all over the way ${up ? "up" : "down"}", (tester) async {
      // The number of rows tells the days apart: one on the near days, two halfway and three at the other end.
      int rowsOn(int day) => up ? 3 - day ~/ 200 : 1 + day ~/ 200;
      FinanceDatabase db = await open(tester, [
        for (int day = 0; day < 600; day++)
          for (int i = 0; i < rowsOn(day); i++) _row("Row $day $i", day, minute: i),
      ]);
      PassingDays passing = await passingDays(tester, db, from: up ? 599 : 0, to: up ? 0 : 599);
      // The rows that flew by, each with whether the heading of its day stands above it.
      List<bool> headed = [];
      void fly(PassingSection section) => headed.add(section.height > 61);

      for (int i = 0; i < 2; i++) fly(passing.next()!);
      await settle(tester);
      // A few days are read ahead at a time, as on a flight.
      for (int frame = 0; frame < 60; frame++) {
        for (int i = 0; i < 4; i++) {
          if (passing.next() case PassingSection section) fly(section);
        }
        await settle(tester, rounds: 1);
      }
      // A day ends above its heading on the way up, and starts with it on the way down.
      // The last day of the way up may not have all of its rows yet.
      while (up && !headed.last) headed.removeLast();
      List<int> rows = [];
      for (bool heading in up ? headed.reversed : headed) heading ? rows.add(1) : rows.last++;
      if (up) rows = rows.reversed.toList();
      expect(rows.toSet(), {1, 2, 3});
      // Nothing comes from before, and the days near the end come last. The days right after the start follow those
      // that were read, in case they don't suffice.
      int sorted = 1;
      while (sorted < rows.length && rows[sorted] >= rows[sorted - 1]) sorted++;
      expect(sorted, greaterThan(60));
    });
  }

  testWidgets("the sides of a transfer fly by as one row", (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await open(tester, [
      _row("Lunch", 0),
      for (int pair = 0; pair < 3; pair++) ...[
        _row("Out $pair", 1, amount: -50, category: "0", pairedWith: "In $pair", minute: pair),
        _row("In $pair", 1, amount: 50, category: "0", wallet: "cash", pairedWith: "Out $pair", minute: pair),
      ],
      _row("Dinner", 1, minute: 9),
    ]);
    PassingDays passing = await passingDays(tester, db, from: 0, to: 1);
    List<double> heights = [];
    for (PassingSection? section = passing.next(); section != null; section = passing.next()) {
      heights.add(section.height);
    }
    // Three transfers, the first one under the heading of the day, and one payment.
    expect(heights, hasLength(4));
    expect(heights[0], greaterThan(92));
    expect(heights.sublist(1), [92, 92, 60]);
  });

  testWidgets("amounts that private mode hides fly by as bars", (tester) async {
    phoneScreen(tester);
    addTearDown(() => privateMode.value = const PrivateMode());
    FinanceDatabase db = await open(tester, [
      for (int day = 0; day < 4; day++)
        _row("Same", 0).copyWith(
          transactionPk: Value("Row $day"),
          amount: Value(day == 1 ? -12.34 : -9876.54),
          dateCreated: Value(DateTime(2020, 1, 5 - (day == 0 ? 0 : 1), 12, day)),
        ),
    ]);
    PassingDays passing = await passingDays(tester, db, from: 0, to: 1);
    Future<List<int>> pixels(double amount) async {
      await dbRun(
        tester,
        () => db.update(db.transactions).write(TransactionsCompanion(amount: Value(amount))),
      );
      await settle(tester);
      PassingDays days = await passingDays(tester, db, from: 0, to: 1);
      PassingSection section = days.next()!;
      return (await tester.runAsync(() async {
        ByteData? data = await (await section.picture.toImage(400, section.height.ceil())).toByteData();
        return data!.buffer.asUint8List().toList();
      }))!;
    }

    expect(passing.next(), isNotNull);
    expect(await pixels(-12.34), isNot(await pixels(-9876.54)));
    privateMode.value = const PrivateMode(hides: HiddenAmounts.all);
    expect(await pixels(-12.34), await pixels(-9876.54));
  });
}
