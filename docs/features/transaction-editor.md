# One editor for plain and itemized transactions

Status: built.

Mockups: [mockups/transaction-editor.html](mockups/transaction-editor.html), screens TE-01 to TE-12. They follow
screenshots of the pages on `main` at schema 1017. A page changes only where a caption or this document says so.
Screens TE-13 to TE-20 in [mockups/paid-from-accounts.html](mockups/paid-from-accounts.html) are from the app.
The feature builds on [composite-transactions.md](composite-transactions.md) (items, Keep Total) and changes
none of its rules about what an item is, what counts, or how rows are stored.

Paths are relative to `budget/lib/` unless they start with `docs/` or `test/`. Names and amounts in this file are
invented.

## 1. Goal and user stories

A transaction with items is a transaction with one thing more: its amount is divided. The add and edit page gets a box
for the items, and everything else on the page stays where it is. Itemized transactions have no page of their own.

1. A user adds a supermarket bill of 84.20 and taps "Split into Items" on the page that is open. They take out the dish
   soap and the shampoo, and save once. Or they scan the receipt from the note, and the items fill in on the same page.
2. A user adds a phone bill with a plan and a TV package that comes every month. Items and repetition are set on the
   same page, before anything is saved.
3. A user opens last week's bill. Date, account, budget, title, note and tags are where they are on every other
   transaction.
4. A user puts a restaurant bill with items in the budget "Ski trip" with one tap, for all items.
5. A user splits a transaction by mistake, or finds the items not worth keeping. They make it plain again, and nothing
   they typed is lost.

### Without the feature

There are two pages. `pages/addTransactionPage.dart` edits plain transactions, and a page of their own edits itemized
ones. "Split into Items" exists only for a saved transaction. It saves the page, closes it and opens the
other one, so the edits are saved even when the user then leaves the split. A new itemized transaction can start only
from a receipt scan.

**Fields.** "Page" is the itemized page, "sheet" the sheet of one item.

| | Plain page | Itemized page |
|---|---|---|
| Order | Amount, date, type, account, budget, goal, loan, title, note, tags, people | Amount, title, date, type, account, items, tags, people, note |
| Expense or Income | Tabs above the amount | No control. The sign follows the items, and a total typed before the first item is an expense |
| Category | The transaction's | The whole one's as a label, and each item's |
| Type and repetition | Yes, with Lent and Borrowed | Yes, without Lent and Borrowed. The button that explains the types is missing |
| Account | Chips with search, "Add" and a long press to edit | Plain chips |
| Budget ("Added to" a budget) | Yes | **Nowhere.** An item keeps the one it got from a split, and nothing shows it |
| Goal | On the page | Only in each sheet |
| Excluded budgets | More Options | Only in each sheet |
| Long-term loan, payer of a shared budget | Yes | No |
| Currency, exchange rate, Include Amount | Yes | Yes |
| Tags, people, attachments | Yes | Yes. A tag of the page goes on every item |
| "Linked To", fees and refunds | A row and buttons under More Options | In the ⋮ menu |
| Quantity, unit price, transfer to another account | No | In the sheet |
| Two columns on a wide screen | Yes | No |

**Actions around a save.** The itemized page lacks these:

- "Duplicate and Edit".
- The offer of a rename rule after a new title on a transaction with a bank row
  ([merchant-rename-rules.md](merchant-rename-rules.md) RR-03).
- New reminders. After a due bill moves to another day, its old reminder stays until something else sets the reminders,
  such as the next start of the app.
- The question whether refunds follow a new category, the category that a title teaches, and the flash of the saved row
  in the list.
- The banner and the locked account of a bank row (EA-26). A bank row that is split can be saved in another account.
- The rule that a due day isn't unusual. The calendar of a due bill is orange, and that of a plain due transaction isn't.

The plain page lacks the items, and "Split into Items" while adding. An itemized transaction can already repeat; that
came with [repeating-receipts-and-fees.md](repeating-receipts-and-fees.md).

## 2. The rule for the user

**What is on the page holds for the whole transaction. An item has only what is its own.**

