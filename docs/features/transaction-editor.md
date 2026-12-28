# One editor for plain and itemized transactions

Status: agreed with the maintainer. TE1 and TE2 (§8) are built: the add and edit page has the box of the items. A saved
itemized transaction still opens on a page of its own. TE3, which removes that page, is a design.

Mockups: [mockups/transaction-editor.html](mockups/transaction-editor.html), screens TE-01 to TE-12. They follow
screenshots of the pages on `main` at schema 1017. A page changes only where a caption or this document says so.
The feature builds on [composite-transactions.md](composite-transactions.md) (items, Keep Total) and changes
none of its rules about what an item is, what counts, or how rows are stored.

Paths are relative to `budget/lib/` unless they start with `docs/` or `test/`. Names and amounts in this file are
invented.

## 1. Goal and user stories

A transaction with items is a transaction with one thing more: its amount is divided. The add and edit page gets a box
for the items, and everything else on the page stays where it is. The page of its own that itemized transactions have
goes away.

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

There are two pages. `pages/addTransactionPage.dart` edits plain transactions, and `pages/compositeTransactionPage.dart`
edits itemized ones. "Split into Items" exists only for a saved transaction. It saves the page, closes it and opens the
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
| Linked To | For the whole | Its own |
| Long-term loan, Lent, Borrowed, payer | Only without items | Not there |

So amount and category move into the items, and the page keeps both as a total and a label. Budget, goal, tags and people
stay on the page and set all items at once. Nothing else moves.

## 3. Screens

### 3.1 Where "Split into Items" is (TE-01, TE-05)

The header, the fields and their order stay as they are today.

- **While adding**, it is a button under More Options (TE-01). The ⋮ of the add page keeps its settings.
- **While editing**, it is in a new ⋮ menu (TE-05). The bin stays beside the ⋮, outside the menu.
- **A receipt scan splits too**, in both cases and without that button: the scan icon at the note, or the one of an
  attachment. The box opens with the items once the user takes over the reviewed receipt.

The ⋮ menu of the edit page also takes the actions that make a new transaction, for plain and itemized ones alike. They
leave More Options:

| | Plain | With items |
|---|---|---|
| Items | Split into Items | Merge Items, Refund Items |
| Both | Add Refund, Add Fee, Duplicate and Edit | The same |

- Each entry shows when it applies, as today: "Add Refund" for an expense that isn't linked itself, and "Refund Items"
  while an item can get a refund. A long press on "Duplicate and Edit" still gives the copy the current time.
- "Add Refund" and "Add Fee" are for the whole transaction. The sheet of an item has both for the item.
- The cards of linked transactions keep their own "Add Refund" and "Add Fee".

"Split into Items" is missing for what can't have items: a transfer, Lent and Borrowed, a transaction of a long-term
loan, and one that `canSplit` refuses.

### 3.2 The amount step of the "+" button (TE-02)

By default the "+" button asks for title, category and amount, and "Add Transaction" on the last step saves at once. The
page never shows. The amount step therefore gets a second button beside "Add Transaction": "Split", the word of the swipe
on a row. It ends the steps and opens the page with the box.

It shows only on the step whose main button saves. On an earlier step the page still comes.

### 3.3 The items box (TE-03, TE-04)

The box opens **between the title and the note**. Everything above it stays, and the note, the tags and the people move
down. The page scrolls until the box is in view. Nothing is saved.

- The box is the Items card of today: the counts, Keep Total, a row for each item with its handle, and the "Not
  itemized" line.
- With an amount, it starts with Keep Total on and the whole amount as "Not itemized", in the transaction's category
  (TE-03). Without an amount, Keep Total is off and the total follows the items.
- **"Not itemized" is the only place for what is left of a kept total**, before and after a save. No item changes its
  amount because another one is added or edited.
- Its two buttons read "Add" and "Scan" and stand side by side.
- An item shows a chip for a budget, a goal, a tag or a person that the page doesn't show (TE-09), as it does for a
  category. What all items have shows on the page alone. The "Not itemized" line shows the same chips.
- **A long list folds.** With more than six items, the box shows five and "Show 13 More" (TE-08). It unfolds with a tap,
  and by itself when an item is added.

### 3.4 The rest of the page with items (TE-04)

- **Budget, goal, excluded budgets, tags and people** set all items. §5.1 has the rules.
- **The loan row**, the chips Lent and Borrowed and the Transfer tab are hidden.
- **Expense and Income** show the direction of the total. A tap on the other one turns every item around: §5.2.
- **More Options** has "Linked To", "Include Amount" and the excluded budgets, as for a plain transaction. While adding,
  "Merge Items" takes the place of "Split into Items".
