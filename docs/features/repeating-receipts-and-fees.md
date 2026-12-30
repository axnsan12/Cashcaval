# Repeating receipts and transfers with fees

Status: built.

Mockups: [mockups/repeating-receipts-and-fees.html](mockups/repeating-receipts-and-fees.html), screens RT-01 to
RT-19. They follow screenshots of the pages in 7.2.0. A page changes only where a caption or this document says so.
The feature builds on [composite-transactions.md](composite-transactions.md) (items, the Rest, invariants), on
[linked-transactions.md](linked-transactions.md) (refunds and the other links) and on the review queue of
[external-accounts.md](external-accounts.md) §5.6 and §7.4.

Paths are relative to `budget/lib/` unless they start with `docs/` or `test/`. Names and amounts in this file are
invented.

## 1. Goal and user stories

Some payments that come back every month have parts. A phone bill holds the plan and a TV package, and a rent payment
holds the rent and the service charge. Others cause a second payment: a transfer to a savings account costs a bank
fee, which the bank takes from the sending account.

1. A user moves 1,000.00 RON from Current to Savings on the 28th of every month. The bank of Current charges 0.51 RON
   for it. The user sets up both once, on the Transfer page: the transfer of 1,000.00, and a fee of 0.51 in Bank fees
   that belongs to it.
2. A user makes the same transfer a single time, and adds the fee in the same place.
3. A user has a phone bill of 65.00 as a subscription. They split it into the plan, 45.00 in Phone, and TV, 20.00 in
   Entertainment. Every later bill has the two items.
4. This month the phone bill is 66.20. The user pays it with that amount, and next month's bill is 65.00 again.
5. The bank lists the transfer as −1,000.00 and its fee as −0.51. Each row matches its own transaction.
6. A user skips a month. Neither account changes, and the next transfer and its fee are due a month later.
7. A user has repeated a plain transfer for a year, and the bank starts to charge for it. They open the transfer that
   is due and add the fee.
8. A user sends 200.00 EUR to an account in RON. The sending bank takes 1.50 EUR, and the receiving bank takes 5.00
   RON.
9. A user moves a purchase to another day. The cashback of the same day can move with it.
10. A user pays 480.00 for shoes in a foreign shop. The bank takes a fee of 2.40 and gives 4.80 cashback, and the
    shop later pays 60.00 back. All three are linked to the purchase, which shows a net of 417.60.
11. A user pays a bill of 165.00 with two items, groceries and a board game. The card fee and the cashback are for
    the whole bill, and a price adjustment is for the board game. All of them are linked, and the bill shows what it
    cost in the end.

### What the app does without this feature

- A composite can't repeat, and a repeating transaction can't be split (`canSplit`).
- A plain transfer repeats when the user opens one of its sides on the add page after saving it, picks Repetitive and
  answers "Update Both". The Transfer page has no such choice.
- A fee is an expense that nothing connects to its transfer.
- Money back can be linked to one item of an itemized transaction, but not to the whole one.
- A refund, cashback or reimbursement can be linked to a purchase. It stays where it is when the purchase moves, and
  the next occurrence of a repeating one keeps the link to the old purchase.

## 2. The model in one paragraph

**The items carry the schedule.** A repeating receipt is a composite whose items all hold the same type, period, day
and end, in the columns that a repeating transaction uses today. The next occurrence is a copy of the whole
composite, made when one is paid or skipped. **A fee is a linked transaction**: an ordinary expense that names the
transaction it belongs to, as a refund names its purchase. That is a side of a transfer, a purchase or an income,
plain or itemized. The two sides of a transfer stay the two transactions they are today. **All kinds of links follow
the same rules** when their main transaction moves, is paid, repeats or is deleted (§3.9).

Why the schedule is on the items:

- The Scheduled and Subscriptions pages, the account pages, the filters and the monthly totals read `type` and `paid`
  of each transaction. With the schedule on the items, these queries and their totals need no change.
- Export to Cashew works as it is: Cashew gets each item as a repeating transaction of its own.
- It needs no new table or column.

Why a fee is a linked transaction:

- A transfer with a fee behaves like one without, because its two sides are the same rows with the same rules.
- Banks list a fee as a transaction of its own, so it matches its bank row like any other.
- The card on the edit page, the row in lists, the question on deletion, the CSV columns and the repair after a sync
  exist for refunds.

Alternatives considered:

- *A schedule on the composite's header.* Every query that reads `type` would need the header too, and Export to
  Cashew would have to copy the schedule to the items.
- *A template row that produces occurrences.* A plain repeating transaction has none: the due one stands for the
  series. Two models side by side would give the same edit two meanings.
- *A fee as an item of the side it is on.* The side would become a receipt with rules of its own for its total, its
  other side and its page.
- *A fee column on the transfer.* The fee would need a rule of its own in every category total and budget.

## 3. Rules

### 3.1 What repeats

The next occurrence of a receipt copies:

- the name, the note, the category and the kept total of the receipt;
- every item with its name, kind, amount, category, note, tags, people, quantity and unit price;
- the goal, the manual budget and the budget exclusions of every expense and income item. Transfer items have none;
- the row that every transfer item names, with its account and amount.

It is made when one is paid or skipped, as for a plain transaction, and its date counts from the due date, not from
the day of the payment. Links follow §3.9.

### 3.2 Editing

| What the user edits | What changes |
|---|---|
| The occurrence that is due: items, amounts, categories, date, account | This one and all later ones, because the next one is a copy of it. This is the app's rule for a plain repeating transaction |
| The amounts while paying (RT-05) | This one. The next one keeps the scheduled amounts |
| An occurrence that is paid | That one only |

- A new date of the due one moves the series, by the rules of `struct/repeatDay.dart`.
- Default as the type of the due one ends the repetition, as on the add page.
- When a deletion leaves one item, the composite dissolves into a plain transaction or a plain transfer that keeps
  the schedule. Merge Items keeps it too, and its transfer items become transfers that repeat on their own.

