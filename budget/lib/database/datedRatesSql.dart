import 'package:budget/database/tables.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart';

// Builds the SQL that converts transaction amounts at the rate of their day. It follows the rules of
// DatedRates: a custom value in force on the day wins, a removal returns the day to dated rates, a
// currency with custom values and no snapshots uses its earliest value before that value's day, and
// dated rates take that day's snapshot, else the nearest earlier one, else the nearest later one,
// else today's rate. The custom rate history is read in SQL too, so a stream re-runs with the new
// values when custom_rates changes.

String _quote(String value) => "'" + value.replaceAll("'", "''") + "'";

String _number(double value) => value.toString();

// Today's downloaded rate of a currency, or 1, as DatedRates falls back to.
double cachedUnitsPerUsd(String currency) {
  dynamic value = appStateSettings["cachedCurrencyExchange"]?[currency];
  return value is num ? value.toDouble() : 1;
}

// The local date of a transaction, as the user sees it.
String localDaySql(String table) =>
    "date(\"$table\".\"date_created\", 'unixepoch', 'localtime')";

// The local date a transaction counts on in budgets and the Summary: the date of its main transaction for
// money that comes back, or its own date. A fee and money that comes back for a transfer count on their own date.
String countsOnDaySql(String table) =>
    "date(CASE WHEN COALESCE(\"$table\".\"link_type\", ${TransactionLinkType.fee.index}) = "
    "${TransactionLinkType.fee.index} THEN \"$table\".\"date_created\" "
    "ELSE COALESCE((SELECT g.date_created FROM transactions g "
    "WHERE g.transaction_pk = \"$table\".\"linked_transaction_fk\" AND g.category_fk <> '0'), "
    "(SELECT i.date_created FROM transactions i "
    "WHERE i.composite_fk = \"$table\".\"linked_composite_fk\" AND i.category_fk <> '0' LIMIT 1), "
    "\"$table\".\"date_created\") END, "
    "'unixepoch', 'localtime')";

// Returns SQL for units of a currency per US dollar on a day. `currency` is SQL: a quoted code or a
// column. `today` is today's rate of a constant currency, used when it has no snapshots.
String unitsPerUsdSql(String currency, String day, {double? today}) {
  String snapshot(bool earlier) =>
      "(SELECT r.units_per_usd FROM exchange_rates r WHERE r.currency = $currency AND r.day " +
      (earlier ? "<= $day ORDER BY r.day DESC" : "> $day ORDER BY r.day ASC") +
      " LIMIT 1)";
  String dated =
      "COALESCE(${snapshot(true)}, ${snapshot(false)}, ${_number(today ?? 1)})";
  String customInForce =
      "(SELECT c.units_per_usd FROM custom_rates c WHERE c.currency_code = $currency "
      "AND c.day <= $day ORDER BY c.day DESC LIMIT 1)";
  String hasChangeInForce =
      "EXISTS (SELECT 1 FROM custom_rates c WHERE c.currency_code = $currency AND c.day <= $day)";
  String earliestCustom =
      "(SELECT c.units_per_usd FROM custom_rates c WHERE c.currency_code = $currency "
      "ORDER BY c.day ASC LIMIT 1)";
  String onlyCustom =
      "(NOT EXISTS (SELECT 1 FROM exchange_rates r WHERE r.currency = $currency) "
      "AND EXISTS (SELECT 1 FROM custom_rates c WHERE c.currency_code = $currency))";
  return "(CASE WHEN $hasChangeInForce THEN COALESCE($customInForce, $dated) "
      "WHEN $onlyCustom THEN COALESCE($earliestCustom, $dated) "
      "ELSE $dated END)";
}

// Returns SQL for the rate from one currency to another on a day. Currencies are SQL.
String rateSql(String from, String to, String day,
    {double? todayFrom, double? todayTo}) {
  if (from == to) return "1.0";
  return "(${unitsPerUsdSql(to, day, today: todayTo)} / "
      "${unitsPerUsdSql(from, day, today: todayFrom)})";
}

