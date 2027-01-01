# Transactions in another currency

Status: built. Mockups:
[mockups/transaction-currency.html](mockups/transaction-currency.html), screens TC-01 to TC-14, TC-16 and TC-17.

Paths are relative to `budget/lib/` unless they start with `docs/` or `test/`. Banks, merchants, rates and
amounts in this file are invented.

## 1. Goal

A user pays 12.00 EUR for a dinner with a card of their RON account. The bank takes 12.00 EUR at a rate
that it picks when it books the payment, days later. The transaction should say 12.00 EUR from the first
minute, count a sensible number of RON until the bank decides, and then count exactly what the bank took.

A transaction gets a currency and an amount of its own beside the amount that its account pays. The account's
amount is an estimate, marked "≈", until the bank books the payment or the user types what the account was
charged. An estimate knows that it is one, so the bank's amount replaces it instead of raising a conflict or
adding the payment a second time.

### User stories

1. A user on a trip types 12.00 EUR, picks nothing else, and sees "≈ lei59.64" leave their RON account.
2. The bank app shows a better rate. The user types it, and the RON amount follows.
3. The user reads "61.18 RON" in the bank's app and types that. The rate follows, and the "≈" goes.
4. The statement or the bank connection brings −61.18 RON. The transaction takes it by itself. The user
   does nothing.
5. A notification says "12.00 EUR paid at BookNook". Cashcaval adds the payment at once, and the booked row
   joins it two days later. There is one transaction the whole time.
6. A user withdraws 100.00 EUR at a cash machine with their RON card. Their EUR cash account gets exactly
   100.00 EUR. The RON side is an estimate until the bank books it.
7. A user scans a restaurant receipt in EUR. The items stay in EUR, as printed, and add up to the receipt.
8. A user has a subscription of 9.99 USD. Every month says 9.99 USD, and each month's RON amount is that
   month's.
9. A shop refunds the 12.00 EUR. The purchase shows as refunded in full, and the user sees what the exchange
   cost them.
10. A holiday budget in EUR counts the dinner as exactly 12.00 EUR, before and after the bank books it.

### Without the feature

- A transaction has the currency of its account. To enter 12.00 EUR, a user needs a EUR account, picks it on
  the number pad and taps the conversion button, which switches to the primary account and writes 59.64 over
  the 12.00. The 12.00 EUR is lost.