| Field | On the page | In an item's sheet |
|---|---|---|
| Amount | The total | Its own, with quantity and unit price |
| Expense or Income | The direction of the total | Expense, Income or Transfer |
| Category, subcategory | A label for the whole, and the start of new items | **Its own.** Only this one counts |
| Title | The transaction's | A name of its own |
| Date, time, type, repetition, account, currency, rate, Include Amount | For the whole | Not there |
| Budget, goal, excluded budgets, tags, people | For all items | Its own, when they differ |
| Note, attachments | The transaction's | A note of its own |
| Fee or Refund, and what it is for | Only without items | **Its own** |
| Long-term loan, Lent, Borrowed, payer | Only without items | Not there |

So amount and category move into the items, and the page keeps both as a total and a label. Budget, goal, tags and people
stay on the page and set all items at once. Nothing else moves.

## 3. Screens

### 3.1 Where "Split into Items" is (TE-01, TE-05)

The header, the fields and their order are the same with and without items.

- **While adding**, it is a button under More Options (TE-01). The ⋮ of the add page keeps its settings.
- **While editing**, it is in a new ⋮ menu (TE-05). The bin stays beside the ⋮, outside the menu.
- **A receipt scan splits too**, in both cases and without that button: the scan icon at the note, or the one of an
  attachment. The box opens with the items once the user takes over the reviewed receipt.

The ⋮ menu of the edit page also has the actions that make a new transaction, for plain and itemized ones alike:

| | Plain | With items |
|---|---|---|
| Items | Split into Items | Merge Items, Refund Items |
| Both | Add Refund, Add Fee, Duplicate and Edit | The same |

- Each entry shows when it applies: "Add Refund" and "Add Fee" for a transaction that isn't linked itself, and "Refund
  Items" while an item can get a refund. A long press on "Duplicate and Edit" gives the copy the current time.