- **The button at the bottom** gives the reason when the items can't be saved, as today: "An item needs a category".
  With items, the page needs no category of its own.

### 3.5 Editing an itemized transaction (TE-06, TE-07)

- The page opens at its top, like any other transaction. How much of the box is in view depends on the rows above it.
- A tap on an item in a list opens the item's sheet over the page, as today.
- An item that is a transfer keeps its chip and its sheet (TE-06).
- What was not itemized at the save is the "Not itemized" line again, not an item (§5.6).
- A due bill has the type chips and the repeat block under the date, and "Pay?" beside "Save Changes" (TE-07), as every
  due transaction.
- The bin deletes the whole transaction and asks as today: "Delete transaction with 6 items?"

### 3.6 The sheet of an item (TE-09)

The sheet of today, with the row of budgets above the goals. It is the row of the page, and it shows only when there is
a budget that transactions are added to.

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

## 4. Entry points

| Where | Today | With one page |
|---|---|---|
| "+", app links, home screen widgets, quick actions, pinned transactions, the pages of a budget, goal, account or day | Add page | The same. "Split into Items" is under More Options |
| "Scan Receipt" beside "+", a receipt shared from another app | Itemized page, with a scan | The add page, with a scan. The box opens when the review returns items |
| Scan icon at the note, or on an attachment | Closes the page, saves it first when editing, and opens the itemized one | Stays on the page and saves nothing. The review fills the box |
| Swipe on a row, "Split into Items" in the selection menu | Itemized page | The edit page, with the box open |
| A tap on an itemized transaction or an item: lists, Scheduled, activity log, reminders, links, bank rows | Itemized page | The edit page, with the item's sheet when an item was tapped |
| The other side of a transfer item | Itemized page, with the item's sheet | The edit page, with the item's sheet |
| "Split…" and the shared bill on a bank row | Itemized page, without a banner | The add page with the banner (§3.8) |
| "Refund Several Items", "Refund Items" | Itemized page | The add page, with one linked item each |
| Paying a due bill, with another amount too | Popup and sheet (RT-05) | The same |
| Bills that repeat by themselves, sync, imports | No page | The same |

Everything that opens a stored transaction goes through `openStoredTransaction` or `openCompositeEditor`, and everything
that splits one through `openSplitEditor`. They keep their names and open the one page, so their callers don't change.

**Existing itemized transactions**, repeating ones included, open on the new page as they are. Nothing is converted.

## 5. Rules

### 5.1 Budgets, goals, tags and people for all items

One rule holds for all of them: **the page sets every item, and an item's sheet sets that item alone.**

- Each item has a budget, a goal, tags and people of its own, which its sheet changes for that item alone.
- Choosing a budget on the page gives it to every expense and income item, and "No Budget" takes it off all of them,
  also off items that had another one.
- The row on the page shows the budget that all of them have. When they differ, no chip is selected, and each item shows
  its own (TE-09).
- Of tags, people and excluded budgets an item can have several, so the page sets them one by one. Ticking a tag on the
  page gives it to every item, and unticking takes it off every item. The other tags of an item stay.
- The page shows a tag as ticked when every item has it. One that only some items have is not ticked, and those items
  show it. A tap then gives it to all.
- A tag that is read from the note of the page goes on every item, as a ticked one. One from the note of an item goes on
  that item.
- A new item starts with what the page shows.
- Transfer items have tags and people, but no budget and no goal.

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
- With a refund linked to the transaction or to an item, the tap is refused, as today: "Unlink the refunds first".

| | Bread | Discount | Total |
|---|---|---|---|
| Bill | −10.00 | +2.00 | −8.00 |
| After a tap on Income | +10.00 | −2.00 | +8.00 |

### 5.3 Splitting

- The box starts from what the page shows, saved or not. A saved transaction becomes what is not itemized and
  keeps its key, as today.
- Every new item starts with the page's category, budget, goal, excluded budgets, tags and people. The totals of a
  budget and a goal don't change by a split.
- With one item left and nothing "Not itemized", saving gives a plain transaction in that item's category. It keeps the
  page's title, and the item's name goes to the note. Today the item's name replaces the title.

### 5.4 Merging

The merged transaction is the page with one amount:

- **Amount**: the total. A saved transfer item stays a transfer of its own, so its amount comes off the total. One that
  was never saved has moved no money, and its amount goes back into the transaction.
- **Category**: the one picked in the sheet.
- **Title, date, type, repetition, account, currency and note**: the page's. Tags and people of all items stay.
- **Budget and goal**: the one that all items share. When they differ, none.
- **Links**: refunds and fees of the items belong to the transaction, as today. A link that the items share stays. When
  items are linked to different purchases, no link stays, and the sheet says so.
