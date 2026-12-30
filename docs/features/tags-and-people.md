# Tags and People

How Cashcaval's tags and people work: they stand in the notes of the transactions as `#tag` and `@person`, and they
are picked from long lists or typed. Status: built. Not planned for now: a setting that hides People (§12, question 8), and
subcategories nested under their category in the category sheet (TP-36, §4.8).

- Mockups: [mockups/tags-and-people.html](mockups/tags-and-people.html). Screens are cited as
  **TP-nn**.
- Related documents: [composite-transactions.md](composite-transactions.md) (items carry tags),
  [backup-and-sync.md](backup-and-sync.md) (safety snapshots), [external-accounts.md](external-accounts.md)
  (bank rows never make tags), [storage.md](storage.md) (§5, how a sync settles two versions of a row).
- Storage background: [../storage-format.md](../storage-format.md) (§2 tables, §2.5 schema versions, §2.4
  log types, §5.3 sync).
- The decisions are in §12.

Sample data is invented: "Pebble Burger", "Harbor Museum", "Ana", "Dan" and "Maria" do not exist. "Tag" stands for tags
and people alike, unless a sentence names one of the two.

---

## 1. Goal

**The note is the truth.** A transaction has a tag exactly when its note has the tag's word: `#lisbon` in the note means
the tag "lisbon", and the tag "lisbon" means `#lisbon` in the note. There is no tag that the note doesn't show, and no
second place to look.

From that follow:

1. A tap on a tag's chip writes the word into the note, or takes it out. A `#word` that a user types becomes a tag as
   soon as it is finished, and the tag is created when there is none.
2. Names are unique, whatever their case, and are written so that they can be typed: no spaces and no `# @ [ ] { }`.
3. Old notes are read once, by themselves, at the first start after an update or an import. A card on Home says what
   that did. There is no flow to go through and nothing to review.
4. Renaming or deleting a tag asks what happens to the notes that have its word.
5. The tag picker works with tens to hundreds of tags: a searchable, browsable list, recent tags and creation from the
   search text. Every horizontal list of potentially many choices gets a chevron box at its left that opens the whole
   set as such a list.
6. Tags and people share code but can diverge (§8).

## 2. User stories

1. A user with 130 tags opens a new transaction and taps the box at the left of the tags row. A list opens with a search
   box. They type "road", see "road_trip" and "roadworks", tap one, and tap Done. The note says `#road_trip`.
2. A user types "Lunch with the team #pebble_burger " in the notes. The chip "#pebble_burger" is selected as the space is
   typed, and the word is highlighted in the note.
3. The user types `#kfc ` and no such tag exists. The chip "#kfc" appears, selected. The tag is created when the
   transaction is saved.
4. The user meant "#1 fan of #hashtags" and wants no tag. They tap the chip "#hashtags" off. The text stays, and it stays
   plain text when the transaction is opened and edited later.
5. The user taps the chip "#lisbon" off that a tap had put there. The word leaves the note.
6. A user updates the app. Home shows a card: 14 tags and 6 people created, 231 transactions tagged. They tap OK.
7. A user reinstalls the app, connects their storage and imports the same old backup again. Every tag is there once.
8. A user renames the tag "lisbon" to "portugal". The app says that `#lisbon` is in 31 notes. With
   Edit Notes, the notes say `#portugal`. With Unlink, they keep `#lisbon` as plain text and lose the tag. With Cancel,
   the tag keeps its name.
9. A user selects 12 transactions, opens Edit › Tags, ticks "work" and applies. `#work` stands in the 12 notes.
10. A user types "Split with @dan and @maria". Two people are selected, in a row of their own under the tags row. Filters,
    the transaction list and the summaries know people the way they know tags.
11. A user opens the filters on a database with 34 accounts. The accounts row has a box at its left. It opens all accounts
    as a list with a search box, where several can be ticked. "Select account" of a new transaction has the search box too.
12. A user who exports to Cashew finds the `#` and `@` words in the notes.

## 3. Version 7.3.0 and older

Databases, backups and devices from these versions keep arriving, so the rules for reading old notes (§6.4) and the sync
(§7) start from how they worked:

- A link between a transaction and a tag stood on its own. The note could name the tag or not, and a setting, "Tags and
  people in the note", decided whether a tap wrote the name.
- Words in the note selected existing tags only. New ones came from a dashed "Create" chip under the note.
- Names could have spaces and any other character, and a `_` in a note stood for a space.
- An upgrade read the `@people` of old notes by itself, and offered the `#tags` in a popup and in "Add tags from notes…"
  on the Tags page, with a preview and a review list.
- The code had a limit of 500 characters for a note, but only attaching a file kept to it. The note box and the database
  took longer ones.
- Only the editors refused a name that was taken. Nothing compared names after a sync, a restored backup or an import.

**Why tags came back twice.** A user installs the app, connects a storage, imports an old backup and adds the tags from
the notes. After a reinstall, they do the same again, and each tag is there twice:

1. The people pass gave a person a key that follows from the name, so both runs made the same row. The tag flow gave each
   tag a random key (`TagStore.draft`, `uuid.v4()`), so the second run made other rows.
2. An imported backup asks before it syncs, so the second run comes before the sync and finds no tags.
3. The sync then brings the tags of the first run. It compares rows by their key alone, and nothing compares the names
   afterwards. The transactions of the second run are newer and keep its links, which leaves the first tags without any
   transaction.

When the sync comes first, the second run finds the tags of the first, and nothing is doubled. The same gap doubles a tag
that two devices create while they are offline.

### Where the horizontal chip lists are

Every `SelectChips` in the app, grouped by whether its set can grow without bound (§4.8 takes the first
two groups):

| Place | Set | Select | Before |
|---|---|---|---|
| Filter sheet | Accounts | multi | chips |
| Filter sheet | Tags | multi | chips |
| Filter sheet | Budgets included, budgets excluded | multi | chips |
| Filter sheet | Goals, loans | multi | chips |
| Filter sheet | Categories (`SelectCategory`, a horizontal strip of category icons) | multi | strip |
| Transactions list | Account chips (`AccountFilterChips`; none selected means all) | multi | chips |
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

### 4.1 The transaction page: note, tags, people (TP-04 … TP-08, TP-12, TP-43 … TP-45)

Under the notes box, in this order:

1. **The suggestion bar** (§4.3), only while a `#` or `@` word is being typed. It sits below the attachments, so the notes
   box, its attachment row and its attachments stay one block. While it shows, the page scrolls so that the bar and the
   line that is being typed stay above the keyboard; when both don't fit, the line does.
2. **The tags row.** A box with the label icon and a chevron at its left, then the tags of the note in the order of the
   note, then the words that are turned off (§4.3), then the suggested tags (§6.5), then a "New tag" chip at the end. The
   box opens the tag list (§4.2). A tap on a chip toggles it. A long press opens the tag editor (§4.5).
3. **The people row**, the same, with the person icon in the box and "New person" at its end.

Both rows are the same widget, `BrowsableChips` (§4.8), with a different `LabelKind` (§8). Nothing else labels the rows:
the icon in the box says which is which, and every chip starts with `#` or `@`. There are no chips between the notes box
and the rows.

- **Empty** (TP-06): with no tags, the tags row is one outlined line, "Add a tag", that opens the list with an empty
  state. People is the same.
- **A tap on an unselected chip** writes the tag's word at the end of the note, after a space unless the note is empty or
  ends in white space, and with nothing after it. When the note has the word already, as a word that is turned off, the
  tap turns it on and writes nothing.
- **A tap on a selected chip** takes every word of that tag out of the note (§6.3), except for words that the user typed
  since the page was opened. Those stay as plain text (§4.3).
- **The words** of the selected tags are highlighted in the notes box, each one of them when the note has several.
- **The note is full.** A tap whose word doesn't fit into the 2,000 characters of a note changes nothing, and a snackbar
  says "Note is full" (§4.10).
- **Leaving the page**, with Back or with Escape on a keyboard, asks "Discard Changes?" when the note or the words that
  are turned off differ from the saved ones.
- **A new tag** is on this page only until the transaction is saved, however it was made: typed, with "New tag" or in the
  list (§4.2). Saving creates it, together with the transaction. Leaving without saving creates nothing. A new tag
  whose word leaves the note is gone. One that is turned off keeps its chip in the row, unselected, and saving creates no
  tag. The editor says "It is created when you save the transaction." and changes the tag
  on the page.
