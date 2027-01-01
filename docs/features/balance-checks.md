# Balance checks

How a shadow account works while it has balances and few or no bank transactions, and how Cashcaval reminds the user to
check them. Status: built, in the parts of §8. §10 has the code and the tests.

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
7. A user pays off a credit card in three transfers. The bank's app doesn't list them, books them one by one over the next
   days, and only the statement of next month shows them. The balances that the user types in between are right, and the app
   says so.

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
| Card whose notifications print the balance | The last notification of each day | Card payments only | Either of the two | Two weeks after the last payment |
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
- **"+"**, with the menu that the list of bank transactions has (EA-52): Insert Transaction, Record Balance, Clean Slate.
  The page of an account with sources has it too, so inserting by hand is at the same place on both.
- **Settings**: Name, Institution, Clean Slate, Check Reminder, Balance in the Bank App, Add Source, Remove Shadow Account.

A tap on the card opens Balance History. Its other findings stay out, because the lines below the card say them.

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

**With a source that lists everything**, such as the bank connection, the first balance is a line of the bank's transactions
like every later one. It starts as if there were a balance on the last day that the bank and Cashcaval agreed, which the card
names too: "Matches • 3 transactions • since Dec 14". Its sheet goes from "Last match Dec 14" over the bank's transactions
since to the balance. How far Cashcaval is off since that day stays on the card and in Balance Check (§5.7).

**When the two never agreed**, the line starts from Cashcaval's 0 before its first transaction, and it is off by what the bank
had then: "−350.00 • 35 transactions • since Aug 1". The sheet says "Bank before Aug 1: 350.00" under the difference and
offers **Clean Slate before Aug 1**, which opens Clean Slate with that balance at the end of the day before. "Correct ● Savings
by 350.00" and Add a Missing Transaction follow, as below.

The sheet of a balance that Cashcaval's transactions check offers, while it differs: "Correct ● Cash by −11.50" (BC-05 with
the balance filled in), Add a Missing Transaction (Cashcaval's own add page, with the amount, the account and a day in
between filled in), Change This Balance and Delete Reading. An account with a source also has Insert a Bank Transaction
(EA-52): when the user knows of a payment that the next statement will list, such as a rent that neither the notifications
nor a scan told of, the transaction waits in the review, and the statement joins it later. The correction takes up everything until that balance, so it can
be another amount than the line's own difference when an older line differs too.

Balance History (EA-40) shows the balances of such an account as the lines that the list of bank transactions has, each
with its day. Where the bank's transactions decide a line too, it keeps its cards, and the card of a balance that Cashcaval's
transactions check has the result of its line.

### BC-04 to BC-06: One form for Record Balance and Clean Slate

Both sheets have the same form, in the same order:

1. **Amount.** The label above the field says what to read off the app.
2. **Day and time**, as two chips. The day picker ends today, and a later time today is refused with "The time can't be in
   the future." An earlier day starts at its end. An amount that is typed after such a day was picked is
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
check. Each one shows the amount that the bank's app should show now, which is Expected balance with the offset added, and
the day of the balance that it comes from. A yellow clock marks the ones that are due.

- **Up to Date** records that amount as a balance of now.
- **Other Amount** opens Record Balance over the page.
- **An answered account stays in its place** until the page closes, with what was recorded and Undo. When the new balance
  differs, it offers Correct It and Add Transaction.
- **An account that differed before** keeps saying so. Up to Date confirms the bank's amount, not Cashcaval's.
- **An account without a balance** proposes what Cashcaval has.
- **Undo** takes one step back: first the correction, if the balance was recorded before it, and then the balance.
- **Add Transaction** starts with the whole difference, on a day before the newest balance that shows a part of it.
- **Under Later**, the tick is Up to Date, and a tap on the card is Other Amount. Accounts whose checks are off come last,
  because they belong to a round over all accounts too. Accounts whose Cashcaval account is archived aren't on the page.