### 3.3 Paying, skipping and undoing

- A payment covers every item of a receipt, on one date. There is no partly paid receipt. Paying one side of a
  transfer by hand pays the other side too, as today.
- The date follows the setting "Paid Date". A payment from a bank row takes the day of the row.
- With automatic payment on, which is the default, a due receipt is paid once on its day, with the scheduled amounts.
  The sides of a transfer and its fees are each paid on their own day, as today.
- Skip covers the whole receipt, and both sides of a transfer.
- Undo gives every row that the payment changed its scheduled amount, date and payment state back, and removes the
  next occurrences unless they were paid or skipped since. Changes to other fields stay.
- Remove Payment makes the whole receipt unpaid. Of a transfer it takes one side, as today. Paying it again adds no
  second next occurrence.
- An item whose amount is set to 0 while paying stays in the receipt with 0.00.

### 3.4 When the paid amount of a receipt differs

The user can pay with another total (RT-05), and a bank row can show one. The difference goes to the Rest, without a
question:

1. The Rest is the first expense or income item without a name and a quantity, as in composite transactions.
2. A receipt without a Rest gets one for this payment, in the receipt's category, when more was paid than scheduled.
   The total of this payment is then a kept one.
3. No item changes its direction. When the difference would turn the Rest, it becomes 0.00 and the largest item
   takes what is left.
4. A Rest of 0.00 stays in the paid receipt, so the receipt keeps its items, and Undo finds the same Rest.

An item paid with 0.00 keeps its direction: a discount stays money that came in, a transfer item keeps its two sides,
and what is linked to them stays linked. A whole receipt of 0.00 has the direction of its first expense or income item.

The next occurrence has the scheduled amounts again. A user who wants another division edits the paid one.

**A receipt in another currency** ([transaction-currency.md](transaction-currency.md)) repeats and is paid in that
currency. RT-05 shows and takes its euros, the Rest takes a difference in euros, and the account pays what the rate of
the payment's day says. A bank row sets what the account pays, and the euros stay. When the bank also names another
amount in euros, such as one with a tip, Use Bank Amount gives the difference to the Rest. The next occurrence costs
what the rate of its own day says, whatever the bank charged for this one.

A transfer paid with another amount changes both sides, as today. Its fees keep theirs.

### 3.5 Ending and deleting

- A series ends with its end date. The pay popup counts the payments that remain, as today.
- A goal ends a repeating receipt only when every expense and income item adds to that goal. Otherwise the other
  items go on, and so does the item with the goal.
- Deleting the due one ends the series, and the paid ones stay (RT-12). Deleting a paid one leaves the series alone.
- Selecting some items of a due receipt and deleting them takes them off all later ones as well.

### 3.6 Fees

- A fee is an expense with a link of the kind Fee. Its main transaction is a side of a transfer, another expense or
  an income, but not a loan, credit or debt, and not a transaction that is linked itself.
- A transaction can have any number of linked ones, of all kinds. Both sides of a transfer can have fees (RT-11).
- A fee comes on top of its main transaction, and "Add Fee" never changes that one's amount. 1,000.00 and a fee of
  0.51 take 1,000.51 from Current, and Savings gets 1,000.00.
- "Add Fee" fills in the account, the date and the schedule of the main transaction, and the category of the last
  fee. The first time, the user picks the category. The button asks for the amount, which can be 0 for
  a fee that varies.
- **Money that comes back for a transfer works like a fee** (cashback on a card payment to another account, a bonus for
  an incoming transfer). It is an income on either side, as a fee is an expense on either side, and it has a category of
  its own. "Add Refund" fills in the same as "Add Fee", with the category of the last money that came back for a
  transfer.
- A fee has its own title, note, tags, category and budgets, like any expense. Without a title it shows its category.
- An expense that exists already becomes a fee through the type Fee on its edit page, for example one that came from a
  bank row.
- A side that belongs to a long-term loan can have fees too: the fee itself doesn't belong to the loan.


### 3.7 Accounts in other currencies

- A receipt in an account of another currency converts as one that doesn't repeat: at the rate of its day, or at a
  rate that the user fixed, which the next occurrence keeps.
- A transfer between two currencies keeps the scheduled amounts of both sides in the next occurrence, as a plain
  repeating transfer does. The bank row of each account corrects its own side.

### 3.8 Items that are transfers

A shared streaming plan of 60.00 holds "My share", 15.00 in Entertainment, and "Friends' share", a transfer of 45.00
to Pending reimbursements. Each payment moves 45.00 there. Skipping moves nothing. The row in Pending reimbursements
follows its receipt, as today.

### 3.9 Linked transactions follow their main transaction

These rules hold for every kind of link: fee, refund, cashback and reimbursement. The *main transaction* is the one
that the link names: a purchase, or a side of a transfer. A linked transaction *goes along* when it is on the same
day as its main transaction.

| What happens to the main transaction | What happens to the linked ones |
|---|---|
| It gets another day, type or repeat block | The app asks "Update Linked Transactions?" for those that go along (RT-14) |
| It gets another account | The same question, for those that go along and are in the same account |
| It is paid or skipped by hand, or through a bank row | Those that go along and are due are paid or skipped with it, with their own amounts. The other side of a transfer does so today |
| It is paid automatically | Nothing: each one has a schedule of its own |
| Its payment is undone | What the payment changed is undone too |
| It is deleted | The app asks whether to keep or to delete the linked ones, on whatever day they are (RT-12). Kept ones lose the link |
| It is copied | The copy has no linked ones. When a selection holds both, the copies are linked to each other |
| It gets another amount, title, note or tag | Nothing |

- **The other direction does nothing.** Moving, paying, skipping or deleting a linked transaction changes only that
  one.
