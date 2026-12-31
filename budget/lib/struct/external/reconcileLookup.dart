import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/settlement.dart' show namedOriginal;
import 'package:drift/drift.dart';

// The rows that a model can ask for while it looks for what belongs together (docs/features/external-accounts.md
// §7.8, "Asking for more rows"). Every row has a short ID, and only the ID, the date, the amount, the text and
// the links leave the device. The keys of the database stay here.

// How far back a row can be fetched: a refund can come months after its purchase.
const Duration reconcileLookback = Duration(days: 365);

// The most rows that one answer holds. A receipt counts once, however many items it has.
const int reconcileLookupLimit = 100;

enum LookupSource {
  // The external transactions of every linked account.
  bank("bank"),
  // Cashcaval's entries of those accounts, with the items of their receipts.
  app("app"),
  // Unlinked transactions of the accounts that no bank reports, in the same currencies.
  otherAccounts("other_accounts");

  const LookupSource(this.wireName);
  // The name in the function's arguments.
  final String wireName;

  static LookupSource? ofWireName(Object? name) {
    for (LookupSource source in values) {
      if (source.wireName == name) return source;
    }
    return null;
  }
}

class LookupRow {
  LookupRow({
    required this.id,
    required this.source,
    required this.key,
    required this.date,
    required this.amount,
    required this.text,
    this.account = "",
    this.accountPk,
    this.currency = "",
    this.route,
    this.itemOf,
    this.foreign = false,
  });

  // "b12" for a bank row, "a7" for an entry, "i3" for an item of a receipt, "o2" for a transaction of another
  // account. The numbers follow the dates.
  final String id;
  final LookupSource source;
  // The external transaction's key, the stored entry ref, or for an item the key of its transaction.
  final String key;
  final DateTime date;
  final double amount;
  final String text;
  // The name of its account in Cashcaval.
  final String account;
  // The external account that it belongs to. Null for a transaction of an account that no bank reports.
  final String? accountPk;
  // The account's ISO code, such as "ron".
  final String currency;
  // For a side of a transfer, where the money went: "Savings → Cash".
  final String? route;
  // The receipt that an item belongs to.
  final LookupRow? itemOf;
  // Whether the payment was in another currency than the account's.
  final bool foreign;
  // The IDs of the rows on the other side that it is linked to.
  final List<String> linkedTo = [];
  // The items of a receipt.
  final List<LookupRow> items = [];

  bool get isItem => itemOf != null;

  static final RegExp _notLetters = RegExp(r"[^\p{L}]", unicode: true);

  // The name in the text, such as the shop's, by its letters alone. The bank's note after the name isn't part of it.
  late final String name = text.split(" · ").first.replaceAll(_notLetters, "").toLowerCase();
}

// Whether a row is a receipt, also one with a single item.
bool isReceipt(LookupRow row) =>
    row.source == LookupSource.app && !row.isItem && entryRefOfKey(row.key).compositePk != null;

// What a request for rows asks for. Amounts are compared without their sign.
class LookupFilter {
  const LookupFilter(
      {required this.source, this.account, this.from, this.to, this.minAmount, this.maxAmount, this.text});

  final LookupSource source;
  // A part of the account's name, as the model sees it.
  final String? account;
  final DateTime? from;
  final DateTime? to;
  final double? minAmount;
  final double? maxAmount;
  final String? text;

  // Reads the arguments of a function call. Returns null when they name no source.
  static LookupFilter? fromArguments(Map<String, Object?> arguments) {
    LookupSource? source = LookupSource.ofWireName(arguments["source"]);
    if (source == null) return null;
    double? amount(String name) => arguments[name] is num ? (arguments[name] as num).toDouble().abs() : null;
    DateTime? day(String name) => arguments[name] is String ? DateTime.tryParse(arguments[name] as String) : null;
    double? low = amount("min_amount");
    double? high = amount("max_amount");
    // The smallest amount of two expenses is the larger number without its sign.
    if (low != null && high != null && low > high) (low, high) = (high, low);
    String? words(String name) => switch (arguments[name]) {
          String text when text.trim().isNotEmpty => text.trim(),
          _ => null,
        };
    return LookupFilter(
      source: source,
      from: day("from_date"),
      to: day("to_date"),
      minAmount: low,
      maxAmount: high,
      account: words("account"),
      text: words("text"),
    );
  }
}

