import 'dart:async';
import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/settingsTables.dart';
import 'package:drift/drift.dart';
import 'package:http/http.dart' as http;
import 'package:sqlite3/common.dart' show CommonDatabase, Row;

// The first day the currency API published a dated snapshot. Days before it use this day's rates.
const String firstSnapshotDay = "2024-03-02";

// Returns the currencies whose rates Cashcaval converts with: the currencies of all accounts, archived
// ones too, and every currency a fixed rate uses. Codes are lower case.
Future<Set<String>> currenciesInUse(FinanceDatabase db) async {
  List<QueryRow> rows = await db.customSelect(
    "SELECT currency AS code FROM wallets WHERE currency IS NOT NULL "
    "UNION SELECT exchange_rate_currency AS code FROM transactions "
    "WHERE exchange_rate_currency IS NOT NULL",
    readsFrom: {db.wallets, db.transactions},
  ).get();
  return {
    for (QueryRow row in rows)
      if ((row.read<String?>("code") ?? "") != "")
        row.read<String>("code").toLowerCase(),
  };
}

// Stores a snapshot's rates for `day`, for the currencies in `currencies` only. Rows already cached
// for that day are replaced: a later fetch of the same day carries the same values, and today's rates
// can change during the day.
Future<void> storeSnapshot(
  FinanceDatabase db,
  String day,
  Map<String, dynamic> unitsPerUsd,
  Set<String> currencies, {
  ExchangeRateSource source = ExchangeRateSource.snapshot,
}) async {
  await db.batch((batch) {
    for (String currency in currencies) {
      dynamic value = unitsPerUsd[currency];
      if (value is! num || value <= 0) continue;
      batch.insert(
        db.exchangeRates,
        ExchangeRatesCompanion.insert(
          currency: currency,
          day: day,
          unitsPerUsd: value.toDouble(),
          source: source,
        ),
        mode: InsertMode.insertOrReplace,
      );
    }
  });
}

// Writes today's row from the rates the settings cache, for the currencies in use that have no row
// for today, so the table always holds today's rates.
Future<void> seedTodaysRates(
  FinanceDatabase db,
  Map<dynamic, dynamic>? cachedCurrencyExchange, {
  DateTime? now,
}) async {
  if (cachedCurrencyExchange == null || cachedCurrencyExchange.isEmpty) return;
  String today = dayOf(now ?? DateTime.now());
  Set<String> currencies = await currenciesInUse(db);
  Set<String> cachedToday = {
    for (DatedExchangeRate rate in await (db.select(db.exchangeRates)
          ..where((r) => r.day.equals(today)))
        .get())
      rate.currency,
  };
  await storeSnapshot(
    db,
    today,
    Map<String, dynamic>.from(cachedCurrencyExchange),
    currencies.difference(cachedToday),
  );
}

// A rate as people read it: 1 `from` = `value` `to`.
class RateLabel {
  const RateLabel(this.from, this.value, this.to);
  final String from;
  final double value;
  final String to;

  @override
  String toString() =>
      "1 ${from.toUpperCase()} = ${value.toStringAsFixed(4)} ${to.toUpperCase()}";
}

// Returns how a fixed rate reads: per 1 unit of the currency that is not the primary one. A rate
// between two currencies that are both not the primary one reads as stored.
RateLabel fixedRateLabel({
  required String accountCurrency,
  required double rate,
  required String rateCurrency,
  required String? primaryCurrency,
}) {
  if (accountCurrency == primaryCurrency &&
      rateCurrency != primaryCurrency &&
      rate != 0) {
    return RateLabel(rateCurrency, 1 / rate, accountCurrency);
  }
  return RateLabel(accountCurrency, rate, rateCurrency);
}

// Returns the primary currency of a database snapshot: the currency of the account its settings
// select.
String? _snapshotPrimaryCurrency(CommonDatabase snapshot) {
  try {
    List<Row> settings =
        snapshot.select("SELECT settings_j_s_o_n FROM app_settings LIMIT 1");
    if (settings.isEmpty) return null;
    dynamic walletPk =
        json.decode(settings.first["settings_j_s_o_n"] as String)["selectedWalletPk"];
    List<Row> wallets = snapshot.select(
        "SELECT currency FROM wallets WHERE wallet_pk = ?", [walletPk ?? "0"]);
    return wallets.isEmpty ? null : wallets.first["currency"] as String?;
  } catch (e) {
    return null;
  }
}