- **Deleting a tag** from its editor is possible here only while no saved transaction uses it. The editor then has a delete
  button. For a tag in use, it says how many transactions use it, and that the Tags page deletes it. A new tag goes
  without a question.
- **A tag deleted while the page is open**, here or elsewhere, leaves the row. Its words in this note are turned off.
- **Opening and saving** a transaction without touching the note changes nothing.
- **Text scale 1.3** (TP-12): chips keep one line with an ellipsis past 60 % of the row's width, so a long tag never pushes
  the box or the add chip out of the row.

**Chips.** The chips of both rows are compact: 28 dp tall with a 13 pt label. The text of an unselected chip sits 10 dp
from the left and right border and 5.5 dp from the top and bottom border. A selected chip has the same distance to the
right, a check mark that starts 10 dp from the left border, and 8 dp between the check mark and the text. The highlight of
a hovered or held chip has the chip's rounded shape and casts no shadow. This holds for every row of chips in the app.

**Itemized transactions** (TP-49). The page's note is the note of the whole receipt, and its tags are the tags of every
item. An item's sheet has a note and two rows of its own: words there count for that item only. The tags of the whole
receipt stand first in the item's rows, selected and with a receipt icon. They can't be turned off there, because their
word is not in the item's note; a tap says "In the receipt's note". To give a tag to some items only, a user sets it on
those items. An item has the tags of both notes, so a word in both counts once.

### 4.2 The tag and people list (TP-13 … TP-19)

A bottom sheet, `ItemPickerSheet` (§4.8), titled "Tags" or "People". From top to bottom:

- **A search field** and, at its right, **Done**. It takes focus on opening, so a user types at once. A leading `#` or `@`
  in the field is ignored, and a space finds a `_`: "road trip" and "#road_trip" find the same tag.
- **Selected (3)**: the selected tags as chips with an ×, wrapped. Hidden when none.
- **Recent**: up to 8 chips (§6.5). Hidden while searching.
- **All tags (132)**: one row per tag, A–Z, sticky letter headers (names that start with a digit go under "0–9"). Each row
  has a checkbox, the tag in its colour with its icon or emoji, and on the right the number of transactions that use it.
  Archived tags are collapsed in a section "Archived (3)" at the end, and appear in search results with a faint "archived"
  label. Selected ones are ticked wherever they are.
- **Search** (§6.6): matches ignore case and diacritics, words that start with the text come first, then other substrings,
  with the match highlighted. The count in the header becomes "5 of 132" (TP-14).
- **No result** (TP-15): "No tag matches 'roadtrip'" and one row, "Create #roadtrip", at the top. A space in the text
  becomes a `_`, so "summer camp" offers "Create #summer_camp". A tap makes a new tag (§4.1), writes its word and keeps
  the list open (TP-16). When a tag already has that name (§6.2), that tag is the first result and no create row shows.
  When the text can't be a name (§6.1), no create row shows and the list says why (TP-40).
- Taps apply at once to the page's note, like chips do, so the row behind the sheet already shows the result. **Done**, a
  tap outside the sheet or back all close it the same way.
- A long press on a row opens the tag editor, like one on its chip (§4.1). The list shows what changed.

On a wide layout the list opens as a popup with the same content.

### 4.3 Words in the note (TP-07, TP-08, TP-44, TP-45)

**What counts** (the rules of §6.1 in short): a `#` that starts a word, followed by letters, digits, `_`, or an inner `-`
or `'`. `#kfc`, `#Pebble_Burger`, `#2026trip` count. `#123`, `Order #4821`, the `#` in `https://example.com/page#top`,
`abc#def`, a lone `#` and `C#` do not. A name is written by the same rule, so every tag can be typed.

**While typing** (TP-07): after the user types `#`, the bar shows up to 5 matching tags as chips, and keeps updating with
each letter. Tapping one replaces the typed `#ro` with the word as the tag is spelled, `#road_trip`, and adds a space. `@`
does the same for people (TP-08). The bar is hidden when nothing matches.

**A word counts once it is finished** (TP-44). The word under the caret is never applied while it is being typed, so
`#k`, `#kf`, `#kfc` neither select a tag "k" nor create one along the way. A word is finished when the caret leaves it (a
space, a newline or punctuation typed after it, a tap elsewhere), when the notes box loses the focus, when the keyboard
closes, when a suggestion is tapped and when the transaction is saved. It then selects its tag, or makes a new one (§4.1).

**Going on after the keyboard closed.** Closing the keyboard with its hide button or Android's back gesture leaves the
focus and the caret in the note, and finishes the word. When the keyboard opens again and the user types on, the word is
open again: the tag `#kf` that closing the keyboard made is gone with its word, and `#kfc` comes once that word is
finished. Because new tags are stored with the transaction, no half-typed tag is left behind. A floating or hardware
keyboard takes no room on the screen, so nothing closes while the user types on it.

**Turning a word off** (TP-45). A user who types `#hashtag` and wants no tag taps its chip off. The text stays, the
highlight goes, and the chip stays in the row, unselected. This is the one way to have a `#` word in a note that is no
tag:

| The user… | Result |
|---|---|
| taps a chip off whose word a tap had written | the word leaves the note |
| taps a chip off whose word was in the note when the page was opened | the word leaves the note |
| types `#hashtag`, and taps its chip off before leaving the page | the text stays and is turned off |
| has an old `#kfc` and types `#kfc` once more, then taps the chip off | the old word leaves, the typed one stays, turned off |
| changes a letter of an old word, then taps its chip off | the word counts as typed: it stays, turned off |
| taps the chip of a word that is turned off | the word counts again, and nothing is written |
| edits the note around a word that is turned off | it stays off |
| edits the case of a word that is turned off (`#KFC` for `#kfc`) | it stays off: it is the same name |
| deletes a word that is turned off, and types it again | it counts again, like any new word |
| deletes the word of a selected tag from the note | the tag is off |

What is turned off belongs to the transaction and is stored with it (§5.1). It survives saving, later edits of the note,
copies of the transaction, a sync, a backup and the reading of old notes (§4.7). "Typed" is not stored: it holds only
while the page is open.

**Edge cases:**

| Text | What Cashcaval does |
|---|---|
| `#road trip` | the tag "road", and " trip" is plain text: a name has no spaces |
| `#café`, `#日本旅行`, `#Ștefan` | letters of any script count |
| `#cafe` with a tag "café" | that tag: accents don't make another name (§6.2). The text stays as typed |
| `#123`, `#1`, `Order #4821` | never makes a tag; a tag that a user named "2026" in the editor matches `#2026` |
| `#_x`, `#-x`, `#!`, `#😀` | not a word: the first character must be a letter or a number |
| `https://example.com/page#top` | ignored: the `#` is inside a link |
| `abc#def`, `C#`, `a@b.com` | ignored: the sigil must start a word |
| `#kfc #kfc` | one tag, both words highlighted |
| `#kfc, #kfc.` and `(#kfc)` | the punctuation ends the word |
| `@dan's birthday` | the person "dan" |
| `#kfc-ul` | a tag of its own, "kfc-ul": a `-` can be part of a name |
| `#kfc#work` | two tags |
| `#word` that is longer than 50 characters | the text is left alone |
| `#old` with an archived tag "old" | the tag is selected, and stays archived (§4.5) |

**Where words count.** Text that a person wrote makes tags. Text from a machine never does: its words are turned off when
the entry is made, so a later edit doesn't make a tag of them either.

| Source of a note | Its words |
|---|---|
| The add and edit page, an item's sheet, Set Note (§4.9) | make tags, live |
| A link that adds a transaction ([automation-links.md](../automation-links.md)) | make tags when it is saved |
| CSV import | a switch on the column screen (TP-31), on by default. Off turns the words off |
| Old notes, at the first start after an update or an import (§4.7) | make tags |
| Bank rows, statements, notifications, app scan, Enable Banking | turned off |
| Receipt scan and other AI output | turned off |

### 4.4 People (TP-19 … TP-22)

People behave as tags do, with `@`:

- **Row** under the tags row (§4.1) with `BrowsableChips<Person>`; its list is TP-19.
- **Notes**: `@dan` names a person the same way. A person's first character must be a letter when it is typed in a note,
  so `@5pm` makes nobody.
