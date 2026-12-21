# Composite transactions

Status: built, steps C1–C9. The Deposits offer and the merchant's last Deposits subcategory come with
linked transactions (L7). Milestone M4 (Cashcaval's own features). Mockups:
[mockups/composite-transactions.html](mockups/composite-transactions.html), screens 1–17.

Paths are relative to `budget/lib/` unless they start with `docs/` or `test/`. Names and amounts in this
file are invented.

Composites use schema 1002 and log type 13, the next free numbers in the build order kept in
[README.md](README.md#build-order). That order puts historical exchange rates (step 2, milestones
FX1–FX8 of [historical-exchange-rates.md](historical-exchange-rates.md)) before this plan (step 3),
so the rate columns on `transactions` exist when composites land.

## Goal

One purchase can hold things of several kinds. A supermarket receipt has food, cleaning products and a
shampoo; a pharmacy bill has medicine and cosmetics; a payslip has the gross pay, the tax and the
pension contribution; a dinner paid by card has the payer's share and the friends' share. Today the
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

### What the app does without this plan

- There are no split transactions. One transaction has one category and one subcategory.
- Attachments: a photo or file goes to the user's Drive and its link is appended to the note.
- A transfer is two Balance Correction rows (category "0") in two accounts, with opposite signs. One
  leg names the other in `paired_transaction_fk` (`struct/balanceTransfer.dart`, `saveBalanceTransfer`);
  legs without that link pair up when they lie at most one second apart. Editing or deleting one leg
  offers to update or delete the other (`updateCloselyRelatedBalanceTransfer`,
  `checkToDeleteCloselyRelatedBalanceCorrectionTransaction`). Summary category totals and budgets
  leave category "0" out by default; account balances count it.

Cashcaval's receipt scan produces a composite transaction instead of a single one. The bill splitter's
scan button is out of scope here.

## The model in one paragraph

**Each item is an ordinary row in `transactions`.** A new Cashcaval table, `composite_transactions`,
holds the payment's header: name, note, and optionally the total it must add up to. Each item row
points to its header through a new nullable column `composite_fk`. The items of one composite share
the account, date, paid state and exchange rate; everything else (name, amount, income flag,
category, subcategory, note, tags, goal, budget exclusions, quantity and unit price) is per item. There
is no row that holds the total: the total is the sum of the items. A **transfer item** is a Balance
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
  or income item without a name and without a quantity, or a "Not itemized" line until it is saved.
- The list row of a composite is its *header*; the items are *item rows* under it.

### UI quality bar

The mockups show layout and behaviour; the built screens follow the UI quality bar in
[README.md](README.md#ui-quality-bar), using Cashcaval's own widgets and theme rather than copying the
mockups pixel by pixel. For composites in particular:

- Item rows hang from one continuous connector line that starts under the header's icon and ends
  in a rounded elbow at the last item; no gaps between rows.
- Item amounts sit in the same right-aligned column as the header's amount (the chevron keeps its own
  column).
- Category dots sit in a fixed-width column, vertically centred on the line of category names; icons,
  chips and chevrons are centred on the text line they belong to.
- Chips and buttons never shrink or clip: a row that does not fit wraps or scrolls.
- Outlined and dashed boxes (the Not itemized line, warnings) keep at least 8 dp inside and 6 dp
  outside.
- Category tags use one style everywhere; amber is reserved for warnings and weak guesses.
- Main and destructive actions are buttons, rows or menu items. A minor, ancillary action (such as
  "See prompt", or editing a transfer's converted amount) may be a blue text link at the end of the
  text it belongs to; never a lone text link floating under the buttons.
- Each screen is checked on a phone at 360 dp width and at text scale 1.3 before the step is marked
  done, with screenshots in the step's validation notes.

### Lists: Home, Transactions, account pages, budget pages, search (screens 1, 2, 14, 16, 17)

`TransactionEntries` renders a composite as one entry:

- **Header row.** A receipt icon in the colour of the largest expense or income item's category. The
  composite's name. Under it, the account chip and an "N items" chip, then the category line: up to
  three category dots in a fixed column, then the item categories, largest first, then "+N"
  ("Groceries, Household, +1"). Transfer items add their count to that line ("Restaurants, 1 transfer"),
  with the Balance Correction category's dot. The total at the right,
  coloured by its sign, with the time above it as on other rows. A chevron at the far right expands or
  collapses the items.
- **Collapsed** (default, screen 1): only the header.
- **Expanded** (screen 2): the header, then one item row per item in receipt order, drawn as nested rows
  (the `.tx.child` connector in the mockups). An expense or income item row shows the category icon,
  the item name (or the category name when the name is empty), a category chip when its category
  differs from the header's main one, tag chips, and the amount. An income item shows green with the
  up arrow.
- **Transfer item rows** (screen 14) show the Balance Correction icon, the item name (or "To <account>"
  when unnamed), a chip "→ Pending reimbursements" ("← Savings" for money coming in), and the amount.
- **The paired leg** is a plain row in its own account: the Balance Correction icon, the item's name, a
  chip "🧾 Bistro · Card" that names the composite and its account, and the amount. In a list that
  shows both accounts it sits directly under its composite's group; it is not a nested row, because it
  moves another account's balance and is not part of the composite's total. A tap on it opens the
  composite editor with the transfer item's sheet open, so the item and its leg are edited in one place.
- A list layout setting chooses the default: "Receipt items: Collapsed / Expanded"
  (`compositeItemsExpanded`, default false), in the List Layout sheet. A chevron tap overrides it
  for that composite until the list is rebuilt.
- **Taps.** The header opens the composite editor. An item row opens the composite editor with that
  item's sheet open.
- **Long-press.** On the header, it selects every item of the composite that the list shows. On an
  item row, it selects that item. On a plain row it selects the row, as today; with exactly one
  splittable transaction selected, the selection bar's ⋮ menu offers "Split into Items" (screen 17).
- **Swipe** (screen 16). Swiping a plain row towards its start edge (right to left in left-to-right
  languages) reveals a "Split" action at the row's end. A tap on the action, or a swipe past half the
  row's width, opens the split editor (screen 6). Only rows that `canSplit` accepts move. The swipe
  starts only on a mostly horizontal drag, so vertical scrolling, the back gesture from the screen edge
  and swipe-to-select after a long-press keep working.
- **Day totals** do not change: they already sum the rows, and a transfer item and its leg count as the
  two legs of a transfer do.
- **Filtered lists** (category page, a budget's category, search): items of one composite still group
  under a header when at least two of them are in the list. Such a header reads "2 of 7 items" and
  shows the sum of the listed items, with the full total in the meta line ("receipt −84.20"). A single
  listed item shows as a plain row with a receipt chip "🧾 Supermarket" in its meta line. An account
  filter never splits a composite, because its items share the account; it shows a paired leg only in
  the leg's own account.
- **Sorts**. In a flat list sorted by amount or title, the composite stays together at the
  position of the item that sorts first, as transfers do.

**Search.** The title search also matches the composite's name, so "supermarket" finds every item
of those receipts and the list groups them. An amount search ("84.2") also matches composites whose
total falls in the range, not only single items. Searching "soap" finds the item and shows it with
its receipt chip.

### Composite editor (screen 3)

A page of its own, `CompositeTransactionPage`, so that the 5,600-line add page stays as it is. It
uses the same building blocks as the add page: `PageFramework`, the amount header, the date
button, the account chips, tags, note, and the flush bottom button.

Top to bottom:

1. App bar: back, title "Edit Transaction" (or "Add Transaction" for a new one), ⋮ with "Merge
   Items", "Duplicate", "Exclude All Items from Budget…" and "Delete".
2. **Total**, large, coloured by sign. A tap on the total opens Enter Amount and switches Keep Total on.
   Under it, the rate line of the historical exchange rates plan, shown once for the whole composite
   and only where that plan shows it (an account in another currency, or a fixed rate): "≈ 495.00 RON ·
   1 EUR = 4.9500 RON on Mar 3, 2025" converts the total. A tap opens that plan's Exchange Rate sheet;
   Set and Use Rate of the Day write the rate to every item, because the rate is a shared field.
3. Title field (the composite's name, for example the merchant), with the same title suggestions as
   the add page. Merchant rename rules (other plan) apply here.
4. Date and time chips, the account chips, and the "Include Amount" switch, shared by all items.
5. **Items** card:
   - A header line: "Items", the counts under it ("7 items · 3 categories", plus "· 1 transfer" when
     there is one), and the "Keep Total" switch at the right (`total` is stored when on; see
     [Data model](#data-model)). When on, editing an item changes the Rest; when off, the total follows
     the items.
   - One row per item: drag handle, icon, name (or category name in grey when unnamed), then a meta
     line with the category chip when it differs from the main one, the quantity ("2 × 3.20") when
     set, and tag chips; the amount at the right. A transfer item's meta line shows
     "→ Pending reimbursements".
   - The Rest item carries a small "rest" chip. When Keep Total is on and the items do not add up, a
     "Not itemized" line shows the difference with the Rest category; amber when negative ("Items are
     0.50 more than the total").
   - Under the rows: "+ Add Item", "Scan Receipt".
6. Tags (shared): adding a tag here adds it to every item; removing removes it from every item. An
   item can carry extra tags of its own, set in its sheet. The card shows the tags that every item has.
7. Note (shared, stored on the composite), with the attachment button. An attachment link goes into
   the composite's note.
8. Bottom button: "Save Changes" / "Add Transaction". It is disabled with a reason while an expense or
   income item has no category, while a transfer item has no account or names the composite's own
   account ("A transfer item can't go to the receipt's own account"), or while Keep Total is on and the
   difference is negative.

Back with unsaved changes shows the existing discard popup.

### Item sheet (screens 4, 15)

A bottom sheet over the editor, titled "Edit Item" or "Add Item":

- Name field with title suggestions; choosing a suggestion sets its category, as on the add page.
- **Kind**: a segmented control "Expense / Income / Transfer". An income item inside an expense
  receipt (a discount or a voucher) counts against the receipt; see
  [linked-transactions.md](linked-transactions.md) for the counting rule.
- **Expense and Income** (screen 4):
  - A row "Quantity × Unit price = Amount". Quantity has a unit menu (pcs, kg, g, l, ml; pcs is stored
    as no unit). Editing Quantity or Unit price sets Amount to quantity × unit price, rounded to the
    account's decimals. Editing Amount while a quantity is set keeps the quantity and sets Unit price to
    amount ÷ quantity. Clearing Quantity clears Unit price, and the row shows Amount alone. Tapping
    Amount opens Enter Amount with the keypad.
  - With Keep Total on, the Rest absorbs whatever the item's amount changes by. Keep Total never
    changes a quantity or a unit price, and the Rest item shows no quantity fields: setting one on it
    makes it an ordinary item, and the next unnamed item without a quantity, or a Not itemized line,
    becomes the Rest.
  - Category chips (the same `SelectCategory` grid as the add page, with "Edit Categories"), then
    subcategory chips for the chosen category.
  - Item note, item tags, goal, "Exclude from Budgets" (per item), and the "Linked To" row of linked
    transactions.
- **Transfer** (screen 15):
  - A segmented control "To / From" and the amount. "To" (the default) means money leaves the
    composite's account: the item is negative and the leg positive.
  - Account chips: every account except the composite's own and archived ones.
  - The other side, as a line under the chips: "Pending reimbursements receives +135.00". When the
    accounts use different currencies, the line shows the converted amount and the rate, ending in a
    blue "Edit" link that opens Enter Amount for the leg's amount, as the transfer page does
    (`buildBalanceTransferLegs`, `defaultTransferRate`). Editing it fixes the transfer's own rate.
  - Item note and item tags. A transfer item has no category, quantity, goal, budget exclusions or
    link: it is a Balance Correction row, which Summary and budgets leave out.
- Buttons: "Delete Item" and "Done". Done with Keep Total on shows the Rest's new amount in a snackbar
  line ("Rest: −72.20").

### Splitting an existing transaction (screens 5, 6, 16, 17)

- "Split into Items" lives in three places, all calling the same `canSplit(t)`:
  - the add page (edit mode), as a button in the More Options section next to the attachments button
    (screen 5);
  - a swipe action on the transaction's row (screen 16);
  - the selection bar's ⋮ menu after a long-press, when exactly one splittable transaction is selected
    (screen 17).
- `canSplit` refuses transfers (category "0"), loans, credit/debt and repeating types, and
  transactions that are already items. The (+) sheet makes new transactions and has no Split; its
  "Scan Receipt" chip starts a new composite.
- Split saves nothing yet. It opens the composite editor with:
  - total = the transaction's amount, Keep Total on;
  - title, note, date, account, include-amount and tags taken from the transaction;
  - no items, and a "Not itemized" line for the full amount in the transaction's category (screen 6).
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

⋮ → "Merge Items" asks "Merge 6 items into one transaction?" with the resulting category picker
preset to the largest item's category. The Rest item, or else the first expense or income item,
survives: it takes the sum of the expense and income items, the composite's name and note, and the
chosen category; its quantity and unit price are cleared. The other expense and income items and the
composite row are deleted with delete logs. Tags of all items are kept on the surviving row.

Transfer items do not merge into it. Each one becomes a stand-alone transfer leg: it loses
`composite_fk`, takes the composite's name when it has none, and keeps its paired leg. The popup says
so: "The transfer to Pending reimbursements (−135.00) stays a separate transfer." A composite of only
transfer items has no Merge Items.

### Deleting

- Delete on the editor: "Delete transaction with 6 items?" Deletes all items, the paired legs of
  transfer items, and the composite. The popup names each leg it deletes ("and +135.00 in Pending
  reimbursements").
- Delete from the selection bar with only some items of a composite selected: "Delete 2 items of
  Supermarket? Its total becomes −65.00." With Keep Total on and a Rest item in the composite, the popup
  offers "Move to Rest" instead, which keeps the total; without a Rest, the stored total becomes the new
  sum. A selected transfer item takes its paired leg with it.
- Deleting a paired leg, from its own account's list or the selection bar, deletes its transfer item
  too, after a popup that shows both rows: "This is the other side of an item of Bistro. Delete both?"
  with "Delete Both" and "Cancel". A leg is never deleted alone, so no transfer item points to nothing.
- When a deletion leaves one item, the composite dissolves: the last item takes the composite's name
  and note and loses `composite_fk`. A last transfer item becomes a plain transfer leg with its pair.
  When a deletion leaves none, the composite row goes too.
- Deleting a category that items use goes through the existing delete-category flow. Its popup gains
  a line "Includes 3 items of receipts; their receipts' totals will change", so the user can move them
  to another category first.

### Receipt scan (screens 7, 8, 12, 13)

Depends on the Intelligence settings: the Gemini key in platform secure storage, never in the
settings JSON or backups ([storage-format.md §1](../storage-format.md#1-where-everything-lives)),
the model choice, and the "share category names" switch. Gemini runs only on the user's request: a scan
starts when the user taps a scan button, nothing is sent in the background, and a failed request is
not retried on its own. Cashcaval is distributed as a closed beta to a small group of testers, not on
Google Play for now; each user brings their own Gemini key.

Entry points: "Scan Receipt" in the composite editor's Items card, on the add page (a scan icon at the
end of the "Add attachment" row), and in the (+) sheet (a scan icon in the Transaction row's header,
next to the pin). From a new add page and the (+) sheet it starts a new composite. From the add page
of a transaction that can be split, it saves the page and splits the transaction, and the scan fills
its items. In the editor, a scan replaces the items already there once the user agrees.

Flow:

1. Pick one to three photos (camera, gallery or file). Long receipts can be photographed in parts. The
   camera takes one photo per scan; the gallery and the file picker take up to three. A PDF receipt is
   sent as it is.
2. **Ask Gemini** sheet (screen 12): what will be sent (the photos, Cashcaval's instructions, and the
   category names when "Share category names" is on, switchable here), the model, and the privacy
   line "With a free-tier key, Google may use what you send to improve its products, and Google's
   human reviewers may read it." Photos are sent resized to 1600 px on the long side, with their EXIF data
   (location, device) removed. A blue "See prompt" link ends the privacy line. Buttons: "Cancel" and
   "Send". A check box "Don't ask again for receipts" turns the sheet off; Intelligence settings turn it
   back on.
   - **Prompt Preview** (screen 13) shows the exact request: the instructions text, the data part
     (category names), the attachments with their file names and the size they are sent at, and the
     response format. A Copy button copies the text parts. The preview renders the same request
     object that Send serializes, so it cannot differ from what is sent.
   - When the sheet is off, a scan sends as soon as the photos are picked; the review page's ⋮ →
     "Show Prompt" still shows the request that was sent.
3. "Reading receipt…" with a progress indicator and Cancel. Nothing leaves the device except what the
   sheet listed.
4. **Review Receipt** page (screen 7):
   - App bar: back, title, ⋮ with "Keep Discounts as Separate Lines" and "Show Prompt".
   - Header card: merchant (becomes the title), date and time read from the receipt (editable;
     default to the existing transaction's date when scanning into one), the account, and the check
     line: "Items 84.20 = receipt total 84.20 ✓".
   - A segmented control: "Every line" / "By category" (`receiptScanDetail`). "By category" folds the
     lines into one item per category, named after the category, and keeps the line texts in the
     item's note.
   - The lines, each with its suggested category as a chip and, when the receipt prints one, its
     quantity and unit price ("2 × 3.20"). Line names carry only the text ("MILK 1.5% 1L"). A quantity
     of one piece is stored as no quantity. Lines whose category came from a weak guess, or whose
     amount was hard to read, get an amber dot; so does a line whose printed amount differs from
     quantity × unit price by more than one cent, in which case the printed amount wins. Tap a line
     to edit it in the item sheet.
   - Discount lines merge into the line above by default, with the discount shown under it
     ("Cheese 14.90, discount −2.00"). The saved item keeps the net amount, and its note keeps the
     printed amount and the discount ("14.90 RON, discount −2.00 RON"); a share of a receipt
     discount taken In the Lines gets the same note. By Category lists each line text in the note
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
     category they take the category the scan suggests, and the review page makes linked transactions'
     one-time offer to create it (`depositsCategoryOffered`).
   - VAT summary lines and payment lines are left out by the prompt; they repeat amounts already
     counted.
   - Switch "Attach the photo": uploads the photos through the existing attachment flow and puts
     their links in the composite's note. Each scan starts from "Attach Receipt Photos" in Gemini
     settings (`receiptScanAttachPhoto`, default on); the switch changes that scan only.
   - Buttons: "Rescan" and "Use Items".
5. "Use Items" returns to the composite editor with the items filled in. Nothing is saved until the
   user saves the editor; the photos upload on that save.

States (screen 8):

- **Total mismatch.** The lines add up to 83.70 and the receipt says 84.20: "0.50 not itemized" in
  amber, kept as a Not itemized line in the Rest category. When scanning into an existing transaction,
  that transaction's amount is the locked total and the difference to it shows the same way.
- **Currency mismatch.** The receipt is in EUR, the account in RON (paid abroad by card): "Receipt in
  EUR, account in RON." Option "Scale items to the charged total" multiplies every line by charged ÷
  receipt total, so the items add up to the bank charge, and drops the unit prices, which stay in EUR
  in the line's note. Otherwise the amounts are taken as they are.
- **No key or no network:** the scan buttons open the Intelligence settings or show the error; the
  editor stays usable by hand.
- **Unreadable photo:** "Couldn't read a receipt in this photo" with Rescan.

Categories: with "Share Category Names" on (a switch on the Ask Gemini sheet), the prompt lists the
user's category names with short keys ("c1: Groceries", "c1.1: Groceries › Fruit"), and the model
returns a key per line. Each line's category comes from, in order: an associated title equal to the line
text; the model's key; an associated title found inside the line text; and else the transaction's or
the last-used category, which the review marks as a guess. When the user corrects a line's category in
review, Cashcaval adds an associated title for that line text (`addAssociatedTitles`), so the next scan gets
it right without sending names. A correction survives "Keep Discounts as Separate Lines"; other edits
to a line are read again from the scan when that setting changes.

Layouts the prompt covers, each checked on real receipts: the quantity, unit price and amount on the
line above or below the name, or inline; a count column before the name; names that wrap onto a second
line; weights ("0.836 KG X 32.90"); a correction that cancels an earlier line; amounts with decimal
commas and thousands separators; a pre-bill with a table of suggested tips; and a card slip or an
invoice without product lines, which becomes one line. Subtotals, VAT summaries, payment lines, points,
tip suggestions and savings summaries are left out. The merchant is the place's own name, not the group
that runs it. A correction comes back as a line of kind "correction", and the parser removes one earlier
line it cancels: the latest item with the same amount, one with the same text first, or else it lowers
an item with the same text and more pieces. A correction that matches nothing becomes a discount on the
whole receipt. Lines without a name of their own keep an empty name, and the prompt asks never to make
up a name, an amount or a total, so a photo of part of a receipt shows its gap. A quantity printed without a unit price gets one from the amount. An answer that writes a
category as "c9: Home" keeps the key; with names shared, the response schema lists the keys as an
enum.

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
- "Exclude from budget" is per item. The editor's ⋮ has "Exclude All Items from Budget…" for the
  common case.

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
- The selection total in the app bar sums the selected rows, as now.

### Backup, CSV and Export to Cashew

- Cashcaval's backup keeps everything: composites stay composites, with their transfer items, legs and
  quantities.
- Cashcaval's CSV export writes one row per item and per paired leg, with the item's own name in `title`,
  and composite columns at the end. Cashcaval's CSV import rebuilds composites from them. Neither has to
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

`CompositeTransaction` is index 13, the next free one after K0's types.

Settings keys (`struct/defaultPreferences.dart`):

| Key | Default | Meaning |
|---|---|---|
| `compositeItemsExpanded` | `false` | Lists show composites expanded |
| `receiptScanDetail` | `"lines"` | `"lines"` or `"categories"` in the review step |
| `receiptScanMergeDiscounts` | `true` | Discount lines merge into the line above |
| `receiptScanAttachPhoto` | `true` | How the review step's "Attach the photo" switch starts; "Attach Receipt Photos" in Gemini settings |
| `receiptScanShareCategories` | `true` | The Ask Gemini sheet's "Share Category Names" switch; holds the last choice |
| `receiptScanReceiptDiscounts` | `"lines"` | A discount on the whole receipt: spread over the lines (`"lines"`) or one item per category (`"categories"`) |

The Deposits offer's key, `depositsCategoryOffered`, belongs to linked transactions.

### Invariants

Kept by `struct/compositeTransactions.dart`, which is the only code that writes items and paired legs:

1. Every item of a composite has the same `wallet_fk`, `date_created`, `paid`, `skip_paid`,
   `method_added`, `exchange_rate`, `exchange_rate_currency` and `exchange_rate_origin` (the fixed
   rate, the currency it converts to, and `FixedRateOrigin { user, statement }`, from the historical
   exchange rates plan).
2. Items have `type`, `reoccurrence`, `period_length`, `end_date` and `objective_loan_fk` null (no
   loans or repeating items).
3. An expense or income item has a category other than "0" and `paired_transaction_fk` null. A
   transfer item has category "0", no subcategory, no quantity, and `paired_transaction_fk` naming its
   paired leg.
4. A paired leg is a row in another account with category "0", the opposite sign, the same
   `date_created` and `paid` as its item, and `composite_fk`, `paired_transaction_fk` and the quantity
   columns null. When both accounts use one currency, the leg's amount is the item's amount negated;
   otherwise the leg keeps its own amount, which carries the transfer's rate. The item always holds
   the link, whichever way the money moves.
5. A composite has at least two items. With one left it dissolves; with none it is deleted.
6. `composite_order` runs 0…n−1 without gaps within a composite.
7. One save writes the composite row, all changed items and their paired legs with the same
   `date_time_modified`, inside one database transaction.
8. When `total` is not null, the items add up to it, except while the editor shows a negative
   difference, which blocks saving.
9. `quantity` and `unit_price` are both null or both set, with quantity above 0 and unit price at
   least 0. `quantity_unit` is null when `quantity` is null.

The composite logic writes rows itself. It does the category bookkeeping of `createOrUpdateTransaction`
for each row, but not that function's rule that moves category "0" rows to second :30 or :31 (which
orders a stand-alone transfer's legs): a transfer item keeps the composite's date, and its leg gets the
same date.

`repairComposites(db)` restores 1–6 after a sync merge or an import, because another device, or code
outside the composite logic, can break them (one device moves the date while another adds an item). It:

- takes the shared fields from the most recently modified item of each composite and copies them to
  the others, and `date_created` and `paid` to the paired legs, with a fresh `date_time_modified`;
- fixes a paired leg's sign, and, when both accounts use one currency, its amount;
- clears `composite_fk` on items whose composite row is missing (the item becomes a plain transaction
  titled with its own name, or a plain transfer leg);
- leaves a transfer item whose leg is missing as it is; the editor shows it amber, "Other side
  missing", with a "Choose Account" row that creates the leg again;
- dissolves composites with one item and deletes composites with none;
- renumbers `composite_order`;
- returns whether it changed anything, so sync knows to upload.

A leg whose transfer item was deleted holds no link, so it stays as a plain Balance Correction row, as
a transfer leg whose partner was deleted does today. Both devices run the same repair on the same
merged data, so they converge.

### Schema version and migration

- Composites are Cashcaval version 1002, after K0 (1000) and historical exchange rates (1001).
- `schemaVersionGlobal = 1002`. `newestCashewSchemaVersion` stays 49, so `databaseFileProblem`
  accepts Cashew files up to 49 and Cashcaval files up to 1002, and refuses 50–999.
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

  A Cashew file at 49 runs the rates step's 49 → 1000 first, then this step.
- The first Cashcaval schema also sets `PRAGMA application_id` on every open, so Cashcaval's files are told
  apart from Cashew's ([storage-format.md §2.5](../storage-format.md#25-cashcavals-schema-versions)). That belongs
  to the shared step K0 below.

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
  `quantity`, `unit`, `unit price`. A leg row carries its item's `composite id` and `item order`.
  Cashcaval's CSV import rebuilds composites, transfer items and their pairing from these columns, so
  composites round-trip through CSV. The format only has to suit Cashcaval.
- **Export to Cashew** (shared step K0, a separate action under Import & Export, not the backup): on a
  snapshot, the composite transform runs before the Cashcaval columns are dropped:
  - each item's name becomes "<composite name>: <item name>", or the composite name for an unnamed
    item; a quantity, when set, is appended ("Supermarket: Milk 2 × 3.20"); cut to 250 characters;
  - the composite's note is appended to the note of the item with order 0, cut to 500 characters;
  - transfer items stay Balance Correction rows paired with their legs, so Cashew shows them as
    transfers;
  - then `composite_transactions` is dropped and `transactions` is rebuilt without the five Cashcaval
    columns.

  Cashew then shows each item as its own transaction at the same time, with correct categories and
  totals. The grouping and quantities are lost; this is why the export is a separate action.

### Sync

- Register the table in `syncedTables` (`struct/sharedSync.dart`):

  ```dart
  SyncedTable("composite_transactions", "composite_pk",
      UpdateLogType.CompositeTransaction, DeleteLogType.CompositeTransaction),
  ```

- Items and paired legs sync as transaction rows, with their tags, as today. `composite_fk`,
  `composite_order`, the quantity columns and `paired_transaction_fk` travel with the row because the
  merge maps whole rows (`table.map(row)`).
- `processSyncLogs` still has one hand-written branch per log type. New tables need a generic
  merge; step K0 makes `processSyncLogs` handle any registered table through its `TableInfo` and
  primary key column, so this table and the other plans' tables need no new branches.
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

- **External accounts** (other plan). A mapping names a Cashcaval entry through `CashcavalEntryRef`: a plain
  transaction or a composite. This plan provides, in `struct/compositeTransactions.dart`:
  - `class CashcavalEntryRef { String? transactionPk; String? compositePk; }`, with `resolveEntry(db, ref)`
    returning the entry's date, account, total and display name;
  - `entryRefOf(Transaction t)`: the composite when `t.compositeFk` is set, else the transaction, so
    items are never candidates on their own;
  - callbacks for the mapping store: `onSplit(transactionPk, compositePk)` after a split,
    `onMerge(compositePk, transactionPk)` after a merge, `onDeleted(ref)` after a deletion. The
    external plan moves its mappings in them;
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
- **Merchant rename rules** (other plan) apply to the composite's name, the same way they apply to a
  plain transaction's title. Receipt scan passes the merchant through them.
- **Linked transactions** (other plan). An expense or income item can be the target of a link (refund,
  cashback, reimbursement) or carry one. Unlinked income items inside an expense receipt (discounts,
  vouchers) count against the receipt in their category. Transfer items and paired legs carry no link. Deposits use
  no link: deposit and deposit refund lines are expense and income items in the Deposits category,
  with no pools, allocations or write-offs.
- **Historical exchange rates** (milestones FX1–FX8, before this plan). `exchange_rate`,
  `exchange_rate_currency` and `exchange_rate_origin` are shared fields of a composite (invariant 1).
  C2 extends that plan's writers so a write to one item covers every item: `setFixedRate` (the one
  writer of the three columns) and `applyStatementRate` and `clearStatementRate` (the statement path
  that external accounts call). For a composite, `applyStatementRate` checks the booked amount against
  the composite's total and writes the one rate to every item. The rate line in the composite editor is
  this plan's (C5); the rates plan's FX6 covers the add page only. A paired leg is not an item: it
  keeps its own amount and rate columns, as a transfer's legs do.

## Code plan

Each milestone is one reviewable change with its tests. Test helpers: the in-memory
`FinanceDatabase(NativeDatabase.memory())` pattern of `test/shared_sync_test.dart` and
`test/balance_transfer_test.dart`, and `test/helpers/widget_harness.dart` for widgets.

### K0 — Cashcaval schema plumbing (shared)

Shared with the other Cashcaval features; whichever lands first does it.

- `database/tables.dart`: `PRAGMA application_id` in `beforeOpen`; `databaseFileProblem` unchanged in
  shape, tested at 49, 50, 999, 1000 and current+1.
- `struct/sharedSync.dart` and `processSyncLogs`: a generic branch that deletes and upserts any
  registered table by name and primary key column. The existing per-type branches stay for
  transactions (tags) and tags (no modified time); the others can move to the generic branch.
- `widgets/exportToCashew.dart` (new): takes a snapshot (`getCurrentDBFileInfo`), opens it with
  `sqlite3`, runs the registered per-feature transforms, rebuilds the Cashew tables that gained Cashcaval
  columns from v49 DDL constants, drops Cashcaval tables, sets `user_version = 49`, clears
  `application_id`, and saves the file as `cashew-<date>.sql`. An "Export to Cashew" entry under
  Import & Export, with a popup that names what is lost.
- Backup and sync: milestones B1–B5 of [backup-and-sync.md](backup-and-sync.md#5-code-plan-part-of-k0).
  Custom currencies, custom rates and pinned transactions move into synced tables, and scanner
  templates join sync. Cloud backups move to a visible folder with tiered retention. Safety snapshots
  come before risky steps, and a banner warns when cloud backups stop. Its tables take K0's schema
  version.
- `struct/cashewAttachments.dart` (new) and an Android bridge: access to the Drive files of
  attachments imported from Cashew. Cashew uploads each attachment with `drive.file` into a My Drive
  folder named "Cashew" and appends its `webViewLink` to the note. Cashcaval's Cloud project did not create
  those files, so Drive answers 404 for them: the link still opens in a browser, but the photo button
  next to it fails. A file the user picks in the Google Picker joins the files `drive.file` covers, so
  Cashcaval needs no broader Drive scope.
  - `driveFileIdsInNotes(notes)`: the file IDs of the Drive links in all transaction notes, each
    once. `unreadableDriveFiles(ids, canRead)` with `driveReadCheck`: `files.get(id, $fields: "id")`
    for each ID; a 404 means not granted.
  - Android: `DrivePicker.kt` on the method channel `me.cvjd.cashcaval/drive_picker`. It builds an
    `AuthorizationRequest` for `drive.file` with `addResourceParameter` for `PICKER_OAUTH_TRIGGER`,
    `PICKER_ALLOW_MULTIPLE` and `PICKER_FILE_IDS` (the unreadable IDs), opts out of the other granted
    scopes and asks for consent. `google_sign_in` does not pass these parameters. The result's
    `picked_file_ids` lists the files granted. The IDs go in batches of 50 per picker.
  - Web: the JavaScript Picker with a `DocsView` filtered to the same IDs and multi-select on. It
    takes the user's access token, a browser API key and the project number as app ID. It follows once
    the key exists; until then the web build hides the action.
  - Entry points: "Cashew attachments" under Import & Export, which finds the unreadable links and
    opens the picker; the photo button of a link that returns 404, which opens the picker for that
    one file; and an offer at the first startup after a Cashew import.
  - The offer: importing a data file sets the device setting `cashewAttachmentsOfferPending` to
    whether the file is Cashew's (schema version below 1000). Restores keep the device's value. The
    first startup after the restart clears it, and on Android shows a popup when notes link Drive files.
    The popup names how many files are linked and that the same action stays under Import & Export.
    Give Access runs the "Cashew attachments" flow; Not Now closes it, and it does not come back. That
    startup leaves the changelog, the rating popup, the Cashew support dialog and the backup reminder
    for the next one.
  - The files stay where they are, and notes keep their links. Cashcaval's own uploads keep going to its
    "Cashcaval" folder.
  - Tried on Android with two attachments that Cashew uploaded: the picker opens filtered to exactly
    the given IDs, shows its own consent for "the files you're about to pick", returns both IDs, and
    Cashcaval then downloads the files. Still open: whether picking the "Cashew" folder grants the files
    in it, how many IDs one picker accepts (the batches of 50 are a guess), and whether a grant made
    through the web client also covers the Android client.
- Tests: `test/cashew_export_test.dart`: the rebuilt tables match `drift_schema_v49.json` with the
  `describeSchema` helper of `test/migration_test.dart`; a Cashew v49 fixture survives import → Export
  to Cashew with equal rows (extends `test/round_trip_test.dart`). `shared_sync_test`: a dummy
  registered table merges and applies delete logs through the generic branch.
  `test/cashew_attachments_test.dart`: IDs from Cashew's `webViewLink` form
  (`/file/d/<id>/view?usp=drivesdk`), duplicates and links that are not Drive's; the access check
  against a fake Drive client (200 kept, 404 listed, other errors reported and not counted as
  missing). `test/cashew_attachments_offer_test.dart`: Cashew files told apart by schema version, the
  offer setting kept through a restore, the offer shown once with the count of linked files, Give
  Access and Not Now, no offer without links or without the picker, and the popup at text scale 1.0
  and 1.3 on a 360 dp screen.

### C1 — Schema 1002

- `CompositeTransactions`, `CompositeSource`, the five columns, the index, the log types.
- Migration `from1001To1002`, dumps and regenerated schema code.
- Tests: `test/migration_test.dart` gains 1001 → 1002 and 49 → 1002 (and every older version → 1002)
  with data kept; a fresh 1002 database equals the dump. `round_trip_test`: a v49 file imports and its rows are
  unchanged.

### C2 — Composite logic, no UI

New `struct/compositeTransactions.dart`:

- `CompositeDraft` and `CompositeItemDraft` (plain classes the editor edits). An item draft has a
  kind (expense, income, transfer), and for a transfer the target account, the direction and the leg's
  amount; for expense and income, the optional quantity, unit and unit price.
- Pure functions: `restAmount(total, items)`, `applyKeepTotal(draft, changedIndex)`,
  `applyQuantity(item, {quantity, unitPrice, amount, decimals})`, `draftFromTransaction(t)` (split),
  `foldByCategory(lines)`, `sharedTags(items)`, `canSplit(t)`, `legAmount(item, rate, decimals)`.
- Database functions, each in one `database.transaction`: `saveComposite(draft)` (creates or updates
  the header, the items and the paired legs, deletes removed items and their legs with delete logs,
  stamps one modified time, runs the category bookkeeping of `createOrUpdateTransaction` per row),
  `mergeComposite(pk, categoryPk)`, `deleteComposite(pk)`, `deleteItems(pks, {moveToRest})` (a leg's
  pk deletes its item), `repairComposites()`, and the external-accounts interface above.
- `struct/exchangeRateHistory.dart`: `setFixedRate`, `applyStatementRate` and `clearStatementRate`
  write the three rate columns to every item when the row they get is an item; the statement path
  compares the booked amount with the composite's total.
- `watchAllCompositesIndexed()` in `tables.dart`: one query of headers plus
  `SELECT composite_fk, SUM(amount), COUNT(*) … GROUP BY composite_fk`, and the legs of transfer items
  by leg pk, as `AllComposites` (name, total, item count, category pks by composite, item by leg),
  provided like `AllTags` (`WatchAllComposites` in `widgets/watchAllWallets.dart`).
- Tests, `test/composite_transactions_test.dart`:
  - unit: rest amounts with locked and unlocked totals; split keeps the original pk as the rest;
    folding by category; income items; quantity × unit price with rounding, an amount typed over a
    quantity, Keep Total after a quantity change; leg amounts in one and two currencies.
  - in-memory database: save, edit and delete; the invariants after each; merge keeps tags and the
    surviving pk; deleting down to one item dissolves the composite; budget and category totals of the
    supermarket example through `watchTotalOfBudget` and
    `watchTotalSpentInEachCategoryInTimeRangeFromCategories`.
  - rates: `setFixedRate` on one item sets the three columns on every item; `applyStatementRate` on a
    composite of a EUR account compares the booked amount with the total, writes one rate to every
    item, and returns `keptUserRate` when any item carries a user rate; a new item takes the
    composite's rate; `repairComposites` copies a rate that diverged after a sync.
  - transfer items: saving the dinner example creates a leg of +135.00 in Pending reimbursements with
    the composite's date; Restaurants totals 45.00 and the transfer counts in no category or budget;
    both account balances move; editing the item's amount updates the leg, and a cross-currency leg
    scales by the same factor; moving the composite's date moves the leg; deleting the item, the
    composite or the leg deletes both rows; merging leaves the transfer item and its leg as a
    stand-alone transfer; dissolving down to a transfer item leaves a plain transfer; a transfer item to
    the composite's own account is refused.
  - `repairComposites` fixes a diverged date, a missing header, a gap in the order, a leg with a
    drifted date or sign, and leaves a transfer item with a missing leg in place.

### C3 — Sync

- Register the table; call `repairComposites` after the merge in `SharedSync.run`.
- Tests in `test/shared_sync_test.dart`: two devices, one splits, the other syncs and sees the
  composite; one moves the date while the other adds an item, both converge after two syncs; a deleted
  composite deletes its items and paired legs on the other device; a transfer item added on one device
  arrives with its leg on the other.

### C4 — Lists

- `struct/transferPairs.dart` grows into `struct/listGrouping.dart`: `groupListEntries` returns, per
  entry, a role (`single`, `transferFirst`, `transferSecond`, `compositeHeader`, `compositeItem`,
  `compositeLeg`) and the group it belongs to. A transfer item and its leg are never grouped as a
  transfer pair; the leg follows its composite's group when both are listed. Transfer behaviour and its
  tests stay unchanged.
- `widgets/transactionEntry/compositeHeader.dart` (new): the header row, built like
  `TransferPairHeader`, with the chevron and the "N of M items" variant.
- `widgets/transactionEntries.dart`: run each day group through `groupListEntries`; keep keys stable
  (a header is keyed by its composite pk, items by their own pk); collapsed items are not built.
  `TransactionEntry.transferLegRow` becomes `nestedRow`. A tap on a leg opens the composite editor with
  its item's sheet.
- The receipt chip in `TransactionEntry`'s meta line, for a lone item and for a leg ("🧾 Bistro · Card");
  the "→ account" chip on transfer item rows.
- The swipe action: `widgets/transactionEntry/swipeToSplit.dart` (new), wrapping rows that `canSplit`
  accepts, with a horizontal-drag threshold that leaves vertical scrolling, the edge back gesture and
  `SwipeToSelectTransactions` alone.
- "Split into Items" in the selection bar's menu (`widgets/selectedTransactionsAppBar.dart`) when one
  splittable transaction is selected.
- `compositeItemsExpanded` in the List Layout sheet (`widgets/transactionsListLayoutSheet.dart`).
- Search: `onlyShowTransactionBasedOnSearchQuery` adds
  `tbl.compositeFk.isInQuery(<composites whose name matches>)` and the total-amount match.
- Tests: `test/list_grouping_test.dart` (grouping with filters that leave one, two or all items;
  order stays at the first item; a leg after its composite in an all-accounts list and alone in its
  account's list; transfers unchanged); widget tests for the header (collapsed, expanded, partial), a
  transfer item row, the swipe (reveals Split on a plain row, does not move on a transfer, an item or a
  header, leaves a vertical drag to the list), and the selection menu entry; in-memory search test for
  name and total matches.

### C5 — Composite editor and item sheet

- `pages/compositeTransactionPage.dart` (new) and `widgets/compositeItemSheet.dart` (new), with the
  kind control, the quantity row and the transfer account picker.
- "Split into Items" in `pages/addTransactionPage.dart` (More Options), pushing the editor with
  `draftFromTransaction`; the swipe action and the selection menu entry of C4 push the same editor.
- Taps on headers, item rows and legs open the editor (`TransactionEntries.createTransactionEntry`).
- The rate line under the composite's total and the Exchange Rate sheet from the rates plan (FX6
  builds them for the add page), acting on the whole composite.
- Translations (en, ro) for the new labels.
- Tests: widget tests for the editor with a fake draft: the Not itemized line and its amber state,
  Keep Total on and off, save disabled with each reason, reorder; the item sheet: switching to
  Transfer hides categories and quantity and asks for an account, the account chips leave out the
  composite's own account, editing quantity or unit price recalculates the amount, editing the amount
  recalculates the unit price; the rate line shows once under the total of a EUR composite and its
  sheet writes to every item; the split path from a plain transaction through to `saveComposite`
  against an in-memory database, from each of the three entry points.

### C6 — Selection, bulk edit, duplicate, delete, categories

- `widgets/selectedTransactionsAppBar.dart` and `struct/bulkEdit.dart`: expand shared-field edits to
  whole composites and their legs, the notice line, Keep Total for amount edits, the transfer item and
  leg rules, duplicate rules, the partial delete popup. `deleteTransactionsPopup` and the add page's
  `checkToDeleteCloselyRelatedBalanceCorrectionTransaction` route items and legs through
  `deleteItems`.
- Delete-category popup line (`pages/addCategoryPage.dart`).
- Tests: `test/bulk_edit_test.dart` cases for partial selections, a date change that moves a leg, an
  account change refused for a transfer item, a category change that skips a transfer item; duplicate
  of a whole composite with a transfer item (a new leg), of two items (a new composite) and of one item;
  delete down to one item; deleting a leg deletes its item.

### C7 — CSV and Export to Cashew

- `widgets/exportCSV.dart` and `widgets/importCSV.dart`: the composite columns, leg rows, and the
  rebuild on import. The composite transform for K0's Export to Cashew.
- Tests: CSV rows and columns for a composite with a transfer item and quantities; a Cashcaval CSV
  export → import round trip rebuilds the same composites, items, quantities and pairs; a Cashew CSV
  still imports unchanged. Export to Cashew: names "<composite name>: <item name>" with quantities, the
  note on order 0, transfer pairs kept; Cashew's totals by category on the exported file equal Cashcaval's.

### C8 — Receipt scan

Needs the Intelligence settings and the Gemini client (build step 5 in [README.md](README.md#build-order)).

- `struct/receiptScan.dart` (new): the JSON response schema,
  `buildReceiptRequest(photos, {categories})` → `GeminiRequest` (instructions, data parts,
  attachments, schema), with the instructions from `geminiPrompt` (the built-in receipt prompt, or the
  user's own from Gemini settings › Prompts, [gemini-prompts.md](gemini-prompts.md)), `parseReceipt(json)` → `ReceiptScanResult` (merchant, date, time, currency,
  total, lines with kind, text, quantity, unit, unit price, amount, category key, confidence), and
  `draftFromReceipt(result, {existing, detail, mergeDiscounts, scaleTo, depositsCategory})`.
- Response schema sent as Gemini's `responseSchema`, with `kind` one of `item`, `discount`,
  `deposit`, `deposit_refund`, `fee`, `rounding`. Amounts as printed; discounts and deposit refunds
  negative. `deposit` and `deposit_refund` lines become expense and income items in the Deposits
  category.
- `widgets/askGeminiSheet.dart` and `pages/promptPreviewPage.dart` (new, shared with external
  accounts): the sheet lists a `GeminiRequest`'s parts; the preview renders the same object that the
  client serializes.
- `pages/receiptReviewPage.dart` (new), the scan buttons, the photo picker reuse from attachments,
  the "Attach the photo" switch that starts from `receiptScanAttachPhoto`, and the upload on
  save through `struct/uploadAttachment.dart`.
- Tests: unit tests on recorded, invented responses (a clean receipt, a mismatch, a discount, lines
  with quantities and a quantity that disagrees with its amount, a deposit and a deposit refund, EUR on
  a RON account); `draftFromReceipt` folding, scaling and the Deposits mapping with and without that
  category; widget test for the review page states and the remembered photo switch; a test that the
  preview's text equals the serialized request's text parts; a fake Gemini client that records calls
  shows none before Send. No network in tests.

### C9 — Category lists and Summary polish

- The "N of M items" header in category and budget transaction lists, the receipt total in its meta
  line. Mostly covered by C4; this step checks every page that lists transactions (Summary category,
  budget page, account page, search, calendar later), and that transfer items never appear in a
  category's list.
- Tests: widget test of a category list with a partial composite.

## Risks

- **Shared fields drift apart.** Any code path that writes `transactions` directly (bulk edit,
  upcoming-transaction functions, CSV import, app links, auto-pay, sync) can change one item's date
  or account. Mitigation: `repairComposites` after sync and import; bulk edit expands to whole
  composites; a debug assertion in `createOrUpdateTransaction` when an item or a paired leg is written
  outside `compositeTransactions.dart`.
- **Paired legs edited as plain transfers.** The add page's "Update both transfers?" path
  (`updateCloselyRelatedBalanceTransfer`) would copy a leg's date onto one item only. Mitigation: every
  tap on a leg opens the composite editor, delete and bulk edit route legs through the composite logic,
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
  Gemini sheet and the prompt preview show exactly what goes out, and nothing is sent without Send
  unless the user turned the sheet off. Attached photos go to the user's own Drive.
- **Rounding.** Folding lines by category, scaling to a charged total and quantity × unit price produce
  sums that can be one cent off; the rest absorbs it.
- **Sync of the repair.** Two devices repairing the same composite write different modified times; the
  values agree, so the next sync settles without a further change.

## Open questions

1. **Log enum index.** **Decided:** log type values are assigned in build order when each step merges,
   following [README.md](README.md#build-order); `CompositeTransaction` = 13.
2. **Schema numbers.** **Decided:** schema versions are assigned the same way, in build order when each
   step merges; composites are 1002.
3. **Interface with external accounts.** **Decided:** a mapping names a transaction or a composite
   through `CashcavalEntryRef`, with split, merge and delete callbacks.
4. **Transfer items.** **Decided:** wanted in this plan. An item can be a transfer to or from another
   Cashcaval account, paired with a leg there; friends' shares go to a pending reimbursements account, and
   loans stay for explicit, longer-term debts.
5. **Repeating composites.** **Decided:** out of scope.
6. **Counts.** **Decided:** transaction counts count items, as now.
7. **Cashew-compatible names.** **Decided:** only Export to Cashew flattens composites and writes
   "<composite name>: <item name>". Cashcaval's backup and CSV keep composites and bare item names.
8. **Quantity and unit price.** **Decided:** items get nullable `quantity`, `quantity_unit` and
   `unit_price`, which the receipt scan fills. Item price statistics over time are future work.
9. **Receipt photos.** **Decided:** attached through the existing attachment flow (Drive upload, link
   in the note); "Attach the photo" defaults to on and remembers the last choice.
10. **Where Split lives.** **Decided:** in the add page's More Options, the selection menu after a
    long-press, and a swipe action on a transaction row.

## Out of scope

- External accounts, the matching engine and its view (other plan); only the interface above is here.
- A scan button in the bill splitter.
- Natural-language entry (dropped for Cashcaval).
- Transfers, loans, credit/debt and repeating transactions as composites; repeating composites, such
  as a monthly phone bill with fixed items (decided, question 5); loans as items.
- Splitting one item across categories by percentage.
- Storing receipt photos in the database.
- Deposit tracking beyond the Deposits category: no pools, no allocation of refunds to deposits, no
  write-offs.
- Quantities on plain transactions; only items show and edit them.
- Future: statistics of an item's price over time (unit price per item name and unit across receipts),
  which the quantity columns make possible.