- **A balance of an earlier day** that is too old to move the check leaves the account due.
- **Checked together, due together.** Recording a balance starts the time over (§5.4). Accounts with the same frequency that
  are checked on one day are due on the same day from then on, as one round with one notification. An account that should come
  at another time gets another frequency.

It opens from the banner on Home, the notification, the Shadow Accounts page and the settings search.

### BC-09: Home

- **A second banner**, "4 balances to check", under the one for overdue transactions. It has a switch of its own in Edit
  Home › Homepage Banner, on by default. Both come at once when Home opens, so nothing below them moves twice.
- **A yellow clock** beside the amount of an account whose check is due: on the card or the row of the Cashcaval account, and
  on the card of the shadow account, which also says "Check due". The warning sign for a balance that differs takes its place
  when both apply. Where an account's state is one line, such as on the Shadow Accounts page, it reads "Last checked
  Nov 15", and "No balance yet" while there is none. The app never says since when a check is due: the day of the last
  balance says more.
- **The Review Queue card**, while nothing waits for review, says "2 balances differ" when some do. "Balances match" is for
  when none does.

### BC-10 and BC-11: Reminders

Notifications gets a third block, Balance Checks, once there is a shadow account: a switch, the time of day (Check Time,
because the first block has an Alert Time), and a list with a row per shadow account, with its own switch and how often. A
tap on the row opens BC-11, which the account's settings open too. The choices are Off, every day, every week, every two
weeks, every month and every three months.

The list starts closed each time the page opens, under a header that counts the accounts with checks: "Accounts" over
"2 of 4 on". A tap on the header opens and closes it. The scheduled transactions of the block above are in a list of the same
kind. A list with one row has no header. The switch of Balance Checks leaves the accounts in place, because how often a check
is due counts without notifications too.

- One notification covers all checks that become due on a day: "2 balances to check", with the names of the accounts. It comes
  once. The banner and the clock stay until the balance is recorded.
- A check that was due before a notification could come, such as right after the update or after a restore, is told of at the
  next alert time, together with those of that day. A notification that shows goes when all of its accounts are checked.
- Each device remembers what it told of. They are scheduled again after a change of a balance, an account or a setting, after
  a sync, after the bank connection's updates in the background and at the start of the app, with calls to the phone only
  for what differs.