- **The list in the note** stops where the note is full, at 500 characters. The sheet then says how many items don't fit.

| Bill | Items | Merged |
|---|---|---|
| FreshMart −84.20, saved | Milk −6.40, Dish soap −6.90, not itemized −70.90 | −84.20 |
| Bistro Verde −180.00, saved | My share −45.00, transfer −135.00 | −45.00, and the transfer of 135.00 |
| Bistro Verde −180.00, not saved yet | My share −45.00, transfer −135.00 | −180.00 |

### 5.5 Saving

- The page saves a transaction with items with `saveComposite`, and a plain one with `createOrUpdateTransaction`, as
  today. Each save is one database transaction. A save after a merge runs `mergeComposite` and writes the page's fields
  in the same one.
- What follows a save is the same for both: the reminders, the rename rule, the questions about linked transactions, the
  snackbar, the attachments and the record of a bank row.
- The title teaches its category when the user chose one on the page. A category that only follows the items teaches
  nothing.

### 5.6 What is not itemized

- Every amount is a row, so a save stores what is not itemized as an item without a name, in the category of the line. In
  lists it is an ordinary item called after its category.
- With a kept total, opening the transaction finds that item by what it lacks: the first expense or income item without a
  name, a quantity and a link becomes the "Not itemized" line. Its category, budget, goal, tags, people and key stay with
  the line. As every new item has a name, no other item is taken for it.
- Older transactions can have more items without a name. Those stay items called after their category, and they can be
  saved as they are. Editing one asks for its name.
- The shared bill of a bank row starts with the transfer of the other half. The user's own half is what is not itemized.

## 6. Data model

**The database doesn't change.** There is no schema version, no migration and no new setting. Everything that the page
shows for an item has a column on the item's row, the budget (`shared_reference_budget_pk`) and the goal included.
`composite_transactions` stays as it is, and so do sync, backups, CSV and Export to Cashew.

A device that still has the two pages reads what the one page saves, and the other way round.

## 7. How the code is divided

`addTransactionPage.dart` comes from Cashew and has 6,500 lines. It gets as few edits as possible, and the items live in
files of their own.

- `struct/transactionItems.dart` (TE1): `TransactionItems`, the items that a page edits. It holds the `CompositeDraft` that
  `saveComposite` takes, with the items, Keep Total and what is not itemized. The sheet of an item, the receipt scan
  and the check before a save read the same draft. It has the rules of §5, and TE3 adds the items of an undone merge. It
  needs no widgets, so its tests are quick.
- `widgets/transactionItems/`: `itemsBox.dart` with the box, `itemRows.dart` with an item's row and the "Not itemized"
  line, and `itemActions.dart`, which opens the sheets and takes over their results (TE1). `pageItems.dart` has the mixin
  `PageItems` with what the page does with its items, `itemsSection.dart` reads what the box names, and
  `transactionMenu.dart` is the ⋮ menu (TE2). The sheet of §3.7 comes with TE3.
- `widgets/compositeItemSheet.dart` stays, with the row of budgets.
- `pages/compositeTransactionPage.dart` goes. The functions that open a transaction move to
  `pages/openTransaction.dart`.

**One owner for each value.** The page owns what holds for the whole transaction, in the fields it has today. The items
own the rest. `pageToItems` copies the page's fields to the draft on every build, so a sheet and the save find them
there. While there are items, the page's amount and direction are copies of what the items come to, updated only in
`showItems`. The header, the rate line, the link picker, the snackbars and the bottom buttons read the same fields as for
a plain transaction, so they need no second version.

An itemized transaction already has the shape of a plain one: `wholeComposite` returns it as one `Transaction`, with its
total, category, date, schedule and rate. The page opens on that row, and its `initState` fills the fields as for any
other. Only budget, goal, tags and people come from the items.

What changes in `addTransactionPage.dart`:

| Place | Change |
|---|---|
| Constructor | One parameter, `startWithItems` |
| `setSelectedAmount`, `setSelectedIncome`, budget, goal and excluded budgets | One line each, which passes the value to the items |
| `transactionTextInput`, which both layouts use | The box, between the title and the note |
| App bar | The ⋮ menu beside the bin. Its entries are built in a file of their own |
| More Options | "Duplicate and Edit", "Add Fee" and "Add Refund" go. "Split into Items" shows while adding |
| Loan row, type chips, Transfer tab | Hidden or shorter with items |
| `writeInOneStep` | One branch where the row is written |
| `hasUnsavedChanges`, the bin, `duplicateAndEdit`, the bottom button | One branch each |
| `splitIntoItems`, `scanReceipt`, `refundSeveralItems` | Go, or get shorter |