- **"Only Current"** leaves the linked ones as they are, with their links. "Update All" gives them the new day, type,
  repeat block and account.
- **An account in another currency** changes the amounts of the linked ones in the proportion in which the amount of the
  main transaction changes. Changing the account of a selection converts the main transaction at the current rate, so
  the linked ones are converted at that rate too. An edit page keeps the number that the user sees, and the linked ones
  then keep theirs. Without an amount on the main transaction, the current rate counts. A fixed rate goes, as it does on
  the main transaction. A linked transaction that was paid in another currency goes by its original amount instead: at
  the rate of its day, or as it is in an account in that currency. A linked receipt that has a transfer to the new
  account stays in its own account.
- **The question about a change** (RT-14) lists the linked ones that go along, of all kinds, with their amounts. Those of
  another day aren't listed. One answer holds for all of them. The chip of the main transaction shows only when several
  transactions change at once, from a selection.
- **The question on deletion** (RT-12) has one text for all kinds: "3 linked transactions (net +62.40)", or "1 linked
  transaction (−0.51)" for a single one. The net is in the currency of the main transaction. The buttons are "Delete
  Only This", "Delete All" and "Cancel". The first two both delete the main transaction, so both have the colour of
  Delete. The mockups have other labels. A selection of several has "Delete Only These". On a transfer, the question
  about the other side comes after this one, whatever the answer is: "Delete Both Balance Transfers?" with "Delete Only
  This", "Delete Both" and "Cancel". Nothing is deleted before the last answer is in, so Cancel, Back and a tap outside
  keep everything.
- **A change of a transfer asks about its other side first,** as today. The question about linked transactions comes
  after it, once, for the linked ones of every side that changed.
- **A deletion asks about the linked ones first,** because that question is the confirmation, as it is for a purchase
  with a refund today. The answer also holds for the fees of the other side, when the user then deletes both.
- **Next occurrences.** A linked transaction that repeats has a series of its own. Its next one is linked to the next
  one of the main transaction. When the main transaction has no next one, the linked one goes on without a link.
- The question about a new category of a purchase stays as it is, and doesn't include fees.
- Linked transactions that the page of the main one holds and that are new follow it without a question (§4.10).
- The same rules apply to changes through a selection.

### 3.10 Itemized transactions and links

An itemized transaction behaves like a plain one. **Every kind of link can name the whole transaction or one of its
items,** and nothing makes the user pick an item.

- Links change neither the items nor the total. A fee for the whole bill is a transaction of its own, as on a plain
  purchase, so the total still fits the bank row of the bill.
- What came back for the whole transaction and for its items adds up in one amount, "back". "Add Refund" starts with
  what is still open.
- Money back for the whole transaction counts in the category of the linked transaction. It starts as the main
  category of the bill, and the user can change it. "Refund Items" of today splits a refund over the items instead,
  so that each category gets its part. Both are in the menu of the page.
- An itemized transaction can also be the linked one, such as an itemized refund. Its items have the links, and each one
  gets its own in its sheet. When all of them are linked to the same transaction in the same way, it is listed and goes
  along as one transaction.
- When the bill moves, is paid or repeats, the linked ones of the whole transaction and of its items go along by the
  rules of §3.9.
- Deleting one item asks nothing about its linked ones. They are linked to the whole transaction from then on.
- "Split into Items" turns the links to a plain transaction into links to the whole one. "Merge Items" does the
  reverse, and so does a deletion that leaves one item.

## 4. Screens

### 4.1 The Transfer page (RT-01, RT-02, RT-11)

- Each account card has "Add Fee" under its amount. A tap opens the number pad as "Enter Fee", without the account
  chips (RT-02), and then the category picker when there is no earlier fee to take the category from.
- A fee is a row in the card with its category and amount. A tap on the amount opens the number pad again, with
  "Remove Fee", and a tap on the category opens the category picker.
- "Add Refund" stands beside "Add Fee" and does the same for money that comes back, in green. Each button shows while the
  account has none of its kind.
- The balance line counts both: "5,420.00 − 1,000.51 = 4,419.49".
- Under the date come the type chips Default, Upcoming and Repetitive, with the repeat block of the add page: "Repeat
  every 1 month on day 28" and "Until Forever". Lent, Borrowed and Subscription don't fit a transfer. A transfer that
  already has the type Subscription keeps it.
- The button reads "Transfer Amount" for Default and "Add Transaction" for a scheduled one. Saving writes the two
  sides and one linked transaction for each fee and refund, with the same date and schedule.
- A pinned transfer opens the page with its fees and refunds filled in.

The example of story 1, on the open page: type 1000, pick Savings, tap Add Fee, type 0.51, pick Bank fees (the first
time only), pick the date, tap Repetitive, save. A single transfer with a fee is the same without the last two
choices.

### 4.2 Lists: Scheduled, Subscriptions, Home and Transactions (RT-03, RT-06, RT-11)

**The pages keep their layout. A fee only adds a row.**

**In the lists that show the two sides of a transfer together,** such as Transactions (RT-06), a transfer with fees
has the same header, with the transfer icon, the title and the time, and one row for each amount: −1,000.00, −0.51
and +1,000.00.

- All rows have the same size and indent, and are always shown.
- The order is the outgoing amount and the fees of its side, then the incoming amount and the fees of its side.
- The row of a fee has the chip of its category, because its amount alone doesn't say what it is. With account labels
  turned on, each row names its account first, the fees too.
- Money that came back for a side stands with the fees of that side, in the same kind of row.
- A list of one account shows its side with the fees under it.
- A fee on another day than its side stands on its own day, with the chip "% Dec 28", the day of the side. A tap on the
  chip opens the side. In the list of a category, a fee has the same chip.

**Scheduled and Subscriptions list each transaction as an entry of its own** (RT-03): both sides of a transfer, as
today, and the fee with its own icon and title and the chip with the day of its transfer.

