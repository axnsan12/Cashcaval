# Linked transactions and deposits

Status: built. Not built: the budget and Summary category lists show a linked row on its own date, and a
refund nests under its purchase only when both fall on the same day.

[repeating-receipts-and-fees.md](repeating-receipts-and-fees.md) adds the link kind Fee, links to a side of a transfer
and to a whole itemized transaction, what happens to linked transactions when their main one changes, and how they are
added on its page (§3.6, §3.9, §3.10 and §4.10 there).

Mockups: [mockups/linked-transactions.html](mockups/linked-transactions.html), screens 1–8. The feature
builds on [composite-transactions.md](composite-transactions.md) for discount, voucher and deposit lines
inside a receipt, and for transfer items.

Paths are relative to `budget/lib/` unless they start with `docs/` or `test/`. Amounts in this file are
invented.

## Goal

Some money comes back because of an earlier payment: a refund for returned shoes, cashback on a
purchase, an employer paying back a work train ticket. Cashew records these as plain income. The
purchase still counts in full in the month it was made, the refund shows up as income in a later
month, and nothing connects the two.

A linked transaction names the transaction it gives money back for. Cashcaval shows the link on both
sides, and budgets and the Summary count the money that came back against the purchase: in the
purchase's category, in the purchase's period, as less spending rather than as income. Account
balances do not change: money still moved on the day it moved.

Three related cases need no link:

- **Lines on the same receipt.** A discount or a voucher used on the bill is an income item of the
  receipt (composite plan). It always counts against the receipt, as less spending in its category.
- **Friends' shares.** Money friends owe is a balance, not a refund. Their share of a bill is a
  transfer item to a separate account for pending reimbursements, and their payback is a transfer from
  that account. Its balance is what they still owe. Loans stay for longer-term debts, created
  explicitly.
- **Deposits.** A deposit is money paid with a purchase that comes back when something is returned:
  bottles and cans, a festival cup, a rented item. Deposits do not pair up one to one: bottles from one
  receipt come back on different days, some never come back, and one voucher pays back bottles from
  several shops. So a deposit is an ordinary expense in a **Deposits** category, and a deposit refund
  is an ordinary income in the same category that lowers deposit spending. Over all time, Deposits
  spending in the Summary is the deposit money still out. Cashcaval creates the category by default, with
  subcategories Bottles, Cups and Rentals.

### User stories

1. A user buys running shoes for 120.00 on March 28 and gets 40.00 back on April 3 for a price
   adjustment, then links the refund to the purchase. The user's March clothing spending shows 80.00,
   and their April income is not inflated by 40.00.
2. From the purchase the user taps "Add Refund"; the amount, category and account are filled in.
3. In the Transactions list the purchase shows "40.00 back" and the refund shows what it refunds. A tap
   on either chip opens the other.
4. A supermarket receipt has six bottles of water and a 3.00 deposit on the bottles. The receipt scan
   puts the deposit line in Deposits › Bottles.
5. Two weeks later the user returns four of those bottles and two from another shop. The machine's
   3.00 voucher pays part of today's bill. On today's receipt it is an income item in
   Deposits › Bottles: it lowers the bill and the user's deposit spending, and today's groceries count
   at their full price.
6. At a concert a user pays 10.00 deposit for two cups and gets 5.00 back on the card at the end; one
   cup is lost. Both rows are in Deposits › Cups, and the user leaves them there.
7. A user wants to know how much deposit money is still out. In the Summary for all time, Deposits
   shows 7.00 spent: the deposit money still out, 5.00 of it the lost cup.
8. A user pays 150.00 for dinner for three. On the receipt the user's share is 50.00 in Restaurants,
   and the two friends' 100.00 is a transfer to the user's "Pending reimbursements" account. When Alex
   pays the user back, the user records a transfer from that account. Restaurants shows 50.00, and the
   account shows that Sam still owes 50.00.
9. A user's employer pays back a 240.00 train ticket from a work trip. The user links the payment to
   the ticket as a Reimbursement, and the user's travel spending for March leaves the ticket out.
10. A user prefers the old way and turns off "Count with the Purchase". Refunds then count as income
    on their own date again, as in Cashew.

### What Cashew does today

Nothing specific. A refund is an income transaction, usually in the purchase's category. It counts:

- in the account balance on its own date;
- as income in the Summary and the Transactions header;
- in an expense budget only when the budget includes income (`BudgetTransactionFilters.includeIncome`;
  `onlyShowIfFollowsFilters` keeps only `income = false` rows otherwise), and then in the period of the
  refund's date.

A deposit is an expense in whatever category the user picks, and its refund is income. Cashcaval adds a
Deposits category, created by default, in which money that comes back lowers deposit spending.

`paired_transaction_fk` links the two legs of a transfer. It is not used for refunds or deposits, and
its meaning must not change: Cashcaval adds tables and nullable columns and never changes the meaning of
a Cashew column.

## The model in one paragraph