// The rows that fit a filter, oldest first, and how many there are in all.
typedef LookupAnswer = ({List<LookupRow> rows, int count});

class ReconcileRows {
  ReconcileRows({required this.from, required this.unit, required this.banks, required this.entries, required this.others});

  // The first day that rows are known for.
  final DateTime from;
  // Half a minor unit of the account's currency.
  final double unit;
  final List<LookupRow> banks;
  final List<LookupRow> entries;
  final List<LookupRow> others;

  late final Map<String, LookupRow> byId = {
    for (LookupRow row in [...banks, ...entries, ...others]) ...{
      row.id: row,
      for (LookupRow item in row.items) item.id: item,
    },
  };

  // The IDs of the bank rows, the entries and the transactions of other accounts, by key.
  late final Map<String, String> idOf = {
    for (LookupRow row in [...banks, ...entries, ...others]) row.key: row.id,
  };

  List<LookupRow> of(LookupSource source) => switch (source) {
        LookupSource.bank => banks,
        LookupSource.app => entries,
        LookupSource.otherAccounts => others,
      };

  // Returns the rows that fit `filter`. A receipt also fits by the amount or the text of one of its items.
  // `textOf` and `accountOf` return a row's text and account as the model sees them, so that a search for "Person 2"
  // finds that person.
  LookupAnswer find(
    LookupFilter filter, {
    required String Function(LookupRow row) textOf,
    String Function(LookupRow row)? accountOf,
  }) {
    String? wanted = filter.text?.toLowerCase();
    String? account = filter.account?.toLowerCase();
    bool inAccount(LookupRow row) =>
        account == null || (accountOf?.call(row) ?? row.account).toLowerCase().contains(account);
    bool inPeriod(LookupRow row) {
      DateTime day = DateTime(row.date.year, row.date.month, row.date.day);
      return (filter.from == null || !day.isBefore(filter.from!)) && (filter.to == null || !day.isAfter(filter.to!));
    }

    bool fits(LookupRow row) =>
        (filter.minAmount == null || row.amount.abs() >= filter.minAmount! - unit) &&
        (filter.maxAmount == null || row.amount.abs() <= filter.maxAmount! + unit) &&
        (wanted == null || textOf(row).toLowerCase().contains(wanted));
    List<LookupRow> found = [
      for (LookupRow row in of(filter.source))
        if (inPeriod(row) && inAccount(row) && (fits(row) || row.items.any(fits))) row,
    ];
    return (rows: found.take(reconcileLookupLimit).toList(), count: found.length);
  }
}