// Appends each fixed rate to its transaction's note, as Export to Cashew needs: Cashew's format has
// no place for it. `line` builds the text from the origin and the label; the note is cut to Cashew's
// limit.
void foldFixedRatesIntoNotes(
  CommonDatabase snapshot, {
  required String Function(FixedRateOrigin origin, RateLabel label) line,
}) {
  String? primary = _snapshotPrimaryCurrency(snapshot);
  List<Row> rows = snapshot.select(
    "SELECT t.transaction_pk, t.note, t.exchange_rate, t.exchange_rate_currency, "
    "t.exchange_rate_origin, w.currency AS account_currency "
    "FROM transactions t LEFT JOIN wallets w ON w.wallet_pk = t.wallet_fk "
    "WHERE t.exchange_rate IS NOT NULL AND t.exchange_rate_currency IS NOT NULL",
  );
  for (Row row in rows) {
    int? originIndex = row["exchange_rate_origin"] as int?;
    FixedRateOrigin origin = originIndex == FixedRateOrigin.statement.index
        ? FixedRateOrigin.statement
        : FixedRateOrigin.user;
    RateLabel label = fixedRateLabel(
      accountCurrency: (row["account_currency"] as String?) ?? "",
      rate: (row["exchange_rate"] as num).toDouble(),
      rateCurrency: row["exchange_rate_currency"] as String,
      primaryCurrency: primary,
    );
    String note = (row["note"] as String?) ?? "";
    String folded = (note.trim() == "" ? "" : note + "\n") + line(origin, label);
    if (folded.length > NOTE_LIMIT) folded = folded.substring(0, NOTE_LIMIT);
    snapshot.execute("UPDATE transactions SET note = ? WHERE transaction_pk = ?",
        [folded, row["transaction_pk"]]);
  }
}

// Export to Cashew's step for historical rates: fixed rates go into notes, and the export popup says
// that Cashew converts every amount at today's rate.
CashewExportStep fixedRatesExportStep({
  required String Function(FixedRateOrigin origin, RateLabel label) line,
}) =>
    CashewExportStep(
      apply: (snapshot) => foldFixedRatesIntoNotes(snapshot, line: line),
      lostKey: "export-to-cashew-lost-dated-rates",
    );

// The local date of a unix time in seconds, as SQLite computes it for a date column.
const String _localDay = "date(%s, 'unixepoch', 'localtime')";

// Returns the days whose rates conversions need, as YYYY-MM-DD local dates from the first snapshot
// to `today`:
// - days of transactions in accounts whose currency is not the primary one;
// - days of transactions with a fixed rate in a currency other than the primary one;
// - days of transactions in a budget's range, for budgets in another currency, when the
//   transaction's account is in a currency other than the budget's;
// - the last day of each month since the first such day, for the net worth graph and the ends of
//   budget periods.
// Days before the first snapshot become the first snapshot's day. Later days are dropped: they use
// the newest rate.
Future<Set<String>> daysNeeded(
  FinanceDatabase db,
  String primary, {
  DateTime? now,
}) async {
  String day = _localDay.replaceAll("%s", "t.date_created");
  List<QueryRow> rows = await db.customSelect(
    "SELECT $day AS day FROM transactions t "
    "JOIN wallets w ON w.wallet_pk = t.wallet_fk WHERE w.currency != ?1 "
    "UNION SELECT $day AS day FROM transactions t "
    "WHERE t.exchange_rate_currency IS NOT NULL AND t.exchange_rate_currency != ?1 "
    "UNION SELECT $day AS day FROM transactions t "
    "JOIN wallets w ON w.wallet_pk = t.wallet_fk "
    "JOIN budgets b ON t.date_created >= b.start_date "
    "JOIN wallets bw ON bw.wallet_pk = b.wallet_fk "
    "WHERE bw.currency != ?1 AND w.currency != bw.currency",
    variables: [Variable.withString(primary)],
    readsFrom: {db.transactions, db.wallets, db.budgets},
  ).get();
  String today = dayOf(now ?? DateTime.now());
  Set<String> days = {};
  for (QueryRow row in rows) {
    String? value = row.read<String?>("day");
    if (value == null || value.compareTo(today) > 0) continue;
    days.add(value.compareTo(firstSnapshotDay) < 0 ? firstSnapshotDay : value);
  }
  if (days.isEmpty) return days;
  String first = days.reduce((a, b) => a.compareTo(b) <= 0 ? a : b);
  DateTime month = DateTime(int.parse(first.substring(0, 4)), int.parse(first.substring(5, 7)));
  while (true) {
    String monthEnd = dayOf(DateTime(month.year, month.month + 1, 0));
    if (monthEnd.compareTo(today) >= 0) break;
    days.add(monthEnd);
    month = DateTime(month.year, month.month + 1);
  }
  days.add(today);
  return days;
}

