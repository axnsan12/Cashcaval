import 'package:budget/database/tables.dart';

// When the balance of a shadow account is due to be checked (docs/features/balance-checks.md §5.4). Everything that says
// so reads it from here: the banner, the clocks, the Balance Checks page and the notifications.

// Every how many days a check is due until the user picks something else.
const int defaultCheckDays = 14;

// What the user can pick, in days. 0 turns the checks off. A month and three months have a fixed length, so that a check
// never moves because a month is short.
const List<int> checkDayChoices = [0, 1, 7, 14, 30, 90];

int checkDaysOf(ExternalAccount account) => account.checkEveryDays ?? defaultCheckDays;

DateTime dayOf(DateTime time) => DateTime(time.year, time.month, time.day);

class BalanceDue {
  const BalanceDue({
    required this.account,
    required this.name,
    required this.lastBalance,
    this.archived = false,
  });

  final ExternalAccount account;
  // The name of its Cashcaval account, which it shares.
  final String name;
  // The time of the last balance of the bank's. Null without one.
  final DateTime? lastBalance;
  // Whether its Cashcaval account is archived.
  final bool archived;

  String get accountPk => account.externalAccountPk;

  // The day from whose start on the check is due. The time counts from the last balance, and without one the check is due
  // from the day the account was added. Null when the checks are off, or the Cashcaval account is archived.
  DateTime? get due => dueWith(checkDaysOf(account));

  // The same for another choice of the user's.
  DateTime? dueWith(int days) {
    if (days <= 0 || archived) return null;
    DateTime? last = lastBalance;
    if (last == null) return dayOf(account.dateCreated);
    return DateTime(last.year, last.month, last.day + days);
  }

  bool isDue(DateTime now) => due?.isAfter(now) == false;
}

// Returns `items` by the day that `dueOf` gives, the longest due first, and then by the next check. Those without one come
// last. Equal ones keep their order.
List<T> inDueOrder<T>(List<T> items, DateTime? Function(T item) dueOf) {
  List<(int, DateTime?, T)> ranked = [for (var (int i, T item) in items.indexed) (i, dueOf(item), item)];
  ranked.sort((a, b) {
    var (DateTime? first, DateTime? second) = (a.$2, b.$2);
    if (first == second) return a.$1.compareTo(b.$1);
    if (first == null || second == null) return first == null ? 1 : -1;
    return first.compareTo(second);
  });
  return [for (var (_, _, T item) in ranked) item];
}

// The last result of each database, for the first frame of a screen.
final Expando<List<BalanceDue>> _last = Expando();

List<BalanceDue>? lastBalanceDues(FinanceDatabase db) => _last[db];

// Emits every account in the custom order, and again after a change of its balances or settings.
Stream<List<BalanceDue>> watchBalanceDues(FinanceDatabase db) =>
    db.externalAccountsDao.watchLastBalances().map((rows) => _last[db] = _duesOf(rows));

Future<List<BalanceDue>> loadBalanceDues(FinanceDatabase db) async =>
    _duesOf(await db.externalAccountsDao.getLastBalances());

List<BalanceDue> _duesOf(List<AccountLastBalance> rows) => [
      for (AccountLastBalance row in rows)
        BalanceDue(account: row.account, name: row.name, lastBalance: row.lastBalance, archived: row.archived),
    ];