- **People page** (a `morePagePeople` tile next to Tags on the More page and in Edit Data, TP-20): the tags page of §4.5 for people. TP-21
  is its empty state. Its editor (TP-22) has the name, colour and icon or emoji, like a tag's. People have no extra fields
  yet (§8 explains where they would go).
- **In the app**: entries show people as chips after the tags, with their icon or an `@` (TP-23, in the list layout that
  §4.6 names); the filter sheet gets a People row (TP-32); the transaction list and the other places that group by tag gain
  the same for people (§4.6).
- **`@` and `#` stay apart**: `@dan` names only a person, `#dan` only a tag. Both can exist.

### 4.5 The tags and people pages (TP-46 … TP-48, TP-50)

- **Search field** at the top, and a count: "132 tags · 3 archived".
- **Rows** with `#name`, the number of transactions, an archive button and a delete button. The archive button shows the
  archive box, and on an archived row the box with the arrow out of it. An eye stands only for showing and hiding: the
  menu entry *Hide archived* has it. Accounts, categories, titles, budgets and goals, whose rows have the same button, get
  the same icons.
- **More actions** (⋮ in the app bar): *Add tag*, *Hide archived* and *Sort: order, name A–Z, most used*. Both pages have
  the same menu.
- **Archived** means retired: the tag is not suggested, neither in the row nor in the bar, and it stands in a section of
  its own at the end of the lists. Its transactions keep it, their notes keep the word, and typing the word still selects
  it. Archiving changes no note.

**The editor** (TP-48): name, colour, icon or emoji, "Used by 31 transactions", and a delete button.

- The name field writes a `_` for a space. Any other character that a name can't have is refused with "Letters, numbers, _
  and - only", and a first character that isn't a letter or a number with "A name starts with a letter or a number".
- A name that another tag has (§6.2) is refused with "A tag with this name already exists".

**Renaming** (TP-46). When notes have the word, saving a new name asks "Rename tag?" and says how many notes have it.
The note of a receipt counts once, while "Used by" in the editor counts the items:

- **Edit Notes** writes the new word in place of every word of the tag, in all of these notes.
- **Unlink** leaves the notes alone. The old words are turned off there (§4.3), and the renamed tag starts without these
  transactions.
- **Cancel** closes the question. Nothing is saved, and the editor stays open.

A change of only the case or the accents of a name asks nothing and leaves the notes alone, because their words still name
the tag. Neither does the first name of a tag that no note has. From a transaction page, the answer counts for the note
that is open there too.

**Deleting** (TP-47) asks "Delete tag?" in the same way:

- **Edit Notes** takes the word out of the notes, as turning its chip off does.
- **Unlink** leaves the notes alone and turns the words off there.
- **Cancel** keeps the tag.

Either way, no later edit of these notes brings the tag back. A tag that no note has gets the plain question of any
deletion. Renaming and deleting change all notes in one database transaction. When 20 notes or more change, Cashcaval
takes a safety snapshot first ([backup-and-sync.md](backup-and-sync.md) §4.5).

### 4.6 Where tags and people show

| Place | Tags | People |
|---|---|---|
| Transaction page | row (§4.1) | row (§4.1) |
| Composite editor and item sheet | shared tags row, per-item tags | the same, TP-24 |
| Transaction entries and receipt item rows, in the third list layout only | chips on a second line | the same, after the tags (TP-23) |
| Filter sheet and Transactions search | row (TP-32) | row (TP-32) |
| Transactions list header | none | none |
| Summary and totals | the filter sheet's tags (`searchFilters.tagPks`) | `personPks` the same way |
| Settings › List Layout | the third layout; "Tag Icons", which the receipt editor follows too | the third layout; "Show people" (`transactionEntryShowPeople`, on by default), offered while that layout is selected |

"Summary" means the filter sheet that Transactions search, Calendar, account details and the all-transactions
summary page open (§12, question 15).

**List rows.** `transactionEntryLayoutType` picks the layout of the rows in transaction lists: 0 (compact,
the default), 1 (with a note line) or 2 (compact, with a second chip line). Only 2 shows tags and people:
the tags, then the people, on a line of their own under the other chips. TP-23 shows them on one line with the
other chips, which leaves too little room for each. A row without tags or people has no second line. The items of
a receipt follow the same layout. The chips of the editors and of other pages don't depend on it.

A tag or a person without an icon shows `#` or `@` before its name, so it doesn't look like the chip of an
account or a category. With an icon or emoji, that takes the place of the `#` or `@`, unless "Tag Icons" is off.
The item rows of the receipt editor draw their tags the same way.

Each chip line (`ChipLine` in `widgets/transactionEntry/chipLine.dart`) shows at most four chips, or fewer when
they don't fit, and then a grey "+N" chip that counts the others. Chips keep their natural width. Only a chip that is
alone on its line, or alone beside "+N", shrinks and ends in an ellipsis.

Layout 2 is Cashcaval's own. Version 7.1.1 and older draw it as layout 0, with tags and people among the
other chips, and select no card in the List Layout sheet. Export to Cashew writes 0 in its place.

### 4.7 Reading old notes, once (TP-42)

The first start after an update reads all notes by itself, before the first screen. Nothing is asked and nothing has to be
reviewed. §6.4 has the steps. In short:

- Every `#word` and `@word` that counts (§6.1) becomes a tag or a person, also one that is used once, and its transactions
  get it. Words that a user had declined stay off.
- Tags that a transaction has without the word get the word, at the end of the note.
- Names with spaces, emojis or other characters that a name can't have get a spelling that can be typed: "road trip"
  becomes "road_trip" and "Beach 🏖" becomes "Beach", in the notes too.
- Tags that have the same name become one.

**The card** (TP-42) then stands on top of Home, in the look of "Rates by Date", until OK is tapped. It has one line for
each thing that happened, a label and a number: tags created, people created, transactions tagged, notes that got a missing
word, names changed, duplicates merged. A line without a number is left out, and so is the card when nothing happened. "Tags" and "People"
in its text open the two pages.

**When it runs:**

| Start | Reads all notes |
|---|---|
| The first one after the update that brings this | yes |
| After importing a Cashew file | yes |
| After restoring a backup of an older Cashcaval | yes, also months later |
| After restoring a backup of this version or a newer one | no: its notes and tags agree already |
| A fresh install without data | no |
| A sync that brings data from an older version | only the transactions it brought (§7), without a card |

"Add tags from notes…", its preview, its review list, Undo and the popup after an update are gone, and so is the setting
"Tags and people in the note".

**Large databases.** Only notes with a `#` or `@` and transactions with a tag are read, in pages of 500, and each page is
written in one database transaction. A run that takes longer than a second shows its progress on the start screen. The
`pre-upgrade-…` safety snapshot that every upgrade, import and restore takes ([backup-and-sync.md](backup-and-sync.md)
§4.5) is the way back. The web app has no local backups, so there a user has only the file or the cloud backup.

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
multi-select. Rows are the items of the row, with the same icon and long press as the chip. A single-select
list, such as a goal, has radio buttons, and a tap selects and closes. A multi-select list has checkboxes: a
tap toggles at once, the sheet stays open, and Done closes it. Both kinds of list have the same rows: the
radio button or checkbox, the count and the headings start 12 dp in, and the names start at one offset. The header of a multi-select sheet has "Clear"
and "Select all shown" when searching, so "all accounts whose name contains 'bank'" is two taps. The sheet
takes up its new height when its content grows, such as with the first selected item, and a tap leaves it
where the user has scrolled it. While the on-screen keyboard is up, a search that shortens the list leaves the sheet's height as it is, so the search field
doesn't move while the user types. Accounts have a list of their own (Select account, below).

**One state.** The chip row and the sheet read and write the same state (the draft of the page, or
`searchFilters`) through the same callbacks, so the row behind the sheet already shows each tap. The row stays in
place while the sheet is open. When the sheet closes, the row shows its first selected item beside the box, as when
the row opens, so a user sees what they picked. An item near the end of the row stops where the row ends. A row with
nothing selected stays where it is, and a tap on a chip doesn't scroll the row. The category strip does the same.
Tags and people, which can number hundreds, show selected items first (§6.5). The other lists keep their order.

