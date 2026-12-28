import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/merge.dart' show dayGap;
import 'package:budget/struct/repeatDay.dart' show repeatsOnSchedule;
import 'package:budget/struct/upcomingTransactionsFunctions.dart' show nextRepeatDate;

// Which days a pending entry (links.dart) can be paid on (docs/features/external-accounts.md §5.6). "Link to Existing"
// and "Link Bank Rows" offer an entry and a bank row to each other by it. A series has one pending occurrence, and
// paying or skipping it adds the next one, so an occurrence can be due a whole period after the payment.

// Returns the day of the occurrence before `due`, or null when it doesn't repeat.
DateTime? occurrenceBefore(Transaction due) => repeatsOnSchedule(due.type)
    ? nextRepeatDate(due.dateCreated, due.reoccurrence, -(due.periodLength ?? 0), repeatDay: due.repeatDay)
    : null;

// Whether a payment on `day` can be the one of `due`. It can be late by any time, because nothing marks an overdue entry
// paid but the user. It can be early by up to `days`, or by a period when that is longer: before that, it pays an earlier
// occurrence. An entry that doesn't repeat has no other occurrence, so its payment can be early by any time.
bool canPayOn(Transaction due, DateTime day, {required int days}) {
  if (dayGap(day, due.dateCreated) <= days) return true;
  DateTime? before = occurrenceBefore(due);
  return before == null || dayGap(before, day) >= 0;
}

// Whether a payment on `day` is within `days` of the due date, and at least as close to it as to the occurrence before.
bool isNearDue(Transaction due, DateTime day, {required int days}) {
  int gap = dayGap(day, due.dateCreated);
  if (gap.abs() > days) return false;
  DateTime? before = occurrenceBefore(due);
  return before == null || gap <= dayGap(before, day);
}