// Reads the rows of the external accounts that `accounts` checks, since `lookback` before now: the bank rows that
// count, Cashcaval's paid entries with the items of its receipts, and the unlinked transactions of the accounts that no
// bank reports, in the same currencies.
Future<ReconcileRows> loadReconcileRows(
  FinanceDatabase db,
  List<BalanceCheckData> accounts, {
  Duration lookback = reconcileLookback,
}) async {
  DateTime now = accounts.isEmpty ? DateTime.now() : accounts.first.now;
  DateTime from = DateTime(now.year, now.month, now.day).subtract(lookback);
  bool known(DateTime date) => !date.isBefore(from) && !date.isAfter(now);
  Map<String, String> names = {
    for (TransactionWallet w in await db.select(db.wallets).get()) w.walletPk: w.name,
  };
  Map<String, String> routes = await _routes(db, names);

  List<_Unnumbered> external = [];
  List<_Unnumbered> own = [];
  for (BalanceCheckData data in accounts) {
    ExternalAccount account = data.account;
    String name = names[account.walletFk] ?? account.storedName;
    for (ExternalTransaction x in data.linkState.transactions.values) {
      if (x.amount == null || x.status == ExternalRowStatus.voided || !known(x.eventDate)) continue;
      external.add((
        x.externalTransactionPk,
        x.eventDate,
        (id) => LookupRow(
              id: id,
              source: LookupSource.bank,
              key: x.externalTransactionPk,
              date: x.eventDate,
              amount: x.amount!,
              text: reconcileBankText(x),
              account: name,
              accountPk: account.externalAccountPk,
              currency: account.currency.toLowerCase(),
              foreign: namedOriginal(x, account.currency) != null,
            ),
      ));
    }
    Map<String, List<CashcavalRowInput>> byEntry = {};
    for (CashcavalRowInput k in data.input.cashcaval) {
      if (k.paid && !k.correction && known(k.date)) (byEntry[k.entryKey] ??= []).add(k);
    }
    for (MapEntry<String, List<CashcavalRowInput>> e in byEntry.entries) {
      DateTime date = e.value.map((k) => k.date).reduce((a, b) => a.isAfter(b) ? a : b);
      own.add((
        e.key,
        date,
        (id) => LookupRow(
              id: id,
              source: LookupSource.app,
              key: e.key,
              date: date,
              amount: e.value.fold(0.0, (sum, k) => sum + k.amount),
              text: data.entryNames[e.key] ?? "",
              account: name,
              accountPk: account.externalAccountPk,
              currency: account.currency.toLowerCase(),
              route: routes[entryRefOfKey(e.key).transactionPk],
            ),
      ));
    }
  }
  List<LookupRow> banks = _numbered("b", external);
  List<LookupRow> entries = _numbered("a", own);
  await _addItems(db, {for (BalanceCheckData data in accounts) data.account.walletFk}, entries);

  Map<String, LookupRow> entryByKey = {for (LookupRow row in entries) row.key: row};
  Map<String, String> links = {
    for (BalanceCheckData data in accounts)
      for (MapEntry<String, EffectiveLink> e in data.linkState.links.entries) e.key: e.value.key,
  };
  for (LookupRow bank in banks) {
    LookupRow? entry = entryByKey[links[bank.key]];
    if (entry == null) continue;
    bank.linkedTo.add(entry.id);
    entry.linkedTo.add(bank.id);
  }

  int decimals = accounts.fold(0, (most, data) => max(most, data.input.decimals));
  return ReconcileRows(
    from: from,
    unit: 0.5 / pow(10, decimals),
    banks: banks,
    entries: entries,
    others: await _otherAccounts(db, accounts, known, names, routes),
  );
}

// A row before it has an ID: its key, its date, and what builds it.
typedef _Unnumbered = (String key, DateTime date, LookupRow Function(String id) build);

// Numbers the rows by date, so that their IDs say which came first.
List<LookupRow> _numbered(String prefix, List<_Unnumbered> rows) {
  rows.sort((a, b) {
    int byDate = a.$2.compareTo(b.$2);
    return byDate != 0 ? byDate : a.$1.compareTo(b.$1);
  });
  return [for (var (int i, _Unnumbered row) in rows.indexed) row.$3("$prefix${i + 1}")];
}

// Returns where the money of each transfer went, by the key of either side: "Savings → Cash".
Future<Map<String, String>> _routes(FinanceDatabase db, Map<String, String> names) async {
  Map<String, String> routes = {};
  for (QueryRow row in await db.customSelect(
    "SELECT a.transaction_pk AS a_pk, a.wallet_fk AS a_wallet, a.amount AS a_amount, "
    "b.transaction_pk AS b_pk, b.wallet_fk AS b_wallet "
    "FROM transactions a JOIN transactions b ON b.transaction_pk = a.paired_transaction_fk",
  ).get()) {
    String first = names[row.data["a_wallet"]] ?? "";
    String second = names[row.data["b_wallet"]] ?? "";
    String route = (row.data["a_amount"] as num) < 0 ? "$first → $second" : "$second → $first";
    routes[row.data["a_pk"] as String] = route;
    routes[row.data["b_pk"] as String] = route;
  }
  return routes;
}

