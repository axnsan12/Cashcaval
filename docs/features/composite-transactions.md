# Composite transactions

Status: built. Mockups: [mockups/composite-transactions.html](mockups/composite-transactions.html), screens
1–17, and [mockups/paid-from-accounts.html](mockups/paid-from-accounts.html), screens 18–21.

Paths are relative to `budget/lib/` unless they start with `docs/` or `test/`. Names and amounts in this
file are invented.

## Goal

One purchase can hold things of several kinds. A supermarket receipt has food, cleaning products and a
shampoo; a pharmacy bill has medicine and cosmetics; a payslip has the gross pay, the tax and the
pension contribution; a dinner paid by card has the payer's share and the friends' share. In Cashew the
user picks one category for the whole amount, or enters several transactions by hand and loses the fact
that they were one payment.

A composite transaction is one payment split into items. Each item has its own name and amount, and is
an expense or an income in its own category, or a transfer to or from another Cashcaval account. The payment
keeps one date, one account and one total, and it shows as one entry in lists. Totals, budgets and the
Summary count each expense and income item in its own category; a transfer item moves money to the
other account and counts in neither.

### User stories

1. A user pays 84.20 at the supermarket and enters it as one transaction with items in Groceries,
   Household and Personal care. The user's Food budget counts only the groceries.
2. A user already entered "Supermarket −84.20" in Groceries last week. The user opens it, or swipes its
   row in the list, and taps "Split into Items", then takes out the dish soap and the paper towels into
   Household. The rest stays in Groceries. The total stays 84.20.
3. A user takes a photo of the receipt and asks Gemini to read it. Cashcaval suggests a category for each
   line and keeps printed quantities ("2 × 3.20") as numbers, so the item is just "Milk". The user
   checks the lines before they are saved, and can keep one item per line or one item per category.
4. In the Transactions list the receipt is one row with its total. The user expands it to see the
   items.
5. In the Summary, Groceries shows the grocery items of all receipts. Opening Groceries lists those
   items under their receipt's name.
6. A user changes their mind and merges the items back into one plain transaction.
7. The receipt has a 3.00 deposit on six bottles, and a 1.50 deposit refund voucher paid part of the
   bill. Both are ordinary items in the user's Deposits category: the deposit is an expense in
   Deposits › Bottles, the voucher an income there.
8. A user pays 180.00 by card for dinner for four. The user's share, 45.00, is an expense in
   Restaurants. The friends' 135.00 is a transfer item to the user's "Pending reimbursements" account
   (some people call theirs Splitwise). Restaurants shows 45.00, and that account shows what the
   friends owe the user. When a friend pays the user back, the user records a transfer from Pending
   reimbursements into their current account.

### What the app does without composites

- Cashew has no split transactions. One transaction has one category and one subcategory.
- Attachments: a photo or file goes to the user's storage and its link is appended to the note
  ([storage.md](storage.md) §8).
