# Balance checks

How a shadow account works while it has balances and few or no bank transactions, and how Cashcaval reminds the user to
check them. Status: the parts BC2 and BC5 are built (§10). The other parts are in §8.

It builds on [external-accounts.md](external-accounts.md), cited as "external plan §n". Its screens are cited as EA-nn, and
those of this document as BC-nn. Mockups: [mockups/balance-checks.html](mockups/balance-checks.html). All sample data is
invented.

---

## 1. Goal

Many shadow accounts never get a list of the bank's transactions. A physical wallet and a broker have none, an account for
settling up with friends isn't worth a statement, and notifications tell only of card payments. What the user always has is
the balance: they look at the bank's app, or count the cash.

Such an account should be simple. It shows the balance, whether Cashcaval agrees with it, and since when it doesn't. It
asks for a new balance from time to time. Nothing on its pages is about bank transactions that don't exist.

### User stories

1. A user imports an old backup with a year of transactions, many of them missing or wrong. They set every account to
   today's balance and go on from there. When they have time, they work back through the old months.
2. A user has a credit card with notifications. The monthly repayment sends none, so they add it by hand. The next balance
   they type agrees with Cashcaval, and the app says so.
3. A user counts the cash in their wallet every two weeks. On Home they see that a check is due, tap it, and confirm that
   the amount is still right.
4. A user has eight shadow accounts. Once a month they go through all of them on one page, with the bank's apps beside it,
   and confirm or correct each balance without leaving the page.
5. A user finds that a balance is off by 48.00. The history says that it was right on December 19 and wrong on
   December 27, so they look at one week and not at a year.
6. A user knows the balances of June 30 and September 30 from old statements. They add both, and see that nearly
   everything that is missing dates from after September.

### Without this design (7.5.0)

The app compares each balance with the bank's transactions. For an account kept by hand that goes wrong:

| What the user does | What 7.5.0 shows |
|---|---|
| Records a balance that agrees with Cashcaval to the cent | A red line, "+209.10 • no transactions", in Bank Transactions. Balance History has ✓ for the same balance |
| Opens the account | "Transactions ±" in amber, "2 balances don't match", "Nothing to review", an empty Bank Transactions row, Posting Delay, Rename Rules |
| Taps the first balance | "Not checked • no transactions", and a sheet that says "First balance" |
| Opens "Before Dec 12" to work off the backlog | Four empty lists: Suggested 0, Unmatched 0, Conflicts 0, Matched 0 |
| Looks at a broker's account last checked six weeks ago | "✓ Balance matches" in green |
| Looks at Home while two of five balances differ | "Balances match in 2 shadow accounts" with a green check |

---

## 2. The rule

**An incomplete source can confirm a balance. It can't contradict one.**

A balance is always checked against the balance before it. What has to add up in between depends on what the account has:

- **The bank's transactions**, when a source lists all of them for the whole time between the two balances: a statement, the
  bank connection, or an app scan that read those days in full. They decide alone, as in 7.5.0.
- **Cashcaval's transactions** otherwise. Bank transactions that are there, such as those of notifications, still count when
  they explain the balance: the line then matches because of them.

The kinds of accounts follow from that. The user picks none of them, and one account can go from one to the other:

| Account | Where balances come from | Bank transactions | What checks a balance | Reminder |
|---|---|---|---|---|
| Wallet, broker, account with friends | By hand | None | Cashcaval's transactions | Every two weeks |
| Card with notifications | By hand | Card payments only | Either of the two | Every two weeks |
| Monthly statements | Statements, and by hand in between | All, up to the last statement | The bank's up to there, Cashcaval's after it | Two weeks after the last balance |
| App scan now and then | The scan | All of the days it read | The same | Two weeks after the last scan |
| Bank connection | Every fetch | All | The bank's | Never, while it updates |

---

## 3. Screens

### BC-01: A shadow account without bank transactions

The account page (EA-05), while the account has no source. It has:

- **The balance card** with two numbers. Expected balance is the last balance plus what Cashcaval has had since, so
  it says what the bank's app should show now, and the three numbers add up. Transactions ± isn't there.