// Returns the needed days that lack a cached rate for any of `currencies`, newest first.
Future<List<String>> missingDays(
  FinanceDatabase db,
  Set<String> needed,
  Set<String> currencies,
) async {
  if (needed.isEmpty || currencies.isEmpty) return [];
  Map<String, int> cachedCount = {};
  for (DatedExchangeRate rate in await (db.select(db.exchangeRates)
        ..where((r) => r.currency.isIn(currencies)))
      .get()) {
    cachedCount[rate.day] = (cachedCount[rate.day] ?? 0) + 1;
  }
  return needed.where((day) => (cachedCount[day] ?? 0) < currencies.length).toList()
    ..sort((a, b) => b.compareTo(a));
}

// The two addresses of a day's snapshot, the second as the fallback the API's README asks for.
List<Uri> snapshotUris(String day) => [
      Uri.parse("https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@$day/v1/currencies/usd.min.json"),
      Uri.parse("https://$day.currency-api.pages.dev/v1/currencies/usd.min.json"),
    ];

// Returns a day's rates, units of each currency per US dollar, or null when neither address serves
// them.
Future<Map<String, dynamic>?> fetchSnapshot(String day, {http.Client? client}) async {
  http.Client httpClient = client ?? http.Client();
  try {
    for (Uri uri in snapshotUris(day)) {
      try {
        http.Response response =
            await httpClient.get(uri).timeout(const Duration(seconds: 20));
        if (response.statusCode != 200) continue;
        dynamic rates = json.decode(response.body)?["usd"];
        if (rates is Map) return Map<String, dynamic>.from(rates);
      } catch (e) {
        continue;
      }
    }
    return null;
  } finally {
    if (client == null) httpClient.close();
  }
}

// Returns the currencies to fetch: those in use that the API knows, judged by today's rates.
Set<String> fetchableCurrencies(
    Set<String> inUse, Map<dynamic, dynamic>? cachedCurrencyExchange) {
  if (cachedCurrencyExchange == null || cachedCurrencyExchange.isEmpty) return inUse;
  return inUse.where(cachedCurrencyExchange.containsKey).toSet();
}

// Downloads missing days, newest first, four at a time, and stores the rates of the currencies in
// use. Stops after `maxDays` days or when `shouldCancel` returns true. A day that fails stays
// missing and is tried again on a later run. Returns the number of days stored.
Future<int> backfillExchangeRates(
  FinanceDatabase db, {
  required String primary,
  Map<dynamic, dynamic>? cachedCurrencyExchange,
  int? maxDays = 60,
  http.Client? client,
  void Function(int done, int total)? onProgress,
  bool Function()? shouldCancel,
  DateTime? now,
}) async {
  Set<String> currencies =
      fetchableCurrencies(await currenciesInUse(db), cachedCurrencyExchange);
  List<String> days = await missingDays(
      db, await daysNeeded(db, primary, now: now), currencies);
  String today = dayOf(now ?? DateTime.now());
  days.remove(today);
  if (maxDays != null && days.length > maxDays) days = days.sublist(0, maxDays);
  int done = 0;
  int stored = 0;
  onProgress?.call(0, days.length);
  for (int start = 0; start < days.length; start += 4) {
    if (shouldCancel?.call() == true) break;
    List<String> batch = days.sublist(start, (start + 4).clamp(0, days.length));
    List<Map<String, dynamic>?> snapshots = await Future.wait(
        batch.map((day) => fetchSnapshot(day, client: client)));
    for (int i = 0; i < batch.length; i++) {
      if (snapshots[i] != null) {
        await storeSnapshot(db, batch[i], snapshots[i]!, currencies);
        stored++;
      }
    }
    done += batch.length;
    onProgress?.call(done, days.length);
  }
  return stored;
}

