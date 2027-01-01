import 'dart:async';
import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show formatRate;
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/settingsTables.dart';
import 'package:budget/struct/transactionCurrency.dart';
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
  bool notify = true,
}) =>
    storeSnapshots(db, {day: unitsPerUsd}, currencies, source: source, notify: notify);

// Stores the snapshots of several days as storeSnapshot does, in one write. `snapshots` maps each day
// to its rates. With `notify` false, nothing on screen follows until notifyRatesChanged: new rates run
// every total on screen again, with one query per account.
Future<void> storeSnapshots(
  FinanceDatabase db,
  Map<String, Map<String, dynamic>> snapshots,
  Set<String> currencies, {
  ExchangeRateSource source = ExchangeRateSource.snapshot,
  bool notify = true,
}) async {
  List<ExchangeRatesCompanion> rows = [
    for (MapEntry<String, Map<String, dynamic>> snapshot in snapshots.entries)
      for (String currency in currencies)
        if (isRate(snapshot.value[currency]))
          ExchangeRatesCompanion.insert(
            currency: currency,
            day: snapshot.key,
            unitsPerUsd: (snapshot.value[currency] as num).toDouble(),
            source: source,
          ),
  ];
  if (rows.isEmpty) return;
  await db.batch((batch) {
    for (ExchangeRatesCompanion row in rows) {
      batch.customStatement(
        "INSERT OR REPLACE INTO exchange_rates (currency, day, units_per_usd, source) "
        "VALUES (?, ?, ?, ?)",
        [row.currency.value, row.day.value, row.unitsPerUsd.value, row.source.value.index],
      );
    }
  });
  if (notify) notifyRatesChanged(db);
}

// Lets everything that watches the rates follow the rows stored without a notification.
void notifyRatesChanged(FinanceDatabase db) =>
    db.notifyUpdates({TableUpdate.onTable(db.exchangeRates, kind: UpdateKind.insert)});

// Returns whether a value of a snapshot is a rate that amounts can convert with.
bool isRate(dynamic value) => value is num && value > 0;

// Writes the rates the settings cache as the row of the day they were downloaded, for the currencies
// in use that have no row for that day. Rates without a known day in the range of the snapshots are
// not stored: conversions fall back to the settings' rates by themselves. Returns whether some
// currency had no row.
Future<bool> seedCachedRates(
  FinanceDatabase db,
  Map<dynamic, dynamic>? cachedCurrencyExchange, {
  required DateTime? retrieved,
  DateTime? now,
  bool notify = true,
}) async {
  if (cachedCurrencyExchange == null || cachedCurrencyExchange.isEmpty) return false;
  if (retrieved == null || retrieved.isAfter(now ?? DateTime.now())) return false;
  String day = dayOf(retrieved);
  if (day.compareTo(firstSnapshotDay) < 0) return false;
  Set<String> currencies = await currenciesInUse(db);
  Set<String> cachedThatDay = {
    for (DatedExchangeRate rate in await (db.select(db.exchangeRates)
          ..where((r) => r.day.equals(day)))
        .get())
      rate.currency,
  };
  Set<String> without = currencies
      .difference(cachedThatDay)
      .where((currency) => isRate(cachedCurrencyExchange[currency]))
      .toSet();
  await storeSnapshot(
    db,
    day,
    Map<String, dynamic>.from(cachedCurrencyExchange),
    without,
    notify: notify,
  );
  return without.isNotEmpty;
}

// A rate as people read it: 1 `from` = `value` `to`.
class RateLabel {
  const RateLabel(this.from, this.value, this.to);
  final String from;
  final double value;
  final String to;

  @override
  String toString() =>
      _text(value.toStringAsFixed(4));

  // Formats the rate for a screen, in the user's number format.
  String text(AllWallets allWallets) => _text(formatRate(allWallets, value));

