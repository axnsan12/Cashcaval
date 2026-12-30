# Merchant rename rules

How Cashcaval turns the merchant text of banks and notifications into the user's own names. Status: built.

- Mockups: [mockups/merchant-rename-rules.html](mockups/merchant-rename-rules.html). Screens are cited
  as **RR-nn**.
- Rules feed the external accounts in [external-accounts.md](external-accounts.md) (cited as
  "external plan §n", its screens as EA-nn).
- The decisions are in §10.

Sample data is invented: "ZipRide", "FreshMart", "GadgetHub", "Velmart", "Café Luna" and "Northbank" do
not exist. `UBER*APP*…` becoming "Uber" follows the same rules.

---

## 1. Goal

Banks, card statements and notifications write merchants as machine text:
`ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL`, `PAYFLOW*GADGETHUB.RO`, `FRESHMART 0423 LAKESIDE`. Users
rename them by hand, again and again. A rename rule turns such text into the user's name, here
"ZipRide", "GadgetHub" and "FreshMart", and optionally sets the category.

Cashcaval learns rules from the user's edits of transactions tied to a bank row. It matches by substring
with `*` wildcards, so one rule covers every variant of a merchant. Rules apply to incoming external
transactions (bank, statement, notification, scan) and, when the user wants, to CSV imports of Cashcaval
transactions. Past Cashcaval transactions keep their titles until the user applies a rule to them, and
even then only titles that still look like merchant text change. Rules never touch a title the user
typed.

## 2. User stories

1. A user's bank writes `ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL`. The user renames one to "ZipRide", and
   Cashcaval offers to rename all of them.
2. New card rows arrive already named "ZipRide", in the user's Transport category.
3. The user can see and edit their rules, and test a pattern against their own merchants before saving
   it.
4. When two rules name the same merchant differently, Cashcaval shows the user and lets them pick.
5. Cashcaval proposes rules for merchants the user has already named the same way several times.
6. Renaming a transfer to a friend does not create a rule.
7. A CSV import can use the same rules.
8. Old transactions keep their titles unless the user asks. When they do, they see which ones change
   first, and they can still ask long after creating the rule.
9. A user names a line of a scanned receipt "Milk" once, and later scans show "Milk" for the same printed name.

---

## 3. What Cashew does today

- **No rename rules.**
- **Associated titles** (`associated_titles`, called smart labels in the code): a title, or a part of
  it, picks a category (`getSimilarAssociatedTitles`, `is_exact_match`). They sync and are part of
  Cashew's format. They rename nothing.
- **Notification templates** (the 5.4.3 code in Cashcaval): the title is the text between two
  delimiters, lower-cased with the first letter capitalised, so `ZIPRIDE*TRIP` becomes
  "Zipride*trip". Cashew backups from schema v47 on add `default_title`, one fixed title for every
  match of a template. That is the closest Cashew's data comes to renaming.
- **CSV import** (`widgets/importCSV.dart`): titles are imported as they are.

Cashcaval keeps associated titles. A rule may set a category, and then it wins over associated titles.
When the rule sets none, associated titles still choose the category from the new name (§6.7).

---

## 4. UX

### 4.1 Rule list (RR-01)

Edit Data → Merchant Names, on the More page and under Settings → General, and in the sidebar of a wide layout. Also reachable from an external account page and
from the "Manage rules" link of RR-02.

- A search field (pattern, name or merchant).
- **Suggested from your history**: a card with a count, which opens RR-08.
- **Rules**: one row per rule. The pattern in monospace, an arrow, the name. Below, small chips: the
  account it is limited to ("All accounts" or "Northbank card"), the category if any, the origin
  ("Learned", "Manual", "From history"), and "Matches 14". A rule that doesn't apply to shadow accounts shows where it
  applies instead of the count, such as "Receipts". A red chip "Conflict" when another rule
  names some of the same merchants differently (§4.4).
- **Off and declined**, collapsed: rules the user turned off, and merchants the user said never to
  ask about again.
- "+" opens a new rule (RR-05). A tap opens the rule. A long press offers Turn off and Delete.
- Back from the editor, a snackbar offers to rename past transactions when any qualify (§4.9).

### 4.2 Learning from an edit (RR-02, RR-03)

Cashcaval offers a rule only when the user renames something tied to an external transaction:

- the title of a transaction created from an external transaction (EA-26), when it differs from the
  display name;
- the title of a Cashcaval transaction linked to an external transaction, when the old title came from
  merchant text (§6.4, step 1);
- "Rename merchant" on an external transaction (EA-23). The sheet that asks for the new name suggests the same
  names as the rule editor ("Name suggestions" in §4.3), and Next opens that editor.

It offers none for a transaction without an external transaction, however raw its title looks: a
"Zipride*trip" imported from Cashew, or from a CSV file, that no bank row links to. It offers none for
a title typed from scratch, or for a counterparty that looks like a person (§6.4). In these cases the
edit renames that one transaction. A rule that covers the merchant, learned elsewhere or added by
hand, still renames such raw-looking titles when the user applies it to past transactions (§4.9).

Each of the three edits above makes its rule in the rule editor (RR-05), the one that "Add a rule" opens. The editor
starts with the learned pattern, the typed name, all accounts, and the merchant text as the example. When an active rule
already has the pattern and names the account's rows, the editor opens that rule, with the new name and category
in its fields. A second rule of the same pattern would only repeat it.

**The question** (RR-02), a bottom sheet after creating from an external transaction. It only asks. Its mockup
also holds the fields that the editor has.

- Title: "Rename all ZIPRIDE* to ZipRide?"
- The merchant text it learned from, `ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL`, small and faint.
- "Matches 14 bank and statement rows."
- Buttons: **Create rule** and **Just this one**, and the text links **Never for this merchant** and
  **Manage rules**.