// Returns the primary currency: the currency of the account the settings select.
Future<String?> primaryCurrencyOf(FinanceDatabase db) async {
  TransactionWallet? wallet = await (db.select(db.wallets)
        ..where((w) => w.walletPk.equals(appStateSettings["selectedWalletPk"] ?? "0")))
      .getSingleOrNull();
  return wallet?.currency;
}

// Stores today's rates from the settings cache for the currencies in use.
Future<void> storeTodaysRates({DateTime? now}) async {
  Map<dynamic, dynamic>? cached = appStateSettings["cachedCurrencyExchange"];
  if (cached == null || cached.isEmpty) return;
  await storeSnapshot(
    database,
    dayOf(now ?? DateTime.now()),
    Map<String, dynamic>.from(cached),
    fetchableCurrencies(await currenciesInUse(database), cached),
  );
}

bool _backfillRunning = false;

// Downloads up to 60 missing days in the background, on start. Does nothing while the setting is off
// or another download runs.
Future<void> backfillExchangeRatesOnStart() async {
  if (appStateSettings["exchangeRatesByDate"] == false || _backfillRunning) return;
  _backfillRunning = true;
  try {
    String? primary = await primaryCurrencyOf(database);
    if (primary == null) return;
    int stored = await backfillExchangeRates(
      database,
      primary: primary,
      cachedCurrencyExchange: appStateSettings["cachedCurrencyExchange"],
    );
    print("Stored exchange rates for " + stored.toString() + " days");
  } catch (e) {
    print("Error downloading dated exchange rates: " + e.toString());
  } finally {
    _backfillRunning = false;
  }
}

// Reads the exchange rate cache and the custom rate history into memory.
Future<DatedRates> loadDatedRates(FinanceDatabase db,
    {Map<dynamic, dynamic>? todaysRates}) async {
  List<DatedExchangeRate> rates = await db.select(db.exchangeRates).get();
  List<CustomRate> custom = await db.select(db.customRates).get();
  return DatedRates.fromRows(
    snapshotRows: rates.map((r) => (r.currency, r.day, r.unitsPerUsd)),
    customRows: custom.map((r) => (r.currencyCode, r.day, r.unitsPerUsd)),
    todaysRates: todaysRates ?? appStateSettings["cachedCurrencyExchange"],
  );
}

// Emits the rates whenever the cache or the custom rate history changes, and keeps
// currentDatedRates in step.
Stream<DatedRates> watchDatedRates(FinanceDatabase db) => db
    .customSelect(
      "SELECT (SELECT COUNT(*) FROM exchange_rates) + (SELECT COUNT(*) FROM custom_rates) AS n",
      readsFrom: {db.exchangeRates, db.customRates},
    )
    .watch()
    .asyncMap((_) async => currentDatedRates = await loadDatedRates(db));