- A choice in BC-11 counts at once. Under the choices stands "Next check Jan 10", or "Last checked Dec 3" once it is due.
  The rows on Notifications say "Every 2 weeks · next Jan 10" or "· last Dec 3". The switch of a row turns the checks off,
  and on again as they were.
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
balances before the clean slate, each with its own check, in place of the four lists. The clean slate's own line says here
what its check comes to, instead of its correction. Record Balance starts at the end of the month before the clean slate, and
Add Transaction on the day before it. Each balance that the user adds splits the correction, and the lines say in which
months something is missing. Once nothing is left to correct, the page offers to remove the clean slate, as EA-65 does.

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
// Every how many days a balance is due to be checked, and 0 for never. Null counts as the default, 14.
IntColumn get checkEveryDays => integer().nullable()();
```

- **Null** says that the user hasn't picked a frequency, or that a version without the column wrote the row. With the default
  stored in every row, nothing would tell a user who chose two weeks from an older version that never knew of a choice.
- **Migration:** the column is added empty, so the accounts that exist are checked every two weeks too.
- **Sync:** the row syncs as a whole. A device on an older version sends the row without the column. The app then keeps the
  value it has, and doesn't take the default (`_checkDaysChoice` in `struct/syncRegistry.dart`).
- **Backups and Export to Cashew:** Cashcaval's own backup carries the column. Export to Cashew leaves external accounts out.
- **Months** are stored as 30 and 90 days, so a check never moves because a month is short.

`external_accounts.order` exists and holds the custom order. New settings: `externalAccountsOrder` (`issues`, `accounts` or
`custom`), `homeReviewQueueCards` (0, 1 or 3), `homeReviewQueueHideEmpty`, `showBalanceChecksBanner`,
`notificationsBalanceChecks`, `balanceChecksNotificationHour` and `balanceChecksNotificationMinute` (10:00).

A device keeps the record of its scheduled notifications and of the checks that they tell of in its preferences
(`balanceRemindersPlan` and `balanceRemindersTold`). Nothing else is stored. Which source covers which days, the lines and the due dates are worked out on each read, so older
data gets the new checks without a step of its own.

---

## 5. Calculations

### 5.1 What covers the time between two balances

For a balance `b` and the one before it, `p`, the bank's transactions are complete when every day from `p` to `b` is
covered by one of these, alone or together:

- the period of a complete statement that was applied;
- the days that an app scan read in full (`ScannedDays`). The day of the latest scan, which wasn't over then, counts for its
  own balance and up to the last payment that the app showed;
- the days that the bank connection has fetched, and the two days after its last update. Its imports aren't marked as
  complete (external plan, status), so this rule reads their periods by themselves, up to the last successful update
  (`external_source_states.last_success`): an update without anything new stores no import. The two days are there because
  the next update brings them: without them, the checks would change between two updates.

When `p` stands for the end of its day, such as a statement's closing balance, the first day that counts is the one after it.
`completeDays.dart` works the days out.

### 5.2 The check of a line

`V` is the balance and `K` Cashcaval's balance at the same time, as in external plan §7.5.1. `K` holds an entry as a clean slate
does (external plan §7.9.5): the bank says when the money of a linked entry moved, and any other entry goes by its own date.
So a fee that the user entered on the day of its old purchase counts on the day of its bank row. An entry that a suggestion
proposes for a bank transaction goes by the bank as well, until the user confirms or rejects it. That holds for one entry,
for several that make up one bank transaction, and for one that several bank transactions make up.

- **A fee, or money that came back the same day**, goes with the bank transactions of its entry when those add up to the net
  and not to the entry alone (`entryNet.dart`). With a bank transaction of its own, it counts by itself. So does an item of a
  receipt, because the receipt can have a bank transaction for the rest.
- **On the day of a balance with a time**, the entry's time decides when the bank gives only the day. A dinner at 20:00 isn't
  in a balance of 14:00. A clean slate stays as its correction was worked out.
- **A payment that a later refund cancels out** counts in `K` for as long as the balance holds it alone.

```
bank(b)      = Σ bank transactions between p and b − (V(b) − V(p))
cashcaval(b) = (K(b) − K(p)) − (V(b) − V(p))
```

1. Complete: the gap is `bank(b)`.
2. Not complete, and there are bank transactions in between with `bank(b)` = 0: the line matches because of them.
3. Not complete otherwise: the gap is `cashcaval(b)`.
4. Without a balance before it, or after a start without a balance: the gap is `K(b) − V(b)`. When every day is complete since
   Cashcaval's first transaction, or since that start, the line is one of the bank's transactions instead, and starts at the
   last match (§5.7). Statements that reach back six months while Cashcaval has a year don't cover those days.

A gap of 0 matches. The sign is that of external plan §7.9.3: "+48.00" when the transactions come to 48.00 less spent than
the balance shows. The count and "since" on the line are about the transactions that decided. A receipt with items counts as
one. "N balances don't match" counts the lines that the bank's transactions decided, because the others are what the
difference on the card consists of.

Moving unsure rows to the other side of a line (external plan §7.9.2) stays a matter of the bank's transactions.

### 5.3 The numbers of the card

- **Expected balance** `E` = the last balance + the bank transactions since. When the time since isn't complete, Cashcaval's
  transactions that no bank transaction is linked to count in `E` as well. Each payment counts once:
  - An entry that waits for review as the suggestion for a bank transaction is that bank transaction, so only the bank's
    amount counts. Once the user rejects the suggestion, both count. A fee in the bank transaction of its entry doesn't
    count again either.
  - A payment of the last balance's day whose entry says that it came later (§5.2) counts in `E`.
  - When the bank transactions alone already bring `E` to `K(now)`, they confirm it as they do for a line (§5.2, 2), and
    Cashcaval's don't count in `E`.
- **Difference** = `E` − `K(now)`. The newer transactions are on both sides, so the line "without 2 newer transactions" is
  only for accounts whose sources are complete.
- **Not booked yet** = the payments that the last balance waits for (§5.6). The card has a row for them under Expected
  balance while there are any, and the difference is `E` + them − `K(now)`. So `E` stays what the bank's app shows today,
  also on the Balance Checks page, and they are no difference.
- **Transactions ±** = `E` + the gaps of the lines that the bank's transactions decided. The row shows when there is at least
  one such line after the clean slate, or while a source is complete up to now.
- **Most likely** (external plan §7.5.2) names no Cashcaval transaction as missing at the bank while the account has no
  source: then every one of them is.

### 5.4 When a check is due

`due` = the day of the last balance + `checkEveryDays`. The check is due from the start of that day. The time always counts
from the balance and never from the day that the check was due, so a check that comes late or early moves the next one.

- Every balance of the bank's counts, whoever reported it: a reading, a clean slate, a statement, a scan, a notification,
  the bank connection. A clean slate that is as in Cashcaval doesn't, because the bank never gave that balance.
- The day of the bank connection's balance is that of its last successful update (`external_source_states.last_success`),
  once it has reported a balance. Some banks date a balance by the last movement, so an account without one would become due
  although it updates every day. When the updates stop or fail, the check is due that long after the last good one.
- An account without a balance is due from the day it was added. In the order of BC-12 and in its one line it still counts as
  "No balance yet".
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

An account with several sources, on December 20: Cashcaval has transactions since January, the statements cover June to
November, an app scan read December 3 to 8, and notifications told of two card payments since. Nobody listed the rent of
December 2, and nobody knows of a transfer of 100.00 on December 14.

| Balance | What covers the time before it | Line |
|---|---|---|
| Jun 30, statement | June. Cashcaval has five months more | Cashcaval's: what was wrong from January to June |
| Jul 31 to Nov 30, statements | All of it | The bank's: Matches |
| Dec 9, app scan | Not December 1 and 2 | Cashcaval's: Matches, because it has the rent |
| Dec 15, typed | Nothing since December 10 | Cashcaval's: "−100.00 • 2 transactions • since Dec 9" |

The user can insert the transfer as a bank transaction, as soon as they know of it. The December statement joins it, and from
then on decides all of December.

### 5.6 Payments that the bank books later

The repayment of a card, or a transfer between two banks, can take a few working days to arrive. Until then the bank's
balance lacks it, and the bank's app may not list it at all before the statement. Cashcaval has it from the day it was made,
and so has a transaction that the user inserted by hand (EA-52).

A line that doesn't match therefore looks for payments that may still be on their way:

- a bank transaction that **only the user typed**;
- **money that comes in** and only Cashcaval has. What goes out leaves at once, so it counts only where the balance leaves
  out pending payments (EA-38).

A payment qualifies up to 10 days after its date (`longestBooking`), which covers a few working days with a weekend and
holidays. When one, two or three of them make up the whole gap, or those that the line before was still waiting for, the
line matches without them: "Matches • 3 transactions • +5,000.00 not booked yet". Nothing is left out for a part of a gap.
Fewer come first, then the newest. Which payment it was doesn't matter for the sums, and the statement tells later.

The next line starts with them. Those that have arrived count there, and the others go on waiting. After the 10 days, the
line is red by what never came.

Record Balance shows the sum as "Not booked yet" between Cashcaval's balance and the result, and doesn't offer to correct
the account then: a correction would take the payments out of it again. A clean slate still holds every payment by its date.

When the statement or the bank connection lists the money by the day it arrived, up to 10 days after the typed one and with
the same amount, the two become one transaction, whatever their names. From then on the bank's day counts.

Three repayments of Dec 28 on a card that owed 5,000.00 on Dec 26, with 60.20 spent on the 27th and 211.83 on the 29th:

| Balance | V | Line |
|---|---|---|
| Dec 29, 00:35 | −5,060.20 | Matches • 1 transaction • +5,000.00 not booked yet |
| Dec 30, 19:59 | −2,772.03 | Matches • 4 transactions • +2,500.00 not booked yet |
| Dec 30, 20:04 | −272.03 | Matches • 1 transaction • since 19:59 |

The bank had booked 2,500.00 by 19:59, and the other two, of 1,800.00 and 700.00, have the same sum. Nothing tells which
came first, so the line takes the single one for the one that waits.

### 5.7 The first balance of a source that lists everything

The bank's complete transactions give its balance on every earlier day: `Bank(d)` is `V(b)` without the transactions that the
bank posted after `d`. `K(d)` is Cashcaval's balance by the rules of §5.2, so a payment that the bank posts days later moves
both on the same day. The line starts from a balance that nobody read, `V(start)`:

1. **The last match**: the end of the latest day before `b` on which `Bank(d) = K(d)`, within the tolerance of amounts at the
   day's rate. `V(start)` is what both had. The walk goes back to the day before Cashcaval's first transaction. Before that,
   an agreement would only say that the bank had nothing. It stops at a transaction whose worth isn't known.
2. **Cashcaval's first transaction**, when there is no such day. `V(start)` is Cashcaval's 0 at the end of the day before, and
   the bank had something else then: "Bank before Nov 2". No transaction explains that part, so the way out is a clean slate
   there.
3. **Cashcaval's first transaction**, when `b` itself agrees. `V(start)` is what the bank had, so the line matches.

```
gap(b) = V(start) + Σ bank transactions between the start and b − V(b)
```

The line then works as any line of the bank's transactions, with payments that the bank books later (§5.6) and the most likely
cause.

- **It can only be off** by what the bank had before Cashcaval's first transaction, or by a transaction that only a notification
  or the user told of. The bank doesn't have such a transaction, or it is too new for the bank's list. A day counts as a match
  when the two sides agree with or without it. While one is at most 10 days older than `b`, the line doesn't say what the bank
  had before.
- **After a start without a balance**, the walk goes back to the start and no further. The start's own balance is worked back
  from `b`, so it counts as a match when Cashcaval had as much: "since Nov 13" for a start on Nov 14. Otherwise `V(start)` is
  what Cashcaval had by then, and "Bank before Nov 14" is the balance that was worked back.
- **Last match** on the card (external plan §7.5.2, step 4) is `b` when both sides agree there, and otherwise the line's own
  start, for every day up to the first balance. After it, the card walks back from the newest balance.
- The line isn't counted in "N balances don't match", nor in Transactions ±, because it differs from what Cashcaval had and not
  from the bank's transactions.

The account "Northbank current" has a bank connection that lists everything since August, and Cashcaval has transactions
since Nov 2. The bank reports 1,374.50 on Dec 28. The user typed a dinner of 40.00 on Dec 15 that the bank never had:

| Day | Bank | K | |
|---|---|---|---|
| Dec 14 | 1,400.00 | 1,400.00 | The last match |
| Dec 15, dinner in Cashcaval −40.00 | 1,400.00 | 1,360.00 | |
| Dec 18, books −25.50 | 1,374.50 | 1,334.50 | |
| Dec 28 | 1,374.50 | 1,334.50 | "Matches • 1 transaction • since Dec 14". The card has the difference of 40.00 and "Last match Dec 14" |

If the bank had 200.00 before Cashcaval's first transaction and there is no dinner, it reports 1,574.50 and no day agrees:
"−200.00 • 5 transactions • since Nov 2", with "Bank before Nov 2: 200.00".

---

## 6. Risks

- **A line can turn from red to green with the update.** That happens where the bank's transactions were incomplete and
  Cashcaval agrees with the balance. The difference on the card doesn't change, because it was always about Cashcaval's
  account.
- **A mistake can hide in a green line.** A forgotten payment and a wrong amount of the same size cancel each other out. The
  bank's transactions had the same limit.
- **A wrong entry can pass for a payment on its way.** Money that Cashcaval has twice, or that never comes, stays green for
  up to 10 days when a balance is off by exactly its amount. The line says that it isn't booked yet, and turns red after
  that.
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
8. **Payments that arrive days later [BC1].** They are left out of a balance when that settles it exactly (§5.6). The
   alternative is a mark that the user sets on each payment, and takes off when it arrives.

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
| BC1 Balances checked by Cashcaval's transactions | `struct/external/completeDays.dart` (§5.1), `struct/external/cashcavalLines.dart` (§5.2 and §5.3), `struct/external/firstBalance.dart` (§5.7), `struct/external/reconcile.dart` (`lines`, `bankLines`, `entriesBetween`), `struct/external/balanceLines.dart`, `struct/external/latePayments.dart` (§5.6), `struct/external/merge.dart` (`arrived`); `pages/external/balanceLineRow.dart`, `pages/external/balanceHistoryPage.dart`, `widgets/balanceNumbersCard.dart` | `test/cashcaval_lines_test.dart`, `test/first_balance_test.dart`, `test/first_balance_sheet_test.dart`, `test/balance_by_cashcaval_test.dart`, `test/late_payments_test.dart`, `test/balance_mixed_sources_test.dart` (a year of transactions, statements of six months, a scan, notifications, and the next statement) |
| BC2 One form for Record Balance and Clean Slate | `pages/external/balanceForm.dart` (the form), `pages/external/recordBalanceSheet.dart`, `pages/external/cleanSlateSheet.dart` | `test/balance_form_test.dart`, `test/record_balance_test.dart`, `test/clean_slate_sheet_test.dart` |
| BC3 The page without bank transactions, and working back | `pages/external/externalAccountPage.dart` (the sections and `LastBalances`), `widgets/balanceCheckCard.dart` (`byHand`), `pages/external/slateReview.dart` (`StretchBalances`), `pages/external/reviewQueuePage.dart`, `pages/external/linkExternalAccountSheet.dart`, `pages/settingsSearch/settingsEntries.dart` | `test/account_by_hand_test.dart` |
| BC4 Reminders: due dates | `database/externalAccountsDao.dart` (`watchLastBalances`, `setCheckDays`), `struct/external/balanceDue.dart` (§5.4), `struct/syncRegistry.dart` | `test/balance_due_test.dart`, `test/migration_test.dart` |
| BC4 Reminders: the Balance Checks page | `pages/external/balanceChecksPage.dart` | `test/balance_checks_page_test.dart` |
| BC4 Reminders: the banner, the clocks and the settings | `pages/homePage/homePageBanners.dart`, `widgets/balanceDueMark.dart`, `widgets/balanceCheckCard.dart` (`BalanceMark`, `BalanceCheckLine`), `pages/external/checkReminders.dart`, `widgets/collapsibleSettings.dart`, `pages/external/externalAccountsPage.dart` | `test/check_reminders_test.dart`, `test/reminder_lists_test.dart` |
| BC4 Reminders: notifications | `struct/external/balanceReminders.dart`, `struct/notificationPlans.dart` | `test/balance_due_test.dart`, `test/balance_reminders_app_test.dart` |
| BC5 Order on Home and the Review Queue section | `struct/external/accountOrder.dart`, `database/externalAccountsDao.dart` (`reorderAccounts`); `pages/homePage/homeExternalSettings.dart` (both sheets), `pages/homePage/homePageExternalAccounts.dart`, `pages/homePage/homePageReviewQueue.dart`, `pages/external/externalAccountsPage.dart` | `test/shadow_accounts_order_test.dart`, `test/home_review_queue_test.dart`, `test/home_external_accounts_test.dart` |
