# Tags and People

Implementation plan for polishing Cashcaval's tags and adding People (milestones TP1–TP7). Status:
design, not started. Docs and mockups only.

- Mockups: [mockups/tags-and-people.html](mockups/tags-and-people.html). Screens are cited as
  **TP-nn**.
- Related plans: [composite-transactions.md](composite-transactions.md) (items carry tags),
  [backup-and-sync.md](backup-and-sync.md) (safety snapshots), [external-accounts.md](external-accounts.md)
  (bank rows never parse hashtags), [merchant-rename-rules.md](merchant-rename-rules.md) (the CSV switch
  of RR-10 is the model for TP-31).
- Storage background: [../storage-format.md](../storage-format.md) (§2 tables, §2.3 schema history, §2.4
  log types, §5.3 sync).
- Decisions: [README.md](README.md#decisions). The decisions on this plan's open questions are in
  §12.
- Build order: [README.md](README.md#build-order). The plan is outside the build order (§9).

Sample data is invented: "Pebble Burger", "Harbor Grocer", "Ana", "Dan" and "Maria" do not exist.

---

## 1. Goal

Tags work today but only for a handful of them. The picker is one horizontal row of chips; with
a hundred tags the user scrolls sideways to find one. The tags page has no search, and a tag can
only be linked by tapping.

This plan:

1. Makes the tag picker of a transaction work with tens to hundreds of tags: a searchable, browsable
   list, recent and frequent tags, a clear selection and creation from the search text.
2. Reads `#tags` from the notes: typing `#kfc` in a transaction's notes links the KFC tag, and the
   user can still unselect it while the text stays.
3. Offers once to read the `#tags` of every existing note, and offers it again from the tags page. The
   `@people` of existing notes are read by the update itself, without an offer.
4. Adds People: the same idea with `@`, a separate chip row, its own table, page, filters and links,
   written so that tags and people share code but can diverge.
5. Adds one mechanism for browsing: every horizontal list of potentially many choices gets a chevron box
   at its left that opens the whole set as a searchable list. This mechanism is also the picker of tags
   and people, and the "Select account" list gains a search box.

## 2. User stories

1. A user with 130 tags opens a new transaction and taps the box at the left of the tags row. A list
   opens with a search box. They type "road", see "road trip" and "roadworks", tap one, and tap Done.
2. A user types "Lunch with the team #pebble burger" in the notes. The tag "pebble burger" is selected
   as the space after `#pebble burger` is typed, and a chip under the notes shows it.
3. The user did not want that tag on this transaction. They unselect it in the tags row. The note keeps
   its `#pebble burger`, the tag stays off, and saving the transaction remembers that.
4. The user types `#kfc`, and no such tag exists. A chip under the notes offers "Create #kfc". Nothing
   is created until they tap it.
5. The user renames a tag from "kfc" to "KFC" in its editor. Typing `#kfc` still finds it, and Cashcaval
   never rewrites the note's text.
6. After an update, a popup offers to read the `#tags` of all past notes. It shows how many
   transactions and tags would change, lets the user review them and undo the run.
7. A user types "Split with @dan and @maria". Two people are selected, in a row of their own under the
   tags row. Filters, the transaction list and the summaries know people the way they know tags.
8. A user opens the filters on a database with 34 accounts. The accounts row has a box at its left.
   It opens all accounts as a list with a search box, where several can be ticked.
9. "Select account" of a new transaction has a search box.
10. A user who exports to Cashew finds the `#` and `@` words still in the notes. Cashew has no people, and the
    export does not turn them into tags.
11. After the update, a user who wrote "@dan" in old notes finds Dan on the People page, linked to those
    transactions, without doing anything.

## 3. What exists today

- **Tables** (`database/tables.dart`): `Tags` (`tagPk`, `name`, `colour`, `iconName`, `emojiIconName`,
  `order`, `archived`, `dateCreated`, `dateTimeModified`) and `TransactionToTagLinks` (`transactionPk`,
  `tagPk`, composite key, no modification time). Cashew 6.x shows no tags in its screens; both tables exist only in its data files (schema v47–48,
  [storage-format.md](../storage-format.md) §2.2). `AllTags` is a provider of the list and of the tags of
  each transaction (`WatchAllTags`).
- **Page** (`pages/editTagsPage.dart`): a list of rows (`EditRowEntry`) with the name as `#name`, an
  archive toggle, tap to rename in a popup (`EditTagPopup`: name only), swipe or button to delete. No
  search, no count, no menu. Reached only from the More page's last tile, Tags (`morePageTags`). The Edit Data
  sheet has six tiles and none for tags.
- **Picker** (`TagPicker` in the same file): a `SelectChips` row of every non-archived tag, plus the
  selected archived ones, with an add button at its end that opens `EditTagPopup` and selects the new tag.
  It sits under the notes box in `addTransactionPage.dart`, in the composite editor
  (`compositeTransactionPage.dart`, shared tags) and in the item sheet.
- **Notes** (`TransactionNotesTextInput`): a three-line text field, an Add attachment row, and chips
  for links found in the text (`extractLinks`). The text is a plain string in `transactions.note`
  (`NOTE_LIMIT` 500). Nothing reads `#`.
- **Entries**: `UserTagChip` in `transactionEntryTag.dart` draws a tag in its colour, with its icon or emoji
  when "tag icons" is on, else as `#name`.
- **Filters** (`transactionFilters.dart`, `TransactionFiltersSelection`, used by Transactions search,
  Calendar and account details): the tags row is a `SelectChips` of all tags, multi-select. The same
  file has rows for accounts, budgets (included and excluded), goals, loans and categories, plus the
  low-cardinality rows (income or expense, transaction type, paid status, method added).
- **Account list** (`selectWalletPopup` in `editWalletsPage.dart`): the "Select account" sheet, a
  `RadioItems` list of every account with its total. No search. The add-transaction page's account row is
  a `SelectChips` that shows a chevron box (`SelectChipsAddButtonExtraWidget`, `expand_more`) at its left
  when there are more than 3 accounts and the layout is single-column; the box opens that sheet. This is
  the pattern §4.8 generalises.
- **Sync**: tags are a synced table (`syncedTables`, update log type `Tag`, delete log type `Tag` = 8).
  A transaction's tag links have no table of their own in the sync: they travel with the transaction row
  (`SyncLog.tagPks`, replaced when the transaction is newer; the transaction must be saved, which updates
  its `date_time_modified`).
- **Export to Cashew**: tags and links are tables of Cashew's file format, so they export as they are.
- **Composites**: an item is a transaction row with its own tags and note. The composite editor shows
  the tags every item has (`sharedTags`) and applies a change to all items (`setSharedTagsOf`).

### Where the horizontal chip lists are

Every `SelectChips` in the app, grouped by whether its set can grow without bound (§4.8 takes the first
two groups):

| Place | Set | Select | Today |
|---|---|---|---|
| Filter sheet | Accounts | multi | chips |
| Filter sheet | Tags | multi | chips |
| Filter sheet | Budgets included, budgets excluded | multi | chips |
| Filter sheet | Goals, loans | multi | chips |
| Filter sheet | Categories (`SelectCategory`, a horizontal strip of category icons) | multi | strip |
| Transactions list | Account chips (`AccountFilterChips`: All, then accounts) | multi | chips |
| Add transaction | Account row | single | chips, chevron box above 3 accounts |
| Add transaction | Budget, goal, loan, "exclude from budget" | single, multi for exclude | chips |
| Add transaction | Tags | multi | chips + add button |
| Amount sheet (`selectAmount.dart`) | Account row | single | chips |
| Add budget | Accounts the budget counts | multi | chips |
| Composite item sheet | Transfer account | single | chips |
| Add transaction | Subcategories of the category | single | chips (bounded by the category) |
| Elsewhere | Enum or fixed choices (type, paid status, units, link type, quantity unit, external filters, rule chips, pinned shortcuts) | single | chips |

---

## 4. UX

### 4.1 The transaction page: notes, tags, people (TP-04 … TP-12)

Under the notes box, in this order:

1. **Chips under the notes** (§4.3), only when there is something to show. They sit below the
   attachment row, so the notes box and its attachment row stay one block.
2. **The tags row.** A box with the label icon and a chevron at its left, then the selected tags
   (selection order), then the suggested tags (§6.5), then a "New tag" chip at the end. The box opens the
   tag list (§4.2). Tapping a chip toggles it. A long press opens the tag editor (as today).
3. **The people row**, the same, with the person icon in the box and "New person" at its end.

Both rows are the same widget, `BrowsableChips` (§4.8), with a different `LabelKind` (§8). Nothing else
labels the rows: the icon in the box says which is which, and the chips of a person show an `@`.

- **Empty** (TP-06): with no tags, the tags row is one outlined line, "Add a tag", that opens the list
  with an empty state. People is the same. A user who does not use people can switch the row off in
  Settings › More › People visibility; the data stays (§12, question 8).
- **A few** (TP-04, TP-05): selected chips first, then up to 8 suggestions, then the add chip. The box is
  always shown for tags and people, so that the search and creation are one tap away.
- **Text scale 1.3** (TP-12): chips keep one line with an ellipsis past 60 % of the row's width, so a long
  tag never pushes the box or the add chip out of the row.

In the build, the suggestion bar of §4.3 sits directly under the notes box instead of above the keyboard, and
the people row has no switch yet (§12, question 8). The composite editor shows the same two rows for the
tags and people that every item shares, with the composite's note parsed like a transaction's note. The
item sheet has a note of its own and its own rows: the words select for that item only. A tag or person
that one item drops stops being shared, and the composite's note that names it counts as dismissed, so the
text does not put it back on every item. The dismissals of
a composite and of its items last while the editor is open and are not stored.

### 4.2 The tag and people list (TP-13 … TP-19)

A bottom sheet, `ItemPickerSheet` (§4.8), titled "Tags" or "People". From top to bottom:

- **A search field** and, at its right, **Done**. It takes focus on opening, so a user types at once. A leading
  `#` or `@` in the field is ignored (typing `#road` searches "road").
- **Selected (3)**: the selected tags as chips with an ×, wrapped. Hidden when none.
- **Recent**: up to 8 chips (§6.5). Hidden while searching.
- **All tags (132)**: one row per tag, A–Z, sticky letter headers (names that start with a digit go under
  "0–9", and an old name that starts with a symbol under "#"). Each row has a checkbox, the tag in its colour
  with its icon or emoji, and on the right the number of transactions that use it. Archived tags are
  collapsed in a section "Archived (3)" at the end, and appear in search results with a faint "archived"
  label. Selected ones are ticked wherever they are.
- **Search** (§6.6): matches ignore case and diacritics, words that start with the text come first,
  then other substrings, with the match highlighted. The count in the header becomes "5 of 132" (TP-14).
- **No result** (TP-15): "No tag matches 'roadtrip'" and one row, "Create #roadtrip", at the top. A tap
  creates the tag with the text as typed (trimmed, inner spaces collapsed), selects it and keeps the list
  open (TP-16). If a tag already has that name, ignoring case, that tag is the first result and no create
  row shows. A name must start with a letter or a number (§6.1): when the text starts with anything else,
  no create row shows and the list says why (TP-40).
- Taps apply at once to the transaction's draft, like chips do, so the row behind the sheet already shows
  the result. **Done**, a tap outside the sheet or back all close it the same way: there is no Cancel,
  and the row and the list share one state (§4.8).
- A long press on a row opens the tag editor (TP-26).

On a wide layout the list opens as a popup with the same content.

### 4.3 Tags from the notes (TP-07 … TP-11)

**What counts** (the rules of §6.1 in short): a `#` that starts a word, followed by letters, digits,
`_` or an inner `-`. `#kfc`, `#Pebble_Burger`, `#2026trip` count. `#123`, `Order #4821`, the `#` in
`https://example.com/page#top`, `abc#def`, a lone `#` and `C#` do not.

**While typing** (TP-07): after the user types `#`, a bar above the keyboard shows up to 5 matching tags as
chips, and keeps updating with each letter. Tapping one replaces the typed `#ro` with the name as the tag
is spelled, `#road trip`, and adds a space. That is the only place where text is inserted, and it comes
from a tap, not from the parser. A tag whose name has spaces is inserted with its spaces. The user can
also keep typing and press space: the parser matches what is there (§6.2). `@` does the same for
people (TP-08). The bar is hidden when nothing matches and the user keeps typing.

**Committed tokens**: the word under the caret is never applied while it is being typed, so `#k`, `#kf`,
`#kfc` do not select a tag named "k" along the way. A token is applied when the caret leaves it (a space,
a newline or punctuation typed after it, a tap elsewhere, the field losing focus) or when a suggestion is
tapped.

A committed token that matches a tag or person is drawn in the accent colour inside the notes box (TP-09), so
the user sees what was read. A dismissed token and a token that matches nothing stay plain text.

**Chips under the notes** (TP-09, TP-10), one wrapped row, only the ones that exist:

- **Create** chips, dashed: "+ #kfc" for a `#word` that matches no tag, "+ @dan" for a person. A tap creates
  it, selects it and removes the chip. An × on the chip dismisses it for this transaction (§6.3). Nothing
  is ever created without the tap.
- **Not tagged** chips, outlined, for a token that matches a tag the user unselected on this transaction:
  "#pebble burger · off". A tap selects the tag again.
- **Archived** matches show as "#old (archived)" and need a tap, like a create chip.

**Selecting and unselecting** (TP-10): a tag that came from the text is selected like any other and shows
in the tags row. When the user unselects it there, Cashcaval records the token as dismissed for this
transaction. The note still contains `#pebble burger`, and the tag stays off. Selecting it again from the row
or the chip removes the dismissal. §6.3 has the rules for editing the note afterwards:

| The user… | Result |
|---|---|
| types `#kfc` (tag exists) | the tag is selected once the token is committed |
| deletes the `#kfc` text, and the tag came from the text and was not touched | the tag is unselected again |
| deletes the text of a tag they selected or reselected by hand | the tag stays selected |
| unselects a text tag | the token is dismissed; the note is unchanged |
| deletes a dismissed token from the note | the dismissal goes; typing it again selects the tag again |
| edits the case of a dismissed token (`#KFC` for `#kfc`) | still dismissed: the key ignores case |
| renames the tag so that the token no longer matches | the token stops being a tag; the dismissal stays until the text goes |

**Tapping a chip writes the name** (TP5). A tap on an unselected tag or person, in the row or in the sheet,
appends its name to the end of the note: `#road trip` or `@dan`, after a space unless the note is empty
or ends in white space. The next tap on the same chip takes the text out again when no edit of the note
came between, so a tap that was a slip leaves no trace. Several taps are taken out from the latest one
back, and a label whose text is not at the end keeps its text. A label that the note names already adds
nothing. Settings › More › Adding transactions has the switch "Tags and people in the note", on by
default; off, a tap changes the selection only.

**Chips.** The chips of both rows are compact: 28 dp tall with a 13 pt label, the same size as the dashed
chips under the notes. The text of an unselected chip sits 10 dp from the left and right border and 5.5 dp from the top
and bottom border. A selected chip has the same distance to the right, a check mark that starts 10 dp from the
left border, and 8 dp between the check mark and the text. The dashed, outlined and archived chips align at the left of the notes box.

**Case.** Matching ignores case. The tag editor can change the case of a name, and nothing else in the app
inserts, rewrites or normalises the case of the text the user typed. The suggestion bar inserts the tag
as spelled, from a tap. The UI has no text about case.

**Edge cases** (TP-11):

| Text | What Cashcaval does |
|---|---|
| `#road trip` with a tag "road trip" | the tag is selected: names with spaces match as a whole, the longest tag name first |
| `#road trip` with only a tag "road" | "road" is selected, and " trip" is plain text |
| `#road_trip` with a tag "road trip" | the tag is selected: `_` stands for a space in a hashtag |
| `#café`, `#日本旅行`, `#Ștefan` | letters of any script count; matching ignores case |
| `#cafe` with a tag "café" and none named "cafe" | the tag "café" is selected (the diacritics-free pass of §6.2); with two candidates, none |
| `#123`, `#1`, `Order #4821` | never a tag, and never a create chip; a tag named exactly "2026" matches `#2026` |
| `#_x`, `#-x`, `#!`, `#😀` | not a token: the first character after the sigil must be a letter or a number |
| `https://example.com/page#top` | ignored: the `#` is inside a link |
| `abc#def`, `C#`, `a@b.com` | ignored: the sigil must start a word |
| `#kfc #kfc` | one tag; the second token is the same key |
| `#kfc, #kfc.` and `(#kfc)` | the punctuation ends the token |
| a note of 500 characters with many `#` | the parser scans the text once; at most 20 distinct tags are applied and the rest show nothing |
| `#word` that is longer than 50 characters | no create chip; the text is left alone |
| two tags that differ only by case (already in the data) | the lower `order` wins; the tag editor refuses to create more |

**Where the parser runs and does not.**

| Source of a note | Parses? |
|---|---|
| The add and edit page, typed | yes, live |
| The composite editor's note | yes: tags found become shared tags of every item (TP-24) |
| An item's own note in its sheet | yes, for that item only |
| CSV import | a switch on the column screen (TP-31), linking existing tags and people only |
| Bank rows, statements, notifications, app scan, PSD2 (external accounts) | never; the text is machine text |
| Receipt scan and other Gemini output | never |
| The bulk action (§4.7) | yes, when the user runs it |

### 4.4 People (TP-19 … TP-22)

People behave as tags do, with `@`:

- **Row** under the tags row (§4.1) with `BrowsableChips<Person>`; its list is TP-19.
- **Notes**: `@dan` is matched against people the same way, with the same dismissals, create chips and
  suggestion bar. A person's name may contain spaces ("ana maria").
- **People page** (a `morePagePeople` tile next to Tags on the More page, TP-20): the tags page of §4.5 for people. TP-21 is its empty state.
  Its editor (TP-22) has the name, colour and icon or emoji, like a tag's. People have no extra fields
  yet (§8 explains where they would go).
- **In the app**: entries show people as chips with an `@` after the tags (TP-23); the filter sheet gets a People
  row (TP-32); the transaction list and the other places that group by tag gain the same for people (§4.6).
- **Number of people**: a household has tens of them. The same widgets cope with hundreds.
- **Old notes**: the update reads the `@words` of existing notes by itself (§4.7). `@` and `#` stay apart: a
  `@dan` in the notes is matched only against people, a `#dan` only against tags, and a tag that happens to
  be named "@dan" is an ordinary tag that the parser never matches.

### 4.5 The tags and people pages (TP-25, TP-26)

- **Search field** at the top, and a count: "132 tags · 3 archived".
- Rows as today: `#name`, archive toggle, delete. New: the number of transactions on each row, in the
  right column (`usage count`, §6.5).
- **More actions** (⋮ in the app bar, `CustomPopupMenuButton` as in the accounts page): *Add tag*,
  **Add tags from notes…** (§4.7), **Undo last run** (only after a run this session), *Hide
  archived* and *Sort: order, name A–Z, most used*. The People page has the same menu without the two
  note entries: its people were read by the update (§4.7).
- **Tag editor** (TP-26): name, colour, icon or emoji (as the account editor has), "Used by 31
  transactions". The name field accepts any case edit. A name equal to another tag's ignoring case, after
  trimming, is refused with "A tag with this name already exists". Existing duplicates keep working.
  A name that does not start with a letter or a number is refused with "A name starts with a letter or a
  number" (TP-41 shows it for a person), so "@dan" and "#kfc" cannot be typed into the field. The check
  runs when the name changes, so a tag that already starts with a symbol (old data) can still change its
  colour or icon.
- **Delete** asks first and says how many transactions lose the tag.

### 4.6 Where tags and people show

| Place | Tags | People |
|---|---|---|
| Transaction page | row (§4.1) | row (§4.1) |
| Composite editor and item sheet | shared tags row, per-item tags | the same, TP-24 |
| Transaction entries | chips, colour and icon as today | chips with `@`, after the tags (TP-23) |
| Filter sheet and Transactions search | row (TP-32) | row (TP-32) |
| Transactions list header | none | none |
| Summary and totals | the filter sheet's tags (`searchFilters.tagPks`) | `personPks` the same way |
| Settings › Transactions list layout | "show tag icons" (today's switch) | "show people" (`transactionEntryShowPeople`, on by default) |

"Summary" means the filter sheet that Transactions search, Calendar, account details and the all-transactions
summary page open (§12, question 15).

### 4.7 Reading the notes of past transactions (TP-27 … TP-31, TP-39)

**People are read by the update, without an offer.** The first start after the migration of §5.4 reads
every note that contains `@`, creates a person for each name found and links it to its transactions
(§6.4). Nothing is ticked or reviewed: a `@` word is a name by the user's own convention, and a wrong
person is one tap to delete on the People page. A note is never changed. When the pass added people, the
first home screen shows a snackbar once, "Added 8 people from your notes" (TP-39), which opens the People
page. A database with no `@` in its notes shows nothing.

**Tags are offered.** A `#word` may be a heading or a number sign as often as a tag, so the user decides
(§12, question 2). The offer appears in two places and runs the same code:

1. **A popup on the first start after the migration that adds the People and dismissed-hashtag tables** (§5.4), once
   per device (TP-27): "Add tags from your notes?" It runs only when the scan finds at least one
   candidate, and says how many. Buttons: *Review*, *Not now*. *Not now* does not ask again;
   the action stays in the menu.
2. **More actions › Add tags from notes…** of the tags page (TP-25).

**Preview** (TP-28), computed before anything is written:

- "Found in 141 of 2,379 transactions" (those with a `#` in the note).
- **Link to existing**: "81 transactions, 12 tags".
- **Create new**: tags that exist in no table yet and are used in at least 2 transactions, as
  rows with a tick, the name and the count. Ticked by default. "Create 5 tags."
- **Left out**: "238 marks ignored: numbers, links, words used once". A "Show"
  link lists them.
- **The effect**: "Links added: 97. Transactions changed: 90." Transactions that already have the tag do not
  count.
- Buttons: **Apply to 90 transactions** (the count follows the ticks), **Review the list**, Cancel.

**Review list** (TP-29): grouped by tag: a header with a tick, `#name`, "new" or "existing" and the
count, expandable into the transactions (title, date, account, amount, and the note with the matched
word highlighted), each with a tick. A header tick ticks the group. Unticking a transaction skips only
that one. A search field filters by tag or title.

**Apply** (TP-30a): runs in chunks with a progress bar and a Cancel (what was done stays, and Undo covers it),
then (TP-30b) a snackbar: "Added 97 links to 90 transactions. UNDO". Undo removes the links the run added and the tags
the run created, unless the user has changed those since (a renamed or otherwise used
created tag stays and is only unlinked). Tapping the snackbar undoes the run, and so does the menu item
*Undo last run* for the rest of the session.

**What the action never does:**

- change a note;
- remove a link;
- create a tag from a `#word` used once, unless the user ticks it in the review list;
- touch the transactions the user unticked;
- run in the background or without the user's tap.

**Large databases** (§6.4): both passes read only rows whose note contains `#` or `@` (a SQL filter), in chunks
of 500, so a 100,000-transaction database holds a few thousand rows in memory. The preview shows in a few
seconds; applying writes each chunk in its own database transaction and yields between chunks, so the UI
stays responsive. Before the first write of a run that changes 20 transactions or more, Cashcaval takes a
safety snapshot named `pre-tags-…` ([backup-and-sync.md](backup-and-sync.md) §4.5). Without
local backups (the web build) there is none, and the preview and the session Undo are the protection.

**Sync.** Each changed transaction gets a new `date_time_modified`, so the next sync uploads the changed
rows and their tag links. Other devices receive tags and links the usual way (§7). A second device that
migrates later finds the links already there; its popup appears only if candidates are left.

**Export to Cashew**: tag links are ordinary links (§7). People are not exported (§7.1).

### 4.8 Browsable lists: the chevron box (TP-32 … TP-37)

One mechanism covers filters, pickers and the account row.

**The box.** A 40 dp rounded box at the left of a horizontal chip list, stuck to the left edge: the list scrolls
under its right edge with a fade, as the account row does today (`extraWidgetBeforeSticky`). It holds an
`expand_more` icon (tags and people add the kind's icon before it). A tap opens `ItemPickerSheet`.

**When it shows.**

| List | Box |
|---|---|
| Tags, people (transaction page) | always |
| Accounts, budgets, goals, loans, tags, people, categories (filter sheet) | from 4 items; categories from 8 |
| Account row of the transaction page and of the amount sheet | from 4 items, in every layout (today: above 3, single column only) |
| `AccountFilterChips` (Transactions list) | from 4 accounts |
| Add budget accounts, composite item transfer account | from 4 items |
| Budget, goal, loan chips of the transaction page | from 4 items |
| Fixed choices and subcategories | never |

The count is the number of items the row offers, not the width of the screen, so a row behaves the same on
every device. One constant, `browseChipsFrom = 4`, holds it (§12, question 3).

**The sheet** (`ItemPickerSheet<T>`): a title, a search field (§4.2, §6.6), the rows, and **Done** for
multi-select. Rows are the items of the row, with the same colour, icon and long press as the chip. For a
single-select list (an account) a tap selects and closes. For a multi-select list a tap toggles at once,
the sheet stays open, and Done closes it. The header of a multi-select sheet has "Clear" and "Select all
shown" when searching, so "all accounts whose name contains 'bank'" is two taps. The rows of an account
show their total at the right, as "Select account" does today.

**One state.** The chip row and the sheet read and write the same state (the draft of the page, or
`searchFilters`) through the same callbacks, so the row behind the sheet already shows each tap. When a
multi-select sheet closes, the row scrolls to the first selected item, as `SelectChips` does on opening. Tags and
people, which can number hundreds, show selected items first (§6.5). The other lists keep their order
and scroll to the selection.

**Select account** (`selectWalletPopup`, TP-34): gains the search field. It shows from 6 accounts on, in
every place that sheet is used (the add page, transfers, the amount sheet). The other change is the
checkbox mode: nothing, it stays a single-select list.

**Filters** (TP-32, TP-33, TP-37): a row with the box keeps its chips for the first selected items and the first
unselected ones, as `SelectChips` does. "All" and "None"-type first chips (the budget row has a null item)
stay in the list as the first row.

**Categories** (TP-36): the category strip gets the box from 8 categories. In the build, the sheet lists the strip's categories flat, with the strip's selection (the nesting of subcategories is not built). The sheet lists categories with
their subcategories nested and ticks both levels with the semantics the strip has today (`selectedCategories`,
`subcategoryPks`, "no subcategory").

**Shared widget** (`lib/widgets/browsableChips.dart`), a thin shell over `SelectChips`, which keeps its
behaviour for everything else:

```dart
class BrowsableChips<T> extends StatelessWidget {
  const BrowsableChips({
    required this.items,
    required this.getKey,        // stable key of an item, for search state and the sheet
    required this.getLabel,
    required this.getSelected,
    required this.onToggle,      // multi-select: called for each tap in the row or the sheet
    this.multiSelect = true,
    this.title,                  // sheet title
    this.browseFrom = browseChipsFrom,
    this.alwaysBrowse = false,   // tags, people
    this.selectedFirst = false,  // tags, people
    this.suggested = const [],   // the most recently used, shown first in the sheet when not searching
    this.getAvatar,
    this.getEndInfo,             // right column of a sheet row: total, usage count
    this.getSearchText,          // extra text to match (defaults to the label)
    this.getSearchGroup,         // letter headers, archived sections
    this.onLongPress,
    this.onCreate,               // creates an item from search text; null hides the create row
    this.createLabel,
    this.autofocusSearch = false,
    this.leadingIcon,            // the kind's icon in the box
    this.extraWidgetAfter,
    super.key,
  });
}

// Opens the searchable list. Returns the selected keys after Done, or the chosen key for a single-select list.
Future<R?> openItemPickerSheet<T, R>(BuildContext context, ItemPickerConfig<T> config);
```

`TagPicker` becomes `LabelPicker(kind: LabelKind.tag)` built on it. `selectWalletPopup` keeps its signature
and builds `ItemPickerSheet<TransactionWallet>`.

---

## 5. Data model

### 5.1 Tables

Tags keep their table. People and the two new tables follow the pattern of `Tags` and
`TransactionToTagLinks`. Schema versions and log type values are assigned in build order when each
step merges; the numbers here are placeholders.

```dart
// Cashcaval: a person, such as "Dan", tied to transactions with "@dan". Same shape as a tag.
@DataClassName('Person')
class People extends Table {
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();
  IntColumn get order => integer()();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  TextColumn get name => text().withLength(max: NAME_LIMIT)();
  TextColumn get colour => text().withLength(max: COLOUR_LIMIT).nullable()();
  TextColumn get iconName => text().nullable()();
  TextColumn get emojiIconName => text().nullable()();
  TextColumn get personPk => text().clientDefault(() => uuid.v4())();

  @override
  Set<Column> get primaryKey => {personPk};
}

@DataClassName('TransactionToPersonLink')
class TransactionToPersonLinks extends Table {
  TextColumn get transactionPk =>
      text().nullable().references(Transactions, #transactionPk)();
  TextColumn get personPk => text().nullable().references(People, #personPk)();

  @override
  Set<Column> get primaryKey => {transactionPk, personPk};
}

enum HashtagKind { tag, person }

// Cashcaval: a `#word` or `@word` in a transaction's note that the user unselected, so the parser does
// not select it again while the text is still there.
@DataClassName('DismissedHashtag')
class TransactionDismissedHashtags extends Table {
  TextColumn get transactionPk =>
      text().references(Transactions, #transactionPk)();
  IntColumn get kind => intEnum<HashtagKind>()();
  // The folded token (§6.2): lower case, NFC, `_` read as a space, no sigil.
  TextColumn get token => text().withLength(max: NAME_LIMIT)();

  @override
  Set<Column> get primaryKey => {transactionPk, kind, token};
}
```

- **Tags** gain no column. A name's uniqueness is checked in code (case-folded), not with an index, because
  Cashew's table is unchanged and imported files may hold duplicates.
- **A local-only index** `transaction_to_tag_links_tag` on `(tag_pk, transaction_pk)` (and the same for people)
  makes usage counts, deleting a tag and the tag filter cheap on large databases. It is created by
  `createLocalIndexes`, never exported ([storage-format.md](../storage-format.md) §2.3).
- **No hit counters** and no stored usage counts: the counts are computed when a list opens (§6.5), which
  keeps machine writes out of rows the user edits.
- `DeleteLogType` and `UpdateLogType`: `Person`, appended after the last value of the earlier
  plans. People use the generic sync path (no `updateLogType`); only `DeleteLogType.Person` is needed.

### 5.2 Delete rules

- Deleting a transaction deletes its person links and dismissals as well as its tag links
  (`deleteTransaction`, `deleteTransactions`, composite deletes).
- Deleting a tag or person deletes its links, with a delete log of its own. Dismissals hold tokens, not keys,
  and stay.
- `deleteOrphanTagLinks` gains the person links and the dismissals of missing transactions.

### 5.3 Provider and DAO

- `AllPeople`, like `AllTags` (`list`, `byTransactionPk`, `forTransaction`, `activeWith`), provided by
  `WatchAllPeople` after `WatchAllTags` in the startup chain ([architecture.md](../architecture.md)).
- DAO methods per kind through the interface of §8: `watchAll`, `createOrUpdate`, `delete`,
  `getPksOfTransactions`, `setTransactionLinks`, and for both kinds `getDismissed(transactionPks)`,
  `setDismissed(transactionPk, kind, tokens)`.
- `copyTransactionLabels` gives a copy the tags, people and dismissals of its original. Duplicating one or
  several transactions uses it, and so does the next instance of a repeating transaction. A split keeps the
  tags and people on the transaction it splits.
- `setTransactionTags` and its person twin run in the same database transaction as the transaction's
  save, together with `setDismissed`.

### 5.4 The migration

The next Cashcaval schema version (here 10xx) creates `people`, `transaction_to_person_links` and
`transaction_dismissed_hashtags`, creates the local indexes, and writes two device-local flags in
SharedPreferences, outside `userSettings`: `peopleFromNotesPending` and `tagsFromNotesOfferPending`. The
schema step itself reads no notes. The offer for tags belongs to this migration, the one that adds the
People and dismissed-hashtag tables, and not to Cashew's v47–48 migration that added tags. It runs on:

- an upgrade of a Cashcaval database from a lower version;
- a Cashew file imported or restored (Cashew files migrate through v47–v49 first);
- not on a fresh install (no data), where both flags stay off;
- not on the shared file that a sync downloads. It goes through the same schema steps when it is opened, but
  only the app's own database (`isMainDatabase`) sets the flags.

**The people pass** runs when the flag `peopleFromNotesPending` is set, right after the schema step and
before the first home screen, behind the loading screen the upgrade already shows. It follows §6.4,
clears the flag only when the last chunk is written, and is safe to run twice: an interrupted pass starts
again at the next launch and adds only what is missing. The `pre-upgrade-…` safety snapshot of the
upgrade ([backup-and-sync.md](backup-and-sync.md) §4.5) is the way back.

**The tag popup** shows on the first home screen after that, when `tagsFromNotesOfferPending` is set and
the scan finds candidates, and clears the flag whichever button is tapped. A device that syncs later runs
its own migration, its own pass and its own check.

The version table of [storage-format.md](../storage-format.md) §2.5 gains a row when the step merges.

---

## 6. Algorithms

Pure Dart in `lib/struct/hashtags.dart` (tokens, folding, matching, search, the draft) and
`lib/struct/tagsFromNotes.dart` (the bulk scan). Written for both kinds from the start.

### 6.1 Finding tokens

`findHashtags(String text, String sigil)` returns the tokens in order, each with its start, its end and
the word after the sigil.

A sigil at position `i` starts a token when:

1. `i` is 0 or the character before it is whitespace, or one of `( [ { " ' “ „ « , ; :`. A letter, digit,
   `_` or `/` before it rules the token out. This drops `abc#def`, `C#`, `a@b.com` and URL fragments.
2. It is not inside a link (`extractLinks` spans, `https://…`, `www.…`).
3. The next character starts a word: a Unicode letter or digit. `_`, `-`, marks, symbols and emoji do not.

The word runs over letters, marks, digits and `_`, plus `-`, `'` and `’` between two of those. A token
ends at the first other character (space, newline, `.`, `,`, `!`, `)` and so on). A token longer than 50
characters is never offered for creation.

**Names.** A tag or person name is valid when, after trimming, it is not empty, is at most `NAME_LIMIT` long
and its first character is a Unicode letter or digit (`\p{L}` or `\p{Nd}`). Later characters are free. The
check, `isValidLabelName`, is the single gate of every way a name is made or changed: the editors, the
create row of the list, the create chips and the passes over old notes. Names that already exist are not
checked until the user edits the name.

Creation candidates (a "create" chip, the tag offer's new names, the people pass) need at least one letter, and
for `@` the first character must be a letter, so `@5pm` is not a person even though "5pm" would be a valid
name when typed in the editor. `#123`, `#2026` and `@5pm` give none. A word made only of digits can still
match an existing tag named exactly that.

### 6.2 Matching

Folding turns a string into its key: lower case, `_` to a space, runs
of white space collapsed and trimmed. Composed and decomposed forms of a letter differ in the key and meet in step 3. Keys have no sigil. A tag's key is `fold(name)`.

For a token at `i`, the matcher looks at the text after the sigil:

1. **Names with spaces.** Take the candidate tags whose key starts with the same first word as the text, longest
   key first. A candidate matches when the text after the sigil starts with its key (after folding that
   span) and the character after the span is not a word character. The first match wins, so
   `#road trip` takes "road trip" over "road".
2. **The single word.** If no candidate matched, fold the word of §6.1 and look for a tag with that key.
3. **Without diacritics.** If still none, strip combining marks from the word and from all keys
   and look again. One candidate: it matches. More than one: no match.
4. **Archived tags** match like the others but are never selected by the parser: they produce the
   "archived" chip of §4.3.
5. **Ties.** Two tags with the same key (data from before the editor refused duplicates): the lower `order`
   wins, then the smaller key.

The matcher indexes the tag names once per change of the tag list: a map from the first word of each key to
its keys, longest first. A note of 500 characters has at most about 100 candidate sigils, so a search is a
handful of lookups.

The matched span, folded, is the **token key** used by the dismissals.

### 6.3 The draft: selection, text and dismissals

The add and edit pages keep, per kind:

- `selected`: an ordered list of keys with a source, `manual` or `text`;
- `dismissed`: the set of token keys, loaded from the database;
- `tokens`: the committed tokens of the current note (§4.3: the one under the caret is excluded while
  typing).

On every change of the note, `reconcile(draft, text, caret)`:

1. `tokens = match(findHashtags(text))`, without the caret's token.
2. For each token with a tag T:
   - if its key is in `dismissed`, nothing;
   - else if T is archived, a chip "archived", nothing selected;
   - else if T is not selected, select it with source `text` and remember the token key.
3. For each tag with source `text` whose token key is no longer among the tokens: unselect it. A
   tag with source `manual` is never unselected by the text.
4. For each token with no tag and a valid candidate (§6.1) and no dismissal: a create chip.
5. Drop from `dismissed` every key that is no longer among the tokens (the user deleted the text).

On a tap in the row or the sheet:

- **Unselect** tag T: if a token in the text resolves to T, add its key to `dismissed`. Remove T from
  `selected`.
- **Select** tag T: add it with source `manual`, and remove from `dismissed` every key of a token that
  resolves to T.
- **Create from a chip**: insert the tag (name as the token spells it, with `_` read as a space), select
  it with source `manual`.
- **× on a create chip**: add the key to `dismissed`.

On opening a saved transaction, `selected` is its links with source `manual`, `dismissed` is loaded,
and `reconcile` runs once without selecting anything the user did not touch: tokens that match unlinked,
undismissed tags are offered by the first edit of the note, which is when the user is typing there. (A
transaction opened and saved without touching its note changes nothing.)

On save, the transaction's links become `selected` and its dismissals become `dismissed`, in one database
transaction with the transaction row. A kind that is switched off (§12, question 8) is skipped.

### 6.4 Reading old notes

One scanner serves two callers: the tag offer and the people pass of the migration.

`scanNotes(database, kind)`:

1. Select `transaction_pk, name, note, date_created, wallet_fk, amount` of transactions whose `note` contains
   the sigil of `kind` (`#` or `@`), in pages of 500 ordered by key. Composite items are rows like the others.
2. For each row, `findHashtags` and the matcher of §6.2, against the tags or the people as they are now.
   Only tokens of the sigil's own kind are read; a `@` word is never matched against tags, nor a `#` word
   against people.
3. Collect, per token key: the existing tag or person, or a candidate name, and the transactions it appears
   in. Skip links that already exist. The candidate's spelling is the one used most often, ties broken by
   the lower code point order, so two devices choose the same one.
4. Return the groups.

**The tag offer** (`kind = tag`) offers a candidate for creation when it appears in at least 2 transactions
(§12, question 2). Tokens that match nothing and appear once are counted as ignored. `applyScan(selection)`
creates the ticked tags (name as first seen, no colour, `order` after the last), then writes the ticked
links in chunks of 500 (`insertOrIgnore`), bumping each transaction's `date_time_modified` once, and
records the run's journal (links added, tags created) in memory. Cancel stops after the current chunk.

**The people pass** (`kind = person`) creates every candidate, whatever its count, and links every
transaction, without a preview. A name with spaces cannot appear in an old note, because without a known
name a `@word` ends at the first space; `@ana_maria` becomes "ana maria" (§6.1, `_` as a space). A person
created by the pass takes a key derived from its folded name (a name-based UUID in a fixed namespace) and not
a random one. Two devices that run the pass on the same notes then create the same rows, and sync merges them
instead of duplicating them. These rows carry a fixed old `date_time_modified` (2000-01-01 UTC), so when a
second device upgrades later, a rename or a deletion that the user made on the first one wins over them. A
later run of the pass links a renamed person under its new name, and leaves out a person that was deleted or
archived. The pass does not change `date_time_modified` of the transactions: each device
derives the same links itself, so a sync has nothing to reconcile, and an old device's rows are not
re-uploaded.

The scans make no write. A scan of 100,000 rows with a sigil in the SQL filter reads only those rows. Without
an index on the note, the filter is a table scan, so it runs once for the preview, and its result is kept for the apply
(no second scan) unless the data changed meanwhile. The preview scans again, with the user's ticks kept, after a
cancelled or failed run and after that run is undone, because such a run may have created tags and written some of
the links.

### 6.5 Suggested tags: recent

For the row and the sheet, once when they open:

- **Recent**: the tags that transactions use, the one on the most recently dated transaction first. The
  row and the sheet show the first 8 that are not selected.
- **Usage count** of a row: the number of links of the tag (one `GROUP BY` over the links, using the local
  index).
- **Row order** for tags and people: selected (selection order), then Recent, then the labels that no
  transaction uses, in their own order. The row shows at most 8 of the unselected ones beside the
  selection; the box opens the rest.

Related: the current code carries a note to offer tags by the selected category (`addTransactionPage.dart`).
It is out of scope here; the groups above are where it would plug in.

### 6.6 Searching a list

`searchItems(items, query, getSearchText)`:

1. `q = fold(query)` without sigil and with marks stripped; empty returns all.
2. Each item's key is the same folding of its search text.
3. Score: 3 for a key equal to `q`; 2 for a key or a word in it that starts with `q`; 1 for any substring; else
   dropped.
4. Order by score, then by the list's own order (A–Z for tags, people and accounts).
5. The result carries the match span for highlighting.

For hundreds of items this runs on every keystroke on the main isolate without noticeable delay; the keys are
computed once per list.

### 6.7 Worked examples

Tags: "pebble burger", "road trip", "road", "Groceries" (written "groceries" by the user, edited to
"Groceries"), "café" and archived "old". People: "dan", "maria".

**Example 1: typing.** The user types `Lunch #pebble burger with @dan`.
- After `#pebble`, the bar suggests "pebble burger". The user keeps typing; at the space after
  `burger` the token is committed. §6.2 step 1: the candidates starting with `pebble` are
  "pebble burger"; the text after `#` starts with it and the next character is a space. The tag is
  selected with source `text`.
- `@dan` is under the caret until the user types a space or leaves the field; then "dan" is selected.

**Example 2: a different tag with a shared start.** `#road trip to Rome` selects "road trip", not "road". `#road
works` selects "road", and " works" is text.

**Example 3: dismissal.** The user has `#pebble burger` in the note and unselects the tag in the row. The
key `pebble burger` goes into `dismissed`. They fix a typo elsewhere in the note: `reconcile` skips the
token, the tag stays off. They delete the words `#pebble burger` and save: the dismissal is dropped
(step 5), nothing is stored. Next week they type `#pebble burger` again, and it selects the tag.

**Example 4: manual beats text.** The user taps "pebble burger" in the row (source `manual`) and also writes
`#pebble burger`. They delete the text. The tag stays selected, because the text did not select it.

**Example 5: create.** `#kfc` matches no tag. A chip "+ #kfc" shows. The user taps it. "kfc" is created,
selected (source `manual`) and the chip goes. Later the user edits the tag to "KFC": `#kfc` still matches it
(case folding), and the note's text is not changed.

**Example 6: ignored.** In `Order #4821 paid, see https://shop.example/a#top, mail me@x.com`, there is no
token: `#4821` has no letter and is all digits; the `#` after `a` is inside a link; `@x.com` follows a
letter.

**Example 7: diacritics.** The note says `#cafe`, the data has "café" only. Step 2 finds no key `cafe`; step 3
strips marks, finds one candidate "café", and selects it. With a second tag "cafe" the step 2 match wins.

**Example 8: the bulk scan.** 2,379 transactions, 214 with `#` or `@`. The scan finds `#coffee` in 31
(an existing tag), `#road trip` in 4 (existing), `#kfc` in 2 (new), `#oneoff` in 1 (ignored, used once),
`#4821` in 12 (ignored, number). The preview: link 35 transactions to 2 existing
tags, create 1 tag that links 2 more, ignore 2 groups. The user unticks "kfc". Apply: 35
transactions change.

**Example 9: the people pass.** The same database. `@dan` is in 9 notes, written "@Dan" in 2 of them, `@maria` in
5 and `@5pm` in 1. The pass skips `@5pm` (no letter), creates "dan" (the most used spelling) and
"maria", and links 9 and 5 transactions. A second device that migrates the same data creates the same two
rows, with the same keys.

---

## 7. Sync, backups, exports

| Data | Sync | Cashcaval backup and restore | CSV | Export to Cashew |
|---|---|---|---|---|
| `tags`, tag links | as today | in the database file | not exported | as they are |
| `people` | synced table (generic path), delete log `Person` | in the file; the round-trip test covers the table | not exported | not exported (§7.1) |
| person links | travel with the transaction row, like tag links | in the file | — | not exported |
| dismissed hashtags | travel with the transaction row | in the file | — | dropped |
| the two migration flags | device-local, never synced, and not set by a downloaded shared file | not in a backup | — | — |

- **Sync.** `SyncLog` gains `personPks` and `dismissed` next to `tagPks`. When a newer remote transaction
  wins, its tag links, person links and dismissals replace the local ones. The merge reads them with
  one query per kind (`getTagPksOfTransactions` and its twins). `people` joins `syncedTables`. A bulk run
  or any edit that changes links must bump the transaction's `date_time_modified`, as saving does today.
  The bulk action touches up to every transaction that has a `#`; the next upload carries those rows, which a
  sync already does for any big edit.
- **A shared file from before this schema.** Until every device has upgraded, the shared file can come from a
  device without people. Its schema version (`user_version`, read before the file is opened) tells. It says nothing
  about people or dismissals, so a transaction that it updates keeps the local ones. After the merge, the
  people pass of §6.4 reads the notes of the transactions that the file brought, and only those. A person that
  this creates goes up with the same sync.
- **Conflicts.** Last write wins per transaction row, with its tags, people and dismissals as one
  unit, so a dismissal never survives a newer remote row that lacks it, and never separates from the note it
  belongs to.
- **Backups.** Both backup formats are the database, so the tables round-trip. The test that lists
  every Cashcaval table gains `people`, `transaction_to_person_links` and `transaction_dismissed_hashtags`.
  Restoring a backup from before the migration runs the migration, the people pass and sets the tag offer flag.
- **Cashew import.** Cashew files have no people; the new tables are filled by the people pass of §5.4, from the
  notes.

### 7.1 Export to Cashew

Cashew has no People, and its screens show no tags either: the tag tables exist only in its data files. The
export does not try to carry people over:

1. The export step `labelsExportStep` drops `people`, `transaction_to_person_links` and
   `transaction_dismissed_hashtags` with the other tables Cashew lacks, and the delete logs of people go with
   the log types above 8. Tags and tag links export as they are, as before.
2. The notes are exported unchanged, so the `#` and `@` words stay in the text, which is where Cashew's
   users can read them.
3. The export popup lists the loss (`lostKey`): "People and dismissed # suggestions are not exported. Tags are
   exported, and the notes keep their #names and @names."

A person written as a tag would put `@` names into a tag list that Cashew never shows. Cashcaval's own data
file keeps people and dismissals ([backup-and-sync.md](backup-and-sync.md)).

---

## 8. Sharing code between tags and people

Everything that differs between the two is behind `LabelKind` and one interface; everything else is written once.

```dart
enum LabelKind { tag, person }

// What a tag and a person have in common. Both data classes implement it through an adapter.
abstract class Label {
  String get pk;
  String get name;
  String? get colour;
  String? get iconName;
  String? get emojiIconName;
  bool get archived;
  int get order;
}

class LabelKindSpec {
  final LabelKind kind;
  final String sigil;                  // '#', '@'
  final String titleKey;               // "tags", "people"
  final IconData icon;
  // The store of the kind: watch, create, edit, delete, links of transactions, usage counts.
  final LabelStore store;
}

abstract class LabelStore {
  Stream<List<Label>> watchAll();
  Future<Label> create(String name);
  Future<void> update(Label label, {String? name, String? colour, String? icon, String? emoji, bool? archived});
  Future<void> delete(String pk);
  Future<Map<String, List<String>>> pksOfTransactions(Iterable<String> transactionPks);
  Future<void> setTransactionLinks(String transactionPk, Iterable<String> pks);
  Future<Map<String, int>> usageCounts();
}
```

`TagStore` and `PersonStore` implement it over their tables. The widgets take a `LabelKind`:
`LabelPicker`, `LabelChip` (the entry chip: `UserTagChip` for tags, the same drawing with `@` for people),
`EditLabelsPage` (today's tags page, generalised), `EditLabelPopup`, `LabelFilterRow`. The parser
(§6) and the bulk scan (§6.4) take a sigil and a list of labels.

A person later becoming different (a phone number, an avatar photo, a default account, what is owed to them)
adds columns to `People` and widgets that read `Person`; `Label` and `LabelStore` stay what they are, so
nothing for tags moves. Where a kind does not use the shared widget, it replaces the one case in
`LabelKindSpec`.

---

## 9. Code plan

The feature is outside the build order. It needs only the shared plumbing (K0: the registry, Cashcaval's
backup, the Export to Cashew hooks) and composite transactions, both built. It edits files other plans also
touch (`addTransactionPage.dart`, `transactionFilters.dart`, `editWalletsPage.dart`, the filters of the
list pages), so each milestone merges small and rebases on whatever has landed.

| # | Milestone | Size | Needs |
|---|---|---|---|
| TP1 | Parser, matcher, search and draft (pure Dart) | M | |
| TP2 | Tables, migration, DAO, sync, delete rules, local indexes, Export to Cashew step | M | TP1 for the token key |
| TP3 | Shared label layer, People page, tags page search and menu, entries, More tile | M | TP2 |
| TP4 | `BrowsableChips`, `ItemPickerSheet`, Select account search, the chevron on the inventoried lists | L | |
| TP5 | Transaction page: tags and people rows, notes parsing UX, composite editor | L | TP1, TP3, TP4 |
| TP6 | Old notes: the people pass, the tag offer (scan, preview, review, apply, undo, popup), CSV switch | M | TP1, TP2, TP3 |
| TP7 | People in the filters, summary and list layout settings; text scale checks | S | TP3, TP4 |

### TP1 Parser, matcher, search and draft

- New: `lib/struct/hashtags.dart` (`foldKey`, `findHashtags`, `HashtagMatcher`, `searchItems`,
  `HashtagDraft` with `reconcile`, `select`, `unselect`, `createFromToken`).
- Tests (`test/hashtags_test.dart`): every row of the §4.3 table; `isValidLabelName` for letters of several scripts, digits, `_`, `-`, emoji, a sigil and an empty or blank name; the examples of §6.7; the caret's token
  is not applied; names with spaces and `_`; Unicode (Romanian, CJK); the diacritics pass with one and with
  two candidates; ties; archived; the 20-tag cap; dismissal: unselect, edit elsewhere, delete the text,
  re-select; manual beats text; links and fragments ignored; `search` ordering and highlights.

### TP2 Tables, migration, DAO, sync, export

- `People`, `TransactionToPersonLinks`, `TransactionDismissedHashtags` in `database/tables.dart`, the
  migration (§5.4), the regenerated schema files and migration test, `createLocalIndexes` entries.
- DAOs; `AllPeople`; `syncedTables` entry; `SyncLog` and `sharedSync.dart` carry person links and
  dismissals; delete cascades; `deleteOrphanTagLinks`.
- `labelsExportStep` in the Cashew export steps.
- Tests: the migration test from 1004 and from a Cashew v49 file; sync of two devices with a person, a
  link and a dismissal, including a newer remote row replacing them and a delete; the backup round trip
  lists the tables; the Export to Cashew test finds no people tables and no `@name` tags, keeps the notes
  and the tag links, and shows the `lostKey` line; deleting a transaction removes its person links and dismissals.

### TP3 Shared label layer, pages

- `lib/struct/labels.dart` (§8), `LabelPicker`, `LabelChip`, `EditLabelsPage` with the search field, the count
  and the menu, `EditLabelPopup` with colour, icon and the duplicate check, the People page and More
  tile, entries with people chips, `WatchAllPeople`.
- Tests: widget tests for the search field and the count; the menu; the duplicate refusal; the refusal of a name that starts with a symbol; a case-only edit
  saved; the empty state; people chips after tag chips; text scale 1.3 at 360 dp.

### TP4 Browsable lists

- `lib/widgets/browsableChips.dart`, `lib/widgets/itemPickerSheet.dart`; `selectWalletPopup` rebuilt on it
  with the search field; the chevron box on the lists of §4.8; `AccountFilterChips`; `SelectCategory`'s strip.
- Tests: the box shows from 4 items and not below; the sheet searches, ticks and closes; a single-select
  tap closes; a multi-select tap keeps it open and the row behind updates; "Select all shown" ticks
  only the matches; the row scrolls to the first selected after Done; Select account has the search field from 6
  accounts; layout tests at 360 dp, text scale 1.3 and 1.5 (no overflow, the box stays visible).

### TP5 Transaction page

- Rows, the notes box with the suggestion bar and the chips under it, the draft wired to the page's save
  (`setTransactionTags`, the person twin, `setDismissed` in one transaction), the composite editor's
  shared rows and the item sheet.
- Tests: typing `#pebble burger ` selects the tag; unselecting keeps the text and saving stores the
  dismissal; reopening keeps it off; editing the note elsewhere does not re-select it; deleting the text
  drops the dismissal; a create chip creates only on tap; the suggestion bar inserts the name and a space; people
  work alike; composite shared tags and per-item notes; a tap appends the name and the next tap takes it out
  unless the note was edited, several taps come out from the end, a label the note names adds nothing, and
  the setting turns it off; the unselected tags come most recently used first; the chips are 28 dp tall.

### TP6 Old notes

- `lib/struct/tagsFromNotes.dart` (§6.4), the people pass after the migration and its snackbar, the popup, the preview and review pages, the apply with chunks,
  cancel, the in-session undo journal, the safety snapshot call, the menu entries, the CSV switch of
  `importCSV.dart`.
- Tests: the people pass on a database with `@` in notes (creates each name once with the most used spelling,
  skips `@5pm`, links, never matches tags, is repeatable after an interruption, makes the same keys on two
  databases, leaves `date_time_modified` alone, shows nothing without `@`); a database with 3,000 notes (some with each edge case) gives the counts of the preview; apply
  writes the links and bumps `date_time_modified` of only those rows; unticking leaves a transaction alone;
  Cancel keeps the finished chunks; Undo removes the links and the created entities (and keeps a created
  tag the user has edited since); the popup shows once and only with candidates; the CSV switch links only
  existing tags, never creates one and skips archived ones.

### TP7 Filters and the rest

- `personPks` in `SearchFilters` (the filter string, `clearSearchFilters`, the query at
  `database/tables.dart` that selects by tag links), the Tags and People rows (`LabelFilterRow`: the
  compact chips of the transaction page, the last rows above the text fields), the applied chips
  (`@name`), the "Show people" switch of the list layout sheet.
- Tests: the filter by person, by tag and by both; the filter's string round trip; the chip rows at text
  scale 1.3.

---

## 10. Privacy

Tags, people, dismissals and the offer's flag stay on the device and in the user's own Drive like other
Cashcaval data. A person's name is personal data about somebody else: it appears in the database and in
backups, in the export only as text in the notes, and nowhere else. Nothing here uses a network service or Gemini.

## 11. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| A `#` or `@` in a machine-made note | Wrong tags | Machine sources never parse (§4.3); the bulk scan matches only what the user ticks |
| The bulk action relinks a tag the user once removed, with the text still in the note | Tags back that the user did not want | Preview and review list before anything is written; Undo; the safety snapshot |
| Prefix tags while typing | A tag named "k" selected at `#k` | The token under the caret is never applied |
| Tag names with spaces matched too eagerly | `#road trip` takes "road trip" when the user meant "road" and the word trip | The longest match is shown at once as a chip; unselecting dismisses it and keeps the text |
| Two tags differing only by case | An unpredictable match | The lower `order` wins; the editor refuses new duplicates |
| A big bulk run | A large upload | Only changed rows are written; the work is chunked and can be cancelled |
| Dismissals out of step with the note after a sync | A tag reappears or stays off | They travel in the same unit as the note and the links |
| The chevron box on every list | More UI on small phones | It shows from 4 items, takes 40 dp, and replaces the end of the row nowhere else |
| People in an export | Cashew has no people, so their links are lost | The notes keep the `@name` text; the popup says so |
| A `@word` in an old note that is no name (`@home`) | An unwanted person, created without an offer | Only a word with a letter that starts a word outside links counts; deleting a person is one tap on the People page; the `pre-upgrade-…` snapshot is the way back |
| The people pass on a very large database | A slow first start | The SQL filter reads only notes with `@`, in chunks of 500; the loading screen stays up, and an interrupted pass resumes |

## 12. Open questions

> The user has decided every question; the decision is recorded under each one, with the changes the user
> asked for. The milestone in brackets is the first one that depends on the answer.

1. **People in Export to Cashew [TP2].** **Decision:** people are not exported, and neither are tags
   made from them. The notes keep their `#` and `@` text, and the export popup lists the loss (§7.1). Cashew
   shows no tags, so tags and their links keep exporting as they are.
2. **Which new names the tag offer creates [TP6].** **Decision:** a new tag is offered when
   it appears in at least 2 transactions, and is ticked by default; links to existing ones are ticked; single
   use is ignored. Everything can be unticked in the review list. People are not offered: the update reads
   them by itself (question 18).
3. **When the chevron box shows [TP4].** **Decision:** from 4 items for every list (the account row
   already shows it above 3), always for tags and people; categories from 8.
4. **Search in Select account [TP4].** **Decision:** shown from 6 accounts, in every use of the
   sheet; below that the list is short enough to scan.
5. **Search focus [TP4].** **Decision:** the tag and people lists focus the search field on opening;
   the account and filter lists do not, so the keyboard does not hide a short list.
6. **Dismissals in sync [TP2].** **Decision:** they travel with the transaction row, like tag links, so
   no new log type is needed and a newer remote row replaces them as one unit.
7. **Tags row order [TP5].** **Decision:** selected first, then the most recently used, then the rest; the
   other lists keep their order and scroll to the selection.
8. **Hiding People [TP3].** **Decision:** a setting, on by default, in More › People. Off hides the row, the
   page's tile and the `@` parsing, and keeps the data.
9. **Undo after a restart [TP6].** **Decision:** Undo covers the session; the `pre-tags-…` safety snapshot is the way back
   afterwards. A persistent journal would store up to a link per row.
10. **Duplicate names [TP3].** **Decision:** the editor refuses a name equal to another's ignoring case;
    existing duplicates are left alone and resolved by `order`.
11. **Diacritics [TP1].** **Decision:** an exact case-folded match first; a diacritics-free match only
    when exactly one tag qualifies.
12. **`_` as a space [TP1].** **Decision:** yes, in hashtags only, so tags with spaces can be typed
    without spaces. Names are inserted with their spaces by the suggestion bar.
13. **Imports [TP6].** **Decision:** a CSV switch (on when any row would link an existing tag or person,
    with the count); external accounts, notifications and receipt scans never parse.
14. **Archived tags in notes [TP1].** **Decision:** a chip offers them; they are never selected without a tap.
15. **"Summary" filters [TP7].** **Decision:** the filter sheet of Transactions search, Calendar and account
    details. It is the filter UI of the all-transactions summary page too, so one change covers them.
16. **Categories strip [TP4].** **Decision:** gets the box from 8 categories; its sheet nests subcategories.
17. **Composite items [TP5].** **Decision:** the composite note's hashtags become shared tags and people of
    every item; an item's note affects that item only.
18. **Existing `@names` [TP6].** **Decision:** `@` people and `#` tags do not mix. The first migration or
    upgrade reads the `@names` of existing notes and adds them as people automatically (§4.7, §6.4). Tags
    that happen to be named "@name" stay tags; nothing converts them.
19. **Numbering [TP2].** **Decision:** schema version and log type are assigned in build order when
    the step merges; the numbers in this plan are placeholders.
20. **First character of a name [TP1].** **Decision:** a tag or person name starts with a letter or a number,
    in any script, and nothing else. The editors refuse other starts, the list offers no create row for them,
    and the parser reads no token that starts with a symbol (§6.1). Old names that start with a symbol keep
    working and are checked only when changed.

## 13. Out of scope

- Tag suggestions from the selected category (the existing note in `addTransactionPage.dart`).
- Amounts owed to a person, a person's contact details or avatar; the hook is §8.
- Hierarchical tags (`#trip/rome`) and renaming a tag inside the notes.
- Rewriting notes when a tag is renamed.
- Parsing notes of external rows, notifications or Gemini output.
- Gemini suggestions of tags.
- A tag column in the CSV export.