// Gives the receipts among `entries` their items. A receipt with one line has none to tell apart.
Future<void> _addItems(FinanceDatabase db, Set<String> walletPks, List<LookupRow> entries) async {
  Map<String, LookupRow> receipts = {
    for (LookupRow row in entries)
      if (entryRefOfKey(row.key).compositePk case String pk) pk: row,
  };
  if (receipts.isEmpty) return;
  // Reads the items through their accounts, because a list of every receipt can hold more keys than a query takes.
  Map<String, List<(String, String, double)>> items = {};
  for (QueryRow item in await db.customSelect(
    "SELECT transaction_pk, composite_fk, name, amount FROM transactions "
    "WHERE wallet_fk IN (${List.filled(walletPks.length, "?").join(", ")}) AND composite_fk IS NOT NULL "
    "ORDER BY composite_fk, composite_order, transaction_pk",
    variables: [for (String pk in walletPks) Variable(pk)],
  ).get()) {
    String receipt = item.data["composite_fk"] as String;
    if (!receipts.containsKey(receipt)) continue;
    (items[receipt] ??= []).add((
      item.data["transaction_pk"] as String,
      item.data["name"] as String,
      (item.data["amount"] as num).toDouble(),
    ));
  }
  int number = 0;
  for (LookupRow receipt in entries) {
    List<(String, String, double)>? own = items[entryRefOfKey(receipt.key).compositePk];
    if (own == null || own.length < 2) continue;
    for (var (String pk, String name, double amount) in own) {
      receipt.items.add(LookupRow(
        id: "i${++number}",
        source: LookupSource.app,
        key: pk,
        date: receipt.date,
        amount: amount,
        text: name,
        account: receipt.account,
        accountPk: receipt.accountPk,
        currency: receipt.currency,
        itemOf: receipt,
      ));
    }
  }
}

Future<List<LookupRow>> _otherAccounts(
  FinanceDatabase db,
  List<BalanceCheckData> accounts,
  bool Function(DateTime date) known,
  Map<String, String> names,
  Map<String, String> routes,
) async {
  Set<String> linked = await linkedEntryKeys(db);
  Set<String> reported = {for (BalanceCheckData data in accounts) data.account.walletFk};
  Map<String, String> currencies = {
    for (String currency in {for (BalanceCheckData data in accounts) data.account.currency.toLowerCase()})
      for (String wallet in await walletsInCurrency(db, currency))
        if (!reported.contains(wallet)) wallet: currency,
  };
  if (currencies.isEmpty) return [];
  List<_Unnumbered> found = [];
  for (QueryRow row in await db.customSelect(
    "SELECT transaction_pk, name, amount, date_created, wallet_fk FROM transactions "
    "WHERE paid = 1 AND composite_fk IS NULL",
  ).get()) {
    String wallet = row.data["wallet_fk"] as String;
    String pk = row.data["transaction_pk"] as String;
    String key = entryKey(CashcavalEntryRef(transactionPk: pk));
    if (!currencies.containsKey(wallet) || linked.contains(key)) continue;
    DateTime date = row.read<DateTime>("date_created");
    if (!known(date)) continue;
    found.add((
      key,
      date,
      (id) => LookupRow(
            id: id,
            source: LookupSource.otherAccounts,
            key: key,
            date: date,
            amount: (row.data["amount"] as num).toDouble(),
            text: row.data["name"] as String,
            account: names[wallet] ?? "",
            currency: currencies[wallet]!,
            route: routes[pk],
          ),
    ));
  }
  return _numbered("o", found);
}
