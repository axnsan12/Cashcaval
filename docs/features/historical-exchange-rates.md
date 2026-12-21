# Historical exchange rates

Status: plan. Milestone M4 (Cashcaval's own features), build step 2 in
[README.md](README.md#build-order). Mockups:
[mockups/historical-exchange-rates.html](mockups/historical-exchange-rates.html), screens 1–9.

Paths are relative to `budget/lib/` unless they start with `docs/` or `test/`. Exchange rates and
amounts in this file are invented, chosen to be easy to check by hand. Schema version numbers in this
plan are placeholders: versions are assigned in build order when each step merges
([README.md](README.md#build-order)). This plan adds no log types.

## Goal

A user with accounts in more than one currency sees totals in the primary currency and budgets in
their own currency. Cashew converts every amount, old or new, at today's rate. When the rate moves,
last year's holiday budget, last March's spending and the History periods all change, although nothing
happened to them.

With historical rates, money that was spent or received (a flow) converts at the rate of the day it
happened. Money that is held (a balance) converts at the rate of the day it is valued on: today for
net worth and account totals, and each point's date on the net worth graph. A budget counts in its
own currency. Last March's totals stay what they were in March.

### User stories

1. A user's primary currency is RON and they have a EUR card. A EUR purchase from March 2025 counts in
   the 2025 totals at the rate of March 3, 2025, not at today's rate.
2. A user's past budgets keep their results. A budget that ended under its limit does not go over it
   next year because the euro got stronger.
3. A holiday budget the user set in euros shows euros: "Holiday 2025: 200.00 of 300.00 EUR". What the
   user paid from their RON account counts in euros at the rate of each day.
4. On a EUR transaction the user sees the converted amount and the rate that produced it, with its
   date.
5. A user pays a 497.30 RON bill with their EUR card and the bank takes 100.00 EUR. The user enters the
   RON price, and Cashcaval counts the purchase as 497.30 RON instead of converting 100.00 EUR at the rate
   of the day.
6. When the user's bank statement shows both the amount in another currency and what it booked, Cashcaval
   fills in that rate, marked "from statement". The user can still change it.
7. On a budget the user can see how its total was converted: per currency, the rates used, and what
   today's rate would have given.
8. The net worth graph ends at today's net worth, and each earlier point shows what the user's accounts
   were worth on that day.
9. A custom rate the user sets today does not rewrite last year's totals.
10. The user can turn this off and go back to today's rate for everything.

### What Cashew does today

- One map of today's rates, `cachedCurrencyExchange` in the settings JSON: units of each currency per
  US dollar, from `cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@latest/v1/currencies/usd.min.json`
  (`getExchangeRates` in `struct/currencyFunctions.dart`, called on start from `runAllCloudFunctions`).
- User overrides per currency, `customCurrencyAmounts`, set on the Exchange Rates page, in the same
  units per US dollar.
- Every conversion goes through `amountRatioToPrimaryCurrency` with those two maps. Totals run one
  `SUM(amount)` per account and multiply each sum by its account's ratio (`watchTotalOfBudget`,
  `watchTotalSpentInEachCategoryInTimeRangeFromCategories`, `watchTotalWithCountOfWallet` and about 20
  more in `database/tables.dart`). Lists convert each row the same way (`transactionEntries.dart`,
  `TransactionEntryAmount`, `homePageLineGraph.dart`).
- A budget's limit is in the currency of its account (`budgets.wallet_fk`), but budget screens show
  everything in the primary currency: the limit converts at today's rate
  (`budgetAmountToPrimaryCurrency`, and its siblings for goals and category limits).
- The home line graph with cumulative spending on and all transactions shown draws the running net
  total: the balance before the graph's start plus each day's flows, all at today's rate
  (`calculatePoints` in `pages/homePage/homePageLineGraph.dart`).
- A transfer's rate is the ratio of its two legs' amounts, which Cashcaval already stores.

## The model in one paragraph

A new Cashcaval table, `exchange_rates`, caches one row per currency per day: units of that currency per
US dollar on that day, as the same API publishes in dated snapshots. Three new nullable columns on
`transactions` hold a rate fixed for one transaction: `exchange_rate`, `exchange_rate_currency`, and
`exchange_rate_origin`, which says whether the user or a bank statement set it. A setting,
`exchangeRatesByDate`, on by default, turns the feature on. Every total that sums flows converts each
transaction at the rate of the day it counts on, inside the SQL query, so totals stay streams that
update when rates arrive. A budget sums into its own currency the same way. Balances keep today's
rate, and the net worth graph values the balances at each point's date.

Why a table of daily rates rather than a rate stored on every transaction:

- Imported Cashew data has years of transactions without rates. A table can be filled for them after
  the fact; per-transaction columns would need a write to every row.
- One snapshot per day serves every transaction of that day in every currency.
- Rates per US dollar give any pair on any day. Budgets in their own currency need pairs other than
  "to the primary currency", and the primary currency can change.

The per-transaction columns exist only for a rate known better than the market rate: one the user
enters, or one a bank statement gives.

## Rules

1. **Flows** convert at the rate of the day they count on: income and expenses in the Summary,
   category breakdowns, History periods, spending and income graphs, list day totals, and the
   converted amount shown on a row. "The day they count on" is the transaction's own date, or, with
   linked transactions counting with their purchase, the purchase's date
   ([linked-transactions.md](linked-transactions.md#calculations)).
2. **Balances** convert at today's rate: account totals, net worth, the account list, goal and loan
   progress. A balance is worth what it can buy today. The net worth graph values each point the same
   way at that point's date (rule 8).
3. **Budgets** count in their own currency, the currency of the budget's account (`budgets.wallet_fk`).
   The limit is in that currency and never converts. Spending in other currencies converts into it at
   the rate of the day it counts on. A category limit in another currency converts at the rate of the
   period's last day, or today's for the current period. A budget in the primary currency is like any
   other flow total.
4. **A fixed rate** on a transaction always wins over the day's rate and over a custom rate. It is
   stored as "1 unit of the account's currency = `exchange_rate` units of `exchange_rate_currency`".
   When `exchange_rate_currency` is the currency of the total, the amount converts with it directly;
   otherwise it converts onward at the day's rate from `exchange_rate_currency`. Fixed rates apply
   wherever a transaction converts on its own (rules 1 and 3); balances convert as a whole and do not
   use them. A rate the user set is never overwritten. A rate from a statement is replaced by a newer
   statement rate ([Rates from statements](#rates-from-statements)).
5. **Missing days.** The rate of a day is the cached snapshot of that day, else of the nearest earlier
   day, else of the nearest later day, else today's rate. Days before 2024-03-02, the first snapshot,
   therefore use the earliest available rate; no second source fills them. A total that used anything
   but the exact day is marked approximate.
6. **Custom rates** apply from the day they are set. Each change on the Exchange Rates page is
   recorded with its day. A day on or after a change uses that change's value, and earlier days use
   their dated rates. Removing a custom rate is a change back to dated rates from that day. A currency
   the API does not know has no dated rates: each custom value applies from its day, and the earliest
   one also covers the days before it.
7. **Same currency.** An amount already in the currency of a total never converts, and a fixed rate on
   it is not used there. Transfers keep both legs' amounts; each leg converts on its own like any
   flow, and transfers stay out of spending totals as in Cashew.
8. **The net worth graph** is the home line graph while it shows the running net total with past
   amounts included. At each point it draws the balance of each currency on that point's date,
   converted at that date's rate, so it ends exactly at today's net worth. Graphs of spending or
   income only, daily values, and a running total that ignores past amounts accumulate flows at their
   days' rates (rule 1).

For one amount, the order is: a fixed rate, then a custom value in force that day, then the snapshot
of that day, the nearest earlier snapshot, the nearest later one, and today's rate.

With `exchangeRatesByDate` off, every conversion uses today's rate as in Cashew, and fixed rates are
ignored. Budgets still count in their own currency, converting other currencies at today's rate.

## Rate source

- **Dated snapshots** of the API Cashcaval already uses:
  `https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@<YYYY-MM-DD>/v1/currencies/usd.min.json`,
  with the fallback `https://<YYYY-MM-DD>.currency-api.pages.dev/v1/currencies/usd.min.json` that the
  API's README asks clients to use. One file per day holds every currency. The format is the one
  `getExchangeRates` already parses (`{"date": …, "usd": {code: rate}}`).
- **History starts on 2024-03-02.** The jsdelivr package lists dated versions from that day on, and
  `2024-03-02` serves rates. Older dates have no snapshot; rule 5 uses the 2024-03-02 snapshot for
  them and marks the totals approximate. No second source fills older dates (decision 2).
- **A custom rates endpoint** set by the user (`ExchangeRateSource.customEndpoint`) gives today's
  rates only. With one set, today's row comes from it and past days still come from the snapshots.
- No key, no account, no user data in the request: the URL holds only a date.

### What gets fetched

- **Currencies in use**: the currencies of all accounts (archived ones too), the primary currency, and
  every `exchange_rate_currency` in use. Only those are stored, so the table stays small. A snapshot
  holds about 340 fiat and crypto codes; storing all of them would grow the table about 80 times for a
  user with four currencies.
- **Days needed** (local dates):
  - days of transactions in accounts whose currency is not the primary one;
  - days of transactions with a fixed rate in a currency other than the primary one, for the onward
    conversion;
  - inside the periods of each budget not in the primary currency, days of transactions in accounts
    whose currency differs from the budget's;
  - the last days of past budget periods that have a category limit in another currency;
  - the last day of each month since the first transaction in another currency, for the net worth
    graph.
- **When**: on start, after today's rates, at most 60 missing days per start, newest first. The
  Exchange Rates page offers the full download with its size. Four requests at a time; a failed day is
  retried on a later start. Today's fetch also writes today's row.
- **When a new currency appears** (a new account, a changed primary currency, a budget in a new
  currency), the days already cached are fetched again for it in the background.

Size: a snapshot file is about 8 KB (the 2025-03-03 file has about 340 codes). Three years of
foreign-currency days, up to about 1,000 files, is about 8 MB before compression. That is why the
background job is capped and the full download states its size first. The table itself is small: 4
currencies × 1,000 days = 4,000 rows.

## UX

### Exchange Rates page (screens 1, 2)

The page (`pages/exchangeRatesPage.dart`) gets a card at the top, "Rates by Date":

- Switch "Convert past amounts at the rate of their date" (`exchangeRatesByDate`), on by default.
- Status line: "Rates for 300 of 430 days · 112 to download · 18 days before March 2024 use the
  earliest rate".
- Button "Download 112 Days (about 1 MB)" while downloadable days are missing. During the download
  (screen 2) it becomes a progress bar "Downloading rates · 40 of 112 days" with Cancel.
- Source line: "Daily rates from the free currency API, published since March 2, 2024."

The currency list below shows today's rates and the custom overrides. A custom value shows the day it
applies from ("custom · from Nov 2, 2026"), and its dialog says "Applies from today. Earlier days keep
their rates." (rule 6).

### After the update: a one-time card (screen 9)

The first time the database holds transactions in another currency dated before today, the home page
shows a card once:

- Title "Rates by Date". Text: "Past totals in other currencies use the rate of each transaction's
  day, and budgets show in their own currency. Account balances don't change." A blue "Exchange Rates"
  link at the end of the text opens the page; an OK button dismisses the card.
- OK sets `exchangeRatesByDateExplained`. A restored Cashew backup brings its own settings, which lack
  the key, so the card also shows after a Cashew import into Cashcaval.

### A transaction in another currency (screens 3, 4, 8)

On the add page, for an account whose currency is not the primary one, the line under the amount
reads:

- "≈ 495.00 RON · 1 EUR = 4.9500 RON on Mar 3, 2025" for the rate of the day;
- "497.30 RON · fixed rate, 1 EUR = 4.9730 RON" for a rate the user set;
- "497.30 RON · statement rate, 1 EUR = 4.9730 RON" for a rate from a statement;
- "≈ 99.40 RON · rate of Mar 2, 2024 (earliest available)" in amber when rule 5 used another day.

The line follows the date chip: changing the date changes the rate of the day.

On a transaction in the primary currency the line appears only when it has a fixed rate. Such a rate
comes from a statement, and the user may edit it afterwards: "20.00 EUR · statement rate, 1 EUR =
5.0900 RON" (screen 8). Such a rate changes
nothing in totals in the primary currency. It makes budgets in the rate's currency exact, and it stays
right if the primary currency changes. Entering one by hand is out of scope.

A tap opens the **Exchange Rate** sheet (screens 4 and 8):

- Title "Exchange Rate", subtitle "For this transaction".
- Two choices:
  - "Rate of the day": the rate, its date and its source; "earliest available" or "nearest available"
    when it is not the exact day.
  - "Fixed rate": two linked fields, "1 EUR =" rate "RON", and "Amount in RON". Typing one fills the
    other. The amount is the usual case: the receipt or the statement shows the price in the other
    currency. A rate from a statement carries a "from statement" tag and the note "Filled in from the
    amounts your bank booked. If you change it, statements leave it alone."
- A rate shows as 1 unit of the currency that is not the primary one: "1 EUR = 4.9730 RON" on a EUR
  transaction, and "1 EUR = 5.0900 RON" on a RON transaction whose stored rate is 0.19646 EUR per RON.
  Between two currencies that are both not the primary one, it shows as stored.
- "Counts in totals as −497.30 RON". On a transaction in the primary currency, a second line gives the
  amount in the rate's currency: "In EUR budgets −20.00 EUR".
- Buttons "Use Rate of the Day" and "Set". Set stores the rate with origin `user`. Use Rate of the Day
  clears the rate and stores origin `user` with no rate, so a later statement does not write one.
- A composite transaction shows the line once, under its total; its items share the rate (composite
  plan, step 3).

### Budgets in their own currency (screens 5, 6)

A budget's currency is the currency of its account, chosen on the add budget page as in Cashew. Every
budget screen shows the budget's amounts in that currency: the budget card on Home and on the Budgets
page, the budget page (total, bar, amount left, category pie and list, line graph, day totals of its
transactions), Past Budgets, the category limits editor, and the home screen widget. "Holiday 2025"
reads "200.00 of 300.00 EUR" with "100.00 EUR left".

- On the budget page, a row in another currency shows under its name what it adds to the budget:
  "≈ 30.00 € at 4.9500" for the rate of the day, "20.00 € · statement rate" for a fixed rate.
  Day banners sum in the budget's currency.
- A category limit in another currency shows converted, with the rate's date in the explanation sheet:
  "Dining limit 500.00 RON at the rate of Dec 31, 2025 = 98.43 EUR".
- A budget in the primary currency looks as in Cashew; its rows in other currencies convert at their
  days' rates.

### How a total was converted (screens 5, 6)

When a budget or a Summary period contains amounts in a currency other than the total's, an ⓘ sits
next to the total. It opens the sheet "How This Total Is Converted":

- One card per currency. For the Holiday 2025 budget in EUR: "EUR 150.00", "2 transactions in the
  budget's currency"; then "RON 250.30 → 50.00 EUR", "1 at the rate of its day (4.9500) · 1 at a
  statement rate (5.0900)". For a 2025 Summary in RON: "EUR 150.00 → 747.50 RON", "2 transactions ·
  rates of their days, 4.9500 to 5.0500", then "RON 1,200.00".
- The total ("Spent 200.00 EUR") and, for a budget, its limit ("Limit 300.00 EUR").
- "At today's rate (5.1000)" in a muted line: the total at today's rates without fixed rates, which is
  what the switch off gives. For Holiday 2025: 199.08 EUR.
- A category limit in another currency, with the rate and its date (rule 3).
- An amber line when rule 5 applied: "3 transactions use the nearest available rate."

The ⓘ is hidden when everything is in the total's currency.

### An approximate total (screen 7)

A transaction dated before March 2, 2024, or on a day not fetched yet, shows the amber rate line.
Totals that include it are marked approximate: the ⓘ next to them is amber, and the sheet starts the
total with "≈" and counts the transactions. Nothing blocks: the earliest rate is better than today's.
The amber card on the transaction offers a blue "Set a fixed rate" link at the end of its text.

### The net worth graph (screen 9)

- The home line graph draws balances at each point's date (rule 8) while it shows the running net
  total with past amounts: cumulative spending on, all transactions rather than income or spending
  only, and past amounts not ignored. Its last point equals the net worth at today's rate of the
  accounts the graph covers.
- A tap on a point shows its date and value: "Dec 31, 2025 · 13,064.00 RON".
- Points stay where Cashew puts them: days with transactions, the start and the end. A rate change on
  a day between them shows at the next point.
- Spending and income graphs and budget graphs accumulate flows at their days' rates, budget graphs
  in the budget's currency.

### Lists, search, selection

- Row amounts stay in the account's currency. Where a row shows a converted amount, it uses the day's
  rate or the fixed rate: in the primary currency, or in the budget's currency on a budget page.
- Day totals in lists use each row's day; month headers sum them.
- The selection bar's total uses each selected row's day.

## Data model

### Table and columns (Drift)

```dart
// Daily exchange rates, cached from the dated snapshots of the currency API: units of `currency` per
// US dollar on `day`. A local cache: it is in backups, and a device copies rows it lacks from the
// shared sync database, but no delete or update logs track it.
@DataClassName('DatedExchangeRate')
class ExchangeRates extends Table {
  // Lower-case code, as in wallets.currency.
  TextColumn get currency => text()();
  // The snapshot's date, YYYY-MM-DD.
  TextColumn get day => text().withLength(min: 10, max: 10)();
  RealColumn get unitsPerUsd => real()();
  IntColumn get source => intEnum<ExchangeRateSource>()();

  @override
  Set<Column> get primaryKey => {currency, day};
}

// Stored by index in exchange_rates.source. Append only.
enum ExchangeRateSource { snapshot, customEndpoint }
```

On `Transactions`:

```dart
  // Cashcaval: a rate fixed for this transaction: 1 unit of the account's currency equals
  // exchangeRate units of exchangeRateCurrency. Null uses the rate of the day.
  RealColumn get exchangeRate => real().nullable()();
  TextColumn get exchangeRateCurrency => text().nullable()();
  // Who set the fixed rate. `user` with no rate means the user chose the rate of the day, and
  // statements leave the row alone. A rate with no origin counts as the user's.
  IntColumn get exchangeRateOrigin => intEnum<FixedRateOrigin>().nullable()();
```

```dart
// Stored by index in transactions.exchange_rate_origin. Append only.
enum FixedRateOrigin { user, statement }
```

`setFixedRate` in `struct/exchangeRateHistory.dart` is the one writer of the three columns. The three
columns are shared fields of a composite once composites exist; the composite step extends
`setFixedRate` so that a write to an item covers every item (composite plan, invariant 1).

Settings keys:

- `exchangeRatesByDate`, default `true` (decision 1).
- `exchangeRatesByDateExplained`, default `false`: set when the one-time card is dismissed.

The primary key index on (`currency`, `day`) serves the lookups below; no other index is needed.

Custom rates and their history live in K0's synced `custom_rates` table
([backup-and-sync.md §4.1](backup-and-sync.md#41-synced-tables-for-data-settings)): one row per
currency and day a value applies from, with `unitsPerUsd` (`null` marks a removal). K0 moves Cashew's
`customCurrencyAmounts` into it, dated the day of the move, on upgrade and after an import.

### Schema version and migration

- This plan uses **1000**, the first Cashcaval version, because the build order puts it first. The number
  is a placeholder (see the top of this file).
- Step:

  ```dart
  from49To1000: (m, schema) async {
    await m.createTable(schema.exchangeRates);
    await m.addColumn(schema.transactions, schema.transactions.exchangeRate);
    await m.addColumn(schema.transactions, schema.transactions.exchangeRateCurrency);
    await m.addColumn(schema.transactions, schema.transactions.exchangeRateOrigin);
  },
  ```

- After the migration, today's `cachedCurrencyExchange` map is written as today's row for the
  currencies in use, so the table is never empty.

### Backups, exports and Cashew files

Cashcaval reads Cashew's exports, round-trips its own, and writes Cashew's format only through the
separate "Export to Cashew" action. Nothing else has to stay Cashew-compatible.

- **Cashew files** (backups up to schema 49, Cashew CSV files) have no dated or fixed rates. After the
  import the background job fetches the days needed. Until then totals use the nearest cached day or
  today's rate (rule 5), so they start at Cashew's values and move to dated values as days arrive.
  Custom values from the file count as set on the day of the import. The one-time card explains the
  change; balances do not move.
- **Cashcaval backups** keep the table and the three columns, so a restored backup shows the same totals
  offline.
- **Cashcaval's CSV export** adds `exchange rate`, `exchange rate currency` and `exchange rate origin` at
  the end, filled only where set. Cashcaval's CSV import reads them back. The cache is not in the CSV, and
  neither is the amount in the primary currency, which depends on the primary currency.
- **Export to Cashew** (the transform of shared step K0) drops `exchange_rates` and the three columns.
  A fixed rate is folded into the note: a line "Fixed rate: 1 EUR = 4.9730 RON" or "Statement rate:
  1 EUR = 5.0900 RON" is appended, written as the sheet shows it, and the note is cut to 500
  characters. A row with origin `user` and no rate adds nothing. Budgets keep their account, so Cashew
  shows them in the primary currency at today's rate again. The export popup says that Cashew converts
  everything at today's rate.

### Sync

- The three transaction columns travel with the row.
- `exchange_rates` is not in `syncedTables`: it has no modified time and no delete logs, and a
  snapshot's values never change. After `mergeSharedDatabase`, `SharedSync.run` copies the rows the
  local table lacks from the shared database (`INSERT OR IGNORE`). One device's download fills the
  others, and the uploaded database carries the union. It does not count as a local change, so it
  never triggers an upload on its own. The cache stays outside the table registry (decision 7).
- `exchangeRatesByDate` is a normal settings key, restored with the other settings on a device's
  first sync. Custom rates sync as rows of `custom_rates`, so every device converts with the same
  custom rates.

## Calculations

### Formulas

For an amount `a` in currency `C` that counts on day `d`, converted into the currency `T` of a total
(the primary currency `P`, or a budget's currency), with `u(X, d)` the units of `X` per US dollar on
day `d` after rules 5 and 6:

- rate of the day: `r(C → T, d) = u(T, d) / u(C, d)`, and `r(T → T, d) = 1`;
- converted amount: `a × r(C → T, d)`, which is `a` when `C = T`;
- with a fixed rate `f` to currency `F`, when `C ≠ T`: `a × f × r(F → T, d)`;
- a point of the net worth graph on day `D`: `Σ over currencies C of B(C, D) × r(C → P, D)`, where
  `B(C, D)` is the sum of all amounts in accounts in `C` up to the end of `D`.

### In SQL

Totals stay streams, so the conversion happens in the query. The per-account loop of Cashew's queries
stays; each flow query takes the currency of its total, `to`, which is the primary currency except in
budget queries. For an account in currency `C`, the sum is `SUM(amount)` when `C` is `to`, and
otherwise:

```dart
// Returns units of `currency` per US dollar on `day`. A custom value in force on that day wins;
// else that day's snapshot, else the nearest earlier day's, else the nearest later day's, else
// today's rate.
Expression<double> unitsPerUsdOn(String currency, Expression<String> day) {
  Expression<double> nearest({required bool earlier}) =>
      subqueryExpression<double>(selectOnly(exchangeRates)
        ..addColumns([exchangeRates.unitsPerUsd])
        ..where(exchangeRates.currency.equals(currency) &
            (earlier
                ? exchangeRates.day.isSmallerOrEqual(day)
                : exchangeRates.day.isBiggerThan(day)))
        ..orderBy([
          OrderingTerm(
              expression: exchangeRates.day,
              mode: earlier ? OrderingMode.desc : OrderingMode.asc)
        ])
        ..limit(1));
  Expression<double> dated = coalesce([
    nearest(earlier: true),
    nearest(earlier: false),
    Constant(getCurrencyExchangeRate(currency)),
  ]);
  // Newest first. A null value is a removal: dated rates from that day.
  List<CustomRateChange> changes = customRateChanges(currency);
  if (changes.isEmpty) return dated;
  return CaseWhenExpression(
    cases: [
      for (CustomRateChange change in changes)
        CaseWhen(day.isBiggerOrEqualValue(change.from),
            then: change.unitsPerUsd == null
                ? dated
                : Constant(change.unitsPerUsd!)),
    ],
    orElse: hasSnapshots(currency) ? dated : Constant(changes.last.unitsPerUsd ?? 1.0),
  );
}

// Returns the rate from `from` to `to` on `day`.
Expression<double> rateExpr(String from, String to, Expression<String> day) =>
    from == to
        ? const Constant(1.0)
        : unitsPerUsdOn(to, day) / unitsPerUsdOn(from, day);

// Returns the amount of each row converted to `to` on the day it counts on. Callers skip accounts
// whose currency is `to`: their sum is SUM(amount), and a fixed rate on them is not used.
Expression<double> convertedAmount(
    $TransactionsTable tbl, String accountCurrency, String to) {
  Expression<String> day = localDayOf(countsOnDate(tbl));
  return tbl.amount *
      CaseWhenExpression(
        cases: [
          CaseWhen(tbl.exchangeRate.isNotNull(),
              then: tbl.exchangeRate * fixedRateOnward(tbl, to, day)),
        ],
        orElse: rateExpr(accountCurrency, to, day),
      );
}
```

- `localDayOf` is `date(<seconds>, 'unixepoch', 'localtime')`, the date the user sees.
- `countsOnDate` comes from linked transactions (build step 4); until that step it is
  `tbl.dateCreated`.
- `fixedRateOnward` is 1 when `exchange_rate_currency` is `to`; otherwise a `CASE` over the currencies
  in use picks `rateExpr(that currency, to, day)`. The common cases, a fixed rate to the primary
  currency in a primary-currency total and a statement rate to a budget's currency in that budget,
  need no subquery.
- `customRateChanges` reads `custom_rates`; `hasSnapshots` is false for a currency the API does not
  know. A change to `custom_rates` rebuilds the streams, since drift watches the table.
- The query sums `convertedAmount(...)` instead of `amount`, and the `× amountRatioToPrimaryCurrency`
  in `.map` goes away for those queries. With `exchangeRatesByDate` off, the sum stays `SUM(amount)`
  and `.map` multiplies by today's ratio from `C` to `to` (`amountRatioFromToCurrency`).
- Balance queries keep `SUM(amount) × today's ratio`.
- Drift adds a subquery's tables to the tables a stream watches, so a stream re-runs when rates are
  inserted. FX4 checks this with a test; if it does not hold, the queries pass `readsFrom` explicitly.

### Budgets in their own currency

- Budget queries pass the budget's currency as `to`: `watchTotalOfBudget`, the category totals of the
  budget page (`watchTotalSpentInEachCategoryInTimeRangeFromCategories` with a budget), the totals of
  past periods, and the budget's line graph points.
- A row in an account in the budget's currency adds its amount as it is. A row in the primary currency
  inside a EUR budget converts at `r(RON → EUR, d)`, unless it has a fixed rate (rule 4).
- The limit needs no conversion. Budget screens do not call `budgetAmountToPrimaryCurrency`; they
  format the limit and the totals with the budget's currency.
- A category limit in another currency converts with `rateOn(lastDay, limitCurrency, budgetCurrency)`,
  where `lastDay` is the period's last day, or today for the current period.

### The net worth graph

- `calculatePoints` gains a net worth mode, chosen when the graph shows the running net total with past
  amounts (rule 8). Other graphs keep converting each transaction at its day's rate.
- Inputs: the balance of each currency before the graph's start, from one grouped query (`SUM(amount)`
  per account currency over the accounts the graph covers), instead of the single converted sum of
  `getTotalBeforeStartDateInTimeRangeFromCategories`; the transactions in the range, which the graph
  already loads; and `DatedRates`.
- One pass in date order keeps a running balance per currency. Each point is the sum of every
  currency's running balance times that day's rate to the primary currency; the primary currency's
  balance adds as it is. Fixed rates are not used (rule 4).
- Cost: the pass is linear in the transactions, as in Cashew. The rate lookups are points × foreign
  currencies in an in-memory sorted map; the graph thins to about 500 points, so three foreign
  currencies make about 1,500 lookups, small next to reading the transactions. There is no query per
  point.
- A point on a day without a cached rate uses the nearest cached day (rule 5) and does not mark the
  graph approximate. The month ends in the days needed keep that within a month.
- Today's point uses today's row, so it equals net worth.

### In memory

Widgets that convert one amount (a row, the add page, list day totals, the selection total, the line
graph's points, which are computed in an isolate) use `DatedRates`, an in-memory copy of the table:
`Map<String, SplayTreeMap<String, double>>`, plus the custom history. Its `unitsPerUsdOn(currency,
day)` implements rules 5 and 6, and `rateOn(day, from, to)` gives the rate between two currencies on
a day. A `StreamProvider<DatedRates>` (next to `AllWallets` in `widgets/watchAllWallets.dart`) reloads
it when the table or the custom history changes. It is plain data, so it passes to the line graph's
isolate with the settings map.

### Worked examples

Primary currency RON, a EUR card, and a RON account, "Current". Invented snapshot values:

| Day | u(EUR) | u(RON) | 1 EUR in RON |
|---|---|---|---|
| 2024-03-02 (first snapshot) | 0.9200 | 4.5724 | 4.9700 |
| 2025-03-03 | 0.9200 | 4.5540 | 4.9500 |
| 2025-06-10 | 0.9000 | 4.5450 | 5.0500 |
| 2025-12-31 | 0.9000 | 4.5720 | 5.0800 |
| today, 2026-12-14 | 0.9000 | 4.5900 | 5.1000 |

Check: 4.5540 / 0.9200 = 4.9500.

**1. Spending in 2025.** March 3: Museum tickets, −100.00 EUR. June 10: Seaside dinner, −50.00 EUR.
RON spending in the same year: −1,200.00.

| | By date | At today's rate |
|---|---|---|
| March 3, −100.00 EUR | −495.00 | −510.00 |
| June 10, −50.00 EUR | −252.50 | −255.00 |
| RON transactions | −1,200.00 | −1,200.00 |
| **2025 spending** | **−1,947.50** | **−1,965.00** |

The 2025 total stays put when the euro moves.

**2. A fixed rate.** The museum priced the tickets at 497.30 RON, and the bank took 100.00 EUR from the
EUR card. The user enters "Amount in RON 497.30". Cashcaval stores `exchange_rate = 4.9730`,
`exchange_rate_currency = "ron"`, origin `user`. The purchase counts −497.30 RON, and 2025 spending
becomes −1,947.50 + 495.00 − 497.30 = −1,949.80.

**3. A budget in euros.** "Holiday 2025", a yearly 2025 budget of 300.00 EUR over all accounts,
counts four transactions:

| Transaction | Amount | Rate used | In EUR |
|---|---|---|---|
| March 3, Museum tickets, EUR card | −100.00 EUR | none: the budget's currency | −100.00 |
| March 3, Intercity train, Current | −148.50 RON | day, 4.9500 | −30.00 |
| June 10, Seaside dinner, EUR card | −50.00 EUR | none | −50.00 |
| June 10, Boat trip, Current | −101.80 RON | statement, 5.0900 (example 4) | −20.00 |
| **Spent** | | | **−200.00** |

The budget reads "200.00 of 300.00 EUR", 100.00 EUR left. The museum tickets' fixed rate to RON is not
used: the amount is already in EUR (rule 7). At the rate of the day, the boat trip would count
101.80 / 5.0500 = 20.16 EUR. At today's rate without fixed rates, the RON rows would count
250.30 / 5.1000 = 49.08 EUR, and the budget would read 199.08 of 300.00, drifting every day.

**4. A statement rate.** The boat trip was 20.00 EUR, paid abroad with the Current account's card. The
bank's row gives booked −101.80 RON and original −20.00 EUR. External-account matching calls
`applyStatementRate`, which stores `exchange_rate = 20.00 / 101.80 = 0.196464…` (unrounded),
`exchange_rate_currency = "eur"`, origin `statement`. RON totals count −101.80, as before the call. The
EUR budget counts −101.80 × 0.196464… = −20.00 EUR. The sheet shows 1 EUR = 101.80 / 20.00 = 5.0900
RON, 0.8 % from the day's 5.0500, well inside the plausibility bound. Had the user set a rate on the
boat trip, or chosen the rate of the day, the call would return `keptUserRate` and write nothing.

**5. A balance and the net worth graph.** Today the EUR card holds 1,000.00 EUR and Current 12,000.00
RON. Net worth counts 12,000.00 + 1,000.00 × 5.1000 = 17,100.00 RON. On 2025-12-31 the card held 800.00
EUR and Current 9,000.00 RON, so the graph's point for that day is 9,000.00 + 800.00 × 5.0800 =
13,064.00, and its last point is 17,100.00, today's net worth.

Accumulating flows instead would drift: if the card's 800.00 EUR arrived on 2025-06-10 (5.0500,
4,040.00 RON) and the other 200.00 EUR today (1,020.00 RON), the line would end at 17,060.00, 40.00
below net worth, which is the gain on 800.00 EUR from 5.0500 to 5.1000. Its Dec 31 point would be
13,040.00 instead of 13,064.00.

**6. Before the first snapshot.** January 15, 2024: −20.00 EUR. No snapshot exists, so rule 5 takes
the earliest one, 2024-03-02: 4.9700, giving −99.40 RON, marked approximate.

**7. A linked refund.** March 28, 2025 purchase of −100.00 EUR; refund +100.00 EUR on April 3, 2025.
With linked rows counting with their purchase, the refund converts at March 28's rate, and the pair
nets to 0.00 RON in March (linked plan, example 5).

**8. A custom rate.** In a variant of these examples, the user sets a custom EUR value of 0.8500 units
per US dollar on November 2, 2026. With u(RON) = 4.5900 that day and after, 1 EUR = 5.4000 RON from
November 2, and −10.00 EUR on November 10, 2026 counts −54.00 RON. The 2025 totals of example 1 do not
change. Removing the custom value on December 1 returns the days from December 1 to dated rates; the
November days keep 5.4000.

## Rates from statements

When a statement or a bank row gives both the original and the booked amount of a payment, external
account matching ([external-accounts.md](external-accounts.md)) writes the bank's exact rate onto the
mapped Cashcaval transaction as a fixed rate with origin `statement`. It stays editable in the sheet.

Interface, in `struct/exchangeRateHistory.dart`:

```dart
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

// Writes the rate of `amounts` on the transaction as a fixed rate from a statement. For a
// composite, pass any of its items: the write covers every item.
Future<StatementRateResult> applyStatementRate(
    String transactionPk, StatementAmounts amounts);

// Removes a fixed rate that came from a statement. Leaves a rate the user set. Returns whether it
// changed the row.
Future<bool> clearStatementRate(String transactionPk);
```

- The rate is `originalAmount / bookedAmount`, stored unrounded, so the amount times the rate gives
  the original amount exactly. `exchange_rate_currency` is the original currency.
- **Precedence.** Origin `user`, with or without a rate, is never overwritten: the call returns
  `keptUserRate`. A rate without an origin counts as the user's. With no origin and no rate, or with
  origin `statement`, the call writes.
- It writes whatever the account's currency, the primary currency included (example 4), and whatever
  `exchangeRatesByDate` is; with the setting off, fixed rates are ignored until it is on again.
- **Plausibility.** The rate is compared with `rateOn(day, accountCurrency, originalCurrency)` for the
  transaction's day. More than 10 % apart is more likely a parsing error than a bank's margin, so the
  call writes nothing and returns `implausible`.
- One database transaction, with a fresh `date_time_modified`, so the rate syncs like any edit.

What the external accounts plan does with it (its EA5 milestone):

- Calls `applyStatementRate` when a mapping is confirmed, created or made automatically, and when the
  merged amounts of a mapped external transaction change, such as a booked row replacing a pending
  one.
- Passes only amounts from a statement, a booked bank row or an API row. Pending rows, notifications
  and scans can still change, so they do not set rates.
- For a composite entry (`c:<pk>`), passes any one of its items.
- Calls `clearStatementRate` when the mapping is removed (Undo, Not this, unlinking).

## Interfaces with other features

- **External accounts.** `applyStatementRate` and `clearStatementRate` above. Soft currency matches
  (external plan §7.2.1) use `DatedRates.rateOn(day, from, to)`.
- **Composite transactions** (build step 3, after this one). The three rate columns are shared fields
  of a composite. The composite step extends `setFixedRate` so a write to an item covers every item,
  and shows the rate line once under a composite's total. A paired leg in another currency keeps its
  own amount, as a transfer's legs do.
- **Linked transactions** (build step 4). A linked row converts at the rate of `countsOnDate`, its
  purchase's date when it counts with the purchase.

## Code plan

### FX1 — Schema

- `ExchangeRates`, `ExchangeRateSource`, the three columns, `FixedRateOrigin`; settings keys
  `exchangeRatesByDate`, `exchangeRatesByDateExplained`. Custom rates come from K0's `custom_rates`.
- Migration, dumps, regenerated schema code; seeding today's row after the migration.
- The Export to Cashew transform (K0 hook): drop the table and columns, fold fixed rates into the note.
- Tests: `test/migration_test.dart` 49 → 1000 (placeholder) with data kept; the seeded row; a Cashcaval
  backup keeps the table and the three columns; Export to Cashew holds neither, and a fixed-rate row's
  note ends with its rate line; a Cashew v49 fixture imports with null columns and dated custom
  values.

### FX2 — Fetching

New `struct/exchangeRateHistory.dart`:

- `currenciesInUse(db)`, `daysNeeded(db, primary)`, `missingDays(db)`.
- `fetchSnapshot(day, {http.Client client})` with the fallback URL; `storeSnapshot(day, rates,
  currencies)`.
- `backfill({int maxDays = 60, onProgress, shouldCancel})`, four at a time, newest first.
- `getExchangeRates` also writes today's row.
- Tests, with a fake `http.Client`: primary URL, fallback after a failure, a 404 for a day before the
  first snapshot (stored as nothing, no retry loop), the cap, cancel, only currencies in use stored.
  `daysNeeded` includes the RON days inside a EUR budget's periods and one day per month for the
  graph.

### FX3 — Rates in memory and fixed-rate writes

- `DatedRates` with `unitsPerUsdOn`, `rateOn(day, from, to)`, `isExact(currency, day)` and the custom
  history; the stream provider; optional `on:` date and `to:` currency in
  `amountRatioToPrimaryCurrency` and `amountRatioToPrimaryCurrencyGivenPk`, used only when the setting
  is on.
- `setFixedRate(transactionPk, rate, currency, origin)`, `applyStatementRate`, `clearStatementRate`.
- Tests: exact day, earlier, later, none; a custom value before and after its day, a removal, a
  currency the API does not know; primary currency; fixed rate to the total's currency and onward.
  Statement rates: written, unchanged, replaced by a newer statement rate, `keptUserRate` for a user
  rate and for origin `user` with no rate, `notApplicable`, `implausible`; `clearStatementRate`
  leaves a user rate.

### FX4 — Totals in SQL and budgets in their own currency

- `unitsPerUsdOn`, `rateExpr`, `convertedAmount`, `fixedRateOnward`, `localDayOf` in
  `database/tables.dart`.
- Change the flow queries and give them `to`: `watchTotalOfBudget`,
  `watchTotalSpentInEachCategoryInTimeRangeFromCategories`, `watchTotalWithCountOfWallet` (flow uses),
  the category limit totals, the Summary's income and expense totals, past budget periods. Balance
  queries keep `SUM(amount) × today's ratio`.
- Budget screens in the budget's currency: `pages/budgetPage.dart`, `widgets/budgetContainer.dart`,
  `pages/pastBudgetsPage.dart`, `pages/editBudgetLimitsPage.dart`, `widgets/categoryLimits.dart`,
  `widgets/categoryEntry.dart`, `struct/homeScreenWidgets.dart`. Category limits in another currency
  at the period's last day.
- Tests, in-memory database: examples 1, 2, 3 (with and without the statement rate) and 6 as
  fixtures; the stream re-runs after rates are inserted and after a custom value changes; setting off
  gives today's numbers, with budgets still in their own currency; an account in the primary currency
  is unaffected; a budget in the primary currency gives the same total as the Summary over its period.
- Performance check: 50,000 transactions in two foreign accounts, a yearly category breakdown under
  200 ms on the emulator. If it is slower, group by day in SQL and multiply in Dart with `DatedRates`
  instead, which keeps the same results.

### FX5 — Conversions in widgets and the net worth graph

- `transactionEntries.dart` day totals, `TransactionEntryAmount`, the selection total
  (`selectedTransactionsAppBar.dart`), the add page's converted line, `homePageLineGraph.dart`'s
  `calculatePoints` (with `DatedRates` and the target currency in `CalculatePointsParams`).
- The net worth mode: the per-currency starting balances query and the running balances in
  `calculatePoints`.
- Tests: `calculatePoints` with two days at different rates; the net worth mode on example 5 (the Dec
  31 point is 13,064.00, the last point 17,100.00, equal to net worth); with past amounts ignored it
  accumulates flows; a budget graph in EUR; a widget test for a row's converted amount.

### FX6 — UI

- The "Rates by Date" card and download flow on the Exchange Rates page; the custom value's start day
  and its dialog line.
- The rate line and the Exchange Rate sheet on the add page: rate of the day, user and statement
  rates, the primary-currency variant.
- The ⓘ and "How This Total Is Converted" sheet on the budget page and the Summary page
  (`pages/budgetPage.dart`, `pages/walletDetailsPage.dart`), fed by a query that returns per-currency
  sums, rate ranges, fixed-rate counts and an approximate count; the amber ⓘ.
- The one-time card on the home page.
- Translations (en, ro).
- Tests: widget tests for the sheet's two fields (rate ↔ amount), the "from statement" tag, an edit
  that turns a statement rate into a user rate, Use Rate of the Day storing origin `user`; the card's
  states; the explanation sheet for a EUR budget with RON spending and for a RON Summary; the home card
  shows once, and again after a Cashew import.

### FX7 — Sync of the cache

- Copy missing `exchange_rates` rows after the merge in `SharedSync.run`.
- Test in `test/shared_sync_test.dart`: device A downloads, device B receives the rows without an
  upload of its own.

### FX8 — CSV

- The three columns in `widgets/exportCSV.dart` and `widgets/importCSV.dart`.
- Tests: a Cashcaval CSV export → import round trip keeps user and statement rates; a Cashew CSV imports
  with null columns.

## Risks

- **Numbers change after the update.** Past totals in other currencies move to dated rates as days
  download, and budgets in another currency switch to that currency. The one-time card on the home
  page says why; balances do not change.
- **Query cost.** Each foreign-currency row runs up to four indexed subqueries; a budget in another
  currency adds them for its primary-currency rows. Fine for thousands of rows; FX4 measures 50,000
  and has a fallback.
- **History before March 2024** is approximate (rule 5). With no second source, these totals stay
  marked.
- **The API is a free third-party service** with no service level. The fallback host helps; the cache
  means a past day is fetched once. If the service disappears, cached days keep working and new days
  fall back to today's rate.
- **Data use.** A full backfill of three years downloads about 8 MB before compression; the start-up
  job is capped and the full download states its size first.
- **Two code paths** (SQL and `DatedRates`) must give the same numbers, custom history included. Both
  implement rules 5 and 6; one test feeds the same fixture to both.
- **Wrong statement rates.** A misparsed statement could write a wrong rate. The plausibility bound
  stops large errors; the "from statement" tag shows where a rate came from, and the user can change
  it.
- **Concurrent edits.** A statement rate written on one device and a user rate set on another in the
  same sync window merge as any edit of the row: the newer one wins. The tag shows which.
- **Time zones.** The day is the transaction's local date; the snapshots are dated by the API's day.
  At most one day off around midnight, which moves a rate by a fraction of a percent.

## Open questions

All nine are decided.

1. **Default.** **Decided:** on for everyone, including data imported from Cashew. A one-time card on
   the home page explains the change; balances do not change.
2. **Before March 2024.** **Decided:** no second source. Older dates use the earliest available rate,
   and totals that include them are marked approximate. Frankfurter is out of scope.
3. **Custom rates on past days.** **Decided:** a custom rate applies from the day it is set, and
   earlier days use their dated rates. A fixed rate on a single transaction always wins.
4. **Line graph.** **Decided:** each point of the net worth graph shows the balances converted at that
   point's date, so the line ends exactly at today's net worth. Income and expense graphs keep flows at
   their days' rates.
5. **Budgets in their own currency.** **Decided:** a budget is shown and computed in its own
   currency, with spending in other currencies converted at each transaction's day rate and fixed
   rates winning. Budgets in the primary currency behave as in Cashew, with dated rates.
6. **Fixed rates from external accounts.** **Decided:** when a statement or bank row gives both the
   original and the booked amount, matching writes the exact rate as a fixed rate marked "from
   statement", still editable. A rate the user set is never overwritten
   ([Rates from statements](#rates-from-statements)).
7. **Cache rows in sync.** **Decided:** cache rows travel in the shared sync database and merge as
   "insert missing", outside the table registry.
8. **Numbering.** **Decided:** schema versions and log types are assigned in build order when each
   step merges; the numbers in this plan are placeholders.
9. **Exports.** **Decided:** Cashcaval reads Cashew exports; Cashcaval's own backup and CSV round-trip the
   fixed-rate columns, and the backup also the cache. "Export to Cashew" drops both and folds each
   fixed rate into the note. Nothing else has to stay Cashew-compatible.

## Out of scope

- A second rate source for dates before 2024-03-02, such as Frankfurter.
- Cost-basis accounting for currency bought earlier (first in, first out).
- Entering an original amount by hand on a transaction in the primary currency (the receipt said EUR,
  the RON card was charged). Statement rates record it automatically. Composite receipt scans can scale
  items to the charged total instead.
- Rates more precise than one per day.
- Crypto price history beyond what the snapshots contain.