The changes in this file add about as many lines as they remove.

## 8. Parts

Each part is one pull request and leaves `main` ready to release.

| Part | Content | What a user sees |
|---|---|---|
| TE1 | The box, its rows and the item rules move out of `compositeTransactionPage.dart` into the files of §7. The itemized page uses them | Nothing |
| TE2 | The box on the add and edit page: More Options, the ⋮ menu with the actions that move there, the amount step, scanning, budgets, goals, tags and people for all items, saving, and "Undo Split" (§3.1 to §3.4, §3.6 and §3.9). "Add as New" on a bank row has the box too. Swipe and selection menu open the page | Adding with items works. A saved itemized transaction still opens on the itemized page |
| TE3 | Every itemized transaction opens on the page: §3.5, "Merge Items" (§3.7), bank rows (§3.8), "Refund Items", reminders, "Duplicate and Edit" for items, and the "Not itemized" line of a saved transaction (§5.6). The itemized page is removed. The sections about it in [composite-transactions.md](composite-transactions.md), [repeating-receipts-and-fees.md](repeating-receipts-and-fees.md), [linked-transactions.md](linked-transactions.md) and [tags-and-people.md](tags-and-people.md) change | One page everywhere |

TE2 can be released alone, but a bill then looks different after its first save. TE2 and TE3 should be in the same
release.

## 9. Tests

- `test/transaction_items_test.dart`: the total, the rest, new items, shared tags and links (TE1). TE2 and TE3 add the
  tables of §5, splitting and merging back without a save, merging twice, and the note that is full.
- `test/transaction_items_box_test.dart`: the box alone, on 360 dp at text scale 1.0 and 1.5, and dragging an item (TE1).
- `test/transaction_items_page_test.dart`: adding with items, a repeating one, a budget and a tag for all items, the order of the
  fields with and without items, scanning on the page, and leaving without saving. Text scale 1.0 and 1.5 on 360 dp.
- `test/composite_editor_test.dart` moves to the new page. What it checks today still has to hold.
- The tests of the entry points in §4 open the new page: `composite_list_test.dart`, `receipt_scan_flow_test.dart`,
  `bank_row_receipt_scan_test.dart`, `repeating_bills_ui_test.dart` and `linked_composites_test.dart`.

## 10. Risks

- **The page everyone uses.** A mistake in TE2 can break adding a plain transaction. Without items, the page takes the
  same path as today in every branch, and the existing tests of the page stay unchanged as proof.
- **Two copies of the total.** The page's amount follows the items. A place that sets one without the other shows a
  wrong total. Only the callback of the items writes the page's copy while there are items.
- **Changes of a transaction that is open.** The itemized page reacts to a category or a tag that is deleted while it is
  open. The box has to do the same.
- **The loans design** adds a card and a row to the same page. It leaves items alone, because a loan has none.

## 11. Decisions

1. **The box stands between the title and the note.** The title says what the transaction is, the box what is in it, and
   the scan icon of the note is right under it.
2. **"Split into Items" is in the ⋮ menu while editing and under More Options while adding.** Most transactions are
   plain, so the header stays as it is. The bin stays outside the menu.
3. **"Add Refund", "Add Fee" and "Duplicate and Edit" are in the ⋮ menu**, for plain and itemized transactions alike.
   A refund can be for a whole itemized transaction, so both kinds have the same menu.
4. **The amount step has "Split"** (TE-02). Without it, the usual way of adding saves before the page shows.
5. **Budget, goal, tags and people on the page change all items**, and each item can change its own (§5.1). One rule for
   all of them is easier to learn than two. The tags of a transaction with items stay on its items, where every filter
   and total reads them.
6. **"List Items in the Note" starts switched on.** Without the list, names and categories of the items are gone after
   the save.
7. **The other tab of Expense and Income turns every item around** (§5.2).
8. **"Not itemized" alone stands for what is left of a kept total** (§5.6). A "rest" item beside it was the same money
   under a second name, and it changed the amount of an item that a user had added without a name.
9. **An item needs a name.** The item without one is then always what is not itemized, and the database needs no mark
   for it.
10. **A long list folds** from seven items on (TE-08). Otherwise the note and the tags of a scanned receipt are a few
    screens down.

## 12. Out of scope

- Items in app links.
- Lent, Borrowed and long-term loans with items.
- Pinning a whole itemized transaction as a template for new ones.
- Changing what a swipe on a row does.
- A currency for each item.