**Select account** (`openAccountPicker` in `widgets/accountPicker.dart`, TP-34): the one list that accounts
are picked from. Each row has a radio button in the account's colour, the name, and the balance with its
currency at the right. The selected row is filled with a tint of that colour. The search field matches the name and the currency.
It stays while the list is open, also when a tap takes an account off the list, such as an unticked archived one.

- **Where it opens**: `selectWalletPopup` opens it for one account, such as from a transfer's account cards.
  The chevron of every row of account chips (`AccountChips`) opens it on the same accounts: the transaction
  page, the amount sheet, a composite's transfer item, the filter sheet, the Transactions list and the
  budget page. The accounts page of a bank login (EA-14) opens it with "Don't link" as its first row.
- **One or several**: where several accounts can be selected, the title is "Select Accounts", the rows have
  checkboxes in the accounts' colours, and Done closes the sheet. A first row such as "All Accounts" stands for an empty selection, so
  "Selected" and "Select all shown" leave it out. The Transactions list has no such row: "Clear" beside "Selected" empties it.
- **Each place keeps its own rules**: which accounts it offers, and whether a long press edits an account.
  Archived accounts, where a place offers them, are in the "Archived" section at the end, as archived budgets
  and goals are. The selected account of a single-select list stays among the others.
- **Over another sheet**, such as the amount sheet, the sheet below keeps its state, and is the current sheet
  again when the picker closes.

The home screen's section settings list the accounts of a section inside their own sheet (`SelectItems`),
next to the section's other options, so they don't open the picker.

**Filters** (TP-32, TP-33, TP-37): a row with the box keeps its chips for the first selected items and the first
unselected ones, as `SelectChips` does. "All" and "None"-type first chips (the budget row has a null item)
stay in the list as the first row.

**Categories** (TP-36): the category strip gets the box from 8 categories. The sheet lists the strip's
categories flat, with the strip's selection. The mockup nests the subcategories under their categories and
ticks both levels (`selectedCategories`, `subcategoryPks`, "no subcategory"); that is not built.

**Shared widgets.** `BrowsableChips` (`widgets/browsableChips.dart`) is a thin shell over `SelectChips`,
which keeps its behaviour for everything else. It takes the arguments of `SelectChips`, and those of the sheet:
the suggested items, the text at the end of a row, extra search text, groups, archived items, and how to
create an item from the search text. `openItemPickerSheet` (`widgets/itemPickerSheet.dart`) opens the list
from an `ItemPickerConfig`. A single-select list returns the picked item. A multi-select list applies each tap
at once, so the row and the sheet read one state.

`TagPicker` and the rows of the transaction page (`NoteLabelRow`) are built on `BrowsableChips`.
`AccountChips` is a `BrowsableChips` whose chevron opens the account picker, and the account picker is an
`ItemPickerSheet` of accounts.

### 4.9 Several transactions at once (TP-51 … TP-53)

The Edit Transactions sheet of a selection gets two tiles, **Tags** and **People**, after Note (TP-51).

**Tags and People** (TP-52) open the list of §4.2 for the whole selection:

- A row's box is ticked when every selected transaction has the tag, has a dash when some do, and is empty when none does.
  At the right stands how many: "5 of 12".
- A tap goes from the dash to all, then to none, then back to the dash, which leaves the tag as it is.
- "Create #name" works as in the list of one transaction, and ticks the new tag for all.
- Nothing is written until **Apply to 12 Transactions**. It then adds the word to each note that lacks it, and takes every
  word of an emptied tag out of the notes, typed ones too. A word that was turned off is turned on where the tag is ticked.
- A snackbar says how many transactions changed, and how many notes were full (§4.10).

**Set Note** (TP-53) gets what the transaction page has: words that are highlighted and make tags, the suggestion bar and
the two rows. The box starts with the note that all selected transactions share. When their notes differ, it starts with
the words of the tags that all of them have, and one line says what happens: "Replaces 12 different notes, with their tags
and people." Setting the note replaces the whole text, so a tag whose word isn't in the box is gone from these
transactions.

**Items in the selection.** A tag that is added to every item of a receipt goes into the receipt's note, and otherwise into
the notes of the selected items. Taking off a tag of the whole receipt changes the receipt, for all of its items. A line
in the sheet says so, like the one that the edit sheet has for the date and the account: "#lisbon is taken off the whole
receipt: 3 items".

### 4.10 When a note is full

A note has room for 2,000 characters. Two rules hold everywhere: text that is stored is never cut to make room, and a tag
never stays on a transaction whose note has no room for its word.

| Where | What happens |
|---|---|
| Typing and pasting in a note box | The box takes no more text. A pasted text is cut where the room ends |
| A longer note, from an older version, a file or another device | It stays whole. It can be made shorter, but not longer |
| A chip, the list, "New tag" and the suggestion bar | Nothing changes, and a snackbar says "Note is full" |
| Attaching a file | Refused with the message of today, which names the limit |
| Tags and People of several transactions (§4.9) | A full note stays as it is, and its transaction doesn't get the tag. The snackbar counts them: "Added to 11 transactions · 1 note is full" |
| Renaming with Edit Notes, when the new word is longer (§4.5) | A note without room is unlinked instead. The question says so before the answer: "1 note is full and is unlinked instead." |
| Merging the items of a receipt | The words of all items go in first, then the lines of the items as far as they fit. The sheet says how many don't, as today |
| Reading old notes (§4.7) | The transaction loses the tag that its note has no room for. The card counts them: "Tags removed, note full" |
| A sync that brings a renamed tag (§7) | The old word is turned off |

---

## 5. Data model

### 5.1 Tables

The tables of version 1005 stay as they are. The links are still stored, because filters, counts and lists read them. They
follow from the notes: a write that changes a note writes the links with it.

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