- **Record Balance**, and **Correct It** while the balance differs.
- **Balance History**: the last three balances as lines (EA-49), and All for the rest. They stand where Bank Transactions is
  on the full page.
- **"Before Dec 12"** (EA-64), while the clean slate has a correction. It opens BC-14.
- **"+"**, with the menu that the list of bank transactions has (EA-52): Insert a Transaction, Record Balance, Clean Slate.
- **Settings**: Name, Institution, Clean Slate, Check Reminder, Balance in the Bank App, Add Source, Remove Shadow Account.

**The page has no two versions.** Each section shows while it has something to show, and goes when it hasn't:

| Section | Shows while |
|---|---|
| Balance History, with the last three balances | The account has no source |
| Bank Transactions, with the count | There is a bank transaction, or a source |
| Review, and the AI suggestions | Something waits for review, or there is a source |
| Transactions ± on the card | The bank's transactions decided a line (§5.3) |
| Sources with its buttons, Balance Check, Posting Delay, Rename Rules | There is a source |

A bank transaction that the user inserts by hand therefore adds one row, "Bank Transactions • 1 transaction", and "1 to
review" for as long as nothing in Cashcaval matches it. The rest of the page stays as it was. Deleting the transaction takes
both rows away again. Setting up a statement, notifications, an app scan or the bank connection brings the other sections,
and removing the last source takes them away. BC-16 is the page after one transaction was inserted by hand.

### BC-02: A new account, filled by hand

After Add Shadow Account and By Hand, the page of BC-01 opens with Record Balance on top. When the typed amount differs from
Cashcaval's, the same sheet offers to correct the account, so setting an account to today's balance is one sheet and not
two.

### BC-03: The first balance

The first balance of an account has nothing before it to be checked against. It is compared with Cashcaval's transactions
from the first one on: "+11.50 • 10 transactions • since Nov 2", or "Matches • 10 transactions • since Nov 2". Its sheet has
the same calculation as any other balance and starts at 0. A clean slate that is the first balance says how much lies before
it: "Correction −5,519.86 • 179 transactions before".

