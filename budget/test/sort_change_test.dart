import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionSort.dart';
import 'package:budget/widgets/dateDivider.dart';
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

// The list of the Transactions tab changes its order while it shows rows. Data is invented.

const int _days = 12;
const int _perDay = 3;

DateTime _noon(int daysAgo) {
  DateTime now = DateTime.now();
  return DateTime(now.year, now.month, now.day - daysAgo, 12);
}

/// The amounts go up and down from day to day, so the rows of a day stand far apart in the order by amount.
double _amount(int day, int row) => -((day * 7 + row * 5) % 36 + 1).toDouble();

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  const TransactionSort newest = TransactionSort.defaultSort;
  const TransactionSort oldest = TransactionSort(TransactionSortField.dateCreated, descending: false);
  const TransactionSort amount = TransactionSort(TransactionSortField.amount, descending: true);
  const TransactionSort title = TransactionSort(TransactionSortField.title, descending: false);

  for (TransactionEntriesRenderType type in [
    TransactionEntriesRenderType.implicitlyAnimatedSlivers,
    TransactionEntriesRenderType.sliversNotSticky,
    TransactionEntriesRenderType.slivers,
  ]) {
    for (bool net in [false, true])
    testWidgets("every change of the order leaves each row and day once, as ${type.name}${net ? " with net totals" : ""}",
        (tester) async {
      appStateSettings["netSpendingDayTotal"] = net;
      phoneScreen(tester, height: 4000);
      FinanceDatabase db = await openTestDatabase(tester);
      await dbRun(tester, () async {
        for (int day = 0; day < _days; day++) {
          for (int row = 0; row < _perDay; row++) {
            await db.into(db.transactions).insert(
                  TransactionsCompanion.insert(
                    transactionPk: Value("$day.$row"),
                    name: "Row $day.$row",
                    amount: _amount(day, row),
                    note: "",
                    categoryFk: "food",
                    walletFk: const Value("card"),
                    paid: const Value(true),
                    dateCreated: Value(_noon(day - 2).add(Duration(minutes: row))),
                  ),
                );
          }
        }
      });

      Future<void> show(TransactionSort sort) => pumpExternalApp(
            tester,
            Scaffold(
              body: CustomScrollView(
                slivers: [
                  TransactionEntries(
                    null,
                    null,
                    listID: "list",
                    renderType: type,
                    sort: sort,
                    enableFutureTransactionsCollapse: true,
                    futureRowsStart: FutureRowsStart.open,
                  ),
                ],
              ),
            ),
          );

      // What takes up space, from top to bottom.
      List<T> shown<T>(Type widget, T Function(Widget widget) read) {
        List<(double, T)> found = [
          for (Element e in find.byType(widget).evaluate())
            if ((e.renderObject! as RenderBox).size.height > 1)
              ((e.renderObject! as RenderBox).localToGlobal(Offset.zero).dy, read(e.widget)),
        ];
        found.sort((a, b) => a.$1.compareTo(b.$1));
        return [for (var (_, T value) in found) value];
      }

      for (TransactionSort sort in [newest, amount, newest, title, oldest, amount, oldest, newest]) {
        await show(sort);
        await settle(tester, rounds: 12, step: const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        String reason = "${sort.field.name} ${sort.descending ? "down" : "up"}";

        List<String> rows = shown(TransactionEntryBox, (w) => (w as TransactionEntryBox).transactionKey);
        List<(int, int)> expected = [
          for (int day = 0; day < _days; day++)
            for (int row = 0; row < _perDay; row++) (day, row),
        ];
        expect(rows.toSet(), hasLength(rows.length), reason: "$reason shows a row twice");
        expect(rows, hasLength(expected.length), reason: reason);
        List<DateTime> days = shown(DateDivider, (w) => (w as DateDivider).date);
        switch (sort.field) {
          case TransactionSortField.dateCreated:
            List<String> byDate = [for (var (int day, int row) in expected) "$day.${_perDay - 1 - row}"];
            expect(rows, sort.descending ? byDate : byDate.reversed.toList(), reason: reason);
            List<DateTime> dates = [for (int day = 0; day < _days; day++) _noon(day - 2).copyWith(hour: 0)];
            expect(days, sort.descending ? dates : dates.reversed.toList(), reason: reason);
            if (!net) break;
            // The net total of a day counts it and the days before it.
            List<String?> totals = shown(DateDivider, (w) => (w as DateDivider).info);
            if (!sort.descending) totals = totals.reversed.toList();
            double sum = 0;
            for (int day = _days - 1; day >= 0; day--) {
              for (int row = 0; row < _perDay; row++) sum += _amount(day, row);
              expect(totals[day], contains(sum.abs().toStringAsFixed(0)), reason: "$reason on day $day");
            }
          case TransactionSortField.amount:
            List<double> amounts = [
              for (String pk in rows) _amount(int.parse(pk.split(".")[0]), int.parse(pk.split(".")[1])).abs(),
            ];
            expect(amounts, [...amounts]..sort((a, b) => b.compareTo(a)), reason: reason);
            expect(days, isEmpty, reason: reason);
          default:
            expect(days, isEmpty, reason: reason);
        }
      }
    });
  }
}
