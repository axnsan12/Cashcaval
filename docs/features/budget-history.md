# Budgets that keep past periods

A change to a budget counts from the current period on. Past periods keep the limit, the category limits and
the other values they had. Status: built.

- Mockups: [mockups/budget-history.html](mockups/budget-history.html). Screens are cited as **BH-nn**.
- Budgets in their own currency: [historical-exchange-rates.md](historical-exchange-rates.md) (cited as "rates
  plan").
- Schema and sync: [../storage-format.md](../storage-format.md).

Paths are relative to `budget/lib/` unless they start with `docs/` or `test/`. Sample data is invented.

---

## 1. Goal

A budget has one set of values, and every period is worked out from it. A user who raises the limit in
December makes October look as if it had the new limit too, and an overspent month becomes one that stayed
within its budget.

The feature:

1. Keeps the values of past periods when a budget is edited, without asking anything.
2. Lets the user choose other periods for a change: this one only, all of them, or a range.
3. Shows on the History page when a budget changed, and what.
4. Lets the user correct a past period, also one from before the update.

What stays live is the transactions. A forgotten transaction from November that is added in December still
counts in November. A period keeps the budget's settings, not its totals.

## 2. User stories

1. A user raises the limit from 1,000.00 to 1,200.00 on December 5. October still reads "10.00 overspent of
   1,000.00", and December counts against 1,200.00.
2. A user needs 1,500.00 for December only. In January the budget is back at its usual limit, without a
   second edit.
3. A user plans next year on December 28: from January 1, the limit is 1,300.00. December stays as it is.
4. A user mistyped the limit when creating the budget, and corrects it the same day. Nothing is kept of the
   mistake.
5. A user updates the app. Every past period shows today's limit, as before the update. They remember that it
   was 800.00 until August, and set that once for all periods up to August.
6. A user moves subscriptions to a budget of their own and excludes the category from the household budget.
   The totals of past months stay.
7. A user forgot to exclude a category from the start. They exclude it for all periods.
8. A user's salary now comes on the 10th. The budget starts on the 10th from now on, and past months stay
   months from the 1st.
9. A user opens History and sees between two periods what changed.

## 3. The starting point

### 3.1 A budget in Cashew

- `budgets` holds one row per budget: the limit, its currency (`wallet_fk`), the start date, the length of a
  period, and the categories, accounts and types that count. `category_budget_limits` holds one row per
  category limit.
- `getBudgetDate` in `functions.dart` works out the period that contains a date, by counting from the start
  date in both directions (`struct/budgetPeriods.dart`). The periods before the start date exist too.
- History, the page of a past period, the cards, the graphs and the widgets all read the one row. A past period
  therefore shows the last limit, categories and currency, and periods of the last length.
- A budget with a custom period has one period and no History.
- "Manual" budgets (`added_transactions_only`) count only the transactions added to them, in the period of the
  transaction's date.
- No notification depends on a budget. The CSV export holds only the name of a transaction's manual budget.

### 3.2 What Cashew's users asked for

[Cashew 335](https://github.com/jameskokoska/Cashew/issues/335) asks for exactly this, and
[977](https://github.com/jameskokoska/Cashew/issues/977) asks how to change the limit and the category limits
for a new year. Both are closed. Cashew applies one limit to all periods on purpose, and suggests a custom
budget per period instead. The users who answered don't want dozens of budgets for one purpose. Issue 335 also
asks to prepare the limit of a later month.

### 3.3 Other apps

| App | How a limit changes |
|---|---|
| Copilot Money | A budget is the same for all months, past ones included, or differs by month. In the second mode, a change also counts for later months until the next one with its own amount, and past months can be edited |
| Waypoint Budget | A field "Applies to" offers one month only, or that month and every later one |
| YNAB | Each month has its own assigned amount |
| Firefly III | Each budget limit is a row with a start and an end date |

Copilot and Waypoint both separate "this month" from "from now on". None of the pages read for this document
says what happens when the length of a period changes.

## 4. What belongs to a period

**Everything that changes the numbers of a period belongs to the period.** The rest belongs to the budget. This
is one rule to remember, rather than one per field.

| Value | Belongs to | Why |
|---|---|---|
| Limit | Period | The point of the feature |
| Category limits, and whether they are amounts or percentages | Period | They split the limit of that period |
| Currency | Period | The limit is an amount in it. 1,000.00 RON must not become 1,000.00 EUR |
| Categories, accounts and transaction types that count | Period | They decide the total. A period that ended within its limit would go over it, or the other way round. A correction of the past is one choice away (§5.1) |
| Length and start day of the period | Period | A limit per month says nothing about a week. A past month stays a month |
| Expense or savings budget | Period | It decides what counts as good |
| Name, colour, order, pinned, archived | Budget | They change no number |
| Automatic or manual | Budget | It can't be changed after the budget was created |
| Categories watched in History, "spent" or "left", sorting | Neither | Settings of the views |

## 5. Editing

### 5.1 Applies To

The edit page (BH-01) and the page of the category limits (BH-04) show one row, **Applies To**, with the periods
that a change will count for. Nothing asks at saving. A tap opens BH-02:

| Choice | Periods | Description on the sheet |
|---|---|---|
| **From This Period On** | The one shown on the page and all later ones | "Dec 1, 2026 and later" |
| **This Period Only** | The one shown on the page | "Dec 1 – Dec 31, 2026" |
| **All Periods** | Every one | "Past periods change too" |
| **Choose Periods** | From one period to another, both picked from a list (BH-03) | The range, once picked |

The first choice that applies is preselected:

1. The page of a past period: This Period Only.
2. A budget created in the current period, without values for other periods: All Periods. There is no past to
   protect, so correcting a new budget leaves no trace.
3. The current period has values that the later ones don't have, such as a limit for December only: This Period
   Only. Otherwise a correction of December would change January too.
4. Otherwise: From This Period On.

The choice isn't remembered. The next edit starts from the preselected one again.

**Choose Periods** covers the rest: a change planned for January, and the correction of a range in the past. Its
From list starts with "First period" and its To list with "No end". Six later periods and the past ones follow,
newest first. They are named by their month or year, and other periods by their days.

The row isn't there for a new budget, or for one with a custom period, which has a single period.

### 5.2 Only what was changed

Saving compares the page with the values it was opened with, and writes only the differences into the chosen
periods. A user who excludes a category for All Periods changes no limit, although past periods have others.

A changed limit replaces the limits of all the chosen periods, also a different one that a later period had.

### 5.3 Category limits

- The limits page saves each limit at once, for the periods of its Applies To row, and shows the limits of the
  first of them. Opened from the edit page, it takes over that page's choice, and the limits are a share of the
  budget as it stands there.
- A long press on a category of the budget page opens the limit's sheet, which names its periods next to the
  category: "From Dec 1", or on the page of a past period "November 2026" (BH-10).
- Switching between amounts and percentages converts the limits of each chosen period with the limit of that
  period. It is saved at once too, so saving the edit page afterwards leaves it alone.
- A limit in percent follows the limit of its own period.

### 5.4 A past period

The page of a past period has **Edit Period** in its menu in place of Edit Budget (BH-07). It opens BH-08: the edit
page with the name of the budget and that period's dates under the title, and only what belongs to a period. The name, the colour and the
length of the period aren't on it. A long press on a past period's card in History opens it too.

The length and the start day can change only From This Period On or for All Periods, and only from the edit page
of the budget. When one of them was changed there, the sheet disables the other two choices. A new start date that
gives the same periods changes none, so it is saved without a trace.

### 5.5 Periods from before the update

The update writes nothing, and every past period goes on showing the values of the budget's one row. The app has
no older ones. The first change after the update keeps them for the past. A user who remembers other values
corrects them in one step per change: they open August, set 800.00, and choose periods "First period" to
"August 2026" (example 4 in §8).

## 6. Showing the history

- **Cards.** Each period on the History page shows its own limit and percentage, in its own currency (BH-05).
- **Changes.** A line between two cards says what changed there: "Dec 1 · Limit 1,000.00 → 1,200.00". Changes
  without room are counted: "+ 2 more". A change planned for later is a line above the first card. A wide screen
  shows the cards as a grid, with all the changes above it.
- **The sheet of a change** (BH-06) lists every difference: limits, currency, categories added and removed,
  accounts, types, and the length of the period. Its button **Apply to Earlier Periods** gives the periods before the
  change the values after it, back to the change before. This is for a change that was meant for all periods.
  Before it is tapped, the sheet names those periods.
- **The graph's limit line** has a step where the limit changed. The graph is in the budget's current currency. A
  period in another currency converts its total and its limit at the rate of its last day, like a category limit in
  another currency (rates plan).
- **The page of a past period** and the cut periods of §7.3 show their own dates and values. The card of a cut period
  names both of its days: "Dec 1 – Dec 9" (BH-09).
- **The spending graph** of the budget page draws the last two periods with the categories and accounts of each.
- **Home, the Budgets page, the home screen widgets and the graph on Home** show the current period, with its values.

## 7. Data model and calculations

### 7.1 Spans

The budget's row keeps the values of the last periods, the ones without an end. A new table holds the values of the
periods before:

```dart
// The values of a budget for its periods before `untilDay`, back to the `untilDay` of the span before it. The
// periods after the last span have the values of the budget's row and its category_budget_limits.
@DataClassName('BudgetSpan')
class BudgetSpans extends Table {
  // "<budget_pk>:<until_day>", so that two devices that change a budget in the same period write the same row.
  TextColumn get budgetSpanPk => text()();
  TextColumn get budgetFk => text().references(Budgets, #budgetPk)();
  // The first day that doesn't belong to the span, as yyyy-MM-dd.
  TextColumn get untilDay => text().withLength(min: 10, max: 10)();

  // The columns of a budget that belong to a period, with the same meaning.
  RealColumn get amount => real()();
  TextColumn get walletFk => text()();
  BoolColumn get income => boolean()();
  DateTimeColumn get startDate => dateTime()();
  IntColumn get periodLength => integer()();
  IntColumn get reoccurrence => intEnum<BudgetReoccurence>().nullable()();
  TextColumn get walletFks => text().map(const StringListInColumnConverter()).nullable()();
  TextColumn get categoryFks => text().map(const StringListInColumnConverter()).nullable()();
  TextColumn get categoryFksExclude => text().map(const StringListInColumnConverter()).nullable()();
  TextColumn get budgetTransactionFilters =>
      text().map(const BudgetTransactionFiltersListInColumnConverter()).nullable()();
  BoolColumn get isAbsoluteSpendingLimit => boolean()();
  // [{"category": "food", "amount": 400.0, "wallet": "card"}]
  TextColumn get categoryLimits => text().map(const SpanCategoryLimitsConverter())();

  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {budgetSpanPk};
}
```

Why this shape:

- **The budget's row stays the budget.** Every version of the app, Cashew included, reads it as it does today. A
  budget that was never changed has no spans.
- **A span is closed by a day, not by a period's number.** The number of a period changes with the start day.
- **The category limits sit in the span**, not in `category_budget_limits`. A second limit for the same category in
  that table would break versions that expect one. A span is then also one row that a sync takes whole.
- **A row per period** would need a job that writes rows as time passes, on every device, and 365 rows a year for a
  daily budget.

**Migration.** Schema 1011 creates the table, with nothing in it, and adds the delete log type
`BudgetSpan` at the end of `DeleteLogType`. Existing tables don't change.

### 7.2 Which values a day has

The spans of a budget are ordered by `until_day`. A day has the values of the first span with a later `until_day`, or
of the budget's row when there is none.

`struct/budgetHistory.dart` turns a budget and its spans into periods. `BudgetHistory` has `periodAt`, `before`,
`after` and `differences`, and a `BudgetPeriod` has its first and last day, `values` and `categoryLimits`. `values` is the
budget with the values of the period. It is only for reading: saving it would give the budget's row the values of the past.

The queries of budgets take the limits of the range, the categories, the filters and the budget as arguments, so they get
the period's `range` and `values`. The ones that join `category_budget_limits` return the limits of the row, and
`BudgetPeriod.withOwnLimit` replaces them in a period with a span. `WatchBudgetHistories` in the app's builder keeps the
spans and the category limits in memory, as `WatchDatedRates` does for rates, because screens work out periods while they
build.

### 7.3 The dates of a period

A day's period is the one its values give it, cut to the days that have these values. So every day belongs to
exactly one period, also where the length or the start day changed:

- **Changing the length or the start day** counts from the first day of the new period that contains today. That is
  the "Current Period" that the edit page shows below the picker. The period that was running ends the day before,
  shorter than usual, and keeps its limit in full (examples 6 and 7).
- **The same length and start day on both sides.** A span that ends inside a period, because of a sync or of a
  start day changed for All Periods, cuts nothing. The whole period takes the later values.
- **A planned change and a new start day.** A change planned for a day that is now inside a period moves to the end of
  that period. With a start day moved from the 1st to the 10th in December, a limit planned for January 1 counts from
  January 10, and the period that contains today keeps its limit.

### 7.4 Saving a change

`struct/budgetHistoryStorage.dart` saves a change from day `F` (or from the beginning) to day `T` (or without an end) in
one transaction:

1. **Cut at `F` and at `T`**: when no span ends on that day, insert one that ends there, with the values that the day
   before it has now. The first cut in a period is the only one. A second edit in December finds the span that
   ends on December 1, and leaves it alone.
2. **Write the changed fields** into every span between `F` and `T`, and into the budget's row and
   `category_budget_limits` when the change has no end.
3. Changes to the name, colour, order and the like go to the budget's row alone.
4. Store the rows that differ. A save without a change writes nothing.

An amount and its currency change together, and so do the start day, the length and the unit of the periods, and the
included and the excluded categories.

Two spans with equal values may follow each other, such as after a limit was raised and lowered again. They stay,
and History shows no line between them.

**Apply to Earlier Periods** deletes the span that ends at the change, and the ones before it with the same values, each
with a delete log.

### 7.5 Other operations

| Operation | Result |
|---|---|
| Delete a budget | Its spans go with it, each with a delete log, like its category limits |
| Duplicate a budget | Offered for custom periods only. The copy has no spans |
| Archive, pin, reorder, rename | The budget's row. No span |
| From a repeating to a custom period | One period, no History. The values are closed at the start of the running period, and the spans stay stored. When the budget repeats again, they count again. Planned changes go |
| Delete a category | Its transactions are deleted, so past totals drop. A limit for it in a span is ignored |
| Merge a category into another | Every span changes with the budget, by its own values: the lists of categories name the other one, and the limits add up. A past period goes on counting what it counted. A merge is no edit of the budget, so no span begins |
| Delete an account | Its transactions are deleted. A period in its currency falls back to the primary currency, as the budget itself does |
| Merge an account into another | Every span changes with the budget, by its own values: the accounts that count name the other one, and an amount in the merged account's currency goes to an account in that currency, or converts. A limit in percent keeps its number. No span begins. The same happens when an account takes the place of the main one |
| Add a transaction with a past date | It counts in its period, with that period's categories and accounts |
| A refund linked to a purchase in a past period | It counts in the purchase's period |

## 8. Worked examples

"Household" repeats monthly from the 1st, with a limit of 1,000.00 RON, and was created on March 1, 2026. It spent
780.00 in August, 935.00 in September, 1,010.00 in October, 940.00 in November and 655.00 by December 12.

**1. The limit goes to 1,200.00 on December 5, From This Period On.**

| Span | Limit |
|---|---|
| until 2026-12-01 | 1,000.00 |
| the budget's row | 1,200.00 |

December: 655.00 of 1,200.00, 545.00 left. November: 940.00 of 1,000.00. October: 10.00 overspent of 1,000.00. Without
the feature, October has 190.00 left of 1,200.00.

**2. Another change on December 20, to 1,300.00.** The span until 2026-12-01 exists. Only the row changes. December
counts against 1,300.00, and nothing remains of 1,200.00.

**3. 1,500.00 for December only.** Starting again from 1,000.00 in every period:

| Span | Limit |
|---|---|
| until 2026-12-01 | 1,000.00 |
| until 2027-01-01 | 1,500.00 |
| the budget's row | 1,000.00 |

An edit in December preselects This Period Only (§5.1, rule 3). An edit in January preselects From This Period On.

**4. The past before the update.** After example 1, the user opens August, sets 800.00 and chooses "First period" to
"August 2026":

| Span | Limit |
|---|---|
| until 2026-09-01 | 800.00 |
| until 2026-12-01 | 1,000.00 |
| the budget's row | 1,200.00 |

August: 780.00 of 800.00. September: 935.00 of 1,000.00.

**5. Planned for January.** After example 1, the user sets 1,300.00 and chooses "January 2027" to "No end". Spans: until
2026-12-01 with 1,000.00, until 2027-01-01 with 1,200.00. The row has 1,300.00. History shows above the first card:
"Jan 1 · Limit 1,200.00 → 1,300.00".

**6. The start day goes from the 1st to the 10th on December 12.** The period that contains today is now December 10 to
January 9. The cut is at 2026-12-10.

| Period | Limit |
|---|---|
| Dec 10 – Jan 9 | 1,000.00 |
| Dec 1 – Dec 9 | 1,000.00 |
| Nov 1 – Nov 30 | 1,000.00 |

**7. From monthly to weekly from Monday, with 300.00, on Saturday, December 12.** The week that contains today began on
December 7.

| Period | Limit |
|---|---|
| Dec 7 – Dec 13 | 300.00 |
| Dec 1 – Dec 6 | 1,000.00 |
| Nov 1 – Nov 30 | 1,000.00 |

**8. From RON to EUR in December, with 240.00 EUR.** November's card reads "60.00 left of 1,000.00 RON". The graph is in
EUR: at 5.0000 RON per EUR on November 30, November is at 188.00 EUR and its limit at 200.00 EUR.

**9. All Periods with different limits in the past.** After example 4, the user excludes "Gifts" for All Periods. Both
spans and the row get the exclusion. Their limits stay 800.00, 1,000.00 and 1,200.00.

**10. A span that ends inside a period.** Two devices were apart. One switched to weekly on December 12, and wrote a span
until 2026-12-07. The other raised the monthly limit to 1,200.00 later, wrote a span until 2026-12-01, and wins the row. The
span until 2026-12-07 and the row both repeat monthly from the 1st, so the span cuts nothing: December 1 to 31 is one period
with 1,200.00.

## 9. Sync, backups and export

**Sync.** `budget_spans` is a generic synced table (`syncRegistry.dart`) with the budget as its parent, so a span that another
device wrote before the budget was deleted goes with the budget. Rows merge whole, and the later change wins, as in every
table. Every change by the user sets `date_time_modified` to now on the spans it writes, and every deletion writes a delete
log. The triggers of the row versions ([storage.md §5.1](storage.md#51-row-versions)) cover it like every synced table.

| Device A | Device B, later | After the sync |
|---|---|---|
| Limit 1,200.00 from December | Limit 1,300.00 from December | 1,300.00 from December. Both wrote the same span, so the past is the same |
| Limit 1,200.00 from December | New name | The row of B wins whole: new name, 1,000.00. As today |
| 1,500.00 for December only | Limit 1,200.00 from December | December 1,500.00, then 1,200.00 |
| Limit 1,200.00 from December | Limit 900.00 for All Periods | 900.00 from December, 1,000.00 before. B didn't know the span. History shows the change, and Apply to Earlier Periods removes it |
| Weekly from December 7 | Monthly limit changed | Example 10 |
| Corrects August | Deletes the budget | The budget is gone. A repair after the merge removes spans without a budget, with delete logs |

**An older version** writes only the budget's row and its category limits. It refuses a shared database with the new
schema, but its own file can reach an updated device: during the update of a user's devices today, and at any time with
one file per device (storage plan ST2). When a merge takes a changed budget or category limit from a file with an older
schema, the updated device first cuts at the period that contains the time of that change, with the values it had. So a
change made on the older version counts from its period on too. The span gets the time of that change, not of the merge, as
its `date_time_modified` and, to the millisecond, as its row version. The version has no origin. So two updated devices that
merge the same file write the same row, and two that had different values before settle on one of them.

**Backups** hold the table. A backup from an older version gets it, empty, when it is restored.

**CSV** doesn't change.

**Export to Cashew** drops the table. Cashew gets the budget's row and shows its limit in every period, as it always
does. The list of what Cashew's format can't hold gets a line: "Past values of budgets".

**Exchange rates.** The rates to download (`struct/exchangeRateHistory.dart`) follow the currency of each span, not only
that of the row. The last days of the months are among them, and with them the ends of most periods. A period that ends on
another day takes the last rate before it.

## 10. Screens

| ID | Screen |
|---|---|
| BH-01 | Edit Budget with the Applies To row |
| BH-02 | Applies To |
| BH-03 | Applies To with Choose Periods: a limit planned for January |
| BH-04 | Spending Limits with the Applies To row |
| BH-05 | History: limits per period, the change between two periods, the step in the graph |
| BH-06 | The sheet of a change |
| BH-07 | The page of a past period, with Edit Period in its menu |
| BH-08 | Edit Period |
| BH-09 | History after the start day changed: a shorter period |
| BH-10 | The sheet of a category limit, with its periods |

## 11. Risks

- **A past copy saved as the budget.** Archiving and pinning save a `Budget` they were given. One with the values of a
  past period would overwrite the current ones. `BudgetPeriod.values` is for reading, screens pass on the budget's row,
  and the functions that save a change read the row again.
- **A screen that still reads the row.** It would show the later values in a past period. The tests go through the
  screens of §6 with a budget whose spans differ in every field.
- **A change meant for all periods** counts from now on, unlike before. The Applies To row says so on the page, and
  Apply to Earlier Periods fixes it afterwards.
- **The cost of a period.** History works out its periods one from the next, eight at first. Spans add a lookup in a
  short list in memory, and no query.

## 12. Decisions

1. **The categories, accounts and types that count belong to a period**, as in §4. An edit never changes a past number
   unless the user says so. Keeping only limits, currency and length per period would let a changed category change past
   totals.
2. **A new length or start day counts at once.** The running period ends early and the new one starts, as the edit page
   shows. Waiting for the running period to end would make a new salary day count a month later.
3. **Choose Periods covers changes planned for later.** The data model holds them without extra work, and the same two lists
   correct the past before the update in one step.

**Out of scope:** carrying what is left into the next period, limits that follow the income, periods with dates of their
own each month, reading old limits from old backups, and a past length of the period that differs from today's.

## 13. Parts

| Part | Code | Tests |
|---|---|---|
| BH1 Periods with values of their own: the table, saving, sync, Export to Cashew, rates | `database/budgetSpansTable.dart`, `struct/budgetHistory.dart`, `struct/budgetHistoryStorage.dart`, `struct/sharedSync.dart`, `struct/cashewExport.dart`, `struct/exchangeRateHistory.dart`, `struct/categoryMerge.dart`, `struct/accountMerge.dart` | `test/budget_history_test.dart` (the examples of §8), `test/budget_history_sync_test.dart` (the table of §9), `test/migration_test.dart`, `test/cashew_export_test.dart`, `test/exchange_rate_history_test.dart`, `test/category_merge_test.dart`, `test/account_merge_test.dart` |
| BH2 Applies To (BH-01 to BH-04, BH-10) | `widgets/budgetHistory/budgetAppliesTo.dart`, `pages/addBudgetPage.dart`, `pages/editBudgetLimitsPage.dart`, `widgets/categoryLimits.dart` | `test/budget_history_pages_test.dart` |
| BH3 History (BH-05 to BH-09) | `widgets/budgetHistory/budgetChange.dart`, `pages/pastBudgetsPage.dart`, `widgets/budgetHistoryLineGraph.dart`, `pages/budgetPage.dart` | `test/budget_history_pages_test.dart` |