**A purchase or an income** shows its linked transactions of the same day under it, as today, a fee like a refund or
a cashback (RT-17). Those of other days stand on their own day with their chip, and the purchase has a chip for them,
such as "↩ 60.00 back". Money that has a row under the purchase isn't in that amount, and neither are fees.

Each entry and row that is due has a pay circle. The circle of a side pays the whole transfer with its fees. The
circle of a fee pays only the fee.

**One layout for nested rows.** A linked transaction under its main one has the layout of an item: the same small
icon, indent, connector and row height. It also shows its time, which an item doesn't have. This holds under a plain
purchase too, where a refund has a large icon today.

**An itemized transaction** looks as it does today, with its total, its item count and a chevron. Its linked
transactions of the same day hang under it, after its items, whether they are for the whole one or for an item
(RT-18). They stay visible when the items are collapsed, and one for an item has the chip "↩ Board game". What came
back on other days is on the chip of the header, such as "↩ 21.65 back", which adds up the money for the whole one and
for its items. An item has a chip for its own part. When all items are linked to the same transaction, as in an itemized
refund, the header has the chip with its day, and the items don't repeat it.

When it is due:

- A due receipt has one pay circle, in its header, and is one entry on Scheduled and Subscriptions. The items have no
  circle.
- The row that a transfer item names stands under its receipt, as today. Its circle pays the whole receipt.
- In a list that shows one item of a due receipt, such as a category's, the circle of the item pays the whole
  receipt. The popup names the receipt and its total.

**Totals and counts:**

- The monthly and yearly totals add up the transactions as today. The two sides of a transfer cancel out, so story 1
  adds 0.51 per month.
- On the Upcoming and Overdue cards of Home, a receipt counts as one payment. A side of a transfer and a fee count as
  one each, like every due transaction.

### 4.3 Paying (RT-04, RT-05)

- The popup is the one of today, with the name of the receipt or the transaction.
- The setting "Check Amount When Paying" decides whether Pay asks for the amount first, as today: never, when the
  amount is 0, which is the default, or always.
- A plain transaction and a side of a transfer get the number pad, as today. A receipt such as the phone bill gets
  RT-05. A receipt counts as 0 when one of its items is 0.
- When Pay doesn't ask, a user changes the amounts of one payment by editing it after it is paid (§3.2).
- Pay asks only for the amounts of the transaction itself. A fee that goes along is paid with its scheduled amount, also
  when that is 0. The circle of the fee asks for its amount by the same setting.
- On an edit page, Pay and Skip save the page first. When saving fails, or the user turns down an unusual date, nothing
  is paid or skipped and the page stays open.
- RT-05 lists the items with their amounts and the total. A tap on an item opens the number pad. A tap on the total
  sets it, and the Rest takes the difference (§3.4). The rows always show what the payment will save, and follow each
  key of the number pad: the Rest, the items that a lower total takes from, and a row "Not itemized" for more than the
  items when there is no Rest. Closing the number pad without "Set Amount" brings back the amounts from before.
- The number pad opens with the scheduled amount, and the first digit replaces it. An operator goes on with it ("42 + 3"),
  and a digit goes behind an amount that the user typed in the sheet before.

### 4.4 The composite editor (RT-07) and splitting

- A receipt is edited on the add and edit page ([transaction-editor.md](transaction-editor.md)), so it has the type chips
  and the repeat block of every transaction, but for Lent and Borrowed. A due receipt also has the "Pay?" button beside
  "Save Changes".
- "Include Amount" is hidden while a receipt is scheduled, as for every transaction.
- "Split into Items" shows for upcoming, subscription and repetitive transactions too, wherever it is. Lent
  and borrowed ones still have none, and neither has a transfer.
- The card of the linked transactions stands where it is for every transaction (§4.8). It is one card for the whole
  transaction and its items together. The small line of a row for an item names it: "Refund · Board game · Dec 26".
- "Add Refund" and "Add Fee" are in the menu of the page, for the whole transaction. The sheet of an item has them as
  buttons, for the item, and the types that make the item itself a fee or a refund.

### 4.5 Reminders

One reminder per receipt, with its name. The row that a transfer item names gets none, and neither does a linked
transaction that is due on the day of its main transaction. The switch in the notification settings lists a receipt
once.

### 4.6 Bank rows (RT-09)

A due receipt is a pending entry like a due transaction, with its total and its name. Its items are never pending
entries on their own. Mark Paid asks nothing: a difference goes to the Rest (§3.4). A side of a transfer and a fee
are pending entries as today, each with its own amount.

| The bank shows | What the review queue suggests |
|---|---|
| −65.00 for the phone bill | Mark Paid, by the rules of §7.4.2 of the external accounts document |
| −66.20 for the phone bill | Mark Paid, "amount differs by 1.20". The Rest takes it |
| −1,000.00 and −0.51 for a transfer and its fee | A card for each. Mark Paid on the first pays both sides and the fee (§3.9). The second row then fits the paid fee exactly, and links as any such row does |
| The fee's row first | Mark Paid pays only the fee |
| −1,000.51 for a transfer and its fee, both paid | Link, "net −1,000.51" |

- **A receipt that was paid automatically** matches as any paid composite does.
- **Use Bank Amount**, under Conflicts, works for a receipt too, by the same rule.
- The other account's bank row, +1,000.00, matches the other side of the transfer.
- Undo in the snackbar takes the payment back and unlinks the row.
- **A bank can list one amount for a payment with its fee and what came back.** Such a row fits what the paid entry
  comes to with what is linked to it on the same day and in the same account. Link to Existing and Link Bank Transactions put it
  among the best matches and show "net", and it raises no "Amounts differ". A linked transaction with a bank row of its
  own doesn't count, because the bank lists it apart. The review suggests such a link too, and never makes it by itself.

### 4.7 App links

