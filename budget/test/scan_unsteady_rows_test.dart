import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/scanTemplateSession.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/scan_fixtures.dart';

// Lists that scroll while the service reads them (docs/features/external-accounts.md §5.4). The app gives the
// view of a row that scrolls out to another payment. The service marks a row whose view changed under it, and
// gives every row's index in the list. Every row is invented.

const List<List<String>> payments = [
  ["Cafe Luna", "12.12.2026", "-9,50 RON"],
  ["Green Market", "12.12.2026", "-140,25 RON"],
  ["Book Corner", "11.12.2026", "-54,90 RON"],
  ["City Transport", "11.12.2026", "-3,00 RON"],
  ["Sushi Bar", "10.12.2026", "-61,00 RON"],
  ["Pharmacy Nova", "10.12.2026", "-27,80 RON"],
  ["Bakery", "9.12.2026", "-12,40 RON"],
  ["Fuel Station", "9.12.2026", "-210,00 RON"],
  ["Tea House", "8.12.2026", "-18,00 RON"],
  ["Flower Shop", "8.12.2026", "-75,00 RON"],
];

// The view of the City Transport row after the list gave it to Pharmacy Nova: only the merchant is new.
const List<String> mixed = ["Pharmacy Nova", "11.12.2026", "-3,00 RON"];

// A screen with the payments at `indexes`, in the order in which the service reads their views. A null is the
// mixed row, which was at the index after the one before it.
ScanSnapshot screen(int sequence, List<int?> indexes, {bool withIndexes = true}) {
  List<int> known = [];
  for (int? index in indexes) {
    known.add(index ?? (known.isEmpty ? 0 : known.last + 1));
  }
  return listScreen(
    sequence,
    [for (int? index in indexes) index == null ? mixed : payments[index]],
    indexes: withIndexes ? known : null,
    unsteady: {
      for (int i = 0; i < indexes.length; i++)
        if (indexes[i] == null) i,
    },
  );
}

ScanOutcome scan(List<ScanSnapshot> snapshots) {
  ScanSession session = ScanSession(context: testScanContext());
  snapshots.forEach(session.add);
  return session.outcome;
}

List<String> names(ScanOutcome outcome) => [for (ScanRow row in outcome.transactions) row.texts.join(" ")];

Matcher isPayments(List<int> indexes) => unorderedEquals([for (int i in indexes) payments[i].join(" ")]);

ScreenReading classify(ScanSnapshot snapshot) => ScanClassifier(context: testScanContext()).classify(snapshot);