// Sets the fixed rate of a transaction: 1 unit of its account's currency equals `rate` units of
// `currency`. A null rate with origin `user` records that the user chose the rate of the day; all
// nulls clear the fixed rate. The one writer of the three columns.
Future<void> setFixedRate(
  FinanceDatabase db,
  String transactionPk, {
  required double? rate,
  required String? currency,
  required FixedRateOrigin? origin,
}) async {
  // The rate is shared by the items of a composite, so a write to one item covers all of them.
  String? compositePk = (await (db.select(db.transactions)
            ..where((t) => t.transactionPk.equals(transactionPk)))
          .getSingleOrNull())
      ?.compositeFk;
  await (db.update(db.transactions)
        ..where((t) => compositePk == null
            ? t.transactionPk.equals(transactionPk)
            : t.compositeFk.equals(compositePk)))
      .write(TransactionsCompanion(
    exchangeRate: Value(rate),
    exchangeRateCurrency: Value(rate == null ? null : currency),
    exchangeRateOrigin: Value(origin),
    dateTimeModified: Value(DateTime.now()),
  ));
}

// The two amounts a bank gave for one payment: what it booked on the account, and what the payment
// was in its own currency.
class StatementAmounts {
  const StatementAmounts({
    required this.bookedAmount,
    required this.originalAmount,
    required this.originalCurrency,
  });
  // Signed, in the account's currency (expense < 0), as booked.
  final double bookedAmount;
  // Signed like bookedAmount, in originalCurrency.
  final double originalAmount;
  // Lower-case code, as in wallets.currency.
  final String originalCurrency;
}

enum StatementRateResult {
  // Stored, or replaced an older statement rate.
  written,
  // The same statement rate was already there.
  unchanged,
  // The user set a rate or chose the rate of the day; nothing written.
  keptUserRate,
  // The original currency is the account's, an amount is zero, or the signs differ.
  notApplicable,
  // More than 10 % from the rate of the day; nothing written.
  implausible,
}

// Returns whether the user owns a transaction's rate: origin `user`, or a rate with no origin.
bool hasUserRate(Transaction transaction) =>
    transaction.exchangeRateOrigin == FixedRateOrigin.user ||
    (transaction.exchangeRate != null && transaction.exchangeRateOrigin == null);

// Writes the rate of `amounts` on the transaction as a fixed rate from a statement.
Future<StatementRateResult> applyStatementRate(
  FinanceDatabase db,
  String transactionPk,
  StatementAmounts amounts, {
  DatedRates? rates,
}) async {
  Transaction transaction = await (db.select(db.transactions)
        ..where((t) => t.transactionPk.equals(transactionPk)))
      .getSingle();
  TransactionWallet? wallet = await (db.select(db.wallets)
        ..where((w) => w.walletPk.equals(transaction.walletFk)))
      .getSingleOrNull();
  String accountCurrency = wallet?.currency ?? "";
  if (amounts.originalCurrency == accountCurrency ||
      amounts.bookedAmount == 0 ||
      amounts.originalAmount == 0 ||
      amounts.bookedAmount.isNegative != amounts.originalAmount.isNegative) {
    return StatementRateResult.notApplicable;
  }
  // A composite's items share one rate, and the bank booked the composite's total, which must match
  // the booked amount.
  List<Transaction> rows = transaction.compositeFk == null
      ? [transaction]
      : await (db.select(db.transactions)
            ..where((t) => t.compositeFk.equals(transaction.compositeFk!)))
          .get();
  if (rows.length > 1) {
    double total = rows.fold(0.0, (sum, t) => sum + t.amount);
    if ((total - amounts.bookedAmount).abs() >= 0.005) {
      return StatementRateResult.notApplicable;
    }
  }
  if (rows.any(hasUserRate)) return StatementRateResult.keptUserRate;
  double rate = amounts.originalAmount / amounts.bookedAmount;
  double dayRate = (rates ?? currentDatedRates).rateOn(
      dayOf(transaction.dateCreated), accountCurrency, amounts.originalCurrency);
  if (dayRate > 0 && (rate - dayRate).abs() / dayRate > 0.10) {
    return StatementRateResult.implausible;
  }
  if (transaction.exchangeRateOrigin == FixedRateOrigin.statement &&
      transaction.exchangeRate == rate &&
      transaction.exchangeRateCurrency == amounts.originalCurrency) {
    return StatementRateResult.unchanged;
  }
  await setFixedRate(db, transactionPk,
      rate: rate,
      currency: amounts.originalCurrency,
      origin: FixedRateOrigin.statement);
  return StatementRateResult.written;
}

