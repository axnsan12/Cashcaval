# Historical exchange rates

Status: built. Mockups:
[mockups/historical-exchange-rates.html](mockups/historical-exchange-rates.html), screens 1–9.

Paths are relative to `budget/lib/` unless they start with `docs/` or `test/`. Exchange rates and
amounts in this file are invented, chosen to be easy to check by hand.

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
11. A user never has to ask for rates. They arrive on the first start, after an import, and while the app
    stays open, and the totals on screen follow.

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
   way at that point's date (rule 8). An account's own page shows its balance in the account's currency,
   with the converted one in a line below it ([An account's page](#an-accounts-page)).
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
   statement rate ([Rates from statements](#rates-from-statements)). A move to an account in another
   currency drops the rate, on the edit page, for selected transactions and when accounts are merged.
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

- **Today's rates** come from the newest snapshot, `@latest` at the same two addresses as the dated ones.
- **Dated snapshots** of the API Cashcaval already uses:
  `https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@<YYYY-MM-DD>/v1/currencies/usd.min.json`,
  with the fallback `https://<YYYY-MM-DD>.currency-api.pages.dev/v1/currencies/usd.min.json` that the
  API's README asks clients to use. One file per day holds every currency, as
  `{"date": …, "usd": {code: rate}}`.
- **History starts on 2024-03-02.** The jsdelivr package lists dated versions from that day on, and
  `2024-03-02` serves rates. Older dates have no snapshot; rule 5 uses the 2024-03-02 snapshot for
  them and marks the totals approximate. No second source fills older dates (decision 2).
- **The history has gaps.** A few days were never published, such as 2025-12-10, and older snapshots lack
  currencies that came later, such as ZWG. A 404 from jsdelivr, which lists every published version, is
  final for a day more than 3 days old.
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
- **When a new currency appears** (a new account, a changed primary currency, a budget in a new
  currency), the days already cached are fetched again for it.
- **Gaps** in the history are remembered on the device for 30 days (`RateGaps`, in SharedPreferences), so
  no check asks for them again. Such a day uses the nearest day's rate (rule 5).

Size: a snapshot file is about 8 KB, and about 3 KB as the servers compress it. Three years of
foreign-currency days, up to about 1,000 files, download about 3 MB, once. The table itself is small: 4
currencies × 1,000 days = 4,000 rows.

### When rates are fetched

`ExchangeRateUpdates` (`struct/exchangeRateUpdates.dart`) starts with the app, before onboarding ends, and
runs beside everything else. No screen and no step of the startup waits for it. A failed Google sign-in or
sync doesn't stop it.

- **A check** fetches today's rates when they are more than 6 hours old or from another day, writes them
  as today's row, then downloads every missing day of the history, newest first, four requests at a time.
  It stores the history 40 days at a time, so closing the app loses little.
- **The screen refreshes once per check**, at its end. New rates run every total on screen again, with one
  query per account, which takes seconds on a slow phone. So the days are stored without a notification
  (`storeSnapshots` with `notify: false`), and `notifyRatesChanged` follows once.
- **Checks run** on start; on resume; when the rates grow old or midnight passes while the app stays open;
  3 seconds after the last change to accounts, transactions or budgets, which covers a CSV import, a sync
  and a new account; when the primary currency changes; and on a pull to refresh. A restored backup or
  a Cashew import brings old rates with it, so the start after it fetches new ones.
- **Failures.** A check that fails repeats after 1, 5 and 15 minutes, then every hour, and on the next
  resume, which starts the waits over. The first four history requests that all fail end the check. An answer without usable rates
  counts as a failure and leaves the rates as they are. When an answer lacks a currency in use, that
  currency keeps its last rate.
- **Totals on screen.** Totals of flows follow the `exchange_rates` table. Balances convert with the
  settings' rates: when the rate of a currency in use changes, `latestRatesRevision` makes
  `WatchAllWallets` hand out the accounts again, and the widgets that convert with them rebuild.
- **Custom rates and fixed rates** are never touched: a check writes only `cachedCurrencyExchange`, its
  date, and `exchange_rates`.
- **At start** the rates in the settings are stored as the row of the day they were downloaded, not of
  today, so an offline day doesn't keep an old rate as its own.
- **No background job.** The WorkManager setup of the external accounts
  ([external-accounts.md](external-accounts.md) §8) could run a check while Cashcaval is closed, but nothing
  reads the rates then, and the history fills in any day the app was not opened. The job would start a
  Flutter engine every day on every phone to save about a second at the next start (decision 10).

## UX

### Exchange Rates page (screens 1, 2)

The page (`pages/exchangeRatesPage.dart`) gets a card at the top, "Rates by Date":

- Switch "Convert past amounts at the rate of their date" (`exchangeRatesByDate`), on by default.
- Status line: "Rates for 300 of 430 days · 112 to download · 2 without published rates · 18 days before
  March 2024 use the earliest rate".
- During the automatic download (screen 2), a progress bar "Downloading rates · 40 of 112 days" with
  Cancel. Cancel stops the history until the next launch.
- Button "Download 112 Days (about 1 MB)" when days are left because the download failed or was
  cancelled. After a failure an amber line says that Cashcaval will try again by itself.
- Source line: "Daily rates from the free currency API, published since March 2, 2024. Cashcaval downloads
  them by itself."
- Opening the page runs a check, and the page follows rates that arrive while it is open.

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
- A composite transaction shows the line once, under its total; its items share the rate.

### Budgets in their own currency (screens 5, 6)

A budget's currency is the currency of its account, chosen on the add budget page as in Cashew. Every
budget screen shows the budget's amounts in that currency: the budget card on Home and on the Budgets
page, the budget page (total, bar, amount left, category pie and list, line graph, day totals of its
transactions), Past Budgets, the category limits editor, and the home screen widget. "Holiday 2025"
reads "200.00 of 300.00 EUR" with "100.00 EUR left".

- On the budget page, day banners sum in the budget's currency. The rows look as in every other list.
- A category limit in another currency shows converted, with the rate's date in the explanation sheet:
  "Dining limit 500.00 RON at the rate of Dec 31, 2025 = 98.43 EUR".
- A budget in the primary currency looks as in Cashew; its rows in other currencies convert at their
  days' rates.

### An account's page

The page of an account (`pages/walletDetailsPage.dart`) counts in the account's own currency, whatever
account is the primary one: the total, the net total of the period, income and expenses, the other rows of
that card, the graph, the categories, the day totals of a category's transactions and the total of selected
ones. The account's transactions don't convert, so they add up to the net total to the cent.

- The total shows symbol and code, "€140 EUR". A smaller line under it gives it in the primary currency at
  today's rate, "lei714", in the user's number format. The line is missing when the account is in the primary
  currency, and when Cashcaval knows no rate for one of the two currencies.
- The rows of a category's transactions have no small line in the primary currency.
- Amounts have the decimals of the account.

Summary and All Spending cover several accounts. They stay in the primary currency, and their net total,
income and expenses all convert at the rate of their day (rule 1).

### How a total was converted (screens 5, 6)

When a budget or a Summary period contains amounts in a currency other than the total's, an ⓘ sits
next to the total of the budget, or in the top right corner of Summary's Net Total box. It opens the sheet "How This Total Is Converted":

- One card per currency. For the Holiday 2025 budget in EUR: "150.00 EUR", "2 transactions in the
  budget's currency"; then "250.30 RON → 50.00 EUR", "1 at the rate of its day (4.9500) · 1 at a
  statement rate (5.0900)". For a 2025 Summary in RON: "150.00 EUR → 747.50 RON", "2 transactions ·
  rates of their days, 4.9500 to 5.0500", then "1,200.00 RON".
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
  rate or the fixed rate: in the primary currency, or in the budget's currency on a budget page. The rows on an
  account's page show none.
- Day totals in lists use each row's day; month headers sum them.
- The selection bar's total uses each selected row's day.

## Data model

### Table and columns (Drift)

```dart
// Daily exchange rates, cached from the dated snapshots of the currency API: units of `currency` per
// US dollar on `day`. A local cache: it is in backups, and a device copies rows it lacks from the
// files of other devices in a sync, but no delete or update logs track it.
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

`setFixedRate` in `struct/exchangeRateHistory.dart` is the one writer of the three columns. They are
shared fields of a composite, so a write to an item covers every item (composite plan, invariant 1).

Settings keys:

- `exchangeRatesByDate`, default `true` (decision 1).
- `exchangeRatesByDateExplained`, default `false`: set when the one-time card is dismissed.

The primary key index on (`currency`, `day`) serves the lookups below; no other index is needed.

Custom rates and their history live in the synced `custom_rates` table
([backup-and-sync.md §4.1](backup-and-sync.md#41-synced-tables-for-data-settings)): one row per
currency and day a value applies from, with `unitsPerUsd` (`null` marks a removal). Cashew's
`customCurrencyAmounts` move into it, dated the day of the move, on upgrade and after an import.

### Schema version and migration

- Dated rates came with schema version 1001.
- Step:

  ```dart
  from1000To1001: (m, schema) async {
    await m.createTable(schema.exchangeRates);
    await m.addColumn(schema.transactions, schema.transactions.exchangeRate);
    await m.addColumn(schema.transactions, schema.transactions.exchangeRateCurrency);
    await m.addColumn(schema.transactions, schema.transactions.exchangeRateOrigin);
  },
  ```

- After the migration, the `cachedCurrencyExchange` map is written as the row of the day it was
  downloaded, for the currencies in use. When that day is not known, conversions use the map itself until
  the first check.

### Backups, exports and Cashew files

Cashcaval reads Cashew's exports, round-trips its own, and writes Cashew's format only through the
separate "Export to Cashew" action. Nothing else has to stay Cashew-compatible.

- **Cashew files** (backups up to schema 49, Cashew CSV files) have no dated or fixed rates. After the
  import the first check fetches the days needed. Until then totals use the nearest cached day or
  today's rate (rule 5), so they start at Cashew's values and move to dated values as days arrive.
  Custom values from the file count as set on the day of the import. The one-time card explains the
  change; balances do not move.
- **Cashcaval backups** keep the table and the three columns, so a restored backup shows the same totals
  offline.
- **Cashcaval's CSV export** adds `exchange rate`, `exchange rate currency` and `exchange rate origin` at
  the end, filled only where set. Cashcaval's CSV import reads them back. The cache is not in the CSV, and
  neither is the amount in the primary currency, which depends on the primary currency.
- **Export to Cashew** drops `exchange_rates` and the three columns.
  A fixed rate is folded into the note: a line "Fixed rate: 1 EUR = 4.9730 RON" or "Statement rate:
  1 EUR = 5.0900 RON" is appended, written as the sheet shows it, and the note is cut to 500
  characters. A row with origin `user` and no rate adds nothing. Budgets keep their account, so Cashew
  shows them in the primary currency at today's rate again. The export popup says that Cashew converts
  everything at today's rate.

### Sync

- The three transaction columns travel with the row.
- `exchange_rates` is not in `syncedTables`: it has no modified time and no delete logs, and a
  snapshot's values never change. After `mergeSharedDatabase`, the sync copies the rows the
  local table lacks from the other device's file (`INSERT OR IGNORE`). One device's download fills the
  others, and each device's file carries the rows it has. It does not count as a local change, so it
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
budget queries and on an account's page. For an account in currency `C`, the sum is `SUM(amount)` when `C`
is `to`, and otherwise:

- `unitsPerUsdSql(currency, day)`: units of a currency per US dollar on a day. A custom value in force on
  that day wins. Otherwise it takes that day's snapshot, else the nearest earlier one, else the nearest
  later one, else today's rate. A removed custom value returns to the dated rates from its day on. A
  currency that has custom values and no snapshots uses its earliest value before that value's day.
- `rateSql(from, to, day)`: the rate between two currencies, `1.0` when they are the same.
- `convertedAmountSql(table, accountCurrency, to)`: the amount of each row in `to`, on the day it counts
  on. A fixed rate wins: straight to `to` when it is in `to`, else onward at the day's rate from its
  currency.
- `localDaySql` is `date(<seconds>, 'unixepoch', 'localtime')`, the date the user sees. With
  `attributeLinked`, `countsOnDaySql` takes the date of the transaction a linked row is linked to.
- `flowAmount` wraps these for a query over one account: the amount expression, and the factor for the
  summed total when dated rates are off. `anyAccountAmountIn` does the same for rows of any account.

The builders are in `database/datedRatesSql.dart`. `struct/datedRates.dart` implements the same rules in
memory, and `test/dated_rates_sql_test.dart` checks that the two agree.

- With `exchangeRatesByDate` off, the sum is `SUM(amount)`, and the total takes today's ratio from `C` to
  `to`.
- Balance queries keep `SUM(amount) × today's ratio`.
- The expressions name the rate tables in `watchedTables`, so a stream re-runs when rates are inserted or a
  custom rate changes.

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
bank's row gives booked −101.80 RON and original −20.00 EUR. External-account matching
stores the original amount and `exchange_rate = 20.00 / 101.80 = 0.196464…` (unrounded),
`exchange_rate_currency = "eur"`, origin `statement`. RON totals count −101.80, as before the call. The
EUR budget counts −101.80 × 0.196464… = −20.00 EUR. The sheet shows 1 EUR = 101.80 / 20.00 = 5.0900
RON, 0.8 % from the day's 5.0500, well inside the plausibility bound. Had the user set a rate on the
boat trip, or chosen the rate of the day, nothing would be written.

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
mapped Cashcaval transaction as a fixed rate with origin `statement`. It stays editable in the sheet. An ordinary payment
gets the original amount along with it ([transaction-currency.md §5.8](transaction-currency.md#58-an-original-amount-from-a-statement)),
which counts in totals as amount × rate did. `applyStatementRate` writes the rate of receipts and transfers alone.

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
  // An ordinary payment takes the original amount itself, from all its bank rows; nothing written.
  asOriginalAmount,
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

What external accounts do with it:

- Calls `applyStatementRate` when a mapping is confirmed, created or made automatically, and when the
  merged amounts of a mapped external transaction change, such as a booked row replacing a pending
  one.
- Passes only amounts from a statement, a booked bank row or an API row. Pending rows, notifications
  and scans can still change, so they do not set rates.
- For a composite entry (`c:<pk>`), passes any one of its items.
- Calls `clearStatementRate` when the mapping is removed (Undo, Change, unlinking).

## Interfaces with other features

- **External accounts.** `applyStatementRate` and `clearStatementRate` above. Soft currency matches
  (external plan §7.2.1) use `DatedRates.rateOn(day, from, to)`.
- **Composite transactions.** The three rate columns are shared fields of a composite: `setFixedRate` on an
  item covers every item, and the rate line shows once under a composite's total. A paired leg in another
  currency keeps its own amount, as a transfer's legs do.
- **Linked transactions.** A linked row converts at the rate of `countsOnDate`, its
  purchase's date when it counts with the purchase.

## Code and tests

Code paths are relative to `budget/lib/` and tests to `budget/`.

| Part | Code | Tests |
|---|---|---|
| FX1 Schema 1001 | `database/tables.dart` | `test/migration_test.dart` |
| FX2 Fetching and the cache; writing fixed and statement rates | `struct/exchangeRateHistory.dart`; the automatic checks in `struct/exchangeRateUpdates.dart` | `test/exchange_rate_history_test.dart`, `test/exchange_rate_updates_test.dart` |
| FX3 Rates in memory | `struct/datedRates.dart` | `test/dated_rates_test.dart` |
| FX4 Totals in SQL, budgets in their own currency | `database/datedRatesSql.dart`, `database/tables.dart` | `test/dated_rates_sql_test.dart`, `test/dated_totals_test.dart` |
| FX5 The net worth graph | `pages/homePage/homePageLineGraph.dart` | `test/dated_line_graph_test.dart` |
| FX6 "Rates by Date", the rate line and sheet, "How This Total Is Converted", the home card | `widgets/ratesByDateCard.dart`, `pages/exchangeRatesPage.dart`, `widgets/transactionExchangeRate.dart`, `widgets/totalConversionSheet.dart`, `pages/homePage/homePageRatesByDateCard.dart` | `test/rates_by_date_ui_test.dart` |
| FX7 Sync of the cache | `struct/sharedSync.dart` | `test/shared_sync_test.dart` |
| FX8 CSV | `widgets/exportCSV.dart`, `widgets/importCSV.dart` | None of its own |
| FX9 An account's page in its currency | `pages/walletDetailsPage.dart`, `widgets/transactionsAmountBox.dart` | `test/account_page_currency_test.dart` |

## Risks

- **Numbers change after the update.** Past totals in other currencies move to dated rates as days
  download, and budgets in another currency switch to that currency. The one-time card on the home
  page says why; balances do not change.
- **Query cost.** Each foreign-currency row runs up to four indexed subqueries; a budget in another
  currency adds them for its primary-currency rows. Every notification of new rates repeats this for all
  totals on screen, so rates must arrive in few notifications. Fine for thousands of rows. If it becomes slow, a query can
  group by day in SQL and convert in Dart with `DatedRates`, with the same results.
- **History before March 2024** is approximate (rule 5). With no second source, these totals stay
  marked.
- **The API is a free third-party service** with no service level. The fallback host helps; the cache
  means a past day is fetched once. If the service disappears, cached days keep working and new days
  fall back to today's rate.
- **Data use.** A full backfill of three years downloads about 3 MB once, also on mobile data. The
  Exchange Rates page shows it and can cancel it.
- **Two code paths** (SQL and `DatedRates`) must give the same numbers, custom history included. Both
  implement rules 5 and 6; one test feeds the same fixture to both.
- **Wrong statement rates.** A misparsed statement could write a wrong rate. The plausibility bound
  stops large errors; the "from statement" tag shows where a rate came from, and the user can change
  it.
- **Concurrent edits.** A statement rate written on one device and a user rate set on another in the
  same sync window merge as any edit of the row: the newer one wins. The tag shows which.
- **Time zones.** The day is the transaction's local date; the snapshots are dated by the API's day.
  At most one day off around midnight, which moves a rate by a fraction of a percent.

## Questions and decisions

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
7. **Cache rows in sync.** **Decided:** cache rows travel in the sync files and merge as
   "insert missing", outside the table registry.
8. **Numbering.** **Decided:** schema version 1001, and no log types.
9. **Exports.** **Decided:** Cashcaval reads Cashew exports; Cashcaval's own backup and CSV round-trip the
   fixed-rate columns, and the backup also the cache. "Export to Cashew" drops both and folds each
   fixed rate into the note. Nothing else has to stay Cashew-compatible.

10. **Fetching.** **Decided:** rates and their history arrive by themselves while the app runs, with no cap
    on the days, and no job runs while Cashcaval is closed ([When rates are
    fetched](#when-rates-are-fetched)).
11. **An account's page.** **Decided:** every amount is in the account's currency, and only the total has a
    smaller line in the primary currency, at today's rate. Totals over several accounts stay in the primary
    currency. A balance there has today's value and income and expenses have the value of their day, and the
    difference between them is what the rate has gained or lost since.

## Out of scope

- A second rate source for dates before 2024-03-02, such as Frankfurter.
- Cost-basis accounting for currency bought earlier (first in, first out).
- Entering an original amount by hand on a transaction in the primary currency (the receipt said EUR,
  the RON card was charged). Statement rates record it automatically. Composite receipt scans can scale
  items to the charged total instead.
- Rates more precise than one per day.
- Crypto price history beyond what the snapshots contain.