void main() {
  for (bool withIndexes in [true, false]) {
    group(withIndexes ? "a list that gives indexes" : "a list without indexes", () {
      ScanSnapshot at(int sequence, List<int?> indexes) => screen(sequence, indexes, withIndexes: withIndexes);

      test("adds no payment for a row that mixes two, and has no gap when another snapshot shows it", () {
        ScanOutcome outcome = scan([
          at(1, [0, 1, 2, 3, 4, 5]),
          at(2, [0, 1, 2, null, 4, 5]),
          at(3, [4, 5, 6, 7, 8, 9]),
        ]);
        expect(names(outcome), isPayments([0, 1, 2, 3, 4, 5, 6, 7, 8, 9]));
        expect(outcome.rejected, isEmpty);
        expect(outcome.gaps, 0);
      });

      test("has a gap where only a mixed row was read", () {
        ScanOutcome outcome = scan([
          at(1, [0, 1, 2, null, 4, 5, 6, 7]),
        ]);
        expect(names(outcome), isPayments([0, 1, 2, 4, 5, 6, 7]));
        expect(outcome.gaps, 1);
        // The payment that is missing here may be stored, so no day counts as read in full.
        expect(outcome.readDays, isEmpty);
      });

      test("keeps a payment that one snapshot shows, after a fast scroll and next to a mixed row", () {
        ScanOutcome outcome = scan([
          at(1, [0, 1]),
          at(2, [3, 4, null]),
          at(3, [7, 8, 9]),
        ]);
        expect(names(outcome), isPayments([0, 1, 3, 4, 7, 8, 9]));
        expect(outcome.gaps, 2);
      });
    });
  }

  test("payments read while the list scrolls count once, whichever view shows them", () {
    // The list moves on after its first two rows were read. Their neighbours' views show what comes next.
    ScanOutcome moving = scan([
      screen(1, [0, 1, null, 8, 9, 4, 5, 6, 7]),
    ]);
    expect(names(moving), isPayments([0, 1, 4, 5, 6, 7, 8, 9]));
    expect(moving.gaps, greaterThan(0));

    ScanOutcome all = scan([
      screen(1, [0, 1, null, 8, 9, 4, 5, 6, 7]),
      screen(2, [4, 5, 6, 7, 8, 9]),
      screen(3, [0, 1, 2, 3, 4, 5]),
    ]);
    expect(names(all), isPayments([0, 1, 2, 3, 4, 5, 6, 7, 8, 9]));
    expect(all.gaps, 0);
  });

  test("a row that the edge cuts off between two others leaves a gap", () {
    ScanSnapshot still = screen(1, [0, 1, 2], withIndexes: false);
    ScanNode list = still.root.children.single;
    ScanOutcome outcome = scan([
      ScanSnapshot(
        sequence: 1,
        timeMs: still.timeMs,
        package: still.package,
        root: ScanNode(
          cls: list.cls,
          scrollable: true,
          bounds: list.bounds,
          children: [
            list.children[0],
            cutRow(payments[1], listTop: list.top),
            list.children[2],
            listRow(payments[3], top: 1200),
          ],
        ),
      ),
    ]);
    expect(names(outcome), isPayments([0, 2, 3]));
    expect(outcome.gaps, 1);
  });

  test("a heading dates only the rows that follow it in the list", () {
    ScreenReading reading = classify(
      listScreen(1, [
        ["12 decembrie"],
        ["Cafe Luna", "-9,50 RON"],
        ["Bakery", "-12,40 RON"],
        ["9 decembrie"],
        ["Pharmacy Nova", "-3,00 RON"],
        ["Fuel Station", "-210,00 RON"],
      ], indexes: [0, 1, 7, 8, 9, 10], unsteady: {
        4,
      }),
    );
    expect([for (ScanRow row in reading.transactions) row.date], [DateTime(2026, 12, 12), null, null]);
  });

  group("in a list that gives an index to its payments only", () {
    ScreenReading read(List<int?> indexes) => classify(
          listScreen(1, [
            ["12 decembrie"],
            ["Cafe Luna", "-9,50 RON"],
            ["Green Market", "-140,25 RON"],
            ["11 decembrie"],
            ["Book Corner", "-54,90 RON"],
            ["City Transport", "-3,00 RON"],
          ], indexes: indexes),
        );
    List<DateTime?> days(ScreenReading reading) => [for (ScanRow row in reading.transactions) row.date];
    DateTime first = DateTime(2026, 12, 12);
    DateTime second = DateTime(2026, 12, 11);

    test("the headings date the rows below them", () {
      expect(days(read([null, 0, 1, null, 2, 3])), [first, first, second, second]);
      // The app counts the headings, although it gives them no index.
      expect(days(read([null, 1, 2, null, 4, 5])), [first, first, second, second]);
    });

    test("a heading doesn't date a row from another part of the list", () {
      expect(days(read([null, 5, 6, null, 9, 10])), [first, first, null, null]);
      expect(days(read([null, 5, 6, null, 1, 2])), [first, first, null, null]);
    });
  });

  test("two rows in reverse, as a scrolling list shows them, are apart", () {
    ScreenReading reading = classify(
      listScreen(1, [payments[2], payments[1], payments[4], payments[3], payments[5]], indexes: [2, 1, 4, 3, 5]),
    );
    expect([for (ScanRow row in reading.rows) row.apart], [false, true, true, true, true]);
  });

  test("rows that share a line of a grid, and those of a list that is still, belong together", () {
    ScanSnapshot still = listScreen(1, [payments[0], [], payments[1], payments[2]], indexes: [4, 5, 6, 6]);
    expect([for (ScanRow row in classify(still).rows) row.apart], [false, false, false]);
  });

  test("a mixed balance is no balance, and a mixed row is no sample for a template", () {
    List<String> unread = ["Bakery", "9.12.2026", "12,40"];
    ScreenReading reading = classify(
      listScreen(1, [
        ["Balance", "2.145,30 RON"],
        payments[0],
        payments[1],
        unread,
        mixed,
      ], unsteady: {
        0,
        4,
      }),
    );
    expect(reading.verdict, ScanScreenVerdict.transactionList);
    expect(reading.balance, isNull);
    expect(pickScanSamples([reading]), [payments[0], payments[1], unread]);
  });

  test("a recording reads as the scan did, also with a changed row that had no text yet", () {
    ScanSnapshot scanned = listScreen(
      1,
      [payments[0], [], payments[2], mixed, payments[9]],
      indexes: [0, 1, 2, 3, 9],
      unsteady: {1, 3},
    );
    List<(bool, bool)> marks(ScreenReading r) => [for (ScanRow row in r.rows) (row.unsteady, row.apart)];
    List<(bool, bool)> expected = [(false, false), (false, true), (true, true), (false, true)];
    ScreenReading reading = classify(scanned);
    expect(marks(reading), expected);
    expect(marks(classify(ScanSnapshot.fromJson(scanned.toJson()))), expected);
    expect(marks(ScreenReading.fromJson(reading.toJson())!), expected);
  });
}