  String _text(String rate) =>
      "1 ${from.toUpperCase()} = $rate ${to.toUpperCase()}";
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

// Builds the note line of a transaction in another currency from its original amount, the rate and whether the
// account's amount is an estimate.
typedef OriginalAmountLine = String Function(
    double amount, String currency, RateLabel label, bool estimate);

// Appends each fixed rate to its transaction's note, as Export to Cashew needs: Cashew's format has
// no place for it. `line` builds the text from the origin and the label, and `originalLine` the one of a
// transaction with an original amount; the note is cut to Cashew's limit.
void foldFixedRatesIntoNotes(
  CommonDatabase snapshot, {
  required String Function(FixedRateOrigin origin, RateLabel label) line,
  required OriginalAmountLine originalLine,
}) {
  String? primary = _snapshotPrimaryCurrency(snapshot);
  List<Row> rows = snapshot.select(
    "SELECT t.transaction_pk, t.note, t.exchange_rate, t.exchange_rate_currency, "
    "t.exchange_rate_origin, t.original_amount, t.original_currency, t.amount_source, "
    "w.currency AS account_currency "
    "FROM transactions t LEFT JOIN wallets w ON w.wallet_pk = t.wallet_fk "
    "WHERE t.exchange_rate IS NOT NULL AND t.exchange_rate_currency IS NOT NULL",
  );
  // An original amount from a statement reads as the statement's rate that gave it.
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
    double? originalAmount = (row["original_amount"] as num?)?.toDouble();
    String? originalCurrency = row["original_currency"] as String?;
    int? source = row["amount_source"] as int?;
    String added = originalAmount == null ||
            originalCurrency == null ||
            source == null ||
            origin == FixedRateOrigin.statement
        ? line(origin, label)
        : originalLine(
            originalAmount,
            originalCurrency,
            RateLabel(originalCurrency, 1 / (row["exchange_rate"] as num).toDouble(),
                (row["account_currency"] as String?) ?? ""),
            isEstimateSource(AccountAmountSource.values[source]),
          );
    String folded = (note.trim() == "" ? "" : note + "\n") + added;
    if (folded.length > NOTE_LIMIT) folded = folded.substring(0, NOTE_LIMIT);
    snapshot.execute("UPDATE transactions SET note = ? WHERE transaction_pk = ?",
        [folded, row["transaction_pk"]]);
  }
}

// Export to Cashew's step for historical rates: fixed rates go into notes, and the export popup says
// that Cashew converts every amount at today's rate.
CashewExportStep fixedRatesExportStep({
  required String Function(FixedRateOrigin origin, RateLabel label) line,
  required OriginalAmountLine originalLine,
}) =>
    CashewExportStep(
      apply: (snapshot) =>
          foldFixedRatesIntoNotes(snapshot, line: line, originalLine: originalLine),
      lostKey: "export-to-cashew-lost-dated-rates",
    );

// The local date of a unix time in seconds, as SQLite computes it for a date column.
const String _localDay = "date(%s, 'unixepoch', 'localtime')";

// Returns the days whose rates conversions need, as YYYY-MM-DD local dates from the first snapshot
// to `today`:
// - days of transactions in accounts whose currency is not the primary one;
// - days of transactions with a fixed rate in a currency other than the primary one;
// - days of transactions in a budget's range, for budgets in another currency, when the
//   transaction's account is in a currency other than the budget's, also for the past periods of a
//   budget that had another currency then;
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
    "WHERE bw.currency != ?1 AND w.currency != bw.currency "
    "UNION SELECT $day AS day FROM transactions t "
    "JOIN wallets w ON w.wallet_pk = t.wallet_fk "
    "JOIN budget_spans s ON t.date_created >= s.start_date AND $day < s.until_day "
    "JOIN wallets sw ON sw.wallet_pk = s.wallet_fk "
    "WHERE sw.currency != ?1 AND w.currency != sw.currency",
    variables: [Variable.withString(primary)],
    readsFrom: {db.transactions, db.wallets, db.budgets, db.budgetSpans},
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

// The days and currencies the API never published rates for: for each day, the currencies that its
// snapshot lacks, or `wholeDay` when the day has no snapshot. Downloads skip them.
class RateGaps {
  RateGaps([Map<String, Set<String>>? days]) : days = days ?? {};