- A statement or the bank connection that gives both amounts writes the bank's rate on the linked
  transaction ([historical-exchange-rates.md](historical-exchange-rates.md#rates-from-statements)). The add
  page then shows "€20 · statement rate, 1 EUR = 5.0900 RON". Lists don't.
- A bank row without an amount in RON waits under Unmatched. Add starts from the day's rate, and the
  transaction it makes is an ordinary one of −59.64 RON. The bank's −61.18 then shows as "Amounts differ".
  When the bank's row lacks the 12.00 EUR and lies outside the merge threshold, it waits as a second payment
  ([external-accounts.md §5.6](external-accounts.md#56-review-queue-ea-24-to-ea-29)).

### What people ask for

Cashew's issue tracker has this request since January 2024 (#109), and closes every later one as its duplicate
(#187, #527, #533, #913, #1169). Its answer is the conversion button above, because "each account can only
have one currency tied to it". The requests agree on four things: pick the currency on the number pad,
remember the last one, see both amounts, and set the rate per transaction.

| App | What it does |
|---|---|
| Firefly III | Stores both amounts and works neither out. Lists show the account's amount, then the foreign one. Users ask for the missing amount to be filled in |
| Toshl | Foreign amount, rate and home amount, each editable, and the others follow. Lists show the foreign one |
| YNAB | No second currency. Its guide says to estimate, flag the entry and correct it once it clears. A wrong estimate can leave a duplicate |
| Pleo | Calls the first amount "authorised", an estimate, and the second "settled", which may differ because the rate moved |

None of them documents an estimate that turns into the bank's amount by itself.

## 2. The model

| Term | Meaning |
|---|---|
| Original amount | What was paid, in the currency it was paid in: −12.00 EUR. The same words as for bank rows |
| Account amount | What the account paid, in its own currency: −59.64 RON. This is `amount`, which every balance and total reads |
| Rate | RON for one EUR |
| Estimate | An account amount that nobody has confirmed. It shows with "≈" |
| Settled | An account amount that the bank booked |

**The two amounts are stored. The rate is worked out from them**, except while the user has typed a rate: then
the rate is stored, and the account amount is worked out from it. A fourth value says where the account amount
comes from:

| Source of the account amount | Shown | What replaces it by itself |
|---|---|---|
| `dayRate`: the original amount at the rate of its day | ≈ 59.64 | Any amount that the bank reports |
| `userRate`: the original amount at the rate that the user typed | ≈ 61.20 | Any amount that the bank reports |
| `bankPending`: the bank's amount while the payment is pending | ≈ 60.95 | A later amount of the bank |
| `userAmount`: typed by the user | 61.18 | Nothing |
| `bankBooked`: booked by the bank | 61.18 | A corrected amount of the bank |

**The rule for the user is one sentence: an amount with "≈" takes the bank's, an amount without it is asked
about.**

A transaction in its account's currency has none of this and behaves as before.

### The bank's side and the user's side

A payment is stored twice, as every payment of an account with an external account is today:

- **The external transaction** holds what the sources reported, one row per source. Its page shows these rows
  under Seen By ([EA-23](external-accounts.md#55-external-transactions-view-ea-22-ea-23)). It never shows an
  estimate.
- **The transaction** is the user's: title, category, date, original amount and account amount.

A link joins the two. The dinner of 12.00 EUR, with a notification and a bank connection:

| When | External transaction (TC-16, TC-17) | Transaction |
|---|---|---|
| Nov 12, the notification "12.00 EUR" | New, with one row: −12.00 EUR, nothing in RON | Added directly and linked: 12.00 EUR, ≈ 59.64 RON |
| Nov 14, the bank's row of −61.18 RON | The row joins as the second one. The merged values are −61.18 RON from the bank, −12.00 EUR from the notification, booked Nov 14 | Takes the 61.18 RON. The "≈" goes, and the rate becomes 61.18 ÷ 12.00 |

**The account amount is all that crosses the link**, with the original amount when Use Bank Amount or Add takes it. The
title, the category and the date of the transaction stay, and the booking date stays with the bank's row.

Without a notification, the external transaction appears on Nov 14 with the bank's row alone. The matching links it to the
transaction that the user typed, and the transaction takes the amount in the same step.

### Why the account amount is stored

Every balance, budget and total sums `amount` in SQL, and an old balance must not move because a rate was
downloaded. An estimate is therefore worked out when it is saved or paid, and stays until one of the edits
in §5.1 or the bank changes it. The only exception is an estimate that had to do with another day's rate, which takes
the rate of its own day once that arrives (§5.7). People who used apps that converted old records again at today's rate
complain about it.

### How it fits the fixed rates

The three rate columns of [historical-exchange-rates.md](historical-exchange-rates.md) stay the place that totals
read. A transaction with an original amount also fills them: 1 RON = 12.00 ÷ 61.18 EUR. Budgets in EUR, "How
This Total Is Converted" and the CSV therefore keep working from the same columns.

A payment that was entered in RON, and that a linked statement says was 20.00 EUR, gets those 20.00 EUR as its original
amount (§5.8). Only receipts and transfers keep the statement's rate without one. Their rows show "€20" as
well, worked out as amount × rate.

## 3. Screens

The mockups follow screenshots of the pages in 7.2.0. Existing pages keep their layout, and each caption names what is
new.

Amounts follow the Number Format setting, original amounts too. Its Currency Label shows the symbol, "€12", or the code,
"EUR 12". The symbol or the code stands before or after the number, and bank pages show every decimal, "−€12.00". The
mockups show the format of an English phone with the symbol. Rates keep the codes, "1 EUR = 4.9700 RON", and a bank's
raw text stays as the bank wrote it.

### 3.1 The number pad (TC-01, TC-02)

- The currency stands on the amount's row, as a button at its end: "€12 [EUR ▾]". A long amount shrinks for it. It
  starts with the account's currency every time, because a wrong currency costs more than a tap.
- The button takes the place of the conversion button, which converted the amount and switched the account. Pads
  without an account picker never had that one.
- With another currency picked, a line under the amount shows the account amount as it is typed: "≈ lei59.64".
- A tap opens the sheet "Select Currency" (TC-02). It holds the currency picker of the account page
  (`widgets/currencyPicker.dart`) in another order: the account's currency, up to three that the user paid in during
  the last 30 days, those of the user's other accounts, then the usual ones and "View All Currencies". Another currency
  takes two taps.

### 3.2 The add and edit page (TC-03 to TC-05)

- The page already shows "€12" with "lei59.64" below it for an account in EUR. An account in RON gets the same
  header for a payment in EUR, as "€12" with "≈ lei59.64".
- The rate line at the bottom of the header reads "1 EUR = 4.9700 RON on Today", where the date is the day of the rate,
  or "… · your rate", "… · pending at the bank", "… · bank's rate". With a typed account amount, it holds the rate alone.
  It turns amber when the rate is more than 10 % off the day's.
- The rate line is faint grey on the category's colour today, and hardly readable. It gets a light colour there.
- The day the bank booked the payment isn't shown here. The transaction knows only that its amount came from the
  bank. The date belongs to the bank's row, which a long press on the bank box opens (EA-30).
- A tap opens the **Exchange Rate** sheet (TC-04). It keeps its two fields, "1 EUR = … RON" and "Amount in RON", and its
  choice "Fixed rate" becomes two:
  - **Rate of the day**: 1 EUR = 4.9700 RON on Today.
  - **My rate**, "Estimate". Typing in the rate field picks it.
  - **Amount charged**, "Final". Typing in the amount field picks it.
- The end of a row says how far its rate is from the rate of the day, such as "+1.8%": for My rate and
  Amount charged while they are picked, following each typed digit, and always for the bank's rate, pending or booked.
  A plus means that the other currency cost more than that day. It is amber beyond 10 %, like the rate line. Without a
  known rate of the day there is none.
- Once the bank booked the payment (TC-05), the sheet starts with "Booked by the bank", selected, and offers only Amount
  charged besides. The rate field and "Use Rate of the Day" go, because no estimate is left to choose.
- The sheet of a transaction without an original amount stays as it is, and its fixed rate shows the same difference.

### 3.3 Lists and details (TC-06)

- The large amount is the account's, with "≈" while it is an estimate. Under it stands the original one, "€12", in
  the second line that rows of an account in EUR have today. The column of large amounts then adds up to the day
  total, and it reads like the bank's own list.
- The small line has room for one amount. The original one takes the place of the converted one, which stays on
  the transaction's page.
- In a EUR budget the small line is what the budget counts.
- Totals carry no "≈". "How This Total Is Converted" gets a line "2 estimates · lei104.60", and its ⓘ also shows next to a
  total that holds estimates and no conversions. In a EUR total it counts such payments "as paid".

### 3.4 When the bank's amount arrives (TC-07 to TC-10, TC-16, TC-17)

- **It fits**: the transaction takes it. Matched (TC-07) lists it with a third line, "−€12.00 · estimate was
  ≈ −lei59.64", and Undo. The estimate is worked out for the row, so nothing is stored for it. Matched lists automatic
  links of the last 14 days today. It also lists a payment that settled in that time, whoever made the link, such as one
  that "Add directly" added.
- **It has no original amount, and is further off than the merge threshold but at most 10 %**, or at most 25 % under
  the same name (TC-08): a card under Suggested pairs the bank row with the transaction. Its reason reads
  "−€12.00 · lei4.46 over the estimate · same day".
- **It contradicts a final amount** (TC-09): "Amounts differ", with Use Bank Amount and Keep Mine.
- **A notification in another currency** (TC-10) is added directly when the account is set to that. It no longer
  waits under Unmatched. The bank's side shows −€12.00 alone, as today, because nobody reported RON yet.
- **The external transaction** (TC-16 before, TC-17 after) keeps its page (EA-23). Only its In Cashcaval row changes: it
  shows both amounts of the transaction, with "≈" while the account's is an estimate.

### 3.5 Receipts, transfers, subscriptions, refunds, search (TC-11 to TC-14)

- **Receipt** (TC-11): the page works in the receipt's currency. Items, unit prices, Keep Total and "not
  itemized" are in EUR. The header shows "≈ lei234.58" in the place of the category's name, as for every transaction, and
  the rate line.
- **Transfer** (TC-12): the user types 100 on the EUR side. The only new thing on the page is the "≈" before the lei497
  of the other side.
- **Subscription** (TC-13): "$9.99" is the amount that repeats.
- **Refund** (TC-14): the pad opens in the purchase's currency, with what is left of it. The card "Refunds and
  Returns" counts in that currency, "Paid €12 · back €12 · net €0", and gets the line "Exchange difference −lei0.87".
- **Search**: the filters stay as they are. The amount range also finds an original amount, so 12 finds "€12".

## 4. Data model

### 4.1 Columns

On `Transactions`:

```dart
  // Cashcaval: what was paid, signed like `amount`, in originalCurrency. Null for a transaction in its
  // account's currency.
  RealColumn get originalAmount => real().nullable()();
  // Lower-case code, as in wallets.currency.
  TextColumn get originalCurrency => text().nullable()();
  // Where `amount` comes from while there is an original amount.
  IntColumn get amountSource => intEnum<AccountAmountSource>().nullable()();
```

```dart
// Stored by index in transactions.amount_source. Append only.
enum AccountAmountSource { dayRate, userRate, userAmount, bankPending, bankBooked }
```

No new table, no index and no delete log type. `struct/transactionCurrency.dart` is the one writer of the three
columns, and of the rate columns of such a transaction. `struct/compositeCurrency.dart` splits the amounts of a
composite with it. They keep these invariants:

1. The three columns are all null or all set. The original currency is never the account's.
2. `original_amount` and `amount` have the same sign.
3. `exchange_rate_currency` is the original currency. `exchange_rate` is `original_amount / amount`, unrounded. With
   `userRate` it is 1 ÷ the rate that the user typed. The origin is `user`, or `statement` when the original amount came
   from the bank and goes with the link (§5.8).
4. The items of a composite that have an original amount share `original_currency` and `amount_source`. An item
   without one is exact, in the account's currency, such as the fee of a transfer. The rate columns stay shared by
   all items.

`unit_price` of an item is in the original currency when there is one: quantity × unit price is the original
amount. `composite_transactions.total` stays in the account's currency and says, as today, that the total is
locked. The locked total in the original currency is the sum of the items' original amounts.

### 4.2 Migration

Schema 1015 adds the three columns with `_addColumnOnce` and fills in nothing.

### 4.3 Sync

- The columns travel with the row.
- A device on an older version skips the files of the newer ones until it is updated. What it changes reaches them with
  the three columns null and a newer row version. A `SyncChoice` keeps the columns while the newer row still has the
  user's rate in the original currency.
- When that device also changed the amount, the columns no longer fit each other. `repairTransactionCurrencies`, which
  runs after each merge and after a restored backup, then keeps the amount, sets `userAmount` and works the rate out
  again. A rate that the device took off, or fixed in another currency, ends the original amount.
- Settling and the repair leave the modification time alone, because every device does them by itself. Two devices write
  the same values, and a change that the user made on another device wins over them. The match run after the merge then
  settles the payment again.
- When one device unlinks a bank row and another one edits an item of the same receipt before it has seen that, the edit
  wins and the receipt keeps the bank's amount without a linked row. Nothing turns it back into an estimate, because
  the payments of a removed external account are in the same state and keep what the bank booked.

### 4.4 Backups, CSV, links and Cashew

- **Cashcaval backups** hold the columns.
- **CSV export** adds `original amount`, `original currency` and `amount source` after the rate columns. The import
  reads them back.
- **App links**: `/addTransaction` and `/addTransactionRoute` take `currency`, such as `amount=-12&currency=EUR`.
  `amount` is then the original amount. An optional `accountAmount` gives what the account was charged. Without
  `currency`, a link means what it meant before. A code that Cashcaval doesn't know is an error, not a guess.
- **Export to Cashew** keeps `amount`, so balances agree, and appends one line to the note in place of the fixed
  rate's: "12.00 EUR at 1 EUR = 5.0983 RON", or "… (estimate)".

## 5. Rules

### 5.1 What an edit does

`round` is half away from zero, to the account's decimals.

| Edit | Original amount | Rate | Account amount |
|---|---|---|---|
| Original amount, while the account amount is an estimate | Typed | Stays | original × rate, ≈ |
| Original amount, while it is final | Typed | Worked out | Stays |
| Currency | Same number | The day's rate of the new one, unless the account amount is final | Worked out, or stays when final |
| Currency back to the account's | Goes | Goes | The number that was typed |
| Rate | Stays | Typed | original × rate, ≈ |
| Account amount | Stays | Worked out | Typed, final |
| "Rate of the day" | Stays | The day's | original × rate, ≈ |
| Date | Stays | The new day's with `dayRate`, else stays | Follows the rate |
| Another account in the same currency | Stays | Stays | Stays |
| An account in a third currency, also in bulk | Stays | The day's | original × rate, ≈ |
| An account in the original currency | Goes | Goes | The original amount |
| Expense to income, or back | Changes its sign | Stays | Changes its sign |
| Duplicate, a pinned transaction, the next occurrence | Copied | The day's | original × rate, ≈ |
| Mark as paid | Stays | The day of the payment, with `dayRate` | original × rate, ≈ |

- A final amount doesn't follow the original one, because it says what the account paid. A typo there shows as an
  amber rate.
- A typed rate belongs to one payment, so copies start from the day's rate.
- **The rate of the day** is the one of [historical-exchange-rates.md](historical-exchange-rates.md#rules), custom
  rates included. The setting "Convert past amounts at the rate of their date" has no say in it.
- A currency that no account uses may have no rate for a past day yet. Picking it fetches that day, and today's
  rate stands in until then.
- **Without any rate** the page asks for the rate or for the amount charged before it saves. It never takes 1:1.

### 5.2 Totals

- **In the account's currency**: `amount`, estimate or not.
- **In the original currency**: `original_amount` itself, without a rate. `convertedAmountSql` and
  `transactionAmountIn` get this case before the fixed rate.
- **In a third currency**: the original amount at the day's rate, which is what a fixed rate does today.
- With "Convert past amounts at the rate of their date" off, totals convert `amount` at today's rate as in
  Cashew. The original amount still shows.
- **Balances** sum `amount`. A goal or loan in the original currency counts the original amount: a loan of
  100.00 USD that was repaid with 80.00 EUR is settled when the repayment says 100.00 USD.

### 5.3 Settlement

The bank's amount reaches a transaction through its link to an external transaction, at the points where
statement rates are written today (`syncStatementRate`).

1. The amount comes from the external transaction. A statement, a booked bank row and an API row give
   `bankBooked`; a pending bank row, a scan or a notification with an amount in RON gives `bankPending`.
2. The transaction takes it when its own amount is an estimate, and when both of these hold:
   - the original amounts agree, or the bank gives none;
   - the rate that results is at most 10 % off the day's, the test of statement rates. For 12.00 EUR at
     4.9700, that is 54.22 to 66.27 RON.
3. Otherwise "Amounts differ" asks, or "Group doesn't add up" for several external transactions. Use Bank Amount takes the
   bank's original amount along when it gives one. Of several, the sum of the original amounts counts, without the rows that
   name none, such as an exchange fee. It isn't offered when they name different currencies.
4. Several external transactions that link to one transaction, such as a payment and its exchange fee, settle it
   with their sum, once all of them have an amount.
5. **A composite** takes the bank's amount as its total. Its exact items keep theirs, and the rest is split over the
   items with an original amount, by that amount and rounded down to the cent. When the bank names another original
   amount, Use Bank Amount first gives the difference to the Rest
   ([repeating-receipts-and-fees.md §3.4](repeating-receipts-and-fees.md#34-when-the-paid-amount-of-a-receipt-differs)). The cents left over go to the items
   with the largest remainders, the first item first. The 10 % of rule 2 apply to the rest.
   Paired legs in the account's currency follow their items. Paired legs in the original currency hold the
   original amount and never move.
6. **A typed rate** is replaced and not kept. It was the user's best guess until the bank decided.
7. **Unlink, Change and Undo** turn a settled amount back into an estimate at the day's rate, so that the right
   bank row can settle it. A payment that has its original amount from the bank is in the account's currency again (§5.8). Unlinking the whole external account, or removing a source, leaves the amounts.

A transaction with `userAmount` that agrees with the bank to the cent becomes `bankBooked` and asks nothing. So does one
with `bankPending` when the bank books the same amount, whatever rate that gives.

**A payment that is due** and that a bank row pays (Mark Paid on a suggestion, Link to Existing, or the bank box on its
page) takes what the bank says at once, as Use Bank Amount would, because the user has just said that the two are the same
payment. Rule 2 has no say in it:

- It gets the bank's amount, or the sum of several rows, as `bankBooked` or `bankPending`. The rate may be more than
  10 % off. The rate line is amber then.
- It gets the original amount that the bank names, also one in a third currency. A composite takes a difference as its
  Rest, as in rule 5. The other side of a transfer, when it is paid along with this one, follows.
- It keeps its own original amount when the bank names none, when several rows name different currencies, and when a
  composite or a transfer would need another currency.
- The next occurrence has the scheduled original amount at the rate of its day. Undo makes the payment due again with the
  amounts that it had.

An entry that was paid before the link follows rules 1 to 7.

### 5.4 Matching and merging

These change [external-accounts.md §7.2 and §7.4](external-accounts.md#72-merging-source-rows-into-external-transactions).
The merge threshold is `softAmountTolerance`, 5 % in the examples.

1. **An original amount is an exact amount.** When an entry and a bank row have original amounts in one currency
   that agree within half a minor unit, passes 1 and 2 treat the amounts as equal, whatever the RON say. So a
   payment typed as 12.00 EUR links by itself to a notification or a booked row of 12.00 EUR.
2. **An estimate within the merge threshold** of a bank row without an original amount counts as a soft match. It
   links by itself on the terms of §7.4.3 with a similarity of at least 0.5. Else it is a suggestion.
3. **An estimate between the threshold and 10 %** is a suggestion (TC-08), in place of pass 5's 5 %. When only one of
   the bank row and the entry states another currency and the names agree, the amounts may be 25 % apart (pass 11). That
   covers the margin of a card that converts for the shop, a tip, and an entry that the user typed in RON.
4. **An entry stays open for its settlement.** While everything that is linked to an estimate has no booked
   amount, the entry stays a candidate for a booked row. Linking that row also merges the two external
   transactions, as "Merge with…" does. The payment then has one external transaction and one entry.
5. **A bank row without an amount in RON is worth what its linked estimate says**, else the day's rate. With a
   typed rate that is the better number, for rule 3c of §7.2.1 and for the balance check. A linked pair adds nothing
   to a balance difference while the bank has no amount.
6. **Add** makes the transaction in the currency of the row's original amount. A row without an amount in RON gives
   `dayRate`, one with a pending amount `bankPending`, and a booked one `bankBooked`. "Add directly" and "Ask me" cover
   a row without an amount in RON like any other new payment.

**What remains of the merge threshold.** It decides when Cashcaval acts without asking: whether two bank rows
merge, and whether a row without an original amount settles an estimate. Beyond it Cashcaval asks, so a wrong
threshold costs a tap and no longer a payment that counts twice.

**What remains of "Amounts differ".** Ordinary transactions, final amounts, an original amount that differs, such
as a tip, and a rate more than 10 % off.

### 5.5 What Enable Banking gives

| Field | For a card payment abroad | In Cashcaval |
|---|---|---|
| `transaction_amount` | Required. The reference doesn't say that it is in the account's currency, and some banks give pending payments in the currency of the purchase | Read. In another currency it becomes the original amount, and the row has none in RON |
| `exchange_rate.instructed_amount` | Optional: the amount and currency of the purchase itself | Read. It is the original amount |
| `exchange_rate.exchange_rate`, `unit_currency`, `rate_type` | Optional. The direction of the rate isn't documented | Not read, and not needed: the two amounts give the rate |
| `remittance_information` | Free text. ING, Banca Transilvania, UniCredit and Revolut print the amounts in their own ways | Read by a parser per bank |
| `status` | `PDNG` and `HOLD` are pending, `BOOK` is booked | Read |
| `entry_reference` | Mostly on booked rows only, because a payment can still change before | Read. Pending rows are replaced on each fetch |

Reading `instructed_amount` gives the original amount for every bank that fills it. Rule 1 of §5.4 then applies more
often, and the soft rules less. It comes before the text parsers.

### 5.6 Other features

- **Transfers.** The side that the user typed is an ordinary amount. The other side, when the rate worked it out, gets
  the typed side as its original amount, with `dayRate`, or `userRate` when the user typed the transfer's rate. A
  side that the user typed as well is an ordinary amount too. The rate is the one of the transfer's day. A transfer has
  no third currency. A bank row that names what was paid out, such as a cash withdrawal abroad, becomes a transfer to
  an account in that currency without asking for the other amount. A fee on a transfer is an exact
  item (§5.3, rule 5).
- **The typed side is saved as typed.** 500.00 RON typed on the receiving side of a transfer from EUR stay 500.00, and
  the other side is the one that is rounded, to 100.60 EUR.
- **Editing one side** works an estimate on the other side out again. A final one scales with it. When only the side
  with the original amount changes in the account's currency, the other side stays.
- **Several accounts** ([composite-transactions.md](composite-transactions.md#a-purchase-that-several-accounts-paid-screens-1821)).
  The original amount is the price. The rate and Amount charged are those of the main account's part.
- **Refunds.** A refund starts with the currency of its purchase. What came back, and whether anything is left, is
  counted in the original currency when both have the same one, else in the account's. A bank row that is suggested as a
  refund compares with its purchase in the same way. The difference in RON stays in the
  totals: it is money that the user lost or won.
- **Repeating payments.** Each occurrence is worked out when it is added, when the rate of its day arrives (§5.7), and
  again when it is paid. Matching a
  bank row to a pending entry uses rule 1 of §5.4 first. Paying it with the bank row gives it the bank's amounts (§5.3).
- **Receipt scan.** The AI scan already returns the receipt's currency. When it isn't the account's, the composite takes
  it as its original currency, and the card "Receipt in EUR, account in RON" goes, with its option to scale the
  items. An amount in RON that the user typed becomes the amount charged.
- **Goals and loans** in the original currency count what was paid (§5.2), on their cards, on the total of the Loans page
  and when a payment decides whether they are reached. A one-time loan of 50.00 EUR is entered and shown like any other
  payment in EUR.

### 5.7 When the rate of the day arrives

A payment for a later day, or one that is paid before the rates of the day are downloaded, is worked out at the rate of
the nearest earlier day. That rate stands in for its own. `followDayRates` (`struct/dayRateFollow.dart`) runs after each
check of the exchange rates, and brings payments with `dayRate` to the rate of their day once it is known:

1. **One that waits to be paid** always follows, from its day on, also when the app was closed on that day. Until then it
   keeps the rate that it was added with.
2. **A paid one** follows once, and only when another rate stood in for its own: it has the rate of an earlier day, or the
   device saw it while the rate of its day wasn't known. A newer rate for the same day changes nothing.
3. **Old payments stay.** A paid one doesn't follow when its day is more than 31 days ago, or before the day on which the
   device ran this for the first time. So rates of past months, an update of the app and a restored backup move no
   balance. A change of a custom rate moves only what waits to be paid.
4. **Several devices.** Each one keeps in SharedPreferences which rate it gave to which payment, and never gives the same
   one again. Devices that know different rates for today therefore agree after a few syncs. The rows keep their
   modification time.

Receipts, the side of a transfer that the rate worked out, and linked fees follow by the same rules. A typed rate, a typed
amount and an amount of the bank never do. For 9.99 USD due on December 10 and added on November 10 at 4.5000, ≈ 44.96 RON
stands until December 10, and ≈ 45.45 RON at that day's 4.5500 after it.

### 5.8 An original amount from a statement

A payment that the user entered in RON can be linked to bank rows that name what was paid in another currency. It then
gets that amount as its original one, so it opens as "€20" with "lei101.80" and not only shows that in lists:

1. All its rows have to be booked, and their rate has to be at most 10 % off the day's. Several rows count with their sum.
2. What the account paid stays as it is. It counts as `bankBooked` when it is the bank's amount, else as `userAmount`, and
   "Amounts differ" asks as for any final amount. A payment of less than 90 % or more than 110 % of the bank's amount,
   such as the user's share, gets the same share of the original amount.
3. The original amount goes with the link: Unlink, Change and Undo bring back the payment in RON, with its amount. The
   origin `statement` of its rate marks it. An edit of its amounts makes it the user's own.
4. A rate that the user set stays, and so does the currency of a payment that the user took the other one off.
5. Receipts, whose items the user typed in RON, and the sides of transfers get only the statement's rate. So does what
   counts toward a goal or a loan in the other currency: such a goal counts original amounts in place of the account's, so
   the link would change how far it is.
6. A scheduled payment that exists already stays as it is. A copy of the payment repeats its original amount.

Cashcaval up to 7.6.2 stored only that rate for such payments. `convertStatementRates` gives them their original amount
once after the update, after each merge and in a restored backup: the one that their bank rows name, or without those the
one that their rows showed, which is the amount × rate to the cent. No account amount and no modification time changes, and
neither do balances, budgets, goals, loans and net worth. Only when the account paid another amount than the bank booked
does a total in the other currency change, to what the bank says was paid. Export to Cashew writes the same note as for
the rate alone. 7.6.2 keeps these payments too, but takes their original amount for the user's: in a sync with such a
device, unlinking one turns it into an estimate, by rule 7 of §5.3.

## 6. Worked examples

Account "Current" in RON, primary currency RON. 1 EUR = 4.9600 on Nov 11 and 4.9700 on Nov 12.

**1. A dinner.** Nov 12, −12.00 EUR. 12.00 × 4.9700 = 59.64. Stored: `original_amount` −12.00, `eur`, `amount`
−59.64, `dayRate`, `exchange_rate` 12.00 ÷ 59.64 = 0.201207….

| Edit, each from the start | Original | Account amount | Rate shown |
|---|---|---|---|
| Date to Nov 11 | 12.00 EUR | ≈ 59.52 | 4.9600 |
| Original amount to 15.00 | 15.00 EUR | ≈ 74.55 | 4.9700 |
| Rate 5.1000 | 12.00 EUR | ≈ 61.20 | 5.1000 |
| Then original amount to 15.00 | 15.00 EUR | ≈ 76.50 | 5.1000 |
| Amount charged 61.18 | 12.00 EUR | 61.18 | 5.0983 |

**2. It settles.** Nov 14, the bank books −61.18 RON, with 12.00 EUR in its text. The original amounts agree, and the
rate is 2.5 % off the day's. The transaction takes −61.18, `bankBooked`, 1 EUR = 5.0983 RON. The account's balance
moves by −1.54. A EUR budget counts 12.00 before and after.

**3. A pending amount first.** Nov 12, the bank connection lists −60.95 RON as pending. The estimate becomes ≈ 60.95,
`bankPending`. On Nov 14 it becomes 61.18.

**4. No duplicate.** Nov 12, a notification of 12.00 EUR adds the transaction (≈ 59.64) and links it. The bank then
books a row without the 12.00 EUR:

| Booked | Off the estimate | What happens |
|---|---|---|
| −61.18 | 2.6 % | The two bank rows merge. The transaction takes 61.18 |
| −64.10 | 7.5 % | Suggested: the row with "−€12.00 · ≈ −lei59.64". Link merges the rows and settles |
| −64.10, and the user had typed the rate 5.3000 | 0.8 % off ≈ 63.60 | The two bank rows merge. The transaction takes 64.10 |
| −67.00 | 12.3 %, a rate 12.3 % off | Suggested, because the names agree. Link merges the rows, and "Amounts differ" asks |
| −76.00 | 27.4 % | Unmatched. Link to Existing offers the transaction |

**5. A final amount.** The user typed Amount charged 61.00, and the bank books −61.18. "Amounts differ": Use Bank Amount
writes 61.18, `bankBooked`. Keep Mine leaves 61.00.

**6. A tip.** The user typed 12.00 EUR, and the bank books −68.83 RON for 13.50 EUR. The original amounts differ, so the
row doesn't settle by itself. Once linked, Use Bank Amount writes 13.50 EUR and 68.83 RON.

**7. A receipt.** Nov 12, 47.20 EUR: mains 24.50, drinks 14.70, dessert 8.00.

| | Original | At 4.9700 | Booked −240.66 |
|---|---|---|---|
| Mains | −24.50 EUR | −121.76 | −124.92 |
| Drinks | −14.70 EUR | −73.06 | −74.95 |
| Dessert | −8.00 EUR | −39.76 | −40.79 |
| **Total** | **−47.20 EUR** | **−234.58** | **−240.66** |

The exact shares of 240.66 are 124.9189, 74.9513 and 40.7898. Rounded down they lack 0.02, which goes to the dessert
(0.98 of a cent left) and the mains (0.89). If the dessert is a friend's share, a transfer item, its leg in Pending
reimbursements is +39.76 and then +40.79 RON. In a EUR account the leg is +8.00 EUR throughout.

**8. A cash machine.** 100.00 EUR into Cash EUR, at 4.9700. The RON leg is −100.00 EUR, ≈ −497.00. The bank books
−501.20: the leg takes it, 1 EUR = 5.0120 RON, and Cash EUR keeps +100.00. With a fee of 5.00 RON on the transfer, the bank
books −506.20. The fee keeps −5.00, and the leg takes the other −501.20.

**9. A subscription.** 9.99 USD a month. At 4.5000 the November payment is ≈ 44.96 RON. December's, at 4.5500, is
≈ 45.45. The bank books −45.90, and December is 45.90. January starts at its own day's rate, not at 45.90.

**10. A refund.** A shirt of 12.00 EUR cost 61.18 RON. The shop returns 12.00 EUR and the bank books +60.31. The purchase shows
"Paid €12 · back €12 · net €0". RON totals keep −0.87. The EUR budget counts 0.00.

## 7. Risks

- **A wrong settlement** changes an amount without a question. It needs a link, the same original amount or a rate
  within 10 %, and an amount that shows "≈". Matched lists it for 14 days with Undo.
- **An estimate that nothing settles**, in an account without an external account, stays an estimate for good. Its
  "≈" says so. Typing the amount charged ends one.
- **Two amounts on a row** can crowd a list at a large text size. The small line shrinks and never wraps the large one.
- **The rate columns repeat the two amounts.** One writer keeps them in step, and a repair fixes a row
  whose columns disagree after a merge or a restored backup, as for composites.
- **A sync can bring an original amount back.** When a user takes it off on one device and then fixes a rate in the
  same currency by hand, another device can't tell that from an older version of the app, which kept the rate and lost
  the original amount. It is rare, and taking it off once more ends it on every device.
- **Bulk edits that write `amount` directly** (moving transactions to another account, balance tools) would leave the
  original amount behind. They go through the writer of §4.1, by the rules of §5.1.

## 8. Questions and decisions

The part in brackets is the first one that depends on the answer.

1. **The bank's amount and an estimate [TC3].** **Decided:** the transaction takes it by itself, with Undo under Matched.
2. **A rate that the user typed [TC3].** **Decided:** it is still an estimate, and the bank's amount replaces it. An
   amount that the user typed is final, and Cashcaval asks.
3. **The large amount in lists [TC1].** **Decided:** the account's, with the original one small below it, so the column
   adds up to the day total.
4. **Notifications in another currency [TC3].** **Decided:** "Add directly" adds them at once.
5. **The currency on the number pad [TC2].** **Decided:** a button on the amount's row, in the place of the conversion
   button.
6. **Receipts in another currency [TC4].** **Decided:** the items stay in the receipt's currency, and the RON are split
   over them. The option to scale the items to RON goes.
7. **The bank's booking date.** **Decided:** it stays on the external transaction. The transaction neither stores nor
   shows it.

Decided within the design, because they follow from what exists:

- A payment with a statement rate has the original amount that the rate stands for (§5.8). A rate in a currency that the
  payment doesn't name was confusing: lists showed "€20", and the page opened in RON.
- Totals carry no "≈". On a trip every total would have one.
- The pad always starts in the account's currency.
- An estimate takes the rate of its own day when that arrives later, and a paid one only once (§5.7).

## 9. Out of scope

- Accounts that hold several currencies.
- A default markup for a card, such as "my bank adds 2 %". The typed rate covers a single payment.
- The bank's exchange fee as a transaction of its own. A fee that the bank books separately is a row like any other.
- An amount in a third currency for a transfer.
- Splitting the difference between estimate and settlement out as a category of its own.
- Working out what earlier transactions were in their own currency without a bank row that says so.

## 10. Code and tests

| Part | Code | Tests |
|---|---|---|
| TC1 Columns and showing | `struct/transactionCurrency.dart` (the writer and the repair), `database/datedRatesSql.dart`, `struct/currencyFunctions.dart`, `struct/syncRegistry.dart`, `widgets/transactionEntry/transactionEntryAmount.dart`, `widgets/totalConversionSheet.dart` | `test/transaction_currency_test.dart`, `test/dated_rates_sql_test.dart`, `test/shared_sync_test.dart`, `test/migration_test.dart` |
| TC2 Entering | `pages/addTransactionPage.dart`, `widgets/selectAmount.dart`, `widgets/selectCurrencySheet.dart`, `widgets/paymentRateSheet.dart`, `widgets/rateDifference.dart`, `struct/bulkEdit.dart`, `struct/upcomingTransactionsFunctions.dart`, `struct/dayRateFollow.dart` (§5.7), `struct/appLinkRoutes.dart` | `test/payment_currency_page_test.dart`, `test/payment_currency_edits_test.dart`, `test/rate_difference_test.dart`, `test/day_rate_follow_test.dart` |
| TC3 The bank | `struct/external/settlement.dart` (§5.3), `matching.dart`, `matchRunner.dart`, `merge.dart`, `decisions.dart` and `enableBanking/psd2Rows.dart` beside it, `widgets/externalMatchCard.dart`, `pages/external/reviewQueuePage.dart` | `test/external_settlement_test.dart`, `test/foreign_due_payment_test.dart`, `test/statement_rates_test.dart` (§5.8), `test/external_settlement_page_test.dart`, `test/external_settlement_sync_test.dart`, `test/cancelled_pairs_currency_test.dart`, `test/psd2_rows_test.dart` |
| TC4 Receipts | `struct/compositeCurrency.dart` (the split), `struct/compositeTransactions.dart`, `pages/addTransactionPage.dart`, `struct/receiptScan.dart`, `pages/receiptReviewPage.dart` | `test/composite_currency_test.dart`, `test/composite_currency_page_test.dart`, `test/receipt_scan_flow_test.dart` |
| TC5 Transfers, refunds, goals and loans | `struct/balanceTransfer.dart` (`TransferAmounts`, `followingLeg`), `pages/transferBalancePage.dart`, `struct/transactionLinks.dart` (`MoneyBack`), `widgets/transactionLinksSection.dart`, `database/datedRatesSql.dart` (`amountTowardObjective`), `struct/loansPage.dart` | `test/transfer_currency_test.dart`, `test/refund_currency_test.dart` |