`/addTransferRoute` gets two parameters: `fee`, the amount of the fee in the source account's currency, and
`feeCategory`, a name or key. Links can't set up a repetition, for a transfer as for a transaction.

### 4.8 The page of a side (RT-08, RT-10 to RT-14)

**Each side of a transfer opens on its own, on the edit page of today,** with its own amount. The page gets two
cards, above More Options:

- **"Fees and Refunds"** shows when the side has one. It has a row for each, with its title, or its category without
  one, its kind and date, and its amount. A line under the title adds them up:
  "Sent 1,000.00 · fees 0.51 · back 3.00 · net 997.51", or "Received 994.00 · fees 5.00 · net 989.00". What comes back to the side that receives is added to it.
- **"Other Side"** shows for every transfer. It has the account, the date and the amount of the other side, then the same
  line and rows for what is linked to that side. A tap opens the page of that side or of the linked transaction. Each
  side is changed on its own page.

**Saving** asks "Update Both Balance Transfers?" as today (RT-13), and then about linked transactions, when the
change concerns them (RT-14). The exchange rate of one transfer changes as today: a new amount with "Only Current".

**Deleting** asks whether to keep the fees, as it does for the refunds of a purchase, and then "Delete Both Balance
Transfers?" (RT-12). Cancel in either question keeps both sides.

**A purchase or an income with linked transactions** has the same card for all of them (RT-16):

- It has a row for each one, by date: its title, or its category without one, the amount, and in a small line "Fee ·
  Dec 26" with the account when it differs. The card's title is always "Fees and Refunds".
- The line under the title adds up what there is: "Paid 480.00 · fees 2.40 · back 64.80 · net 417.60".
- It always has both buttons, "Add Fee" and "Add Refund". While nothing is linked, they are under More Options and, on
  the page of a saved transaction, in the ⋮ menu. For an income, "Add Refund" is money that was given back, an expense.
  For a receipt that comes to an income, it starts with what was bought with it: the sum of its expenses that hasn't come
  back.
- The long-press menu of a transaction has both too. From there, the page that opens saves at once.

### 4.9 The page of a fee (RT-15)