The sheet of a balance that Cashcaval's transactions check offers, while it differs: Correct It, Add a Missing
Transaction (Cashcaval's own add page, with the amount, the account and a day in between filled in), Change This Balance
and Delete Reading.

### BC-04 to BC-06: One form for Record Balance and Clean Slate

Both sheets have the same form, in the same order:

1. **Amount.** The label above the field says what to read off the app.
2. **Day and time**, as two chips. An earlier day starts at its end. An amount that is typed after such a day was picked is
   the balance itself, such as from a statement, and the bank's booked balance of that day (external plan §5.11, "How the
   amount is stored"). An amount that was typed before keeps its meaning.
3. **The offset chip.** "Shown as: available credit" switches how the amount is read, as today. An account without an
   offset has a dashed chip in its place, "Set Balance Offset". It opens Balance in the Bank App (EA-38), and the form comes
   back with what was typed.
4. **The box** says what follows: what the app's value stands for, what Cashcaval had then, and the difference or the
   correction.

Record Balance has one more row in the box while the balance differs, "Correct ● Card by −48.20". It turns the sheet into
Clean Slate with the same amount, day and time (BC-05), and no reading is stored. A reading that the user changes doesn't
have the row, because the clean slate would stand beside it. The most likely cause of the difference stays under it as a
small line, which the mockup doesn't show.

On an earlier day, Clean Slate fills the amount with Cashcaval's balance of then, and the chip "As in Cashcaval" is on
(BC-06). Typing another amount turns it off. This replaces the two choices of EA-61. While private mode hides that balance
and the user doesn't confirm the screen lock, the field stays empty and the chip on.

A clean slate of an earlier day also changes the balance of today, so the box then adds "● Cash now 264.50 → 253.00". What the
clean slate leaves alone and what is checked from it on follows in the same box, as in external plan §5.11.

The introduction to clean slates (EA-62) still opens before the first one.

### BC-07 and BC-08: Balance Checks

One page for all shadow accounts, the one that has been due the longest first, and under Later the others by their next
check. Each one shows the amount that the bank's app should show now, which is Expected balance with the offset added.

- **Up to Date** records that amount as a balance of now.
- **Other Amount** opens Record Balance over the page.
- **An answered account stays in its place** until the page closes, with what was recorded and Undo. When the new balance
  differs, it offers Correct It and Add Transaction.
- **An account that differed before** keeps saying so. Up to Date confirms the bank's amount, not Cashcaval's.
- **An account without a balance** proposes what Cashcaval has.
- **Checked together, due together.** Recording a balance starts the time over (§5.4). Accounts with the same frequency that
  are checked on one day are due on the same day from then on, as one round with one notification. An account that should come
  at another time gets another frequency.

It opens from the banner on Home, the notification, the Shadow Accounts page and the settings search.

### BC-09: Home

- **A second banner**, "4 balances to check", under the one for overdue transactions. It has a switch of its own in Edit
  Home › Homepage Banner, on by default.
- **A yellow clock** beside the amount of an account whose check is due: on the card or the row of the Cashcaval account, and
  on the card of the shadow account, which also says "Check due". The warning sign for a balance that differs takes its place
  when both apply.
- **The Review Queue card**, while nothing waits for review, says "2 balances differ" when some do. "Balances match" is for
  when none does.

### BC-10 and BC-11: Reminders

Notifications gets a third block, Balance Checks: a switch, the time of day, and a row per shadow account with its own
switch and how often. A tap on the row opens BC-11, which the account's settings open too. The choices are Off, every day,
every week, every two weeks, every month and every three months.

- One notification covers all checks that become due on a day: "2 balances to check", with the names of the accounts. It comes
  once. The banner and the clock stay until the balance is recorded.
- The main switch is about notifications only. An account that is set to Off is never due, so it has no clock and doesn't
  count in the banner.
- In the web app, Notifications stays greyed ("Android app only"). The banner, the clocks, the page and the setting of each
  account work there.

### BC-12 and BC-13: Order

A tap on Shadow Accounts in Edit Home opens a sheet with the order of the cards on Home:

- **Issues First**, the default: a balance that differs, then balances that don't match their transactions, rows to review, a
  check that is due, no balance yet, and the rest. Equal ones follow the custom order.
- **Like Accounts**: the order of their Cashcaval accounts, so the two rows of cards line up.
- **Custom Order**: that of the Shadow Accounts page, where the cards get the drag handle of Edit Accounts. The pencil at the
  end of the row opens that page. A single account has no handle.

### BC-14: Working back

The review of what lies before a clean slate (EA-65), when the account has no bank transactions there. It shows the
balances before the clean slate, each with its own check, in place of the four lists. Record Balance starts on an earlier
day here. Each balance that the user adds splits the correction, and the lines say in which months something is missing.

### BC-15: Options of the Review Queue section

A tap on Review Queue in Edit Home opens a sheet too, instead of the queue itself:

- **Suggestions on Home**: none, 1 (as in 7.5.0) or 3. With none, the section is one card with the counts.
- **Hide When Empty**: leaves the section out while nothing waits for review. Off by default. A user whose accounts have only
  balances has little use for a card that says that all is well. It hides the invitation to add a first account too.
- **Open Review Queue**, which is what the tap does in 7.5.0.

---

## 4. Data model

One new column, in the next schema version (1019):

```dart
// ExternalAccounts
// Every how many days a balance is due to be checked. 0 turns the checks off.
IntColumn get checkEveryDays => integer().withDefault(const Constant(14))();
```

- **Migration:** the column is added with its default, so the accounts that exist are checked every two weeks too.
- **Sync:** the row syncs as a whole. A device on an older version sends the row without the column. The app then keeps the
  value it has, and doesn't take the default.
- **Backups and Export to Cashew:** Cashcaval's own backup carries the column. Export to Cashew leaves external accounts out.
- **Months** are stored as 30 and 90 days, so a check never moves because a month is short.

`external_accounts.order` exists and holds the custom order. New settings: `externalAccountsOrder` (`issues`, `accounts` or
`custom`), `homeReviewQueueCards` (0, 1 or 3), `homeReviewQueueHideEmpty`, `showBalanceChecksBanner`,
`notificationsBalanceChecks`, and the hour and minute of the notification.

Nothing else is stored. Which source covers which days, the lines and the due dates are worked out on each read, so older
data gets the new checks without a step of its own.

---

## 5. Calculations

### 5.1 What covers the time between two balances

For a balance `b` and the one before it, `p`, the bank's transactions are complete when every day from `p` to `b` is
covered by one of these, alone or together:

- the period of a statement that was applied (`completePeriodsOf`);
- the days that an app scan read in full (`ScannedDays`);
- the days that the bank connection has fetched. Its imports aren't marked as complete (external plan, status), so this rule
  reads their periods by themselves.

### 5.2 The check of a line

`V` is the balance and `K` Cashcaval's balance at the same time, as in external plan §7.5.1 and §7.5.2. `K` leaves out what
the balance can't hold yet, as Balance History does (`pointAt`).

```
bank(b)      = Σ bank transactions between p and b − (V(b) − V(p))
cashcaval(b) = (K(b) − K(p)) − (V(b) − V(p))
```

1. Complete: the gap is `bank(b)`.
2. Not complete, and there are bank transactions in between with `bank(b)` = 0: the line matches because of them.
3. Not complete otherwise: the gap is `cashcaval(b)`.
4. Without a balance before it, or after a start without a balance: the gap is `K(b) − V(b)`, unless rule 1 or 2 applies.

A gap of 0 matches. The sign is that of external plan §7.9.3: "+48.00" when the transactions come to 48.00 less spent than
the balance shows. The count and "since" on the line are about the transactions that decided.

Moving unsure rows to the other side of a line (external plan §7.9.2) stays a matter of the bank's transactions.

### 5.3 The numbers of the card

- **Expected balance** `E` = the last balance + the bank transactions since. When the time since isn't complete, Cashcaval's
  transactions that no bank transaction is linked to count in `E` as well.
- **Difference** = `E` − `K(now)`. The newer transactions are on both sides, so the line "without 2 newer transactions" is
  only for accounts whose sources are complete.
- **Transactions ±** = `E` + the gaps of the lines that the bank's transactions decided. The row shows when there is at least
  one such line after the clean slate.

### 5.4 When a check is due

`due` = the day of the last balance + `checkEveryDays`. The check is due from the start of that day. The time always counts
from the balance and never from the day that the check was due, so a check that comes late or early moves the next one.

- Every balance of the bank's counts, whoever reported it: a reading, a clean slate, a statement, a scan, the bank
  connection. A clean slate that is as in Cashcaval doesn't, because the bank never gave that balance.
- An account without a balance is due from the day it was added.
- An account whose Cashcaval account is archived is never due.

### 5.5 Worked examples

The account "Northbank card", with a limit of 5,000.00, no sources, and a clean slate of −1,284.60 on Dec 12:

| Balance | V | K then | Cashcaval's change | Line |
|---|---|---|---|---|
| Dec 12, clean slate | −1,284.60 | −1,284.60 | | Correction −5,519.86 • 179 transactions before |
| Dec 19, 09:00 | −1,493.70 | −1,493.70 | −209.10 in 4 | Matches • 4 transactions • since Dec 12 |
| Dec 27, 21:00 | −1,643.35 | −1,595.35 | −101.65 in 2 | +48.00 • 2 transactions • since Dec 19 |

On Dec 30, after two more transactions of −86.45 together: `K` = −1,681.80, `E` = −1,643.35 − 86.45 = −1,729.80, the
difference is 48.00, and the bank's app should show 5,000.00 − 1,729.80 = 3,270.20. Up to Date on that day records 3,270.20.
Its line matches, because both sides moved by −86.45, and the card still says 48.00.

The account "Wallet" has one balance, 295.00 on Dec 3, and Cashcaval has 306.50 from 10 transactions since Nov 2: "+11.50 •
10 transactions • since Nov 2".

Working back on "Northbank card" with two old balances. Before the clean slate Cashcaval has 4,235.26:

| Balance | V | K then | Line |
|---|---|---|---|
| Jun 30 | 4,455.69 | 4,675.69 | +220.00 • 95 transactions • since Jan 4 |
| Sep 30 | 3,917.77 | 4,137.77 | Matches • 53 transactions • since Jun 30 |
| Dec 12, clean slate | −1,284.60 | 4,235.26 | +5,299.86 • 31 transactions • since Sep 30 |

The gaps add up to 5,519.86, the correction.

---

## 6. Risks

- **A line can turn from red to green with the update.** That happens where the bank's transactions were incomplete and
  Cashcaval agrees with the balance. The difference on the card doesn't change, because it was always about Cashcaval's
  account.
- **A mistake can hide in a green line.** A forgotten payment and a wrong amount of the same size cancel each other out. The
  bank's transactions had the same limit.
- **Up to Date without looking.** One tap records a balance that nobody read. The page shows the amount in large type
  beside the button, and Undo stays there.
- **Too many reminders.** Each account that was never checked is due right after the update. They share one banner and one
  notification, and each account can be set to Off.
- **Older versions.** A device on 7.5.0 goes on showing red lines for the same data, and never writes anything because of
  them.

---

## 7. Questions and decisions

1. **What checks a balance without a complete source [BC1].** **Decided:** §2. The alternative is a switch per account, "Only
   balances", which the user has to find and which is wrong as soon as a statement comes.
2. **How often a check is due by default [BC4].** **Decided:** every two weeks, on for all accounts, also those that exist.
   Many can be due right after the update.
3. **The amount that Up to Date records [BC4].** **Decided:** what the bank should show, going by its last balance, so a known
   difference stays visible. Cashcaval's own balance would settle it with a tap on the wrong button.
4. **The default order on Home [BC5].** **Decided:** Issues First.
5. **Correct It in Record Balance [BC2].** **Decided:** a row in the box that turns the sheet into Clean Slate. The two stay
   different things: a reading only compares, and a clean slate changes the account.
6. **How the account page changes with a bank transaction [BC3].** **Decided:** each section by itself (BC-01). A page that
   switches as a whole would bring back everything for one transaction typed by hand.
7. **Checks that fall on one day [BC4].** **Decided:** they stay together. Keeping each account's own rhythm would bring a
   notification every few days, for a page that is made for going through all of them at once.

---

## 8. Parts

Each part leaves `main` ready to release.

| Part | What it delivers | Needs |
|---|---|---|
| BC1 | Lines, the card and the first balance checked by Cashcaval's transactions (§5.1 to §5.3, BC-03) | — |
| BC2 | One form for Record Balance and Clean Slate (BC-04 to BC-06) | — |
| BC3 | The page without bank transactions, and working back (BC-01, BC-02, BC-14) | BC1, BC2 |
| BC4 | Reminders: the column, due dates, Balance Checks, the banner, the clocks, notifications (BC-07 to BC-11) | BC1, BC2 |
| BC5 | The order on Home, the drag handle, and the Review Queue card with its options (BC-12, BC-13, BC-15) | — |

BC4 changes the database schema, so it goes on top.

---

## 9. Out of scope

- **A page that sets many accounts to today's balance at once.** For a user with ten accounts and no shadow accounts yet,
  it would list the Cashcaval accounts with an amount field each, and add the shadow accounts and clean slates in one go.
- Reading the balance off a screenshot or a photo.
- Reminders by day of the week or of the month.
- Market values of a broker's positions. The balance that the user types can be the account's total value, and a clean slate or
  a transaction takes up the change.

---

## 10. Code and tests

Code paths are relative to `budget/lib/` and tests to `budget/`.

| Part | Code | Tests |
|---|---|---|
| BC2 One form for Record Balance and Clean Slate | `pages/external/balanceForm.dart` (the form), `pages/external/recordBalanceSheet.dart`, `pages/external/cleanSlateSheet.dart` | `test/balance_form_test.dart`, `test/record_balance_test.dart`, `test/clean_slate_sheet_test.dart` |
| BC5 Order on Home and the Review Queue section | `struct/external/accountOrder.dart`, `database/externalAccountsDao.dart` (`reorderAccounts`); `pages/homePage/homeExternalSettings.dart` (both sheets), `pages/homePage/homePageExternalAccounts.dart`, `pages/homePage/homePageReviewQueue.dart`, `pages/external/externalAccountsPage.dart` | `test/shadow_accounts_order_test.dart`, `test/home_review_queue_test.dart`, `test/home_external_accounts_test.dart` |