**Create rule** opens the rule editor. Its category is the one the user chose for the transaction. It is empty
for Balance Correction (a transfer's leg), and when a notification template filled in its default category and
the edit kept it.

- After Save, the question closes. The editor offers to rename past transactions (§4.9), and with none to
  rename, a snackbar says "Rule saved".
- Leaving the editor without saving makes no rule and comes back to the question, where the other answers are
  still there. The Cashcaval transaction keeps the title the user gave it in any case.

**After editing a title** (RR-03): on a transaction linked to an external transaction, the edit page
closes as usual, and a snackbar reads "Renamed to ZipRide. Rename all ZIPRIDE*?" with the action
"Rename all", which opens the question (RR-02). A snackbar keeps ordinary edits fast.

"Just this one" stores nothing. Cashcaval then waits 30 days before it offers a rule for the same
merchant key again; the keys it asked about live on the device only. "Never for this merchant"
stores a declined rule (§5) with the learned pattern, so no device asks again.

**"Rename merchant"** asks no question between the name and the editor. An external transaction takes its name
from the rules or from the merchant text, so it can't keep a name of its own as "Just this one". No category
is filled in. The editor also opens when Cashcaval offers no rule by itself, such as for a person (§6.4); such a rule counts as
manual. After Save, the detail page shows the new name and "Renamed by rule …" (RR-09). Leaving the
editor without a rule asks for the name again, with the typed name in the field.

### 4.3 Rule editor and testing (RR-04, RR-05, RR-06)

**Editor** (RR-05), which is also the rule's page:

- **Pattern** (RR-04), as the words of a merchant or as text. See "Pattern" below.
- **Name**, the output, with suggestions under it while the field has focus (see "Name suggestions").
- **Category** (optional) and subcategory. The rule's category wins over associated titles. Left
  empty, associated titles pick the category from the new name (§6.7).
- **Account**: All accounts, or one external account.
- **Applies to**: three chips, all on by default: Shadow accounts (bank, statement, notification and
  scan rows), CSV imports and Receipts (the shop of a scanned receipt). At least one stays on, so a rule can be for
  receipts alone. With an account chosen, a rule applies to receipts scanned into the Cashcaval account that this
  account mirrors.
- **On** switch.
- **Learned from**: up to five merchant texts the rule came from. Creating a rule from a rename adds its text to
  those of the rule that it changes.
- **Apply to past transactions**: a row with the number of raw-looking titles the rule would rename,
  "9 titles still look like merchant text", which opens the preview (§4.9, RR-12). With none, it reads
  "No past titles to rename" and does nothing.
- **Test** (below) and "Matches 14", which lists the merchants.
- **Save**. A snackbar then offers to rename past transactions when any qualify, also after a save that
  changed nothing (§4.9).
- Delete, in the app bar. It asks first.

**Pattern** (RR-04). The mockup shows this as a sheet of its own. In the app it is a part of the editor, and a link
at the end of its header switches between two ways to edit the same pattern:

- **Words**: a merchant key as token chips. A tap chooses a token or leaves it out, in any combination, and at
  least one stays chosen. A left-out token becomes `*`, and chosen neighbours keep the text between them: VEL and
  LAKESIDE of `VEL 0047 LAKESIDE C5` make `VEL*LAKESIDE*`. Two chips pick "Starts with" or "Contains".
  "Starts with" needs the first token, so picking it chooses that token. Leaving the first token out turns the
  pattern into "Contains" until the token is chosen again. The pattern shows in a box under the chips. A tap on the
  box, or "Edit as text", turns it into the text field.
- **Text**, with help text: "`*` matches anything. Without `*` at the start or the end, the merchant must
  start or end with this text." Typed text shows in upper case and without diacritics. Its other characters stay
  as they are typed, and the saved pattern is normalised (§6.2). "Pick words" leads back to the chips.

The chips show the key of a text the rule was learned from, or else of a merchant that the rule matches: the
first one that has the words of the pattern. The editor opens with the words when a choice of tokens makes the pattern,
and with the text otherwise. A new rule from the rule list has neither a text nor a match, so it opens with
the text, and "Pick words" appears once the typed pattern matches a merchant. A pattern that no choice of tokens
makes shows without chosen tokens and stays as it is until the user taps one.

Under the pattern, the guards of §4.8 and up to three of the matched merchants, each with its current name,
follow every change. "Too short" shows at once for words, and for text after the first Save, because typed text
starts out short.

**Name suggestions.** The name field, here and in "Rename merchant", suggests existing names as the user
types, in the look of the add-transaction page's title field. Taking a suggestion fills the field, puts
the cursor at its end and keeps the focus, so the keyboard stays and the user can edit the text. The
list then stays hidden until the text changes again.

- **Sources**, in this order: the names of the user's other rules; the titles of the user's Cashcaval
  transactions, which the editor already loads for its checks; and the associated titles of the
  add-transaction page (`getAllAssociatedTitles`, the data behind that page's suggestions). Titles
  that hold a `*` or a web address are merchant text and never suggested.
- **Matching** ignores case, diacritics (`foldForSearch`) and extra spaces. Titles that differ only in
  those are one entry, shown in the spelling that transactions use most.
- **Ranking:** names that start with the typed text come before names that only contain it. Within each
  group the sources keep their order above; transaction titles go by number of uses, then by the date
  of their last use, and the rest alphabetically. A rule's name outranks a more used transaction
  title because the user chose it for a merchant, and reusing it keeps one spelling for one merchant.
- **Left out:** a name that equals the typed text exactly. One that differs only in case stays, so the
  user can fix a spelling.
- **Cap:** 6 rows, and fewer when the keyboard leaves little room: the rows that fit above it, at least
  3. The page scrolls so that the last row sits above the keyboard.
- **Speed:** the index (folded titles, counts, dates) is built once when the editor loads. A keystroke
  filters its distinct titles and sorts the matches; nothing queries the database.
- **Category:** a name goes with a category when it has one, and picking it fills the category field
  (RR-05) with that category and subcategory. A rule name takes the category of its rule. A transaction
  title takes the category most of its transactions use. An associated title takes its own category.
  A name from the empty-field list has none. The category is filled only while the field is empty or
  holds what an earlier pick filled, so a category the user chose or the rule already had stays. Typing
  or picking another name afterwards does not clear it.
- **Empty field:** the field suggests the names the merchants that the pattern matches would show
  without the rule, busiest merchant first, then the texts the rule was learned from: for
  `EA*BARSHAKER.RO`, "Barshaker.ro" and "Barshaker" (a domain with and without its suffix). The user
  picks one or types another name.

**Test** (RR-06): a field prefilled with a recent merchant text, with a picker of recent external
transactions. Under it:

- the normalised key, with the parts the pattern matched highlighted;
- the result: which rule wins and the name it gives;
- other rules that match, and why they lose ("less specific", "lower priority");
- "Your merchants": every merchant key this pattern matches, as "now: X → will be: Y", or "stays X:
  rule Z wins".

### 4.4 Conflicts between rules (RR-07)

A conflict is two rules that give different names to at least one of the user's merchants, where
neither rule narrows the other (§6.6). The red chip on both rules opens RR-07:

- "2 rules name FRESHMART EXPRESS differently."
- Both rules with their names.
- The merchants both match, with their rows.
- Why one wins today: "FreshMart wins because its pattern is longer."
- Choices: "Use FreshMart for these", "Use Express Fuel for these" (sets the priority, §6.3), "Edit
  FRESHMART*", "Edit *EXPRESS*".

Saving a rule that creates a conflict shows the same screen before the rule is saved.

### 4.5 Suggestions from history (RR-08)

When external transactions link to Cashcaval transactions, Cashcaval sees how the user names each merchant.
For a merchant key with at least 3 links where one name holds at least 60 % of them, it proposes a
rule: "PAYFLOW*GADGETHUB.RO → GadgetHub, 8 of 9 named this way". Each row has
"Add" and "Dismiss". "Add all" adds every suggestion shown. Dismissing stores a declined rule.

The list says, at the bottom: "Transfers to people aren't suggested: you name them by what they were
for."

The same suggestions appear once as a card in the review queue after a first large import, such as
two years of PSD2 history.

### 4.6 Where renamed names show (RR-09)

- External transactions list (EA-22): the renamed name, and the raw text below in small faint type.
- External transaction detail (EA-23): "Renamed by rule ZIPRIDE* → ZipRide", with "Edit rule".
  Without a rule: "Name from merchant text", with "Rename merchant".
- Review queue cards and the create-from-external page use the renamed name.

### 4.7 Imports and notification parsing (RR-10)

- **Notifications, statements, scans, PSD2 and Splitwise** are sources of external accounts, so rules
  apply to all of them in one place: the merge step (external plan §7.2.4). There is no separate
  switch.
- **CSV import of Cashcaval transactions** (`widgets/importCSV.dart`): the column screen gains a switch,
  "Apply rename rules to titles", on when any rule matches. It shows "3 rules match 41 rows" and a
  before-and-after preview of three rows. A category column in the file wins over a rule's category.
  Only titles that still look like merchant text change: titles with digits, `*` or a web address,
  and titles in capitals, as bank exports write them. "ZipRide to the airport" stays.

### 4.8 Guards (RR-11)

| Case | What Cashcaval does |
|---|---|
| Pattern shorter than 3 letters or digits, all its segments together | Refuses to save: "Too short to be safe." |
| Pattern matches more than 50 of the user's merchant keys, or at least 5 that are more than 20 % of them | Warns: "Would rename 340 merchants, 34 % of yours." Saving needs a second tap |
| Counterparty looks like a person (§6.4) | No rule offer; the rename applies to this transaction only |
| Raw-looking title on a transaction without an external transaction, such as one imported from Cashew (§6.4, step 1) | No rule offer; the rename applies to this transaction only. A rule that covers the merchant still renames such titles through "Apply to past transactions" (§4.9) |
| The user has named this merchant several ways, none with 60 % | The question's default becomes "Just this one", with the note "You've named this merchant 4 different ways." |
| The pattern matches merchants that a declined rule covers | Warns and lists them |

### 4.9 Renaming past transactions (RR-12)

A rule renames external transactions as soon as it is saved (§6.7). Cashcaval transactions keep their
titles until the user asks, and Cashcaval offers to rename them in two places of the rule's page (RR-05):

- the row "Apply to past transactions", with the number of raw-looking titles the rule would rename;
- after every save, including a save that changed nothing, when at least one raw-looking title
  qualifies: a snackbar on the page that the editor closes to, "Rule saved. Rename 9 past transactions
  too?", with "Review". Nothing is renamed unless the user taps it.

The row and the snackbar open the preview (RR-12): the rule, then each qualifying transaction with its
title, date, account and amount, all ticked. Unticking a row keeps that title. The button, "Rename 8"
with one row unticked, renames the ticked ones in one step, and a snackbar offers Undo for all of
them. Each ticked transaction takes the rule's name and, when the rule has a category, that
category too; the preview shows both changes per row ("Zipride*trip → ZipRide · Other → Transport").
Undo restores titles and categories.

The preview uses the rule as the editor shows it. When the editor has unsaved changes, the button
reads "Save and rename 8" and saves the rule too.

Only raw-looking titles (§6.4, step 7) ever appear, whether a bank row links to the transaction or
not. "Zipride*trip" from Cashew's notification parsing qualifies; "ZipRide to the airport" does not.
Titles the user wrote are never touched.

### 4.10 Item rename rules (RR-13, RR-14)

An item rename rule is the user's own name for a line of a scanned receipt. It comes from the review of a scan
([composite-transactions.md](composite-transactions.md), "The names of the lines"), without a question: renaming a line
makes one, another name replaces it, and the printed name again removes it.

Edit Data → Receipt Items (RR-13) is a page of its own beside the merchant rules, because a user
can have hundreds of these names. Each row shows the printed name, an arrow and the user's name, with a chip for the
category if any, by the user's names. A search looks through both names. The page has no "+", since a rule needs the
exact text that a receipt printed.

A tap opens a sheet (RR-14) with the name, the category, which can be removed, "Delete" and "Save". The printed name can't be changed.
Deleting asks first, and items that are saved already keep their names.

---

## 5. Data model

The table lives with the external account tables in `lib/database/externalTables.dart` (external plan
§6.2) and came with the same migration, to schema version 1004 (external plan §6.4).

```dart
enum RenameRuleOrigin { manual, learned, fromHistory, declined }

// MerchantRenameRules.appliesTo stores these as bits, the one for receipts the other way round.
const int renameRuleAppliesToExternalRows = 1;
const int renameRuleAppliesToCsvImport = 2;
const int renameRuleAppliesToReceipts = 4;

@DataClassName('MerchantRenameRule')
class MerchantRenameRules extends Table {
  TextColumn get merchantRenameRulePk => text().clientDefault(() => uuid.v4())();
  // A normalised glob pattern (§6.2), such as "ZIPRIDE*".
  TextColumn get pattern => text().withLength(max: NAME_LIMIT)();
  TextColumn get displayName => text().withLength(max: NAME_LIMIT)();
  // Optional. When set, it wins over associated titles (§6.7).
  TextColumn get categoryFk =>
      text().references(Categories, #categoryPk).nullable()();
  TextColumn get subCategoryFk =>
      text().references(Categories, #categoryPk).nullable()();
  // Null: every account. Otherwise the rule applies only to this external account's rows.
  TextColumn get externalAccountFk => text().nullable()();
  IntColumn get appliesTo => integer().withDefault(const Constant(3))();
  IntColumn get origin => intEnum<RenameRuleOrigin>()();
  // Declined rules are stored turned off.
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  // Conflict resolution raises it. A higher priority wins (§6.3).
  IntColumn get priority => integer().withDefault(const Constant(0))();
  // Up to five raw merchant texts the rule was learned from.
  TextColumn get examples =>
      text().map(const StringListInColumnConverter()).nullable()();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {merchantRenameRulePk};
}
```

- **Receipts** are the third bit of `appliesTo`, and it is set when the rule leaves them out. A rule that was stored
  with the default, 3, applies to receipts too, and a rule for receipts alone is 0. An older version of Cashcaval ignores
  the bit and applies such a rule to nothing.
- **Item rename rules** (§6.9) are rows of this table too, marked by the fourth bit of `appliesTo`
  (`renameRuleIsForItems`). `pattern` holds the printed name and is no pattern. Such a row leaves out all three
  targets and is stored turned off, because a version of Cashcaval that doesn't know the bit takes it for a merchant
  rule: it applies and compares rules that are on, so it lists the row under "Off and declined". There, the row also
  counts among the rename rules of every shadow account, and the rule editor suggests its name and category.
  `getRules` and `watchRules` leave these rows out, and `getItemRules` and `watchItemRules` return them.
- **No hit counters.** Counting hits would make machine code write a row the user edits, and sync
  could then drop the user's edit (external plan §6.1, principle 2). "Matches N" is computed when the
  list or the editor opens.
- **Log type**: `MerchantRenameRule`, after the external account values (external plan §6.3). Its
  value is 25.
- **Sync**: an entry in `syncedTables` without parents. Rules are user-written only.
- **Unlinking an account** (external plan §5.8, EA-36): its account-limited rules become global. The
  unlink sheet says so and lists them, one line per rule as pattern → name: "3 rename rules for this
  account will apply to all accounts: *EXPRESS* → Express Fuel, …". Deleting them would throw away the
  user's work.
- **Backups and exports** (external plan §6.7). Cashcaval reads Cashew exports, which hold no rules.
  Cashcaval's own backups and exports round-trip the table. **Export to Cashew**, a separate action,
  leaves it out and copies nothing into `associated_titles`: a rule turns merchant text
  into a name, while an associated title turns a title into a category. Once transactions from a
  Cashew file link to external rows, editing one can teach a rule (§4.2), and suggestions from history
  (§4.5) can start from them.
- **Device-local**: only the merchant keys the user answered "Just this one" for, with the date, in
  SharedPreferences outside `userSettings`.

---

## 6. Algorithms

Pure Dart in `lib/struct/merchantNames.dart` (normalising, similarity, fallback names; shared with
external accounts) and `lib/struct/renameRules.dart` (patterns, order, learning, conflicts).

### 6.1 Normalising merchant text

`normalizeMerchant(text)` returns the merchant key. The per-bank and per-source parsers have already
cut the merchant out of the surrounding text; this step cleans what is left.

1. Unicode NFKD, drop combining marks, upper case. "Café Luna" becomes `CAFE LUNA`.
2. Keep A–Z, 0–9, space and `* . & ' / + - # ?`. Every other character becomes a space. `?` stays,
   because some banks replace characters they cannot encode with `?`.
3. Drop leading words that only say how the payment was made: `POS`, `EPOS`, `PURCHASE`, `CARD`.
4. Collapse spaces and trim.
5. Strip noise tokens from the end, one at a time, while they match and at least one token stays:
   - dates (`03/11`, `03.11.2026`, `2026-11-03`) and times (`18:42`);
   - numbers of 3 or more digits, `#123`, terminal and reference tokens (`TID:…`, `RRN…`);
   - card masks (`****4821`, `XX4821`);
   - web addresses that are not the first token (`HELP.ZIPRIDE.COM`), unless only a processor prefix
     stands before them (see "Web addresses" below);
   - ISO 3166 country codes of 2 or 3 letters (`NL`, `ROU`).
6. Collapse spaces again.

| Raw text | Merchant key |
|---|---|
| `ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL` | `ZIPRIDE *TRIP` |
| `ZipRide*Eats 2611` | `ZIPRIDE*EATS` |
| `FRESHMART 0423 LAKESIDE` | `FRESHMART 0423 LAKESIDE` |
| `PAYFLOW*GADGETHUB.RO` | `PAYFLOW*GADGETHUB.RO` (the first token is never stripped) |
| `Caf? Luna SRL` | `CAF? LUNA SRL` |
| `EPOS 03/11/2026 CAFE LUNA` | `CAFE LUNA` |
| `EA*BARSHAKER.RO` | `EA*BARSHAKER.RO` |
| `PAYU BARSHAKER.RO` | `PAYU BARSHAKER.RO` (the address is the merchant) |

**Web addresses.** A web address is a word that ends in a two-letter domain or in `COM`, `NET`, `ORG`,
`INFO`, `BIZ`, `APP`, `SHOP`, `STORE`, `ONLINE` or `SITE`, with an optional path. A `*` ends a word when
Cashcaval looks for one, so `EA*BARSHAKER.RO` holds one. Whether it is noise or the merchant depends on
what stands before it:

- **Noise** when a merchant name stands before it. `ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL` keeps
  `ZIPRIDE *TRIP`. The merchant name has said who was paid, and the address only repeats it.
- **The merchant** when nothing stands before it, or only a processor or terminal prefix does. Such a
  prefix is a known facilitator (`PAYU`, `SUMUP`, `SQ`, `PAYPAL`, `GOOGLE`, `ZTL`, `PAYFLOW`) or payment
  word (`POS`, `EPOS`, `PURCHASE`, `CARD`), each with or without a `*` or `/` after it; a code of 1 to
  3 letters followed by `*` (`EA*`, `SP *`, `TST*`); or a lone `*`; and any run of these
  (`PAYPAL *EA*SHOP.RO`). The address is then not stripped from the key.
- **The merchant** also when only words of 1 to 3 letters stand before it and no `*` follows them
  (`EA BARSHAKER.RO`, `EA SP BEANBAG.COM`). A name that short would stand for a much longer text, so
  the longer address is the better name. A word of 4 letters or more (`ZIPRIDE BARSHAKER.RO`) or one
  with a digit is a merchant name, and the address stays noise.

The key stays compatible with the one stored before: a text with a `*` before the address
(`EA*BARSHAKER.RO`, `SP *BEANBAG.COM`) and an address alone (`BARSHAKER.RO`) already kept it, because
the first token is never stripped and `*BEANBAG.COM` is not a web address. The key changes only for a
facilitator, payment word or short code separated from the address by a space, as in `PAYU BARSHAKER.RO`
and `EA BARSHAKER.RO`, which used to give the key `PAYU` and `EA` for every such merchant. The key keeps every part of the text it kept
before, so two domains never share a key. Variants of one domain (`EA*BARSHAKER.RO`, `BARSHAKER.RO`,
`WWW.BARSHAKER.RO`) have different keys, as they had. Neither rules nor matching need them equal: the
pattern §6.4 learns, `*BARSHAKER*`, matches all of them, and the text similarity of §6.7 scores them 1.
A merchant key identifies a row in the scan references (`a:<date>|<amount>|<merchantKey>`, external plan
§7.1.2) and in refund matching, so a key that changed for stored rows would duplicate scan rows and
unlink refunds. Nothing is migrated.

### 6.2 Patterns

- A pattern is stored normalised, in the character set of §6.1. `*` matches any run of characters,
  including none.
- A pattern that does not start with `*` must match at the start of the key. One that does not end
  with `*` must match up to the end.
- The literal segments are the parts between `*`s. They must appear in the key in order.
- A `?` in the key matches any one character of a segment.
- **Specificity** is the number of literal characters.

`patternMatches` in `struct/renameRules.dart` implements this.

`UBER*APP*` has two segments: the key must start with `UBER`, and `APP` must follow
somewhere after it.

`patternOfTokens` makes a pattern from chosen tokens of a key (§6.4, step 3), and `tokensOfPattern`
finds the tokens of a pattern again. Learning and the words of the rule editor (RR-04) share them, so a learned
pattern always opens with its tokens chosen.

### 6.3 Which rule wins

For a key, Cashcaval takes the enabled rules that match it, apply to the target (external rows, CSV
import or receipts) and apply to the account (global, or limited to this account). The winner is the first by:

1. higher `priority`;
2. limited to this account before global;
3. higher specificity;
4. anchored at the start before not;
5. manual before learned and from history;
6. newer `dateCreated`;
7. smaller primary key.

The order is total, so every device picks the same rule.

### 6.4 Learning a pattern from a rename

Input: the raw merchant text, its key K, and the user's new name N.

1. **Is there merchant text?** Only a transaction created from or linked to an external transaction,
   or the external transaction itself ("Rename merchant"), qualifies. Without one there is no offer,
   however raw the old title looks. The old title came from merchant text when it equals the external
   display name, the raw counterparty, or the fallback name (§6.7), or when it contains digits, `*` or
   a web address. Otherwise there is no offer.
2. **Person check.** No offer when the row is a transfer or settle-up (`kindHint`) whose counterparty
   is 2–4 alphabetic words without digits, `*`, `.` or a legal form; when K matches a Splitwise
   friend's name; or when the user has linked K to at least 2 different names and none holds 60 %
   (people map to as many names as there were shared bills).
3. **Tokens.** Split K on spaces, `*`, `/` and `.`, keeping positions: `ZIPRIDE *TRIP` gives
   [ZIPRIDE, TRIP]. Fold N the same way and drop its spaces: "ZipRide" gives `ZIPRIDE`, "Café Luna"
   gives `CAFELUNA`.
4. **Anchor.** Find the first run of consecutive tokens whose concatenation equals folded N, or starts
   with it, or that N starts with when the run has at least 4 letters. Known payment facilitators
   (`PAYU`, `SUMUP`, `SQ`, `PAYPAL`, `GOOGLE`, `ZTL`, and in the samples the invented `PAYFLOW`) are
   never the anchor.
   - Anchor at the first token: "starts with" pattern, the text of K up to the end of the anchor plus
     `*`. `ZIPRIDE *TRIP` → `ZIPRIDE*`. `CAFE LUNA SRL` → `CAFE LUNA*`.
   - Anchor later: "contains" pattern. `PAYFLOW*GADGETHUB.RO` → `*GADGETHUB*`.
5. **No anchor** (the new name is unrelated, such as "Gym", or the merchant is written with fewer than
   4 letters): the leading tokens before the first token with a digit, if they hold at least 4 letters,
   as "starts with"; else the longest token of 4 or more letters as "contains".
   `SP 4411 NORTHGYM` → `*NORTHGYM*`. The longest token can be a city, which names no merchant. So the
   leading tokens stay in front of it, as "starts with", when they hold 3 letters or when N starts with
   them: `VEL 0047 LAKESIDE C5` → `VEL*LAKESIDE*`. Facilitators don't count as leading letters. Nothing
   qualifies: no offer.
6. **Checks.** A declined rule that matches K blocks the offer. The guards of §4.8 apply.
7. **Past transactions.** The raw-looking titles are those of Cashcaval transactions in scope (the Cashcaval
   account linked to the rule's external account, or every account for a global rule), linked to an
   external transaction or not, whose title equals, ignoring case, the raw counterparty, the old
   display name or the fallback name of a key the pattern matches, or whose normalised title the
   pattern matches while still containing digits, `*` or a web address. RR-12 lists them, and
   nothing else is ever renamed (§4.9). Titles the user wrote stay as they are.

### 6.5 Suggestions from history

For each merchant key with at least 3 Cashcaval transactions linked to its external transactions:

1. Count the linked titles that the user wrote, trimmed and ignoring case. Titles that came from
   merchant text (§6.4, step 1), such as a raw "Zipride*trip" from notification parsing, are not
   names the user chose and don't count; at least 3 titles must remain.
2. If one title holds at least 60 %, no enabled rule matches the key yet, no
   declined rule covers it, and the person check of §6.4 passes, propose the pattern that §6.4 learns
   from the key and that title.
3. Rank the proposals by link count.

### 6.6 Conflicts

Two enabled rules conflict when both match at least one key in the user's data, they give different
names (ignoring case), and neither narrows the other. Rule B narrows rule A when A's pattern, used as
a glob, matches B's pattern text. `ZIPRIDE*` matches the text `ZIPRIDE*EATS*`, so `ZIPRIDE*EATS*`
narrows it: the narrower rule wins by specificity, and that is intended. `FRESHMART*` and `*EXPRESS*`
do not match each other's text, so they conflict on `FRESHMART EXPRESS`.

The keys checked are the merchant keys of the user's external transactions plus the normalised
titles of Cashcaval transactions that came from merchant text. Cashcaval computes conflicts when the rule
list opens and when a rule is saved; nothing is stored.

Choosing a winner on RR-07 sets the winner's priority to one more than the highest priority among the
rules in that conflict.

### 6.7 Applying rules, and names without a rule

| Where | What | When |
|---|---|---|
| External transactions | `displayName` and `renameRuleFk` (external plan §7.2.4) | At merge time; again after any rule change |
| Create from an external transaction (EA-26) | Title = display name. Category = the rule's category, else associated titles on the new title (`getSimilarAssociatedTitles`) | On create |
| Notifications, statements, scans, PSD2, Splitwise | Through the external transactions above | — |
| CSV import of Cashcaval transactions | Title column → rule name, when the switch is on. A category column wins over the rule's category | On import |
| Past Cashcaval transactions | Raw-looking titles (§6.4, step 7) → rule name, and the rule's category when it has one | When the user confirms RR-12 |
| Scanned receipts | The shop's name → rule name, which becomes the title of a new transaction ([composite-transactions.md](composite-transactions.md), "The shop's name") | When the scan is read |
| Lines of scanned receipts | Never. Item rename rules (§6.9) name them | — |
| Titles typed by the user | Never | — |

Wherever a rule's category applies, it wins over associated titles; a rule without a category leaves
the choice to them.

After a rule is added, edited or deleted, Cashcaval recomputes the display names of the external
transactions whose keys the old or the new pattern matches, and of those the rule named before. The
work runs in one database transaction and writes only changed rows (external plan §6.1, principle 3).
A sync that brings rule changes from another device refreshes the display names the same way, through
the consolidation that follows every sync (external plan §7.2.3).

**Fallback name** when no rule matches: take the raw counterparty with its original case and
diacritics, apply the stripping of §6.1 steps 3–5, turn a web address that is the merchant (§6.1) into
its registered domain, drop a known facilitator prefix, keep the text up to the first `*` or `/`, and
drop a trailing legal form (SRL, SA, LTD, GMBH, INC). Text in capitals is title-cased.
`ZIPRIDE *TRIP …` gives "Zipride", `Café Luna SRL` gives "Café Luna", `PAYFLOW*GADGETHUB.RO` gives
"Gadgethub.ro".

**Location tokens.** The names that the editor and "Rename merchant" offer also leave out places: a token that ends the
keys of at least 3 different merchants in the user's data and never starts one. They are learned on the device each time
and not stored. The keys keep them, so that a rule, its test and the past titles all see the text that the bank wrote.

The registered domain is the label before the domain suffix, and the suffix: `WWW.`, `HELP.`, `PAY.`,
`SHOP.` and every other subdomain go, and so does a path. The suffix is a second-level label
(`CO`, `COM`, `NET`, `ORG`, `GOV`, `EDU`, `AC`) and a country domain together, or one domain. The name
keeps the suffix, for these reasons:

- A name that reads as the address tells the user what the row is, and `barshaker.ro` and
  `barshaker.com` stay two merchants.
- It matches what the plan already showed for `PAYFLOW*GADGETHUB.RO`.
- A name without it ("Gadgethub") equals a name the user types in another case ("GadgetHub"). Text
  comparison ignores case (§6.4 step 1), so such a rename counts as no rename and suggestions from
  history (§6.5) never offer the rule.

A lower-case address is capitalised, and a mixed-case one keeps its case (`BarShaker.ro`). Text after
the address stays: `BOOKNOOK.IO AMSTERDAM NL` gives "Booknook.io Amsterdam". Text around an address that is not a prefix is left as it is: `Paid at
GADGETHUB.RO today` gives itself, because the parsers have already cut the merchant out of a longer
sentence.

| Raw text | Fallback name |
|---|---|
| `EA*BARSHAKER.RO` | Barshaker.ro |
| `SP *BEANBAG.COM` | Beanbag.com |
| `PAYU BARSHAKER.RO` | Barshaker.ro |
| `www.barshaker.ro` | Barshaker.ro |
| `PAY.BOOKNOOK.IO` | Booknook.io |
| `PAYPAL *WEBSHOP.CO.UK` | Webshop.co.uk |
| `DOMAINHUB.COM/BILL` | Domainhub.com |
| `ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL` | Zipride |
| `EA BARSHAKER.RO` | Barshaker.ro |
| `ZIPRIDE BARSHAKER.RO` | Zipride |

**Similarity.** `textSimilarity` compares runs of 3 or more letters, so the `RO` of an address never
counts and `BARSHAKER` does. `WWW`, `COM`, `NET`, `ORG`, `INFO` and `BIZ` are stop words, so two
unrelated `.COM` merchants don't share a word.

### 6.8 Worked examples

**Example 1: learning.** The user creates a transaction from the external transaction
`ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL`, whose display name is the fallback "Zipride", and saves it as
"ZipRide" in Transport.

- Step 1: the transaction was created from an external transaction, and the old title equals the
  fallback name, so it came from merchant text.
- Step 2: a card payment, not a person.
- Steps 3–4: tokens [ZIPRIDE, TRIP]; folded name `ZIPRIDE` equals token 0 → `ZIPRIDE*`.
- Step 7: 14 external transactions match, and 9 past Cashcaval transactions are titled "Zipride*trip"
  (imported from Cashew's notification parsing; they qualify whether or not a bank row links to
  them).
- RR-02 reads "Rename all ZIPRIDE* to ZipRide? Matches 14 bank and statement rows." "Create rule" opens the
  editor with the word ZIPRIDE chosen, the name "ZipRide", and Transport, the category the user chose. The user saves the
  rule and leaves the snackbar "Rule saved. Rename 9 past transactions too?" alone, so the 9 titles stay.
- A week later the rule's page shows "Apply to past transactions: 9 titles still look like merchant
  text". The preview (RR-12) lists them; the user unticks one and renames 8.

**Example 2: other proposals.**

| Key | New name | Proposal | Why |
|---|---|---|---|
| `CAFE LUNA SRL` | "Café Luna" | `CAFE LUNA*` | CAFE + LUNA = CAFELUNA, at the start |
| `PAYFLOW*GADGETHUB.RO` | "GadgetHub" | `*GADGETHUB*` | Token 1 after a facilitator |
| `SP 4411 NORTHGYM` | "Gym" | `*NORTHGYM*` | No anchor; "SP" is too short, NORTHGYM is the longest word |
| `VEL 0047 LAKESIDE C5` | "Velmart" | `VEL*LAKESIDE*` | No anchor; LAKESIDE is the longest word, and the 3 letters of VEL stay in front of it |
| `ILINCA BRAD` (transfer) | "Rent" | None | Looks like a person |

Editing a "Zipride*trip" imported from Cashew that no bank row links to proposes nothing: step 1 needs
an external transaction. Once matching links it to a bank row, the same edit offers `ZIPRIDE*`.

**Example 3: order.** Rules R1 `ZIPRIDE*` → "ZipRide" (specificity 7) and R2 `ZIPRIDE*EATS*` →
"ZipRide Eats" (specificity 11). For the key `ZIPRIDE*EATS` both match; R2 wins on specificity. R2
narrows R1, so this is not a conflict. For `ZIPRIDE *TRIP` only R1 matches.

**Example 4: a conflict.** R3 `FRESHMART*` → "FreshMart" and R4 `*EXPRESS*` → "Express Fuel". The key
`FRESHMART EXPRESS` matches both, and neither narrows the other. Today R3 wins on specificity (9
against 7). The user picks "Express Fuel" on RR-07: R4's priority becomes 1, and from then on R4 wins
wherever both match.

**Example 5: suggestions.** The key `PAYFLOW*GADGETHUB.RO` links to 9 Cashcaval transactions: "GadgetHub"
8 times and "Phone case" once. 8 of 9 is 89 %, so RR-08 proposes `*GADGETHUB*` → "GadgetHub". The key
`TUDOR SAVA` links to 6 transactions named "Pizza", "Cinema", "Rent share", "Fuel", "Pizza" and
"Concert". The top name holds 33 %, and the key looks like a person, so nothing is proposed.

**Example 6: a lost character.** A row arrives as `Caf? Luna` with key `CAF? LUNA`. The rule
`CAFE LUNA*` matches, because the `?` in the key stands for the `E`. The display name is "Café Luna".

### 6.9 Item rename rules

`struct/itemRenameRules.dart` compares a printed name as a whole, without case and extra spaces (`itemRuleKey`). There
are no wildcards, and nothing of the normalising of §6.1: a `*` is a character like any other, and "MILK 1L" and "MILK
2L" are two items. A printed text needs two letters for a rule (`canNameItem`), because "1" or "A" can stand for
anything. A line that the scan read a little differently keeps its printed name, which is better than a
wrong name: a pattern learned from one item easily matches a part of a word in another.

A rule holds for every shop, also for a text as general as "DEPT 1". It can carry a category: the one that the user
picked for the line, in the review or on RR-14. The review also learns an associated title with that category (§3),
for the user's name instead of the printed one, so the name brings its category wherever a title does. When a rule
without a category names a line, the associated titles choose, first by the printed name, then by the user's name.

A discount takes only the name from its rule, since shops print the same text for discounts on any item. Its category
stays the one of the lines it belongs to, and one that the user picks for it in the review becomes an associated
title, as without a rule.

Two devices that name the same printed name before they sync leave two rows. The one changed last counts. Changing the
rule deletes the other one, and deleting removes both. A category that is archived or gone counts as none. Merging two
categories moves item rules too.

---

## 7. Code and tests

Code paths are relative to `budget/lib/` and tests to `budget/`.

| Part | Code | Tests |
|---|---|---|
| R1 Normaliser and rule engine | `struct/merchantNames.dart`, `struct/renameRules.dart` | `test/merchant_names_test.dart`, `test/rename_rules_test.dart` |
| R2 Table and sync | `database/externalTables.dart`, `database/externalAccountsDao.dart` | `test/external_dao_test.dart`, `test/shared_sync_test.dart` |
| R3 Rule list, editor, tester, conflicts, renaming past transactions | `pages/renameRules/`, `struct/renameRuleService.dart`, `struct/renameRuleTester.dart`, `struct/titleSuggestions.dart` | `test/rename_rules_pages_test.dart`, `test/rename_rule_screens_test.dart`, `test/rename_rule_service_test.dart`, `test/rename_name_suggestions_test.dart` |
| R4 Learning from edits | `widgets/renameRulePrompt.dart`, `struct/renameRulePromptStore.dart` | `test/rename_rule_prompt_test.dart` |
| R5 CSV import and display names | `struct/csvRenameRules.dart`, `widgets/importCSVRenameRules.dart`, `struct/external/merge.dart` | `test/csv_rename_rules_test.dart`, `test/rename_rule_service_test.dart` |
| R6 Suggestions from history | `pages/renameRules/historySuggestionsPage.dart`, `struct/renameRules.dart` | `test/rename_history_test.dart` |
| R7 Item rename rules | `struct/itemRenameRules.dart`, `pages/renameRules/itemRenameRulesPage.dart`, `pages/receiptReviewPage.dart` | `test/item_rename_rules_test.dart`, `test/item_rename_rules_page_test.dart`, `test/receipt_scan_flow_test.dart` |

---

## 8. Privacy

Rules, their examples and the declined list live in the database and sync to the user's own Drive
like other Cashcaval data. Examples hold merchant text; the person check keeps people's names out of
learned rules, though a user can still type one into a manual rule. Rules use no network service.
AI plays no part in them. It can only suggest a category in a rule's editor ([ai-categories.md](ai-categories.md)). The
"Just this one" list stays on the device.

## 9. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| A pattern that is too broad | Wrong names on many transactions | Guards (§4.8), the tester, the match count before saving, one Undo for bulk renames |
| Normalising strips a meaningful token | Two merchants share a key ("PIZZA EXPRESS" becoming `PIZZA` if EXPRESS ends 3 merchants' texts) | Location tokens need 3 merchants and must never start a key; the tester shows the key; manual patterns can still tell them apart |
| Rule changes rewrite many external transactions | A large sync upload after an edit | Recompute only keys that the old or new pattern matches; write only changed rows |
| Renaming past transactions by mistake | Lost titles | Only when the user asks; only raw-looking titles qualify; the preview lists them with a tick each before anything changes; one Undo |
| People's names learned as rules | Wrong names for shared bills | The person check of §6.4 |

## 10. Questions and decisions

> The part in brackets is the first one that depends on the decision.

1. **Categories on rules [R2].** **Decided:** a rule may set an optional category, which wins over
   associated titles; when the rule has none, associated titles still pick it (§6.7).
2. **Renaming past transactions [R3].** **Decided:** making a rule renames no past transaction by itself. The
   rule's page offers "Apply to past transactions" with a count and a preview, and
   every save in the editor offers it again, even a save that changes nothing (§4.9). Only
   raw-looking titles are renamed; titles the user wrote are never touched.
3. **Titles imported from Cashew [R4].** **Decided:** a rule is offered only when the edited
   transaction is linked to an external transaction. Editing a raw-looking title such as
   "Zipride*trip" without a bank row offers nothing (§4.2, §6.4 step 1).
4. **Associated titles for Cashew compatibility [R2].** **Decided:** no copying of rules into
   `associated_titles`. Cashcaval reads Cashew exports and round-trips rules in its own backups and
   exports; the separate Export to Cashew leaves rules out (§5).
5. **Numbering [R2].** **Decided:** schema version 1004 and log type 25, with the external accounts.
6. **Account rules on unlink [R2].** **Decided:** they become global. The unlink sheet says so and
   lists them (§5, EA-36).
7. **One rule editor [R4].** **Decided:** every rename that makes a rule ends in RR-05, with the pattern as words or
   as text. The question of RR-02 holds no fields of its own, so a rule looks and works the same wherever it
   starts.
8. **Names for receipt items [R7].** **Decided:** only the whole printed name matches. In a test on real receipts,
   rules with wildcards learned from earlier lines gave too many later lines a wrong name. The names have a tile
   and a page of their own in Edit Data, apart from the merchant rules.

## 11. Out of scope

- Regular expressions in user patterns. Globs with `*` cover the cases seen and are easier to read.
- Renaming categories, accounts or notes.
- Names suggested by Gemini.
- Copying rules into Cashew's `associated_titles`, in Export to Cashew or anywhere else.
- Shared rule packs between users.
- Rules applied to titles the user types.