  final Map<String, Set<String>> days;

  // Whether gaps were added since they were loaded.
  bool changed = false;

  static const String wholeDay = "*";

  void add(String day, Set<String> currencies) {
    if (currencies.isEmpty) return;
    (days[day] ??= {}).addAll(currencies);
    changed = true;
  }

  bool covers(String day, String currency) {
    Set<String>? gap = days[day];
    return gap != null && (gap.contains(wholeDay) || gap.contains(currency));
  }
}

// SharedPreferences key, outside the settings, of the gaps this device has found.
const String rateGapsPreference = "exchangeRateGaps";

// Gaps found longer ago than this are forgotten and looked for again.
const Duration rateGapsMaxAge = Duration(days: 30);

RateGaps loadRateGaps({DateTime? now}) {
  try {
    dynamic stored = json.decode(sharedPreferences.getString(rateGapsPreference) ?? "{}");
    DateTime? since = DateTime.tryParse(stored["since"] ?? "");
    DateTime today = now ?? DateTime.now();
    if (since == null ||
        since.isAfter(today) ||
        today.difference(since) > rateGapsMaxAge) {
      return RateGaps();
    }
    return RateGaps({
      for (MapEntry<String, dynamic> entry
          in (stored["days"] as Map<String, dynamic>).entries)
        entry.key: Set<String>.from(entry.value),
    });
  } catch (e) {
    return RateGaps();
  }
}

// Stores the gaps with the day the first of them was found.
Future<void> saveRateGaps(RateGaps gaps, {DateTime? now}) async {
  String since = (now ?? DateTime.now()).toIso8601String();
  if (loadRateGaps(now: now).days.isNotEmpty) {
    since = json.decode(sharedPreferences.getString(rateGapsPreference)!)["since"];
  }
  await sharedPreferences.setString(
    rateGapsPreference,
    json.encode({
      "since": since,
      "days": {
        for (MapEntry<String, Set<String>> entry in gaps.days.entries)
          entry.key: entry.value.toList(),
      },
    }),
  );
}

// Returns which of `needed` lack a cached rate for any of `currencies`: `missing`, newest first, can
// be downloaded, and `unpublished` lack only rates that the API never published.
Future<({List<String> missing, List<String> unpublished})> daysWithoutRates(
  FinanceDatabase db,
  Set<String> needed,
  Set<String> currencies, {
  RateGaps? gaps,
}) async {
  if (needed.isEmpty || currencies.isEmpty) return (missing: <String>[], unpublished: <String>[]);
  Map<String, Set<String>> cached = {};
  for (DatedExchangeRate rate in await (db.select(db.exchangeRates)
        ..where((r) => r.currency.isIn(currencies)))
      .get()) {
    (cached[rate.day] ??= {}).add(rate.currency);
  }
  List<String> missing = [];
  List<String> unpublished = [];
  for (String day in needed) {
    Set<String> lacking = currencies.difference(cached[day] ?? const {});
    if (lacking.isEmpty) continue;
    bool published =
        gaps == null || lacking.any((currency) => !gaps.covers(day, currency));
    (published ? missing : unpublished).add(day);
  }
  missing.sort((a, b) => b.compareTo(a));
  return (missing: missing, unpublished: unpublished);
}

// The two addresses of a day's snapshot, the second as the fallback the API's README asks for. The
// day "latest" is the newest snapshot.
List<Uri> snapshotUris(String day) => [
      Uri.parse("https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@$day/v1/currencies/usd.min.json"),
      Uri.parse("https://$day.currency-api.pages.dev/v1/currencies/usd.min.json"),
    ];

// What the API answered for a day: its rates, units of each currency per US dollar, or no rates.
// `published` is false when the API said that the day has no snapshot, and true when the request
// failed.
typedef SnapshotAnswer = ({Map<String, dynamic>? rates, bool published});

