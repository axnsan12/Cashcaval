import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/tappableTextEntry.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

void main() {
  group('nextRepeatDate', () {
    test('steps by the period and keeps the time of day', () {
      DateTime from = DateTime(2026, 12, 14, 10, 30);
      expect(nextRepeatDate(from, BudgetReoccurence.monthly, 1),
          DateTime(2027, 1, 14, 10, 30));
      expect(nextRepeatDate(from, BudgetReoccurence.weekly, 2),
          DateTime(2026, 12, 28, 10, 30));
      expect(nextRepeatDate(from, BudgetReoccurence.daily, 3),
          DateTime(2026, 12, 17, 10, 30));
      expect(nextRepeatDate(from, BudgetReoccurence.yearly, 1),
          DateTime(2027, 12, 14, 10, 30));
    });
  });

  group('isAfterRepeatEnd', () {
    test('keeps an occurrence on the end day', () {
      expect(
          isAfterRepeatEnd(DateTime(2027, 1, 14, 23, 0), DateTime(2027, 1, 14)),
          isFalse);
      expect(isAfterRepeatEnd(DateTime(2027, 1, 15), DateTime(2027, 1, 14)),
          isTrue);
    });
    test('nothing is after a missing end date', () {
      expect(isAfterRepeatEnd(DateTime(3000), null), isFalse);
    });
  });

  group('countTransactionOccurrences', () {
    int? count(DateTime start, DateTime? end,
            {BudgetReoccurence reoccurrence = BudgetReoccurence.monthly}) =>
        countTransactionOccurrences(
          type: TransactionSpecialType.subscription,
          reoccurrence: reoccurrence,
          periodLength: 1,
          dateCreated: start,
          endDate: end,
        );

    test('counts the occurrence on the end day', () {
      expect(count(DateTime(2026, 12, 14, 10), DateTime(2027, 1, 14)), 2);
    });
    test('gives 0 for an end before the start', () {
      expect(count(DateTime(2026, 12, 14), DateTime(2026, 12, 1)), 0);
    });
    test('gives null without an end date or for a custom recurrence', () {
      expect(count(DateTime(2026, 12, 14), null), isNull);
      expect(
          count(DateTime(2026, 12, 14), DateTime(2027, 1, 1),
              reoccurrence: BudgetReoccurence.custom),
          isNull);
    });
    test('gives null above 999 occurrences', () {
      expect(
          count(DateTime(2026, 1, 1), DateTime(2030, 1, 1),
              reoccurrence: BudgetReoccurence.daily),
          isNull);
    });
  });

  group('repeatEndForCount', () {
    test('counts the transaction itself as the first occurrence', () {
      DateTime start = DateTime(2026, 12, 14, 6, 33);
      expect(
        repeatEndForCount(
            dateCreated: start,
            reoccurrence: BudgetReoccurence.monthly,
            periodLength: 1,
            count: 5),
        DateTime(2027, 4, 14),
      );
      expect(
        repeatEndForCount(
            dateCreated: start,
            reoccurrence: BudgetReoccurence.monthly,
            periodLength: 1,
            count: 1),
        DateTime(2026, 12, 14),
      );
    });
    test('round-trips with the occurrence count', () {
      DateTime start = DateTime(2026, 12, 14, 18);
      for (int n in [1, 2, 7, 30]) {
        DateTime? end = repeatEndForCount(
            dateCreated: start,
            reoccurrence: BudgetReoccurence.weekly,
            periodLength: 2,
            count: n);
        expect(
          countTransactionOccurrences(
              type: TransactionSpecialType.repetitive,
              reoccurrence: BudgetReoccurence.weekly,
              periodLength: 2,
              dateCreated: start,
              endDate: end),
          n,
        );
      }
    });
    test('gives null for a count below 1', () {
      expect(
          repeatEndForCount(
              dateCreated: DateTime(2026),
              reoccurrence: BudgetReoccurence.monthly,
              periodLength: 1,
              count: 0),
          isNull);
    });
  });

  testWidgets('a dimmed entry draws its value in the placeholder colour',
      (tester) async {
    await loadTestSettings();
    await tester.pumpWidget(cashcavalTestApp(Column(children: [
      TappableTextEntry(
          title: '×5', placeholder: '×?', onTap: () {}, dimmed: true),
      TappableTextEntry(title: '×6', placeholder: '×?', onTap: () {}),
    ])));
    BuildContext context = tester.element(find.text('×5'));
    TextFont dimmed = tester.widget<TextFont>(
        find.ancestor(of: find.text('×5'), matching: find.byType(TextFont)));
    TextFont normal = tester.widget<TextFont>(
        find.ancestor(of: find.text('×6'), matching: find.byType(TextFont)));
    expect(dimmed.textColor, getColor(context, 'textInactive'));
    expect(normal.textColor, isNot(getColor(context, 'textInactive')));
  });

  group('repeatsLeftDescription', () {
    test('an open series adds nothing', () {
      expect(
          repeatsLeftDescription(
              numberRepeats: null, endDate: null, income: false),
          "");
    });

    test('the last payment of a series says so', () {
      String last = repeatsLeftDescription(
          numberRepeats: 1, endDate: DateTime(2026, 12, 8), income: false);
      expect(last.contains("final-payment"), isTrue);
      String deposit = repeatsLeftDescription(
          numberRepeats: 1, endDate: DateTime(2026, 12, 8), income: true);
      expect(deposit.contains("final-deposit"), isTrue);
      String notLast = repeatsLeftDescription(
          numberRepeats: 3, endDate: DateTime(2027, 2, 8), income: false);
      expect(notLast.contains("final-payment"), isFalse);
      expect(notLast.contains("3"), isTrue);
    });
  });
}