// Cashcaval: a `#word` or `@word` in a transaction's note that the user turned off, so that it
// is no tag while the text is still there.
@DataClassName('DismissedHashtag')
class TransactionDismissedHashtags extends Table {
  TextColumn get transactionPk =>
      text().references(Transactions, #transactionPk)();
  IntColumn get kind => intEnum<HashtagKind>()();
  // The key of the word (§6.2): lower case, without accents, no sigil.
  TextColumn get token => text().withLength(max: NAME_LIMIT)();

  @override
  Set<Column> get primaryKey => {transactionPk, kind, token};
}
```

**Schema version 1018** makes these changes:

- **`composite_transactions.dismissed_hashtags`**, a nullable text: the words of a receipt's note that are turned off, as
  a JSON list with their sigils, such as `["#hashtag","@home"]`. A transaction has them in
  `transaction_dismissed_hashtags`, whose rows name a transaction, so the header of a receipt can't use it. This version
  writes `[]` when there are none. Null means that a version without the column wrote the row, and a sync then keeps the
  value of the older row, as it does for a repeat day (`SyncChoice`).
- **`NOTE_LIMIT`** goes from 500 to 2,000 characters. The words now share the note with the text, the attachment links and
  the folded lines of a receipt. No column changes: the generated code doesn't check the length (`checkTextLength()`
  without a maximum), so longer notes are in the databases already. The note boxes now keep to the limit with an input
  formatter that refuses only growth, because Flutter's own one would cut a longer note at the first key. The writers of
  §5.3 keep to it as §4.10 says.
- **The upgrade** sets the flag `labelsFromNotesPending` in SharedPreferences, on the app's own database only
  (`isMainDatabase`), and drops the flags `peopleFromNotesPending` and `tagsFromNotesOfferPending`. The schema step itself
  reads no notes. The counts for the card are kept under `labelsFromNotesResult` until OK is tapped. Both are
  device-local, outside `userSettings`.

What stays: no index enforces unique names, because Cashew's table is unchanged and another device can send a duplicate;
§6.2 and §6.4 say how names stay unique. The local index on `(tag_pk, transaction_pk)`, and the same for people, makes
counts, deletions and filters cheap. `DeleteLogType.Person` is 26. No hit counters or usage counts are stored.

### 5.2 Delete rules

- Deleting a transaction deletes its links and what was turned off in it (`deleteTransaction`, `deleteTransactions`,
  composite deletes).
- Deleting a tag writes a delete log, deletes its links and changes the notes as the user chose (§4.5).
- `deleteOrphanTagLinks` removes links and turned-off words of missing transactions.

### 5.3 One place that writes

`struct/labelNotes.dart` holds the functions that every path goes through, so that no path can break the rule of §1. Each
reads notes as `EntryNotes`: one transaction, or a receipt with all of its items.

- `linkNotes` reads the notes of transactions that were just saved, creates the tags and people that they name, and writes
  the links.
- `linkPageNote` writes the links for a page that knows the tags of its note (§6.3).
- `settleSavedNotes` does the same as `linkNotes` for a caller that also knows which tags the transactions are to have: their words go
  into the notes first.
- `keepLinksInNotes` writes the words of the tags that transactions have, for items that leave a receipt.
- `turnOffNotes` turns off every word of a text from a machine.
- `updateLabel`, `deleteLabel` and `changeLabelsOf` change the notes of §4.5 and §4.9.

The add and edit page saves through `NoteLabels` (§6.3). `test/label_notes_test.dart` checks that nothing else in the source
writes the links or the turned-off words. `AllTags` and `AllPeople` are the providers of the lists (`WatchAllTags`,
`WatchAllPeople`).

| Path | What it does |
|---|---|
| Add and edit page, item sheet | saves the note of the page |
| Splitting a transaction into items | the note becomes the receipt's note, so its tags count for every item |
| Merging items, or a receipt of which one item is left | the merged note gets the words of all items that it lacks |
| Duplicate, and the next date of a repeating transaction | copies the note and what is turned off (`copyTransactionLabels`), for a receipt with those of the receipt and of each item |
| Restoring a deleted transaction | its note comes back, with the words that were turned off in it. A word that names nothing is turned off too. An item whose receipt is gone gets the words of the tags that it had by the receipt's note |
| A refund or another entry made from a purchase with its tags | starts with an empty note and gets the words |
| Set Note, Tags and People of a selection | §4.9 |
| CSV import, links that add a transaction | the words of the note, by the switch of the import |
| An entry added from a bank row, a notification or a receipt scan | turns off the words of the text that it copies |
| Merchant rename rules | change titles and categories, and no note |
| Attaching a file | adds its link at the end of the note. A `#` inside a link is no word |

---

## 6. Algorithms

Pure Dart in `struct/hashtags.dart` (words, names, search). The draft of a page is in `struct/noteLabels.dart`, writing saved
notes in `struct/labelNotes.dart`, and reading old ones in `struct/tidyLabels.dart`. All of it is written for both kinds.

### 6.1 Finding words, and names

`findNoteWords(text)` returns the words in order, each with its sigil, its start, its end and its name.

A sigil at position `i` starts a word when:

1. `i` is 0 or the character before it is whitespace, or one of `( [ { " ' “ „ « , ; :`. A letter, digit,
   `_` or `/` before it rules it out. This drops `abc#def`, `C#`, `a@b.com` and URL fragments. A sigil right after
   another word starts one too, so `#kfc#work@dan` has three.
2. It is not inside a link (`https://…`, `www.…`).
3. The next character is a Unicode letter or digit. `_`, `-`, marks, symbols and emoji are not.

The word runs over letters, marks, digits and `_`, plus `-`, `'` and `’` between two of those. It ends at the first other
character (space, newline, `.`, `,`, `!`, `)` and so on). A `'s` at the end is no part of it: `@dan's birthday` names "dan",
while `@O'Neil` names "O'Neil".

**A name follows the same rule**: a letter or digit first, then the characters of a word, at most 50 of them, and no
`'s` at the end. So every name
can be typed, and reading `#name` always gives back the name. `labelNameProblem` is the single check of every way a name is
made or changed. Existing names of up to 250 characters stay valid.

**What makes a new tag** needs at least one letter and at most 50 characters, and for `@` the first character must be a
letter: `#123`, `#2026` and `@5pm` make nothing. A word of digits still names an existing tag of exactly that name.

**Respelling a name** that breaks the rule (`typableName`), for old data and for spaces typed in the editor: every run of
characters that a name can't have becomes one `_`, and a `_` at the start or the end goes. A `'s` that is then at the end
loses its apostrophe. "road trip" gives "road_trip", "Mom & Dad" gives "Mom_Dad", "@dan" gives "dan", and "McDonald's 🍔"
gives "McDonalds". A name without any letter or digit, such as "🍕", gives "tag_" or "person_" with the first four
characters of its key, or with eight when another such name has the same four.

### 6.2 The same name

Two names are the same when their keys are equal: `labelKey(name)` is the name in lower case without accents, with `’` read
as `'`. "KFC" and "kfc" are one name, and so are "café" and "cafe". `road_trip`, `roadtrip` and `road-trip` are three. A
`#tag` and a `@person` never compare.

A word names the tag that has its key. That is one lookup in a map, which is built once per change of the tag list. The
word in the note keeps the spelling that the user typed.

**Every path keeps names unique:**

| Path | How |
|---|---|
| The editor | refuses a name that is taken |
| Typing, the list's create row, a CSV import, links | find the tag of the name before they create one |
| An update, a Cashew file, a restored backup | the pass of §6.4 merges duplicates |
| A sync | duplicates are merged after every merge that changed a tag (§7) |

**Merging duplicates** gives the same result on every device, in whatever order the tags arrive:

- **The key that stays** is the smallest one in text order.
- **The name's spelling** comes from the tag that was changed last. **The colour** comes from the one that was changed last
  among those that have a colour, and **the icon or emoji** likewise. Equal times go to the smaller key.
- It is archived only when all of them are, and takes the first place of theirs in the order.
- **Links** move to the key that stays. The notes don't change, because their words name it already.
- **The others are deleted with a delete log** that has their own last time and not the time of the merge. A change that
  another device made to one of them in the meantime therefore wins, comes back, and is merged again.
- **Stored filters** name tags by key: `transactionsListPageSetFiltersString`, `calendarPageSetFiltersString`,
  `searchTransactionsSetFiltersString` and `allSpendingSetFiltersString` in the settings. A key that is gone is replaced
  by that of the tag with its name, and dropped when there is none. Budgets, goals, widgets and rules hold no tags.

### 6.3 The draft of a page

The add and edit pages, the sheet of an item and Set Note keep a `NoteLabels`: the note; the words that are turned off; and
the words that the user didn't type since the page was opened. Nothing else is kept: **the selected tags are the tags that
the words of the note name, without those that are turned off.**

Every change of the note is read:

1. Finds the words, without the one under the caret while the notes box has the focus and its keyboard is open. The word
   under the caret keeps the state it had.
2. A turned-off word that is gone is forgotten.
3. Each other word names its tag, or a new tag of the page when there is none (§4.1).
4. A new tag of the page whose word is gone is dropped.

What was typed follows from the text: the common start and end of the old and the new text say what was inserted. A word
with an inserted character counts as typed, and so do a pasted word and one from the suggestion bar. What a tap on a chip
writes doesn't.

On a tap on a chip or a row of the list:

- **On**: when the note has the word, it is turned on. Otherwise the word goes to the end of the note, after a space unless
  the note is empty or ends in white space.
- **Off**: every word of the tag that isn't typed is taken out. When typed ones are left, the word is turned off.

A second tap on the same chip, with nothing changed in between, puts the note back exactly as it was before the first one.

A tag that is renamed or deleted while the page is open changes in every note of the page, also in the items of a receipt that
aren't saved yet (`LabelHolder`).

**Taking a word out** (`withoutNoteWord`) also tidies up around it. The same function serves a chip, the list, deleting a tag and
the bulk edit. The first rule that fits counts:

1. Brackets or quotes around nothing but the word go with it, and so does a `'s`.
2. When nothing but punctuation is left on the line, the line goes.
3. In a list, one separator goes with the word. A `,` or `;` is a separator, and so is a `-`, `/`, `·`, `|`, `+` or `&` with
   spaces around it. At the start of a line, a `:` after the word goes too.
4. The space before the word goes, or the one after it at the start of a line or a bracket.

Everything else stays as it is, also double spaces and words such as "and". Taking a word out never changes which other
words the note has. Where rules 1 to 4 would do that, only the word itself goes, or only its sigil when the word begins a
link: `#www.shop.example` without `#www` is `www.shop.example`.

| Note | Without `#kfc` | |
|---|---|---|
| `Lunch #kfc with @dan` | `Lunch with @dan` | one space goes |
| `#kfc lunch` | `lunch` | |
| `Lunch #kfc, then home` | `Lunch, then home` | the comma belongs to the text |
| `Lunch #kfc.` | `Lunch.` | |
| `Lunch (#kfc), late` | `Lunch, late` | empty brackets go |
| `Lunch (with #kfc)` | `Lunch (with)` | |
| `#kfc, #work, #home` | `#work, #home` | |
| `#work, #kfc, #home` | `#work, #home` | |
| `#work, #home, #kfc` | `#work, #home` | |
| `Lunch - #kfc - late` | `Lunch - late` | |
| `#kfc: 2 menus` | `2 menus` | |
| `#kfc#work` | `#work` | |
| `@dan at #kfc's` | `@dan at` | |
| `#kfc and #KFC` | `and` | every word of the tag goes |
| `#kfc lunch, #kfc dinner` | `lunch, dinner` | |
| `Lunch⏎#kfc⏎late` | `Lunch⏎late` | the empty line goes |
| `- #kfc⏎- milk` | `- milk` | |
| `#kfcdrive #kfc-ul #kfc_2 kfc x#kfc` | the same | other words, or no word at all |
| `https://a.example/#kfc` | the same | inside a link |

**Renaming** (`withNoteWordRenamed`) replaces only the words of the tag, and nothing around them:

| Note | `#lisbon` renamed to `#portugal` |
|---|---|
| `Trip (#lisbon), late` | `Trip (#portugal), late` |
| `#lisbon #Lisbon #lisbón` | `#portugal #portugal #portugal` |
| `#lisbon's trams` | `#portugal's trams` |
| `#lisbon_2025 #lisbon-trip lisbon` | the same |

**Adding** (`withNoteWord`) writes the word at the end:

| Note | With `#kfc` |
|---|---|
| (empty) | `#kfc` |
| `Lunch.` | `Lunch. #kfc` |
| `Lunch⏎` | `Lunch⏎#kfc` |
| `Lunch at kfc` | `Lunch at kfc #kfc` |
| `Lunch #KFC` | the same: it has the word |

On save, the note, the links, the turned-off words and the new tags are written in one database transaction. A new tag
whose name a stored tag has by then, such as one from a sync, is not created: the stored one is linked. A save that waits
for a merge to end can find that the merge changed a tag of the page. It does what an open page does then: a tag that was
merged into another one is linked there, a new name replaces the old one in the note, and the word of a deleted tag is
turned off. `storedLabel` finds the tag as the database has it, also for a tag that the user edits, deletes or adds to
several transactions at that moment.

### 6.4 Reading old notes

`tidyLabels` brings notes and tags together. The first start after an update runs it over everything (§4.7), and
a sync over what it brought (§7). For the old spellings it uses the rules of 7.3.0 (`struct/oldNoteNames.dart`), in which a
name with spaces matches as a whole and a `_` stands for a space.

1. **Plan**, in memory: each tag's new spelling (`typableName`), which tags then have the same name and the one that stays
   (§6.2). "road trip" and "road_trip" become one, and so do "Mom & Dad" and "Mom Dad".
2. **Per page of 500 transactions and receipts**, in one database transaction that also reads them, for each note:
   - words of a tag whose spelling changes get the new one;
   - a word that was declined before stays off, under its new key;
   - a word that the note of the linked bank row has too is turned off, unless the transaction has that tag;
   - every other word links its tag, archived ones too;
   - every linked tag that the note doesn't name gets its word at the end, or loses the link when the note
     is full (§4.10).