// Removes a fixed rate that came from a statement. Leaves a rate the user set. Returns whether it
// changed the row.
Future<bool> clearStatementRate(FinanceDatabase db, String transactionPk) async {
  Transaction? transaction = await (db.select(db.transactions)
        ..where((t) => t.transactionPk.equals(transactionPk)))
      .getSingleOrNull();
  if (transaction?.exchangeRateOrigin != FixedRateOrigin.statement) return false;
  await setFixedRate(db, transactionPk, rate: null, currency: null, origin: null);
  return true;
}

// What the Exchange Rates page says about rates by date: of the days conversions need, how many are
// cached and how many are still to download, and how many transaction days fall before the first
// snapshot and use its rates.
class RatesByDateStatus {
  const RatesByDateStatus({
    required this.neededDays,
    required this.missingDays,
    required this.daysBeforeFirstSnapshot,
  });
  final int neededDays;
  final int missingDays;
  final int daysBeforeFirstSnapshot;

  int get cachedDays => neededDays - missingDays;
}

// The approximate size of one day's snapshot, in bytes.
const int snapshotBytes = 8 * 1024;

Future<RatesByDateStatus> ratesByDateStatus(
  FinanceDatabase db, {
  required String primary,
  Map<dynamic, dynamic>? cachedCurrencyExchange,
  DateTime? now,
}) async {
  Set<String> needed = await daysNeeded(db, primary, now: now);
  needed.remove(dayOf(now ?? DateTime.now()));
  Set<String> currencies =
      fetchableCurrencies(await currenciesInUse(db), cachedCurrencyExchange);
  List<String> missing = await missingDays(db, needed, currencies);
  String day = _localDay.replaceAll("%s", "t.date_created");
  QueryRow before = await db.customSelect(
    "SELECT COUNT(DISTINCT $day) AS n FROM transactions t "
    "JOIN wallets w ON w.wallet_pk = t.wallet_fk "
    "WHERE w.currency != ? AND $day < ?",
    variables: [Variable.withString(primary), Variable.withString(firstSnapshotDay)],
    readsFrom: {db.transactions, db.wallets},
  ).getSingle();
  return RatesByDateStatus(
    neededDays: needed.length,
    missingDays: missing.length,
    daysBeforeFirstSnapshot: before.read<int>("n"),
  );
}

// Cashcaval's CSV columns for a fixed rate, after Cashew's own columns.
const String csvExchangeRate = "exchange rate";
const String csvExchangeRateCurrency = "exchange rate currency";
const String csvExchangeRateOrigin = "exchange rate origin";

// Returns a transaction's fixed-rate columns for Cashcaval's CSV export, empty where nothing is set.
Map<String, String> fixedRateCsvValues(Transaction transaction) => {
      csvExchangeRate: transaction.exchangeRate?.toString() ?? "",
      csvExchangeRateCurrency: transaction.exchangeRate == null
          ? ""
          : (transaction.exchangeRateCurrency ?? "").toUpperCase(),
      csvExchangeRateOrigin: transaction.exchangeRateOrigin?.name ?? "",
    };

// Reads a row's fixed-rate columns, found by their header names. A file without them, such as
// Cashew's, gives nulls.
({double? rate, String? currency, FixedRateOrigin? origin}) fixedRateFromCsv(
  List<String> headers,
  List<String> row,
) {
  String? cell(String name) {
    int index = headers.indexWhere((h) => h.trim().toLowerCase() == name);
    if (index < 0 || index >= row.length) return null;
    String value = row[index].trim();
    return value == "" ? null : value;
  }

  double? rate = double.tryParse(cell(csvExchangeRate) ?? "");
  String? currency = cell(csvExchangeRateCurrency)?.toLowerCase();
  String? originName = cell(csvExchangeRateOrigin);
  FixedRateOrigin? origin;
  for (FixedRateOrigin value in FixedRateOrigin.values) {
    if (value.name == originName) origin = value;
  }
  if (rate == null || currency == null) {
    return (rate: null, currency: null, origin: origin == FixedRateOrigin.user ? origin : null);
  }
  return (rate: rate, currency: currency, origin: origin);
}
