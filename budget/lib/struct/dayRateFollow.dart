import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef, entryRefOf;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/external/links.dart' show entryKey, isPendingEntry;
import 'package:budget/struct/external/settlement.dart';
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart';

// Brings amounts at the rate of their day to that rate once it is known (docs/features/transaction-currency.md §5.7). A
// payment that is added for a later day, or paid before the rates of the day arrived, is worked out at the rate of an
// earlier day until then. Runs after each check of the exchange rates.

// A paid amount doesn't change anymore once its day is this many days ago.
const int paidFollowsDays = 31;

// SharedPreferences key, outside the settings, of what this device did here.
const String dayRateFollowPreference = "dayRateFollow";

// What this device did. It stays on the device, because each one has its own rates.
class DayRateMemory {
  DayRateMemory(this.since, this.entries);

  // The day of the first run. What was paid before it stays as it is, such as after an update of the app or a restored
  // backup.
  final String since;

  // What is known about an entry, by its key: its day alone while another rate stands in for the one of that day, and
  // its day with the rate that it followed after that. An entry follows a rate once. Two devices that know different
  // rates for today would otherwise undo each other's change with each sync.
  final Map<String, String> entries;

  static DayRateMemory load(DateTime now) {
    try {
      Map<String, dynamic> stored = json.decode(sharedPreferences.getString(dayRateFollowPreference)!);
      return DayRateMemory(stored["since"] as String, Map<String, String>.from(stored["entries"]));
    } catch (e) {
      return DayRateMemory(dayOf(now), {});
    }
  }

  Future<void> save() async {
    String text = json.encode({"since": since, "entries": entries});
    if (text == sharedPreferences.getString(dayRateFollowPreference)) return;
    await sharedPreferences.setString(dayRateFollowPreference, text);
  }
}

// Gives the entries at the rate of their day that rate, when they have another one and the day is today or earlier:
// - one that waits to be paid always follows;
// - a paid one follows only when another rate stood in for its own. It has the rate of an earlier day then, or this
//   device saw it while the rate of its day wasn't known.
// `loadRates` runs only when there is an entry to look at. The rows keep their modification time. Returns how many
// entries changed.
Future<int> followDayRates(
  FinanceDatabase db, {
  required Future<DatedRates> Function() loadRates,
  DateTime? now,
}) async {
  DateTime time = now ?? DateTime.now();
  DayRateMemory memory = DayRateMemory.load(time);
  DateTime tomorrow = DateTime(time.year, time.month, time.day + 1);
  DateTime paidFrom = DateTime(time.year, time.month, time.day - paidFollowsDays);
  DateTime since = DateTime.parse(memory.since);
  if (since.isAfter(paidFrom)) paidFrom = since;
  List<Transaction> rows = await (db.select(db.transactions)
        ..where((t) =>
            t.originalAmount.isNotNull() &
            t.amountSource.equalsValue(AccountAmountSource.dayRate) &
            ((t.paid.equals(false) & t.dateCreated.isSmallerThanValue(tomorrow)) |
                (t.paid.equals(true) & t.dateCreated.isBiggerOrEqualValue(paidFrom)))))
      .get();
  Map<CashcavalEntryRef, Transaction> entries = {
    for (Transaction t in rows)
      if (t.paid || isPendingEntry(t)) entryRefOf(t): t,
  };
  Set<String> keys = {for (CashcavalEntryRef ref in entries.keys) entryKey(ref)};
  memory.entries.removeWhere((key, _) => !keys.contains(key));
  int changed = 0;
  if (entries.isNotEmpty) {
    DatedRates rates = await loadRates();
    for (MapEntry<CashcavalEntryRef, Transaction> entry in entries.entries) {
      if (await _follow(db, entry.key, rates, memory, paid: entry.value.paid, today: dayOf(time))) changed++;
    }
  }
  await memory.save();
  return changed;
}

Future<bool> _follow(
  FinanceDatabase db,
  CashcavalEntryRef ref,
  DatedRates rates,
  DayRateMemory memory, {
  required bool paid,
  required String today,
}) =>
    db.transaction(() async {
      ForeignPayment? entry = await foreignPaymentOf(db, ref);
      if (entry == null || entry.currency.source != AccountAmountSource.dayRate) return false;
      String original = entry.currency.originalCurrency, account = entry.accountCurrency;
      String key = entryKey(ref), day = dayOf(entry.date);
      if (rates.isApproximate(day, original, account)) {
        memory.entries[key] = day;
        return false;
      }
      if (day.compareTo(today) > 0) return false;
      double? rate = accountRateOn(entry.date, currency: original, accountCurrency: account, rates: rates);
      if (rate == null) return false;
      String? known = memory.entries[key];
      String followed = "$day $rate";
      memory.entries[key] = followed;
      if (known == followed || sameRate(rate, entry.currency.rate)) return false;
      // Looks through the rates of earlier days last, because there can be years of them.
      bool stoodIn() =>
          entry.currency.needsRate ||
          known == day ||
          rates.isRateOfEarlierDay(entry.currency.rate, day, original, account);
      if (paid && !stoodIn()) return false;
      await setForeignPayment(db, ref, entry.currency.atDayRate(rate));
      return true;
    });