   A transaction or receipt with a word that no tag has waits for step 3.
3. **Create** the new tags, and go through the pages of what waits. A new tag's spelling is the one used most often, ties
   broken by the lower code point order. Its key follows from its name (a name-based UUID, as people from notes have since
   schema 1005) and its time is 2000-01-01 UTC, so two devices that read the same notes make the same row, and any change
   that a user made wins over it. A person that a user deleted after an earlier run is not made again: its words are turned
   off.
4. **Finish**, in one database transaction: read the tags again, write the new spellings and merge the duplicates. Then
   the flag is cleared.

**Receipts.** A word in the receipt's note counts for all of its items. A tag that all items have, and that no note names,
goes into the receipt's note; one that some items have goes into theirs. When the receipt's note names a tag that some of
its items lack, because the user took it off them, the word is turned off in the receipt's note and written into the notes
of the items that have the tag. No item gains or loses a tag that way. 7.3.0 left the words that were declined in a
transaction with one of its items when the transaction was split, so they turn off the same words in the receipt's note.

**It can stop anywhere.** Until step 4, tags keep their old names, and both spellings of a word name them. A pass that
starts again finds the finished pages in order and goes on. Running it twice changes nothing the second time. A second
flag, `labelsFromNotesWritten`, says that all pages are done. A start that finds it runs step 4 alone, because by then
"Mom & Dad" can be "Mom_Dad", and the old rules would read a plain "#mom dad" as that name.

**It is a cleanup that every device makes by itself** ([storage.md](storage.md) §5.1). It leaves `date_time_modified` alone,
so the rows get only the next version, and a change that a user made on another device wins over it. Two devices with the
same data come to the same result.

### 6.5 Suggested tags: recent

For the row and the sheet, once when they open:

- **Recent**: the tags that transactions use, the one on the most recently dated transaction first. The
  row and the sheet show the first 8 that are not selected.
- **Usage count** of a row: the number of links of the tag (one `GROUP BY` over the links, using the local
  index).
- **Row order** for tags and people: selected (in the order of the note), the words that are turned off, then Recent, then
  the labels that no transaction uses, in their own order. The row shows at most 8 of the unselected ones beside the
  selection; the box opens the rest.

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

Tags: "pebble_burger", "road_trip", "road", "café" and archived "old_flat". People: "dan", "maria".

**Example 1: typing.** The user types `Lunch #pebble_burger with @dan`. At the space after `burger` the tag is selected.
`@dan` is under the caret until the user types a space or leaves the field; then "dan" is selected.

**Example 2: a new tag.** `#kfc ` matches no tag. The chip "#kfc" appears, selected. The user deletes the `c`: the word is
open again and the chip is gone. They leave the field: "#kf" is selected as a new tag. They add the `c` and leave again:
"kf" is gone, "kfc" is there. They save, and the only new tag in the database is "kfc".

**Example 3: off, typed.** The user types `We are #winning `, and taps "#winning" off. The note stays, without a highlight.
They save, open the transaction a week later and fix a typo. "#winning" is still no tag, and no tag of that name exists.

**Example 4: off, not typed.** A saved note says `Harbor Museum #lisbon`. The user opens it and taps "#lisbon" off. The note
says `Harbor Museum`.

**Example 5: accents.** The note says `#cafe`. The tag "café" is selected, and the note keeps `#cafe`.

**Example 6: ignored.** In `Order #4821 paid, see https://shop.example/a#top, mail me@x.com`, there is no word: `#4821` has
no letter; the `#` after `a` is inside a link; `@x.com` follows a letter.

**Example 7: reinstalling.** The first installation read `#kfc` from the notes with 7.3.0, so the storage has a tag "kfc"
with the key `b9…`. The second one imports the same old backup with this version. The pass makes "kfc" with the key `4c…`
that follows from the name. The first sync brings `b9…`. Both have one name: `4c…` is the smaller key and stays, `b9…` goes
with a delete log, and its links move. The card had said "Tags created 1". Every device ends with one "kfc".

**Example 8: an old tag with a space.** The tag "road trip" is linked to four transactions. After the pass it is
"road_trip", and the card counts two notes that got a missing word:

| Note before | Note after |
|---|---|
| `To Rome #road trip` | `To Rome #road_trip` |
| `#road_trip fuel` | `#road_trip fuel` |
| `Hotel` | `Hotel #road_trip` |
| (empty) | `#road_trip` |

**Example 9: two devices, one name.** Phone and browser are both offline and both create "ski", the phone with a blue
colour, the browser a minute later without one. After they sync, "ski" is there once, blue, and has the transactions of
both.

---

## 7. Sync, backups, exports

| Data | Sync | Cashcaval backup and restore | CSV | Export to Cashew |
|---|---|---|---|---|
| Notes with their words | with the row | in the database file | in the Notes column | as they are |
| `tags`, tag links | tags as rows, links with the transaction | in the file | through the notes | as they are |
| `people`, person links | the same | in the file | through the notes | not exported (§7.1) |
| Turned-off words | with the transaction or the receipt | in the file | not exported | dropped |
| The pass's flag and the card's counts | device-local | not in a backup | — | — |

**A merge** that changes tags, people, transactions or receipts also runs these repairs, limited to what it took and in
the same database transaction. A sync that is cut off therefore leaves neither rows that aren't tidied nor a note that it
read before the user changed it. The open pages wait for the database while the merge writes, so it reads only the notes
that have a `#`, an `@` or a link, and most of them once. Each device does the same, and writes them as the cleanup of §6.4:

1. Duplicates are merged (§6.2).
2. The links of each transaction are read from its notes again, because the links that came along can name a key that was
   merged away. A link without a word goes, also when only one of the two devices took the word off the receipt. An item
   whose receipt is gone here, because this device made one payment of it, had the link by the note of the receipt, so its
   own note gets the word.
3. Where two devices changed the same thing, the note decides, with these exceptions. For them, the merge compares the
   names that both devices had before it with the ones after it:

| One device | The other, before it knew | After the sync |
|---|---|---|
| renames "lisbon" to "portugal" with Edit Notes | adds a transaction with `#lisbon` | its note says `#portugal`: the link names the renamed tag, and the note has one word that names nothing |
| renames it with Unlink | adds a transaction with `#lisbon` | the same: the new transaction wasn't among those that were unlinked |
| deletes "lisbon" | adds a transaction with `#lisbon` | the word is turned off: a deleted tag doesn't come back by itself |
| renames or deletes "lisbon" | attaches a file to a receipt with `#lisbon` | the same as for an added transaction: the note of the receipt is the newer one |
| takes `#lisbon` off a receipt | changes the amount of an item | the receipt and all of its items are without the tag |
| creates "ski" | creates "ski" | one tag (example 9) |
| edits the note of a transaction | edits it too | the newer version of the row wins, with its words, links and turned-off words as one |

**A device that still has 7.3.0** skips the files of a device with schema 1018 and says so in its sync sheet, until it is
updated. The updated device goes on reading the files of the old one. What such a file brings can have links without words,
spaces in names and duplicates, so the transactions and tags that the merge took go through `tidyLabels` with its rules for
old data. The old device never learns the new names, so its notes are read with the names in its own file: "Gift #Mom & Dad"
becomes "Gift #Mom_Dad", and a link to a tag that was merged away here goes to the tag with that name. A receipt that the old
version changed keeps its turned-off words (§5.1). When the old device is updated, it runs its own pass and comes to the
same result.

**A sync waits for the pass.** The other devices take data of schema 1018 for tidied. When an error left the pass of §4.7
undone, a sync runs it first. When it can't, the sync fails with a message that says where to report it, and the daily
backup is still made.

**Backups.** Both backup formats are the database, so everything round-trips. Restoring a backup from before schema 1018
runs the upgrade and the pass (§4.7).

**CSV.** The Notes column carries the words both ways. The switch of the import (TP-31) says how many tags and people the
file names and how many of them are new.

### 7.1 Export to Cashew

Cashew has no People, and its screens show no tags either: the tag tables exist only in its data files.

1. The export step `labelsExportStep` drops `people`, `transaction_to_person_links` and
   `transaction_dismissed_hashtags` with the other tables Cashew lacks, and the delete logs of people go with
   the log types above 8. Tags and tag links export as they are.
2. The notes are exported with their words, which is where Cashew's users can read them. The first item of a receipt gets
   the receipt's note, as before. Long notes are not cut: Cashew's last public source doesn't check the length either.
3. The export popup lists the loss (`lostKey`): "People are not exported. Tags are exported, and the notes keep their #names
   and @names."

Cashcaval's own data file keeps everything ([backup-and-sync.md](backup-and-sync.md)).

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

// What differs between the kinds: the sigil ('#', '@'), the icons and the translation keys.
class LabelKindSpec { … }

// Reads one kind. TagStore and PersonStore implement it over their tables.
abstract class LabelStore {
  Stream<List<Label>> watchAll();
  Future<List<Label>> getAll();
  Label draft(String name, {String? pk});
  Label changed(Label label, LabelChanges changes);
  Future<Map<String, List<String>>> pksOfTransactions(Iterable<String> transactionPks);
  Future<Map<String, int>> usageCounts();
  Future<List<String>> suggestedPks();
}
```

The code is in `struct/labels.dart`, and what changes a tag together with the notes is in `struct/labelNotes.dart` (§5.3).
`UnsavedLabels` there holds the new tags and people of a page (§4.1).
`NoteLabels` has one, and `CompositeDraft.unsavedLabels` is the one that a composite's page, its item
sheets and the receipt review share. A new label lives as long as a note of the page has its word. The
widgets take a `LabelKind`: `NoteLabelRow`, `LabelFilterRow`, `EditLabelsPage`, `EditLabelPopup`, and the entry chips (`UserTagChip` for tags, the same drawing with `@`
for people). The reading of notes (§6) works on words of both kinds.

A person later becoming different (a phone number, an avatar photo, a default account, what is owed to them)
adds columns to `People` and widgets that read `Person`; `Label` and `LabelStore` stay what they are, so
nothing for tags moves. Where a kind does not use the shared widget, it replaces the one case in
`LabelKindSpec`.

---

## 9. Code and tests

Code paths are relative to `budget/lib/` and tests to `budget/`.

| Part | Code | Tests |
|---|---|---|
| TP1 Words, names and search | `struct/hashtags.dart` | `test/hashtags_test.dart` |
| TP2 Tables, migration, saved notes, sync, export | `database/tables.dart`, `struct/labelNotes.dart`, `struct/sharedSync.dart`, `struct/cashewExport.dart` | `test/migration_test.dart`, `test/label_notes_test.dart`, `test/people_sync_test.dart`, `test/copied_labels_test.dart`, `test/cashew_export_test.dart` |
| TP3 Shared label layer, the tags and people pages | `struct/labels.dart`, `pages/editLabelsPage.dart`, `pages/editTagsPage.dart`, `pages/editPeoplePage.dart` | `test/labels_pages_test.dart`, `test/tags_test.dart` |
| TP4 Browsable lists | `widgets/browsableChips.dart`, `widgets/itemPickerSheet.dart`, `widgets/accountPicker.dart`, `widgets/selectCategory.dart`, `widgets/selectChips.dart` | `test/browsable_chips_test.dart`, `test/account_picker_test.dart`, `test/chip_highlight_test.dart` |
| TP5 Transaction page | `struct/noteLabels.dart`, `widgets/noteLabelWidgets.dart`, `pages/addTransactionPage.dart` | `test/note_labels_test.dart`, `test/note_labels_pages_test.dart`, `test/receipt_review_labels_test.dart` |
| TP6 Reading old notes, the card, the CSV switch | `struct/tidyLabels.dart`, `struct/oldNoteNames.dart`, `pages/homePage/homePageLabelsFromNotesCard.dart`, `struct/csvNoteLabels.dart`, `widgets/importCSVNoteLabels.dart`, `widgets/startProgress.dart` | `test/tidy_labels_test.dart`, `test/labels_from_notes_card_test.dart`, `test/csv_import_widgets_test.dart`, `test/start_progress_test.dart` |
| TP7 Filters, chips in lists | `pages/transactionFilters.dart`, `widgets/transactionEntry/transactionEntryTag.dart`, `widgets/transactionEntry/chipLine.dart`, `widgets/transactionsListLayoutSheet.dart` | `test/people_filters_test.dart`, `test/chip_line_test.dart`, `test/label_line_test.dart` |
| TP8 Renaming and deleting with the notes | `struct/labelNotes.dart`, `pages/editLabelsPage.dart` | `test/label_notes_test.dart`, `test/labels_pages_test.dart` |
| TP9 Several transactions at once | `widgets/selectedTransactionsAppBar.dart`, `widgets/bulkLabelsSheet.dart`, `widgets/setNoteSheet.dart` | `test/bulk_labels_test.dart`, `test/label_notes_test.dart` |

The page (TP5), the pass (TP6) and the questions (TP8) can't be released apart: the page relies on names and notes that the
pass has put in order, and the pass relies on the page not to undo it.

The tests cover, besides the rules above:

- **The tables of §6.3**, and random notes: taking a word out or renaming it leaves all other words as they were.
- **The reinstall of §3**, in both orders: the sync before the pass, and after it.
- **Two devices** that create, rename, merge, delete and turn off while they are offline, and the table of §7 row by row.
  Syncing once more changes nothing.
- **A device on 7.3.0** whose file has links without words, duplicates and names with spaces, also after its tags were
  merged and renamed here.
- **A pass that is cut off** after each page, before the last step and right after it, then runs again, and a pass that
  runs twice. **A merge that is cut off** while it tidies.
- **A user who saves a note** while a sync or the pass runs.
- **The round trip** of a backup, a Cashew file, a CSV file and Export to Cashew, with a note of more than 2,000 characters.
- **Full notes**: each row of §4.10, and a longer old note that is opened, edited and saved.
- **The page** at text scale 1.0 and 1.5 on a 360 dp wide screen.

---

## 10. Privacy

Tags, people and turned-off words stay on the device and in the user's own storage like other Cashcaval data. A person's
name is personal data about somebody else: it appears in the database, in the notes and in backups, in exports as text in
the notes, and nowhere else. Nothing here uses a network service or AI.

## 11. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| The pass writes into many notes | A user finds words in notes that they didn't write | Only tags that the transaction already had are written, at the end of the note; the card counts them; the `pre-upgrade-…` snapshot is the way back |
| A `#word` or `@word` in an old note that was no tag (`#1fan`, `@home`) | An unwanted tag | Deleting it with Unlink leaves the text and turns the words off, in one step |
| A tag that was renamed in 7.3.0 and whose old word is still in the notes | The pass makes a tag of the old word too, next to the renamed one | Nothing is lost: the transactions have both. Guessing which word is an old name could overwrite text that isn't one |
| A tag that was deleted in 7.3.0 and whose word is still in the notes | The pass makes it again | Its key was random, so nothing says which word it was. Deleting it again settles it for good |
| Merging two tags that were meant to be different ("Mom & Dad", "Mom Dad"; "café", "cafe") | One tag instead of two | They would be typed the same way; the snapshot is the way back |
| Prefix tags while typing | A tag named "k" at `#k` | The word under the caret is never applied |
| Typed words create tags with typing mistakes | Tags such as "pebble_buger" | The suggestion bar offers the right one while typing; a new tag is stored only with the transaction; the chip shows it at once |
| A code path writes a link or a note by itself | A link without its word | One place writes both (§5.3), and a test looks for other writers in the source |
| The pass on a very large database | A slow first start | Only notes with a word or a tag are read, in pages of 500, with progress on the start screen |
| A note is full | A tag can't be added, or is lost by the pass | The limit is four times the old one; every path says what it did (§4.10); no text is cut |
| Turned-off words out of step with the note after a sync | A tag appears or stays off | They travel in the same unit as the note and the links |
| The chevron box on every list | More UI on small phones | It shows from 4 items, takes 40 dp, and replaces the end of the row nowhere else |
| People in an export | Cashew has no people, so their links are lost | The notes keep the `@name` text; the popup says so |

## 12. Questions and decisions

> The part in brackets is the first one that depends on the decision.

1. **People in Export to Cashew [TP2].** **Decision:** people are not exported, and neither are tags
   made from them. The notes keep their `#` and `@` text, and the export popup lists the loss (§7.1). Cashew
   shows no tags, so tags and their links keep exporting as they are.
2. **Which words of old notes make tags [TP6].** **Decision:** all that count (§6.1), also one that is used once, without
   asking. A flow with a preview was one more thing to go through, and the second run of it doubled the tags.
3. **When the chevron box shows [TP4].** **Decision:** from 4 items for every list, always for tags and people; categories
   from 8.
4. **Search in Select account [TP4].** **Decision:** shown from 6 accounts, in every use of the
   sheet; below that the list is short enough to scan.
5. **Search focus [TP4].** **Decision:** the tag and people lists focus the search field on opening;
   the account and filter lists do not, so the keyboard does not hide a short list.
6. **Turned-off words in sync [TP2].** **Decision:** they travel with the transaction row, like tag links, so
   no new log type is needed and a newer remote row replaces them as one unit.
7. **Tags row order [TP5].** **Decision:** selected first, then the most recently used, then the rest; the
   other lists keep their order and scroll to the selection.
8. **Hiding People [TP3].** **Decision** (not built)**:** a setting, on by default, in More › People. Off
   hides the row, the page's tile and the `@` parsing, and keeps the data.
9. **Undoing the pass [TP6].** **Decision:** no undo. The safety snapshot is the way back.
10. **Duplicate names [TP2].** **Decision:** there are none. Every path finds the existing tag or merges (§6.2). Of two
    colours or icons, the newest stays, and equal ones are settled by the key.
11. **Accents [TP1].** **Decision:** they don't make another name: "café" and "cafe" are one. Phones often write without
    them, and typing must not create a second tag.
12. **Characters of a name [TP1].** **Decision:** letters, digits, `_`, and `-` or `'` inside: what can be typed after a
    `#`. So no spaces, none of `# @ [ ] { }`, and no other punctuation either. With "B&B" or "food/drink" as names, the
    reading would have to run up to the next space, and "#lunch,with Dan" would make the tag "lunch,with". No emojis either:
    a tag can have one as its icon. The card of §4.7 counts the old names that changed.
13. **Imports [TP6].** **Decision:** a CSV switch, on by default, that also creates; external accounts, notifications and
    receipt scans never make tags, and their words are turned off.
14. **Archived tags in notes [TP1].** **Decision:** typing the word selects the tag, and it stays archived. The word would
    otherwise be the only one that isn't what it says, and a second tag of that name can't be made.
15. **"Summary" filters [TP7].** **Decision:** the filter sheet of Transactions search, Calendar and account
    details. It is the filter UI of the all-transactions summary page too, so one change covers them.
16. **Categories strip [TP4].** **Decision:** gets the box from 8 categories; its sheet nests subcategories
    (the nesting is not built).
17. **Items of a receipt [TP5].** **Decision:** the words of the receipt's note count for every item; an item's note counts
    for that item only. In an item's sheet, the receipt's tags are fixed.
18. **`@names` and `#names` [TP6].** **Decision:** people and tags do not mix. A tag that is named "@dan" in old data becomes
    the tag "dan".
19. **Numbering [TP2].** **Decision:** schema versions 1005 and 1018, and log type 26.
20. **First character of a name [TP1].** **Decision:** a letter or a number, in any script, and nothing else.
21. **When a new tag is created [TP5].** **Decision:** with the transaction, not with the word or the tap that made it,
    so a typing mistake leaves no tag behind. A tag that saved transactions use can't be deleted from a
    transaction, only from the Tags page.
22. **Tags without a word in the note [TP5].** **Decision:** there are none. A chip writes and removes the word, and the pass
    writes the missing ones.
23. **Room in the note [TP2].** **Decision:** 2,000 characters, and every path handles a full note (§4.10). At 500, many
    old notes would have no room for the words of their tags.
24. **Which text stays when a chip is turned off [TP5].** **Decision:** what the user typed by hand since the page was
    opened. A word from an earlier visit is removed like any other, so nothing has to store who wrote it.
25. **Renaming a tag [TP8].** **Decision:** asks for Edit Notes or Unlink, and Cancel keeps the name.
26. **Deleting a tag [TP8].** **Decision:** the same two choices. With both, no later edit of the note brings the tag back.
27. **Several transactions [TP9].** **Decision:** Set Note has the tags and people of the page, and the edit sheet has Tags
    and People to add and remove them.
28. **Icons [TP3].** **Decision:** the archive box archives, and the eye shows and hides, on every page with such rows.

## 13. Out of scope

- Tag suggestions from the selected category (the existing note in `addTransactionPage.dart`).
- Amounts owed to a person, a person's contact details or avatar; the hook is §8.
- Hierarchical tags (`#trip/rome`).
- Merging two tags with different names, by renaming one to the other or otherwise.
- Tags from external rows, notifications or AI output, and AI suggestions of tags.
- Tag and people columns in the CSV export: the notes carry them.