- A transfer is two Balance Correction rows (category "0") in two accounts, with opposite signs. One
  leg names the other in `paired_transaction_fk` (`struct/balanceTransfer.dart`, `saveBalanceTransfer`).
  Only that link makes a pair, and a row is in one pair at most
  ([storage-format.md §2.6](../storage-format.md#26-the-two-sides-of-a-transfer)). Editing or deleting one leg
  offers to update or delete the other (`updateCloselyRelatedBalanceTransfer`,
  `checkToDeleteCloselyRelatedBalanceCorrectionTransaction`). Summary category totals and budgets
  leave category "0" out by default; account balances count it.

Cashcaval's receipt scan produces a composite transaction instead of a single one. The bill splitter's
scan button is out of scope here.

## The model in one paragraph

**Each item is an ordinary row in `transactions`.** A new Cashcaval table, `composite_transactions`,
holds the payment's header: name, note, and optionally the total it must add up to and a category of
its own. Each item row
points to its header through a new nullable column `composite_fk`. The items of one composite share
the account, date, paid state and exchange rate; everything else (name, amount, income flag,
category, subcategory, note, tags, goal, budget exclusions, quantity and unit price) is per item. There
is no row that holds the total: the total is the sum of the items. The header's category sets how the
payment looks and what new items start with; nothing counts it. A **transfer item** is a Balance
Correction row inside the composite, paired through `paired_transaction_fk` with a *paired leg* in the
other account, exactly as Cashcaval stores the two legs of a transfer.

Why this shape:

- **Totals need no change.** Every budget, category breakdown, category limit, Summary chart, account
  balance and search query reads `transactions` and filters by `category_fk`. With items as rows,
  they count each item in its category as they are. The query layer has about 50 such queries
  (`database/tables.dart`); none of them has to learn about composites.
- **Transfer items need no new rule either.** A transfer item and its paired leg are the two legs of an
  ordinary transfer, one of which also carries `composite_fk`. Summary and budgets leave them out and
  account balances count them, as they do for any transfer.
- **Export to Cashew is a small transform.** Items are already Cashew transaction rows with the right
  categories and amounts, and transfer items are already Cashew transfer legs. The export renames the
  items and drops the Cashcaval table and columns; Cashew's totals and breakdowns then match Cashcaval's.
- **Grouping in lists already exists.** Transfers are two rows grouped under a header
  (`struct/transferPairs.dart`, `TransferPairHeader`). Composites reuse that machinery.

Alternatives considered:

- *A parent row with the total plus an items table.* Every category query would then need to read
  items instead of the parent, which touches the whole query layer and every filter helper. Export to
  Cashew would have to turn items back into rows.
- *Parent and items both in `transactions`, with the parent excluded from totals.* Every total would
  need a filter for the parent row, or the parent would need an amount of 0 and special display
  everywhere.

The cost of the chosen shape: the shared fields are stored on every item and must be kept equal, and a
transfer item's paired leg must follow its item (see [Invariants](#invariants)). Counts of
"transactions" count items.

## UX

### Words

- "Split into Items" turns a plain transaction into a composite. "Merge Items" turns it back.
- An *item* is one line. The *total* is the sum of the items.
- An item's *kind* is Expense, Income or Transfer. A *transfer item* moves money to or from another
  Cashcaval account; its *paired leg* is the row in that account.
- *Quantity* and *unit price*: "2 × 3.20" on a receipt line, stored as numbers on the item.
- *Rest*: the item that takes up the difference when the total is kept fixed. It is the first expense
  or income item in the composite's category without a name and without a quantity. The page shows it as the
  "Not itemized" line and not as an item ([transaction-editor.md](transaction-editor.md) §5.6), and lists leave it out.
  - With Keep Total on, the app makes and changes it on its own, and nobody deletes it. It is there
    whenever the other items don't make up the total, and goes when they do (`notItemizedIndex`).
  - With Keep Total off there is none: an item without a name is an ordinary item then.
  - The app takes it out on its own only while it holds nothing that a user adds. With a note it stays, at an
    amount of 0. A payment or a change from a list also keeps one with a goal or a budget that the other items
    don't have.
- The list row of a composite is its *header*; the items are *item rows* under it.
- The *receipt's category* is the category of the composite as a whole, next to the ones of its items.

### The category of the whole receipt

A composite has a category of its own, with an optional subcategory. It is a label: **no total, budget,
category page, chart or filter reads it.** Those count the items, each in its own category, so an
amount can never count twice.

**Where it comes from.** Until a category is chosen, the composite *follows its items*: it shows the
category that holds most of their value. The rule (`largestCategory`):

- The expense and income items of one main category add up with their signs, so a discount lowers its
  category. Transfer items don't take part.
- Categories compare in the direction of the total. On a bill, a category that only gives money back,
  such as returned bottles, never wins; on a refund receipt, the category that gives the most back does.
- A tie goes to the category that comes first in the receipt.
- The subcategory comes along only when all the items of the category share it.

| Receipt | Sums | Category |
|---|---|---|
| Cheese −10, Towels −18, Bread −4 | Groceries −14, Household −18 | Household |
| Bread −5, Soap −5 | Groceries −5, Household −5 | Groceries, the first |
| Food −20, Soap −15, Food discount +8 | Groceries −12, Household −15 | Household |
| Food −30, Soap −25, Bottles returned +40 | Groceries −30, Household −25, Deposits +40 | Groceries |
| Refund: Bread +5, Soap +12 | Groceries +5, Household +12 | Household |

A category is chosen, and then stays whatever happens to the items, when:

- the user picks one in the editor's header or in Review Receipt;
- a transaction is split: the composite gets its category and subcategory;
- a receipt is scanned: the composite gets the category that holds most of the value of the scanned
  items, by the same rule. When the scan goes to an entry that has a chosen category, the part of its
  total that no item covers counts in that category. A scan replaces a category chosen before it, and
  the user can change it after.

**What it does.**

- The header row in lists shows its icon, and an item row carries a category chip when its category
  differs from it.
- The editor's header takes its icon and colour.
- A new item starts in it, subcategory included, and so does an item that stops being a transfer.
- What is not itemized always has it, and can have no other one. After a scan of an entry with a chosen
  category, the money that the scan leaves out follows the category that the receipt gives.
- Merge Items starts from it.

Choosing another category changes none of the items. An item always has a category of its own, which it
got when it was made. A bulk change of category that covers every expense and income item of a composite
moves the composite's chosen category with them. So does moving refunds after their purchases, for a
refund receipt whose items all move. The rest alone moves it as well, chosen or not, because the rest
always has the composite's category.

**Search and filters** look at the items' categories only. A category filter decides which amounts a list
and its total hold, and a receipt filed under Travel whose items are all food has nothing to add to
Travel.

**Editing categories.** Deleting a category takes it off the composites that chose it, and they follow
their items again; deleting a subcategory leaves them its main category. Merging a category, or turning
it into a subcategory or back, moves the composites as it moves transactions. A category that only a
composite has holds no transaction, so deleting it asks no second question. An editor that is open
meanwhile follows the items again too.

### UI quality bar

The mockups show layout and behaviour; the built screens follow the UI quality bar in
[README.md](README.md#ui-quality-bar), using Cashcaval's own widgets and theme rather than copying the
mockups pixel by pixel. For composites in particular:

- Item rows hang from one continuous connector line that starts under the header's icon and ends
  in a rounded elbow at the last item; no gaps between rows.
- Item amounts sit in the same right-aligned column as the header's amount (the chevron keeps its own
  column).
- The line of category names starts with their dots, level with the start of the name and the chips above
  it. Dots, icons, chips and chevrons are centred on the text line they belong to.
- An item without chips has its name in the middle of the row, which is as high as the others.
- Chips and buttons never shrink or clip: a row that does not fit wraps or scrolls. An item row in a list
  keeps its chips on one line instead, and a "+N" chip counts the ones that don't fit
  ([tags-and-people.md](tags-and-people.md) §4.6).
- Outlined and dashed boxes (the Not itemized line, warnings) keep at least 8 dp inside and 6 dp
  outside.
- Category tags use one style everywhere; amber is reserved for warnings and weak guesses.
- Main and destructive actions are buttons, rows or menu items. A minor, ancillary action (such as
  "See prompt", or editing a transfer's converted amount) may be a blue text link at the end of the
  text it belongs to; never a lone text link floating under the buttons.
- Each screen is checked on a phone at 360 dp width and at text scale 1.3.

### Lists: Home, Transactions, account pages, budget pages, search (screens 1, 2, 14, 16, 17)

`TransactionEntries` renders a composite as one entry:

- **Header row.** The icon of the receipt's category, or a receipt icon when it has none, as with only
  transfer items. The composite's name. Under it, the account chip and an "N items" chip, then the category line: up to
  three category dots, then the item categories, largest first, then "+N"
  ("Groceries, Household, +1"). What is not itemized is in neither the count nor the rows, but its category is in that
  line. Transfer items add their count to it ("Restaurants, 1 transfer"),
  with the Balance Correction category's dot. The line is missing when it would only repeat the icon: without transfer
  items, and with every item in the receipt's category. The total at the right,
  coloured by its sign, with the time above it as on other rows. A chevron at the far right expands or
  collapses the items.
- **Collapsed** (default, screen 1): only the header.
- **Expanded** (screen 2): the header, then one item row per item in receipt order, drawn as nested rows
  (the `.tx.child` connector in the mockups). An expense or income item row shows the category icon,
  the item name (or the category name when the name is empty), a category chip when its category
  differs from the receipt's, and the amount. The list layout with a second chip line shows the item's
  tags and people there ([tags-and-people.md](tags-and-people.md) §4.6). An income item shows green with the
  up arrow.
- **Transfer item rows** (screen 14) show the Balance Correction icon, the item name (or "To <account>"
  when unnamed), a chip "→ Pending reimbursements" ("← Savings" for money coming in), and the amount.
- **The paired leg** is a plain row in its own account: the Balance Correction icon, a title, chips and the amount.
  The first chip is its own account, and the second one the account at the other end: "→ Card" for money that went there,
  "← Card" for money that came from it. A side of an ordinary transfer that stands alone in a list has the same two. A leg
  of an item without a name has the composite's name as its title. A leg of an item with a name has that name, and the
  chip "🧾 Bistro" behind the two. The title is worked out from the composite (`purchaseNamesOfLegs`), so the row
  keeps no copy of it. Bank rows, the balance check and messages use the same one. In a list that
  shows both accounts it sits directly under its composite's group; it is not a nested row, because it
  moves another account's balance and is not part of the composite's total. A tap on it opens the
  composite with the transfer item's sheet open, so the item and its leg are edited in one place.
  [A purchase that several accounts paid](#a-purchase-that-several-accounts-paid-screens-1821) shows its legs in the
  header instead.
- A list layout setting chooses the default: "Receipt items: Collapsed / Expanded"
  (`compositeItemsExpanded`, default false), in the List Layout sheet. A chevron tap overrides it
  for that composite until the list is rebuilt.
- **Taps.** The header opens the edit page of the composite. An item row opens that page with the
  item's sheet open.
- **Long-press.** On the header, it selects every item of the composite that the list shows. On an
  item row, it selects that item. On a plain row it selects the row, as today; with exactly one
  splittable transaction selected, the selection bar's ⋮ menu offers "Split into Items" (screen 17).
- **Swipe** (screen 16). Swiping a plain row towards its start edge (right to left in left-to-right
  languages) reveals a "Split" action at the row's end. A tap on the action, or a swipe past half the
  row's width, opens the edit page with the box of the items (screen 6). Only rows that `canSplit` accepts move. The swipe
  starts only on a mostly horizontal drag, so vertical scrolling, the back gesture from the screen edge
  and swipe-to-select after a long-press keep working.
- **Day totals** do not change: they already sum the rows, and a transfer item and its leg count as the
  two legs of a transfer do.
- **Filtered lists** (category page, a budget's category, search): items of one composite still group
  under a header when at least two of them are in the list. Such a header reads "2 of 7 items" and
  shows the sum of the listed items, with the full total in the meta line ("receipt −84.20"). A single
  listed item shows as a plain row with a receipt chip "🧾 Supermarket" in its meta line. When that item is the rest, it
  has the composite's name as its title, and the chip has the full total. An account
  filter never splits a composite, because its items share the account; it shows a paired leg only in
  the leg's own account.
- **Sorts**. In a flat list sorted by amount or title, the composite stays together at the
  position of the item that sorts first, as transfers do.

**Search.** The title search also matches the composite's name, so "supermarket" finds every item
of those receipts, with the other sides of their transfer items, and the list groups them. An amount search ("84.2")
also matches composites whose total falls in the range, not only single items. Searching "soap" finds the item and shows it with
its receipt chip.

### A purchase that several accounts paid (screens 18–21)

A user pays 340 at Garden Depot: 300 with the card and 40 in cash. The number that they type is the price, 340. The card
is the *main account*, which has the composite. Cash *pays a part*.

**What is stored** is a composite with a transfer item from each other account. The database has no form of its own for it.

| Row | Account | Category | Amount |
|---|---|---|---|
| Rest | Card | Home | −340 |
| Transfer item from Cash | Card | Balance Correction | +40 |
| Its paired leg | Cash | Balance Correction | −40 |

- The composite's `total` is −300, what the card paid. **The price is the total without the money that came from other
  accounts** (`purchasePrice`): −300 − 40 = −340. It is worked out, and no column holds it.
- The items hold what was bought, and come to the price. They are all in the main account, so its spending counts the
  whole price, and the other accounts have a transfer. The totals of all accounts together are right.
- Any number of accounts can pay, each with one transfer item.
- A composite is such a purchase when it has a transfer item that brings money in, and still takes money from its own
  account, or none. An income has no price that others paid: a transfer into it is an item. So is one that brings in more
  than was bought. A transfer *to* an account, such as a friend's share, is an item too: it is a part of what was paid,
  not of who paid.

**Bank rows.** The bank of the card has 300, and never the price. A bank row of the main account matches the composite's
total, and one of another account matches its paired leg, by the name of the purchase. Use Bank Amount on the latter
leaves the price and the part as they are, also when several bank rows add up to what the account paid. The page has a bank box
for each account that paid (EA-30 of [external-accounts.md](external-accounts.md)), the main account first. The balance check of
each account counts what that account paid. When the main account's part is the charge of a bank row, it stays: another
account that pays a part makes the price higher.

A part stays with its purchase. The review never combines it with other payments, and offers it only to an account that
has no part in the purchase. When the bank of an account takes a fee together with its part, the row links to the part by
the sum of both (`entryNet.dart`), as for a payment from one account.

**Fees and refunds** belong to the purchase, whoever paid it, so they count with the price: "Paid 340.00 · back 40.00 · net
300.00". "Add Refund" and "Add Fee" on the row of another account add one for the purchase, in that account, and a refund
starts with what the account paid. When the main account paid nothing, both start in the account that paid most. In code, `mainTransaction` has the price, and `storedTransaction` has what the main
account paid, for bank rows and for paying the purchase.

**When a part goes, or its account** (`struct/purchaseParts.dart`), the price goes down by it, and every other account
keeps its balance. No path leaves half a transfer:

- **Deleting the row of another account** asks which one it is: "Garden Depot: the price goes from 340.00 to 300.00, or Card
  pays 340.00", with Lower the Price and Keep the Price. "Delete from Cashcaval Too" on its bank row lowers the price, and the
  sheet says so.
- The amount that is not itemized gets smaller by the part. When the items come to more than what is paid then, the item
  for the part becomes a deduction with the name of the account, "Cash +140.00", so the main account still pays what it did.
- **Undo** from the activity log makes it a part again, also when the purchase had no other part and became a plain
  transaction (`restorePart`). The bank rows of both accounts follow. The log has one row for it, with the name of the purchase.
- **Deleting an account** takes its part off the price in the same way. When the main account goes, each of the others keeps
  its part as an ordinary payment in the category of the purchase.
- **Merging two accounts that both paid** makes one part of the two. When one of them is the main account, it pays that
  part too, and no part is left. The bank rows of a part that goes follow its amount.
- **Unticking the main account** on the page leaves the price, and the next account pays the rest. An account in another currency
  pays at the rate of its part. The price stays in its currency.
- **A purchase that is broken already**, by a version that deleted one row alone, is put right at the start, after a sync
  and after an import (`mendPurchases`).

**Rates.** There are two kinds, and they never mix:

- **The purchase's rate** is there when the price is in another currency than the main account, such as 100 euro paid by a
  card in lei. It has the choices of [transaction-currency.md](transaction-currency.md#32-the-add-and-edit-page-tc-03-to-tc-05):
  Rate of the day, My rate and Amount charged. The amount charged is what the *main account* paid for its part, and the
  sheet names both, "Card · €60". When another account takes over a part before the bank has booked anything, the rate stays,
  and what the main account pays becomes an estimate again.
- **A transfer's own rate** is there between the currency of the purchase and that of a paying account or of a transfer
  item's account. Both amounts are stored as they are, so the rate only follows from them. The rate of the day gives the
  second amount until the user types it, or a rate.

An account in the currency of the main one starts at the purchase's rate in a purchase abroad. Once it is saved, what every
other account paid is its own: another charge of the main account changes only what the main account paid, and what was bought is
worth the sum of what all of them paid. So 68 euro cost 337 lei when the card was charged 297 for 60 and Cash paid 40 for 8.
Another day changes all of them while they are at the rate of the day.
An account in the currency of the purchase pays exactly its part. A bank row that differs from what left a paying account is
suggested for it. Use Bank Amount then changes that amount, and the transfer's rate with it, but not the part of the price.

**Entries from 7.5.0.** A user who typed 340 there and added 40 from Cash has a total of −340 and a rest of −380. That
entry shows a price of 380, with 340 from the card and 40 from Cash. Typing 340 as the amount puts it right: the
card then pays 300. Nothing changes it without the user, because the app can't tell it from a purchase of 380.

[transaction-editor.md §3.10](transaction-editor.md#310-a-purchase-that-several-accounts-paid-te-13-to-te-22) has the page.

#### In lists

**A list with all of the accounts** (screen 18) shows the purchase like a grouped transfer: the icon of its category, its
name, the time and the price. Below them is a line for each account that paid something, with its chip and the amount in its
currency, the main account first.

- **With items** (screen 21), "2 items" stands under the name, and the line of categories when they differ. The arrow shows the items below
  the accounts, and their connector goes on to the icon. The accounts have their lines, so no account chip stands under
  the name.
- **The count and the rows have only what was bought.** Neither who paid nor what is not itemized is among them, so a
  purchase without items has no count and no arrow. Without a title, it is called after its category, like a plain
  transaction.

**A list with some of the accounts** shows what these paid:

| The list has | It shows |
|---|---|
| The main account alone (screen 19) | The purchase with what the card paid, and the chips "Card" and "← Cash" |
| Another account alone (screen 20) | The paired leg: a Balance Correction with the name of the purchase, and the chips "Cash" and "→ Card" |
| The main account and some of the others | The lines of these, their sum, and a chip "← Savings" for each account that the list leaves out |
| One category | The items in it. Without items, a plain row with the price |

- **Bank links**: each account's chip has the link icon for its own bank row.
- **A tap** opens the page, on the paired leg too. **A long press** selects the whole purchase with the rows of the other
  accounts.
- The amounts of the accounts have the paler tone of transfers, so that the price stands out. Private mode hides them like
  every amount.

### Composite editor (screen 3)

A composite is edited on the add and edit page, like any other transaction. The page has a box for the items, between
the title and the note. [transaction-editor.md](transaction-editor.md) has its screens, what the page sets for all items,
and what each item has of its own. Screen 3 shows a page of its own, with another order of the fields.

What is particular to a composite:

1. The header has the colour of the receipt's category, or of the one that the items have while none is chosen. A tap on
   the icon picks the receipt's category. Under the header, the rate line of the historical exchange rates plan shows
   once for the whole composite and only where that plan shows it (an account in another currency, or a fixed rate):
   "≈ 495.00 RON · 1 EUR = 4.9500 RON on Mar 3, 2025" converts the total. Set and Use Rate of the Day write the rate to
   every item, because the rate is a shared field.
2. The title is the composite's name, for example the merchant. Merchant rename rules apply to it.
3. The date, the time, the account and the "Include Amount" switch are shared by all items.
4. The box of the items:
   - A header line: "Items", the counts under it ("7 items · 3 categories", plus "· 1 transfer" when
     there is one), and the "Keep Total" switch at the right (`total` is stored when on; see
     [Data model](#data-model)). When on, editing an item changes what is not itemized; when off, the total follows
     the items. Turning it off takes the Not itemized amount out, so the total becomes the sum of the items. Turning
     it on again before saving brings back the total and the Not itemized amount. When nothing was left to itemize, there
     is nothing to bring back, so it keeps the sum of the items.
   - One row per item: drag handle, icon, name (or category name in grey when unnamed), then a meta
     line with the category chip when it differs from the receipt's, the quantity ("2 × 3.20") when
     set, and chips for the tags and people of its own note; the amount at the right. A transfer item's meta line shows
     "→ Pending reimbursements".
   - When Keep Total is on and the items do not add up, a
     "Not itemized" line shows the difference with the composite's category. Amber when negative ("Items are
     0.50 more than the total").
   - Under the rows: "Add" and "Scan".
5. The note is the composite's, and so are the links to attachments in it.
6. The bottom button is disabled with a reason while an expense or
   income item has no category, while a transfer item has no account or names the composite's own
   account ("A transfer item can't go to the receipt's own account"), or while Keep Total is on and the
   difference is negative.

### Item sheet (screens 4, 15)

A bottom sheet over the page. Its heading takes the colour of the item's category: "Edit Item" or "Add Item" at the
start with the category's name under it, the category's icon at the end, and the chips of its subcategories below.
Under them is the amount, as in the header of the add page. A tap on the heading opens the category picker of the add
page: the grid of categories, then the subcategories. The mockup has rows of chips and boxes for the amounts in the
body of the sheet instead. A transfer item's heading reads "Transfer" and has no picker.

- Name field with title suggestions; choosing a suggestion sets its category, as on the add page.
- **Kind**: a segmented control "Expense / Income / Transfer". An income item inside an expense
  receipt (a discount or a voucher) counts against the receipt; see
  [linked-transactions.md](linked-transactions.md) for the counting rule.
- **Expense and Income** (screen 4):
  - The amounts read "5 g × lei17 = lei85", without labels, and a tap on one of the three changes it. An item without a
    quantity reads "1 × lei56.70 = lei56.70". When the three don't fit beside each other, the amount goes to a second
    line. Quantity has a unit menu (pcs, kg, g, l, ml; pcs is stored as no unit). Editing Quantity or Unit price sets
    Amount to quantity × unit price, rounded to the account's decimals. Editing Amount while a quantity is set keeps
    the quantity and sets Unit price to amount ÷ quantity. Clearing Quantity clears Unit price. Tapping Amount opens
    Enter Amount with the keypad.
  - With Keep Total on, the Not itemized amount takes up whatever the item's amount changes by. Keep Total never
    changes a quantity or a unit price.
  - Picking a category of the other kind turns an expense into an income and back. Between two
    categories of one kind the item keeps its kind, so a discount stays a discount.
  - **Type**: Default, and Fee for an expense or Refund for an income, with the row of what it is for below
    ([linked-transactions.md](linked-transactions.md#fee-and-refund-are-types-of-a-transaction)). A fee or a refund shows
    its amount alone. An item with fees or refunds of its own has no types.
  - Item note, item tags, goal and "Exclude from Budgets" (per item).
  - "Add Fee" and "Add Refund" at the end, or the card "Fees and Refunds" once the item has some.
- **Transfer** (screen 15):
  - A segmented control "To / From" and the amount. "To" (the default) means money leaves the
    composite's account: the item is negative and the leg positive.
  - Account chips: every account except the composite's own and archived ones.
  - In an expense, an item "From" an account is what that account paid. Done shows it with
    [the accounts](#a-purchase-that-several-accounts-paid-screens-1821) and not in the box.
  - The other side, as a line under the chips: "Pending reimbursements receives +135.00".
  - **An account in another currency** has its side in the heading instead, where the page of a payment in another currency
    has them: "€20" in small text under "lei100", and the rate line at the bottom, "1 EUR = 5.0000 RON on Dec 29". The day
    stands there when the rate is the one of that day. Another rate stands alone, in amber when it is more than 10 % off.
  - A tap on the rate line or on the amount opens the two sides of the transfer with their amounts and
    the rate, as on the transfer page (`openTransferAmounts`). Nothing else can be changed there. The side
    that receives follows the amount of the other one at the rate, and typing it sets the rate instead. The amount that a
    new item starts with is a suggestion, so the first amount that a user types, on either side, replaces both. The
    transfer's own rate holds until the item gets another account or the composite's account another currency.
  - In a receipt in another currency, a tap on the rate line opens Enter Amount for the leg alone, because the item's
    amount isn't what the account pays. An amount that a rate gave is a suggestion there, so the first digit replaces it, as
    in a new item.
  - Without a known rate between the two currencies the line says "No rate for EUR", and "Enter Amount" is in
    place of "Done". No save takes a rate that nobody knows.
  - The bank box of the other account at the end, with that account's name, "● Cash" (EA-30 of
    [external-accounts.md](external-accounts.md)). It links at once, and the box on the page is about the composite's own account.
  - Item note and item tags. A transfer item has no category, quantity, goal, budget exclusions or
    link: it is a Balance Correction row, which Summary and budgets leave out.
- Buttons: "Delete Item" and "Done". An expense or income item needs a name and a category. "Enter Name" or the reason
  is in place of "Done" until it has both, and "Choose" while a fee or a refund is for nothing yet. A new
  item has "Cancel" in place of "Delete Item".
- A new item starts with the amount that the total still lacks. It is a suggestion, so on the number pad
  the first digit replaces it, while an operator goes on with it ("42 + 3"). An amount that the user typed
  or saved before stays, and digits go behind it.
- Back, a swipe and a tap outside ask "Discard Changes?" once something in the sheet was changed.

### Splitting an existing transaction (screens 5, 6, 16, 17)

- A transaction is split on the add and edit page, which gets a box for the items
  ([transaction-editor.md](transaction-editor.md) §3 has its screens and rules). "Split into Items" is
  - under More Options while adding, and in the ⋮ menu while editing;
  - "Split" beside the button that saves, on the amount step of "+";
  - a swipe action on the transaction's row (screen 16);
  - in the selection bar's ⋮ menu after a long-press, when exactly one splittable transaction is selected
    (screen 17).
- `canSplit` refuses transfers (category "0"), loans and credit/debt, and transactions that are already items.
- Split saves nothing yet. The box starts with:
  - total = the transaction's amount, Keep Total on;
  - the transaction's goal, manual budget and budget exclusions for every new item, the rest included, so a split
    changes none of their totals. Each item can have others. Its note becomes the composite's, so its tags and people
    count for every item;
  - no items, and a "Not itemized" line for the full amount, in the transaction's category (screen 6).
- With one item and nothing "Not itemized", saving gives a plain transaction in the item's category. It keeps the
  title of the page, and the item's name goes to its note.
- Adding "Dish soap −6.90 Household" leaves "Not itemized −77.30 Groceries".
- On save, the original transaction row becomes the Rest item: it keeps its primary key (so tag
  links, pins, external mappings and links from refunds stay valid), its name moves to the composite,
  and its amount becomes the rest. The new items are new rows.
- Splitting a card charge for a shared dinner: add "My share −45.00 Restaurants", then a transfer item
  "Friends' share" to Pending reimbursements; with Keep Total on its amount starts at the Not itemized
  amount, −135.00, and the Not itemized line disappears.
- If the user scans a receipt from here, the receipt fills the items and the transaction's amount
  stays the locked total (see [Receipt scan](#receipt-scan-screens-7-8-12-13)).

### Merging items back

⋮ → "Merge Items" turns the items into one amount on the page, and nothing is stored before the user saves
([transaction-editor.md](transaction-editor.md) §3.7 and §5.4). At the save, the Rest item, or else the first expense or income item,
survives: it takes the sum of the expense and income items, the composite's name and note, and the
chosen category; its quantity and unit price are cleared. The other expense and income items and the
composite row are deleted with delete logs. Tags of all items are kept on the surviving row.

Transfer items do not merge into it. Each one becomes a stand-alone transfer leg: it loses
`composite_fk`, takes the composite's name when it has none, as its paired leg does, and keeps that leg. The popup says
so: "The transfer to Pending reimbursements (−135.00) stays a separate transfer." A composite of only
transfer items has no Merge Items.

### Deleting

- The bin of the page: "Delete transaction with 6 items?", with as many as the page shows. Deletes all items, the paired legs of
  transfer items, and the composite. The popup names each leg it deletes ("and +135.00 in Pending
  reimbursements").
- Delete from the list or the selection bar with only some items of a composite selected
  (`takeItemsOff`). A selected transfer item takes its paired leg with it.
  - **Keep Total on:** the total stays, as on the page, because it is what was paid. The deleted amount
    goes to the Rest, or becomes a new one in the category that the composite had before the deletion. The popup says "2 items of Supermarket: its total stays
    −84.20, and 18.30 becomes not itemized". Its extra button "Lower the Total" makes the total the sum
    of the items left, for an item that wasn't on the receipt. When a deleted discount makes that sum
    larger, the button reads "Change the Total".
  - **The Rest stays** when it is selected (`deletableItems`). When nothing else is selected, a popup says
    why: "This is the part of the total that no item covers". It goes only with the whole composite, or
    with its category.
  - **The total can't stay** when the items left come to more than it, as after deleting a discount from a
    composite without a Rest. It becomes the sum of the items left, and the popup says so: "its total
    becomes −65.00".
  - **Keep Total off:** the total follows the items.
- Deleting a paired leg, from its own account's list or the selection bar, deletes its transfer item
  too. For what an account paid of a purchase, see
  [A purchase that several accounts paid](#a-purchase-that-several-accounts-paid-screens-1821). For another one it goes after a popup that shows both rows: "This is the other side of an item of Bistro. Delete both?"
  with "Delete Both" and "Cancel". A leg is never deleted alone, so no transfer item points to nothing.
- When a deletion leaves one item, the composite dissolves: the last item takes the composite's name
  and note, keeps its own category, and loses `composite_fk` and its quantity. A last transfer item
  becomes a plain transfer leg with its pair. When a deletion leaves none, the composite row goes too.
- Restoring a deleted item from the activity log (`restoreDeletedTransaction`) makes the amounts add up as
  before the deletion. The app keeps the last 50 deleted transactions on the device for this, each deleted
  item with the key of the row that took up its amount, or with none when the total changed by it
  (`deletedAmountHolders`).
  - The item goes back into its composite, at its place, with the date, the account and the other shared
    fields that the composite has now. It takes its amount out of the Rest that took it up. When the Rest
    was edited in between and holds less, the total grows by what it lacks. When the deletion lowered the
    total, the total grows by the item.
  - When the composite is gone, the item comes back as a plain transaction. When the composite became one
    transaction that holds the item's amount, by a deletion or by Merge Items, that one gives it back.
  - A transfer item and its other side come back together, from either of the two. When the other side is
    no longer kept, the item comes back with "Other side missing".
  - The tags and people that its note names come back, as for any restored transaction, and the links of refunds don't.
  - For an item that version 7.1.0 or an earlier one deleted, the app doesn't know where the amount went.
    It takes the amount out of a Rest that is large enough, and otherwise raises the total.
- Deleting a category that items use goes through the existing delete-category flow. Its popup gains
  a line "Includes 3 items of receipts; their receipts' totals will change", so the user can move them
  to another category first.

### Receipt scan (screens 7, 8, 12, 13)

Depends on the Intelligence settings: the Gemini key in platform secure storage, never in the
settings JSON or backups ([storage-format.md §1](../storage-format.md#1-where-everything-lives)),
the model choice, and the "share category names" switch. Gemini runs only on the user's request: a scan
starts when the user taps a scan button, and nothing is sent in the background. A request that Gemini refuses
because its servers are overloaded is sent again by itself, up to five times
([ai-providers.md](ai-providers.md) §5.3). Any other failed request waits for the user. Each user brings their own Gemini key.

Entry points: "Scan" in the box of the items, a scan icon at the end of the "Add attachment" row of the add and
edit page, one in the (+) sheet (in the Transaction row's header, next to the pin), which opens the add page, and one
beside the calendar on the sheet "Enter Title". That one closes the sheet, ends the steps of a new transaction and scans
on the add page, which stays open with what was entered when the user stops the scan.

The page stays open, and nothing is saved. Once the user takes over the reviewed receipt, the box opens with its
items. A new transaction then takes the receipt's title when it has none, and the receipt's date unless the user picked
one, on the page, on the sheet "Enter Title" or in the date step. One that is saved already keeps its date and its
total. A scan replaces the items that are there once the user agrees.

A photo or a PDF that another app shares with Cashcaval opens a sheet with Scan Receipt, which opens the add page
with it ([share-target.md](share-target.md)).

A receipt that is attached already can be scanned too. On the same pages, the row of each attachment under
the note has a scan icon, "Scan as Receipt", between the ones that view and remove it
(see [Scanning an attachment](#scanning-an-attachment)).

Flow:

1. Pick one to three photos (camera, gallery or file). Long receipts can be photographed in parts. The
   camera takes one photo per scan; the gallery and the file picker take up to three. A PDF receipt is
   sent as it is. The files attached to the transaction come first in the sheet. When an earlier scan
   left photos that no receipt used, the sheet offers them next, with small pictures of them: "Use the
   Last Photo".
2. **Ask AI** sheet (screen 12): what will be sent (the photos, Cashcaval's instructions, today's
   date, and the category names when "Share category names" is on, switchable here), the model, which a
   tap on its row changes for this scan ([gemini-prompts.md](gemini-prompts.md) §3.1), and the privacy
   line "With a free-tier key, Google may use what you send to improve its products, and Google's human
   reviewers may read it." Photos are sent resized to 1600 px on the long side, with their EXIF data
   (location, device) removed. A blue "See prompt" link ends the privacy line. Buttons: "Cancel" and
   "Send". A check box "Don't ask again for receipts" turns the sheet off; Intelligence settings turn it
   back on.
   - **Prompt Preview** (screen 13) shows the exact request: the instructions text, the data parts
     (today's date and the category names), the attachments with their file names and the size they
     are sent at, and the response format. A Copy button copies the text parts. The preview renders
     the same request object that Send serializes, so it cannot differ from what is sent.
   - When the sheet is off, a scan sends as soon as the photos are picked; the review page's ⋮ →
     "Show Prompt" still shows the request that was sent.
3. "Reading receipt…" with a progress indicator and Cancel, on the same sheet. Nothing leaves the device
   except what the sheet listed, and once more when the lines don't add up
   (see [The sum check](#the-sum-check)). After 3 seconds it counts the elapsed seconds, after 15 it says that
   the model is taking longer than usual, and the request gives up after two minutes with Gemini and after
   three with OpenRouter. Cancel and Back close the connection and bring the Ask AI sheet back as it was. A
   swipe or a tap outside does nothing while the request runs, and the sheet has no close button then.
4. **Review Receipt** page (screen 7):
   - App bar: back, title, ⋮ with "Keep Discounts as Separate Lines", "Show Prompt" and "Send to the
     Developers". The last one opens the sheet that sends this scan, encrypted: the photos, the requests with
     their answers, and the items as the page shows them ([../diagnostics.md](../diagnostics.md)). The data for
     it lives only while the page is open.
   - Header card: the icon and the name of the receipt's category, which follows the lines until a tap
     picks another one; merchant (becomes the title, see [The shop's name](#the-shops-name)), date and time read from the receipt (editable;
     the transaction's own date when scanning into an existing one, or when the user picked it), the account, and the check
     line: "Items 84.20 = receipt total 84.20 ✓". The date shows its year when that isn't the current
     one, and it is orange when the day stands out.
   - Below the header card, a card can offer a saved transaction that fits the receipt
     (see [A transaction that exists already](#a-transaction-that-exists-already)).
   - A segmented control: "Every line" / "By category" (`receiptScanDetail`). "By category" folds the
     lines into one item per category, named after the category, and keeps the names of the lines in the
     item's note.
   - The lines, each with its suggested category as a chip and, when the receipt prints one, its
     quantity and unit price ("2 × 3.20"). Line names carry only the text ("MILK 1.5% 1L"). A quantity
     of one piece is stored as no quantity. Lines whose category came from a weak guess, or whose
     amount was hard to read, get an amber dot; so does a line whose printed amount differs from
     quantity × unit price by more than one cent, in which case the printed amount wins. Tap a line
     to edit it in the item sheet. A line that the user makes a transfer has the Balance Correction icon and a chip with
     the other account ("→ Friends") in place of a category, as in the items box.
   - Discount lines merge into the line above by default, with the discount shown under it
     ("Cheese 14.90, discount −2.00"). The saved item keeps the net amount, and its note keeps the
     printed amount and the discount ("14.90 RON, discount −2.00 RON"); a share of a receipt
     discount taken In the Lines gets the same note. By Category lists each line's name in the note
     with its discount in brackets. "Separate Discounts" in the ⋮ menu
     (`receiptScanMergeDiscounts`, default true) turns merging off; a separate discount line is an
     income item in the line's category.
   - **Discounts on the whole receipt.** The answer marks each discount as on its line, a share of a
     discount on the whole purchase (a loyalty bonus or voucher that some hypermarkets print as a
     share under every line), or a discount on the whole purchase printed once. A discount text that
     repeats under three or more lines counts as shares even when the answer marks them as line
     discounts, and a line discount with no line above it counts on the whole receipt. A "Receipt
     discount −7.84" card then offers "In the Lines" (`receiptScanReceiptDiscounts`, the default): each
     share comes off its line, and a discount printed once is split in proportion to the lines'
     amounts; or "One per Category": the lines keep their printed prices and the discount becomes one
     income item in each category, named after the discount. Either way the items add up to the total.
     In the Lines, a share comes off its own line exactly as a line discount does, so a real discount
     on each of three or more lines that reads as shares still lands on its own items.
   - Deposit and deposit refund lines (bottles, cups, crates) are ordinary items in the Deposits
     category: a deposit is an expense item, a deposit refund voucher used on the bill an income item,
     with the subcategory linked transactions picks (Bottles, Cups, Rentals). Without a Deposits
     category they take the category the scan suggests.
   - A receipt can list a deposit voucher as a payment under its total: total 52.30, voucher 2.50, card
     49.80. The voucher is still an income item, and the review checks the lines against what was paid,
     49.80, which also becomes the total of a new transaction, unless the user typed an amount. The
     vouchers come off the printed total when the other lines alone make it up, as read or as the user
     corrected them. The amount follows the user's changes: without the voucher line it is the printed
     total again. Any other difference shows as a mismatch, after [the sum check](#the-sum-check).
   - VAT summary lines and payment lines are left out by the prompt; they repeat amounts already
     counted.
   - Switch "Attach the photo": attaches the photos like any other file and puts
     their links in the composite's note. Each scan starts from "Attach Receipt Photos" in Gemini
     settings (`receiptScanAttachPhoto`, default on); the switch changes that scan only. It is hidden for
     a photo that is attached already: its link stays in the note, and nothing is uploaded.
   - Buttons: "Rescan" and "Use Items". Rescan opens the source sheet again, with the same photos or
     attachments offered.
5. "Use Items" returns to the add or edit page with the items filled in. Nothing is saved until the
   user saves the editor. Every item gets the goal and budgets that the transaction has, or that all the items it
   replaces share. The words of the printed lines in an item's note make no tags.
6. On that save:
   - A day that was read from the receipt and stands out needs the user's word first: "Check the Date:
     Dec 28, 2020 is far in the past. Are you sure it is correct?", with "Save" and "Change Date". A day
     that the user set, here or in the review, is saved without the question.
   - The transaction is saved before its photos are compressed and attached, so nothing that goes wrong with a
     photo can lose it. Each photo's link goes in the note at once, and the upload follows by itself, also
     later and without a connection ([storage.md](storage.md) §8). The editor closes without waiting for it.
   - A user without a storage is asked to pick one (ST-13). When they don't, the transaction stays without the
     photos, and a snackbar says so.

#### The sum check

`scanReceipt` in `struct/receiptSum.dart` compares the lines with the printed total before the review opens. A deposit
voucher counts as part of the total or as a payment under it, whichever fits better. When the lines don't add up:

1. **Repeats go.** Shops name a coupon, or the deposits, again under the total, and an answer can hold them as lines of
   their own. A discount or a deposit at the end of the lines goes when it has the amount of an earlier one of its
   kind, or of all of them together, and only when the lines add up without it. This needs no request.
2. **The model looks again, once.** The same request goes out with the first answer and a message that states both sums
   and the difference, and names a line whose amount is the difference. It asks for the whole answer again and not to
   change a line only to make the sum fit. The sheet says "The lines don't add up to the total. Checking the receipt
   again…".

The second answer counts only when it adds up. Otherwise the review shows the first one with its difference, as for a photo
of a part of a receipt. A second request that fails is no error for the user. It isn't sent when the receipt prints no
total, or when the first answer took more than 30 seconds, and it is given up after 30 seconds, so that a slow model
doesn't keep the user waiting for minutes more. It counts as one more request of the day. A busy model gets it once more
at most, or twice at OpenRouter ([ai-providers.md](ai-providers.md) §5.3).

The user's agreement for receipts covers both requests, because the second one goes to the same model with the same
photos.

#### The shop's name

A receipt prints a shop as "FRESHMART STORES SRL", and scans of one shop can differ. `receiptShopOf` in
`struct/receiptShop.dart` looks for the user's own name, in this order:

1. a merchant rename rule that applies to receipts and to the account
   ([merchant-rename-rules.md](merchant-rename-rules.md) §4.3);
2. the title of the user's transactions that differs only in capitals and diacritics, in the spelling used most;
3. the name as the scan read it.

The review shows that name, and a new transaction takes it as its title. A title that the user typed, and the title of a
transaction that exists, stay. The category of the rule is the one for lines that nothing else places, unless the
transaction has a category already.

#### The names of the lines

A line that the user renames in the review keeps its printed name in small text under the new one, to compare it with
the receipt. "Use Items" remembers the name as an item rename rule
([merchant-rename-rules.md](merchant-rename-rules.md) §4.10), and the next scan shows it for the same printed name. The
scan itself doesn't send these names, but Category Suggestions ask about a line by the name that it shows. A second name replaces the first, and the printed name again removes the rule. Deleting a
line changes no rule. Renaming an item later, on the page of its transaction, makes no rule.

The other lines with the same printed name, without regard to capitals and extra spaces, take the name too. Only the name
goes along: the category, amount, note, tags and people of each line stay its own. A line keeps its name when an item
rename rule gave it, or when the user typed one for that line. A line that took its name from another one follows the next
rename, and goes back when the printed name is typed again. It keeps the name when the renamed line is deleted, and "Use
Items" then remembers it. A printed text that can't have a rule, such as "1", is renamed on its own line only, and so are
the discounts of "One per Category".

#### A transaction that exists already

A payment is often in Cashcaval before its receipt is scanned, from a bank row or a notification. When a scan started for
a new transaction, the review looks for that payment (`struct/receiptMatch.dart`) and offers it in one card: "Add to
Existing Transaction?", with its category icon, name, date, account and amount, and the button "Add Items to It".

**Which one.** It has the amount that was paid for the receipt, in the receipt's currency, which is the one of its account
or the one it was paid in. It is on the receipt's day, or one day off with a similar name. Names are compared as
for bank rows (`textSimilarity`), with the user's own name for the shop. All accounts count, because the
scan doesn't know which one paid. A similar name comes before the day. When two transactions fit equally well, there is no
card.

**Which ones never.** Income, transfers, loans, unpaid transactions, those with items, and those with a file in the note.
There is no card either when the user typed another amount than the receipt has, or when the page of the new
transaction has a goal, a budget, a schedule, a refund or a fee: those belong to a payment of its own.

**It follows the review.** Another date, or a change to a deposit voucher, looks again.

**Taking it.** The card then says "Adding to Existing", and the review shows that transaction's date and
charge, as for a scan that started from it. "Create New Instead" goes back, also to the day of the receipt. "Use Items"
opens the page of the saved transaction with the items, in the same state as after a scan that started there: its links to
bank rows, fees and refunds stay, and the photo is attached on the save. Nothing changes before that save.

**What the user entered before the scan.** A title replaces the saved one, and a note goes under the saved one. A category
that the user picked, not one that was only suggested, takes the place of the saved one, and the header card of the review
shows it. All three are on the page before the save. Shared files that the scan didn't read come along.

**The way back.** The page of the new transaction stays under the other one, as it was before the scan. Leaving without a
save shows it again, and the next scan offers the photo. It closes once the items are saved. When the saved transaction is
gone by then or can't take the receipt anymore, such as after a sync, the items go to the new one, and a snackbar says
so.

States (screen 8):

- **Total mismatch.** The lines add up to 83.70 and the receipt says 84.20: "0.50 not itemized" in
  amber, kept as a Not itemized line. When scanning into an existing transaction, that transaction's amount
  is the locked total and the difference to it shows the same way. So does an amount that the user typed on
  a new transaction, on the add page or in the editor: "Expected 50.00". The charge of a bank row that the
  user splits, or records as money back for several items, counts like a typed amount. When the receipt
  comes to more than that amount, the editor can't save until the user changes the amount or turns Keep
  Total off, as for an existing transaction. Without a typed amount, or with 0, the receipt's total is
  taken. A total that came from an earlier scan doesn't count as typed.
- **Another currency.** The receipt is in EUR, the account in RON (paid abroad by card). The review and the
  composite stay in EUR, as printed ([transaction-currency.md](transaction-currency.md)). The charge of the
  transaction or of the bank row, or an amount that the user typed, is then what the account was charged, and
  "Charge −240.66 RON (kept)" says so beside the check of the lines. Without one, the account pays an estimate at the
  rate of the day.
- **A failed request** (no network, no answer in time, a quota, a refused key, an answer that can't be
  read): the Ask AI sheet is back as it was before Send, with the photos and the user's choices,
  the error in a card at the top, and Send. Errors that the AI settings can fix link to them. When
  the sheet is off, it opens with the error.
- **No key:** the Ask AI sheet says so and offers to add one. The editor stays usable by hand.
- **Unreadable photo:** "Couldn't read a receipt in this photo" on the Ask AI sheet, with "Pick
  Another Photo". Send tries the same photo again. "Send to the Developers" under it sends the photo and the
  answer ([../diagnostics.md](../diagnostics.md)), also after an answer that can't be read or a request that
  the provider refused.
- **A scan that was closed:** the photos stay in memory, and the next scan offers them again. They go
  once a receipt uses them ("Use Items"), once the transaction that the scan was started in is saved,
  with items from the scan or typed by hand, or when a new scan replaces them.
- **A photo that can't be attached**, such as one whose link doesn't fit the note any more: a snackbar gives the
  reason, and the transaction is saved without the photo.
- **Android ended the app while the camera or the gallery was open:** at the next startup Cashcaval reads
  the photo that came in, says "Your receipt photo is still here", and a tap goes on with the scan in
  a new composite. The unsaved draft that the scan started from is lost.

#### Scanning an attachment

An attachment is the link of a file in the note ([storage.md](storage.md) §8). Its row says what it is, so the scan icon
shows for images and PDFs. An attachment from before version 1017 is a link to a file in the user's Google Drive, which
says nothing about the file. So the icon shows on every such link, and Drive is asked for the name and the type when the
user starts a scan. Other links, Google Docs among them, get no icon.

- **From the attachment's row**, the file is read first, then the scan goes on as in step 2. The page stays open and
  unsaved, and the review fills the box of its items. When there are items already, the page asks before it reads the
  file whether to replace them.
- **From "Scan Receipt"**, the source sheet says that AI reads the photos, and offers the attachments above the camera, the gallery and the
  file picker. One attachment is a button, "Use the Attachment". Several are a list with a box each, for a
  long receipt photographed in parts: up to three can be ticked, they go in the order of the note, and
  "Use Selected" reads them. The rows show the file names and the days they were attached. For links to Drive
  without a row, they do so when Cashcaval is signed in to Drive already, and show "Attachment 1",
  "Attachment 2" otherwise. A file that is neither an
  image nor a PDF can't be ticked.
- A file goes through the same steps as a new photo: the same size, JPEG, no EXIF data, a screenshot
  without this phone's bars, a PDF as it is, and nothing is sent to Gemini before Send. The attached file
  doesn't change. AVIF and HEIC photos are decoded by Android or the browser
  (`struct/platformPhotoDecoder.dart`).
- The file stays in memory like any photo of a scan. A rescan or a failed request reads it from there, and
  the sheet shows its picture and starts with it ticked. When the photo is used in another transaction,
  the review offers to attach it there.
- **When a file can't be read**, a message says why, and the page stays as it was. A file with a row gets the
  messages of [storage.md](storage.md) §8. For a link to Drive without one, the reasons are:
  - offline: the attachment is in Google Drive, so it needs the internet;
  - signed out, or Google withdrew the access: "Sign In" signs in and goes on with the scan;
  - not found: Drive gives the same answer for a deleted file and for one that Cashew attached and
    Cashcaval has no access to yet, so the message names both. On Android, "Give Access" opens Google's file
    picker with the file and goes on with the scan. A file in Drive's trash can still be read, so it scans
    like any other;
  - neither an image nor a PDF, a photo that can't be decoded, or an error from Drive.
- Cancelling before "Use Items" leaves a split that is not saved. The edits made on the add page are saved
  with the transaction, which stays whole when the user leaves the editor.

Categories: with "Share Category Names" on (a switch on the Ask AI sheet), the prompt lists the
user's category names with short keys ("c1: Groceries", "c1.1: Groceries › Fruit"), and the model
returns a key per line. Each line's category comes from, in order: the item rename rule of the line; an
associated title equal to the line text, or else to the name that such a rule gives the line; the model's key; an
associated title found inside the line text; and else the transaction's or
the last-used category, which the review marks as a guess. With Category Suggestions on, the decision
model is asked about the lines that are a guess or were hard to read ([ai-categories.md](ai-categories.md),
CS-11). When the user corrects a line's category in
review, Cashcaval adds an associated title for that line text (`addAssociatedTitles`), so the next scan gets
it right without sending names. For a line with a name of the user's own, the associated title is that name, and
the category goes into its item rename rule too. A correction survives "Keep Discounts as Separate Lines"; other edits
to a line are read again from the scan when that setting changes.

Dates: Gemini doesn't know the current date, so every scan request says which day it is, with the
weekday. It also says whether the user writes the day or the month first, as the likely order of a date
such as 05/12/26, and that a receipt can print dates in another order. The user's order is the field
order of the Date Format setting, and by default the order of the language or, in English, of the
phone's region (`prefersDayFirst`). The prompt asks for the day of the purchase or the order, and for
its date as printed. A printed year stays, however old. A day without a year is the last time that it
came by.
A delivery date, a due date or an expiry date isn't the purchase date: a screenshot of an order e-mail
that prints only "Monday, 28 December" as its delivery has no purchase date, and the review then starts
from the draft's own date. The phone's clock in a screenshot isn't the purchase time either. A user's
own receipt prompt still gets today's date and the order, because they are a data part.

Cashcaval checks the date that comes back (`likelyReceiptDate`). When it lies in the future, or eleven
months ago or more, the digits of the printed date are read in the other orders: day, month or year
first. A reading that falls in the last month then replaces it, so "26.12.19" read as 2019 becomes 19
December 2026. When no reading is recent, or the receipt prints the year with four digits, an old
receipt keeps its date.

Screenshots: a picked image that is a screenshot of this phone loses its status bar and its navigation
bar before anything else happens to it (`cutPhoneBars`), so Gemini gets neither the clock nor the
notification icons, and the attached photo doesn't show them. The app knows the height of both bars
from its own window. An image counts as a screenshot when it has the proportions of the phone's screen,
also when it was scaled down. Each bar is cut only when its strip looks like one: a plain background,
with the clock on one side of a status bar, the battery on the other and nothing in the middle. A
picture that fills the whole screen, a scrolling screenshot, a screenshot of another phone and text
behind the gesture handle stay as they are. The web build doesn't know the phone's bars, so it cuts
nothing.

Layouts the prompt covers, each checked on real receipts: the quantity, unit price and amount on the
line above or below the name, or inline; a count column before the name; names that wrap onto a second
line; weights ("0.836 KG X 32.90"); a correction that cancels an earlier line; a deposit printed under
its drink as a count and an amount alone ("6 x 0,50   3,00 D"); amounts with decimal commas and
thousands separators; one receipt across overlapping screenshots; an order confirmation; a pre-bill
with a table of suggested tips; and a card slip or an invoice without product lines, which becomes one
line. Subtotals, VAT summaries, payment lines, points, tip suggestions and savings summaries are left
out. The merchant is the place's own name, not the group that runs it. A correction comes back as a
line of kind "correction", and the parser removes one earlier line it cancels: the latest item with the
same amount, one with the same text first, or else it lowers an item with the same text and more
pieces. A correction that matches nothing becomes a discount on the whole receipt. Lines without a name
of their own keep an empty name, and the prompt asks never to make up a name, an amount or a total, so
a photo of part of a receipt shows its gap. A quantity printed without a unit price gets one from the
amount. An answer that writes a category as "c9: Home" keeps the key; with names shared, the response
schema lists the keys as an enum.

The review shows the merchant read from the receipt; the editor's title field changes it after "Use
Items". Deposit lines go to the Deposits category when the user has one (the `cashcaval-deposits` key
that linked transactions creates, or a category named Deposits).

### Summary breakdown and budgets (screens 9, 10)

- The Summary's category list and pie (`watchTotalSpentInEachCategoryInTimeRangeFromCategories`) count
  each expense and income item in its category. Nothing changes in the query.
- Transfer items and their legs are Balance Correction rows: the Summary's category totals and budgets
  leave them out, as they leave out every transfer, and account balances count them.
- A category's transaction list (opened from the Summary, a budget, or the category page) shows its
  items grouped under their receipt's header: "Supermarket · 2 of 7 items", the subtotal of those
  items, and "receipt −84.20" in the meta line (screen 10).
- Category limits, budget totals, "Added to Manual Budgets", goals: per item, unchanged.
- "Exclude from budget" is per item. The excluded budgets on the page are the ones of every item.

### Selection and bulk edit (screen 11)

The selection bar works on rows, so it selects items. Rules:

- **Per-item tiles** apply to the selected items only: Title, Note, Category, Budget, Goal, and the
  Income/Expense part of Amount. Category, Budget, Goal and Income/Expense skip transfer items, and
  the sheet says how many it skips.
- **Shared tiles** (Date, Account, Include/Exclude) apply to whole composites. When the selection
  holds part of a composite, the sheet says "Date changes apply to whole receipts: 2 receipts, 14
  items" and applies the change to every item of those composites. A date change moves the paired legs
  too. An account change that would make a transfer item point to its own account is refused with that
  reason.
- **Amount size** on items with Keep Total on: the Rest absorbs the change, so the total stays. A
  selection that holds the Rest item itself changes the total. A transfer item's new amount goes to its
  leg as well.
- **Paired legs** in a selection act through their items: Date applies to the whole composite, Amount
  to the item and its leg, Account moves the leg to another account (it may not be the composite's
  own). Title and Note change the leg only. Category, Budget and Goal skip legs.
- **Duplicate.** When every item of a composite is selected, Duplicate copies the composite: a new
  header, new items, and a new paired leg for each transfer item. When only some are selected, two or
  more selected items are copied into a new composite with the same name, date, account and note, Keep
  Total off; a single selected item is copied as a plain transaction titled with its own name, or with
  the composite's name when it has none. A leg selected without its item copies as a plain Balance
  Correction row, as one leg of a transfer copies today.
- **Delete:** see [Deleting](#deleting).
- The selection total in the app bar sums the selected rows, as now. Its count is the number of rows in the list, so a purchase
  without items is one, whoever paid it (`rowsAmong`).

### Backup, CSV and Export to Cashew

- Cashcaval's backup keeps everything: composites stay composites, with their transfer items, legs and
  quantities.
- Cashcaval's CSV export writes one row per item and per paired leg, with the item's own name and category,
  and composite columns at the end, the chosen category of the composite among them. Cashcaval's CSV import rebuilds composites from them. Neither has to
  stay Cashew-compatible.
- "Export to Cashew", a separate action under Import & Export, writes a file that Cashew opens. Only
  there do composites flatten and items become "<composite name>: <item name>".
- Cashcaval reads Cashew's backups and CSV exports as today; they contain no composites.

Details in [Import and export](#import-and-export).

## Data model

### Tables and columns (Drift)

New table, in `database/tables.dart` after `Objectives`:

```dart
// The header of a composite transaction: one payment split into items. Each item is a row in
// transactions whose compositeFk names this row. The total of the payment is the sum of its items.
@DataClassName('CompositeTransaction')
class CompositeTransactions extends Table {
  TextColumn get compositePk => text().clientDefault(() => uuid.v4())();
  TextColumn get name => text().withLength(max: NAME_LIMIT)();
  TextColumn get note =>
      text().withLength(max: NOTE_LIMIT).withDefault(const Constant(""))();
  // The amount the items must add up to, signed like transactions.amount. Null when the total
  // follows the items ("Keep Total" off).
  RealColumn get total => real().nullable()();
  IntColumn get source => intEnum<CompositeSource>().nullable()();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => new DateTime.now())();
  // Set in code on every write. No table default: a Constant(DateTime.now()) default would freeze
  // the time the table was created.
  DateTimeColumn get dateTimeModified => dateTime().nullable()();
  // Cashcaval, schema 1007: the category and subcategory chosen for the whole payment. Null means that
  // nobody chose one, and the payment follows its items.
  TextColumn get categoryFk =>
      text().nullable().references(Categories, #categoryPk)();
  TextColumn get subCategoryFk =>
      text().nullable().references(Categories, #categoryPk)();

  @override
  Set<Column> get primaryKey => {compositePk};
}

// Stored by index in composite_transactions.source. Append only.
enum CompositeSource { manual, split, receiptScan, external }
```

New columns on `Transactions`, at the end of the class:

```dart
  // Cashcaval, schema 1002: the composite transaction this row is an item of.
  TextColumn get compositeFk => text()
      .nullable()
      .references(CompositeTransactions, #compositePk)();
  // Cashcaval, schema 1002: the item's position in its composite, from 0.
  IntColumn get compositeOrder => integer().nullable()();
  // Cashcaval, schema 1002: how many units the item holds, such as 2 or 0.512. Null when the item has
  // no quantity.
  RealColumn get quantity => real().nullable()();
  // Cashcaval, schema 1002: the unit of quantity, such as "kg" or "l". Null means pieces.
  TextColumn get quantityUnit => text().withLength(max: 8).nullable()();
  // Cashcaval, schema 1002: the price of one unit in the account's currency. It is unsigned and not
  // rounded, because fuel and loose goods print three decimals; amount stays the signed, rounded
  // value that every total reads.
  RealColumn get unitPrice => real().nullable()();
```

Money follows Cashcaval's existing handling: `amount` is a signed `real` in the account's currency, and
display rounds it to the account's decimals. `quantity` and `unit_price` only produce the amount in the
item sheet; no query reads them. Transfer items use the existing `paired_transaction_fk`; they need no
column of their own.

A local index, created with the others in `createLocalIndexes` and dropped from exports like them:

```dart
@TableIndex(name: 'transactions_composite', columns: {#compositeFk})
```

Log types, appended after `Tag` in both enums, so Cashew's values keep their meaning:

```dart
enum DeleteLogType { …, Tag, CompositeTransaction }
enum UpdateLogType { …, Tag, CompositeTransaction }
```

`CompositeTransaction` is index 13.

Settings keys (`struct/defaultPreferences.dart`):

| Key | Default | Meaning |
|---|---|---|
| `compositeItemsExpanded` | `false` | Lists show composites expanded |
| `receiptScanDetail` | `"lines"` | `"lines"` or `"categories"` in the review step |
| `receiptScanMergeDiscounts` | `true` | Discount lines merge into the line above |
| `receiptScanAttachPhoto` | `true` | How the review step's "Attach the photo" switch starts; "Attach Receipt Photos" in AI settings |
| `receiptScanShareCategories` | `true` | The Ask AI sheet's "Share Category Names" switch; holds the last choice |
| `receiptScanReceiptDiscounts` | `"lines"` | A discount on the whole receipt: spread over the lines (`"lines"`) or one item per category (`"categories"`) |

### Invariants

Kept by `struct/compositeTransactions.dart`, which is the only code that writes items and paired legs:

1. Every item of a composite has the same `wallet_fk`, `date_created`, `paid`, `skip_paid`,
   `method_added`, `exchange_rate`, `exchange_rate_currency` and `exchange_rate_origin` (the fixed
   rate, the currency it converts to, and `FixedRateOrigin { user, statement }`, from the historical
   exchange rates plan), and the same schedule
   ([repeating-receipts-and-fees.md §5.1](repeating-receipts-and-fees.md#51-one-new-column-and-a-new-schema-version)).
2. Items have `objective_loan_fk` null (no loans).
3. An expense or income item has a main category other than "0" and `paired_transaction_fk` null. When
   it is saved with a subcategory as its category, that one goes to `sub_category_fk`, under its main
   category. A transfer item has category "0", no subcategory, no quantity, and `paired_transaction_fk`
   naming its paired leg.
4. A paired leg is a row in another account with category "0", the opposite sign, the same
   `date_created` and `paid` as its item, and `composite_fk`, `paired_transaction_fk` and the quantity
   columns null. When both accounts use one currency, the leg's amount is the item's amount negated,
   unless the user gave the two sides different amounts ([below](#two-sides-with-different-amounts)).
   Otherwise the leg keeps its own amount, which carries the transfer's rate. The item always holds
   the link, whichever way the money moves.
5. A composite has at least two items. With one left it dissolves; with none it is deleted.
6. `composite_order` runs 0…n−1 without gaps within a composite.
7. One save writes the composite row, all changed items and their paired legs with the same
   `date_time_modified`, inside one database transaction.
8. When `total` is not null, the items add up to it, except while the editor shows a negative
   difference, which blocks saving.
9. `quantity` and `unit_price` are both null or both set, with quantity above 0 and unit price at
   least 0. `quantity_unit` is null when `quantity` is null.
10. The header's `category_fk` names a main category that exists, or is null. `sub_category_fk` names a
    subcategory of it, or is null.
11. No item has the key "-1", which the add page gives a transaction before it is saved. An item that
    comes from an unsaved transaction gets a new key
    ([storage-format.md](../storage-format.md#25-cashcavals-schema-versions)).
12. A row that is not an item has no quantity.
13. The items of a composite in another currency keep their original amounts and share `original_currency`,
    `amount_source` and the rate. What the account pays for all of them is split over them, to the cent
    (`struct/compositeCurrency.dart`, [transaction-currency.md](transaction-currency.md#53-settlement)). `total` and
    `amount` stay in the account's currency, and `unit_price` is in the original one. A paired leg in an account
    of the original currency holds the original amount. An item without an original amount beside such items, as in a
    payment combined with its exchange fee, is in the account's currency and exact. The editor shows such a mixed
    composite in the account's currency.

The add page writes a row without its composite, so an item never opens there. Everything outside the
lists that opens a stored transaction does it with `openStoredTransaction`, which opens the editor of the
composite with the item's sheet: the chip of a refund, the refunds of a purchase, the activity log, app
links, notifications, and bank rows, which can name a transaction that has become an item since.

The composite logic writes rows itself. It does the category bookkeeping of `createOrUpdateTransaction`
for each row, but not that function's rule that moves category "0" rows to second :30 or :31 (which
orders a stand-alone transfer's legs): a transfer item keeps the composite's date, and its leg gets the
same date.

`repairComposites(db)` restores 1–6 and 10 after a sync merge or an import, because another device, or code
outside the composite logic, can break them (one device moves the date while another adds an item). It:

- takes the shared fields from the most recently modified item of each composite and copies them to
  the others, and `date_created` and `paid` to the paired legs, with a fresh `date_time_modified`;
- fixes a paired leg's sign, and lets a leg that had the item's amount follow a change that the repair
  makes to the item;
- brings items in another currency back in agreement: amounts that don't fit the shared rate count as typed by the
  user and are split again;
- clears `composite_fk` and the quantity on items whose composite row is missing (the item becomes a
  plain transaction titled with its own name, or a plain transfer leg);
- puts right the purchases whose parts no longer fit (`mendPurchases`);
- leaves another transfer item whose leg is missing as it is; the editor shows it amber, "Other side
  missing", with a "Choose Account" row that creates the leg again;
- dissolves composites with one item and deletes composites with none;
- renumbers `composite_order`;
- takes a category that is gone off the header, and moves a header whose category became a subcategory
  under its new main category;
- returns whether it changed anything, so sync knows to upload.

Every start puts rows right that break 3 and 12, or that name a composite that is gone:
`deleteWanderingTransactions` moves a row out of a subcategory instead of deleting it,
`releaseLeftoverItems` clears `composite_fk` and leftover quantities, and `mendPurchases` puts right the parts of purchases.

A leg whose transfer item was deleted holds no link, so it stays as a plain Balance Correction row, as
a transfer leg whose partner was deleted does today. Both devices run the same repair on the same
merged data, so they converge.

#### Two sides with different amounts

105 can leave Card while Savings gets 100, because a user can change one side of a transfer alone. The question
"Update Both Balance Transfers?" has "Only Current" for that. It holds for transfer items too, and for what an account
paid of a purchase.

- **Nothing changes the other side without a word.** Combining, saving, splitting, merging back, paying, copying, a change of
  the date or the account, and the repair leave both amounts as they are. While they are equal, the leg follows the item.
  A change that writes the items alone, such as another day for an estimate, brings an equal leg along itself
  (`legsFollowItems`), because the repair can't tell it from a chosen difference.
- **The item's sheet and the card with who paid show both**, as for two currencies: the item's amount, and the other side's in
  small text. A tap opens the two sides. After a new amount for one of them, the app asks whether it is for both.
- **Use Bank Amount** on the bank row of the other side changes that side alone. The item, the total and the price stay.
- **No column says that the difference is chosen.** The amounts say it, so an item whose sides differ keeps them. Only a merge
  can mix up a pair, by taking the item from one device's save and the leg from another's. It compares the two amounts with
  the ones that each device had before (`mendMixedPairs`). When neither had them together, the item's amount goes to
  the leg. The modification times can't tell this, because a change of a note or a tag on one side moves its time too.
- **A device with 7.5.0 or older makes both sides equal** at its next sync or save, and sends that to the other devices.

### Schema version and migration

- Composites came with schema version 1002.
- Migration step, through drift's step-by-step API (dumps `drift_schemas/drift_schema_v1002.json`,
  regenerated `database/schema_versions.dart` and `test/generated_migrations/`):

  ```dart
  from1001To1002: (m, schema) async {
    await m.createTable(schema.compositeTransactions);
    await m.addColumn(schema.transactions, schema.transactions.compositeFk);
    await m.addColumn(schema.transactions, schema.transactions.compositeOrder);
    await m.addColumn(schema.transactions, schema.transactions.quantity);
    await m.addColumn(schema.transactions, schema.transactions.quantityUnit);
    await m.addColumn(schema.transactions, schema.transactions.unitPrice);
  },
  ```

  A Cashew file at 49 runs the steps to 1000 and 1001 first
  ([storage-format.md §2.5](../storage-format.md#25-cashcavals-schema-versions)).
- Version 1007 adds `category_fk` and `sub_category_fk` to `composite_transactions`. **The migration
  fills in nothing**: composites that exist keep null, and the app works out their category when it
  reads them. A filled-in value would be wrong as soon as an item changes. In a sync it would also look
  like a choice: a device that isn't upgraded yet uploads rows without the columns, each device
  migrates such a file for itself, and a computed value on a newer row would overwrite the category
  that a user chose on another device.

### Import and export

- **Cashew files (≤ 49)** contain no composites. They migrate up as today; the new table is empty and
  the new columns are null. Cashew CSV exports import through Cashcaval's CSV import as today.
- **Cashcaval backups (1000+)** keep everything, composites as composites. Restoring a Cashcaval backup runs
  `repairComposites` once.
- **Cashew cannot open a Cashcaval file**: drift refuses a `user_version` above its own. Users who go back
  to Cashew use Export to Cashew.
- **Cashcaval CSV** (`widgets/exportCSV.dart`, `widgets/importCSV.dart`): one row per item, as now, so
  spreadsheets sum correctly, plus one row per paired leg in its own account. The `title` column holds
  the item's own name. Columns added at the end: `composite id`, `composite title`, `composite note`,
  `composite total` (empty with Keep Total off), `composite role` (`item` or `leg`), `item order`,
  `quantity`, `unit`, `unit price`, `composite category` and `composite subcategory` (names, empty for a
  composite that follows its items). The import creates a main category that is missing, as it does for
  the rows' own. A leg row carries its item's `composite id` and `item order`, and the `composite title`.
  Cashcaval's CSV import rebuilds composites, transfer items and their pairing from these columns, so
  composites round-trip through CSV. The format only has to suit Cashcaval.
- **Export to Cashew** (a separate action under Import & Export, not the backup): on a
  snapshot, the composite transform runs before the Cashcaval columns are dropped:
  - each item's name becomes "<composite name>: <item name>", or the composite name for an unnamed
    item; a quantity, when set, is appended ("Supermarket: Milk 2 × 3.20"); cut to 250 characters;
  - the composite's note is appended to the note of the item with order 0, cut to 2,000 characters;
  - transfer items stay Balance Correction rows paired with their legs, so Cashew shows them as
    transfers, and a leg gets the name of its item;
  - then `composite_transactions` is dropped and `transactions` is rebuilt without the five Cashcaval
    columns.

  Cashew then shows each item as its own transaction at the same time, with correct categories and
  totals. The grouping, the quantities and the receipt's own category are lost; this is why the export is a separate action.

### Sync

- The table is in `syncedTables` (`struct/syncRegistry.dart`) and syncs through the generic path of
  `processSyncLogs`.
- Items and paired legs sync as transaction rows, with their tags, as today. `composite_fk`,
  `composite_order`, the quantity columns and `paired_transaction_fk` travel with the row because the
  merge maps whole rows (`table.map(row)`).
- **The chosen category.** The newer version of a header wins, as for every row, with one exception: a
  null category never replaces a chosen one (`SyncChoice` in `struct/syncRegistry.dart`). The header
  then keeps the choice and gets a fresh modification time, so every device receives it. Null means
  that no choice reached the row, not that the user removed one: the app has no way to go back to
  following the items, except by deleting the category. A choice whose category was deleted ends in
  `repairComposites`, which also takes a deleted subcategory off.
  This covers a device that isn't upgraded yet. It can't read a shared file of version 1007 and stops
  syncing until it is updated, but it may have uploaded an older file, or renamed a receipt before its
  own upgrade.
- After `mergeSharedDatabase`, `SharedSync.run` calls `repairComposites`. If it changed anything,
  `localHasChanges` becomes true and the device uploads.
- Deleting a composite writes one `CompositeTransaction` delete log and one `Transaction` delete log
  per item and per paired leg.

## Calculations

Items are rows, so every total already counts them. The worked examples show what the user sees.

Receipt "Supermarket", March 3, card account in the primary currency, Keep Total on, total −84.20:

| # | Item | Quantity | Category | Amount |
|---|---|---|---|---|
| 0 | Milk | 2 × 3.20 | Groceries | −6.40 |
| 1 | Bread | | Groceries | −4.20 |
| 2 | Cheese (discount −2.00 merged) | | Groceries | −12.90 |
| 3 | Dish soap | | Household | −6.90 |
| 4 | Paper towels | 2 × 5.70 | Household | −11.40 |
| 5 | Shampoo | | Personal care | −13.80 |
| 6 | *(unnamed, rest)* | | Groceries | −28.60 |
| | **Total** | | | **−84.20** |

- Account balance and the March 3 day total: −84.20, as one plain transaction would give.
- Summary for March, expenses by category: Groceries 52.10 (6.40 + 4.20 + 12.90 + 28.60), Household
  18.30, Personal care 13.80. The pie shows the same three slices.
- Budget "Food" (categories Groceries and Restaurants): +52.10 spent. Budget "Home" (Household):
  +18.30. A budget over all categories: +84.20.
- Shampoo excluded from "Home" with its own `budget_fks_exclude`: no effect on "Home", which does not
  include Personal care anyway; excluded from an all-categories budget it lowers that budget to 70.40.
- Category transaction counts: Groceries counts 4, because counts count rows.

Splitting, before and after. Before: one row "Supermarket −84.20 Groceries". The user splits it and
adds "Dish soap −6.90 Household":

| | Groceries | Household | Total |
|---|---|---|---|
| Before | −84.20 | 0 | −84.20 |
| After | −77.30 (the original row, now the rest) | −6.90 | −84.20 |

An income item. A payslip of +4,100.00: "Gross pay +5,000.00 Salary", "Income tax −500.00 Taxes",
"Pension −400.00 Taxes". The account gets +4,100.00; Summary shows income 5,000.00 and expenses
900.00 in Taxes. The composite's sign is the sign of its total.

Keep Total, numerically. Total −84.20 locked, rest −28.60. Adding "Batteries −5.00 Household" sets the
rest to −23.60. Changing Bread from −4.20 to −5.20 sets it to −22.60. Removing the rest item with Keep
Total on shows "Not itemized −22.60" until saved.

Quantity. Milk is 2 × 3.20 = −6.40, rest −28.60. Changing the quantity to 3 sets Milk to −9.60 and,
with Keep Total on, the rest to −25.40. Typing −9.00 as Milk's amount keeps quantity 3 and sets the unit
price to 3.00. Loose cheese of 0.512 kg at 25.90 per kg is −13.26 (13.2608 rounded to the account's two
decimals), with unit price 25.90 stored as printed.

A transfer item. Dinner "Bistro", March 5, −180.00 on Card, all accounts in RON:

| # | Item | Kind | Account or category | Amount |
|---|---|---|---|---|
| 0 | My share | Expense | Restaurants | −45.00 |
| 1 | Friends' share | Transfer | → Pending reimbursements | −135.00 |
| | **Total** | | | **−180.00** |

- Card: −180.00. Pending reimbursements: +135.00 (the paired leg). Net worth: −45.00.
- Summary for March: Restaurants 45.00. Budget "Food": +45.00 spent. The transfer item and its leg count
  in no Summary category and no budget.
- On March 7 and March 9 the three friends pay back 45.00 each. Each payback is an ordinary transfer
  from Pending reimbursements to Current: Current +135.00 in all, Pending reimbursements back to 0.00.
  Restaurants stays at 45.00 throughout. Loans stay for explicit, longer-term debts.
- With Keep Total on and no unnamed item, raising My share to −60.00 shows "Items are 15.00 more than
  the total" until Friends' share drops to −120.00; the leg then becomes +120.00.

Different currencies. Pending reimbursements in EUR, card in RON, at 4.97 RON per EUR: Friends' share
−135.00 RON gives a leg of +27.16 EUR. Editing the item to −150.00 scales the leg by 150 ÷ 135 to
+30.18 EUR, so the transfer keeps its own rate, as `updateCloselyRelatedBalanceTransfer` does for a
transfer edited with its earlier amount.

## Interfaces with other features

- **External accounts.** A mapping names a Cashcaval entry through `CashcavalEntryRef`: a plain
  transaction or a composite. `struct/compositeTransactions.dart` provides:
  - `class CashcavalEntryRef { String? transactionPk; String? compositePk; }`, with `resolveEntry(db, ref)`
    returning the entry's date, account, total and display name;
  - `entryRefOf(Transaction t)`: the composite when `t.compositeFk` is set, else the transaction, so
    items are never candidates on their own;
  - callbacks for the mapping store: `onSplit(transactionPk, compositePk)` after a split,
    `onMerge(compositePk, transactionPk)` after a merge, `onDeleted(ref)` after a deletion. External
    accounts move their mappings in them;
  - `combineIntoComposite(List<String> transactionPks)`: turns 2–4 transactions of one account into a
    composite and returns its ref; a transfer leg among them becomes a transfer item with its pair;
  - `openCompositeEditor(total, walletPk, date, title)`: for "Split…" on an unmatched row; it returns
    the new ref once the user saves.

  The matching engine compares the external amount with the composite's total (the sum of its items,
  transfer items included, or `total` when Keep Total is on). "Offer to create" can create a composite
  with `source = external` and the external amount as the locked total, which the user then itemizes or
  scans. The pairing pass that matches one bank row to the sum of 2–4 Cashcaval entries can propose
  "make these a composite" instead of a many-to-one mapping. The common split of a shared bill, the
  payer's share plus the friends' share, becomes an expense item plus a transfer item to the pending reimbursements account.
  A paired leg is a plain transaction, so an external account that mirrors that account can map to it
  directly.
- **Merchant rename rules** apply to the composite's name, the same way they apply to a
  plain transaction's title. Receipt scan passes the merchant through them.
- **Linked transactions.** An expense or income item can be the target of a link (refund,
  cashback, reimbursement) or carry one. Unlinked income items inside an expense receipt (discounts,
  vouchers) count against the receipt in their category. Transfer items and paired legs carry no link. Deposits use
  no link: deposit and deposit refund lines are expense and income items in the Deposits category,
  with no pools, allocations or write-offs.
- **Historical exchange rates.** `exchange_rate`,
  `exchange_rate_currency` and `exchange_rate_origin` are shared fields of a composite (invariant 1).
  A write to one item covers every item: `setFixedRate` (the one
  writer of the three columns) and `applyStatementRate` and `clearStatementRate` (the statement path
  that external accounts call). For a composite, `applyStatementRate` checks the booked amount against
  the composite's total and writes the one rate to every item. A paired leg is not an item: it
  keeps its own amount and rate columns, as a transfer's legs do.

## Code and tests

Code paths are relative to `budget/lib/` and tests to `budget/`.

| Part | Code | Tests |
|---|---|---|
| C1 Schema 1002 | `database/tables.dart` | `test/migration_test.dart`, `test/round_trip_test.dart` |
| C2 Drafts, saving, merging, deleting, `repairComposites`, the interface for external accounts | `struct/compositeTransactions.dart`; `struct/exchangeRateHistory.dart` writes a rate to every item | `test/composite_transactions_test.dart` |
| C3 Sync | `struct/syncRegistry.dart`, `struct/sharedSync.dart` | `test/shared_sync_test.dart` |
| C4, C9 Lists: the header, item and leg rows, the swipe | `struct/listGrouping.dart`, `widgets/transactionEntries.dart`, `widgets/transactionEntry/compositeRows.dart`, `widgets/transactionEntry/swipeToSplit.dart` | `test/list_grouping_test.dart`, `test/composite_list_test.dart` |
| C11 A purchase that several accounts paid | `struct/compositeTransactions.dart`, `struct/purchaseParts.dart`, `struct/transactionItems.dart`, `widgets/transactionItems/pagePayers.dart`, `widgets/transactionItems/paidFromCard.dart`, `widgets/transferAmounts.dart`, `widgets/transactionEntry/compositeRows.dart` | `test/paid_from_accounts_test.dart`, `test/paid_from_accounts_bank_test.dart`, `test/paid_from_accounts_list_test.dart`, `test/paid_from_accounts_page_test.dart`, `test/paid_from_accounts_edges_test.dart`, `test/paid_from_accounts_questions_test.dart`, `test/paid_from_accounts_random_test.dart` |
| C12 Two sides with different amounts | `struct/compositeTransactions.dart`, `struct/sharedSync.dart`, `widgets/transferAmounts.dart` | `test/uneven_transfer_items_test.dart` |
| C5 Editor and item sheet | `pages/addTransactionPage.dart`, `pages/openTransaction.dart`, `struct/transactionItems.dart`, `widgets/transactionItems/`, `widgets/compositeItemSheet.dart`, `widgets/legBankBox.dart`, `widgets/categoryHeading.dart` | `test/composite_editor_test.dart`, `test/leg_bank_box_test.dart`, `test/itemized_page_test.dart`, `test/transaction_items_test.dart`, `test/transaction_items_box_test.dart`, `test/category_heading_test.dart` |
| C6 Selection, bulk edit, duplicate, delete | `struct/compositeSelection.dart`, `struct/bulkEdit.dart`, `widgets/selectedTransactionsAppBar.dart` | `test/composite_selection_test.dart`, `test/kept_total_test.dart`, `test/bulk_edit_test.dart` |
| C7 CSV and Export to Cashew | `struct/compositeExport.dart`, `widgets/exportCSV.dart`, `widgets/importCSV.dart` | `test/composite_export_test.dart` |
| C8 Receipt scan | `struct/receiptScan.dart`, `struct/receiptDate.dart`, `struct/receiptPhotos.dart`, `struct/receiptSum.dart`, `struct/receiptShop.dart`, `struct/receiptMatch.dart`, `widgets/receiptScanFlow.dart`, `widgets/existingTransactionBox.dart`, `pages/receiptReviewPage.dart` | `test/receipt_scan_test.dart`, `test/receipt_date_test.dart`, `test/receipt_sum_test.dart`, `test/receipt_shop_test.dart`, `test/receipt_match_test.dart`, `test/receipt_scan_flow_test.dart` |
| C8 Sending a scan to the developers ([../diagnostics.md](../diagnostics.md)) | `struct/receiptScanRecord.dart`, `struct/receiptDiagnostics.dart`, `widgets/sendReceiptScan.dart` | `test/receipt_diagnostics_test.dart` |
| C8 Saving a scanned receipt: the photos, the date question | `struct/uploadAttachment.dart`, `struct/files/attachFiles.dart`, `struct/unusualDate.dart`, `widgets/unusualDatePopup.dart` | `test/file_uploads_test.dart`, `test/unusual_date_test.dart`, `test/receipt_scan_flow_test.dart` |
| C8 Scanning an attachment | `struct/attachedReceipts.dart`, `widgets/attachedReceiptSources.dart` | `test/attached_receipts_test.dart`, `test/attached_receipt_scan_test.dart` |
| C8 Gemini requests, shared with external accounts | `struct/ai/`, `widgets/askAiSheet.dart`, `pages/promptPreviewPage.dart`, `pages/aiSettingsPage.dart` | `test/gemini_client_test.dart`, `test/ai_retry_test.dart`, `test/ai_ui_test.dart` |
| C10 The receipt's category: the rule, editing categories, sync | `struct/compositeCategory.dart`, `struct/syncRegistry.dart`, `struct/sharedSync.dart` | `test/composite_category_test.dart`, `test/shared_sync_test.dart` |

## Risks

- **Shared fields drift apart.** Any code path that writes `transactions` directly (bulk edit,
  upcoming-transaction functions, CSV import, app links, auto-pay, sync) can change one item's date
  or account. Mitigation: `repairComposites` after sync and import; bulk edit expands to whole
  composites; a debug assertion in `createOrUpdateTransaction` when an item or a paired leg is written
  outside `compositeTransactions.dart`.
- **Paired legs edited as plain transfers.** The add page's "Update both transfers?" path
  (`updateCloselyRelatedBalanceTransfer`) would copy a leg's date onto one item only. Mitigation: every
  tap on a leg opens its composite, delete and bulk edit route legs through the composite logic,
  and `repairComposites` restores the leg from its item.
- **Balance Correction seconds.** `createOrUpdateTransaction` moves category "0" rows to second :30 or
  :31. A transfer item written through it would leave its composite's shared date. The composite logic
  writes its rows itself, and the repair copies the date back.
- **Long receipts in lists.** 30 items expanded is long; collapsed is the default for that reason.
- **Animated lists.** `TransactionEntries` uses implicitly animated lists with flash-on-add by pk and
  swipe-to-select. Expanding and collapsing must keep keys stable, as the transfer grouping does. The
  swipe action must not steal vertical drags or the back gesture.
- **Category deletion** deletes the category's transactions, which here are items: receipt totals drop
  silently unless the popup line is read. The popup must say so.
- **Gemini quality and cost.** Item names on receipts are abbreviated, and amounts and quantities can
  be misread. The review step is mandatory; nothing is saved straight from a scan. Each scan costs the
  user's own API quota, and Gemini runs only when the user asks.
- **Privacy.** Receipt photos can show a card's last digits, a loyalty number or a name. The Ask
  AI sheet and the prompt preview show exactly what goes out, and nothing is sent without Send
  unless the user turned the sheet off. Attached photos go to the user's own storage. A scan goes to
  the developers only when the user sends it, from the review or after a failure.
- **Rounding.** Folding lines by category, scaling to a charged total and quantity × unit price produce
  sums that can be one cent off; the rest absorbs it.
- **Sync of the repair.** Two devices repairing the same composite write different modified times; the
  values agree, so the next sync settles without a further change.

## Questions and decisions

1. **Log enum index.** **Decided:** `CompositeTransaction` is 13.
2. **Schema number.** **Decided:** 1002.
3. **Interface with external accounts.** **Decided:** a mapping names a transaction or a composite
   through `CashcavalEntryRef`, with split, merge and delete callbacks.
4. **Transfer items.** **Decided:** part of the feature. An item can be a transfer to or from another
   Cashcaval account, paired with a leg there; friends' shares go to a pending reimbursements account, and
   loans stay for explicit, longer-term debts.
5. **Repeating composites.** **Decided:** a feature of their own, in
   [repeating-receipts-and-fees.md](repeating-receipts-and-fees.md).
6. **Counts.** **Decided:** transaction counts count items.
7. **Cashew-compatible names.** **Decided:** only Export to Cashew flattens composites and writes
   "<composite name>: <item name>". Cashcaval's backup and CSV keep composites and bare item names.
8. **Quantity and unit price.** **Decided:** items get nullable `quantity`, `quantity_unit` and
   `unit_price`, which the receipt scan fills. Item price statistics over time are future work.
9. **Receipt photos.** **Decided:** attached through the existing attachment flow (upload, link
   in the note); "Attach the photo" defaults to on and remembers the last choice.
10. **Where Split lives.** **Decided:** on the add and edit page
    ([transaction-editor.md](transaction-editor.md) §3.1), in the selection menu after a long-press, and as a swipe
    action on a transaction row.
11. **A category on the header.** **Decided:** the header has a category for display and defaults, and the
    items stay the only rows that count. Existing composites follow their items until a category is
    chosen, and nothing is filled in by the migration.
12. **A purchase that several accounts paid.** **Decided:** it is stored with transfer items, and lists show it like a
    transfer, so that a user sees what the accounts exchanged. A row in the category of the purchase for each account would
    give each account its own spending, but it takes a new column, a credit beside the items, and rules for both in every
    total, export and sync. A purchase that belongs to no account, with a table of who paid, would need new queries for every
    balance and total.
13. **What is not itemized has no category of its own.** **Decided:** it takes the composite's. A category of its own made it
    an item that lists had to show.

## Out of scope

- A scan button in the bill splitter.
- Natural-language entry (dropped for Cashcaval).
- Transfers, loans and credit/debt as composites; loans as items.
- An income that arrives in several accounts. It could mirror a purchase that several accounts paid: one amount, and what
  each account received. Until then, a transfer item to the other account does it.
- Splitting one item across categories by percentage.
- Storing receipt photos in the database.
- Deposit tracking beyond the Deposits category: no pools, no allocation of refunds to deposits, no
  write-offs.
- Quantities on plain transactions; only items show and edit them.
- Future: statistics of an item's price over time (unit price per item name and unit across receipts),
  which the quantity columns make possible.
