import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/reconcile.dart' show dayNumber;
import 'package:drift/drift.dart';

// The balances that notifications print (docs/features/external-accounts.md §7.1.4): one per source and day, the last that
// the bank printed on it.

// How far apart the bank's app can post two payments in the wrong order.
const Duration _outOfOrder = Duration(minutes: 10);
// How long a notification that is posted again, such as after a restart of the phone, still repeats the first one.
const Duration _repeats = Duration(days: 30);

// A payment of a notification that printed the balance after it.
class NotifiedBalance {
  const NotifiedBalance({required this.ref, required this.time, required this.balance, this.amount});
  // The reference of its row, "n:<hash of the text>@<time>".
  final String ref;
  final DateTime time;
  // In the account's currency. The amount is null when the notification has it in another one only.
  final double balance;
  final double? amount;

  String get text => ref.split("@").first;
}

// Returns the balance that the last payment of a day left, or null when `payments` has none on it. The balance holds
// every payment that was posted up to its time.
//
// Two payments in a row can come in the wrong order, or in the same second. The balances then tell the order: a payment
// whose balance is that of another one with its own amount added comes after that one. A text that repeats an earlier one
// counts for none, because it prints a balance that is no longer true.
({double amount, DateTime time})? lastNotifiedBalance(List<NotifiedBalance> payments, DateTime day) {
  int minor(double amount) => (amount * 10000).round();
  List<NotifiedBalance> sorted = [...payments]..sort((a, b) => a.time.compareTo(b.time));
  Map<String, DateTime> firsts = {};
  List<NotifiedBalance> ofDay = [];
  for (NotifiedBalance p in sorted) {
    DateTime? first = firsts[p.text];
    if (first != null && p.time.difference(first) <= _repeats) continue;
    firsts[p.text] = p.time;
    if (dayNumber(p.time) == dayNumber(day)) ofDay.add(p);
  }
  if (ofDay.isEmpty) return null;
  DateTime newest = ofDay.last.time;
  List<NotifiedBalance> latest = [for (NotifiedBalance p in ofDay) if (newest.difference(p.time) <= _outOfOrder) p];
  bool follows(NotifiedBalance p, NotifiedBalance before) =>
      p.amount != null && minor(p.balance) == minor(before.balance) + minor(p.amount!);
  bool isFollowed(NotifiedBalance p) => latest.any((q) => !identical(p, q) && follows(q, p) && !follows(p, q));
  NotifiedBalance last = latest.reversed.firstWhere((p) => !isFollowed(p), orElse: () => latest.last);
  return (amount: last.balance, time: newest);
}

// Saves the balance of each day in `days` on which a notification of the source printed one. A balance that is stored
// already isn't written again, so it doesn't sync again.
Future<void> saveNotificationBalances(FinanceDatabase db, ExternalSource source, Iterable<DateTime> days) async {
  Map<int, DateTime> byDay = {for (DateTime d in days) dayNumber(d): DateTime(d.year, d.month, d.day)};
  if (byDay.isEmpty) return;
  List<DateTime> ordered = byDay.values.toList()..sort();
  DateTime from = ordered.first.subtract(_repeats);
  DateTime to = DateTime(ordered.last.year, ordered.last.month, ordered.last.day + 1);
  List<NotifiedBalance> payments = [
    for (ExternalSourceRow row in await (db.select(db.externalSourceRows)
          ..where((r) =>
              r.externalSourceFk.equals(source.externalSourcePk) &
              r.balanceAfter.isNotNull() &
              r.eventDate.isBiggerOrEqualValue(from) &
              r.eventDate.isSmallerThanValue(to)))
        .get())
      NotifiedBalance(ref: row.sourceRef, time: _postTime(row), balance: row.balanceAfter!, amount: row.amount),
  ];
  for (DateTime day in ordered) {
    var last = lastNotifiedBalance(payments, day);
    if (last == null) continue;
    await db.externalAccountsDao.saveSourceBalance(
      accountPk: source.externalAccountFk,
      sourcePk: source.externalSourcePk,
      type: ExternalBalanceType.notification,
      amount: last.amount,
      // The database keeps whole seconds, and the payments of the balance have to be up to its time.
      referenceDate: DateTime.fromMillisecondsSinceEpoch(last.time.millisecondsSinceEpoch ~/ 1000 * 1000),
      unlessSame: true,
    );
  }
}

// Returns when the notification of a row was posted, to the millisecond.
DateTime _postTime(ExternalSourceRow row) {
  try {
    Object? payload = jsonDecode(row.rawPayload ?? "");
    if (payload case {"notification": {"postTime": int ms}}) {
      DateTime time = DateTime.fromMillisecondsSinceEpoch(ms);
      // The row has the time that counts.
      if (time.difference(row.eventDate).inSeconds.abs() <= 1) return time;
    }
  } on FormatException {
    // The time of the row does.
  }
  return row.eventDate;
}
