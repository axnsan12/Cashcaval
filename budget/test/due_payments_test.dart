import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/duePayments.dart';
import 'package:flutter_test/flutter_test.dart';

// Which days a scheduled payment can be paid on (docs/features/external-accounts.md §5.6). Data is invented.
void main() {
  Transaction due(DateTime date, BudgetReoccurence? every, {int length = 1, int? repeatDay}) => Transaction(
        transactionPk: "bill",
        name: "Voltix",
        amount: -120,
        note: "",
        categoryFk: "food",
        walletFk: "card",
        dateCreated: date,
        income: false,
        paid: false,
        skipPaid: false,
        type: every == null ? TransactionSpecialType.upcoming : TransactionSpecialType.repetitive,
        reoccurrence: every,
        periodLength: every == null ? null : length,
        repeatDay: repeatDay,
      );
  bool pays(Transaction t, DateTime day) => canPayOn(t, day, days: 30);
  bool near(Transaction t, DateTime day) => isNearDue(t, day, days: 30);

  test("a payment can be early by a period, and late by any time", () {
    Transaction monthly = due(DateTime(2027, 1, 29, 12), BudgetReoccurence.monthly);
    expect(occurrenceBefore(monthly), DateTime(2026, 12, 29, 12));
    expect(pays(monthly, DateTime(2026, 12, 29)), isTrue);
    expect(pays(monthly, DateTime(2026, 12, 28)), isFalse);
    expect(pays(monthly, DateTime(2027, 9, 3)), isTrue);
    Transaction yearly = due(DateTime(2027, 3, 1), BudgetReoccurence.yearly);
    expect(pays(yearly, DateTime(2026, 3, 1)), isTrue);
    expect(pays(yearly, DateTime(2026, 2, 28)), isFalse);
    Transaction quarterly = due(DateTime(2027, 3, 1), BudgetReoccurence.monthly, length: 3);
    expect(pays(quarterly, DateTime(2026, 12, 1)), isTrue);
    expect(pays(quarterly, DateTime(2026, 11, 30)), isFalse);
  });

  test("a payment can always be early by the days of the list", () {
    Transaction weekly = due(DateTime(2027, 1, 28), BudgetReoccurence.weekly);
    expect(pays(weekly, DateTime(2026, 12, 29)), isTrue);
    expect(pays(weekly, DateTime(2026, 12, 28)), isFalse);
  });

  test("one that doesn't repeat can be paid on any day", () {
    Transaction once = due(DateTime(2027, 8, 1), null);
    expect(occurrenceBefore(once), isNull);
    expect(pays(once, DateTime(2026, 12, 29)), isTrue);
    expect(near(once, DateTime(2026, 12, 29)), isFalse);
    expect(near(once, DateTime(2027, 7, 5)), isTrue);
  });

  test("the occurrence before is on the repeat day of a longer month", () {
    Transaction last = due(DateTime(2027, 2, 28), BudgetReoccurence.monthly, repeatDay: 31);
    expect(occurrenceBefore(last), DateTime(2027, 1, 31));
  });

  test("a payment is near the occurrence that it is closest to", () {
    Transaction monthly = due(DateTime(2027, 1, 28), BudgetReoccurence.monthly);
    expect(near(monthly, DateTime(2026, 12, 29)), isFalse);
    expect(near(monthly, DateTime(2027, 1, 12)), isFalse);
    expect(near(monthly, DateTime(2027, 1, 13)), isTrue);
    expect(near(monthly, DateTime(2027, 2, 27)), isTrue);
    expect(near(monthly, DateTime(2027, 2, 28)), isFalse);
  });
}