The edit page of an ordinary expense, with the type Fee and the row "Fee for" below the types: "Monthly savings, Dec
28". A tap opens the link picker, and a long press that transaction
([linked-transactions.md](linked-transactions.md#fee-and-refund-are-types-of-a-transaction)). On that transaction's
page, the row of this one leads back here instead of opening the page a second time. A scheduled fee has two types on,
Fee and its schedule. For a fee, the picker offers sides of transfers, expenses and incomes: those of the same account
and day first, then the ones of the last 120 days. An itemized transaction can be picked as a whole, for every kind of
link, or expanded to pick an item, as today.

### 4.10 New fees and refunds wait for the save

What a user adds from the page of a main transaction belongs to the unsaved changes of that page. It shows in the card
at once and counts in its line. Save writes it in the same database transaction as the main one, and Discard drops it.
This holds for a new transaction, a saved one, an itemized one and its items, and a side of a transfer.

- **Add Fee and Add Refund** open the add page with "Done" in place of the button that saves. The fee can have
  everything that a transaction has, items and tags included. Leaving the page adds nothing.
- **A tap on a new one** in the card opens that page again, also with "Done". Its bin takes it out of the card without a
  question, because nothing is saved yet.
- **A tap on a saved one** opens its ordinary page, which saves and deletes at once and asks what it always asks. The
  card follows, and the unsaved changes of the main transaction stay as they are.
- **The row "Fee for" or "Refund for"** opens a picker on both pages, with a long press too, so the pages don't open
  each other in a circle. The picker offers the main transaction and its items alone, and the kinds of link. For a
  saved one, they are the items that are saved. It is the same on every page of a linked transaction that was reached
  from its main one: from the card "Other Side", and when the page opened the main transaction itself and its card led
  back. A new one has no type Default there: a user who doesn't want it leaves the page. With Default, a saved one
  leaves the card and is a transaction of its own.
- **The sheet of an item** has the card of the item, or the two buttons while nothing is linked to it. Its "Done" hands
  the new ones to the page, together with the item. An item that isn't saved yet can have them too. When the user takes
  the item out, they are linked to the whole transaction.
- **A new one follows the main transaction** until the save, without a question: when it is on the main transaction's
  day, it goes to the new day, schedule and account (§3.9). Money that comes back also takes the new title and category
  of its purchase, unless the user gave it others. The questions of the save (RT-14) are only about the ones that are
  saved already.
- **A tag or a person in the notes of a new one** can be renamed or deleted while it waits. Its notes, also those of its
  items, get the new name, whatever the user chose for the saved notes ([tags-and-people.md](tags-and-people.md) §4.5).
  The word of a deleted one stays as plain text.
- "Add Refund" starts with what is open, and what waits in the card counts as come back.
- **A new one is saved with its link or not at all.** When one of them can't be saved, nothing is, such as a fee whose
  category was deleted. A message names it, and a tap on the message opens it.
- While something is linked to a transaction, and on the page of a new fee or refund, the chips Lent and Borrowed, the
  loan row and the Transfer tab are hidden, as they are for a transaction with items. A side of a transfer keeps the loan
  row. The page of a new one keeps its direction too, except for a refund of an income, and offers no category
  of transfers.

The page of the main transaction holds each new one as a `LinkedEdit` (`struct/linkedEdits.dart`): the transaction as its
own page would save it, with its items and labels. `LinkedEdits` puts them beside the stored rows for the card, and
writes them after the main transaction got its key. `widgets/linkedEdits/` has what the pages do with them.

## 5. Data model

### 5.1 One new column and a new schema version

The items of a composite share these columns too, next to the ones that invariant 1 of composite transactions lists:
`type`, `reoccurrence`, `period_length`, `repeat_day`, `end_date`, `created_another_future_transaction`,
`original_date_due` and `upcoming_transaction_notification`. The row that a transfer item names shares them as well.
Invariant 2 keeps only the rule about loans.

`link_type` gets the value `fee`, after `reimbursement`. The rules of `struct/transactionLinks.dart` depend on the
kind:

| | Refund, cashback, reimbursement | Fee |
|---|---|---|
| The linked transaction | An income. For an income that is no transfer, also an expense, which was given back | An expense |
| The main transaction | Not a loan, credit or debt. A side of a transfer can have it | The same |
| Counts in budgets and Summary | With the purchase, when that setting is on. For a transfer, on its own day, in its own category, always | On its own day, in its own category, always |
| Copies the category of the main one | Yes, but for a transfer, and when both are incomes | No |

The other rules stay for all kinds: a main transaction isn't linked itself, and a row links to at most one.

**`linked_composite_fk`** is a new nullable column of `transactions`. It names the itemized transaction that a linked
one belongs to as a whole, as `linked_transaction_fk` names a plain transaction or an item. A row has at most one of
the two, and `link_type` is set exactly when it has one. `composite_fk` never names the composite that the row is
linked to. A partial index like `transactions_linked` serves the queries that count.

Taking such a link off writes an empty text, `linkTakenOff`, instead of null. Null in a row that is newer than its
link then comes from a version without the column, and the merge keeps the link (`SyncChoice` in
`struct/syncRegistry.dart`).

| Key | Name | Amount | `composite_fk` | `linked_transaction_fk` | `linked_composite_fk` | `link_type` |
|---|---|---|---|---|---|---|
| `m1` | Groceries | −120.00 | `m` | | | |
| `m2` | Board game | −45.00 | `m` | | | |
| `x1` | Card fee | −1.20 | | | `m` | fee |
| `x2` | Card cashback | +1.65 | | | `m` | cashback |
| `x3` | Price adjustment | +20.00 | | `m2` | | refund |

A header has no date of its own, so everything that reads the date of a main transaction takes the one of its items.

**The schema version rises** with the new column, to 1016. It would have to rise without it too, to keep older versions from
syncing: 7.2.0 clears the type and the period of every item after a sync or an import, and takes off every link to a
transfer. One device that isn't updated would end every repeating receipt and unlink every fee on all devices. With a
higher version it doesn't take the files of updated devices until it is updated itself. The migration
step to version 1016 adds the column and its index, and leaves all rows as they are.

Versions before 1018 don't know money that comes back for a transfer. They would take its link off after a sync, on all
devices, and the version keeps them from taking the files.

Example, story 1 on December 28, before the payment:

| Key | Account | Amount | Category | `paired_transaction_fk` | `linked_transaction_fk` | `link_type` | Type |
|---|---|---|---|---|---|---|---|
| `t` | Current | −1,000.00 | 0 | `l` | | | repetitive |
| `l` | Savings | +1,000.00 | 0 | | | | repetitive |
| `f` | Current | −0.51 | Bank fees | | `t` | fee | repetitive |

### 5.2 The link between the sides

- One side names the other in `paired_transaction_fk`, as today. The fees have no part in it.
- The link alone makes a pair, and the pairing is one to one. A Balance Correction without a link is a transaction on
  its own, whatever its time is. 7.2.0 also pairs two corrections of opposite directions that are at most one second
  apart, which can join a copied side or a correction of the same minute to a transfer it doesn't belong to. A change
  of its own replaces that rule before this feature: a migration links the old pairs once, and the rule goes.

### 5.3 Keys of the next occurrence

Every row of the next occurrence takes the key of its predecessor through `updatePredictableKey`: the header and the
items of a receipt (`c::predict::1`), the sides of a transfer and the linked transactions. A linked one names the
next key of its main transaction. Two devices that both pay the same entry automatically create the same rows, and
the sync merges them instead of doubling them.

Every row that a payment, a skip or an edit writes gets the current modification time, the header included. Undo
writes a delete log for each row of the next occurrence that it removes.

When one device changed the due receipt before both paid it, the merge can leave a kept total that the items don't
add up to. `repairComposites` then lets the Rest take the difference, or sets the total to the sum of the items when
there is no Rest. In a receipt without a schedule or in another currency the total always follows the items, so that a
repair never changes what was paid.

### 5.4 Backups, CSV and Cashew

- **Backups** hold everything. A backup from this version can't be restored into 7.2.0 or older.
- **CSV** exports paid transactions only, so it holds the receipts that were paid, as composites. It has no schedule,
  as for plain transactions. The column `link type` gets the value `fee`, and `linked to id` can hold the id of a
  composite.
- **Export to Cashew** writes each item as a repeating transaction of its own, named "<receipt>: <item>". The user
  pays each one there. A fee becomes a plain expense with the line "Fee for Monthly savings, Dec 28" in its note, as
  refunds have theirs.
- **Files from Cashew** hold no composites and no links. Nothing changes.

### 5.5 Settings

None. The category of the last fee is read from the newest fee.

## 6. Totals and budgets

A due receipt counts in no balance, budget or Summary, as a due transaction. Once it is paid, each item counts in its
category.

**A fee is an ordinary expense.** It counts in the expense totals of Transactions, Home and Summary, in the total of
its day, in its category and in the budgets that take that category. "Count with the Purchase" doesn't change that. A
transfer whose sides differ lowers the net worth by the difference, and no expense total shows it, because the sides
are Balance Corrections. With a fee, the net worth and the expenses agree:

| | Net worth | Expenses |
|---|---|---|
| −1,000.51 and +1,000.00, no fee | −0.51 | 0.00 |
| −1,000.00 and +1,000.00, and a fee of −0.51 | −0.51 | 0.51 in Bank fees |

Story 1, monthly from December 28, with 5,420.00 in Current and 12,000.00 in Savings:

| | Current | Savings | Bank fees in December | Net worth |
|---|---|---|---|---|
| Before | 5,420.00 | 12,000.00 | 0.00 | 17,420.00 |
| Paid on December 28 | 4,419.49 | 13,000.00 | 0.51 | 17,419.49 |
| Undone | 5,420.00 | 12,000.00 | 0.00 | 17,420.00 |
| Skipped instead | 5,420.00 | 12,000.00 | 0.00 | 17,420.00 |

After the payment and after the skip, one transfer is due on January 28, with −1,000.00 in Current and +1,000.00 in
Savings, and a fee of −0.51 linked to the side of Current. After Undo, the ones of December 28 are due.

**Money that comes back for a transfer is an ordinary income,** in its own category and on its own day. "Count with the
Purchase" doesn't change that either, because there is no purchase: a transfer counts nowhere. A transfer of 500.00 on
March 28 with a fee of 2.00, and 3.00 cashback on April 3, both in Bank fees:

| | March | April |
|---|---|---|
| Bank fees, spent | 2.00 | 0.00 |
| Income | 0.00 | 3.00 in Bank fees |

A purchase of 480.00 in Entertainment with a fee of 2.40 in Bank fees, a cashback of 4.80 and a refund of 60.00: with
"Count with the Purchase" on, Entertainment counts 415.20 on the day of the purchase, and Bank fees counts 2.40. The
account changes by −417.60 in both cases.

More examples:

| Case | This payment | The next one |
|---|---|---|
| Phone bill −65.00: Plan −45.00, TV −20.00, paid with 21.20 for TV in RT-05 | Plan −45.00, TV −21.20 | −45.00, −20.00 |
| The same bill, no Rest, bank row −66.20 | Plan −45.00, TV −20.00, a Rest of −1.20 in Phone | −45.00, −20.00 |
| The same bill, bank row −63.00 | Plan, the largest item, takes it: −43.00, −20.00 | −45.00, −20.00 |
| Rent −1,850.00 with a kept total: Rent −1,700.00, unnamed Rest −150.00. Bank row −1,862.40 | Rent −1,700.00, Rest −162.40 | Rent −1,700.00, Rest −150.00 |
| The transfer of story 1, paid with 900.00 | −900.00 and +900.00, fee −0.51 | −1,000.00 and +1,000.00, fee −0.51 |
| 200.00 EUR at 4.97, fees of 1.50 EUR and 5.00 RON | Euro account −201.50 EUR; Current +994.00 − 5.00 = +989.00 RON | The same amounts |
| The side of Current moved to December 29, "Update Both", then "Update All" | All three rows on December 29 | On the 29th |
| The same with "Only Current" twice | Only the side of Current on December 29. The fee stays on the 28th and linked | Each on its own day |

## 7. Interfaces with other features

- **Linked transactions.** An item of a paid occurrence can be the main transaction of a refund, as any item can. The
  rules of §3.9 change what refunds, cashback and reimbursements do when their purchase moves, is paid or repeats.
- **Rename rules.** A bank row that pays a due receipt offers a rule for the receipt's name, as for a plain
  transaction.
- **Tags and people.** The next occurrence keeps them for each item.
- **Loans.** Lent and borrowed transactions and long-term loans stay out of composites, as in composite transactions.

## 8. Risks

- **Older versions strip the schedule and the fees' links.** §5.1.
- **Code that pays one row at a time.** `markUpcomingAsPaid` and `markSubscriptionsAsPaid` walk over transactions. An
  item paid on its own would leave a receipt half paid. Every such path resolves the entry of a row first, and the
  repair copies `paid` over the items.
- **Automatic payment in the wrong order.** A fee that is paid before its transfer needs the key of a next occurrence
  that doesn't exist yet. The main transaction is therefore paid first, and a link to a next occurrence that never
  comes is taken off.
- **Two questions in a row.** Moving one side of a transfer with a fee asks about the other side and then about the
  fee. One question for both couldn't move a side with its fee and leave the other side, as when the receiving bank
  books a day later.
- **Code that takes every link for money back.** `amountBack`, the chips, the budget's "back" line and the counting
  expressions read links without their kind. Each one has to leave fees out.
- **Queries that know one link column.** Whatever joins `linked_transaction_fk` today has to read both, or money back
  for a whole bill is left out of a total. One SQL expression and one Dart function give the main transaction of a
  row, and the others use them.
- **Transfers without a stored link.** The migration links only pairs that can't be mistaken (§5.2). The rest show as
  transactions on their own.

## 9. Parts

One pull request, with a commit or more for each part. It builds on the change that makes the stored link the only
one (§5.2).

| Part | Content |
|---|---|
| RT1 | The shared schedule columns, the repair, the schema version, sync and Export to Cashew |
| RT2 | Paying, skipping, undoing, automatic payment, the end of a series and reminders of a receipt |
| RT3 | The schedule in the composite editor, splitting a scheduled transaction, RT-05 |
| RT4 | The link kind Fee: its rules, counting, the type Fee for expenses, the cards "Fees" and "Other Side", CSV and Export to Cashew |
| RT5 | Links to a whole itemized transaction: the column, the repair, counting, the picker, splitting and merging (§3.10) |
| RT6 | Linked transactions of every kind follow their main one (§3.9) |
| RT7 | Lists: the rows of fees, linked transactions under an itemized one, a due receipt on Scheduled, Subscriptions and Home |
| RT8 | The Transfer page: fees and repeating; the link parameters |
| RT9 | Bank rows for due receipts |

### Existing code that changes

| File | Change |
|---|---|
| `database/tables.dart` | The schema version with `linked_composite_fk`, `TransactionLinkType.fee`, the counting expressions without fees. The count of the Upcoming and Overdue cards |
| `struct/upcomingTransactionsFunctions.dart` | `markAsPaid`, `markAsSkipped`, `undoPayment`, `removePayment`, `markSubscriptionsAsPaid`, `markUpcomingAsPaid` and `openPayPopup` work on an entry: a transaction, a transfer or a composite, with the linked ones that go along. The popups of lent and borrowed transactions stay as they are |
| `struct/transactionLinks.dart` | Rules by kind, what goes along, the repair |
| `widgets/transactionLinksSection.dart`, `widgets/linkPickerSheet.dart` | The cards "Fees" and "Other Side", the two questions about linked transactions, the kind Fee |
| `pages/addTransactionPage.dart` | The type chips and the repeat block move to a widget of their own, which the Transfer page shares. The conditions of "Split into Items". The new cards and questions |
| `widgets/selectedTransactionsAppBar.dart` | The question about linked transactions for a selection; copies that keep their links to each other |
| `pages/transferBalancePage.dart`, `struct/balanceTransfer.dart` | Fees, the type chips and the repeat block |
| `struct/compositeTransactions.dart` | The shared columns, `canSplit`, `repairComposites`, links to a whole composite when it is split, merged or dissolved |
| `struct/listGrouping.dart`, `widgets/transactionEntries.dart`, `widgets/transactionEntry/transferPairHeader.dart` | A transfer takes the fees of its day as more rows |
| `struct/external/matching.dart`, `matchRunner.dart`, `decisions.dart` | Due composites, and the difference |

## 10. Tests

- `test/repeating_composites_test.dart`: the rows of §6 about receipts, the end date, the goal rule, automatic
  payment of several missed months, Undo after an edit, and a skipped month.
- `test/linked_follow_test.dart`: every row of the table in §3.9, for a fee of a transfer, and for a cashback of a
  plain purchase, of a whole itemized one and of an item, each on the same day and on another one, also through a
  selection.
- `test/transfer_fees_test.dart`: a transfer with no fee, with one on either side and with both: "Update Both" and
  "Only Current", in one currency and between two, "Delete Both", paying by hand and automatically, and the next
  occurrences with their links. The sides end up the same with and without fees.
- `test/transaction_links_test.dart`: every kind of link to a plain transaction, a whole itemized one and an item,
  with the same totals for the plain and the itemized one; splitting, merging and deleting items that have linked
  ones; the rules by kind, the repair, and budgets, Summary and "back" amounts that leave fees out, with "Count with
  the Purchase" on and off.
- `test/shared_sync_test.dart`: two devices pay the same receipt and the same transfer with a fee, with and without
  an edit on one of them.
- `test/migration_test.dart` and `test/round_trip_test.dart`: the new version, a due receipt and a due fee in a
  backup, CSV and Export to Cashew.
- `test/transfer_fees_test.dart` and `test/repeating_bills_ui_test.dart`: the steps of §4.1 and the cards of §4.8 at text
  scale 1.0 and 1.5, 360 dp wide.
- `test/linked_edits_test.dart`: §4.10 and the row "Fee for" on the pages, saved and discarded.
  `test/fee_refund_types_test.dart`: the types Fee and Refund of a transaction and of an item.
  `test/linked_edits_save_test.dart`: what the save writes of them, also after one that failed.
  `test/linked_saved_from_card_test.dart`: saved ones, whose pages save over the unsaved changes of the main one.
  `test/linked_orphans_test.dart`: no new one is saved without its link, from the add page and from the Transfer page.
  `test/linked_edits_follow_test.dart`: how what waits follows the main transaction.
  `test/linked_edits_labels_test.dart`: a tag or a person that is renamed or deleted while one waits.
- `test/list_grouping_test.dart` and `test/transfer_pair_layout_test.dart`: the order of the rows, a list of one
  account, a fee on another day, and rows of a fee and of a side that start and end at the same places, at both text
  scales.
- The matching tests: every row of the table in §4.6.

## 11. Decisions

1. **A fee is a linked transaction** (§2), and the two sides of a transfer stay as they are today. With and without
   fees, a transfer behaves the same.
2. **Every kind of link follows its main transaction by the same rules** (§3.9), and only when both are on the same
   day. The question on deletion is for all days, as it is for refunds today.
3. **Editing the due one changes all later ones too,** as for every repeating transaction. An amount entered while
   paying (RT-05) is for that payment only.
4. **A difference on a receipt goes to the Rest, without a question** (§3.4). A sheet that asks where it goes would
   add a step for a rare case, and the user can edit the items afterwards.
5. **The schedule is on the items,** so it needs no column (§2).
6. **Transfers don't get the type Subscription** on the Transfer page. Repetitive does the same, and the
   Subscriptions page stays a list of services.
7. **An item paid with 0** stays in the receipt. Taking it out could dissolve the receipt, and Undo could then not
   restore it.
8. **Another currency** keeps both scheduled amounts (§3.7), as plain repeating transfers do.
9. **A transfer with fees has flat rows in lists** (§4.2). A fee and the amount of the transfer have the same rank.
10. **The existing pages keep their layout** (§4.2).
11. **The page of a side shows the other side** (§4.8), so it is clear what belongs together. Each side is edited on
    its own page.
12. **An itemized transaction behaves like a plain one** (§3.10). Every kind of link can name the whole one or an
    item, at the price of one column. Linking to the first item in place of the whole transaction couldn't be told
    from a link to that item, and would break when it is deleted.

13. **Only new fees and refunds wait for the save of their main transaction** (§4.10). They have nothing to be linked to
    before it. A saved one has a page of its own, which works the same from everywhere.
14. **Money that comes back for a transfer always counts as income** (§6), whatever "Count with the Purchase" says.

## 12. Out of scope

- Suggesting to mark a payment and its fee paid with one bank row. Only paid ones are suggested together (§4.6).
- Items that belong to a loan, such as the principal and the interest of a mortgage payment.
- Fees that are computed, such as 0.5 % of the transfer.
- A receipt that is paid in several payments.
- Choosing "only this one" when editing a due transaction (decision 3).
- Asking where the difference to a bank row goes (decision 4).
- A list of all occurrences of a series.