Future<SnapshotAnswer> fetchSnapshot(String day, {http.Client? client}) async {
  http.Client httpClient = client ?? http.Client();
  bool published = true;
  try {
    for (Uri uri in snapshotUris(day)) {
      try {
        http.Response response =
            await httpClient.get(uri).timeout(const Duration(seconds: 20));
        // The first address lists every published version, so its 404 is final.
        if (response.statusCode == 404 && uri == snapshotUris(day).first) {
          published = false;
        }
        if (response.statusCode != 200) continue;
        dynamic rates = json.decode(response.body)?["usd"];
        if (rates is Map && rates.values.any(isRate)) {
          return (rates: Map<String, dynamic>.from(rates), published: true);
        }
      } catch (e) {
        continue;
      }
    }
    return (rates: null, published: published);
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

// What a download of dated rates did: the days it stored, and whether days that the API may still
// serve are left because their requests failed.
class BackfillResult {
  const BackfillResult({required this.stored, required this.failed});
  final int stored;
  final bool failed;
}

// A day without a snapshot counts as never published once it is this old.
const Duration _publishedWithin = Duration(days: 3);

// Downloads the missing days, newest first, four at a time, and stores the rates of the currencies
// in use every `daysPerWrite` days, without a notification: the caller calls notifyRatesChanged once. Stops when `shouldCancel` returns true, and at the first four
// requests that all fail, and stores the days downloaded so far. Writes nothing more once
// `shouldAbandon` returns true, which the app does before it replaces the database. A day that fails
// stays missing. Days and currencies that the API never published join `gaps`.
Future<BackfillResult> backfillExchangeRates(
  FinanceDatabase db, {
  required String primary,
  Map<dynamic, dynamic>? cachedCurrencyExchange,
  RateGaps? gaps,
  int daysPerWrite = 40,
  http.Client? client,
  void Function(int done, int total)? onProgress,
  bool Function()? shouldCancel,
  bool Function()? shouldAbandon,
  DateTime? now,
}) async {
  DateTime today = now ?? DateTime.now();
  // One transaction gives the four queries the same data, off the UI thread on Android.
  (Set<String>, List<String>) plan = await db.transaction(() async {
    Set<String> currencies =
        fetchableCurrencies(await currenciesInUse(db), cachedCurrencyExchange);
    Set<String> needed = await daysNeeded(db, primary, now: today)
      ..remove(dayOf(today));
    return (
      currencies,
      (await daysWithoutRates(db, needed, currencies, gaps: gaps)).missing
    );
  });
  Set<String> currencies = plan.$1;
  List<String> days = plan.$2;
  if (days.isEmpty) return const BackfillResult(stored: 0, failed: false);
  int stored = 0;
  bool failed = false;
  Map<String, Map<String, dynamic>> unsaved = {};
  Future<void> save() async {
    if (shouldAbandon?.call() == true) return;
    await storeSnapshots(db, unsaved, currencies, notify: false);
    stored += unsaved.length;
    unsaved = {};
  }

  onProgress?.call(0, days.length);
  for (int start = 0; start < days.length; start += 4) {
    if (shouldCancel?.call() == true || shouldAbandon?.call() == true) break;
    List<String> batch = days.sublist(start, (start + 4).clamp(0, days.length));
    List<SnapshotAnswer> answers = await Future.wait(
        batch.map((day) => fetchSnapshot(day, client: client)));
    int failures = 0;
    for (int i = 0; i < batch.length; i++) {
      Map<String, dynamic>? rates = answers[i].rates;
      if (rates != null) {
        unsaved[batch[i]] = rates;
        gaps?.add(batch[i],
            currencies.where((currency) => !isRate(rates[currency])).toSet());
      } else if (answers[i].published) {
        failures++;
      } else if (batch[i].compareTo(dayOf(today.subtract(_publishedWithin))) < 0) {
        gaps?.add(batch[i], {RateGaps.wholeDay});
      }
    }
    if (failures > 0) failed = true;
    if (unsaved.length >= daysPerWrite) await save();
    onProgress?.call(start + batch.length, days.length);
    if (failures == batch.length) break;
  }
  await save();
  return BackfillResult(stored: stored, failed: failed);
}

// Downloads the rates of a day for `currencies` when the cache lacks one of them, as for a currency that no account
// uses. Returns whether it stored any. Today's rates come with the daily download, so today is never fetched here.
Future<bool> fetchMissingRatesOn(
  FinanceDatabase db,
  DateTime date,
  Set<String> currencies, {
  http.Client? client,
  DateTime? now,
}) async {
  String day = dayOf(date);
  String today = dayOf(now ?? DateTime.now());
  if (day.compareTo(today) >= 0) return false;
  if (day.compareTo(firstSnapshotDay) < 0) day = firstSnapshotDay;
  Set<String> cached = {
    for (DatedExchangeRate rate in await (db.select(db.exchangeRates)
          ..where((r) => r.day.equals(day) & r.currency.isIn(currencies)))
        .get())
      rate.currency,
  };
  Set<String> missing = currencies.difference(cached);
  if (missing.isEmpty) return false;
  Map<String, dynamic>? rates = (await fetchSnapshot(day, client: client)).rates;
  if (rates == null || !missing.any((currency) => isRate(rates[currency]))) return false;
  await storeSnapshot(db, day, rates, missing);
  return true;
}

// Downloads the missing rates of a day as fetchMissingRatesOn does, and lets the app use them. Returns whether there are
// new ones. Without a connection, the known rates stand in.
Future<bool> loadMissingRatesOn(FinanceDatabase db, DateTime date, Set<String> currencies) async {
  try {
    if (!await fetchMissingRatesOn(db, date, currencies)) return false;
    currentDatedRates = await loadDatedRates(db);
    return true;
  } catch (e) {
    print("Error downloading the rates of a day: " + e.toString());
    return false;
  }
}

// Returns the primary currency: the currency of the account the settings select.
Future<String?> primaryCurrencyOf(FinanceDatabase db) async {
  TransactionWallet? wallet = await (db.select(db.wallets)
        ..where((w) => w.walletPk.equals(appStateSettings["selectedWalletPk"] ?? "0")))
      .getSingleOrNull();
  return wallet?.currency;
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
  // An ordinary payment takes the original amount itself, from all its bank rows (settlePayments); nothing written.
  asOriginalAmount,
}

// Returns whether the user owns a transaction's rate: origin `user`, or a rate with no origin.
bool hasUserRate(Transaction transaction) =>
    transaction.exchangeRateOrigin == FixedRateOrigin.user ||
    (transaction.exchangeRate != null && transaction.exchangeRateOrigin == null);

// Writes the rate of `amounts` on a receipt or a side of a transfer as a fixed rate from a statement.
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
  if (await takesStatementOriginal(db, transaction, amounts.originalCurrency)) return StatementRateResult.asOriginalAmount;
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
// cached, how many are still to download and how many the API never published, and how many
// transaction days fall before the first snapshot and use its rates.
class RatesByDateStatus {
  const RatesByDateStatus({
    required this.neededDays,
    required this.missingDays,
    this.unpublishedDays = 0,
    required this.daysBeforeFirstSnapshot,
  });
  final int neededDays;
  final int missingDays;
  final int unpublishedDays;
  final int daysBeforeFirstSnapshot;

  int get cachedDays => neededDays - missingDays - unpublishedDays;
}

// The approximate size of one day's snapshot, in bytes.
const int snapshotBytes = 8 * 1024;

Future<RatesByDateStatus> ratesByDateStatus(
  FinanceDatabase db, {
  required String primary,
  Map<dynamic, dynamic>? cachedCurrencyExchange,
  RateGaps? gaps,
  DateTime? now,
}) async {
  Set<String> needed = await daysNeeded(db, primary, now: now);
  needed.remove(dayOf(now ?? DateTime.now()));
  Set<String> currencies =
      fetchableCurrencies(await currenciesInUse(db), cachedCurrencyExchange);
  ({List<String> missing, List<String> unpublished}) without =
      await daysWithoutRates(db, needed, currencies, gaps: gaps);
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
    missingDays: without.missing.length,
    unpublishedDays: without.unpublished.length,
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