// Returns SQL for the amount of each row of the table aliased `t`, in an account in
// `accountCurrency`, converted to `to` on the day it counts on. An original amount in `to` counts as it was
// paid. Else a fixed rate wins: straight to `to`
// when it is in `to`, else onward at the day's rate from its currency. With `attributeLinked`, a
// linked row converts on the day of the transaction it is linked to.
String convertedAmountSql(String t, String accountCurrency, String to,
    {bool attributeLinked = false}) {
  if (accountCurrency == to) return "\"$t\".\"amount\"";
  String day = attributeLinked ? countsOnDaySql(t) : localDaySql(t);
  double todayFrom = cachedUnitsPerUsd(accountCurrency);
  double todayTo = cachedUnitsPerUsd(to);
  String fixedCurrency = "\"$t\".\"exchange_rate_currency\"";
  return "(CASE WHEN \"$t\".\"original_currency\" = ${_quote(to)} AND \"$t\".\"original_amount\" IS NOT NULL "
      "THEN \"$t\".\"original_amount\" ELSE \"$t\".\"amount\" * CASE "
      "WHEN \"$t\".\"exchange_rate\" IS NOT NULL AND $fixedCurrency IS NOT NULL THEN "
      "\"$t\".\"exchange_rate\" * (CASE WHEN $fixedCurrency = ${_quote(to)} THEN 1.0 "
      "ELSE ${rateSql(fixedCurrency, _quote(to), day, todayTo: todayTo)} END) "
      "ELSE ${rateSql(_quote(accountCurrency), _quote(to), day, todayFrom: todayFrom, todayTo: todayTo)} END END)";
}

Expression<double> convertedAmountExpression(
  FinanceDatabase db,
  $TransactionsTable table,
  String accountCurrency,
  String to, {
  bool attributeLinked = false,
}) =>
    CustomExpression<double>(
      convertedAmountSql(table.aliasedName, accountCurrency, to,
          attributeLinked: attributeLinked),
      watchedTables: [db.exchangeRates, db.customRates],
      precedence: Precedence.primary,
    );

// Returns what each row counts toward a goal or loan in `objectiveCurrency`, for rows of an account in
// `accountCurrency` and in its currency. A payment in the goal's own currency counts what was paid, at today's rate: a
// debt of 100 dollars is settled by 100 dollars, whatever the account paid for them.
Expression<double> amountTowardObjective(
  $TransactionsTable table, {
  required String? objectiveCurrency,
  required String? accountCurrency,
}) {
  if (objectiveCurrency == null || accountCurrency == null || objectiveCurrency == accountCurrency) {
    return table.amount;
  }
  return CaseWhenExpression<double>(
    cases: [
      CaseWhen(
        table.originalCurrency.equals(objectiveCurrency) & table.originalAmount.isNotNull(),
        then: table.originalAmount * Variable(todaysRatio(objectiveCurrency, accountCurrency)),
      ),
    ],
    orElse: table.amount,
  );
}

// Returns the amount of each row in `to`, for rows of any account: a CASE over the accounts picks each
// row's currency. With rates by date off, rows convert at today's rate.
Expression<double> anyAccountAmountIn(
  FinanceDatabase db,
  $TransactionsTable table,
  AllWallets allWallets,
  String? to,
) {
  String t = table.aliasedName;
  if (to == null) return table.amount;
  bool byDate = exchangeRatesByDateOn(appStateSettings);
  StringBuffer sql = StringBuffer("(CASE \"$t\".\"wallet_fk\"");
  int branches = 0;
  for (TransactionWallet wallet in allWallets.list) {
    String? currency = wallet.currency;
    if (currency == null || currency == to) continue;
    String converted = byDate
        ? convertedAmountSql(t, currency, to)
        : "(\"$t\".\"amount\" * ${_number(todaysRatio(currency, to))})";
    sql.write(" WHEN ${_quote(wallet.walletPk)} THEN $converted");
    branches++;
  }
  if (branches == 0) return table.amount;
  sql.write(" ELSE \"$t\".\"amount\" END)");
  return CustomExpression<double>(
    sql.toString(),
    watchedTables: [db.exchangeRates, db.customRates],
    precedence: Precedence.primary,
  );
}

// The amount of each row of one account in a flow total in `to`, and the factor the summed total
// takes. With rates by date on, rows convert inside the query and the factor is 1; with it off, the
// sum converts at today's rate. An account in `to` sums as it is. With rates by date on, every
// account's query watches the rate tables, even one that needs no conversion: totals zip one stream
// per account and emit only when all of them re-run. With `attributeLinked`, a linked row converts on
// the day of the transaction it is linked to.
({Expression<double> amount, double factor}) flowAmount(
  FinanceDatabase db,
  $TransactionsTable table, {
  required String? accountCurrency,
  required String? to,
  bool attributeLinked = false,
}) {
  bool byDate = exchangeRatesByDateOn(appStateSettings);
  if (accountCurrency == null || to == null || accountCurrency == to) {
    if (!byDate) return (amount: table.amount, factor: 1);
    return (
      amount: CustomExpression<double>(
        "\"${table.aliasedName}\".\"amount\"",
        watchedTables: [db.exchangeRates, db.customRates],
        precedence: Precedence.primary,
      ),
      factor: 1
    );
  }
  if (!byDate) {
    return (amount: table.amount, factor: todaysRatio(accountCurrency, to));
  }
  return (
    amount: convertedAmountExpression(db, table, accountCurrency, to,
        attributeLinked: attributeLinked),
    factor: 1
  );
}