Three nullable columns on `transactions`. `linked_transaction_fk` names the transaction this one
gives money back for, and `linked_composite_fk` names an itemized transaction as a whole instead.
`link_type` says how: refund, cashback, reimbursement, or fee, for an expense that was paid with its
target. Money that comes back is an income, whatever its target is: a purchase, a side of a transfer, or an income, such
as a receipt with groceries and a larger return on it. For an income, it can also be money that was given back, an
expense. Links go one level deep: a target is never itself linked. Many rows can link to one target, and a row links to at most one: a refund for two orders is split into items,
each linked to its order. One setting, `linkedCountWithOriginal` (default on), counts linked rows with
the purchase in budgets and the Summary; off gives Cashew's counting. Receipt items need no link: an
unlinked item counts on the side of its category, so a +3.00 discount in Groceries is 3.00 less grocery
spending, whatever the setting. Friends' shares are transfers to and from a pending-reimbursements
account. Deposits are ordinary rows in the Deposits category.

Why columns and not a link table:

- A linked row names at most one target, so one column is enough. Many-to-one needs no table.
- Links sync with the transaction row and need no new sync table, delete log type or merge code.
- Cashcaval's backups and exports keep the columns. Export to Cashew drops them, and each row becomes
  the plain income or expense Cashew would have had.

A link table would allow one refund row for several purchases. Splitting the refund into items, each
linked to one purchase, covers that case (question 10). "Refund 2 Items" (L8) builds
such a refund for items of one receipt.

## UX

### Words

- *Linked transaction*: the row that gives money back. *Target* or *purchase*: the row it names.
- Link kinds, as shown:
  - *Refund*: money back for something bought: a return, a price adjustment, a cancelled order.
  - *Cashback*: a reward paid back on a purchase.
  - *Reimbursement*: an employer, an insurer or another third party paying back an expense, when no
    balance with them is kept. Money friends owe is not a reimbursement; it goes through the pending
    account.
- *Pending reimbursements*: an ordinary account the user creates (it may mirror a Splitwise account,
  external accounts plan). A friend's share of a bill is a transfer item to it; the friend's payback
  is a transfer from it to the account the money arrived in. Its balance is what friends still owe.
- *Deposit*: money paid with a purchase that comes back when something is returned (bottles and cans,
  festival cups, rentals); an expense in the Deposits category. *Deposit refund*: deposit money that
  came back, as cash, a card refund or a voucher used on a bill; an income in the Deposits category.
- Settings label: "Count with the Purchase".

### Purchase edit page: refunds section (screen 1)

On the add and edit page, for a transaction that has linked rows, a card under the note:

- Title "Fees and Refunds", and under it a summary line: "Paid 120.00 · back 40.00 · net 80.00". A purchase in another
  currency counts in it while everything that came back is in it too, and the line "Exchange difference −lei0.87" follows
  ([transaction-currency.md](transaction-currency.md#56-other-features)). Otherwise it counts in the currency of the
  purchase's account.
- One row per linked transaction: kind icon, its title, or its category without one, and below that the kind and date
  ("Refund · Apr 3") and the account if it differs. The amount is in green. In an itemized purchase, the line also names
  the item that it pays back, unless the title does ("Refund · Board game · Apr 3"). A refund of several items is one row
  with all of them ("Refund · Scarf, Board game · Apr 3") and their sum. In the sheet of an item, it has the part of that
  item.
- A tap opens that transaction. A new one waits for the save of this page, and the page of a saved one saves by itself
  ([repeating-receipts-and-fees.md](repeating-receipts-and-fees.md#410-new-fees-and-refunds-wait-for-the-save)).
- On a receipt that comes to an income, what came back for an item of it is added: "Received 15.00 · back 45.00 · net
  60.00".
- A purchase that several accounts paid counts with its price, and not with what its own account paid
  ([composite-transactions.md](composite-transactions.md#a-purchase-that-several-accounts-paid-screens-1821)).
- When the linked amounts exceed the purchase: an amber line "More came back than was paid" under the summary.
- Buttons "Add Fee" and "Add Refund", always both. "Add Refund" opens the add page for a new income transaction with:
  - the amount still open (purchase minus what came back, at least 0), editable;
  - the purchase's category, subcategory, account and budget exclusions;
  - the purchase's title, today's date, and the link set (kind Refund, changeable). For a purchase that is due, the
    refund has its day and its schedule.
- The icon of a fee is a percent sign, in this card, in the picker and in the menus. The chain stands for a bank
  transaction alone (EA-30 of [external-accounts.md](external-accounts.md)).

For a transaction with no linked rows, the two buttons are under More Options, and in the ⋮ menu of the edit page.
They are hidden for loans, credit/debt, and for linked rows themselves. For a transfer, "Add Refund" starts like "Add
Fee" ([repeating-receipts-and-fees.md §3.6](repeating-receipts-and-fees.md#36-fees)).

The transaction's long-press menu gains "Add Refund" too.

### Fee and Refund are types of a transaction

What a transaction is for is chosen where its type is. The type chips of the add and edit page have one more, right after
Default: **Fee** for an expense, and **Refund** for an income. A transaction that is a cashback or a reimbursement has that
name on the chip.

- **A tap only selects the type.** No dialog opens. A row unfolds below the types: "Refund for" with "Tap to choose". Until
  something is chosen, "Choose Transaction" stands in place of the button that saves.
- **The row** names the target, without a box around it: its category icon, "Refund for" in small letters over its
  title, and its day over its amount at the end. "counts in March" follows the small letters when the budgets count the refund there. A
  tap opens the picker, and a long press the page of the target, as on the box of a bank transaction. On a page that
  was reached from the target's page, a long press opens the picker too, which has the target and its items alone.
- **Default makes it an ordinary transaction again.** The row folds away. Until the page closes, a tap on Refund brings the
  same target back. So does a tap after Lent or Borrowed, which take the place of Refund too. Those two have a sign of
  their own, and leaving them brings the sign of the refund back.
- **A fee or a refund can also be due.** With Upcoming, Subscription or Repetitive, two types are on. A tap on one of the
  two turns that one off. The row of the target comes first, and the repeat block stands below it.
- **The sign decides between Fee and Refund.** While no target is chosen, Expense and Income switch from one to the other.
  With a target, the sign stays, and a tap on the other one says "Choose Default first".
- **A new fee or refund** that was opened from its target's page has no Default, Lent or Borrowed. A user who doesn't want
  it leaves the page.
- The sheet that explains the types has Fee or Refund too.

A transfer, a transaction of a loan and one that has fees or refunds itself don't have the type. Neither does an itemized
transaction, whose items can be for different things: one receipt can hold a returned item, a charge for the return and
ordinary items. Each item has the types Default and Fee or Refund in its sheet instead, with the same row below them
([composite-transactions.md](composite-transactions.md)).

### The picker (screen 2)

The **link picker** sheet is built like "Link to Existing" of a bank row (`transactionPicker.dart`):

- Title "Refund For…" with the chosen kind, subtitle "Money that comes back for an earlier transaction".
- Kind chips: Refund, Cashback, Reimbursement. The chosen kind is stored in `link_type`.
- A search field (title, note, amount, merchant). A search looks through all earlier days. Below it are the same order
  chips as in Link to Existing: Best match, Date and Amount. The order stays for the next time.
- Candidates, newest first, after a "Best match" group. By date or amount, they are one list without groups:
  - not loans or credit/debt; not themselves linked; not what another account paid of a purchase, because the purchase is
    there itself. An income can name anything else, and an expense that gives money
    back only an income. An income is never a best match for an income;
  - within 120 days before the row's date, with "Show Older" as a small button at the end;
  - best match: the same category and an amount at least as large, within 60 days; an exact amount
    match goes to the top with "same amount". The amount is what the candidate comes to with everything that is linked
    to it: its amount less what came back, plus the fees. What the row being edited gives back doesn't count. So a
    purchase of 120.00 with 40.00 back fits a refund of 80.00, and one that came back in full is no best match.
  - for a row without a category, such as one of the bank, best match: exactly the same amount, within 60 days.
  - for a fee, and for a side of a transfer, best match: the same account and day.
  - Each candidate shows its category icon, title, account, date and category, the amount, how much
    already came back for it, and what it comes to ("40.00 back · net −80.00"). The net has the sign and the colour of the
    amount.
  - Each row ends with a radio button, and a tap chooses the row. The chosen one is tinted, and stays in the list
    when a search or the days leave it out. The amounts of all rows line up in one column.
  - A composite shows once, in the place of what fits best in it, the whole or an item, and its radio button has an arrow in it. A tap chooses the
    whole composite and folds its items open below it, and the next taps fold them and open them again. The button is
    filled while the whole composite is chosen, and outlined in the same colour while items of it are. A tap on it then
    folds the items without changing the choice. A composite that can't be chosen as a whole has the arrow alone.
  - For income, the items of a composite have check boxes, because money can come back for several of them (L8). One
    checked item is the link. With two, "Choose" becomes "Refund 2 Items", and the row being edited then becomes a
    receipt of its own, with one item per chosen item, each linked to it (see below). A check mark under another
    composite, or another row, takes the place of what was chosen. A fee belongs to one item, so its items have radio
    buttons.
- One button, "Choose". When something was chosen before, it waits for a change. The type Default takes a link off.

Choosing a target copies its category, subcategory and budget exclusions to the row being edited,
with a snackbar "Category set to Clothing, as the purchase" and Undo. The user can change them
afterwards. A side of a transfer has none to copy, and money that comes back for an income keeps its own.

### Money back for several items of one receipt (L8)

A link names one row, so money back for several items of one receipt is a receipt itself: one income
item per returned item, each linked to the item it pays back. Two ways lead there:

- **From the money back.** "Refund 2 Items" in the picker opens the box of the items on the same page.
  The row keeps its amount as the total; each
  item starts with what has not come back for its purchase item yet, and "Not itemized" takes any
  difference and keeps the row's own link, if it had one. A row without an amount yet takes the items'
  total. Nothing is saved until the user saves the page.
- **From the purchase.** The ⋮ menu of a saved receipt has "Refund Items" while the receipt has an expense
  item without a link. It opens a sheet "Refund Items", "Choose the items that came back. Each gets a
  linked refund item.", with the items that can get a refund, what came back for each, and check
  boxes. One item opens "Add Refund" for it; more open the add page with a new receipt named like the purchase, dated
  today, with one linked item each ("Refund 2 Items").

In the box of the items a linked item shows a green chip "↩ Mar 3", the day of its purchase, and a fee the chip "% Mar 3".
The sheet of the item shows the type and the purchase in place of "Counts against the receipt". Saving keeps every item's
link, and drops one whose purchase item is gone or whose sign now matches it.

"Split into Items" makes each item of a refund a refund for the same purchase, and so for a fee. "Merge Items" keeps the
link when all items are of one kind and for the same transaction, and the merged transaction then has the type again.
Otherwise it is an ordinary one. Merging a purchase receipt into one row moves its items' refunds to that row.

Saving an income transaction in an expense category without a link shows, when there is a good
candidate, a snackbar "Refund for Running shoes, Mar 28?" (L6). A tap on it links the two. It stays
quiet in the Deposits category, where income is deposit money coming back. Candidates and suggestions
are local queries; nothing here calls Gemini.

### Lists: both days (screens 3, 4)

Rows stay on their own dates in the Transactions list and on Home, because those lists show when money
moved. The Transactions page header and the day totals use real dates and own signs too. Chips in the
meta line show the link:

- **On the refund's day** (screen 3): the refund row shows a green chip "↩ Mar 28", the day of the purchase. The chip
  leaves out the title, which can be of any length. A tap on the chip opens the purchase, or
  its receipt when it is an item. A fee has the chip "% Mar 28". With "Count with the Purchase" on and the target in
  another month, the row of the target on the refund's page adds "counts in March"; a third chip in the list would not fit
  next to the account chip.
- **On the purchase's day** (screen 4): the purchase row shows a chip "↩ 40.00 back". The net is on the
  purchase's "Fees and Refunds" card. The chip leaves out money that has a row of its own in the same stack: under a
  purchase, under a side of a transfer, or under the items of a receipt. Without any other money that came back, there
  is no chip. Money of another day, an itemized refund and a refund that a filter leaves out have no row in the stack,
  so the chip counts them.
- When both rows are in the same day group (a same-day refund), the linked row nests under its target
  as a child row with the layout of a receipt's item, hung from a connector, without the "↩" chip.
- Lists that show a budget's or a Summary category's transactions take linked rows by the date they
  count on (see [Calculations](#calculations)), so the list adds up to the total above it. There a
  linked row nests under its target when both are listed, with its own date in its meta line ("Apr 3").

### Discounts, vouchers and deposits inside a receipt (screens 6, 7)

An unlinked item of a receipt counts on the side of its category in budgets and the Summary, whatever
the setting:

- An income item in an expense category, such as a discount line or a voucher used on the bill, lowers
  spending in its category. The receipt then costs what was paid.
- An expense item in an income category lowers income the same way.
- Every other item counts on its own side, as in Cashew: the taxes of a payslip count as expenses
  (composite plan, worked examples).
- A linked item (a returned item of a composite refund) follows the link and the setting instead.

The item sheet needs no kind for this. Under the category, an income item in an expense category shows
"Counts against the receipt: 3.00 less spending in Groceries."

Deposit and deposit refund lines are ordinary items in the Deposits category: an expense item for a
deposit paid, an income item for a deposit voucher used on the bill. The voucher counts against the
receipt as less spending in Deposits, and the groceries count at their full price. Like any item whose
category differs from the receipt's, deposit items show their category as a chip ("Deposits ·
Bottles").

The receipt scan (composite plan, C8; it runs only when the user asks) maps `deposit` lines to expense
items and `deposit_refund` lines to income items in the Deposits category, with the subcategory of the
last deposit item from the same merchant, or none. A line the answer calls a product but whose text
holds a deposit word (below) is read as a deposit, or as a deposit voucher when it lowers the bill.
Without a Deposits category these lines take the category the scan suggests. Separate `discount` lines
are ordinary income items (composite plan).

### The Deposits category

Cashcaval creates a category "Deposits" with subcategories Bottles, Cups and Rentals once on each device:
with the default categories on a new install, or on the first start after the update. It leaves it out
when the user has a main category named Deposits already; the receipt scan then uses that one. The
setting `depositsCategoryCreated` records the creation, so a user who deletes the category does not
get it back.

A title typed on the add page, or an item name in the item sheet, that holds a deposit word puts the
row in Deposits when no category is chosen yet; the row keeps its sign, so money back stays income. In
the add sequence the category step then asks only for the subcategory. Receipts are printed in the
shop's language, so the words (`struct/depositWords.dart`) apply whatever the app's language, and
cover the countries with deposit return schemes: "deposit", "CRV", "SGR", "RetuRO", "Pfand",
"Leergut", "statiegeld", "pant", "pantti", "užstatas", "depozīts", "kaucja", "zálohovaný",
"betétdíj", "povratna naknada", "consigne", "depósito", "cauzione" and a few more. A word matches at
the start of a word; German and Finnish ones also inside compounds ("Flaschenpfand"), and short ones
only as whole words ("pant", not "pantofi"). Czech and Slovak "záloha" alone also means an advance
payment, so only the adjective "zálohovaný" counts.

After that it is an ordinary category: the user can rename, recolour, archive or delete it. A deposit
outside a receipt (a cup at a bar, a rented item) is an expense in Deposits, and the money that comes
back is an income in Deposits. A deposit that never comes back can stay where it is. Deposits need no
links: a voucher pays back bottles from several receipts, and some never come back.

### Summary, budgets and category pages (screen 5)

With "Count with the Purchase" on:

- The Summary's category breakdown, the pie, budgets, category limits and the Home sections that
  show them count a linked row in its target's period and on its target's side: a refund lowers
  spending instead of adding income.
- A budget's progress shows "Spent 120.00 − 40.00 back" when the period holds linked money, and the
  budget's transaction list nests the refund under the purchase.
- The Summary's income total leaves out refunds of purchases.

Money that comes back for a transfer counts as income on its own date and in its own category, with the setting on or
off: the transfer itself counts nowhere, so there is no purchase to count with.

With it off, separate refunds count as in Cashew: as income on their own date. Receipt items count on
their category's side either way.

Deposits do not depend on the setting. Every row in the Deposits category counts on its side: deposits
paid add to Deposits spending, and money that comes back lowers it, whether it is a voucher on a
receipt or money paid back on its own (cash from the machine, a card refund). Over all time, Deposits
spending is the deposit money still out, together with deposits that will never come back. A budget
counts all of it when it covers the Deposits category; a budget that should leave deposits out
excludes the category.

### Settings (screen 8)

More → Transactions, a new group "Refunds":

- "Count with the Purchase" (switch, `linkedCountWithOriginal`, default on). Description: "Money that
  comes back counts in the purchase's month and category, as less spending. Account balances always
  use the real dates."
- An info button on the switch opens a popup with this file's examples.

### Selection and bulk edit

- Bulk edits treat linked rows like other rows. A bulk category change on a target asks "Also move 2
  linked refunds?" (the same question as in [Changing a target](#changing-or-deleting-a-target)).
- Bulk Income/Expense on a linked row or a target is refused for that row, with the reason "Linked
  transactions keep their sign", like loans and transfers today (`canBulkSetIncome`).
- Duplicate copies a linked row without its link, and a target without its linked rows. When the selection
  holds both, the copies are linked to each other.

### Changing or deleting a target

- Changing a target's category or subcategory asks "Also move 2 linked refunds to Household?" with Yes
  and No.
- Changing a target's sign is blocked while it has linked rows: "Remove the refunds first"
- Deleting a target with linked rows: "1 linked transaction (+40.00)". Buttons "Delete Only This" (the
  linked rows become plain transactions, with their links cleared), "Delete All" and "Cancel".
- A new day, type, repetition or account asks "Update Linked Transactions?" about the linked rows of the
  same day.
- Deleting a linked row needs no extra question.

### Search and CSV export

- Search is unchanged; the chips appear in results.
- Cashcaval's CSV export adds `id`, `linked to id` and `link type` columns at the end (see
  [Import and export](#import-and-export)).

## Data model

### Columns (Drift)

On `Transactions`, after the composite columns:

```dart
  // Cashcaval, schema 1003: the transaction this one gives money back for: a refund, cashback, a
  // third party's reimbursement.
  TextColumn get linkedTransactionFk =>
      text().nullable().references(Transactions, #transactionPk)();
  // Cashcaval, schema 1003: how this transaction relates to the one it is linked to.
  IntColumn get linkType => intEnum<TransactionLinkType>().nullable()();
  // Cashcaval, schema 1016: the composite that this transaction is linked to as a whole.
  TextColumn get linkedCompositeFk =>
      text().nullable().references(CompositeTransactions, #compositePk)();
```

```dart
// Stored by index in transactions.link_type. Append only.
enum TransactionLinkType {
  refund,
  cashback,
  reimbursement,
  fee,
}
```

A local index, like the others:

```dart
@TableIndex(name: 'transactions_linked', columns: {#linkedTransactionFk})
```

Settings keys: `linkedCountWithOriginal`, default `true`, which syncs like other settings;
`depositsCategoryCreated`, default `false`, set on each device once it created the Deposits category.

No new table, so no new `DeleteLogType` or `UpdateLogType` values.

### The Deposits category

No column marks a transaction as a deposit; the category does. `struct/depositsCategory.dart`
creates the category with fixed keys: `cashcaval-deposits` for the category, and
`cashcaval-deposits-bottles`, `cashcaval-deposits-cups` and `cashcaval-deposits-rentals` for the
subcategories. It writes them with the oldest modification time, the way `createDefaultCategories`
writes Cashew's default categories. Two devices that both create it before they sync end up with one
category, and a later rename or recolour on either device wins.

Code finds the category by its key: the counting in budgets and the Summary, the receipt scan's
mapping, the title pick and the quiet suggestion snackbar. A category the user creates by hand is an
ordinary category; the scan may still use it for deposit lines by its name.

### Invariants

Kept by `struct/transactionLinks.dart`:

1. A row that gives money back is an income. For a target that is an income and no transfer, it can also be an expense,
   which was given back. A fee is an expense, and its target can be an expense or an income.
2. A target is not linked itself.
3. Neither side of a link is a transfer (category "0"), a loan (`objective_loan_fk`), or credit/debt. The target can be
   a side of a transfer, also one that belongs to a loan.
4. A row does not name itself, its own composite or an item of it.
5. `link_type` is set exactly when the row names a transaction or a composite, and it names only one of them.

`repairLinks(db)` runs after a sync merge and after an import. It clears the link columns (with a
fresh `date_time_modified`) on rows that break 1–5 or whose target is missing. It returns whether it
changed anything. Versions before 1018 refuse money back for a transfer (rule 3) and clear its link, so that version keeps
them from syncing with a device that has one ([storage-format.md §2.5](../storage-format.md#25-cashcavals-schema-versions)).

### Schema version and migration

Linked transactions came with schema version 1003. They add no log types.

- Step:

  ```dart
  from1002To1003: (m, schema) async {
    await m.addColumn(schema.transactions, schema.transactions.linkedTransactionFk);
    await m.addColumn(schema.transactions, schema.transactions.linkType);
    await createLocalIndexes(schema.entities.whereType<Index>());
  },
  ```

  A database at 49 runs the earlier steps first, then this one. The partial index
  `transactions_linked` (`WHERE linked_transaction_fk IS NOT NULL`) keeps the counting queries below
  fast: without it SQLite scans a full index for `linked_transaction_fk IS NULL`.

### Import and export

- **Cashew files** (backups up to schema 49, Cashew CSV files) have no links. Cashcaval reads them as
  today.
- **Cashcaval backups** keep the columns; `repairLinks` runs after a restore.
- **Cashcaval's CSV export** adds `id`, `linked to id` and `link type` at the end. Cashcaval's CSV import
  restores each link to the row of the same file whose `id` it names, or to the composite with that id, then
  runs `repairLinks`. A
  Cashcaval export read back into Cashcaval keeps its links. Cashcaval's own CSV does not need to stay readable by
  Cashew.
- **Export to Cashew** (a separate action under Import & Export) writes a file Cashew can read and drops
  the columns. Each linked row becomes a plain transaction with its own date, sign and category,
  which is what Cashew would have had. A line naming the target ("Refund for Running shoes, Mar 28")
  is appended to its note, cut to 2,000 characters, so the link stays readable. In Cashew a refund then
  counts as income on its own date, and a discount line of a receipt as income; the export popup says
  so. Deposits and transfers to the pending account need nothing: they are ordinary rows.

### Sync

The columns travel with the transaction row. `SharedSync.run` calls `repairLinks` after the merge
(next to `repairComposites`) and uploads when it changed something. Example: device A deletes the
purchase while device B links a refund to it; after the merge the refund's target is missing, and the
repair clears the link on both devices.

## Calculations

### Where each view counts a row

| View | Linked row: date | Linked row: side | Unlinked receipt item or Deposits row: side |
|---|---|---|---|
| Account balance, net worth, account list | own | own sign | own sign |
| Transactions page and Home lists, header, day and month totals | own | own sign | own sign |
| Calendar day totals | own | own sign | own sign |
| Budgets, category limits, past budgets | target's | target's | category's |
| Summary totals, category breakdown, pie, History periods | target's | target's | category's |
| Budget and Summary category transaction lists | target's | target's | category's |

A linked row's category is its own, copied from the target when linked. With `linkedCountWithOriginal`
off, linked rows use their own date and side everywhere, as in Cashew; receipt items keep counting on
their category's side, and so do rows in the Deposits category. Every other row, transfers included,
counts on its own date and side, and transfers stay out of budgets and the Summary. A row that is linked to a side of a
transfer counts on its own date and side everywhere.

### Two expressions

The budget and Summary queries use two helpers of `database/tables.dart` in place of `tbl.dateCreated` and
`tbl.income`:

- `countsOnDate(tbl)`: the date of the transaction a row is linked to, or the row's own date. A row that is linked to a
  side of a transfer has its own (`countsWithMain`).
- `countsAsIncome(tbl, {attributeLinked, itemsOnCategorySide})`: the side a row counts on. With
  `attributeLinked`, a linked row counts on the side opposite its own sign: as less spending, or as less income
  when it was given back. With `itemsOnCategorySide`, an unlinked item of a composite counts on the side of its
  category, so a discount or a voucher line lowers spending in its category, and so does an unlinked row in
  the Deposits category. Every other row, transfers included, counts on its own side.

They reach the queries through two flags on the shared helpers, `attributeLinked` and
`itemsOnCategorySide`. With `attributeLinked`, `onlyShowBasedOnTimeRange` and
`onlyShowIfFollowCustomPeriodCycle` take a linked row when its target is in the range (an `IN`
subquery on the targets, which the partial index serves), and the rate conversion uses the target's
day. `onlyShowBasedOnIncome`, `onlyShowIfFollowsSearchFilters` and the `includeIncome` part of
`onlyShowIfFollowsFilters` test `countsAsIncome(tbl, ...)` instead of `tbl.income`.

`watchTotalOfBudget`, `watchTotalSpentInEachCategoryInTimeRangeFromCategories` and the budget history
totals take `attributeLinked` from `linkedCountWithOriginal` and always count items on their
category's side. The Summary's totals (`watchTotalWithCountOfWallet` on the all-accounts page, and its
history) pass both flags. Balance and list queries, the Transactions header and the day totals pass
neither. No amount is
changed: a refund of +40.00 adds +40.00 to an expense total of −120.00, which gives −80.00, and a
discount item of +3.00 adds +3.00 to its category's expense total.

### Worked examples

Card account in the primary currency. A monthly budget "Clothes" of 100.00 on Clothing and a monthly
budget "Food" of 400.00 on Groceries, neither with "include income".

**1. A refund in the next month.** March 28: "Running shoes" −120.00, Clothing. April 3: +40.00,
linked as Refund, category copied (Clothing).

| | Setting on | Setting off (Cashew) |
|---|---|---|
| Summary March, Clothing | 80.00 | 120.00 |
| Summary April, Clothing | 0.00 | 0.00 spent; +40.00 under income |
| Summary April, income total | unchanged | +40.00 |
| Budget "Clothes", March | 80.00 of 100.00 | 120.00 of 100.00 (over) |
| Budget "Clothes", April | 0.00 | 0.00 (income ignored) |
| Card balance after April 3 | −80.00 | −80.00 |
| Transactions page, April header | income +40.00 | income +40.00 |

**2. A discount on the same receipt.** March 10, receipt "Supermarket": groceries items −45.60, and
"Loyalty discount" +3.00 in Groceries, an income item with no link. The card is charged −42.60.

| | Cashcaval, either setting | Cashew |
|---|---|---|
| Summary March, Groceries | 42.60 | 45.60 |
| Summary March, income total | unchanged | +3.00 |
| Budget "Food", March | 42.60 of 400.00 | 45.60 of 400.00, more than the receipt cost |
| Card balance change | −42.60 | −42.60 |

**3. Deposits.** Category "Deposits", subcategories "Bottles" and "Cups".

- February 26, receipt A: "Water 6×" −15.00 Groceries and "Deposit" −3.00 Deposits › Bottles.
- March 2, receipt B: "Juice 4×" −8.00 Groceries and "Deposit" −2.00 Deposits › Bottles.
- March 10: four bottles from A and two from B go into the machine; its 3.00 voucher pays part of
  receipt C: groceries items −45.60 and "Deposit refund" +3.00, an income item in Deposits › Bottles.
  The card is charged −42.60.
- March 14, "Arena concert": "Cup deposit" −10.00 for two cups, Deposits › Cups. Later that evening
  +5.00 comes back on the card for one cup, an income in Deposits › Cups. The other cup is lost.

| | Either setting |
|---|---|
| Summary February, Groceries | 15.00 |
| Summary February, Deposits | 3.00 spent |
| Summary March, Groceries | 53.60 |
| Summary March, Deposits | 4.00 spent (2.00 + 10.00 − 3.00 − 5.00); no income |
| Summary all time, Deposits | 7.00 spent: the deposit money out (Bottles 2.00, Cups 5.00) |
| Budget "Food", March | 53.60 of 400.00 |
| Card balance change, Feb 26 – Mar 14 | −18.00 − 10.00 − 42.60 − 10.00 + 5.00 = −75.60 |

Cashew shows March Deposits as 12.00 spent and +8.00 income; the 7.00 out is the same. Which bottles
came back is not recorded, and the lost cup's 5.00 stays in the 7.00.

**4. A reimbursement and friends' shares.**

- Employer. March 5: "Train ticket" −240.00 Travel, for a work trip. March 20: "Travel expenses"
  +240.00 from the employer, linked to the ticket as Reimbursement. On: Travel March 0.00, income
  unchanged. Off: Travel March 240.00, income +240.00.
- Friends. March 14: "Dinner" −150.00 on the card, a receipt with two items: "My share" −50.00
  Restaurants, and "Alex and Sam" −100.00, a transfer item to the account "Pending reimbursements"
  (composite plan). March 16: Alex sends 50.00 to the current account, recorded as a transfer from
  Pending reimbursements to Current. No links.

| Friends' dinner | Either setting |
|---|---|
| Summary March, Restaurants | 50.00 |
| Summary March, income total | unchanged (transfers do not count) |
| Pending reimbursements, after March 16 | +50.00 (Sam still owes it) |
| Card and current account change | −150.00 and +50.00 |

**5. Another currency** (with [historical exchange rates](historical-exchange-rates.md)). Primary
currency RON, a EUR card. March 28: −100.00 EUR at 4.9500 = −495.00 RON. April 3: refund +100.00 EUR,
on that day 5.0000. On: the refund counts on March 28 and converts at that day's rate, +495.00 RON, so
March nets 0.00. Off: March −495.00, April income +500.00. The historical rates plan looks up the rate
of `countsOnDate`, not of the row's own date.

## Interfaces with other features

- **Composite transactions.** Receipt items count on their category's side (`composite_fk` and the
  category's `income` flag). Friends' shares need the composite plan's transfer items. A refund for
  several orders is split into items ("Split into Items"), each linked to its order; a composite
  refund (L8) mirrors the items of one receipt. The receipt scan's `deposit` and `deposit_refund`
  lines become items in the Deposits category (L7).
- **External accounts.** Bank refunds and cashback arrive as separate credit rows.
  When the matching engine offers to create a Cashcaval transaction for one, it calls
  `linkCandidates(draft)` and `addAsRefund(...)` and offers the best match as "Refund
  for …?". A payment from an employer or an insurer can be offered the same way as a Reimbursement.
  Settlements with friends are never links: a friend's share of a card payment matches a transfer
  item to the pending-reimbursements account, and a friend's payback (a bank transfer, a Splitwise
  settle-up) matches a transfer from that account. The matching engine's rule for settling a shared
  outing therefore proposes transfers, not Reimbursement links. A bank row for a deposit or a
  deposit refund (a festival bar's card refund of a cup deposit) maps to an ordinary transaction in
  the Deposits category.
- **Historical exchange rates** convert a linked row at the rate of the date it counts on.

## Code and tests

Code paths are relative to `budget/lib/` and tests to `budget/`.

| Part | Code | Tests |
|---|---|---|
| L1 Schema 1003 | `database/tables.dart` | `test/migration_test.dart` |
| L2 Link logic: the checks, linking, the candidates, `addAsRefund`, `repairLinks`, `AllLinks` | `struct/transactionLinks.dart` | `test/transaction_links_test.dart` |
| L3 Totals: `countsOnDate`, `countsAsIncome` | `database/tables.dart`, `database/datedRatesSql.dart` | `test/linked_totals_test.dart` |
| L4 Picker, the types Fee and Refund with their row, list chips, CSV columns | `widgets/linkPickerSheet.dart`, `widgets/transactionLinksSection.dart`, `pages/addTransactionPage.dart`, `widgets/compositeItemSheet.dart`, `widgets/transactionEntry/transactionEntryTag.dart` | `test/linked_transactions_ui_test.dart`, `test/fee_refund_types_test.dart` |
| L5 Bulk edit, delete, category changes | `struct/bulkEdit.dart`, `struct/transactionLinks.dart` | `test/bulk_edit_test.dart`, `test/transaction_links_test.dart` |
| L6 Receipt items, "Refund for …?" | `database/tables.dart`, `widgets/compositeItemSheet.dart` | `test/linked_totals_test.dart`, `test/linked_transactions_ui_test.dart` |
| L7 Deposits category | `struct/depositsCategory.dart`, `struct/depositWords.dart` | `test/deposits_category_test.dart` |
| L8 Refund of several items of one receipt | `struct/compositeTransactions.dart`, `struct/transactionLinks.dart`, `widgets/linkPickerSheet.dart` | `test/refund_items_test.dart` |

Every delete path (one row, a selection, a category, an account) ends with `clearDanglingLinks()`, so a
refund whose purchase is gone stays as plain income.

## Risks

- **Closed periods change.** With `linkedCountWithOriginal` on, linking an April refund changes March's
  totals and a past budget's result. That is the intent, but it can surprise. The refund's "counts in
  March" line and the budget's "− 40.00 back" line make it visible.
- **Lists and totals disagree on purpose.** The Transactions page shows April income +40.00 while the
  Summary for April shows no income, and a receipt's discount line is income in the header but less
  spending in the Summary. The table above is the rule; the info popup explains it.
- **Query cost.** `countsOnDate` adds a correlated subquery per row in budget and Summary queries, and
  `countsAsIncome` a category lookup for composite items. Both look up a primary key. The time-range
  condition is split into "unlinked rows by their own date" OR "linked rows by their target's date", so
  that each side can use an index.
- **Copied categories drift.** A linked row keeps the category copied at link time. The question on
  change covers the edit page and bulk edit; another device's change is not followed. The refunds
  card shows a hint when the categories differ.
- **Deposits count as spending.** A deposit adds to the month's spending. Deposit money that comes
  back lowers Deposits spending in its month, so a month with more money back than deposits shows
  negative spending in Deposits. Users who mind exclude the Deposits category from that budget.
- **Habits.** Users who lower the original expense's amount when a refund arrives need no link, and
  nothing changes for them. Users with years of unlinked refunds keep Cashew's counting for those rows
  until they link them. Friends' paybacks recorded as income keep counting as income until the user
  turns them into transfers.

## Questions and decisions

1. **Default of `linkedCountWithOriginal`.** **Decided:** on. A linked refund counts with the
   purchase, in its period and category, in budgets and the Summary.
2. **Same-receipt lines and the setting.** **Decided:** discount and voucher lines on a receipt always
   count against the receipt, whatever the setting. Only separate refunds follow the setting.
3. **The Transactions page header.** **Decided:** it keeps real dates and own signs (cash view). Only
   budgets and the Summary move refunds.
4. **Link kinds.** **Decided:** Refund, Cashback and Reimbursement. Same-receipt discounts are receipt
   items, not links, and there is no Other.
5. **The Deposits category.** **Decided:** a deposit is an ordinary expense in a Deposits category,
   which Cashcaval creates by default with subcategories Bottles, Cups and Rentals; a deposit refund is
   an ordinary income in the same category.
6. **Pools.** **Decided:** does not apply; deposits are ordinary expenses in one category.
7. **Open deposits in net worth.** **Decided:** does not apply; deposits are ordinary expenses, so net
   worth counts them as money spent.
8. **Write-off date.** **Decided:** does not apply; a deposit that never comes back stays an ordinary
   expense on its own date.
9. **Reimbursements versus loans.** **Decided:** loans are for longer-term debts, created explicitly.
   A balance between friends is kept with transfers to and from a pending-reimbursements account, not
   with links. Reimbursement is for paybacks from third parties that keep no balance with the user,
   such as an employer or an insurer.
10. **One refund for several purchases.** **Decided:** a refund names one purchase. To cover two
    orders, the refund is split into items and each item is linked to its order.
11. **Refunds of an income.** **Decided:** allowed. A receipt can come to an income because of a return on it, and what
    was bought with it can still be refunded, by its item or as a whole. A refund therefore keeps its link when its
    receipt becomes an income.
12. **Fee and Refund are types, not a row "Linked To".** **Decided:** a user sees at once what a transaction is, and only
    the bank transaction is called "linked". A tap on a type opens nothing, so nothing is lost by trying it.
13. **An itemized transaction as a fee or a refund.** **Decided:** only its items can be one, because they can be for
    different transactions. Lent and Borrowed are missing there too.

## Out of scope

- One refund row linked to several purchases (needs a link table); such a refund is split into items.
- Automatic linking without the user's confirmation; the matching engine only suggests.
- Loans and credit/debt as linked rows or targets, and transfers as linked rows; balances between friends as links.
- Changing the meaning of `paired_transaction_fk`.
- Tracking deposits one by one: which deposit a refund pays back, how much of each is still out, or
  how many containers are out. The Deposits category's totals are the only deposit figures.