- "Add Refund" and "Add Fee" are for the whole transaction. The sheet of an item has both for the item.
- They stand under More Options too, also while adding. Once something is linked, the card "Fees and Refunds" has both
  in their place. What they add waits for the save of the page
  ([repeating-receipts-and-fees.md §4.10](repeating-receipts-and-fees.md#410-new-fees-and-refunds-wait-for-the-save)).

"Split into Items" is missing for what can't have items: a transfer, Lent and Borrowed, a transaction of a long-term
loan, and one that `canSplit` refuses.

### 3.2 The amount step of the "+" button (TE-02)

By default the "+" button asks for title, category and amount, and then shows the page. With "Save After the Last Step"
on, "Add Transaction" on the last step saves at once, and the page never shows. The amount step therefore has a second
button beside "Add Transaction" then: "Split", the word of the swipe on a row. It ends the steps and opens the page with
the box.

It shows only on the step whose main button saves. On an earlier step the page still comes.

### 3.3 The items box (TE-03, TE-04)

The box opens **between the title and the note**. Everything above it stays, and the note, the tags and the people move
down. The page scrolls until the box is in view. Nothing is saved.

- The box has the counts, Keep Total, a row for each item with its handle, and the "Not itemized" line.
- With an amount, it starts with Keep Total on and the whole amount as "Not itemized", in the transaction's category
  (TE-03). Without an amount, Keep Total is off and the total follows the items.
- **"Not itemized" is the only place for what is left of a kept total**, before and after a save. No item changes its
  amount because another one is added or edited.
- Its two buttons read "Add" and "Scan" and stand side by side.
- An item shows a chip for a budget, a goal, a tag, a person or a link that the page doesn't show (TE-09), as it does
  for a category. What all items have shows on the page alone. The "Not itemized" line shows the same chips.
- **All items show,** however many there are. TE-08 folds a long list.

### 3.4 The rest of the page with items (TE-04)

- **Budget, goal, excluded budgets, tags and people** set all items. §5.1 has the rules.
- **The loan row**, the types Lent, Borrowed, Fee and Refund and the Transfer tab are hidden.
- **Expense and Income** show the direction of the total. A tap on the other one turns every item around: §5.2.
- **More Options** has the empty box of the bank transaction, "Add Fee" and "Add Refund", "Include Amount" and the excluded
  budgets, as for a plain transaction. While adding, "Merge Items" takes the place of "Split into Items".
- **The button at the bottom** gives the reason when the items can't be saved: "An item needs a category".
  With items, the page needs no category of its own.

### 3.5 Editing an itemized transaction (TE-06, TE-07)

- The page opens at its top, like any other transaction. How much of the box is in view depends on the rows above it.
- A tap on an item in a list opens the item's sheet over the page.
- An item that is a transfer keeps its chip and its sheet (TE-06).
- What was not itemized at the save is the "Not itemized" line again, not an item (§5.6).
- A due bill has the type chips and the repeat block under the date, and "Pay?" beside "Save Changes" (TE-07), as every
  due transaction.
- The bin deletes the whole transaction and asks first: "Delete transaction with 6 items?"
- A category that is deleted while the page is open leaves the page. The transaction then follows its items again.

### 3.6 The sheet of an item (TE-09)

[composite-transactions.md](composite-transactions.md) describes the sheet. Its row of budgets, above the goals, is the
row of the page, and it shows only when there is a budget that transactions are added to.

The coloured header has the amounts under the subcategories, as the header of the page has its amount: "5 g × lei17 =
lei85". Each of the three has a tap of its own. Below the name, an expense or income item has the types Default and Fee
or Refund, with the row of what it is for
([linked-transactions.md](linked-transactions.md#fee-and-refund-are-types-of-a-transaction)). "Choose" is
in place of "Done" until something is chosen. A fee or a refund has the amount alone, and so has a transfer.

An expense or income item needs a name. Until it has one, "Enter Name" is in place of "Done" and goes to the field. A
transfer needs none, because it is called after its account.

### 3.7 Back to a plain transaction (TE-10, TE-11)

"Merge Items" stands where "Split into Items" was: in the ⋮ menu, or under More Options while adding. While the box is
empty it reads "Undo Split" and closes the box at once. With items it opens a sheet:

- The category of the merged transaction, which starts as the page's. A tap changes it.
- "List Items in the Note", on. It adds a line for each item to the note: "Dish soap · Household · lei6.90". An item's
  own note follows its line. An item without a name has only its category and amount.
- What can't stay, one line each and only when it applies: "The transfer to Pending reimbursements (−lei135) stays a
  separate transfer", "Items have different budgets. None is kept."

"Merge Items" then closes the box, and the page is the one of a plain transaction. **Nothing is saved until the user
saves the page.** Until then, "Split into Items" brings the same items back, and leaving the page discards the merge.

### 3.8 From a bank row (TE-12)

"Split…" on a bank row opens the same page as "Add as New", with the banner of the bank row, the locked account and the
box. The bank's amount is the total, and Keep Total is on. "Add as New" has "Split into Items" too, so a user who starts
with the one can go on with the other.

### 3.9 On a wide screen

The left column has the header, the title, the box and the note. The right column stays as it is.

### 3.10 A purchase that several accounts paid (TE-13 to TE-20)

[composite-transactions.md](composite-transactions.md#a-purchase-that-several-accounts-paid-screens-1821) has
what it means, what is stored and how lists show it.

**Choosing the accounts.** The Select Account sheet has "Select Multiple" above the search field (TE-13). A tap turns the
same sheet into Select Accounts, with a box for each account (TE-14). The account that was selected stays ticked and says
"Pays the rest". It is the main account.

- The sheet opens from the arrow before the account chips, which then always shows: on the number pad of the amount and in
  the row of accounts on the page.
- All ticked accounts are coloured in both rows of chips (TE-15). While several are ticked, a tap on a chip ticks or unticks
  it. With one left, the chips switch the account again.
- Unticking the main account makes the next ticked one the main account. The price stays, also in its currency, and also when the
  bank has the part of the account that goes. An account in another currency pays at the rate of its part.
- It is offered for an expense that can have items: not for an income, a transfer, Lent and Borrowed, a loan, or a fee or
  a refund that waits for its main transaction's save. The page that adds a bank row has one account. Another one can be
  ticked once the transaction is saved.
- The pads of budgets, goals, category limits and transfers have the sheet without it.

**The amounts.** The user types the price, as for every purchase. After the pad, the page has a card under the chips: a row
for each account, with the part of the price that it paid at the end (TE-16). The main account has what the others leave.
Every other account starts with "Enter Amount".

- **The price stays** while the parts change, and the main account pays the difference (TE-17). Typing another price changes
  what the main account pays too.
- **An amount from the bank stays as well.** When the main account's part is the charge of a bank row, a part of another
  account makes the price higher instead.
- **An account without an amount** can't be saved: "Enter Amount" is in place of the save button, and goes to that account.
  Unticking the account takes the row away.
- **More than the price**: the main account's amount turns amber, and the button says "The accounts pay more than the total".
- **An account in the same currency** has one amount, and a tap opens the number pad for it.
- **An account in another currency** (TE-19) opens the two sides of the transfer, with only the amounts and the rate to
  change (`openTransferAmounts`): the 20 euro that left it, the 100 lei that they paid, and "× 5". The side that wasn't
  typed gets the rate of the day. In the card, the 100 lei stand at the end like the amounts of the others, and the 20 euro
  in small text under the account's name (TE-20).
- **An account that paid another amount** than its part, such as 42 for 40, has both like an account in another currency
  ([Two sides with different amounts](composite-transactions.md#two-sides-with-different-amounts)).
- **A price in another currency** than the main account's: the rate line of the page is about the main account's part, and
  its sheet says so, "Card · €60" ([Rates](composite-transactions.md#a-purchase-that-several-accounts-paid-screens-1821)).
- With "Save After the Last Step", the last step leads to the page while several accounts are ticked.

**Items** (TE-18). The box of the items doesn't show for this alone, because nothing is itemized. "Split into Items" opens it
as for every transaction. It holds what was bought, so "Not itemized" starts at the price, 340, and the count and Keep Total
leave out who paid. A transfer item goes only *to* an account here, such as a friend's share. Money *from* an account is what
that account paid, so it has one place for its amounts and its rate, the card. In an income, a transfer item goes both ways.

**One account again.** Unticking all but one leaves a plain transaction with the price. Merging the items leaves the card as
it is. A tap on Income turns everything around (§5.2): the parts become transfers to those accounts, and show in the box.

**Fees and refunds** count with the price ([Fees and refunds](composite-transactions.md#a-purchase-that-several-accounts-paid-screens-1821)).

## 4. Entry points

| Where | What opens |
|---|---|
| "+", app links, home screen widgets, quick actions, pinned transactions, the pages of a budget, goal, account or day | The add page. "Split into Items" is under More Options |
| "Scan Receipt" beside "+", a receipt shared from another app | The add page, with a scan. The box opens when the review returns items |
| "Scan Receipt" beside the calendar on the sheet "Enter Title", which "+" opens as a step | The add page with what the steps have so far, and the scan over it. The other steps are left out |
| Scan icon at the note, or on an attachment | The scan, over the page. It saves nothing, and the review fills the box |
| Swipe on a row, "Split into Items" in the selection menu | The edit page, with the box open |
| A tap on an itemized transaction or an item: lists, Scheduled, activity log, reminders, links, bank rows | The edit page, with the item's sheet when an item was tapped |
| The other side of a transfer item | The edit page, with the item's sheet. For a purchase that several accounts paid (§3.10), the page alone |
| "Split…" and the shared bill on a bank row | The add page with the banner (§3.8) |
| "Refund Several Items", "Refund Items" | The add page, with one linked item each |
| Paying a due bill, with another amount too | The popup and the sheet of RT-05, without the page |

Everything that opens a stored transaction goes through `openStoredTransaction` or `openCompositeEditor`, and everything
that splits one through `openSplitEditor`. All three are in `pages/openTransaction.dart`.

**Itemized transactions from before the one page**, repeating ones included, open on it as they are. Nothing is converted.

## 5. Rules

### 5.1 Budgets, goals, tags and people for all items

One rule holds for all of them: **the page sets every item, and an item's sheet sets that item alone.**

- Each item has a budget and a goal of its own, which its sheet changes for that item alone.
- Choosing a budget on the page gives it to every expense and income item, and "No Budget" takes it off all of them,
  also off items that had another one.
- The row on the page shows the budget that all of them have. When they differ, no chip is selected, and each item shows
  its own (TE-09).
- Of excluded budgets an item can have several, so the page sets them one by one. Ticking one on the page gives it to
  every item, and unticking takes it off every item. The others of an item stay.
- Tags and people follow the notes ([tags-and-people.md](tags-and-people.md) §4.1). The words of the page's note count for
  every item, and the words of an item's note for that item. The sheet of an item shows the page's tags first, and they
  can't be taken off there.
- A new item starts with what the page shows.
- Transfer items have tags and people, but no budget and no goal.
- What a fee or a refund is for is on the items alone. A new item takes it from what is not itemized, because its amount
  comes from there, and a user can make it an ordinary item with the type Default. After a fee in an ordinary receipt, a
  new item is an ordinary one.

| Items before | Row shows | The user does | Items after |
|---|---|---|---|
| Milk: none, Skis: none | No Budget | Taps "Ski trip" | Both in Ski trip |
| Both in Ski trip | Ski trip | Takes Milk out in its sheet | Skis in Ski trip. The row shows no selection |
| Milk: none, Skis: Ski trip | Nothing selected | Adds an item | The new one has no budget |
| Milk: none, Skis: Ski trip | Nothing selected | Taps "No Budget" | Both without a budget |
| Milk: Home, Skis: Ski trip | Nothing selected | Taps "Ski trip" | Both in Ski trip |
| Milk: #weekly, Skis: #weekly and #gift | #weekly | Ticks #work | Milk: #weekly, #work. Skis: #weekly, #gift, #work |
| Milk: #weekly, Skis: #weekly and #gift | #weekly | Ticks #gift, then unticks it | Both: #weekly |

### 5.2 Expense and Income

- The tab follows the total. An item that turns the total around turns the tab.
- A tap on the other tab turns every item around, transfers too. A discount on a bill becomes a charge on the refund. A
  second tap gives the first state back.
- With a refund linked to the transaction or to an item, the tap is refused: "Remove the refunds first".

| | Bread | Discount | Total |
|---|---|---|---|
| Bill | −10.00 | +2.00 | −8.00 |
| After a tap on Income | +10.00 | −2.00 | +8.00 |

### 5.3 Splitting

- The box starts from what the page shows, saved or not. A saved transaction becomes what is not itemized and
  keeps its key.
- Every new item starts with the page's category, budget, goal and excluded budgets, and has the tags and people of the
  page's note. The totals of a budget and a goal don't change by a split.
- The items of a fee or a refund are fees or refunds for the same transaction.
- With one item left and nothing "Not itemized", saving gives a plain transaction in that item's category. It keeps the
  page's title, and the item's name goes to the note.

### 5.4 Merging

The merged transaction is the page with one amount:

- **Amount**: the total. A saved transfer item stays a transfer of its own, so its amount comes off the total. One that
  was never saved has moved no money, and its amount goes back into the transaction.
- **Category**: the one picked in the sheet.
- **Title, date, type, repetition, account, currency and note**: the page's. Tags and people of all items stay: the note
  gets the words that it lacks.
- **Budget and goal**: the one that all items share. When they differ, none.
- **Links**: refunds and fees of the items belong to the transaction. When all items are fees or refunds for the same
  transaction, the merged one has that type. Otherwise it is an ordinary one, and the sheet says so.
- **The list in the note** stops where the note is full, at 2,000 characters, less the room for the tags and people of the
  items. The sheet then says how many items don't fit.

| Bill | Items | Merged |
|---|---|---|
| FreshMart −84.20, saved | Milk −6.40, Dish soap −6.90, not itemized −70.90 | −84.20 |
| Bistro Verde −180.00, saved | My share −45.00, transfer −135.00 | −45.00, and the transfer of 135.00 |
| Bistro Verde −180.00, not saved yet | My share −45.00, transfer −135.00 | −180.00 |

### 5.5 Saving

- The page saves a transaction with items with `saveComposite`, and a plain one with `createOrUpdateTransaction`. Each
  save is one database transaction. A save after a merge runs `mergeComposite` and writes the page's fields
  in the same one.
- The fees and refunds that the page holds are written in the same database transaction, after the transaction itself.
- What follows a save is the same for both: the reminders, the rename rule, the questions about linked transactions, the
  snackbar, the attachments and the record of a bank row.
- The title teaches its category when the user chose one on the page. A category that only follows the items teaches
  nothing.

### 5.6 What is not itemized

- Every amount is a row, so a save stores what is not itemized as an item without a name. Lists leave it out.
- **It always has the category of the whole transaction**, and the line only names it. Another category for a part of the
  amount makes that part an item.
- With a kept total, opening the transaction finds that item by what it lacks: the first expense or income item without a
  name and a quantity, in the category of the whole, becomes the "Not itemized" line. Its budget, goal, tags, people, key
  and link stay with the line. As every new item has a name, no other item is taken for it. A linked one stays an item
  when others are linked to something else, or in another way.
- **The line has a link of its own.** What is left of a refund that is split stays a refund, also beside an ordinary item
  or a fee. The transaction is a refund as a whole only while all items and the line are one, for the same transaction.
- The line holds what is missing to the total, so only an amount that goes the way of the total becomes the line. A
  discount without a name in a purchase stays an item, because the other items come to more than the total without it. An
  item of 0 stays one too, so that its note shows.
- Older transactions can have more items without a name, or one in another category than the whole. Those stay items
  called after their category, with their amounts, and they can be saved as they are. Editing one asks for its name.
- The shared bill of a bank row starts with the transfer of the other half. The user's own half is what is not itemized.

## 6. Data model

**The database doesn't change.** There is no schema version, no migration and no new setting. Everything that the page
shows for an item has a column on the item's row, the budget (`shared_reference_budget_pk`) and the goal included.
`composite_transactions` stays as it is, and so do sync, backups, CSV and Export to Cashew.

A device with a version of the app that has the two pages reads what the one page saves, and the other way round.

## 7. How the code is divided

`addTransactionPage.dart` comes from Cashew and has more than 6,500 lines. The items live in files of their own, so that
it has as few edits as possible.

- `struct/transactionItems.dart`: `TransactionItems`, the items that a page edits. It holds the `CompositeDraft` that
  `saveComposite` takes, with the items, Keep Total and what is not itemized. The sheet of an item, the receipt scan
  and the check before a save read the same draft. It has the rules of §5, and what the items come to as one transaction
  (`merged`). It needs no widgets, so its tests are quick.
- `widgets/transactionItems/`: `itemsBox.dart` with the box, `itemRows.dart` with an item's row and the "Not itemized"
  line, and `itemActions.dart`, which opens the sheets and takes over their results. `pageItems.dart` has the mixin
  `PageItems` with what the page does with its items, `itemsSection.dart` reads what the box names, and
  `transactionMenu.dart` is the ⋮ menu. `pagePayers.dart` has the mixin `PagePayers` for several accounts, and
  `paidFromCard.dart` the card with what each of them paid. `mergeItemsSheet.dart` is the sheet of §3.7, and `deleteItemized.dart` asks
  before the bin deletes a transaction with its items.
- `widgets/compositeItemSheet.dart` is the sheet of an item.
- `pages/openTransaction.dart` has the functions that open a stored transaction or split it.

**One owner for each value.** The page owns what holds for the whole transaction, in its own fields. The items
own the rest. `pageToItems` copies the page's fields to the draft on every build, so a sheet and the save find them
there. While there are items, the page's amount and direction are copies of what the items come to, updated only in
`showItems`. The header, the rate line, the link picker, the snackbars and the bottom buttons read the same fields as for
a plain transaction, so they need no second version.

An itemized transaction already has the shape of a plain one: `wholeComposite` returns it as one `Transaction`, with its
total, category, date, schedule and rate. The page opens on that row, and its `initState` fills the fields as for any
other. Only budget and goal come from the items.

What `addTransactionPage.dart` has for the items:

| Place | What it does |
|---|---|
| Constructor | `startWithItems` opens the page with the box, with the items of a draft, or with a scan |
| `setSelectedAmount`, `setSelectedIncome`, budget, goal and excluded budgets | Pass the value to the items |
| `transactionTextInput`, which both layouts use | Shows the box, between the title and the note |
| Loan row, type chips, Transfer tab | Hidden or shorter with items |
| `writeInOneStep` | Writes the items, the merged transaction or the plain one |
| `hasUnsavedChanges`, the bin, `duplicateAndEdit`, the bottom button | One branch each |

## 8. Code and parts

| Part | Content | Code |
|---|---|---|
| TE1 | The box, its rows and the item rules in files of their own | `struct/transactionItems.dart`, `itemsBox.dart`, `itemRows.dart` and `itemActions.dart` in `widgets/transactionItems/` |
| TE2 | The box on the add and edit page: More Options, the ⋮ menu, the amount step, scanning, budgets, goals, tags and people for all items, saving, and "Undo Split" (§3.1 to §3.4, §3.6 and §3.9) | `pages/addTransactionPage.dart`, `pageItems.dart`, `itemsSection.dart` and `transactionMenu.dart` in `widgets/transactionItems/` |
| TE3 | Every itemized transaction on that page: §3.5, "Merge Items" (§3.7), bank rows (§3.8), "Refund Items", reminders, "Duplicate and Edit" for items, and the "Not itemized" line of a saved transaction (§5.6) | `pages/openTransaction.dart`, `pages/external/reviewActions.dart`, `mergeItemsSheet.dart` and `deleteItemized.dart` in `widgets/transactionItems/` |
| TE4 | Several accounts that pay (§3.10) | `pagePayers.dart` and `paidFromCard.dart` in `widgets/transactionItems/`, `widgets/transferAmounts.dart`, `widgets/accountPicker.dart`, `widgets/selectAmount.dart` |

## 9. Tests

- `test/paid_from_accounts_test.dart`, `test/paid_from_accounts_page_test.dart`, `test/paid_from_accounts_list_test.dart`
  and `test/paid_from_accounts_bank_test.dart`: several accounts that pay, their amounts on the page, their lines in lists,
  and their bank rows.
- `test/transaction_items_test.dart`: the total, what is not itemized, new items, the tables of §5, merging, and the note
  that is full.
- `test/transaction_items_box_test.dart`: the box alone, on 360 dp at text scale 1.0 and 1.5, and dragging an item.
- `test/transaction_items_page_test.dart`: adding with items, a repeating one, a budget and a tag for all items, the order
  of the fields with and without items, scanning on the page, and leaving without saving.
- `test/itemized_page_test.dart`: a saved transaction with items, merging and undoing it, paying, copying, deleting and
  refunding.
- `test/composite_editor_test.dart`: the sheet of an item, the category of the whole, and deleting part of a transaction.
- The tests of the entry points in §4: `composite_list_test.dart`, `receipt_scan_flow_test.dart`,
  `bank_row_receipt_scan_test.dart`, `repeating_bills_ui_test.dart` and `linked_composites_test.dart`.
- `test/helpers/itemized_page.dart` opens the page on a draft and reads the items that it shows.

## 10. Risks

- **The page everyone uses.** A mistake with the items can break adding a plain transaction. Without items, no branch of
  the page changes what it does, and the tests of the plain page prove it.
- **Two copies of the total.** The page's amount follows the items. A place that sets one without the other shows a
  wrong total. Only the callback of the items writes the page's copy while there are items.
- **Changes of a transaction that is open.** A category or a tag can be deleted while the page is open. The page takes it
  off the transaction and its items, and leaving doesn't ask about it.
- **The loans design** adds a card and a row to the same page. It leaves items alone, because a loan has none.

## 11. Decisions

1. **The box stands between the title and the note.** The title says what the transaction is, the box what is in it, and
   the scan icon of the note is right under it.
2. **"Split into Items" is in the ⋮ menu while editing and under More Options while adding.** Most transactions are
   plain, so the header stays as it is. The bin stays outside the menu.
3. **"Add Refund", "Add Fee" and "Duplicate and Edit" are in the ⋮ menu**, for plain and itemized transactions alike.
   A refund can be for a whole itemized transaction, so both kinds have the same menu.
4. **The amount step has "Split"** (TE-02). Without it, the usual way of adding saves before the page shows.
5. **Budget, goal, tags and people on the page count for all items**, and each item can have its own (§5.1). The links to
   the tags of a transaction with items stay on its items, where every filter and total reads them.
6. **"List Items in the Note" starts switched on.** Without the list, names and categories of the items are gone after
   the save.
7. **The other tab of Expense and Income turns every item around** (§5.2).
8. **"Not itemized" alone stands for what is left of a kept total** (§5.6). A "rest" item beside it was the same money
   under a second name, and it changed the amount of an item that a user had added without a name.
9. **An item needs a name.** The item without one is then always what is not itemized, and the database needs no mark
   for it.
10. **The box shows all items,** as an expanded transaction does in the list. TE-08 shows five of a long list and a
    button for the others.
11. **Who paid stands with the accounts, not among the items** (§3.10). It answers another question than the items, and a
    purchase paid from two accounts needs no items at all.

## 12. Out of scope

- Items in app links.
- Lent, Borrowed and long-term loans with items.
- Pinning a whole itemized transaction as a template for new ones.
- Changing what a swipe on a row does.
- A currency for each item.
