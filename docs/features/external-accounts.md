# External accounts

How Cashcaval mirrors a real account from statements, balance readings, notifications, Enable Banking and app
scans, and matches it with the user's own transactions. Status: parts EA1–EA10 are built (§10). Not built:

- API sources, such as Splitwise and brokers (EA11, §5.4). Add Source lists them as "Coming later".
- The renewal banner on the account card, and the notice that rows may be missing after a lapse (§5.4).
- The conflict "Possible duplicate from the bank" (§7.3, §7.4.6): nothing raises it yet.
- Fetches from Enable Banking are not marked as complete imports. "Not confirmed by the bank" (§7.7) therefore
  never shows, and the balance check doesn't rely on the days they cover.

The app calls an external account a **Shadow Account** ("Cont oglindă" in Romanian), and its external transactions
**Bank Transactions**. The code, the stored names, the mockups and this document say external account and external
transaction (§4).

Where to look:

- Mockups: [mockups/external-accounts.html](mockups/external-accounts.html). Screens are cited as
  **EA-nn**.
- Merchant names come from the rename rules in [merchant-rename-rules.md](merchant-rename-rules.md)
  (cited as "rename plan §n").
- The decisions that shape the feature are in §13; the ones the text relies on are stated where they
  apply.
- Composite transactions, linked transactions and historical exchange rates have their own documents. §9
  describes the interface from this side only.

Sample data in this document and in the mockups is invented: "Northbank", "Meridian Card",
"ZipRide", "FreshMart" and the people's names do not exist. Splitwise, Trading 212, XTB and Tradeville
are real services, named as examples of API sources; what each one's API offers must be checked
before its adapter is built (§13, question 13).

---

## 1. Goal

Cashcaval's own accounts and transactions are what the user keeps. An external account stands beside one of
them as a copy of one real account: a bank account, a card, a broker's cash account, or a balance that
another service keeps, such as Splitwise. It shows what the real account saw, so that Cashcaval can:

- point out transactions the user has not entered yet, and offer to create them;
- confirm transactions the user entered, by linking each to what the bank booked;
- check that the Cashcaval account's balance agrees with the real one, and explain a difference.

An external account needs no access to the bank. The user can fill it from statements, notifications or
scans, or type its balances and transactions by hand. The bank connection is one more way, for those who want it.

Several sources fill one external account at once: statement uploads, PSD2 bank data through
Enable Banking, notification parsing, a scan of the bank's own app while the user scrolls it, and,
last, other services' APIs (Splitwise, brokers). The user can also record the balance that the
bank's app shows. Each source keeps its own rows with their origin. Rows that describe the same
purchase merge into one external transaction. The matching engine maps each external transaction
to a Cashcaval transaction, or offers to create one.

External accounts are auxiliary. The user can unlink one, or one of its sources, at any time.
Cashcaval's accounts and transactions stay as they are.

## 2. User stories

1. A user uploads their card's monthly PDF statement. Cashcaval shows which rows are already in Cashcaval and
   lets the user add the rest in a few taps.
2. The user uploads the same statement again, or an overlapping CSV or Excel export. Nothing is
   duplicated.
3. A user connects their bank through Enable Banking. New bank rows arrive a few times a day on their
   own, and at once when the user opens the app.
4. A user's bank app sends a notification for each card payment. Cashcaval adds the payment right away,
   and asks for the category only when it doesn't know it. If the user chooses, it asks about every
   payment, or leaves them for review. When the bank books the payment two days later, Cashcaval links the booked row to the same transaction
   instead of adding a second one.
5. A user's card has no API and no CSV export. The user scrolls its list in the issuer's app while
   Cashcaval reads it.
6. A user splits bills in Splitwise and invests with a broker that has an API. Cashcaval's accounts for
   them follow those services' balances and transactions. (Not built yet.)
7. Cashcaval tells the user when their account's balance differs from the bank's, by how much, since when,
   and which row most likely explains it.
8. The user reviews what Cashcaval could not decide on its own: suggested links, rows without a match, and
   disagreements, each with one-tap actions.
9. Bank access ends after 180 days. Cashcaval warns the user a week before, and renewing takes one bank
   login.
10. A user stops using a source, or the whole external account. Cashcaval removes the mirrored data and
    leaves the user's transactions alone.
11. A user opens a transaction and sees which sources saw it.
12. All of a card's statements use the same password. The user types it once, and Cashcaval opens the next
    ones on its own. The user can keep each statement, or a copy without the password, in a folder of
    their storage.
13. A user's statement ends on the 5th, and what they paid on the 3rd to the 5th posts later. Cashcaval
    keeps those transactions, expects them on the next statement, and asks the user only if that one
    lacks them too.
14. A user's card app shows the credit left, not what is owed. The user tells Cashcaval the limit once, and
    it compares the right numbers.
15. A user opens their bank's app, reads the balance and types it into Cashcaval. Cashcaval tells the user at
    once whether it agrees, and checks what happens afterwards against that reading.
16. When Cashcaval can't read the bank app's rows, or can't pair some rows, the user asks Gemini. The user
    sees exactly what will be sent before anything is, and confirms what comes back.
17. A user scrolls the external transactions and sees each balance they recorded as a line, green when the
    transactions before it add up to it and red when they don't.
18. A notification arrives twice. The user deletes the extra row, on every synced device, and the balance
    after it matches again.
19. The bank's app shows a payment that no source reported. The user inserts it by hand. When the bank lists it
    later, there is still only one.
20. A user is far behind on their bookkeeping. They set a clean slate with the balance the bank shows today.
    Cashcaval corrects the account to it, empties the review queue, and checks only what comes after.
21. Weeks later the same user has time for the backlog. They remove the clean slate: its correction goes, the
    clean slate before it applies again, and the backlog is back in the review queue.
22. A user imports a year of data from Cashew and knows that the balance was right around December 12th. Their
    bank offers only app scans and notifications. They link the account from that day and scan the app back to
    it, and Cashcaval tells them whether everything in between is there.
23. The bank connection lists a payment under a person's name, and the bank's app calls it "Card Refund". The user
    selects both rows, merges them, and picks the title that says more. The next scan and the next statement change
    nothing about it.
24. A user returns something they bought before their clean slate, and the money comes back today. They link the refund to
    the old purchase. It counts in the account from today on, and the clean slate stays as it was.

---

## 3. What Cashew does today

### 3.1 Notification transactions

**Cashcaval today, from the Cashew 5.4.3 code.** Debug-only (setting `notificationScanningDebug`).

- `pages/autoTransactionsPageEmail.dart` listens through the `notification_listener_service` plugin
  while the app runs (`initNotificationScanning`, setting `notificationScanning`).
- Each notification becomes one string: package, title and content (`getNotificationMessage`).
- The first `scanner_templates` row whose `contains` text appears in the string wins. The title and
  the amount are the text between two delimiters (`title_transaction_before/after`,
  `amount_transaction_before/after`). The title is lower-cased and then capitalised.
- Cashcaval opens `AddTransactionPage` with the values, or adds the transaction at once through the
  app-link path (`processMessageToParse` in `widgets/util/appLinks.dart`).
- The template editor is `pages/addEmailTemplate.dart`.
- Cashcaval asks before it opens Android's notification access settings.

Weak points:

- No deduplication. A notification entry and a hand-typed one become two transactions.
- No link to the bank's later booking.
- One wallet per template. A bank app that notifies for two cards cannot route them.
- Notifications that arrive while the app is closed are lost.
- The amount parser keeps only digits and dots, so `1.234,56` breaks.

**Cashew backups.** Backup files from Cashew 6.x (schema v47–v49) carry `scanner_templates` rows
with one more column, `default_title`: one fixed title for every match of a configuration
([storage-format.md §2.2](../storage-format.md)).

### 3.2 CSV import

`widgets/importCSV.dart` imports Cashcaval transactions from a CSV file or a public Google Sheet:

- detects the header row and maps columns (date, amount, category, title, note, account);
- accepts a custom date format and Mint's debit/credit column;
- creates missing categories and marks rows `MethodAdded.csv`.

Every import adds rows, so importing the same file twice duplicates everything. There is no notion
of a statement, a period or a balance.

### 3.3 What carries over

- Cashew's template idea (match text plus delimiters) survives as one notification template type,
  and Cashew's configurations convert to it (§6.7).
- `importCSV.dart` stays for importing Cashcaval transactions. Statement CSV and XLSX files go through
  the new statement upload, which reuses its header detection and date parsing but writes source
  rows, not transactions.
- Associated titles (title → category) keep choosing the category of created transactions.

---

## 4. Concepts

On its screens the app says **Shadow Account** for an external account and **Bank Transaction** for an external
transaction. On a screen, "external account" and "link" read like a login to the bank, which only one source needs.
"Shadow" says that the account follows another one, and it also fits Splitwise and brokers. In Romanian the name is
"Cont oglindă", because "cont umbră" is no common phrase. The invitations say what the feature does ("Compare with Your
Bank") and that it needs no bank access.

A shadow account has no name of its own. It shows the name that its Cashcaval account has now (`shadowAccountName`), with
its institution beside it on cards and in lists, so renaming the account renames both. On every screen about shadow
accounts, a name has the circle in the color of the Cashcaval account before it, also inside a sentence: "In Cashcaval
under ● Cash, not ● Card. Wrong account?" (`accountName`, `shadowAccountText` and `AccountText`). A name beside a bank icon
goes without the circle, as do titles, snackbars and system dialogs, which hold only text.

The table still has a name (`storedName`, §6.2). It is the Cashcaval account's when the shadow account is made, and nothing
changes it later. Versions up to 7.6.1, where a user could give the shadow account a name of its own, show it. Cashcaval
shows it only when a sync leaves the shadow account without its Cashcaval account.

| Term | Meaning |
|---|---|
| External account | Copy of one real account. Linked to exactly one Cashcaval account (wallet) with the same currency |
| Source | One feed into an external account: `psd2` (Enable Banking), `notification`, `statement`, `scan`, `api` (another service's API). An external account has at most one source of each kind |
| API provider | The adapter for one service behind an `api` source, such as Splitwise or a broker. None is built yet: each comes after its service's terms are checked (§5.4, Other APIs) |
| Import | One run of a source that covers a period: a statement upload, a stretch of PSD2 fetches, a scan session |
| Source row | One transaction as one source saw it, with its origin and raw payload |
| External transaction | One real transaction: the merge of the source rows that describe it, with at most one row per source |
| Cashcaval entry | What a mapping names: a plain transaction or a composite, through the composite plan's `CashcavalEntryRef` (§9). A composite's items are never mapped on their own |
| Match | The engine's output for an external transaction: an automatic link, a suggestion, or nothing |
| Decision | What the user decided for an external transaction: confirmed, created, ignored, or candidates rejected |
| Complete source | A source that holds every transaction of the period it covers: PSD2 and statements for bank accounts and cards, an API whose provider returns the full ledger (Splitwise). Notifications and scans are never complete |
| Fetching device | The one device that holds a source's secrets or listener (PSD2, notifications, scan, API). Statements have none |
| Shown value, balance | The balance is what counts toward net worth (a card that owes 1,284.60 has −1,284.60). The shown value is what the bank's app displays, such as the available credit |
| Balance offset | Per account, with effective dates: shown value = balance + offset. For a card that shows its available credit, the offset is the credit limit (§5.7) |
| Balance reading | A value the user read in the bank's app and typed into Cashcaval, with its time (§5.7) |
| Pending reimbursements account | The Cashcaval account for pending reimbursements: what friends owe the user and what the user owes them, kept the way Splitwise keeps balances. Money between friends moves by transfers to and from it, never by reimbursement links (§5.6) |
| Posting delay | Per account: how many days a payment usually takes to post. A statement lists payments by posting date, so the last days' payments may appear only on the next one (§7.7) |
| Awaiting statement | A transaction from another source, made near the end of a statement's period, that the next statement should list (§7.7) |
| Balance line | A balance in the list of external transactions, checked against the rows since the line before it (§5.11) |
| Clean slate | A balance the user vouches for. When they set it, a balance correction brings the Cashcaval account to it. The checks and the review queue start from the newest one: transactions before it are listed, but never queued for review or used for balance checks (§5.11) |
| Prompt Preview | The page that shows exactly what a Gemini request sends, built from the same request object that is sent (§7.8) |

---

## 5. UX

### 5.1 Entry points

- **Home page**: the Review Queue section, on by default in place of Pinned Transactions (which stays in
  Edit Home). It shows "N to review in M accounts" with the counts per segment and Review All, and under
  them the newest suggestion card, with the same actions as in the queue. While nothing needs
  review, it reads "2 balances differ" over "2 match" when some do, else "Balances match" over "in N shadow accounts" (or
  "Nothing to review" when no balance matches yet), and opens the Shadow Accounts list. While no account is linked, it
  reads "Compare with Your Bank" over "From statements, notifications or by hand. No bank access needed." and opens the
  same, empty, list. While it loads, it keeps the space that it had the last time (§7.10). A tap on it in Edit Home sets
  how many suggestions it shows, and whether it goes while it is empty ([balance-checks.md](balance-checks.md), BC-15).
- **Home page, Shadow Accounts** (EA-58): a row with a card per external account, drawn like the row of
  accounts. It is on by default, directly under the accounts and above the Review Queue; in the double column
  layout the Review Queue is at the top of the right column. A card shows:
  - the Cashcaval account's name. A bank icon stands where that account's own card has its coloured dot. It tells the
    two cards apart, and they are of the same size;
  - the bank's balance as the balance check has it (§5.7), so the same value as on the external account's
    page: the balance and not the available credit, with the rows seen after a reading counted in. "No
    balance yet" when no source reported one and the user recorded none. A warning sign stands beside it while
    the Cashcaval account or Transactions ± differs from it (§5.11), whatever the status line says. Its tooltip says
    "⚠ Balance differs by 12.50", or "1 balance doesn't match" when only a balance line doesn't. A difference that is
    only waiting gets no sign;
  - one status line: "3 to review" while rows wait for review; else "⚠ Balance differs by 12.50", or "⚠ 1 balance
    doesn't match" when only a balance line doesn't (§5.11); else "Check due", with a clock beside the balance
    ([balance-checks.md](balance-checks.md), BC-09); else "✓ Balance matches"; else, while the difference
    is only waiting, the day of the last balance ("Balance from Nov 30"). Without a balance, "No transactions
    yet" or "Nothing to review".

  In the row of accounts above, the card of an account with a linked external account has a chain in its bottom
  corner.

  A tap opens the external account's page (EA-05). The row ends with Add Shadow Account (§5.2). A card is as wide as
  its name or its balance, like the card of an account, and a status line shrinks when it would make the card as wide
  as the screen. As in the row of accounts, archived Cashcaval accounts are left out. With no external account to show,
  the section takes no space, and the Review Queue's invitation is the only one.

  The cards of the accounts that need the user come first. A tap on the section in Edit Home changes the order
  ([balance-checks.md](balance-checks.md), BC-12).
- **Home layouts stored by an older version** get both sections once, on the first start after the update, or
  when a backup or another device brings the layout. A layout that shows the accounts, as cards or as a list,
  gets Shadow Accounts directly under them. It also gets the Review Queue, under Shadow Accounts, unless it
  shows it already: then the queue stays where it is. In the double column layout an added Review Queue keeps
  its own place. A layout without accounts stays as it is, with Shadow Accounts off. The default layout of
  7.0.1 takes the new defaults, with Pinned Transactions off.
- **More page**: a Shadow Accounts tile opens the Shadow Accounts page, in the place Bill Splitter had.
  Bill Splitter stays in the More page's editor, hidden by default, and in Settings. A More page that was
  customized before the tile existed keeps its order and what it shows, with the tile off; a layout that still
  equals the old defaults gets the new ones.
- **Account page** (`pages/walletDetailsPage.dart`): when the account is linked, a status card sits
  under the totals (EA-01). It shows "Shadow Account · Northbank", its sources as badges, the balance check
  and "N to review". A tap opens the external account page. When the account isn't linked, the outlined row of
  the account editor (EA-02) stands in its place and offers to add one.
- **Edit account** (`pages/addWalletPage.dart`): a "Shadow Account" row next to Correct
  Balance and Transfer Balance (EA-02). Not linked, it reads "From statements, notifications or by hand. No bank
  access needed." with "Add". Linked: "Shadow Account · Northbank" and its sources, and a tap opens it.
- **Settings → Tools and extras → Shadow Accounts** (EA-04): every external account with its name, its
  institution and its state in one line. Two cards on top open Balance Checks and the combined
  queue, and say what waits there: "4 due" and "Nothing · To review". This page replaces the debug-only
  "Notification Transactions" entry in `pages/settingsPage.dart`. The cards have a drag handle, and their order is the
  custom one of the home page. Without an account, the page says what a shadow
  account is and that it doesn't need access to the bank, and names the ways to fill one in the order of EA-03. The
  bank connection adds "needs bank access".
- **Search on the More page and in the settings**: the name of any source, and "notification transactions" as Cashew
  calls them, find the button to add one. That is Add Source, which opens the external account's page with EA-06 on
  top. With several external accounts it is one result, which asks for the account first. Add Shadow Account comes after
  it, while a Cashcaval account has none yet, and starts §5.2 on the Shadow Accounts page. The settings of one external
  account come after all other results, unless the search names the account or its institution, as in "northbank delay".
- **Transaction page**: a box "Linked to Bank · Bank · Notif" (EA-30).
- **Android notifications**: new transactions with Add and Edit actions, for the payments that Cashcaval
  asks about (EA-17), renewal reminders, sources that stopped working.
- **When the app opens**: a sheet for each payment that Cashcaval still asks about (EA-47).

### 5.2 Linking an external account (EA-02, EA-03)

Add Shadow Account asks for the Cashcaval account first, unless it starts from one, and opens a sheet (EA-03):

- **Account**: the Cashcaval account and its currency, which are fixed. The external account has the name and the currency of
  that account. **Kind**: bank account, card, or other (Splitwise,
  a broker's cash account, a wallet). A card starts with "Balance in the bank app" set to available
  credit (§5.7). **Institution**: free text ("Northbank").
- **Ways to Fill It**: Statement upload (CSV, XLSX or PDF; works everywhere), Notifications (Android), App scan
  (Android), By hand, Bank connection (Enable Banking, Android), Other API (EA-43, where each service reads "Coming
  later" until its adapter ships). The bank connection comes after the others, because it alone needs access to the
  bank and takes the longest to set up. EA-06 has the same order. Elsewhere, those that need Android are greyed and
  read "Android app only".

Picking a way creates the external account and opens the source's setup. By hand has none: it opens the external
account's page with Record Balance on top ([balance-checks.md](balance-checks.md), BC-02). The Enable Banking
flow can also create several external accounts at once, one per bank account it returns (EA-14).

Rules:

- One external account per Cashcaval account, and the same currency on both.
- Deleting a Cashcaval account first asks to unlink its external account, with the counts of EA-36.
- "Merge account" (`addWalletPage.dart`) moves the link to the target account. When both are linked,
  it asks which external account to keep and unlinks the other. The sheet names each by its Cashcaval account and
  institution.

### 5.3 External account page (EA-05)

1. **Header**: the Cashcaval account's name as the title, and under it "Shadow Account · Card · Northbank · •• 4821": the kind,
   the institution and the masked number. The first words tell the page from the Cashcaval account's own.
2. **Balance** (EA-59): the balance card, and what is wrong in words (§5.11). Actions: "Record balance"
   (EA-39) and "Balance check".
3. **Review**: counts per section and a "Review" button (§5.6).
4. **Sources**: one row per source with a status line, for example "Bank · updated 14:02 · access
   ends in 142 days", "Notifications · on Work phone · last 18:42", "Statements · Oct 6 – Nov 5 ·
   totals OK · password saved". A tap opens the source's detail. Below: "Add source" (EA-06).
5. **Coverage**: a strip for the last six months, one line per source. Days that a complete source
   covers are filled in. It explains where the balance check can start.
6. **Settings**: Institution; Balance in the bank app (the offset, EA-38); Clean slate (§5.11); Check Reminder
   ([balance-checks.md](balance-checks.md), BC-11); Link automatically (on by
   default); "New transactions from notifications": Add directly (default), Ask me, or Review later;
   Balance history (EA-40); Upload statement; Remove Shadow Account (EA-36).
7. **"+"**, with the menu of EA-52: Insert Transaction, Record Balance and Clean Slate.

Each section shows while it has something to show. An account without a source has its last three balances in place of
the sources and what belongs to them ([balance-checks.md](balance-checks.md), BC-01).

### 5.4 Sources

#### Statement upload (EA-07 to EA-11)

Works on every platform and needs no external service. It is the first source to build (§10).

1. Add source → Statement, or "Upload statement" on the external account page. The file picker
   accepts PDF, CSV and XLSX. On Android, a statement can also be shared from another app: Cashcaval then finds
   its account or asks for it, and the preview names the account ([share-target.md](share-target.md)).
2. A password-protected PDF first tries the password saved for this external account on this
   device, if there is one. Without one, or when it fails ("The saved password didn't open this
   statement."), Cashcaval asks (EA-07). A wrong password shakes the field. "Remember for Meridian Card"
   (on by default) saves the password once it has opened the file. On the web the prompt has no
   Remember switch and asks at every upload.
3. Cashcaval chooses a parser: a built-in issuer parser recognised by the statement's header text, or a
   template saved for this account (a column mapping for CSV and XLSX, or a Gemini-drafted template
   for PDF).
4. No parser:
   - **CSV and XLSX**: the column mapping screen (EA-11): date, amount or debit and credit,
     description, optional balance, the sign convention, and the date format with a live preview.
     A workbook with several sheets gets a Sheet field first. XLSX date and number cells are read as
     values, so the date format and the decimal separator apply only to cells that hold text. "Recognized
     Languages" below the format says which month names the dates can have (§ "Scan of the bank's app").
     A change works the format out again, and the columns too when none held dates. "Save
     as this account's format" stores a template.
   - **PDF** (EA9a): a sheet, "Cashcaval Can't Read This Statement Yet", with four actions.
     "Ask AI" opens the Ask AI sheet (EA-10, §11; EA-45, §7.8), which lists what is sent,
     offers "Mask Digits" and has a "See prompt" link. Gemini's template runs on the statement and
     is checked against the statement's own totals. When nothing on the statement checks it, the user
     can ask once more or use it anyway. The preview shows the rows it read, and the
     template is stored, per issuer and layout, only when the user imports. "Recognized Languages"
     says which month names the statement's dates can have, before Gemini is asked. "Send to the Developers"
     (§11.2) sends the plain statement, encrypted, to the developers by email. "Pick Another File"
     goes back to the picker. Without a Gemini key the sheet says so and cannot send.
   - A password-protected XLSX file or an old binary `.xls` file is refused with the reason and
     what to do instead (§5.9).
5. **Preview** (EA-08): how many external transactions are **new, matched, changed and deleted**, as in the
   preview of an app scan (below), the period (taken from the statement, editable), the parser, the totals
   check (opening, debits, credits, closing, each ✓ or ✗), and the rows. "New" and "Changed · was …" stand on
   the rows, and matched ones are faded. The transactions that only earlier statements listed, which the import
   deletes, and those that it changes without listing them have sections of their own. When payments that
   other sources saw near the end of the period are missing, a row says so: "3 payments from Nov 3–5 (−71.50)
   aren't on this statement yet. They stay, and wait for the next one." (EA-42, below). The counts say what
   happens in the external account. A line under them says how many of the new rows Cashcaval has already. Those
   rows read "In Cashcaval" in grey, so the ones that need the user stand out with their "New". The text that the bank printed shows only when it says more than the name.

   **Leaving rows out.** Every row that the import does something to has a checkbox, in both previews. A row that is
   unchecked is neither added nor changed, and a transaction whose deletion is unchecked stays. The import is tried out
   again after each choice, because it can change what happens to the other rows. The next import that lists the row
   offers it again, and one that covers the same days without listing a kept transaction asks again before it deletes it.
   A statement of other days leaves both alone. A scan's day of which a row was left out doesn't count as read in full (§7.2.3).
6. **Totals do not add up** (EA-09): "The rows don't add up to the statement: debits 1,262.30 on the
   statement, 1,240.10 in the rows. 22.20 is missing." Actions: Review rows (edit a row, add a
   missing one), Import anyway (the import is marked "totals not verified"), Cancel. When a stored
   Gemini template read the statement, the bank may have changed its layout, so the preview also
   offers "Ask AI for a New Format" (the Ask AI sheet of item 4) and "Send to the
   Developers". The new template's rows replace the preview, and importing puts the new template in
   place of the stored one. Until then the stored one stays.
7. **Same file again** (same SHA-256): "You imported this statement on Nov 8. Importing it again
   changes nothing." The second sentence is left out when it does change something, such as after a row was left out
   or deleted. Importing again is harmless (§7.3).
8. **Chained statements**: when the opening balance differs from the previous statement's closing
   balance, the preview shows a warning line.

The rows merge (§7.2) and the engine runs (§7.4) in the same database transaction, so that no page counts the new rows
as unmatched in between. The page keeps the counts and the rows
under "Statement Imported".

The statement source's page (EA-41) lists the imports: period, file name, totals check and row count.
"Remove this import" deletes its rows. External transactions left without rows go too, with their
matches and decisions. Cashcaval transactions stay, and so does the statement file. The sheet of an import
opens that file. The page also holds the saved password, the choice of which
copy to keep, and the posting delay.

**Saved passwords.** Banks usually protect every statement of an account with the same password, so
Cashcaval offers to keep it:

- Per external account and per device, in `flutter_secure_storage` (key
  `statement.password.<externalAccountPk>`). It never enters the database, sync, backups, exports
  or the log (§6.6, §11.3).
- Saved only after the password opened a file. A saved password that fails is not deleted; the
  prompt asks for the new one, and "Remember" replaces the old one.
- EA-41 shows "Saved on this phone" with Change and Remove; Remove asks first. Another device shows
  "Not saved on this device" and asks at its first upload.
- Never on the web: there the browser would hold the key that encrypts it, so the web build asks
  for the password every time and EA-41 reads "Asked at every upload in the browser".
- Unlinking the account removes it on the device that holds it, when that device sees the unlink.

**Keeping statement files.** Each statement source has a setting with three values, offered at the
first upload (in EA-07 for a protected PDF, on the preview otherwise) and changed in EA-41:

| Value | What Cashcaval does after the import |
|---|---|
| Don't keep | Nothing. The file stays wherever the user picked it from |
| Original file (default) | Uploads the file as it came, with its password |
| Decrypted copy | Uploads a copy without the password. Never the default; EA-41 warns next to it: "No password: anyone who can open your storage can read it." CSV and XLSX files have no password, so the two values give the same file |

- The files go to the storage of the user, as transaction attachments do ([storage.md](storage.md) §8). The folder is
  `Statements › <account name>` in the folder of Cashcaval; attachments lie directly in that one. A file stays where it is
  when the account is renamed, and later ones go to the folder of the new name.
- The file name is `<period end> <account> statement` with the file's own extension (`.pdf`,
  `.csv` or `.xlsx`), for example `2026-11-05 Meridian Card statement.pdf`. Another file of the
  same period gets " (2)".
- The import stores the key of the file and which copy it is (§6.2), and the sheet of an import on EA-41 opens it.
- The upload follows the import and never blocks it. Without a connection, the file waits on the device. The preview says
  where the file goes and what it waits for. Without a storage, Don't Keep is selected, and nothing says that the file isn't
  kept. A user who picks a copy to keep all the same reads "No storage to keep the file in", with a button to connect one.
- The decrypted copy is written by PDFium without the security handler (`FPDF_SaveAsCopy` with
  `FPDF_REMOVE_SECURITY`, through pdfrx), so text and layout stay as they were.

**Transactions that post after the statement (EA-42).** A statement lists the payments posted in
its period. A payment made in the last days often posts after the period ends and appears only on
the next statement. Cashcaval handles this as follows (§7.7 has the rules):

- A statement import never deletes rows of other sources. Only the statement source's own rows in
  the period are replaced (§7.3).
- An external transaction that only notifications or scans saw, dated within the statement's
  posting delay before the period's end, and not on the statement, is
  **awaiting** the next statement: "◷ by Dec 5" in EA-42, and "Not on the statement yet · next one by Dec 5" in
  EA-23. Nothing is to be done about it, so EA-22 doesn't mention it. It keeps its links and decisions.
- The statement's balance checkpoint leaves those payments out of Cashcaval's balance on the closing
  day, since the closing balance doesn't include them yet (EA-42: −1,332.20 less 3 payments of
  −71.50 is −1,260.70, the closing balance).
- When the next statement arrives, its row for such a payment merges into the waiting external
  transaction as any row does (§7.2), using the account's posting delay as the date window.
- Only when a complete statement that covers the payment's whole posting window lacks it does the
  queue show "Not on the statements" (EA-27, §5.6), with Merge with…, Delete and Keep.

#### Bank connection through Enable Banking (EA-12 to EA-14, EA-21, EA-33, EA-34)

Android only: the phone holds the key. Each user registers their own
Enable Banking application and uploads the certificate of a key that Cashcaval made on their phone;
Cashcaval never ships a private key, so the project needs no agreement with Enable Banking. On
iOS and web the option reads "Set up on your Android phone", and these devices show the data once
it syncs.

**Setup guide** (EA-12), once per device, with numbered steps. It offers two paths: "New
application", which follows the steps below, and "I have one", for an application the
user registered before with a key they hold: paste its ID, choose its private key as a PEM file
(PKCS#8 or PKCS#1, not password-protected), and test. An imported key stays in the device's secret
store and signs in software; a key that Cashcaval made stays in the Keystore.

1. Create an Enable Banking account (opens the browser).
2. Register a production application. Open the Control Panel comes first, then the values to paste,
   each with a copy button: application name, redirect URL `https://cashcaval.cvjd.me/eb/callback`,
   description, the data protection email (the Google account's address when the user is signed
   in, else a line asking for their own), and the privacy and terms URLs,
   `https://cashcaval.cvjd.me/policy.html` and its `#terms` part.
3. Cashcaval generates a 4096-bit RSA key in the Android Keystore, in the TEE (StrongBox holds RSA
   keys of 2048 bits only), with a spinner while it runs. Copy Certificate puts the PEM text on the
   clipboard for the Control Panel, and Share as File offers it through the share sheet. There is no
   second key: Forget the Application starts over.
4. Link your accounts in the Control Panel. Each bank asks for a login.
5. Paste the application ID.
6. Test: `GET /aspsps`. "Application is not active" (HTTP 403) sends the user back to step 4; a
   rejected JWT sends them back to step 3.

**Connect a bank** (EA-13): a searchable bank list from `GET /aspsps` (country from the locale,
changeable; beta banks marked). Picking a bank opens a sheet with two steps, because an application that
Enable Banking hasn't fully activated reads only the accounts linked to it in the Control Panel, and
linking has a login of its own at the bank:

1. Link Your Accounts: Open the Control Panel. The sheet stays open behind the browser.
2. Log In: "You'll log in at Northbank in your browser. Cashcaval asks for read access for 180 days, the
   most Northbank allows."

The API doesn't tell which banks are linked, or whether an application is fully activated. The first step
therefore shows for every bank picked from the list, and a user whose accounts are linked goes on with the
second. A renewal has only the login. Continue opens a Custom Tab
(`url_launcher`, `LaunchMode.inAppBrowserView`). The bank returns the user through the App Link
`https://cashcaval.cvjd.me/eb/callback?code=…&state=…`. A bank that returns the user in another browser
lands on the static page, which offers "Back to Cashcaval" with the same `code` and `state`. A login that ends with `error=server_error` shows "The bank login didn't finish. Try
again." and makes a new authorization link (links are single-use).

**Accounts** (EA-14): `POST /sessions` returns the accounts. Each row shows the bank's account name,
IBAN, currency and type, and the Cashcaval account it goes to, picked in the account picker
([tags-and-people.md](tags-and-people.md) §4.8), or "Don't link". The IBAN is in full there and in the picker, in groups
of four on a line of its own, because the user compares it with the bank's app. The source detail (EA-21) and the source's
stored config mask it. A Cashcaval account without an external account gets one when it is linked, with the Cashcaval
account's name. Each Cashcaval account takes one bank account: the picker leaves out those that another account of the
login goes to. Accounts already known by `identification_hash` are preselected, which makes renewals and reconnects one
tap. A login at a bank whose accounts aren't linked in the Control Panel succeeds, but returns no accounts. The page
then says so, and Log In Again opens the sheet of EA-13 with both of its steps. "Fetch history" runs at once with
`strategy=longest`, inside the hour after the consent in which banks allow a full history read, with progress per
account.

**Source detail** (EA-21): status; access valid until (date and days left); last update; next
background update (approximate); fetching device; an update history (time, new rows, result);
balance types seen. Actions: Update now, Renew access, Pause, Remove source.

**Renewal** (EA-33): 14, 7 and 1 day before `valid_until`, a banner on the external account page and
on the account card, and a notification on the fetching device. "Renew" runs a new `/auth` for the
same bank, asks for the access that `GET /aspsps` allows for it at that moment (180 days when the list doesn't
load), and matches accounts by `identification_hash`; the mapping screen appears only when a new
account shows up. After expiry the source reads "Access ended Dec 2" with "Reconnect". An early
`EXPIRED_SESSION` gives the same prompt with the reason: "Northbank ended access early, for example
after a new login elsewhere or a yearly check."

**Gaps after a lapse.** When access is renewed more than 90 days after the last fetch, history may
not reach back: "Rows between Sep 3 and Dec 10 may be missing. Upload statements for that period."

**Fetching device.** Another device shows "Updates on Work phone". "Move updates to this phone"
repeats steps 3 and 5 and the consent: one application has one key, so the old key
stops working.

#### Notifications (EA-15 to EA-17, EA-35)

Android only. Replaces the debug Notification Transactions page and its template editor. The
notifications can come from any app that reports payments: the bank's own app, or a wallet app such
as Google Wallet, which notifies for every card it holds. The source is named "Notifications" for
that reason. Notification access granted to the Cashew plugin's listener doesn't carry over to
Cashcaval's, so a user who had it grants it again.

**Setup** (EA-15):

1. **Notification access**: a card that asks first and then opens Android's settings, as the
   notification settings page does today. It shows granted or not granted.
2. **Choose the app**: apps whose notifications Cashcaval saw recently. The listener keeps the last 100
   notifications of all apps together, on the device only, and while a setup is in progress (for at
   most 24 hours) also the last 50 of each app. When the bank app is not listed yet: "Make a card
   payment or wait for a notification, then come back."
3. **Template**: the user marks the amount, the merchant and the card in a sample. Cashcaval reads the
   other samples of the app with it and shows what it read and which account gets it. The account is linked
   to the template already.

Then the account's Notifications page opens, with the setting for new transactions: Add directly, Ask me, or Review
later (the account setting of §5.3).

Templates are a feature of their own, in [notification-templates.md](notification-templates.md): how marks become a
pattern, how one template fills several accounts and one account takes several templates, and the list of all
templates. Its screen NT-01 is the one that this document calls EA-16.

**New rows** (EA-17, EA-47). What happens to a row that isn't linked depends on the account's setting:

- **Add directly**: Cashcaval adds the transaction as soon as the bank's notification arrives, also
  while Cashcaval is closed, and posts nothing. The transaction gets the renamed merchant, and its
  category from the rename rule, else associated titles, else the template's default category. When
  none of them gives a category, or when the matching engine has a suggestion for the payment, Cashcaval
  asks, as with "Ask me". A suggestion means that Cashcaval may have the payment already: a bill that
  waits to be paid, the other side of a transfer, or a transaction typed under another title.
- **Ask me**: Cashcaval asks about every new row.
- **Review later**: the row stays in the external account, under Unmatched (§5.6), and nothing is added
  to the Cashcaval account. The review count on the account card goes up. Cashcaval posts nothing.

**Asking** (`newRowAsks.dart`). Cashcaval asks in two places at once, and an answer in either one settles
both:

- **A system notification** (EA-17): "Card · −23.40 ZipRide" with "Add" and "Edit". Its text
  gives the category, or says that the payment may already be in Cashcaval. "Add" creates the transaction
  with the renamed merchant and its category, and opens the prefilled add page (EA-26) when no category is
  known. "Edit" and a tap on the notification open the add page. A notification can be older than what the
  user did since: when the payment is linked, ignored or voided by then, all three open what became of it
  and say so, and add nothing.
- **A sheet when the app opens** (EA-47): Cashew's category picker with the payment above it. Picking a
  category adds the payment, and associated titles remember the category, so "Add directly" doesn't ask
  about that merchant again. A payment whose category is known has "Add to Transport" as well. "Edit"
  opens the add page.

The sheet opens once nothing else covers the app's main pages: on start and on resume, when a
notification is read while the app is open, or when the last page over them closes. It waits while the
app is locked, during onboarding and before a restart. Of the dialogs of one start, those that open first (the changelog,
Cashew's attachments, the support dialog) come before it. The later one, the backup reminder, waits until the questions
are answered, because a payment that just happened matters more than a reminder that can come at any time. A tapped notification answers its own row, so the app opens on that
row alone, and the other waiting rows follow when the user is back on the main pages.

Up to three waiting rows come one after another ("1 of 3"). More of them, such as after a few days
away, get a single popup, "5 New Transactions", with "Review Now" and "Review Later". "Review Now" opens
the review queue on Suggested when one of the rows has a suggestion, else on Unmatched. Closing the sheet,
or "Review Later", skips the row: nothing is added, the notification goes away, and the row waits in the
review queue, under Suggested when it has a suggestion, else under Unmatched. A row that the user links,
adds or ignores elsewhere isn't asked about anymore, and its notification goes away. The setting applies to
the first notification of a payment, so a second app that reports the same one doesn't ask again.

**A payment with a candidate.** The user may have typed the payment already. The matching engine runs for
the waiting rows right before the sheet, so a payment typed a moment ago is linked and not asked about.
When the engine only has a suggestion, for example because the title differs, the sheet is "Already in
Cashcaval?" instead, whether the account is set to "Add directly" or "Ask me": the suggestion card of the
review queue (§5.6) with its actions, then "Add as New", which goes on to the category, and "Review
Later". "Add" and a tap on the notification open the same sheet for such a payment.

So each setting falls back to the next: Add directly asks when it doesn't know the category or may have the
payment already, and a question that the user skips becomes Review later.

A newly linked account starts with Add directly. In the database, an account without a value reads as
Review later, and nothing marks whether the user chose it, so the app never changes an account's stored
setting by itself.

The setting applies to every payment that a new notification reports, also when the bank connection
listed it first. It leaves out a payment that the user already decided on, such as an ignored one, and
one in another currency whose amount in the account's currency isn't known yet: that row waits under
Unmatched.

When the user typed the transaction first, the engine links it silently and posts nothing, whatever
the setting.

**Earlier notifications.** Notifications the phone still holds from before the source could read
them (its app's recent notifications and samples) show on the source page when the template reads
them and the source has no row for them: the merchant, the time and card number, and the amount in
its color, drawn like a transaction that isn't in Cashcaval yet. A tap keeps the row and opens the add
page on it; "Keep All Under Unmatched" keeps every one as a row to review later. Neither posts a
system notification. When a new setup saves a source that has earlier notifications, the source page
opens right after it.

**Parse failures** (EA-35). A payment that no template of its app can read stays on the device for 30
days, never synced or backed up. The source shows "3 notifications couldn't be read. The format may
have changed." A tap opens the template editor with those notifications as samples.

**Diagnostics.** For tracing duplicate or missing rows, the listener logs every post and removal of
an allowed app: the keys, ids, tags, post and `when` times, flags, group, channel, the text extras,
and whether the notification was queued, repeated a queued one, or was skipped as ongoing, a group
summary or empty. The drain logs, per notification, each template's parse, the sources it routed to and why,
its source reference and outcome; per import, the counts and the stored row each reference now
holds; and what it did with new rows. Each log keeps between 1 and 2 MB in the app's private files.
One JSON report joins both logs with the device's notification sources and templates, their rows of
the last 60 days, the external transactions, matches and decisions behind them, and the linked
transactions. "Send to the Developers" on the source page opens the shared confirmation sheet
([../diagnostics.md](../diagnostics.md)), which encrypts it to the developers or saves it unencrypted, for the
user's own inspection.

#### Scan of the bank's app (EA-18, EA-19, EA-44, EA-45, EA-68 to EA-70)

Android only, opt-in, best effort. It ships in every build (§11.5).

**How it reads.** An `AccessibilityService` limited by `packageNames` to the chosen app reads the
window's accessibility tree on content-changed and scroll events while a scan runs: the same text a
screen reader gets. Cashcaval never takes screenshots or photos of the app. An app that keeps its views
out of the accessibility tree gives the scan nothing to read (see Blockers below).

**Setup** (EA-18) starts with a disclosure, shown before Android's settings open:

- what Cashcaval reads: the text of the chosen app's transaction list and its balance, only while a scan
  runs;
- what it does not read: other apps, and anything while no scan runs;
- where the data goes: it stays on the phone as rows of this external account, and syncs like other
  Cashcaval data.

Buttons: "Turn on in Settings" (Android's accessibility settings) and "Not now". Once the user agreed,
"What the scan reads" on the source page shows the same text in a sheet, without the buttons. While the
service is off, the page has a card of its own that leads to Android's settings. On Android 13 and
later, an app installed from outside an app store, as the APK from GitHub is, also needs "Allow
restricted settings" before the switch works; the screen explains where it is, with a drawn picture
of Android's App info page: an arrow leads from the three dots to the open menu, where the entry is
highlighted. The notification setup and the notification source page show the same hint, because the
same Android rule applies to notification access. Android doesn't tell an app that its switch is blocked,
so on Android 13 and later the hint shows for as long as the access is off, unless the Play Store
installed Cashcaval. Then the user picks the app. The app list opens at once and shows a
loading indicator until Android has read the names of the apps, off the main thread. The page loads them
ahead of the tap while no app is chosen. Only the open page keeps them, and it reads them again after the
user returns to Cashcaval, so installed and removed apps show up. The list shows each app's icon.
Android draws the icons off the main thread too, and the list asks only for the rows in view, with a
placeholder until a picture arrives.

In Android 14's sources the consent dialog of an accessibility service is a fixed layout ("View and perform
actions"), so no declaration in the service's configuration changes it. The service declares only
`canRetrieveWindowContent`. It asks for no gestures, touch exploration or key events, and it never
performs an action; the disclosure above says so in the app's own words and explains the standard wording.

**Scan** (EA-19): "Start scan" opens the chosen app. An overlay (`TYPE_ACCESSIBILITY_OVERLAY`, no
overlay permission needed) shows "Cashcaval · reading · 27 rows" and "Done". The user scrolls the list
down and back up. A ring in the overlay tells when a screen was read: it fills in about the time that a
reading takes, starts over whenever the app scrolls or changes, and turns into a disc with a check mark once
the screen is read. The service reads on a thread of its own, so the ring keeps moving meanwhile. It also reads a
list that never quite stops, at the latest 0.4 s after the previous reading, and gives a reading up when the list
moves on too fast for it. The number of rows then goes up while the user scrolls. Then:

1. **Is this a transaction list?** Decided per screen, not per app, since one app also shows share
   sheets and watchlists: a screen counts when most of its rows parse into a known currency and a
   date or a date heading.
2. **Rows by structure.** Each child of the scrollable list is a row; its texts and content
   descriptions are read in order. A row that holds only a date ("Azi", "12 decembrie", "Today") is
   a sticky heading that dates the rows below it, carried across snapshots because a heading often
   scrolls out before its rows.
3. **Fields by shape**, in code and the same for every app: an amount with a sign and a currency
   code or symbol, dates (numeric, or with month names, weekdays and relative words in the recognized
   languages), an
   `MCC=NNNN` tag, status words ("Pending", "În procesare"). A text that joins an amount and a date,
   such as "-12.34 RON, 23 dec. 2026", is read as its parts, and a date that several texts print, such as
   "28" above "DEC", is read as one. The first remaining text is the
   merchant, without the brackets that hold its MCC. A text that names a category, such as "Categoria
   transport" from the description of an icon, becomes a note when another text can be the merchant. A row
   with a month and an amount, such as "DECEMBRIE 2026 | -2.310,40 RON", is the total of that month and no
   payment. Rows whose currency is not a known code or symbol are dropped, which keeps prices on
   non-transaction screens out.
   **Recognized languages.** Cashcaval knows the month names, weekdays, "today" and "yesterday" of all its
   languages (`dateWords.dart`), in full and short, and Serbian in both scripts. The names come from the
   locale data of the `intl` package; a test reads every day of a year back as each language writes it.
   Scans and statements read only the recognized languages, because an ordinary word of one language can be
   a month in another. They are one setting for the whole app, under Language & Formats. The scan's page,
   the statement source's page and the pages of an upload show and change the same setting. The template
   editor, the digit mask and the self-check of a template use them too.
   Until the user picks some, Cashcaval guesses them: the app's language, English, the languages of the
   phone, and the main languages of the countries that the phone's settings and the accounts' currencies name.
   "English (Romania)" gives English and Romanian, and so does an account in lei on a phone in English (United
   Kingdom). The setting is empty then, so the guess follows the phone and the accounts.
   **Dates in another language.** A row whose date only another language reads is left out with that reason,
   because as a row without a date it would take the date above it. The rows below it wait for the next date.
   In a payment, a word for today or yesterday counts only with a time, because alone it can be a name, such as
   Leo, which is Swahili for today.
   The preview then names the language that reads the most of them. A tap opens the list with that language
   first, and the same scan is read again with the choice. The button for a template from Gemini waits until
   then. The columns page of a statement and the sheet for an unknown PDF name such a language too. When
   several languages share a short name, such as "Dez", the other month names in the file decide.
4. **The account header** (account name, IBAN, balance) is not a transaction. Its balance becomes an
   `appScreen` balance, shown in the balance history with the user's readings (EA-40): "Available
   credit 1,481.10" with the account's 3,000.00 limit is −1,518.90 (§5.7).
5. **Merge.** Snapshots are placed where all their overlapping rows agree, so identical rows (two
   coffees of the same price on one day) keep their count (§7.3). Two rows with the same texts do not
   agree when both have a known date and the dates differ, so the same bus ticket on four days in a
   row counts four times. A row whose heading has scrolled out has no date yet and agrees with either.
   A row that the top or bottom edge of the list cuts off is left out, because a snapshot that shows it
   whole gives it. The app keeps its hidden texts in the tree, so it still links the two snapshots: a list that
   moves on by exactly one screen has no gap. A payment that no snapshot shows whole is missing, and leaves one.
   When two parts of the list don't connect, both may show the same rows. A payment that both hold then counts
   as often as in the part with more of it. Two equal payments of one day, one on each side of such a gap,
   therefore count once; the preview warns that the scan may have skipped rows.
   **Lists that scroll while they are read.** Reading a screen takes many calls to the app, and Android
   reports a scroll only after it has begun. A list gives the view of a row that scrolls out to another
   payment, so one reading of that view can hold the texts of both. The service therefore reads every row
   of a list twice, the second time after the row below it. A row whose texts or whose index in the list
   differ is left out, because another snapshot shows it whole. A row that only moved is kept. Where the
   list gives no index, the view of a row that scrolled out can show another payment with the same texts at the
   other end of the list. A row that moved is therefore kept there only when it slid by no more than its own
   height and still stands right above the next one. The rows of one snapshot are placed as separate parts
   wherever one is left out or their indexes don't follow one another: what is missing in between is a gap until
   another snapshot shows it, and a date heading dates only the rows of its own part. A heading that stays
   pinned to the top while its rows scroll therefore dates only those right below it in the list. The rows
   further down take their day from
   the snapshots that show them with the rows above.

Done returns to Cashcaval with a preview: the days covered, how many transactions of the external account
are **new, matched, changed and deleted**, the rows, and the rows that did not parse. The four counts always
show, a zero too.

- A row that is new or changed says so, and a changed one says what it was: "Changed · was Kaufland". A
  transaction counts as changed when its name, amount, day or status will differ. "Matched" ones were there
  before and look the same afterwards, and their rows are faded.
- "Deleted" lists the transactions that go. Only earlier scans listed them.
- A second "Changed" list holds those that the scan doesn't show and that lose what an earlier scan said, such
  as a hold that only a notification reports now. One that a statement or the bank connection confirms is never
  among them: it stays as it is (§7.3).
- The counts come from the import itself: the preview applies it in a database transaction, compares the
  account before and after, and takes it back (`ExternalImporter.tryOut`). When that fails, the preview says so
  and offers to try again, and Import stays off.

A scan replaces stored rows only on the days it read in full: the days strictly between the oldest and
the newest day it shows. The user may have started or stopped scrolling partway into those two days, so
on them the import only adds and updates rows. A row that did not parse may belong to the day above it,
or be a day heading that was not understood, so the days from there to the next different one are not
replaced either. A list that is not in date order (pending rows printed on top) or a scan that skipped
rows replaces nothing.

**The days that a scan shows in full** are more than those that it replaces. They prove which payment of the
bank's a scanned one is (§7.2.3), which needs two payments of one amount to go wrong, while a wrong
replacement would delete rows on its own.

- They are worked out for each part of the list that was read without a break. A place where rows were skipped,
  as when a long list loads more of them, takes away only the days around it.
- The newest day counts when the scan saw the top of the list, and so do the days without a payment after it. The
  service notes the top when the list can scroll forward but not back, both before and after it read the rows.
- The day of the scan isn't over. The scan shows its payments up to the moment when the top was last on the
  screen.
- A row that was not read may be a payment, so it takes away the days around it, as for a replacement. In a list
  whose payments all print their own date, a row with neither an amount nor a date is none, such as a tip of the
  bank's between the payments. It takes away nothing.
- Pending rows at the end of a part prove nothing, because an app may print them above newer payments. Neither
  does a day of which another part shows a row.

A scan never deletes what a statement or another source reported: its import only reaches the rows of
earlier scans, and a transaction goes only when no row is left (§7.3). It doesn't change a payment either that
the bank's own books confirm and that it doesn't list. A payment that a statement lists too
joins the statement's transaction when the scan shows that it is the same one (§7.2.1, §7.2.3).

**When the shape rules fail: a template from Gemini (EA-44, EA-45).** When more than 20 % of the
transaction lists' rows don't parse (no amount, two amounts, an unknown date format, status words that
change the meaning), the preview offers "Ask AI for a template". It also offers it when the scan
read no row at all and a screen shows at least two rows that may be payments: a row that holds a word
and a number, which leaves out the keys of a PIN pad. The samples come from the screen with the most
such rows. Gemini is never asked to parse the user's data, only to describe the app's row format:

1. The sheet shows exactly which sample rows go out, as text: up to 10 rows of the failing screen,
   headings and noise rows included. "Mask Digits" is on by default: every digit is replaced by
   another digit, keeping the shape (−49,90 can become −73,40), and every date gets another day of the
   same month. Merchant names and status words are sent as they are, because the template needs them;
   the sheet says so, and that masked data may degrade results. It also states the Gemini terms (§11.2) and has a "See prompt" link (EA-45).
   A second option, "Include the screen's structure", is on by default and adds the tree of the
   screen the rows came from: one view per line, indented by depth, with class, view id, whether it
   scrolls or is tapped, and its text with the digits masked on their own (up to 150 lines). It
   shows Gemini which texts form one row and which view is the list. It is a data part of its own in
   the sheet and in the Prompt Preview, and turning it off sends the rows alone.
   What the built-in rules read from each sample row goes along as a data part of its own, made from the
   same masked rows.
2. Gemini returns a template (a regex per field with named groups, number separators, sign words,
   void statuses, the heading shape) and its own expected parse of every sample row. It writes a pattern
   only for what the built-in rules read wrong or miss (item 7). Month names,
   currency codes and number formats stay in Cashcaval's code; the template holds only what belongs to
   the app.
3. Cashcaval runs the template on-device on the samples and compares the result with Gemini's expected
   parse. Rows that disagree go back to Gemini once for a repair. A template that still disagrees is
   not used.
4. Cashcaval shows the scan preview parsed with the template and asks the user to confirm it.
   Whatever the check says, "Edit the template by hand" opens the editor with Gemini's latest template,
   so the user can correct one that was rejected, also one whose patterns can't be used. It stays there
   until the user saves a template, turns it down or leaves the preview. When the editor already holds a
   template, saved or from Gemini, "Ask AI" first warns that it will be replaced and its changes lost. The saved template
   keeps reading scans until another one is saved.
   The page of a recorded scan offers "Ask AI for a template" too, above the template editor. The
   recording names the source that the scan was started for, and both work on that one. The samples come
   from the recording, read with the source's template and the languages, date order and currency of
   today, whatever share of the rows didn't parse. When a date is in a language that isn't on, a message
   names the language instead, and a tap on it opens the languages. The answer opens in the editor on
   that recording, under a card that says whether it passed the check and that it isn't saved. Nothing
   is stored until the user saves it there. Saved unchanged, it keeps the origin `gemini` and its
   samples. The recording keeps every attempt, also those from the preview and those that failed the
   check. A tap on one opens its template in the editor again. For a source without a saved template,
   the editor starts from the latest attempt of the scan that it opens on.
5. The template is stored per app package and app version, with the samples it was built and checked
   on (`external_parse_templates`, kind `scan`). Later scans parse on-device with no call. When the
   share of unparsed rows rises after an app update, the preview offers to ask again. A source has one
   template: a new or edited one replaces it under the same key. An account that never had one of its own
   reads with the newest template of the app, such as the one of another account.
6. A Gemini project with prepaid billing and no credit refuses every call with HTTP 402; Cashcaval says
   so plainly (§5.9).
7. A template is a pattern per field, not one pattern per row: each of amount, original amount, date,
   merchant, note, status, MCC and balance after can have its own expression with named groups, matched
   against the texts of a row joined with " | ".
   - **Every pattern is optional.** A field without one is automatic. The patterns take their texts out of
     the row first, and the built-in rules read the texts that are left. They also read a field whose
     pattern doesn't match a row, and headings, labels and month totals. A template with nothing set reads
     like the built-in rules alone.
   - **A row that the amount pattern doesn't match is left out**, because a guessed amount is worse than none.
   - **A pattern says where a field stands, and Cashcaval reads what stands there.** The amount's group can
     hold the number alone or the whole amount, with the sign and the currency on either side. A sign or a
     currency right next to it counts even when the pattern leaves it out. A date can span several texts.
   - When the amount pattern fits several places, the first one in the account's currency outside the
     merchant is the amount, then the first with a known currency. An amount in another currency that is
     left becomes the original amount, and an original amount is never in the account's currency.
   - What is left of a text that lost a part is split again, so the amount in "Corner Shop, -12.34 RON,
     23 dec. 2026" is found when a pattern took the date.
   - An `MCC=NNNN` tag is left out of the merchant whatever the pattern takes.

   The self-check compares the captured date text, and then reads the samples with later months (§7.8). The repair round is a second request and goes through the Ask
   AI sheet like the first, so every call to Gemini starts with the user's tap on Send.
8. A template can also say where the list is: `list_view_id` and `list_class` name the scrollable
   node whose children are the rows, for an app whose list is not the node with the most rows. The
   classifier looks for a node that matches the hint first and falls back to its own search when none
   does. Cashcaval leaves the hint out of Gemini's answer when it matches no node of the screen
   structure, and when the search finds the same list without it.
9. The user can write or edit a template by hand (EA-19 and the source page's Template row). The
   editor lists the fields as text (the eight patterns, the heading and ignore patterns, the list
   hint, the decimal separator, the words and the unsigned rule). An empty pattern says "Automatic", and
   Save stays off while nothing is set. The editor reads a saved scan again
   with the template as it stands, a moment after each change: the rows it reads, and the rows it
   leaves out with their reasons. When no screen reads as a transaction list, it says what the
   closest screen reads as, for example that rows lack a date. Nothing leaves the phone. Saving
   stores the template with origin `user`; the editor can also remove the stored template, after asking.
   The account then reads with the built-in rules until the user saves a template again, on every synced
   device, whatever other templates of the app exist. Saving and removing also delete the app's templates
   that no account reads with. Leaving with changes that aren't saved asks before it discards them.
   - **Saved scan** (EA-68). The editor shows which recording it reads, with its date and verdict. It
     starts on the newest one of the source's own app, or on the scan of the preview. A sheet lists
     the other recordings of that app. The result follows at once, and the fields stay as typed.
     "Today" on a screen is the day of its scan. The template is stored for the app version of the
     newest scan it was tried on.
   - **Recorded screens** open from here too (EA-69), with what the template makes of each row. While
     the template can't be used yet, they show what the built-in rules make of it. A node with
     children has "Use as list view ID" and "Use as list class", which fill in the list hint and
     return to the editor.
10. A pattern that repeats a group with another unbounded repeat inside makes the template unusable,
   whether Gemini or the user wrote it (`patternSafety.dart`, §7.8). The prompt says so.

**Scan diagnostics.** A scan is recorded only while it runs, on the phone only, and never sent
automatically. A recording holds the raw accessibility snapshots (class, text, content description,
bounds, view id, flags, scroll state), the classifier's decision for each screen and row, the
aligner's decisions, the template results, the Gemini attempts, timings, the app's package and
version and Cashcaval's version. It lives in `scan_diagnostics/` in the app's support directory as
one JSON file each, capped at 80 snapshots and 3 MB and deleted after 5 days. The latest three
sessions are kept; a fourth scan deletes the oldest. A session flagged as "didn't parse properly" stays
past both limits. When all sessions together take up more than 20 MB, the oldest go, the flagged ones
last, but never the latest scan. This cleanup runs after a scan, when the list of recordings opens and when
the app starts, and also deletes what a save that was cut short left behind. Android's backup rules
(`data_extraction_rules.xml`, and `backup_rules.xml` up to Android 11) leave out `scan_diagnostics/` and
the notification diagnostics in `diagnostics/`, both from the cloud backup and from the transfer to a new
phone. "Scan diagnostics" (from the scan source page and from the preview)
shows the session with a one-line verdict, shows why rows were left out, opens its recorded screens,
opens the template editor on it or asks AI for a template, for the source that the scan was started for,
flags a session as "didn't parse properly", and offers "Send to the developers" (the shared
encrypted-bundle sheet, `cashcaval@cvjd.me`, with a plain-words warning that real names, amounts and
account numbers are in the bundle and that people and automated tools may read it). The sheet can also save the
file, encrypted or, for the user's own inspection, unencrypted. A preview with no rows, or a template that
failed its check, shows "Send diagnostics" inline: three taps from a bad scan to the mail.

**Recorded screens** (EA-69) shows the screens of a recording one at a time, each as a tree of nodes that
open and close. It starts on the screen with the most rows. A node shows its text or its class, its view ID,
and what the scan made of it: the list, a row with its amount, day and merchant, a date heading, a row that
is not a payment, or a row that was left out with the reason. "With text" lists only the nodes that hold a
text, under their row and list, and "All nodes" lists the whole tree. A search looks at every node's text,
content description, view ID and class. The indent shrinks for a deep tree, so the text keeps its room. From
the diagnostics, the rows are those that the scan itself read. The page says when the tree was cut off at the
service's limit of 2,500 nodes, and how many earlier screens the recording no longer holds. A recording that
is cut off says that it can't be read, and can only be deleted.

A tap on a node opens its values (EA-70): for a row the joined text that the patterns read, then the text,
content description, view ID, class, position and properties. A tap on a value copies it. Nothing else
copies, sends or stores what the screens hold.

**Blockers**: an app can mark views `accessibilityDataSensitive`, which hides
them from services that are not accessibility tools, and Cashcaval cannot claim to be one; sideloaded
installs on Android 13 and later need "Allow restricted settings"; a banking app may warn about or
refuse to run with an unknown accessibility service. The
source shows "Meridian Pay hides its rows from Cashcaval" when every row of a transaction screen comes
back sensitive or empty.

#### Other APIs (EA-43, EA-20)

One source kind, `api`, covers every service that has an API. No API source is built yet (EA11). Each
service gets its adapter only after its API and terms are
checked: personal keys, rate limits, which accounts it covers, and whether it needs a paid plan.
Splitwise's API appears to need a paid plan, which is still to be confirmed. Until its adapter ships,
a service shows "Coming later" in EA-43, Splitwise included, and cannot be chosen.

Each service is an adapter (`ExternalApiProvider`) with:

- what the user enters: a personal API key, or a key and a secret, created in the service's own
  settings and pasted into Cashcaval, kept in secure storage (§6.6). Cashcaval registers no OAuth
  application with any service and ships no secret;
- `accounts()`: the accounts or currencies it can mirror; each becomes its own external account;
- `fetchRows(since)`: rows in the shape every parser returns (§7.1.1), with the service's IDs;
- `fetchBalance()`: one `apiBalance` value;
- whether its history is complete for the period it returns (Splitwise: yes);
- how often to fetch: on app open when the last fetch is over an hour old, and at most twice a day
  in the background.

The badge is "API"; the source row on EA-05 names the service ("API · Splitwise"). EA-43 lists the
services.

**Splitwise (EA-20)**, once its terms are checked. Setup: paste a Splitwise API key; the screen
lists the steps to get one. Cashcaval reads the user's name, friends and groups, and the user picks the
currency. Splitwise keeps balances per currency, so each currency is its own external account, as
a multi-currency bank account's currencies are. The one in the pending reimbursements account's currency
links to that account (§4); another currency links to a Cashcaval account in that currency. Rows: each
expense with the user's net share (positive when others owe the user, negative when the user owes),
and each settle-up as its own row. They map to the paired legs and transfers in that account (§9).
Balance: the user's net balance in that currency.

**Brokers** (Trading 212, XTB, Tradeville and others). Cashcaval mirrors the broker's cash account: what
goes in and out of it. Rows: deposits, withdrawals, buys and sells as cash movements (instrument
and quantity in the note), dividends, interest, fees and taxes, and currency conversions. Balance:
the free cash. Holdings and market value stay out (§14). Each broker's adapter starts only after a
check that it offers retail clients a usable API with a personal key, and on what terms (§13,
question 13).

### 5.5 External transactions view (EA-22, EA-23)

A list per external account, grouped by day like the transactions list:

- **Name**: the renamed merchant (rename plan). The raw text sits below in small, faint type when it
  differs.
- **Badges** for the sources that saw it: Bank, Notif, PDF (CSV or XLSX when the account's
  statements are spreadsheet files), Scan, API.
- **Status**: a "pending" tag on a payment that the bank itself lists as pending, in its connection or
  its app; void rows struck through. Neither a notification nor the user tells whether the bank booked the
  payment, so a payment that only they reported carries no status.
- **Right side**: the amount, and the match state: ✓ Linked, ? Suggested, • Unmatched,
  ⚠ Conflict, – Ignored, – Cancelled out ([cancelled-pairs.md](cancelled-pairs.md)), – Deleted. Rows
  before the clean slate are faint. Nothing waits for the user there, so a row that isn't linked says – Ignored, as if the
  user had ignored it. Cancelled-out rows are as faint. A row that Cashcaval added a
  transaction from says ✓ Linked too. The detail tells the two apart. A payment that awaits its statement (§7.7) has the
  state that it has otherwise.
- **Balances** stand among the rows as lines (EA-49, §5.11). The date of a day that matches has a flag (EA-73, §5.11).
- **Filters**: two rows of chips that scroll sideways, each to choose several from. The first has Balances while
  there are any, and one chip per source, outlined in the colour of its badge. The second has the match states that the
  rows have, in their colours, and Pending while the bank lists any payment as pending. A row shows when one of its sources and its state are chosen; a
  row of chips without a choice lets everything pass, but for the deleted rows, which show only under their own chip
  (§5.11). Search by merchant or amount.
- **Loading**: the rows wait for their states and the balances, so that nothing moves them (§7.10).
- **Opened at a row**: "Go to Transaction" of the review queue (§5.6) opens the list scrolled to one row,
  which flashes. The account page opens it in the same way at a balance line that doesn't match. Without the row in the list, the list stops around its date.

**Detail** (EA-23):

- **Merged values**: event and booking dates, amount (with the original amount and rate for FX),
  merchant, note, status. "Edited" marks a transaction that shows something else than its sources say, because the
  user edited it (EA-72, §5.11).
- **Awaiting its statement** (§7.7): one line in the card of the merged values, "Not on the statement yet · next one by
  Dec 5". It doesn't show before the clean slate, or on an ignored or cancelled-out transaction, because nothing waits
  there.
- **Seen by**: one card per source row with its own values, its raw text (expandable) and when it
  arrived. Values that disagree are marked ("Notification said 23.00"). A notification's card shows no
  status.
- **In Cashcaval**: the linked Cashcaval entry (§9): a transaction row, or a composite's header row with its
  items as lists show them (a tap opens it), and how it was linked: "Linked automatically: same amount, same day, names
  agree" or "You linked it on Dec 3". Actions: Change, Unlink. A row without a link shows its
  suggestion card from the review queue, when it has one, above Add or Link…. A purchase that several accounts paid has its
  price, and a line for each account with what it paid.
- **Edit** (EA-72, §5.11) is a button at the top, unless the bank connection or an API reported the payment.
- **Menu**: Ignore; Delete (§5.11); Split sources, when several sources saw it (moves a row that was merged by mistake
  into an external transaction of its own, §7.2.5); Rename merchant (rename plan), unless the user typed the name. A
  deleted row has Restore instead of a menu (§5.11).
  Merging starts from the list (EA-71, §5.11).

**The bank box of the transaction page** (EA-30) says what the bank saw of the transaction. It has the chain, which the
lists and the account cards use for the same thing, and the word "linked". Fees and refunds use neither
([linked-transactions.md](linked-transactions.md)).

- **Linked**: "Linked to Bank" with the badges of the sources, or "2 bank transactions". Bank transactions of several
  accounts add the accounts' names. A tap opens Link Bank
  Transactions, where the linked ones are checked. A long press opens the bank transaction. With several, the sheet "Open
  Bank Transaction" asks which one.
- **Empty**: an outline, "No bank transaction linked · Tap to choose". A tap opens Link Bank Transactions.
- It shows only in an account with an external account. An itemized transaction has it on its page.
- **The other side of a transfer item** is an entry of its own, with a box of its own (`widgets/legBankBox.dart`). It stands in
  the sheet of the item. For an account that paid a part of a purchase, it stands on the page, below the box of the main
  account. Each of these boxes names its Cashcaval account below the title: "● Cash", or "● Cash · Tap to choose". The box
  of the main account names its own too, while other accounts paid with it.

The box has two places. An empty one stands on the page only when a bank transaction should come: the transaction is paid
and dated after the clean slate. Before the clean slate, and on a new transaction, the empty box stands under More
Options, because nothing waits there. As soon as something is linked or chosen, the box stands on the page.

**The box of the other side** links at once, like every box of a saved transaction, and saves nothing else of the sheet or
the page.

- The picker compares the rows with the other side as it is edited: its amount, the day and the name.
- An item that was never saved has no box, because there is nothing to link to yet. Neither has one with another account than
  the saved one. The box comes back with the saved account.
- The sheet has no More Options, so before the clean slate it has no empty box.
- While the transaction waits to be paid, the other side has no empty box: the box of the main account pays all of it. A tap
  on a linked one opens the bank transaction instead of the picker.
- When a bank row of the other side pays the transaction from the review queue, every side keeps its scheduled amount. The
  bank row says nothing about the total. "Amounts differ" asks when the bank has another amount.

**Before the first save**, the page keeps what the user chooses, and links it in the database transaction of the save
(`PageBankLinks`, `linkChosen`). So the matching never sees the transaction without its link, and links no second one. This
holds for a fee or a refund too, which waits for the save of its main transaction.

| While the choice waits | What happens |
|---|---|
| The page has empty fields | Amount, day, title and category are filled in, as on the page that Add opens (EA-26). The amount is in the currency of the account. Nothing that the user typed changes, and neither does the due day of a scheduled transaction |
| The user chooses another bank transaction, or none | A field that still has the value of the first one gets that of the new one, or is empty again. What the user changed since stays |
| The user picks another account | The choice goes, because it belongs to the external account of the first one. Going back brings it back |
| The user types another amount or day | The choice stays. "Amounts differ" asks about it after the save |
| The transaction is upcoming or repeats | The box says "Saving marks the transaction paid". The save pays it with the bank's amount and day, as on the page of a saved one |
| The user leaves without saving | The choice is dropped, after the question about unsaved changes |
| It was linked or ignored in the meantime, here or on another device | The transaction is saved without it, and a snackbar names it |

**While a saved transaction is split** and its items aren't saved yet, the box stays, and links at once as always. The save
moves the links to the itemized transaction (§9, item 2), and merging moves them back.

**Linked Bank Transaction** is a filter of Transactions and Search. When there is an external account, the list of accounts that
their chips open has a box for it above the search. Each tap goes on to the next choice: any, "Bank transaction linked", and "No
bank transaction linked". The last one leaves the entries whose page shows the empty box, by the same rule: paid, in an account with
an external account, and after its clean slate (`database/bankRowSql.dart`). An entry that waits to be paid never counts,
although its page can show the box.

**Link Bank Transactions** (`bankRowPicker.dart`) opens with a tap on the box.

- It lists the account's rows within 31 days of the entry that no entry has, and those in conflict, which say
  "⚠ Conflict" and, when another entry has them, "Linked to Lunch". A row that is picked from there turns the other
  entry down, as Change does.
- The rows of the entry come first. Amount and day are compared with the page as it is, also before its save.
- A search by merchant or amount finds rows of any day. A picked row stays in the list after the search.
- Chips set the order: Best match (the same amount first, then rows that no entry has, then the nearest day), Date or
  Amount. The same amount is the entry's total, what its linked rows leave open of it, or its net (§5.6). A second tap
  turns Date and Amount around. The order stays for the next time.
- One picked row links to the entry, several link as a group. With rows linked before, the button is Save Changes, and
  a row that is unchecked is unlinked. The total of the picked rows shows against the entry's. One snackbar with Undo
  covers all of it.

A pending entry (§7.4.1) shows the empty box too, also when it was due before the clean slate. One that repeats shows it
once its due date is at most a period ahead, or 31 days when that is longer: until then, a payment belongs to an earlier
occurrence. The list has the rows from 31 days before the due date on, however late, and those of the last 31 days that
can pay it (§5.6). It leaves out money that goes the other way, says that linking marks the transaction paid, and has a
Mark Paid button. The edit page saves and closes first, because its fields still hold the unpaid entry. When
the saved edits moved the entry to another account or turned it from an expense into income, the rows no
longer fit: nothing is linked or paid, and a snackbar says why ("Not linked · Different account").

**Lists of transactions**: the account chip of a transaction that an external transaction links shows a
small link after the account's name, with a label for screen readers. It shows wherever the account chip
does: in all three list layouts when the account labels are on, and on the header row of a composite,
which always has the chip. A composite is linked as a whole, so its items show no link. All rows share
one watch of the links (`watchLinkedEntries`), which follows a link that is made or removed while the
list is open.

### 5.6 Review queue (EA-24 to EA-29)

One queue per external account, and a combined one on the External accounts page. Four segments
with counts: **Suggested**, **Unmatched**, **Conflicts**, **Matched**. Badge counts leave out
Matched.

**Suggested** (EA-24, EA-28): cards that pair an external transaction with a Cashcaval proposal, and say
why in words ("same amount · 1 day apart · names agree", "amount differs by 0.60 · same day").
The line of a Cashcaval entry has a tag with the name of its account and the circle in the account's color. The tag is
grey, and tinted when the entry is in another account than the one that the shadow account is compared with.
A card has two buttons: the action of its kind in the table, and Others, which links the card's rows to
an entry from the picker of Link to existing. Others leaves out only the entry that the first button links the rows to,
as in Link, Link all, Move and link, and Mark paid. The entries of a split are all in it, because Combine links the row
to a new receipt. So is the purchase of a refund, whose amount in Cashcaval can have the refund in it already. A transfer
has Link to existing instead, and a payment with its refund and a refund found by its amount have buttons of their own.
⋮ has Add instead, Go to Transaction, Go to Candidate and Ignore. A wrong suggestion goes away once the user links the row to another entry, adds it or ignores
it. Kinds:

| Kind | Example | Action |
|---|---|---|
| One to one | "−23.40 ZipRide ↔ ZipRide −23.40, same day" | Link |
| A payment with its fee or what came back, in one bank row | "−1,201.50 EasyPay ↔ To savings −1,200.00, which has a fee of −1.50. Net −1,201.50 · same day" | Link |
| Several bank rows, one Cashcaval entry | "Interest +10.00 and Interest tax −1.50 make 'Interest' +8.50" | Link all |
| Other account | "FreshMart −84.00 is in Cashcaval under Cash on the same day" | Move and link. The button doesn't name the account, whose name can be long; the reason above it does |
| Transfer between linked accounts | "−500.00 from Current and +500.00 into Savings on Dec 1" | Create transfer (both legs linked), or link to an existing one |
| Mark paid | "'Phone bill', due Dec 5, is unpaid in Cashcaval. The bank paid −52.10 on Dec 3" | Mark paid with the bank's amount and date (below) |
| Transfer with the pending reimbursements account | "+60.00 from Tudor Sava, 'pizza friday' ↔ the transfer +60.00 from Pending reimbursements into Card on Dec 8" | Link |
| Split (needs composite transactions, §9) | "−90.00 Pizzeria = 'Pizza' −30.00 + friends' share −60.00, a transfer to Pending reimbursements" | Combine: one composite with an expense item and a transfer item, whose paired leg stays in Pending reimbursements |
| Refund or cashback (needs linked transactions, §9) | "+49.00 GadgetHub looks like a refund of −249.00 on Nov 20" | Add as refund (Add as cashback when the row's kind hint says cashback) |
| Refund found by its amount | "+87.35 PayHub ↔ Kettle −87.35. Item of Home store · same amount · 39 days apart · names differ" | Add as refund, or Not a refund (below) |
| Payment and refund that cancel each other out ([cancelled-pairs.md](cancelled-pairs.md)) | "−14.12 ZipRide and +14.12 ZipRide on Dec 3" | Link both. Neither needs a transaction |

**A refund found by its amount** (pass 13 of §7.4.2) is income of exactly the amount that an older purchase comes to. The
purchase is a transaction, an item of a receipt or a whole receipt.

- These cards come after all other suggestions, in the queue and on the home page, whatever their day. Within both groups, the
  newest comes first.
- The card is headed "may be a refund", because often only the amount says so. It names an item with its receipt. When a
  part came back already, or the purchase has a fee, it names the net: "net −57.35".
- Add as refund adds the income as a refund of that item, transaction or whole receipt. Undo deletes it again.
- Not a refund moves the row to Unmatched for good: no other purchase of the same amount is suggested for it either.
- ⋮ also has "Add as refund, cashback or reimbursement…", which picks another purchase, and Link to existing…. For a row
  whose category isn't known, the picker has the purchases of its exact amount at the top.
- A row that the other account proposes a transfer for has only the card of the transfer. A conflict of the row (§7.4.6)
  comes first too, and the suggested purchase doesn't count as the row's own entry there.
- "Add directly" asks about such a row, as about any row with a suggestion (§5.4).
- "Ask AI" doesn't get these suggestions, since it finds purchases by amount itself.

**A transfer between linked accounts** stands in the queues of both its accounts, with the same button and the same
result.

- Each queue shows it from its own side. The account's own row comes first, and Link to existing, Add instead, Ignore and
  Go to Transaction are about that row. Go to Candidate opens the row in the other account.
- The queue of every account has one card for it, that of the account that the money left. There it counts once: a
  transfer makes "1 to review" of each account, of Home and of all accounts together. The counts of the accounts can
  therefore add up to more than that of all of them.
- The matching of one account can find it alone, because each bank row has one proposal: the other row may also look like
  an entry that Cashcaval has. The other account's queue then has both cards for that row. A row in a conflict keeps its
  transfer card too.
- It goes from every queue as soon as one of its rows is linked or ignored, and comes back with Undo. A row that a clean
  slate holds makes no transfer either (§7.9.5).

**Unmatched** (EA-25): external transactions with no candidate. One whose amount in the account's currency
isn't known yet shows the amount that its source stated, "−€12.00", like everywhere else. Split, Transfer and
Refund then start from what it is worth at the rate of the payment's day, as the balance check does (§7.9.1),
and the add page marks it: "−€12.00 · ≈ −lei59.62".

**A row that names an amount in another currency** gives a payment in that currency when it is added, by Add, "Add
directly" or the sheet of EA-47 ([transaction-currency.md](transaction-currency.md#54-matching-and-merging)): 12.00
EUR, and beside it the bank's amount or an estimate at the rate of the day. The estimate takes the bank's amount by
itself once that arrives, so nothing asks. Without an exchange rate, a row without an amount in RON can't be
added, and Cashcaval says so.

When the bank lists such a payment without the 12.00 EUR and more than 5 % off the estimate, the two rows don't
merge (§7.2.1). Suggested then pairs the bank's row with the payment: "−€12.00 · lei4.46 over the
estimate · same day". Up to 10 % off, the amounts are enough. Up to 25 %, the names have to agree too (pass 11 of
§7.4.2). Link merges the two rows, and gives the payment the bank's amount when that is at most 10 % off the day's rate.
Otherwise "Amounts differ" asks. Further off, the row waits under Unmatched, and Link to Existing does the same. More than
10 % off, or for an entry whose amount the user typed, Link merges at most one row: the nearest one of the same name,
within 4 days, when it and the whole entry are each worth the bank's amount to within 25 %. Several payments of one
entry therefore stay apart.

The same goes for a payment that the user typed in RON while the bank or a notification names the 12.00 EUR. So a payment
in another currency that Cashcaval has isn't offered for adding: "Add directly" asks "Already in Cashcaval?" first (§5.4).

A tap on a row under Unmatched opens the row actions sheet, which offers:

- Add: opens the prefilled add page (EA-26).
- Link to existing…: Cashcaval entries (transactions and composites) of this account within 30 days, in the order
  below. The chips of Link Bank Transactions (§5.5) set another order, Date or Amount, which stays for the next time. A search
  by title, note, item or amount finds entries of any day, and Show Older, a small button at the end of the list, adds
  a year each time. A tap chooses an entry with the radio button at its end, and Link stores the choice. The radio
  button of a composite has an arrow in it: the tap that chooses the composite also folds its items open, and the next
  one folds them again. A bank row belongs to the whole composite, so a tap on an item chooses that. The sheet is
  built like the "Link To" picker of a transaction (`transactionPicker.dart`). Pending entries of the same direction
  are among them, with their due date ("Due Dec 28") and a light amount. When there are any, a line above the list
  says that linking one marks it paid.
- **The best match in Link to existing** goes by what is still open of an entry (`openAmount.dart`): its total without the
  bank rows that are linked to it already. An entry of 47 with a row of 20 fits a row of 27.
  - A paid entry with fees or money that came back on the same day and in the same account also fits its net, what it
    comes to with those (`entryNet.dart`). A bank can take a fee together with the payment, or book cashback at once. An
    entry of 500 with a fee of 2 and 3 back fits a row of 499, and shows "net −lei499.00". A linked transaction with a
    bank row of its own doesn't count. A row that is the net of its entry is no conflict (§7.4.6), and AI suggestions
    leave the pair alone. Suggested proposes such a link by itself (pass 12 of §7.4.2).
  - Of a purchase that several accounts paid, each account's part has its own net: the part with the fees and what came
    back in that account.
  - "Best match" has the entries whose open amount is the row's, and those within 7 days whose name shares a word with
    the row, whatever their amount: a bill can have another amount every month. The same amount goes first, then the
    nearest day.
  - "Scheduled" has the pending entries that are no best match (below).
  - "Other transactions" has the rest, the closest open amount first. For a row without an amount in the account's
    currency, the nearest day goes first.
  - An entry whose rows leave nothing open comes last and is never marked "same amount". Its rows add up to its total, or
    are more than it, or the user accepted the difference, or one has no amount to compare. It can still be picked. Rows
    that name what they paid in the entry's own currency count by that. The rows that look for an entry don't count
    against the one that they are linked to now.
  - In every order, an entry with bank rows says so below its amount: "✓ Linked", or "✓ Linked · −lei27.00 open".
- **Scheduled payments in Link to existing** don't go by the 30 days, because a series has one pending occurrence and it
  can be due long after the payment, or be overdue for months (`duePayments.dart`):
  - An overdue one is always in the list. One that repeats is in it up to a whole period before its due date, and at least
    30 days. A payment from before that belongs to an earlier occurrence. One that doesn't repeat is in it at any time.
  - They have a section of their own below "Best match", unless their bank rows leave nothing open. One whose name
    shares a word with the bank row comes first, then one of the same amount, then the one that is due nearest to the
    row. Other amounts don't count, because a bill can be scheduled at 0. The section shows the first 5, and "Show 3
    More" the rest. A search shows all that it finds.
  - One can be a best match only when it is due within 30 days of the row and the row is no closer to the occurrence
    before. The next occurrence of a payment that was made today has the same name and amount, and stands under
    "Scheduled".
  - With the order Date or Amount, they are among the other entries.
- Link to its refund…, or to its payment…: the other half of a pair ([cancelled-pairs.md](cancelled-pairs.md)).
- Transfer to or from another account….
- Split… (§9).
- Add as refund, cashback or reimbursement… (§9), on a credit row: picks the purchase in the
  linked plan's picker and creates the linked row. Reimbursement is for a third party such as an
  employer or an insurer; a friend's payment is a settle-up instead (below).
- Ask AI: about this row and the other unmatched ones (EA-46, below).
- Edit (EA-72, §5.11), unless the bank connection or an API reported the row.
- Go to Transaction (below).
- Ignore, with an optional reason. "Ignore everything before this date" also opens the clean slate sheet for
  that day (§5.11).
- Delete (§5.11).

**Linking to a pending entry** marks it paid, from the Mark Paid card and from every picker: Link to
existing, Others, Change, a selection, and the box of the transaction page. Cashcaval never does it
by itself (§7.4.3).

- The entry takes the bank's amount and the day of the payment, whatever the setting "Paid Date" says. Several
  rows pay it with their sum, on the day of the last one. When a row has no amount in the account's currency, the
  entry keeps its scheduled amount. The row's original amount then tells which way the money went. An entry in
  another currency also takes the original amount that the bank names
  ([transaction-currency.md](transaction-currency.md#53-settlement) §5.3).
- The app's own mark-as-paid does the rest: it adds the next occurrence with the scheduled amount, counted
  from the due date, unless the end date or the goal ends the series. The other leg of a repeating
  transfer is paid with it, on the same day, unless it was paid before: then it keeps its amount and its day.
- One snackbar says when the entry is due next, or that the series ended, and offers Undo. Undo makes the
  entry unpaid again with its old date and amount, and the other leg too if the payment paid it. It removes
  the next occurrences that were added, except one that was paid or skipped since, and puts the earlier
  decision back. Changes to the entry's other fields stay.
- Unlink, later, leaves the entry paid. "Remove Payment" on the transaction makes it unpaid.

**Selecting several rows** works as in a list of transactions: a long press selects the first one, and
taps add or remove others while any is selected. The selected rows are tinted, without check boxes. A bar
slides over the top of the page, on one row like the bar over a list of transactions: an arrow, the count,
the total, + for Add, and ⋮ with Link to existing, Ignore and Delete. Rows in several currencies add up in the
primary one, and a row without an amount in its account's currency counts in the currency that it shows. The arrow, Back and another tab clear the selection.

- **Add** takes the rows whose category is known at once. It asks about the others in the sheet of EA-47,
  one after another ("1 of 2"): a category adds the row, Edit opens the add page, and Review Later or
  closing the sheet leaves the row under Unmatched.
- **Link to existing** links all of them to one Cashcaval entry, as the picker of the transaction page's box
  does from the other side (§5.5). The entries within 30 days of any of the rows, and the scheduled payments that any
  of them can pay, come ranked by how close what is open of them is to the rows' sum. An entry belongs to one account,
  so rows of several accounts don't link together; a snackbar says so. When the sum differs from the entry, the group
  shows under Conflicts.
- **Ignore** takes one optional reason for all of them. "Ignore everything before this date" is for a single
  row.
- **Merge** is only in the list of an account, where the rows of one payment stand together (EA-71, §5.11).

**Going to the transaction.** Every tab can open the list that holds a row, so the user sees what is
around it. The option is in the sheet of the row, or under ⋮ on a card:

- **Go to Transaction** opens the external account's list (EA-22) at the bank row.
- **Go to Candidate**, under Suggested and for a possible duplicate, opens Search at the Cashcaval entry, over all time
  and all accounts, because what the other accounts have on those days helps to recognize it. For possible
  duplicates and for the parts of a split, it goes to the newest one. The candidate of a transfer between
  linked accounts is the other account's bank row, so it opens that account's list. A conflict without a
  Cashcaval entry has no such option.
- **Go to Linked Transaction**, under Matched and Conflicts, opens Search at the entry the row is linked to, in the same
  way.

Both lists build their rows only near the screen, so the page moves down by the dates of the day dividers
until the row is built (`scrollToRow.dart`), puts it in the upper third of the screen and flashes it. A list
of all accounts draws some entries together with others, and only the entry itself flashes:

- one side of a transfer: its line, and not the line of the other side;
- a fee, a refund or money back: its row under the transaction that it belongs to;
- a receipt, or a purchase that several accounts paid: its header as a whole;
- what one account paid of such a purchase: the line of that account in the header.

Search has empty spaces in the place of the days above the entry until it gets there (`DaysAbove`), because
building the rows of some years takes seconds. The correction of a clean slate opens in Search too, but only
with its own account, because it is about that account's balance.

**Rows from people.** Balances with friends live in the pending reimbursements account (§4), so a
row whose counterparty looks like a person offers, before a plain Add:

- **Settle-up**: a transfer between this account and the pending reimbursements account. Tudor
  Sava's +60.00 becomes a transfer of 60.00 from Pending reimbursements into Card; money the user
  paid a friend goes the other way. The bank row links to the transfer's leg in this account.
- **Shared expense**: Split… with the user's share as an expense item and the others' share as a
  transfer item to the pending reimbursements account (§9).

A plain Add follows, for money that isn't between friends.

The pending reimbursements account is one setting for all accounts, asked the first time it is
needed. Cashcaval never records a friend's payment as a reimbursement link. When the user already
entered the settle-up as a transfer, the bank row matches the transfer's leg in this account like
any other transaction (§7.4); the friend's name in the bank text counts toward the similarity with
the transfer's title and note.

**Conflicts** (EA-27):

| Conflict | Meaning | Actions |
|---|---|---|
| Amounts differ | A linked pair whose amounts no longer agree: FX settlement, a tip, an edit | Use bank amount, which takes along the other leg of a transfer in the same currency, unless a bank row of its own accounts for that leg; Keep mine (stored as an accepted difference); Unlink |
| Not confirmed by the bank, or Not on the statements | A transaction that only notifications, scans or the user reported, which no complete source confirmed, although complete sources now cover its whole posting window: the payment day plus the account's posting delay (§7.7). The title names the source that covers it | Merge with… a booked row, through the sheet of EA-71 (§5.11); Delete (§5.11); Keep |
| Sources disagree | Two source rows of one external transaction differ beyond rounding. Booked data wins | Dismiss; Split sources |
| Group doesn't add up | Several external transactions link to one Cashcaval entry, all have an amount in the account's currency, and their sum differs from its total | Use bank amount, which sets the entry to that sum, or Edit amount when the sum can't be its amount; Unlink one |
| Possible duplicate in Cashcaval | More Cashcaval entries with one name fit exactly on a day than there are bank rows for them. Only the entries left over count, each on the bank row closest in time. As many equal entries as bank rows are no conflict. The card lists the bank row and the entries as a suggestion does | Delete one; Link one and keep both |

A card has two actions beside ⋮ in one bar, as a suggestion does. ⋮ also holds the third action of a conflict that has
three: Unlink for "Amounts differ", and Delete for a transaction that the bank didn't confirm.

**Use bank amount for a group** gives the entry the sum that the card shows, by the same rules as for one bank row
(`useBankAmount`). The links that the matching made become the user's own, so the next run keeps them.

- A receipt gets the sum as its total, and its Rest takes the difference. A payment in another currency also takes the sum of
  the original amounts that the rows name. The other leg of a transfer follows. Of a purchase that several accounts paid,
  only what this account paid changes ([composite-transactions.md](composite-transactions.md)).
- Fees and money that came back beside the entry stay as they are, because the total on the card is the entry's alone. When
  one of the rows is such a fee, Unlink one is the right answer: the row can then link to the fee itself.
- The card has Edit amount in its place when the sum can't be what the entry cost (`groupAmountFits`): it is 0 or goes the
  other way, such as that of a payment and its refund, or the entry is in another currency and the rows name several.
- A row that the bank voided stays linked but doesn't count in the sum, and an entry with one other row left is "Amounts
  differ". The same goes for every other sum of an entry's rows, such as in what AI is asked about
  (`AccountLinkState.paymentsOf`).

**A deleted Cashcaval transaction** is no conflict: the bank row that was linked to it is open again. It shows under
Unmatched, or under Suggested when the engine finds another candidate.

**Matched** (EA-29): links the engine made in the last 14 days, newest first, each with "Undo". This
is where the user spot-checks automatic links. A tap says why the two were linked and offers to go to
either one. It also lists a payment in another currency that took the bank's amount in that time, whoever linked it,
with a third line: "−€12.00 · estimate was ≈ −lei59.64" (TC-07 of [transaction-currency.md](transaction-currency.md)).

**What the actions store.** Every action writes the external transaction's decision row and then
runs the engine for the account. Link, Link all and Move… write `confirmed`; Add,
Settle-up, Transfer…, Split… and the refund actions write `created` with the new entry. Undo, Change
and Unlink add the entry to `rejectedEntryRefs`; when it was the link, the kind becomes
`rejected` and the row returns to the queue. Ignore writes `ignored` with the optional reason. Keep mine sets `acceptedDifference`; Keep and
Dismiss set the conflict's bit in `dismissedConflicts`; keeping an automatic link's conflict turns
the link into a `confirmed` decision, so the dismissal stays with it. A decision that names a deleted entry stays as
it is and counts as `rejected` while it is read, so the link holds again if the entry comes back. Link one and keep both writes
`confirmed` and sets the bit too, so the kept entry doesn't move on to another equal bank row. "Ignore everything before this
date" writes the clean slate that the user then saves.

**AI suggestions** (EA-46). The user can ask AI about the rows that no link settles yet: from Unmatched ("Ask AI"), from a
balance check that no small set explains (EA-32), and from the review queue, which has "Ask AI" above its tabs while more
than five suggested, unmatched and conflicting rows are open. Balance Reconciliation has to be on in the AI settings
([ai-providers.md](ai-providers.md) §5.8), and so do Bank Statement Scanning and Bank App Scanning for the other questions
of this document.

- A text model of Gemini or OpenRouter gets every unlinked bank row and entry since the clean slate, or without the
  balance of one since the bank's first row or statement: at most 100 of each side of an account, nearest first. It gets
  them whatever the matcher proposes, because a proposal can be wrong. The matcher's proposals go along as guesses, the
  linked rows with an open conflict too, and what the app worked out about the numbers (§7.8). The model can ask for more: older rows, linked ones, the items of receipts, and other accounts.
- It finds a payment whose amount or sign was typed wrong, one in the wrong month, one that was entered in parts, several
  payments entered as one sum, an entry typed twice, one in the wrong account, a refund for an item of an old receipt,
  a payment that was cancelled, money that only passed through an account, and a transfer between two accounts that
  Cashcaval lacks.
- **One question can be about several accounts.** The queue of every account asks about all of those with open rows in one
  conversation. From a single account, a sheet first offers "This account" or "All accounts", with the number of rows to
  review of each. It doesn't open while no other account has any. Money that went from A through B to C, and that the user
  entered as one transfer from A to C, only makes sense with all three in view. A question about one account also sees the rows of the others that explain its own.
- The Ask AI sheet shows what goes out, the terms, the switch "Hide Names and Numbers" (on for every request,
  §11.2), the model and a "See prompt" link (EA-45). It lists both sides, the possible matches, and what the model can ask
  for; while the model works, the sheet says how many more rows it got. The switch says that hidden data may degrade
  results.
- A question that fails on the way shows why, and no suggestions; those of an earlier question stay. It goes on where it
  stopped when the user sends it again. When the text model had handed in a report by then, that counts as the answer.
- **A transfer is a suggestion for both its accounts**, whichever of them the question was about. It counts for each of
  them, and once for all of them. The page of each account shows the row of that account first, and the page of every
  account has the card once, under the account that it is stored with. When nobody has asked about the other account, its
  page and its queue still show the transfer, and the queue goes on offering Ask AI. Clear Suggestions on either page
  removes it.
- **The suggestions have a page of their own**, apart from the review queue, and stay on the device until the user presses
  "Clear Suggestions", asks again, or unlinks the account: an answer is slow and can cost money. A card with their number,
  the model and the day leads there from the page of the account and from above the tabs of the review queue. The queue of
  every account leads to one page for all of them, with a heading for each account.
- When suggestions from an earlier request are still there, that sheet offers to open them as well. The page has an
  "Ask AI again" button, with the same choice. After a question about all accounts, it shows them all.
- The page opens with the counts it works from: "7 bank rows · 7 transactions · 10 possible matches". They
  count the rows that weren't linked when the user asked. When the model found nothing, the line ends with "no sure
  match".
- **Advice** has a card of its own: what the model says beyond its findings, in its own words and in the app's language,
  such as a deposit that the bank counts apart. The placeholders in it become the people's names again.
- The page has a card for each finding that the model is at least 50% sure of, marked "AI". The
  number is in small text at the top right ("Confidence 94%"), and below the rows is what fits between
  them, in the words of the review queue ("Same amount · 2 days apart", "Amount differs by 12.00 · same day",
  "Opposite sign · same day"). An item of a receipt names its receipt. The kinds are links ("same payment"),
  groups, payments entered in parts, duplicates in Cashcaval, transactions in the wrong account, refunds, cancelled
  payments, money that passed through, and transfers.
- Above the cards, when a balance difference is known, Cashcaval explains it itself: how much more or less the bank
  shows, then one line each, with a count and a sum, for transactions entered twice, transactions in another account,
  wrong amounts, refunds without a transaction, transfers, links that keep another amount, bank rows without a transaction and
  transactions without a bank row, and last what stays unexplained. It describes the moment of the request and doesn't
  follow later confirmations.
- The bank rows that no card covers share one card below: how many still have no sure match, with a button
  that opens the review queue, where they are linked or added.
- Each card needs its own confirmation. A confirmed card writes the same decision the queue's own action writes. Links
  and moves carry the note "Suggested by AI".

  | Card | Button | What it does |
  |---|---|---|
  | Same payment, one amount | Link | Links the two |
  | Same payment, two amounts or signs | Link and correct | Links the two, and the entry gets the bank's amount. A bank row that was linked to another entry lets go of it |
  | The same, linked already | Use bank amount | The entry gets the bank's amount |
  | One payment in parts | Link all | Links the bank rows to the entry |
  | One payment entered in parts | Combine and link | Combines the entries into one receipt and links it |
  | Money back for a purchase | Add as refund | Adds the bank row as a refund of the purchase or the item. For several items, the add page opens with a refund item for each |
  | Entered twice | Delete one…, or Delete Extra | Asks which entry, and confirms before deleting. When one of the two is linked already, the card says so, and Delete Extra deletes the other |
  | In the wrong account | Move and link | Moves the entry into this account and links it |
  | Cancelled payment | Link Both, or Ignore all for more than two rows | Links the payment and what cancelled it to each other ([cancelled-pairs.md](cancelled-pairs.md)), or ignores the rows |
  | Money that passed through | Ignore all | Ignores the bank rows |
  | Transfer between accounts | Create transfer | Creates the transfer and links both bank rows to it |

  Reject hides that suggestion for good.
- **⋮ on a card** has Go to Transaction and Go to Candidate, as in the review queue (above), until the user acts on the
  card. When the card has several bank rows or several entries, a sheet asks which one to go to, and marks an entry that
  is linked already. Several items of one receipt open the receipt. The candidate of a transfer is the other account's
  bank row. A card whose only entry is linked has Go to Linked Transaction instead. A card without entries has no
  candidate, and a duplicate without a bank row has only the candidate.
- When the user comes back from there or from the review queue, the cards are read again, with the current amounts
  and days. These go away: one whose rows were linked or deleted meanwhile, one of several rows whose amounts
  no longer agree, and one that was rejected or cleared elsewhere. The device forgets a card that no longer fits only
  when the page opens the next time, so an Undo of what the user did brings it back.
- Nothing is written before a confirmation, and a card is checked again against the current rows
  when it is confirmed: when a row was linked or deleted meanwhile, the card says so and goes away.
  A transaction of another account counts as linked when a bank row of any external account links it,
  and it no longer fits when it is in another currency. An entry that became an item of a receipt, and a purchase
  that no refund can name any more, don't fit either. Nor does a transfer with a row before a clean slate.
  Suggestions are never synced (§6.6).
- Cancel or Back while Gemini works drops the answer and returns to the Ask AI sheet (§7.8): the
  suggestions of the earlier request stay.
- Unlinking the external account removes its suggestions, its rejected fingerprints and what its last
  request asked about.

**Add** (EA-26): `AddTransactionPage` opens with the values and a banner above the form:
"From Shadow Account · Nov 3 · −23.40". The account is the linked one and cannot change. The date is
the event date, with the notification's time when known and 12:00 otherwise. The title is the
renamed merchant, the category comes from the rename rule or associated titles, and the note is
empty. Saving records the decision `created`. The rename prompt (rename plan §4.2) appears when the
user changes the title.

### 5.7 Balance check, offset and readings (EA-31, EA-32, EA-38 to EA-40)

Shown on the external account page and as a line on the account card:

Both pages open with the balance card, which §5.11 describes. Below it:

- **Timing**: nothing more. The card says in grey what is too new: "2 newer transactions", or "1 recent bank
  row not in Cashcaval".
- **Difference** (EA-31, EA-55): "Last match Nov 30", because the card shows the difference itself, and "Most likely:
  Monthly card fee −12.50 on Dec 1, bank row not in Cashcaval", with its own action (Add). Below: "All rows
  since Nov 30" and "Balance history". When no small set explains the difference: "No single change explains
  the 31.80 difference. 9 scanned rows and 3 Cashcaval transactions since Nov 5 are unmatched." with
  "Review them" and "Ask AI" (EA-46). As a last resort, "Clean slate…" corrects the account, which can be
  undone by removing the clean slate (§5.11). Correct Balance stays in the Cashcaval account's own menu.
- **A difference from before the first statement**: a card "Before Dec 1 • 535.04" with "Set a Clean Slate", which
  opens the sheet with the bank's balance at the end of the day before. What the card doesn't account for is
  explained below it, as above.
- **A difference from before the clean slate**: the same card, "Before Dec 14 • 2.00", "Changed in Cashcaval since", with
  "Correct It" (§5.11).
- **An old balance**: what the user entered since then doesn't count, because no balance could confirm it yet. The
  card names it, and the explanation and the amounts on the home page use the rest.
- **No balance** (EA-32): nothing more than "Record balance" and "Upload a statement", because the card says
  that there is no balance yet.
- **Statements**: each import shows Cashcaval's balance on the statement's last day next to the closing
  balance, leaving out the payments that wait for the next statement (§7.5.3).

An API account compares with the balance its service reports (Splitwise's net balance, a broker's
free cash). Cashcaval never adjusts a balance on its own. §7.5 has the algorithm.

**What the bank's app shows (EA-38).** Some apps show a value that is not the account's balance. A
credit card app often shows the available credit: the limit plus the balance. The balance that
counts toward net worth is negative (−1,284.60 owed), while the app shows 3,715.40 available on a
5,000.00 limit. Per external account, "Balance in the bank app" offers:

- **The balance**: shown value = balance. The default for bank accounts and other kinds.
- **Available credit**: shown value = balance + credit limit. The default for cards.
- **Balance plus another amount**: for an app that shows some other fixed amount more, or less with a minus. An
  app that shows 12,000.00 for a balance of 14,000.00 has the amount −2,000.00.

The limit (or other amount) has a history with dates, because limits change: "From Mar 1, 2026:
5,000.00 · From Jun 1, 2025: 3,000.00 · + The limit changed". Each shown value is converted with the
amount in force on its own date, so old readings stay right after a change. The first one applies "From the beginning", unless the user picks a day, and a later one starts today. The button at
the end of the day's row takes the oldest amount back to the beginning. A day has one amount: a new one for the same day
replaces it, and the sheet says so. Each row has a delete button that asks first.

Before saving, the sheet shows what the amount does: Cashcaval's balance now, what the app should show for it, and
the last value that was read in the app from that day on, converted and compared like in Record Balance.

"Use it for" says which values are shown values: balances the user records, app scans, notifications and the bank
connection's balances (on by default), and statements (off: statements print what is owed). The bank connection's box covers the
available balance. Many banks report none, and give what their app shows as the expected or the booked balance. The
box then covers those too, so a value stands for the same balance whether the user types it or the bank reports it.
With available credit, it covers them only where they are above zero: 13,000.00 is the credit left on a limit of
25,000.00, and −12,000.00 is what the card owes. A bank can also report the same value as both the available and the
expected balance, and the box then covers both. A user whose bank reports the balance itself turns the box off.
"Includes pending payments" (on by
default) says the shown value already subtracts card payments that aren't booked yet, so the check
counts pending rows as it does for PSD2's expected balance. Even so, a hold that no source reported
can make the shown value differ for a few days; the check then reports timing when recent unbooked
payments explain it.

**Recording a balance (EA-39).** "Record balance" on the external account page or the balance check
opens a sheet with the form of [balance-checks.md](balance-checks.md) (BC-04), which Clean Slate has too. The user opens
the bank's app and types the value it shows; the field's label follows
the account's setting ("Available credit in the app"). The day and the time default to now and can be set back.
Before saving, the sheet shows the conversion and the comparison: "3,715.40 − limit 5,000.00
= −1,284.60 · ● Card at 09:30 −1,272.10 · Difference 12.50", with the most likely cause. "Save reading"
stores it. "Correct ● Card by −12.50" goes on as a clean slate instead. A value that is further from Cashcaval than the
offset itself, or that has the wrong sign for the setting, asks "Did the app show available credit?" before saving.

**Balance history (EA-40).** The readings the user recorded and the balances sources reported
(booked balances, statement closings, app scan headers, notifications, API balances), newest first, each with
Cashcaval's balance at that time and ✓ or the difference. It holds the balances that have a line in the list
of external transactions (§5.11): every reading, every clean slate, and at most one a day from the sources. A
tap opens the sheet of the balance's line (EA-50), where one of the user's readings, or another balance that they typed, can be changed or deleted
(with a confirmation), or the sheet of the clean slate. Balances from sources are read-only. Readings sync like other Cashcaval data. While a reading is the starting point, an outlined
card at the top shows "As of" its time, the change since that balance, and the balance expected now.

**Readings as the starting point.** The newest reading anchors later checks until a newer balance
arrives: the expected balance now is the reading plus every external transaction seen after it, from
any source, pending ones included. A reading that agreed with Cashcaval is also an agreement point, so
the explanation search starts after it (§7.5). Deleting or editing a reading recomputes every check
that used it.

### 5.8 Unlinking (EA-36, EA-37)

- **Remove Shadow Account**, on the external account's page, unlinks and removes it. The sheet has the title "Remove Shadow
  Account?" with the account's name under it, so it doesn't read like the end of the Cashcaval account. It states the counts:
  "Removes the external account, its 3 sources, 412 external transactions and their links, 4 balance
  readings and the credit limit, and the saved statement password on this phone. Your Cashcaval
  transactions stay, including the 58 created from it. The statement files stay. Its 3
  rename rules stay and apply to all accounts: ZIPRIDE* → ZipRide, FRESHMART* → FreshMart, CAFE LUNA*
  → Café Luna. Ends bank access at Enable Banking." The
  fetching device revokes the session (`DELETE /sessions/{id}`) at once, or when it next syncs if
  the unlink happened elsewhere. The Keystore key stays while another PSD2 source uses the same
  application; with the last one gone, Cashcaval deletes it and reminds the user to delete the
  application in the Control Panel.
- **Remove one source**: "Removes 51 notification rows. 47 of these transactions were also seen by
  other sources and stay. 4 were seen only by notifications; they go, with their links." Then the
  account re-merges.
- **Pause a source**: keeps the data and stops fetching or listening.

Unlinking never deletes a Cashcaval transaction. It writes delete logs only for the external account or
the source; the rows below them go with the parent (§6.5).

### 5.9 Errors

| Error | Where it shows | Message | Action |
|---|---|---|---|
| `EXPIRED_SESSION`, or past `valid_until` | Source, account card, notification on the fetching device | "Northbank access ended. Reconnect to keep updating." | Reconnect |
| `ASPSP_RATE_LIMIT_EXCEEDED` (HTTP 429) | Source detail (EA-34) | "Northbank allows 4 automatic updates a day. Next update after 20:40." | None. Cashcaval waits 6 hours (§8.2) |
| `WRONG_TRANSACTIONS_PERIOD` | Source detail | "Northbank keeps 120 days of history. Upload statements for older rows." | Cashcaval narrows `date_from` and retries |
| `ASPSP_ERROR` | Source detail | "Northbank didn't answer. Cashcaval will try again later." | Retry once without `date_to`, then back off |
| HTTP 403 "Application is not active" | Setup test | "Link your accounts in the Enable Banking Control Panel first." | Back to setup step 4 |
| Login returned no accounts | Accounts (EA-14) | "Northbank returned no accounts. Link them to your application in the Control Panel, then log in again." | Log In Again |
| `NO_ACCOUNTS_ADDED` | Consent flow | "Link your accounts in the Enable Banking Control Panel first." | Back to the sheet of EA-13 |
| Certificate rejected | The test | "Enable Banking didn't accept the key. Add the certificate to the application again, or forget the application below and start over." | Copy Certificate, Forget the Application |
| Login returned `server_error` or `access_denied` | Consent flow | "The bank login didn't finish." | Try again (new link) |
| IP echo unreachable | Silent; source detail | "Couldn't read this phone's address. The update counted as automatic." | None (§8.2) |
| No network | Silent | — | Retry with backoff |
| Notification template finds no amount | Source (EA-35) | "3 notifications couldn't be read." | Edit template |
| Notification access revoked | External account page | "Notification access is off." | Open settings, asking first (§5.4) |
| Statement totals don't add up | Preview (EA-09) | "22.20 is missing." | Review rows, Import anyway, Cancel; for a stored Gemini template also Ask AI for a new format, Send to the developers |
| Statement format unknown | Upload | "This format isn't supported yet." | Column mapping for CSV and XLSX; Gemini for PDF |
| Password-protected XLSX | Upload | "Cashcaval can't open password-protected Excel files. Save a copy without the password, or export CSV." | Pick another file |
| Old binary `.xls` file | Upload | "Cashcaval reads .xlsx files. Save this one as .xlsx or CSV first." | Pick another file |
| Wrong PDF password | Password prompt | "Wrong password." | Retry |
| Saved password doesn't open a statement | Password prompt | "The saved password didn't open this statement." | Type the new one; "Remember" replaces the saved one |
| Statement file without a storage | Preview, after an import | "No storage to keep the file in" | Connect Storage. The import stays |
| Statement file not kept, such as on a full device | Preview, after an import | "The file wasn't kept" | Try again. The import stays |
| A reading far from Cashcaval, or with the wrong sign | Record balance sheet | "Did the app show available credit?" | Change "Shown as", or save anyway |
| Scan rows don't parse (over 20 %) | Scan preview | "Most rows couldn't be read." | Ask AI for a template, Cancel |
| A template that fails its self-check after one repair | Scan preview | "Gemini's template doesn't read the samples the way Gemini does. Cashcaval won't use it." | Correct it in the editor, try again later, Cancel |
| Rows hidden from accessibility services | Scan source | "Meridian Pay hides its rows from Cashcaval." | None; use statements or notifications |
| Accessibility service turned off | Scan source | "Scanning is off in Android's settings." | Turn on |
| API key rejected (HTTP 401) | Source | "The Splitwise key no longer works." | Paste a new key |
| Gemini's limit per day (HTTP 429 that names a day) | Where Gemini was asked | "Gemini's limit per day is used up. Try again after 10:00, or pick another model." | Pick Another Model, or Send again later |
| Gemini HTTP 402, 429 or invalid key | Where Gemini was asked | "Gemini refused: this project has prepaid billing and no credit left" (402), "too many requests" (429), "key not valid" | On the Ask AI sheet: Send again, or Open AI Settings |
| Gemini's limit per minute (HTTP 429 that names a minute) | Where Gemini was asked | "Gemini's limit per minute is used up. Wait a minute, then send again." | Send again |
| Gemini's answer can't be read | Where Gemini was asked | "Gemini's answer couldn't be read, so Cashcaval didn't use it." | Send again; for a reconciliation also Send to the developers |
| Secrets missing on this device (restored backup) | Source | "Set up on this device to keep updating." | Set up |

### 5.10 Platforms

| | Android | iOS | Web |
|---|---|---|---|
| Statements (CSV, XLSX, PDF) | Yes | Yes | Yes (pdfrx has a web build; the XLSX reader is pure Dart) |
| Enable Banking | Yes, fetching device | View only (Keychain signing is possible later) | View only (Enable Banking's API sends no CORS headers) |
| Notifications | Yes | No (no notification access on iOS) | No |
| Saved statement passwords | Yes, per device | Yes, per device | Never: asked at every upload |
| Statement files in the storage | Yes | Yes | Yes |
| App scan | Yes | No | No |
| Other APIs (EA11) | Yes | Yes | Depends on each service's CORS, checked with its terms |
| View, review, balance check, readings, offset | Yes | Yes | Yes |
| Gemini templates and suggestions | Yes | Yes | Yes |

### 5.11 Keeping the external account accurate (EA-48 to EA-57, EA-59 to EA-67 and EA-71 to EA-73)

The review queue compares an external account with Cashcaval's account. It says nothing about whether
the external account itself is right: a source can miss a payment, or add one that never happened. This
section adds the means to see that and to put it right:

- balance readings show in the list of external transactions, each checked against the rows before it;
- a **clean slate** starts the checks and the review again from a balance the user trusts;
- external transactions can be deleted, merged and inserted by hand;
- one balance card shows the three numbers that should agree.

#### The balance card (EA-59, EA-48, EA-55)

The external account page and the Balance check page open with the same card. It has the same rows in
every state:

| Row | Icon | Label | Value |
|---|---|---|---|
| Account | A circle in the Cashcaval account's color | The Cashcaval account's name, no date | What the account holds in Cashcaval now |
| Expected balance | The bank icon of the external accounts setting | "Expected balance" and the date of the last balance, with the time when it has one | The last balance, plus the external transactions seen since |
| | | "in bank app", faded, only when an offset is configured (§5.7) | What the bank's app should show for that balance |
| Transactions ± | The scale icon | "Transactions ±" | The clean slate's balance plus the external transactions since |
| Result | ✓, or none | "Balance matches", "Difference" or "Transactions difference" | The difference between Account and Expected balance, without what the user entered since the last balance. When Account matches and Transactions ± doesn't, how far Transactions ± is off |

- **One icon per row.** Expected balance and the faded lines under it are one row, with the bank icon centered
  over all its lines. The middle of the capitals is level with the middle of the icon.
- **Amounts.** Account and Transactions ± are amber when they differ from Expected balance, with "≠" in
  front of the amount. The label column and the amount column keep their places in every state.
- **What an amber amount means.** From a clean slate on, Transactions ± is amber only when a balance between
  it and the last one doesn't match its transactions. New payments can't cause it, because they count in both
  numbers (§7.9.4). Account is amber when Cashcaval's transactions since the clean slate differ from the
  bank's.
- **Date.** Amber with a clock icon when the balance is more than a day old. A tap on it opens Record
  balance.
- **Transactions since the balance.** Expected balance then differs from the value the user typed. A
  faded line under it says why: "−1,284.60 + 2 transactions".
- **Outline.** Green when both sums match, amber when either doesn't, grey while the difference is only
  waiting or there is no balance yet.
- **Waiting.** When the whole difference comes from rows too new to be on both sides (§7.9.4), the
  result row stays "Difference" in grey, and a line gives the reason: "1 newer transaction".
- **Newer transactions.** What the user entered since the last balance can't be wrong yet, so Difference leaves it out,
  and a faded line says "without 8 newer transactions". The list of external accounts shows the same amount.
- **No balance yet.** Expected balance shows "–", the result row reads "No balance yet", and Record balance is
  the main button.
- **No clean slate**, after the user deleted every one. Transactions ± adds up every external transaction from
  0, and a faded line says "from 0, no clean slate". It lacks what the account held before the first
  transaction, so it isn't compared with Expected balance.

Under the card, both pages show what the card leaves out: "Last match Nov 30", and "1 balance doesn't match",
which opens the list at that line. The account
page then has Record balance and Balance check, and the Balance check page goes on with "Most likely" as
today (§5.7). An info button in the app bar of the Balance check page explains the three numbers in one
sentence each.

**On the home page**, the card of the account (EA-58) keeps its layout. Its balance is Expected balance. It says
"✓ Balance matches" only when both sums match, and "⚠ Balance differs by 12.50" when Account is off. When only
Transactions ± is off it says "⚠ 1 balance doesn't match". The count of rows to review takes the place of both, so a
warning sign stands beside the balance exactly while the balance card's outline is amber. While the result is only
waiting it shows the day of the last balance, as it does for timing today, without the sign. The count of rows to
review leaves out what is before the clean slate.

The card's amber is a color of its own (`#E0B44C` on dark, `#8A6200` on light), because `warningOrange`
is close to the red of expenses. Color never stands alone: "≠", the clock, ✓ and the words say the same.

#### Balance lines (EA-49, EA-50)

The list of external transactions shows each balance as a line across the full width, at its time among
the rows of its day. It has a colored bar at the start, a tinted background, and an icon. The first line of
text says "Balance", who reported it and the time, with the balance in the amount column. The second one has
the status:

| Line | Look | Second line of text |
|---|---|---|
| Matches | Green, ✓ | "Matches • 3 transactions • since Nov 30" |
| Doesn't match | Red, ✕ | "−9.50 • 2 transactions • since Dec 13" |
| An amount isn't known (§7.9.1) | Grey, – | "Not checked • 1 without an amount in RON" |
| The clean slate that applies | Blue, flag | "Correction −12.50", "No correction", "As in Cashcaval" for one taken from Cashcaval's balance, or "Worked back • from Nov 30" for a start without a balance |
| The clean slate that applies, once the account no longer agrees with it | Amber, flag | "Differs by 2.00" |
| An older clean slate | Faint, flag | "Not in use • correction +40.00" |
| Any other balance before the clean slate | Faint, no icon | "Before the clean slate" |

- **Every line has the same height**, whoever reported the balance and whatever its status. The status has the
  full width under the balance and stays on one line. It shrinks when large text leaves too little room, so
  nothing is cut off.
- **The amount on a red line** is what the transactions add up to minus what the balance moved. A payment of
  9.50 that is there twice gives "−9.50", and one that is missing gives "+9.50". The amounts of the red lines
  add up to what separates Transactions ± from Expected balance.
- **"since"** names the day of the line before, or its time when that is the same day.
- **Where no source lists all of the bank's transactions**, Cashcaval's own transactions check a line: an incomplete
  source can confirm a balance and can't contradict one ([balance-checks.md](balance-checks.md) §2). The count and "since"
  are then about those. What this section says about red lines and Transactions ± is about lines that the bank's
  transactions decided.
- **The first balance** of an account has none before it. Where a source lists everything, its line starts at the last match,
  as if there were a balance on that day ([balance-checks.md](balance-checks.md) §5.7). Elsewhere, Cashcaval's transactions
  check it from the first one on.
- **Each line is checked against the line right before it**, not against the last green one. One mistake
  therefore makes one red line, and the lines after it are green again.

**Which balances get a line:**

- every balance the user typed, and every clean slate;
- of the balances that sources reported (bank, statement, app scan, notification, API), at most one per day: the one
  the balance check would pick (§7.5.2);
- a reported balance that matches and has no transaction since the line before it gets none, unless it
  is the newest.

**Balance history** (EA-40) lists the same balances as the lines, clean slates included, and leaves out the
same ones. It goes on comparing each with Cashcaval's account. One that Cashcaval's transactions check has the result of its
line, so the two never disagree.

Lines show without a filter and under the **Balances** filter, and are left out while another filter or a search
hides rows, since the rows on screen would not add up to them. With Balances and a source chosen, both show.

**A tap on a line** opens its sheet: the clean slate's own (EA-51), or that of the
balance (EA-50), with the calculation: the balance before, the transactions since, what they add up to, the
balance that was read, and the difference. A red line then offers, in this order:

1. **Most likely**, when one change explains the whole gap:
   - a row of exactly that amount is extra ("Café Luna −9.50 • twice on Dec 14"), with Delete. Rows
     that only notifications, scans or the user reported come first, then the ones with a twin on the
     same day;
   - the next line is off by the same amount the other way, so this balance is probably mistyped, with
     Change;
   - an offset applies and the gap is a multiple of 100, so the limit may have changed, which opens
     EA-38;
   - the line before is a clean slate taken from Cashcaval's balance (below), so Cashcaval may have been off on
     that day already: "Cashcaval was off by −50.00 on Dec 12", with Correct it, which moves the clean slate's
     balance by that amount and so corrects the account.
2. **Insert a missing transaction**, with the amount and a date in between filled in (EA-52): the last whole
   day between the two balances, or the middle of the time between them when there is none.
3. **Change this balance**, for one the user typed (EA-39). One that was a clean slate for an earlier day
   (§7.9.5) stays the bank's balance for the end of a day: the sheet is titled "Change This Balance", names the
   field "Booked balance", asks for a day without a time, and converts nothing.
4. **Clean slate from here** (EA-51).
5. **Delete reading**, or "Delete This Balance" for the end of a day, for one the user typed. It asks first.

When Cashcaval counted a row on the other side of the line because its time isn't known (§7.9.2), the
sheet says so: "FreshMart −15.00 • no time from the bank, counted after".

#### Days that match (EA-73)

In the list of external transactions, the date line of a day has a blue flag at its end when the bank and Cashcaval have the
same balance at the end of that day (§7.9.10). The flag has the look of a clean slate's, because such a day is a good place
for one: it needs no correction.

- **Which days:** those after the clean slate that applies, or all of them without one. Today has none, because it isn't
  over. The days of the clean slate and before it have none, and neither has the page of what lies before a clean slate
  (EA-64).
- **Without any balance** there is nothing to compare Cashcaval with, so no day has a flag. A clean slate counts as a
  balance.
- **A flag isn't a green line.** A line is about the transactions since the line before it, and a flag about the balance.
  After a payment that Cashcaval lacks, the lines can be green while no day has a flag. A day with a red line can have a
  flag, when Cashcaval has a payment that the bank's sources missed.
- **The flags show and hide with the balance lines**, under filters and in a search.

**A tap anywhere on such a date line** opens a sheet titled "Balance Matches Cashcaval", with the day, the account and its
balance at the end of that day. Its button, Clean Slate from Here, opens the clean slate sheet for the end of that day, with
"As in Cashcaval" on. Nothing is set until the user saves there.

#### Clean slate (EA-51, EA-54, EA-56, EA-57 and EA-60 to EA-63)

A clean slate is a balance the user vouches for. Cashcaval brings its account to that balance, leaves alone
whatever didn't match before it, and starts the checks and the review queue again from there.

It is also a way out for a user who has fallen far behind: with a clean slate at today's balance, they keep
count from now on without the backlog, and delete it when they are ready for the backlog.

**Setting one** is possible at any time, on any external account:

- "+" on the list of external transactions;
- the flag on a day that matches (EA-73);
- "Clean slate from here" on a line, and on a row of Balance history, where ✓ marks the days on which Cashcaval
  agreed with the bank;
- the Clean slate row in the account's settings;
- "Clean slate…" on the Balance check page;
- "Set a clean slate" under the balance card, while the account has only a start without a balance.

**The introduction** (EA-62) opens before the sheet until the user has gone on from it once. A drawn list shows a
clean slate with faint rows before it, and four points say what it does: it starts again from a balance the
user trusts, the account gets that balance, older transactions leave the review, and deleting it goes back. The
info button of the sheet opens it at any time.

**A long queue suggests one** (EA-63): with 30 rows or more to review, the oldest at least 30 days old, a card
above them says "48 to review • since Sep 2" and offers Set a clean slate. Hide is for good, for each external
account. In the combined queue the card names the account, and shows for the longest queue only. This is the
only place where Cashcaval brings a clean slate up by itself.

All of the entry points open the same sheet, with the form of Record Balance ([balance-checks.md](balance-checks.md),
BC-05). For now, the default, it asks for the value the bank's app shows (EA-51). For
an earlier day, and from the flag of a day, it starts with Cashcaval's balance of then, and the chip "As in Cashcaval" is on. Typing another amount
turns it off (BC-06). From a line, it takes over the line's balance. Before saving it says what follows:

- "● Card at 9:30 −1,272.10", "Balance Correction −12.50" and "● Card −1,284.60", or "No correction". For an earlier day
  also "● Card now −1,272.10 → −1,284.60", when the balance of today changes with it;
- "Left alone • 2 to review • 1 balance doesn't match";
- "Back in the review • 3 to review", when a start without a balance goes that was dated later;
- "Checked from here • 3 balances • 4 transactions • 1 balance doesn't match", in orange while a balance after it
  wouldn't match;
- "Clean slate of Dec 14 stays in use", for one dated before the newest.

For a clean slate that is there, the sheet shows what is stored, and Save without a change changes nothing. One in
Cashcaval's balance that was corrected since shows its own balance, with the chip off. Turning "As in Cashcaval" on takes
the correction away. The sheet for "Ignore everything before this date" has the chip "No Balance".

**How the amount is stored.** A value for now is a reading (§5.7), so the offset of its day applies. An amount for
the end of an earlier day comes from the bank, such as from a statement, and is stored as a booked closing
balance, which no offset applies to. Cashcaval's own balance has a type of its own (§6.8). One for today is always
taken at the current minute, so that a payment later in the day comes after it.

**What it does:**

- Transactions ± starts at its balance, and the next line is checked against it.
- Nothing dated before it shows in the review queue, in any segment, or as the cause of a difference. In the
  list those rows are faint. They keep the links they have, and the sure ones still get one, which never moves a
  balance (§7.9.5). A question that still waits about one of them (EA-47) goes away, with its notification.
- It counts as a balance reading, so Expected balance starts from it when it is the newest.
- It corrects the Cashcaval account, so right after it all three numbers of the card are equal.

**The balance correction** (EA-57) is a transaction of the Cashcaval account in the Balance Correction
category, named "Clean slate", at the clean slate's time. Like every balance correction it is neither income
nor an expense. When the account agrees already, there is none.

- **The two lead to each other.** A tap on the correction opens the clean slate's sheet, not the transaction
  editor. A tap on the box in the sheet that names the correction opens the list of transactions at it. Changing the
  clean slate changes the correction. Removing the clean slate asks first, and takes the correction with it.
- **Only the user makes one**: by setting, changing or removing a clean slate, or with Correct It. Each of them shows the
  amount first. Editing a transaction never makes one.
- **The user can take it back**, with Remove Correction in the sheet or by deleting the transaction. The clean slate stays,
  and shows how far the account is from it. One in Cashcaval's balance goes with the account again.
- **It stays right.** When a transaction dated before the clean slate is added, changed or deleted, a correction that is
  there takes up the change in either direction, and the account's balance today stays as it is. So a user can work off
  the backlog in small steps with the clean slate still in place. Once nothing is left to correct, the correction goes,
  and doesn't come back by itself.

**When an edit moves the account away from the clean slate**, and there is no correction:

- **"As in Cashcaval" goes with the account.** It says that Cashcaval was right then, and now Cashcaval has another
  balance for that day. When the bank's next balance doesn't fit it any more, that line turns red. When the user fixes a
  mistake of that time, the line turns green.
- **One with the bank's balance stays.** Its line says "Differs by 2.00", and the balance card "Difference 2.00". The
  sheet of the clean slate and the Balance check page, on a card "Before Dec 14 • 2.00", offer Correct It.
- **Only while the balance now is wrong.** A clean slate can be off while the account is right today, such as when a fee
  of today has the day of its old purchase and the bank's row isn't linked to it yet. A correction would then do harm, so
  nothing is reported.

**A fee or a refund of an old purchase** counts on the day its money moved, and the link to the purchase changes nothing
about that. The day comes from the bank's row once one is linked, and from the transaction until then. A purchase that the
user lowered by its refund, and linked to both rows of the bank, counts on both days.

**Several.** An account can have any number of clean slates. Only the newest by date has an effect. An older
one stays in the list, faint, with its correction, and is what Cashcaval falls back to: when the newer one is
removed, the older one applies again. Setting or removing one also corrects the newer ones that the account agreed with,
so that it still agrees with them.

**Removing one** (EA-54) asks first and says what comes back:

- "Correction of −12.50 goes too";
- "Card −1,284.60 → −1,272.10";
- "Clean slate of Nov 30 applies again";
- "Back in the review • 2 to review • 1 balance doesn't match".

Only the clean slate goes. Its balance stays in the list as an ordinary one: the balance that it was made from shows
again, and an amount that the user typed becomes a reading of theirs, which they can delete. A clean slate without a
balance of the bank's has nothing to leave: one that took Cashcaval's own balance, or one that starts a day without a
balance. Its button says Delete.

What returns waits in the queue: nothing is added to Cashcaval on its own, whatever the account's setting for
new transactions. Without any clean slate, Transactions ± starts at 0 and every row can be reviewed.

**A new account has none.** The link sheet doesn't ask for one, because only the user can vouch for a balance, and a
start that the app picks would hide older rows without a word. Everything that the sources bring is checked. What is
already in Cashcaval is linked on its own, or suggested when Cashcaval isn't sure (§7.4.3), and the rest waits in the
review. When that queue is long, the card above it offers a clean slate (EA-63). Setting one later gives the same result
as setting it first: every line and every sum is worked out again from it. For an earlier day, the sheet offers
Cashcaval's own balance of that day, and so no correction, or another amount that the bank gave for it, such as on a
statement.

**Which day to pick**, for a user who brings a year of data from Cashew:

1. Import the data first, because an import replaces the database, external accounts included.
2. Set the clean slate on the last day that is surely right, with "as in Cashcaval". When a statement ends earlier and nothing newer is sure, its last day and its closing balance are
   the better start, because the bank confirms them.
3. Fill the time since that day with a source that reaches back to it: the bank connection, a statement, or an
   app scan. Notifications only bring what comes after they are turned on.
4. The first balance after that day, such as the one an app scan reads, gets the first line (EA-60). Green says
   that the day was right and that nothing is missing since. Red says by how much one of the two is off.
5. The review queue then holds what the bank has and Cashcaval doesn't.

**How far a scan must go.** While the days since the clean slate aren't covered, "Start scan" (EA-19) says
"Clean slate • scroll back past Dec 12", and the preview says when the scan ended too early: "Missing since
the clean slate: Dec 13 – Dec 15". The scan has to show an older day as well, because it reads its oldest day
only in part. The hint goes once a statement, the bank connection or a scan reaches back that far.
When the app shows no balance next to the list, the preview offers Record balance.

**A start without a balance** comes from "Ignore everything before this date". An account that was linked with Cashcaval
7.2.0 or older can have one 30 days before that, and one from before clean slates has it on the
day that its matching started. The Clean slate row in the settings opens it, to give it a balance or to delete it. Cashcaval works its balance back from the first balance after it (§7.9.5), the line reads
"Worked back • from Nov 30", and there is no correction. It starts with its day. The start's balance comes from the first line after it, so it can't check that line, which
goes by Cashcaval's balance instead ([balance-checks.md](balance-checks.md) §5.7). The account page offers "Set a clean slate"
until the user sets one.

It never stands in the way of a real one: setting a clean slate with a balance removes every start without a
balance that is dated after it. One that is dated before it stays as the older one to fall back to.

"Ignore everything before this date" on a row (§5.6) opens the clean slate sheet for that day, where the
balance may stay empty.

#### Reviewing what lies before a clean slate (EA-64 to EA-67)

The mismatches before a clean slate don't have to stay, and working on them doesn't need the clean slate to go. The
review queue opens for one stretch at a time: what lies between a clean slate and the one before it.

**Where it starts** (EA-64). While something in the stretch before the newest clean slate is open, the account
page has a row under the balance card: "Before Dec 14", with "2 to review • 1 balance doesn't match •
correction −12.50". The sheet of every clean slate has the same row, and so does the sheet that its correction
opens, for an older pair of clean slates. The row counts in no badge, on the home page or in the queue, because
a clean slate is there to take the backlog off the user's mind.

**Ignoring it.** The row has the button that ignores an external transaction, a crossed-out eye. It says that the user
will never review what lies before this clean slate. The row then goes from the account page, nothing works the
stretch out ahead of time any more, and nothing in it is linked automatically. The sheet of the clean slate keeps the
row, which says "Ignored", still opens the review, and has the open eye that takes the mark back. The mark is a note
on the clean slate's balance (`ignoresBeforeNote`), so it syncs, also through devices with an older version. It goes
when the clean slate is removed.

**The page** (EA-65) is the review queue, titled "Nov 30 – Dec 14", or "Before Dec 14" when there is no older
clean slate. Above the segments it has:

- **the balance card as of the clean slate.** The clean slate takes the place of Expected balance, and
  "Correction" the place of "Difference". Account leaves the correction out, so it shows what Cashcaval's
  transactions come to by themselves. A tap opens the external transactions at the clean slate, with the stretch below
  it. The Balance check page is about the account as it is now;
- "Adding transactions here doesn't change today's balance.", while the clean slate has a correction. Without one,
  "Difference" stands in place of "Correction" when the account isn't at the clean slate's balance;
- "1 balance doesn't match", which opens the list of the stretch. The clean slate's own line is checked there
  like any other balance.

When the stretch has no bank transactions, its balances stand in place of the four lists
([balance-checks.md](balance-checks.md), BC-14).

**What happens there:**

- **The correction is the progress.** It is the part of the clean slate's balance that no transaction explains. A
  transaction added on a day before the clean slate changes the correction by the same amount, so the balance
  today stays (§7.9.5).
- **Only sure pairs are linked on their own**, as in the rest of the account: the same amount, a day that fits and
  the same name (§7.4.3), when "Link automatically" is on and the link moves no balance (§7.9.5). So a statement that is
  imported after its clean slate leaves only what the user has to decide. Every other match is a proposal, and
  nothing is added to Cashcaval on its own, whatever the account's settings.
- **Matched lists every automatic link of the stretch**, because an old one can be the mistake. Unlinking one works as
  anywhere else, and the pair stays apart.
- **A match with a later entry** is proposed too, when Cashcaval has the payment on a day after the clean slate.
  Linking it does change today's balance: the clean slate held the payment already, and Cashcaval counted it a
  second time.

**When nothing is left to review** and something is still open, the page offers Insert a missing transaction, which
starts on a day of the stretch, and Show in list. It can also stay like that: the correction is then the record of it.

**When everything is explained** (EA-67), the card says "Nothing left to correct" and the page offers Remove clean
slate. It asks first, like EA-54, under "Remove this clean slate?". Only the clean slate goes: "Its balance stays
in the list", and the checks go on using it (§7.9.5). "Clean slate of Nov 30 applies again" shows for the newest
one only. The page closes with its clean slate. The row for the stretch before the older clean slate follows, when something is open there.

**After a start without a balance**, which is how an account from before clean slates begins, the correction can
also hold what was wrong before the start. The card names that part: "−50.00 from before Nov 30". No transaction
of the stretch can explain it, so it is grey, and the stretch counts as explained when only this part is left.

#### Deleting external transactions (EA-53, EA-54)

Sources add rows that never happened: a declined payment, a notification that arrives twice, a misread
line. A bank can also list a payment that its balance already holds, such as each installment of a purchase that it took
from the available credit on the purchase day.

- **Where:** a long press on a row selects it, as in the review queue. A tap then selects more, and the bar
  over the page shows the count, the sum and Delete, and ⋮ with Link to Existing, Merge (EA-71) and Ignore (§5.6). Delete is also in the detail's menu (EA-23),
  in the row actions of the queue (EA-25), under ⋮ in its bar of selected rows, and on the sheet of a red line.
- **It asks first** (EA-53). The sheet names the row and says what changes: "Balance Dec 14 • matches
  afterwards", or "Balance Dec 14 • +84.00 afterwards", with the amount that the line will show.
- **The Cashcaval transaction.** Whenever a row is linked, the sheet has the checkbox "Delete from Cashcaval
  Too". It says whether the user entered the transaction or Cashcaval added it, and it is never ticked
  beforehand. Left unticked, the transaction stays without its link, and can match another row at once. When
  other external transactions link to it as well, the checkbox says how many. For what one account paid of a purchase it says
  what the price becomes, and for a friend's share that the amount becomes not itemized.
- **It stays away.** The sheet says "Counts in no balance, even if the bank reports it again". The row leaves the list, the
  balances, the review and the matching on every synced device. Another bank update, statement, app scan or notification
  with the same payment doesn't bring it back (§7.9.6). Another payment of the same amount, such as the next installment,
  shows as usual. A row that only the user inserted has no source that could report it again. It goes for good, and the
  sheet leaves the sentence out.
- **The way back.** The snackbar after the deletion has Undo, which also puts back the link and the Cashcaval transaction
  that went along. It is missing when that transaction was itemized, a transfer, part of a loan or paired with another
  one; the activity page restores it then. Later, the list of transactions has the chip **Deleted** once there is a deleted
  row. It shows only those, struck through. A selection of them has the action Restore, and so has the page of a deleted
  row (EA-23), which says "Deleted Dec 18. It counts in no balance." and has no menu. A restored row is open again, and
  can match.

How the three ways to dismiss a row differ:

| | Meaning | In the list | In the balances | Reported again |
|---|---|---|---|---|
| Ignore | It happened, but doesn't belong in Cashcaval | Stays, "– Ignored" | Counts | Stays ignored |
| Delete | It never happened, is there twice, or the balance already holds it | Only under the chip Deleted | Doesn't count | Stays deleted |
| Clean slate | Everything before it is left for later, or for good | Stays, faint | Part of the starting balance | |

The row actions (EA-25) say so in one line each: "Still counts in the balances" under Ignore, "Counts in no balance" under
Delete. The sheet of Ignore has the same line.

Up to version 7.1.1, the queue offered **Mark void** instead. A row that was marked void is a deleted row, and shows under
the same chip.

#### Merging by hand (EA-71)

Two sources can report one payment in ways that the automatic merge doesn't join (§7.2.3): the bank's app calls it
"Card Refund", and the bank connection lists it under a person. The payment then stands in the list twice and counts
twice.

- **Where:** Merge, under ⋮ in the bar over the list, once two or more rows are selected. "Merge with…" on the
  conflict "Not confirmed by the bank" (EA-27) opens the same sheet.
- **The sheet** lists the rows, and the user picks the one whose title and note stay. The one that the automatic merge
  would show is chosen first. When the picked row has no note, the note of another one shows.
- **Links.** One payment keeps one link. When the rows are linked to different Cashcaval transactions, or one of them is
  half of a cancelled payment, a second list asks which link stays. The sheet then says that the other transaction
  stays in Cashcaval without a bank row. Cashcaval doesn't delete it.
- **Other amounts** are allowed, because a payment can change: a fuel pump holds 200.00 and books 143.50. The sheet
  says which amount will count, by the order of §7.2.4. The queue then doesn't ask about it again.
- **Two rows of one source** are allowed too. A source takes them for two payments, and the sheet says so: "App scan:
  2 separate payments. They will count as one." It happens when a scan finds a pending payment again under another day,
  or when an app sends two notifications.
- **Not merged:** money that went out with money that came in, which can be a cancelled payment instead (§5.6), and
  rows that name two different foreign currencies. A snackbar says why. The list holds one account, so rows of two
  accounts can't be selected together.
- **The way back:** the snackbar has Undo, which puts back every row, link and decision. Later, Split sources in the
  detail's menu (EA-23) moves one source row out.

#### Inserting by hand (EA-52)

"+" on the list opens a menu: Insert transaction, Record balance and Clean slate.

- **The form:** expense or income, the amount in the account's currency, the name, the date and time
  (now by default, and never later than now), and a note. Only the amount is needed. Another day starts as "No
  time", which counts as a day whose time isn't known.
- **Already there?** When the list has transactions of the same amount within a day, the form names up to two
  of them before saving: "Already in the list", "Phone top-up • −25.00 • Dec 11 • Bank".
- **After saving**, the row shows the badge "By hand" and goes through matching like any other. When
  nothing matches, not even as a suggestion, a tap on the snackbar adds it to Cashcaval.
- **When a source reports it later**, the two become one row, which takes the source's name and keeps
  the badge (§7.9.7). A row that was in the list before the user typed theirs is a different payment and
  never joins it.
- **Changing it:** Edit opens the same form (EA-72). While no source has reported the payment, it changes what the
  user typed, and the "By hand" card in the detail (EA-23) has Edit too. The page then offers no rename rule, because
  the name isn't a merchant text.

"By hand" is not listed under Sources or in Add source, because it has nothing to set up. A new account can start with
it (EA-03).

#### Editing (EA-72)

App scans, notifications and statements can get a payment wrong: money that came in reads as an expense, a month
heading gives another day, or the name is a card terminal's. The user can correct each such transaction.

- **Where:** the pencil at the top of the detail (EA-23), and Edit in the sheet of an unmatched row (EA-25). A
  transaction that the bank connection or an API reported has neither: those sources are taken at their word.
- **The form** is the one for inserting. Expense or income sets the sign. A payment that names another currency has a
  second amount, in that currency, with the same sign. When its source gave no amount in the account's currency, that
  one can stay empty.
- **The source's values:** under each value that differs stands what the source says, "Source: −50.00 RON". "Use Source
  Values" fills them in again, and Save then ends the edit.
- **What stays:** only what differs is kept. It counts whatever the sources report later, on every device and also
  when a statement joins the payment, and nothing asks about it. A value that the user left alone still follows the
  sources.
- **When the bank connection or an API reports the payment later**, its amount and its day replace the edited ones. The
  name and the note that the user typed stay, and the detail's menu has Use Source Values to drop them.
- **How it shows:** the detail has the tag "Edited", and the cards under Seen by keep what each source said, marked
  "other amount" or "other date".
- **Already in the list:** the form names transactions of the same amount within a day, as for an inserted one. When
  the corrected payment is one that the list already has, the two become one (§7.2.6), and the detail goes on to show
  that one.
- **The linked transaction** in Cashcaval isn't changed, and the link stays. The review queue then says "Amounts
  differ" (EA-27), where Use Bank Amount gives the transaction the corrected amount, and income in place of an expense.
- **A wrong sign on many payments** is a matter of the source: the scan's template says how the app writes money that
  comes in (§5.4).

---

## 6. Data model

### 6.1 Principles

1. **Additive only.** New tables, no change to a Cashew column. No new `MethodAdded`
   value either: `external_match_decisions` (kind `created`) already records which Cashcaval
   entries came from an external transaction, so `method_added` keeps Cashew's values and
   Export to Cashew needs no mapping for it (§6.7).
2. **One writer role per row.** Cashcaval's sync merges whole rows, and the newer `date_time_modified`
   wins ([storage-format.md §5.3](../storage-format.md)). A row that both the engine and the user
   write can lose the user's choice when two devices change it between syncs. So machine code writes
   source rows, external transactions, engine matches, source states and reported balances, while
   user actions write accounts, source settings, decisions, templates, rename rules, balance readings
   and offsets. This is why the engine's matches and the user's decisions live in two tables.
3. **Deterministic machine writes.** The merge and the engine are pure functions of synced data. Any
   device may run them. Two devices with the same data write the same values, and new external
   transactions get primary keys derived from their first row (§7.2). Machine code writes a row only
   when a value changes, so devices do not keep re-uploading each other's output.
4. **No unique indexes on synced tables** apart from primary keys. A unique index can make an insert
   during a sync merge fail, which aborts the whole sync. The consolidation step (§7.2.3) folds
   duplicates that two devices create.
5. **No secrets in the database**: secrets stay in each device's secure storage (§6.6).

### 6.2 Tables

A new library, `lib/database/externalTables.dart`, holds the tables. `tables.dart` imports it and
lists them in `@DriftDatabase(tables: …)`. Queries go into a drift accessor, `ExternalAccountsDao`
(`lib/database/externalAccountsDao.dart`), so that `tables.dart` (8,000 lines) does not grow.

```dart
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:drift/drift.dart';

// Every enum below is stored by index. New values go at the end.

enum ExternalAccountKind { bankAccount, card, other }

// `manual` holds the rows that the user inserted (§6.8).
enum ExternalSourceKind { psd2, notification, statement, scan, api, manual }

// What the bank's app shows as the balance (§5.7).
enum ExternalShownBalanceMode { balance, availableCredit, balancePlusAmount }

// Which copy of a statement the import kept in the user's storage (§5.4).
enum ExternalKeptCopy { none, original, decrypted }

enum ExternalSourceStatus { active, paused, needsSetup, needsAttention, expired }

// A notification's row is stored as pending until a row of another source joins it (§7.2.4).
enum ExternalRowStatus { booked, pending, voided }

enum ExternalImportStatus { applied, removed }

enum ExternalTotalsCheck { notApplicable, passed, failed, acceptedByUser }

// What happens to a new notification row that matches no Cashcaval transaction.
enum ExternalNewRowAction { review, ask, addAtOnce }

enum ExternalMatchKind {
  none,
  autoLinked,
  suggested,
  groupSuggested,
  otherAccountSuggested,
  transferSuggested,
  markPaidSuggested,
  splitSuggested,
  refundSuggested,
}

enum ExternalDecisionKind { confirmed, created, ignored, rejected }

enum ExternalBalanceType {
  closingBooked, // CLBD
  interimAvailable, // ITAV
  expected, // XPCD
  statementClosing,
  appScreen, // the account header that a scan read
  apiBalance, // what an API source reports: Splitwise's net balance, a broker's free cash
  reading, // what the user read in the bank's app and typed in
  other, // a clean slate without a balance of its own (§7.9.5)
  cashcaval, // a clean slate that takes what the Cashcaval account held
  notification, // the balance after a payment, as a notification printed it (§7.1.4)
}

// statementTable: a column mapping for CSV and XLSX files. statementText: a PDF layout.
enum ExternalTemplateKind { notification, scan, statementTable, statementText }

enum ExternalTemplateOrigin { user, gemini, builtIn, cashewImport }

@DataClassName('ExternalAccount')
class ExternalAccounts extends Table {
  TextColumn get externalAccountPk => text().clientDefault(() => uuid.v4())();
  // The name of the Cashcaval account when this account was made, or a name that the user gave it in a version up to
  // 7.6.1. Screens show the name that the Cashcaval account has now (§4).
  TextColumn get storedName => text().named("name").withLength(max: NAME_LIMIT)();
  IntColumn get kind => intEnum<ExternalAccountKind>()();
  TextColumn get institution => text().withLength(max: NAME_LIMIT).nullable()();
  // The linked wallet's currency code, lower case as in wallets.currency.
  TextColumn get currency => text()();
  // The Cashcaval account this external account mirrors. The app allows one external account per wallet. When two devices
  // each add one before they sync, both stay, and accountOfWallet returns the one created first.
  TextColumn get walletFk => text().references(Wallets, #walletPk)();
  // PSD2 only: Enable Banking's identification_hash, stable across sessions.
  TextColumn get identificationHash => text().nullable()();
  // The account's IBAN, used to recognise transfers between the user's own accounts.
  TextColumn get iban => text().nullable()();
  // For display only, such as "•• 4821". Never a full card number.
  TextColumn get maskedNumber => text().nullable()();
  // Transactions dated earlier are listed but never queued or used by the balance check.
  DateTimeColumn get matchFrom => dateTime()();
  BoolColumn get autoLink => boolean().withDefault(const Constant(true))();
  // What happens to new notification rows. Linking an account stores "Add directly"; the column's
  // default is "Review later".
  IntColumn get newRowAction =>
      intEnum<ExternalNewRowAction>().withDefault(const Constant(0))();
  // What the bank's app shows. The amounts it adds are in external_balance_offsets.
  IntColumn get shownBalanceMode =>
      intEnum<ExternalShownBalanceMode>().withDefault(const Constant(0))();
  // Bit i is set when values of ExternalBalanceType.values[i] are shown values, so the offset
  // applies to them (§7.5.1).
  IntColumn get offsetAppliesTo => integer().withDefault(const Constant(0))();
  // Whether shown values already subtract payments that aren't booked yet.
  BoolColumn get shownIncludesPending =>
      boolean().withDefault(const Constant(true))();
  // The user's posting delay in days. Null: learned from the account's rows (§7.7).
  IntColumn get postingDelayDays => integer().nullable()();
  // Every how many days a balance is due to be checked (balance-checks.md §4).
  IntColumn get checkEveryDays => integer().nullable()();
  IntColumn get order => integer()();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalAccountPk};
}

@DataClassName('ExternalSource')
class ExternalSources extends Table {
  TextColumn get externalSourcePk => text().clientDefault(() => uuid.v4())();
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  IntColumn get kind => intEnum<ExternalSourceKind>()();
  TextColumn get label => text().withLength(max: NAME_LIMIT)();
  BoolColumn get paused => boolean().withDefault(const Constant(false))();
  // Settings without secrets, as JSON:
  // psd2 {"aspsp": "Northbank", "country": "RO"};
  // notification {"package": "…", "templatePk": "…", "number": "4821"}, the account's first link
  // (notification-templates.md §5);
  // scan {"package": "…", "templatePk": "…", "readDays": ["2026-12-01/2026-12-14", "2026-12-15T11:30:05.000Z"]}:
  // the days that its scans show in full, and the moment up to which the latest one that saw the top of the list
  // shows its own day (§7.2.3). A templatePk that names no template, such as "" after the user removed it, keeps the
  // source on the built-in rules;
  // statement {"templatePks": ["…"], "keepFiles": "original"};
  // api {"provider": "splitwise", "currency": "ron"} or {"provider": "trading212", "balance": "cash"}.
  TextColumn get config => text().withDefault(const Constant("{}"))();
  // The clientID of the device that holds this source's secrets or listener. Null for statements.
  TextColumn get deviceId => text().nullable()();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalSourcePk};
}

// The machine-written state of a source, one row per source. Only the fetching device writes it, so
// it never races with a user's edit of the source row.
@DataClassName('ExternalSourceState')
class ExternalSourceStates extends Table {
  TextColumn get externalSourceFk =>
      text().references(ExternalSources, #externalSourcePk)();
  IntColumn get status => intEnum<ExternalSourceStatus>()();
  // PSD2: when the consent ends. Not a secret; every device shows the renewal banner from it.
  DateTimeColumn get consentValidUntil => dateTime().nullable()();
  DateTimeColumn get lastAttempt => dateTime().nullable()();
  DateTimeColumn get lastSuccess => dateTime().nullable()();
  TextColumn get lastErrorCode => text().nullable()();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalSourceFk};
}

@DataClassName('ExternalImport')
class ExternalImports extends Table {
  TextColumn get externalImportPk => text().clientDefault(() => uuid.v4())();
  TextColumn get externalSourceFk =>
      text().references(ExternalSources, #externalSourcePk)();
  // The account too, so that unlinking it elsewhere removes the import with the account (§6.5).
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  // First and last covered day, inclusive, as local dates at midnight.
  DateTimeColumn get periodStart => dateTime()();
  DateTimeColumn get periodEnd => dateTime()();
  // Whether every transaction of the period is present: statements, PSD2, and APIs that return
  // the full ledger.
  BoolColumn get complete => boolean()();
  IntColumn get status => intEnum<ExternalImportStatus>()();
  RealColumn get openingBalance => real().nullable()();
  RealColumn get closingBalance => real().nullable()();
  RealColumn get totalDebits => real().nullable()();
  RealColumn get totalCredits => real().nullable()();
  IntColumn get totalsCheck => intEnum<ExternalTotalsCheck>()();
  TextColumn get fileName => text().nullable()();
  TextColumn get fileSha256 => text().nullable()();
  // The parser that read the import, such as "builtin:meridian-card-pdf@1" or "template:<pk>".
  TextColumn get parserId => text().nullable()();
  IntColumn get rowCount => integer()();
  // The statement file that a version before 1017 kept in the user's Drive.
  TextColumn get driveFileId => text().nullable()();
  // The key of the statement file in named_files (storage.md §8).
  TextColumn get namedFileFk => text().nullable()();
  IntColumn get keptCopy =>
      intEnum<ExternalKeptCopy>().withDefault(const Constant(0))();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalImportPk};
}

@TableIndex(
    name: 'external_rows_source_ref', columns: {#externalSourceFk, #sourceRef})
@TableIndex(
    name: 'external_rows_account_date', columns: {#externalAccountFk, #eventDate})
@TableIndex(
    name: 'external_rows_transaction', columns: {#externalTransactionFk})
@DataClassName('ExternalSourceRow')
class ExternalSourceRows extends Table {
  TextColumn get externalSourceRowPk => text().clientDefault(() => uuid.v4())();
  TextColumn get externalSourceFk =>
      text().references(ExternalSources, #externalSourcePk)();
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  TextColumn get externalImportFk =>
      text().references(ExternalImports, #externalImportPk).nullable()();
  // Identifies the row within its source (§7.1.2). An import updates the row with the same
  // reference instead of adding another.
  TextColumn get sourceRef => text()();
  IntColumn get status => intEnum<ExternalRowStatus>()();
  // The day the payment happened (§7.1.1), with the time when the source has it.
  DateTimeColumn get eventDate => dateTime()();
  BoolColumn get eventTimeKnown =>
      boolean().withDefault(const Constant(false))();
  // True when the source gave only a booking date, so eventDate may lag the purchase.
  BoolColumn get eventDateFromBooking =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get bookingDate => dateTime().nullable()();
  // Signed, in the account's currency (expense < 0). Null when only the original amount is known.
  RealColumn get amount => real().nullable()();
  RealColumn get originalAmount => real().nullable()();
  TextColumn get originalCurrency => text().nullable()();
  RealColumn get exchangeRate => real().nullable()();
  TextColumn get counterparty =>
      text().withLength(max: NAME_LIMIT).nullable()();
  // The counterparty after normalizeMerchant (rename plan §6.1).
  TextColumn get merchantKey => text().withLength(max: NAME_LIMIT).nullable()();
  TextColumn get note => text().withLength(max: NOTE_LIMIT).nullable()();
  IntColumn get mcc => integer().nullable()();
  RealColumn get balanceAfter => real().nullable()();
  // What the parser recognised: card, transfer, atm, fee, interest, tax, exchange, topup, refund,
  // cashback, instalment, settleUp.
  TextColumn get kindHint => text().nullable()();
  // A reference that the source shares between the legs of one operation.
  TextColumn get groupRef => text().nullable()();
  // The row as the source gave it, as JSON, for re-parsing and for the detail screen. Kept for as
  // long as the row exists.
  TextColumn get rawPayload => text().nullable()();
  TextColumn get parserVersion => text().nullable()();
  TextColumn get externalTransactionFk => text()
      .references(ExternalTransactions, #externalTransactionPk)
      .nullable()();
  DateTimeColumn get firstSeen =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalSourceRowPk};
}

@TableIndex(
    name: 'external_transactions_account_date',
    columns: {#externalAccountFk, #eventDate})
@DataClassName('ExternalTransaction')
class ExternalTransactions extends Table {
  // "e-" followed by the primary key of the row that founded it (§7.2.2). One that the user split off another one has
  // that one's key in its own (§7.2.5).
  TextColumn get externalTransactionPk => text()();
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  IntColumn get status => intEnum<ExternalRowStatus>()();
  DateTimeColumn get eventDate => dateTime()();
  BoolColumn get eventTimeKnown =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get bookingDate => dateTime().nullable()();
  RealColumn get amount => real().nullable()();
  RealColumn get originalAmount => real().nullable()();
  TextColumn get originalCurrency => text().nullable()();
  TextColumn get counterparty =>
      text().withLength(max: NAME_LIMIT).nullable()();
  TextColumn get merchantKey => text().withLength(max: NAME_LIMIT).nullable()();
  // The merchant after the rename rules, or a cleaned form of counterparty (rename plan §6.7).
  TextColumn get displayName => text().withLength(max: NAME_LIMIT).nullable()();
  TextColumn get renameRuleFk => text().nullable()();
  TextColumn get note => text().withLength(max: NOTE_LIMIT).nullable()();
  // The merchant category code of any row that has one (§7.2.4).
  IntColumn get mcc => integer().nullable()();
  // Bit i is set when a row of ExternalSourceKind.values[i] belongs to it.
  IntColumn get sourceKinds => integer()();
  TextColumn get primaryRowFk => text()();
  BoolColumn get sourcesDisagree =>
      boolean().withDefault(const Constant(false))();
  // Set when the user split it by hand. Consolidation leaves it alone, and it takes new rows only while its other half
  // is there. Cashcaval up to 7.3.0 also set it on one that the user merged by hand.
  BoolColumn get mergeLocked => boolean().withDefault(const Constant(false))();
  // The founding row's firstSeen, so that every device derives the same value.
  DateTimeColumn get dateCreated => dateTime()();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalTransactionPk};
}

// Cashcaval entries (§9) are stored as text: "t:<transactionPk>" for a transaction, "c:<compositePk>"
// for a composite. CashcavalEntryRefConverter maps them to the composite plan's CashcavalEntryRef.

// The engine's output, one row per external transaction. Kind none when it found nothing.
@TableIndex(name: 'external_matches_entry', columns: {#entryRef})
@DataClassName('ExternalMatch')
class ExternalMatches extends Table {
  TextColumn get externalTransactionFk =>
      text().references(ExternalTransactions, #externalTransactionPk)();
  // The account too: parent tombstones cover direct parents only, so an account unlinked on
  // another device removes these rows through this key (§6.5).
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  IntColumn get kind => intEnum<ExternalMatchKind>()();
  // The proposed Cashcaval entry for the one-to-one, group, other-account and mark-paid kinds.
  TextColumn get entryRef =>
      text().map(const CashcavalEntryRefConverter()).nullable()();
  // Several Cashcaval entries: the parts of a split suggestion, or both legs of a transfer.
  TextColumn get entryRefs =>
      text().map(const StringListInColumnConverter()).nullable()();
  // Shared by the external transactions of one group suggestion.
  TextColumn get groupId => text().nullable()();
  IntColumn get pass => integer().nullable()();
  RealColumn get cost => real().nullable()();
  // Reason codes for the card text, such as "exact;gap=1;sim=0.80".
  TextColumn get reason => text().nullable()();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalTransactionFk};
}

// The user's decision, one row per external transaction that has one.
@TableIndex(name: 'external_decisions_entry', columns: {#entryRef})
@DataClassName('ExternalMatchDecision')
class ExternalMatchDecisions extends Table {
  TextColumn get externalTransactionFk =>
      text().references(ExternalTransactions, #externalTransactionPk)();
  // The account too: parent tombstones cover direct parents only, so an account unlinked on
  // another device removes these rows through this key (§6.5).
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  IntColumn get kind => intEnum<ExternalDecisionKind>()();
  // The Cashcaval entry it is linked to: a transaction or a composite. The composite plan's split,
  // merge and delete callbacks rewrite it (§9).
  TextColumn get entryRef =>
      text().map(const CashcavalEntryRefConverter()).nullable()();
  // The other half of a payment and the refund that cancels it out (cancelled-pairs.md §4).
  TextColumn get pairedExternalFk => text().nullable()();
  // Entries the user turned down, as stored refs. The engine never proposes them again for this
  // external transaction. The list also holds the title and the note that the user picked in a merge by hand (§7.2.5),
  // and the values that they edited (§7.2.6).
  TextColumn get rejectedEntryRefs =>
      text().map(const StringListInColumnConverter()).nullable()();
  // The user keeps a linked pair whose amounts differ.
  BoolColumn get acceptedDifference =>
      boolean().withDefault(const Constant(false))();
  // Bits of the conflict kinds the user dismissed (§7.4.6).
  IntColumn get dismissedConflicts =>
      integer().withDefault(const Constant(0))();
  TextColumn get note => text().withLength(max: NOTE_LIMIT).nullable()();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalTransactionFk};
}

@DataClassName('ExternalBalance')
class ExternalBalances extends Table {
  TextColumn get externalBalancePk => text().clientDefault(() => uuid.v4())();
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  // Null for a reading the user typed in.
  TextColumn get externalSourceFk =>
      text().references(ExternalSources, #externalSourcePk).nullable()();
  IntColumn get type => intEnum<ExternalBalanceType>()();
  // The value as the source reported it or the user read it. For a type in the account's
  // offsetAppliesTo this is the shown value; the balance is computed on read (§7.5.1). Signed:
  // a balance below zero on a card means money owed.
  RealColumn get amount => real()();
  // When the value was true, as the source states it, else the fetch time. For a reading, the
  // time the user read it.
  DateTimeColumn get referenceDate => dateTime()();
  // Set on readings. Only the user edits or deletes such a row; machine code never writes it.
  BoolColumn get enteredByUser => boolean().withDefault(const Constant(false))();
  TextColumn get note => text().withLength(max: NOTE_LIMIT).nullable()();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalBalancePk};
}

// The amount that the bank's app adds to the balance, from a day on: the credit limit, or
// another fixed amount (§5.7). Written by the user.
@DataClassName('ExternalBalanceOffset')
class ExternalBalanceOffsets extends Table {
  TextColumn get externalBalanceOffsetPk =>
      text().clientDefault(() => uuid.v4())();
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  // The first day the amount applies, as a local date at midnight.
  DateTimeColumn get effectiveFrom => dateTime()();
  RealColumn get amount => real()();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalBalanceOffsetPk};
}

@DataClassName('ExternalParseTemplate')
class ExternalParseTemplates extends Table {
  TextColumn get externalParseTemplatePk =>
      text().clientDefault(() => uuid.v4())();
  IntColumn get kind => intEnum<ExternalTemplateKind>()();
  TextColumn get name => text().withLength(max: NAME_LIMIT)();
  TextColumn get appPackage => text().nullable()();
  TextColumn get appVersion => text().nullable()();
  // The statement's issuer, for statement templates.
  TextColumn get issuer => text().nullable()();
  // The template as JSON (§7.1.3).
  TextColumn get definition => text()();
  // The sample texts the template was built and checked on, as a JSON list.
  TextColumn get samples => text().nullable()();
  IntColumn get origin => intEnum<ExternalTemplateOrigin>()();
  // Set on templates converted from Cashew's scanner_templates.
  TextColumn get scannerTemplateFk => text().nullable()();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalParseTemplatePk};
}
```

`merchant_rename_rules` is defined in the rename plan (§5) and lands in the same migration.

Who writes what:

| Table | Written by | Synced | Notes |
|---|---|---|---|
| `external_accounts` | User | Yes | |
| `external_sources` | User (setup, label, pause) | Yes | No secrets |
| `external_source_states` | Fetching device | Yes | Status and consent end, for every device's banners |
| `external_imports` | Importing device | Yes | One rolling import per unbroken stretch of PSD2 fetches |
| `external_source_rows` | Importing device; consolidation moves rows | Yes | Raw payload included |
| `external_transactions` | Merge and consolidation; the user's split and merge | Yes | Primary keys derived from rows |
| `external_matches` | Engine, on any device | Yes | Written only on change |
| `external_match_decisions` | User | Yes | |
| `external_balances` | Importing device; the user for readings | Yes | Machine rows: at most one per type per day, a newer one replaces that day's. Readings: any number, edited and deleted only by the user |
| `external_balance_offsets` | User | Yes | A handful per account |
| `external_parse_templates` | User; Gemini drafts on request | Yes | Samples included |

Size: three accounts with two sources each and about 600 transactions a year come to roughly 3,600
rows and 1,800 external transactions with their matches a year. At about 400 bytes per row with its
raw payload, that is under 3 MB a year. Raw payloads are kept for good, so this grows year on year.
Each sync uploads the whole database ([storage-format.md §5.3](../storage-format.md)), so this adds to
every upload.

### 6.3 Delete and update log types

The tables have the `DeleteLogType` and `UpdateLogType` values 14 to 24, in this order:
`ExternalAccount`, `ExternalSource`, `ExternalSourceState`, `ExternalImport`, `ExternalSourceRow`,
`ExternalTransaction`, `ExternalMatch`, `ExternalMatchDecision`, `ExternalBalance`,
`ExternalBalanceOffset`, `ExternalParseTemplate`. `MerchantRenameRule` (rename plan) is 25.

Which deletions write logs:

- Unlinking an account writes one log, `ExternalAccount`. Every row below it goes with it (§6.5).
- Removing a source writes one `ExternalSource` log. External transactions left without rows are
  deleted with their own logs; their match and decision rows go with them.
- Statement and pending replacements write one log per deleted row, plus one per emptied external
  transaction.
- The engine never deletes match rows: "nothing found" is a row of kind `none`. This avoids a stream
  of delete logs as suggestions come and go.

### 6.4 Schema version and migration

External accounts came with schema version 1004, together with the rename rules.

The migration creates the tables and converts Cashew's notification configurations:

```dart
from1003To1004: (m, schema) async {
  for (TableInfo table in [
    schema.externalAccounts,
    schema.externalSources,
    schema.externalSourceStates,
    schema.externalImports,
    schema.externalSourceRows,
    schema.externalTransactions,
    schema.externalMatches,
    schema.externalMatchDecisions,
    schema.externalBalances,
    schema.externalBalanceOffsets,
    schema.externalParseTemplates,
    schema.merchantRenameRules,
  ]) {
    await m.createTable(table);
  }
  await createLocalIndexes(schema.entities.whereType<Index>());
  await externalAccountsDao.convertCashewScannerTemplates(removeCopies: false);
},
```

- The new `@TableIndex`es join `localIndexes`. Exports leave them out and `createLocalIndexes()`
  creates them on open, as it does for Cashew's indexes (`tables.dart`).

### 6.5 Sync

- Every table above has an entry in `syncedTables` (`struct/syncRegistry.dart`).
- **Generic sync through the table registry.** `processSyncLogs` (`tables.dart`) handles Cashew's tables by
  hand and every other table in the registry through a generic path: an upsert writes `table.map(row)` with
  `InsertMode.insertOrReplace` when the local row is older or missing, and a delete removes the row
  by primary key when its `date_time_modified` is older than the delete log.
- **Parent tombstones.** `SyncedTable` has `parents`, a list of (table, foreign key column). The
  merge treats a row as deleted when one of its parents has a delete log at least as new as the row:
  - a remote row under a locally deleted parent is skipped;
  - a local row under a parent the remote deleted counts as deleted, not as a local change;
  - after applying parent deletions, children are deleted locally without logs of their own.

  | Table | Parents |
  |---|---|
  | `external_sources`, `external_transactions` | Account |
  | `external_imports` | Account, source |
  | `external_balances` | Account, and source when set |
  | `external_balance_offsets` | Account |
  | `external_source_states` | Source |
  | `external_source_rows` | Account, source |
  | `external_matches`, `external_match_decisions` | Account, external transaction |

  Unlinking an account with thousands of rows then costs one delete log.
- After a sync that brought external data, Cashcaval runs consolidation (§7.2.3) and the engine (§7.4)
  for the affected accounts. Their writes, if any, go out with the next sync.
- `external_sources.device_id` holds `clientID` (`struct/databaseGlobal.dart`).

### 6.6 Device-local state and secrets

| Data | Where | Why it stays on the device |
|---|---|---|
| Enable Banking private key | Android Keystore, non-exportable, alias `cashcaval.enablebanking`: RSA 4096 in the TEE | Secrets stay on the device. Made on the user's phone for the user's own application; Cashcaval ships no key |
| Enable Banking application ID, and whether its key is in the Keystore or imported | `flutter_secure_storage`, key `eb.app` | Tied to the key |
| An imported Enable Banking private key (PEM) | `flutter_secure_storage`, key `eb.key.pem` | Secret; the user brought it from an application registered before |
| A bank login in progress: its state, bank and requested end of access | SharedPreferences key `ebPendingConsent` | Matches the bank's return to the login that started it |
| Session ID and the session's account `uid`s, per PSD2 source | `flutter_secure_storage`, key `eb.session.<sourcePk>` | Bank session data stays on the device |
| API keys, per API source | `flutter_secure_storage`, keys `api.key.<sourcePk>` and, for services that need a second value, `api.secret.<sourcePk>` | Secret |
| Gemini API key | `flutter_secure_storage` | Secret |
| Statement PDF passwords, when the user chose "Remember" (Android and iOS; never on the web) | `flutter_secure_storage`, key `statement.password.<externalAccountPk>` | Secret. Each device keeps its own; never synced, backed up or exported |
| Gemini suggestions not yet confirmed or rejected, the fingerprints of rejected ones (the newest 2,000), and what the last request of each account asked about, with the model and its advice | App-private file `externalGeminiSuggestions.json` (the browser's local storage on the web); they stay until the user clears them or asks again, and everything of an account goes when the account is unlinked on this device. Android's backup rules leave the file out | Gemini's output is not deterministic, so it stays out of the synced tables, which every device must compute alike (§6.1, principle 3) |
| Notification queue, recent notifications per app | App-private folder `no_backup/notifications`: `settings.json` holds what Dart decides, and `notifications.json` what the listener keeps (`NotificationStore.kt`). They move there once from the SharedPreferences file `CashcavalNotificationQueue` of versions up to 7.3.0 | Raw text of the user's notifications, including ones that are not transactions. Android never backs up that folder. On a new phone the app writes the list of allowed apps again when it starts |
| Notifications that failed to parse, per source | App-private file `externalNotificationFailures.json`. The app moves them there from the SharedPreferences key `externalNotificationFailures` of versions up to 7.2.0 when it starts | The same; kept 30 days, never synced. Android's backup rules leave the file out |
| The new rows that wait for the user's answer (EA-17, EA-47) | SharedPreferences keys `externalNewRowAsk:<external transaction>`, outside `userSettings` | Only the phone that reads the notifications asks. A key for each row, because the app and the background job write from two isolates |
| Fetch counters, "back off until", last user-present fetch, per bank | SharedPreferences key `externalFetchState`, outside `userSettings` | Per device and day; neither synced nor backed up |
| Scan session state | Memory | Transient |

Two settings travel with the other settings (`userSettings`): `cleanSlateIntroSeen`, whether the introduction to
clean slates was read, and `cleanSlateHintHidden`, the accounts whose queues suggest none any more.

A restored backup or a newly synced device has the sources but not their secrets. Such a source
shows "Set up on this device" when its `device_id` is not this device's `clientID` or its secrets
are missing.

### 6.7 Backups, exports and Cashew files

Cashcaval reads Cashew's exports, round-trips its own, and writes Cashew's format only through a
separate "Export to Cashew" action. Nothing else has to stay Cashew-compatible.

- **Cashcaval's own backups and exports** round-trip all external-account data. Backups, local Data
  Recovery snapshots and the sync files contain all the tables above, because they are
  part of `db.sqlite`; restoring one brings back every external account with its rows, matches,
  decisions, readings, offsets and templates. Device-local state (§6.6) is not in them, and neither
  are the statement files, which are in the user's storage.
- **Export to Cashew** (`struct/external/externalExport.dart`) leaves external-account data out: it drops
  `external_*` and `merchant_rename_rules`. The only exception is `scanner_templates`, whose rows it writes back as they were imported (below).
  Transactions created from external rows are plain transactions, and no Cashew table refers to a
  Cashcaval table.
- **Importing a Cashew file** (v ≤ 49) runs the migration of §6.4, which creates empty tables and
  converts `scanner_templates` into Cashcaval's notification templates. Each scanner template becomes an
  `external_parse_templates` row of kind `notification`, origin `cashewImport`, with
  `scanner_template_fk` set and this definition:

  ```json
  {"type": "delimiters", "contains": "…", "titleBefore": "…", "titleAfter": "…",
   "amountBefore": "…", "amountAfter": "…", "defaultTitle": null,
   "defaultCategoryFk": "…", "walletFk": "…"}
  ```

  The conversion runs on the migration, on every Cashew import, and once when the notification source
  first starts. It skips scanner templates it already converted. The notification setup offers these
  templates ("Use a configuration imported from Cashew"), routed to the external account linked to their
  wallet.
- **`scanner_templates` stays, read-only.** Cashcaval never writes to it, and keeps its rows for one
  purpose: Export to Cashew writes them back. Edits the user makes go to the converted Cashcaval
  templates, which Cashcaval's own backups carry. The table stays for good (§13, question 3).

### 6.8 Accuracy: clean slates and rows typed by hand

Version 1008 adds the source kind `manual` and changes no table. The version still has to rise, so that an older
device refuses a shared file or a backup with a source kind it doesn't know. Version 1009 adds the balance type
and the column:

```dart
// ExternalBalanceType: a new last value, `cashcaval`, for a clean slate whose amount is what the
// Cashcaval account held then. The offset of §5.7 never applies to it.

class ExternalBalances extends Table {
  // …
  // A balance the checks start from (§7.9.5). Always entered by the user. Its type says how the
  // amount reads: `reading` for a typed value, the type of the line it was set on, `cashcaval`, or
  // `other` for a start without a balance, whose amount is not used.
  BoolColumn get cleanSlate => boolean().withDefault(const Constant(false))();
}
```

**Migration to 1009**, in plain SQL. Each step can run twice, because an upgrade that is cut off starts over:

1. Add the column, once.
2. For each external account without that key, insert a clean slate with the key `slate-<externalAccountPk>`, type
   `other`, amount 0, `reference_date` = `match_from` and `date_time_modified` = the account's
   `date_created`.

Every device computes the same rows, so two devices that migrate on their own agree. A slate that the
user changed or deleted on one device wins over the migrated one of another, because the migrated one
carries the account's old date. The migration writes no Cashcaval transaction.

**`external_accounts.match_from`** stays as a column. Only the migration reads it, and a new
account stores the day of its first clean slate in it. Dropping it would rebuild the table for no gain.

**The balance correction** of a clean slate is a row of `transactions` with the key
`correction-<externalBalancePk>`. The key is the whole link, so no table gets a column for it, and two
devices that work out the same correction write the same row. The user writes the clean slate; only the match
run writes the amount and the date of its correction (§6.1, principle 2). The row also says that the user corrected the
account to this clean slate: without it, a match run writes none (§7.9.5). The stored amount of a clean slate that is as in
Cashcaval counts only together with a correction.

**A deleted external transaction** keeps its rows and gets a decision of the kind `ignored` with the note `void`
(§7.9.6), as Mark void wrote it. So it needs no schema change, and an older version counts it in no balance either.

**The source of typed rows** has the key `manual-<externalAccountPk>`, so two devices that each insert a
first row share one source. Its rows have the reference `m:<uuid>`, no import and no raw payload.

**Sync.**

- A device that isn't upgraded refuses the shared file, as after any new schema version, and says that
  the app needs an update. It keeps its own data and merges after the update.
- The shared file of an older device is migrated when it is opened, before the merge, so it brings its
  slates along.
- No new delete log types. A clean slate is an `ExternalBalance`, its correction a `Transaction`, and a
  deleted external transaction a decision. One that only the user inserted leaves the logs of `ExternalTransaction` and
  `ExternalSourceRow`.
- A clean slate is deleted with two logs, one for its balance and one for its correction. When another device
  updated the correction in the meantime, that newer version survives the merge without its clean slate. The
  match run then deletes it: a correction goes when its balance has a delete log.
- Unlinking the external account leaves no such log, since the rows below an account go with their parent
  (§6.5). The corrections stay then, as ordinary balance corrections, so that unlinking changes no account's
  balance (§5.8).

**Backups** round-trip the column and the new enum values. An older app refuses such a backup with the
existing message. **CSV** export and **Export to Cashew** hold the corrections as the balance corrections they
are. Export to Cashew drops all external tables, as before.

---

## 7. Algorithms

All of this is pure Dart under `lib/struct/external/`, shared by every platform and testable without
Flutter.

### 7.1 Normalising source rows

#### 7.1.1 Parsed rows

Every parser (statement, notification, scan, PSD2, API) returns `ParsedRow`s with the columns
of `external_source_rows`. Then, for every row:

- `merchantKey = normalizeMerchant(counterparty)` (rename plan §6.1);
- amounts are rounded to the wallet's `decimals`;
- `sourceRef` is computed as in §7.1.2.

Event dates come from ING's `transaction_date`, the card date inside BT's and
UniCredit's text, Revolut's `booking_date`, a statement's or scan's row date, a notification's post
time. A parser that has only a booking date sets `eventDateFromBooking`. A statement that prints two
dates per row gives both; one that prints a single date gives the posting date, since statements
list payments by posting date (§7.7).

#### 7.1.2 Source references

| Source | `sourceRef` | Why |
|---|---|---|
| PSD2, with `entry_reference` | `<entry_reference>\|<D or C>\|<amount>` | One bank reuses a reference across the legs of an operation |
| PSD2, without `entry_reference` | `h:` + SHA-256 of (date, amount, currency, indicator, counterparty, remittance) + `#n` | n counts identical rows of the day. Status and booking date stay out, so the reference survives booking |
| Notification | `n:` + SHA-256 of (package, title, text) + `@` + post time rounded down to 10 minutes | Android can repost one notification |
| Statement | `s:<date>\|<amount>\|<normalised line text>#n`. For CSV and XLSX, the line text is the row's mapped description and note cells | No period in the key: an overlapping statement with the same text updates rows instead of adding them. A row of a statement that continues another one with an equal row ends with `@<last day of its statement>` (§7.3) |
| Scan | `a:<date>\|<amount>\|<merchantKey>#n` | n comes from the aligned sequence (§7.3) |
| API | `w:<provider>:<the service's ID>` | Updated in place when the service changes the row (a Splitwise expense, a broker's cash movement) |

#### 7.1.3 Templates

Notification templates are described in [notification-templates.md](notification-templates.md) §2 and §5. A template
of type `"delimiters"` keeps Cashew's fields (§6.7). Amount parsing handles `1.234,56`, `1,234.56`, `1 234,56` and
`1234,56`, a sign, and a currency code or symbol on either side. With `"decimalSeparator": "auto"`, the decimal
separator is the last `.` or `,` that is followed by exactly two digits.

Scan templates hold a regex per field with named groups, number separators,
sign rules, void statuses, month names, and the view id and class of the list when the generic search
does not find it. Statement table templates (CSV and XLSX) hold the sheet name
for XLSX, the header row, the column mapping, the sign convention and the date format for text
cells. Statement text templates (PDF) hold a regex for a row's text (the cells of one text row joined by
two spaces), with named groups for the date, the amount or the debit and credit columns, and the
optional description, sign and balance. They also hold the date format, the languages of its month names
(the recognized languages when the template was made), the decimal separator, how
unsigned amounts read, the patterns that read the printed totals (opening, closing, debits, credits)
and the statement period, and the words that recognise the layout. They hold no column x-ranges:
the rows' text carries the columns' order, and the regex names them. The template is stored as an
`ExternalParseTemplate` of kind `statementText`, with the issuer, and applies to any account's PDF
upload. A statement imported through one has the parser ID `statementText:<template pk>`. A new
template for a layout whose stored one no longer adds up is saved under the same key, so a layout has
one template and earlier imports still name it.

#### 7.1.4 Balances from notifications

A template can mark the balance that a notification prints ([notification-templates.md](notification-templates.md) §2). It
is the account's balance after the payment, so the bank row of the payment has it in `balance_after`, and the account gets
a balance of the type `notification` in the same database transaction as its rows (`saveNotificationBalances`).

- **One a day.** The source keeps the last balance of each day, worked out again from its rows whenever a payment of that
  day comes in. So it makes no difference in which order notifications arrive, or that an earlier one is added later under
  Earlier Notifications. The checks take it last among the reported balances of a day (§7.5.2), and a reading of the user's
  goes before all of them.
- **It holds its own payment.** Its time is that of the newest notification of the day that printed a balance, and a
  payment counts for a balance up to and including its time. It always holds pending payments.
- **The wrong order.** Two payments in a row can be posted in the wrong order or in the same second. Within ten minutes, a
  payment whose balance is that of another one with its own amount added comes after it, whatever their times say.
- **Posted again.** A notification whose text came within the last 30 days counts for no balance, because it prints one
  that is no longer true.
- **Which account.** The balance goes only to the account that takes the payment. A paused account, a payment without an
  account and a balance in another currency than the account's store none.
- **Available credit.** On an account whose bank shows another amount in its app, "Notifications" under "Use it for" (§5.7)
  says whether the printed balances are that amount.
- The balance comes from a source, so it is read-only, like those of statements and scans.

### 7.2 Merging source rows into external transactions

#### 7.2.1 Same-transaction test

`fits(r, e)`, for a row `r` and an external transaction `e`, holds when all of these do:

1. Same account and same direction.
2. `e` has no row from `r`'s source. Two equal purchases at one merchant on one day therefore stay two
   transactions, because each source sees each purchase once.
3. The amounts agree:
   - a. both have account-currency amounts, equal within half a minor unit; or
   - b. both have original amounts in the same currency, equal within half a minor unit; or
   - c. one side has only an original amount. It is converted at the day's rate (§9, item 5) and must
     be within 5 % of the other, because a bank adds its own margin to the rate. This is a soft match: rule 5
     must hold with similarity ≥ 0.5. Beyond 1 %, the merchants must be nearly equal: each word of the shorter one is
     in the other, give or take an ending of two letters. The bank's day then may not come before the payment's
     either. "Book Corner" is no "Booknook". Every import converts, those of a background job too, which reads the
     stored rates first. Without a known rate the amounts don't agree. When `e` is the side with only an
     original amount and is linked to a payment in another currency, the estimate of that payment takes the place
     of the day's rate, because the user may have typed a better one.
4. The dates agree:
   - both are true event dates: at most 1 day apart (time zones);
   - one comes from a booking date: booking minus event between −1 day and the account's posting
     delay D (§7.7, at least 5 days);
   - both come from booking dates: at most 2 days apart;
   - one is a scan's, it is the booking day that a statement or the bank connection states for the payment,
     and a scan read the day of the payment in full. Some apps list a payment by its booking day. A scan
     that didn't read the day of the payment proves nothing: lunch on Friday, booked on Monday, and lunch on
     Monday are two. Such a pair costs as much as 2 days, so a pair by the day of the payment is taken first.
5. The merchants agree: equal display names after the rename rules, or similarity of the merchant
   keys ≥ 0.5, or one side has no merchant and the amounts matched by a or b. A row that the user inserted
   has its own rules (§7.9.7).

**One name of several** (`fitsAnyRow`). `e` shows one name and one day, but its sources may print others. When `r` doesn't
fit the merged values, it is compared with each of `e`'s rows by itself, under the same rules and only with equal
amounts. A row of the bank's own books, and one that this import just took away, lends its name and its day. A row of
another source lends its name alone, because a scan may list a payment by its booking day. So a statement that names
the person joins a payment that shows the app's "Card Refund".

#### 7.2.2 Assigning a batch

The rows of one import come from one source.

1. Candidates for a row: external transactions of the account dated within 6 days of it. For one that the user gave
   another day, the day that its sources state counts as well.
2. Keep the pairs where `fits` holds, or `fitsAnyRow`. Cost = |date gap in days| + |amount gap| / 100 − 3 × similarity
   The amount gap is 0 for original-amount matches and the converted gap for
   soft ones.
3. Sort by cost, then by the time between the two when both times are known, then by row date, row key
   and external transaction key. Take pairs greedily: each row once, each external transaction once.
4. Each row left over founds a new external transaction with primary key `"e-" + row.pk` and
   `dateCreated = row.firstSeen`.

   A **locked** transaction (`merge_locked`), which is half of one that the user split (§7.2.5), takes a new row only
   when it is certain that the row isn't the other half's:
   - All halves are there, and this import took a row away from no other locked transaction. The next statement or bank
     update then joins the halves like any other transaction.
   - Or the row says the same as one that this import took away from the locked transaction itself, such as the booked
     row of a pending one.

   Otherwise the row founds one of its own. When the app shows another name for one half, its row would else join the
   other half, and one of two payments would be gone.

   A **deleted** transaction takes a new row only when the two are certainly the same payment, and only after those of the
   same cost that aren't deleted (§7.9.6).
5. Recompute the merged values of every external transaction the batch touched (§7.2.4).

#### 7.2.3 Consolidation

Runs after each import, and after each sync that brought external rows, on whichever device did it.

1. Keep one row per source and reference, for rows that two devices stored each on its own (§7.9.6). Give a row
   whose external transaction is gone a new one: another device merged or deleted it before it knew of the row. Then
   delete external transactions without rows, with their match and decision. During an import,
   emptied external transactions wait until the import's new rows have tried them (§7.3), so links
   survive a re-upload.
2. Find pairs of external transactions in one account that are not merge-locked, share no source,
   and where every row of the one with fewer rows fits the other. Rank the pairs by the cost of their
   primary rows, then as in §7.2.2, and take them greedily, cheapest first.
3. When no pair is left, find those of a scan and of the bank's own books (a statement or the bank
   connection) that differ only in their merchants, because the bank's app often prints another name than the
   statement. The amounts are equal, and neither is voided. The scan must prove that they are one:
   - the bank states the day of the payment: the scan lists the payment on that day, and read the day in full;
   - the bank states only the booking day: the scan lists the payment on that day, and read in full that day
     and the days before it, as many as the posting delay (at most 6).

   A scan reads its own day only up to a moment. That is enough for a payment that Cashcaval had from the bank
   before then, because the app showed it too. A payment that the bank lists later may have been made after the
   scan, so it waits for the next one.

   What the user edited (§7.2.6) counts here alone, and not what the sources say. The amount and the day are all that
   speaks for such a pair, and a payment that the user gave +50.00 is not the bank's −50.00.

   Among the payments of the scan that a payment of the bank's may be, only one may be left:
   - When several are, as with two equal withdrawals four days apart and a bank that states only booking days,
     the pairs that are certain come first. The earlier booking takes the earlier withdrawal, which leaves
     only the later one for the later booking.
   - When it is the only one left for another payment of the bank's too, nothing says whose it is.

   Two that are merge-locked or linked to different Cashcaval entries are never joined. They still count as
   payments that the other may be: when the bank lists one of two equal payments of the scan and one of these is
   locked, nothing says that the bank means the other one. Only two that the user linked to different entries
   are certainly two payments. All other payments under two names stay two transactions. The user can see such a
   pair and merge it by hand, while a wrong pair would hide a payment.

   The days that a scan read in full are those of its `readDays` (§5.4). The scan source's config keeps them, so
   they sync, and two devices draw the same conclusions. Being ignored plays no part in finding a pair. Payments
   that are stored twice become one with the first scan that proves it, also when that scan brings no new row.
4. Merge each pair. The survivor is the one created first, then the one with the smaller key. Rows
   move to the survivor. The survivor keeps its decision, except that a link of the other one wins over
   "ignored" and over suggestions that were turned down. When both are linked to different Cashcaval
   entries, the survivor's link stays.
   A title and a note that the user picked for the other one (§7.2.5) go along, unless the survivor has some, and so
   does each edited value (§7.2.6) that the survivor has none of.
5. Recompute the survivor and delete the other one (one delete log; its match and decision go with
   it).

Each step depends only on synced data, so two devices that run it on the same data make the same
writes.

#### 7.2.4 Merged values

| Field | Taken from |
|---|---|
| Amount, original amount and currency | The first row that has it, in the order: PSD2 booked, statement, API, PSD2 pending, scan, notification, the user |
| Event date | A row with a known time (a notification, or one that the user inserted); else the first true event date in the order scan, PSD2, statement; else the earliest booking date. A scan's date that is the booking day of a payment made more than a day earlier doesn't count |
| Booking date | PSD2 booked, then statement |
| Status | Voided when the first row in amount order is voided; else booked when any row is booked; else pending. The rows of notifications and of the user are stored as pending. `pendingAtBank` (`linkState.dart`) tells a payment that the bank lists as pending from one that only they reported, and every page asks it |
| Counterparty | The first non-empty one in the order scan, PSD2, statement, notification, API, the user. Scans carry the bank's cleaned names |
| Display name, rename rule | The first rule hit, trying rows in counterparty order; else the fallback name of the chosen counterparty (rename plan §6.7). A name that the user typed stays as it is, and no rule applies to it |
| MCC | Any row that has one |
| Sources disagree | Two rows' amounts in one currency differ by more than half a minor unit |

The external transaction row is written only when one of these values changes. A title and a note that the user picked
(§7.2.5) come before those of the sources, and what the user edited (§7.2.6) comes before both.

#### 7.2.5 Merging by hand

`mergeExternals` (`manualMerge.dart`) gives what the automatic merge would have given: one external transaction with the
rows of all, one decision and one match.

- **The survivor** is the one created first, then the one with the smaller key, as in §7.2.3. It isn't merge-locked, so
  the next statement or bank update joins it instead of adding the payment again.
- **The picked title and note** are stored as texts, in the decision's `rejected_entry_refs`, as `title:<text>` and
  `note:<text>`. The title is what the source printed, so rename rules apply to it, those made later too. A rule for
  another name of the payment doesn't count. A text outlives its row: when the booked row takes the place of the
  pending one, the title stays. Without a merge by hand there is none.
- **The decision:**

  | The rows are | The merged one is |
  |---|---|
  | Linked, and ignored or open | Linked. An automatic link becomes the user's, because the matching may not make it again under another title |
  | Linked to two entries, or to an entry and to the row that cancels one out | Linked as the user picked. An entry without another bank row loses the bank's rate |
  | Half of a cancelled payment, and open | Cancelled out. The other half names the survivor |
  | Ignored and open | Ignored, with its reason, as after an automatic merge |
  | Open | Open. What the user turned down for any of them stays turned down |

- **Two rows of one source** stay both. An import updates each by its reference, and removes the one that the source no
  longer lists. When a source gives both rows new references at once, one of them stands apart again.
- **Edits** (§7.2.6) go along. An edited amount or day counts for the merged one, the survivor's first. A typed name
  goes with the title that the user picks, and so does a typed note.
- **Undo** puts back the external transactions with their keys, the rows, the links and the decisions. A row that an
  import removed since stays gone.
- **Split sources** gives the moved row an external transaction of its own, with its own title and without a decision.
  The link stays with the rest, and so do edits. The picked title goes when its row was moved out. An edited amount or
  day goes with the moved row when the rest has a row of the bank connection or an API, where it wouldn't count.
  - Both are locked, so no import merges them again. The next statement, bank update or scan still joins the half that
    its row fits, instead of adding the payment again (§7.2.2).
  - The key of the moved half contains the key of the other one (`splitTransactionKey`), so an import can tell whether
    both are still there.
  - A split by a version up to 7.4.0 has no such key, and versions up to 7.3.0 also locked what was merged by hand. Such
    a transaction takes the booked row in the place of its pending one, and nothing else. When an import adds its
    payment again, merging the two by hand settles it and takes the lock away. Nothing merges them by itself, because
    the extra row may as well be the other payment of the split.
- **Sync:** the title travels with the decision, and every device works out the merged values from it. A version up to
  7.3.0 doesn't know it and writes the title of §7.2.4. This version then puts the picked one back.

#### 7.2.6 Edited values

`editExternal` (`editExternal.dart`) keeps what the user changed, and leaves the source rows as they are. A row that
says another amount than its source would not be found again by its reference (§7.1.2).

- **Where they are kept:** in the decision's `rejected_entry_refs`, next to a picked title:

  | Entry | Value |
  |---|---|
  | `edit-amount:<number>` | The signed amount in the account's currency |
  | `edit-original:<number>` | The signed amount in the currency that a source named |
  | `edit-day:<seconds>`, `edit-time:<seconds>` | The day alone, or the day and the time, as a moment |
  | `edit-name:<text>` | The name, as typed. No rename rule applies to it |
  | `edit-note:<text>` | The note. Empty when the user removed the source's |

  An entry exists only for a value that differs from the merged one of §7.2.4 when the user saves.
- **The values** are worked out in two steps, after every import, sync and rename rule: first those of the sources
  (§7.2.4), then the edits on top (`MergedValues.withEdits`). The merchant text and its key stay the source's. An edited
  amount clears "Sources disagree". A booking date before the edited day is left out.
- **Sources taken at their word:** when a row of the bank connection or an API joins the transaction, what it states
  takes the place of an edited amount and an edited day (`MergedValues.stated`). The edit gives way to that row alone,
  and not to the scan or the statement that the user corrected. While the bank states only the day of the booking, the
  edited day stays. The edits stay stored, and count again when that row is split off.
- **Finding the payment again:**
  - The same source finds its row by the reference, which the edit doesn't touch.
  - A row of another source, or one that takes the place of the source's, fits when it agrees with the edited values
    or with the source's own (`MergeCandidate.readings`). The latter costs as much as 2 days, so of a payment of −50.00
    and one of +50.00 on one statement, the one that agrees with the edit joins.
  - The edited transaction itself may be one that the list already has. Saving runs the consolidation (§7.2.3), which
    tries its rows with the edited values as well. For two payments under different names, it tries the edited values
    alone.
- **The decision** otherwise stays as it was: ignored, turned down, or linked. An automatic link becomes the user's,
  because the matching may not make it again. An accepted difference counts only for the amount that it was accepted
  for. A payment and its refund are a pair only while their amounts cancel out
  ([cancelled-pairs.md](cancelled-pairs.md)), so an edit can open both, and its way back closes them again.
- **An automatic merge** keeps the survivor's edits, and takes those of the other one for the values that the survivor
  has none of.
- **A source that corrects itself:** a source with references of its own changes its row in place, and the edit
  stays. For a statement or a scan, another amount is another reference. The new row takes the place of the old one when
  it agrees with the edit. Otherwise it is another payment, as without an edit.
- **Sync:** the edits travel with the decision, and every device works out the values from them. A version up to 7.3.0
  keeps the entries, but shows the sources' values and writes them. This version then puts the edited ones back.

### 7.3 Replacement per source

| Source | Rule |
|---|---|
| Statement | An import covers [period start, period end] by posting date. A row with the same `sourceRef` is updated in place. The source's other rows inside the period are deleted; rows outside it stay. Rows of a statement that comes before or after this one stay too, although some of their days are in both periods: a statement that lists payments by the day they were made has a payment that posted after the previous one closed. Two statements follow one another when the same parser read them, each has days before or after the other's, they share less than half of the shorter period, and no row is on both, or the balances prove it (below). Rows of other sources are never deleted by a statement, inside its period or not; one that the statement lacks may be waiting for a later statement (§7.7). External transactions that lose their statement row keep their other rows. Those left empty wait: the import's new rows try them first, then the other candidates. Empty ones that nothing joined are deleted |
| PSD2, booked | Upsert by `sourceRef`. A fetch never deletes a booked row. When a later fetch over its date no longer returns it and a new booked row with the same amount and day appears, the queue shows "Possible duplicate from the bank" (some banks change a row's ID when they book it) |
| PSD2, pending | The source's pending rows that a fetch no longer returns are deleted. Their external transaction keeps its other rows, usually the notification, which the booked row then joins |
| Scan | Rows with the same `sourceRef` are updated and new ones are inserted. The source's other rows are deleted only on the days the scan read in full: strictly between its oldest and its newest day, without the days that a row which did not parse may belong to, and none when the scan skipped rows or the list is not in date order (§5.4). The snapshot merge places each snapshot where all overlapping rows agree, in their texts and in their dates where both are known, so identical rows keep their count, on one day or across days. Rows of other sources are never deleted by a scan. A scan's row in a transaction that a statement or a booked row of the bank connection confirms goes only when a new row of the scan takes its place there: one that fits the transaction, or the only new one of that day and amount, as when the app shows another name. Otherwise it stays, and the transaction keeps the name and day that the scan gave it |
| Notification | Append only. The same `sourceRef` updates the row |
| API | Upsert by the service's ID. A row the service reports deleted (a Splitwise expense with `deleted_at`) deletes its row. A service whose history covers only a window is complete only for that window |

**Equal payments on two statements.** Two tickets of one day have the same day, amount and text. Two rows of one
statement are always two payments. On two statements, the rows are one payment when the statements overlap, and two
when one continues the other: a statement that lists payments by the day they were made can have the first ticket, and
the next one the second ticket, which posted later. The balances tell them apart (`statementsBeside`):

- The later one opens at the balance at which the earlier one closed. If it listed payments of the earlier one again,
  it would open at the balance before them. So all its payments are others, unless the repeated ones add up to zero, such
  as a payment and its refund. The app rules that out from the statement that it has whole, the one that is imported:
  - The later one: its payments on the days of the earlier one all go one way, so that no part of them adds up to zero.
  - The earlier one: its payments don't add up to zero from any day on that the later one may start with.
- The balances count only when the totals of both statements passed their check. Without that proof, equal rows are one
  payment. That goes for statements without balances, and when a statement in between is missing.
- The rows of a statement beside this one are never updated or deleted by it. The reference of the later one's equal row
  ends with the last day of its statement: `…#1` and `…#1@2026-12-05`. So the order of the imports makes no difference.
- A device that imported only the later statement gave its row a plain number, and a version up to 7.4.0 always does.
  `separatedStatementRefs` corrects the reference before rows that are stored twice are dropped (§7.9.6): when the
  earlier statement is there and both tests above pass on the stored rows, or when another row of the same statement has
  the mark. Two devices that each imported one of the statements, or both, then hold both payments once.
- The import that wrote a row last stands for its statement. When an export of a longer time has listed both payments
  since, uploading one of the two statements again deletes the payment that it doesn't list, together with its link.
- Versions up to 7.4.0 always took the two for one payment. It comes back when both statements are uploaded again.
  Uploading only one of them can change nothing, because the row stands for the statement that wrote it last.

### 7.4 Matching against Cashcaval transactions

#### 7.4.1 Inputs

For external account A, linked to wallet W:

- **External transactions** of A that its clean slate doesn't hold, not voided, with no decision of kind
  `confirmed`, `created` or `ignored`. Those that it holds get only sure links, in a step of their own after the
  passes (§7.9.5).
- **Cashcaval candidates**: the Cashcaval entries of W (§9). Each qualifying transaction of W gives
  `entryRefOf(t)`: its composite when it is an item, else the transaction itself. A composite is
  therefore one candidate, with its total, and its items never stand alone. A transaction qualifies
  when it is
  - paid (lent and borrowed entries use Cashew's inverted `paid` flag, which already counts them
    while open). `skip_paid` doesn't count: Cashew sets it on every ordinary transaction, and a
    skipped scheduled entry is unpaid anyway. Pending entries are separate, below;
  - dated between the clean slate minus 12 days and tomorrow;
  - not a balance correction, unless it is a transfer leg: `paired_transaction_fk` links it with another
    balance correction, from either side (`transferSideKeys`). The legs of a plain transfer, a transfer
    item inside a composite, and the paired leg that another account's transfer item keeps in W all
    count, so settle-ups and friends' shares can be matched;
  - in an entry that no other external transaction links (§7.4.4), except inside a group;
  - not a fee or money that came back which is in the row of its main entry already, because that row is linked for the
    net (§5.6). An item of a receipt still qualifies with its receipt.
- **Pending entries**: the upcoming, subscription and repetitive transactions of W that are neither paid
  nor skipped, by due date, from the clean slate minus 12 days to 7 days after the newest external
  transaction. Today's date plays no part, so a payment finds a bill that is due later on the day it is
  made. One that an external transaction already links stays out, and so do loans and debts.
- A decision's rejected entries are left out for that external transaction.
- An entry's amount, date and name come from `resolveEntry(db, ref)`: for a composite, the sum of
  its items, transfer items included (or its locked total), its shared date, and its name.

The gap is the Cashcaval date (local day) minus the event date, in days. Similarity, from 0 to 1,
compares the entry's name (a transaction's title or a composite's name) and note with the
external display name, raw counterparty and note. The stop words include legal forms (SRL, SA, LTD,
GMBH, INC).

#### 7.4.2 Passes

Each pass uses a Cashcaval entry at most once. Within a pass the cheapest pair wins, with cost =
|gap| + |amount gap| / 100 − 3 × similarity. Ties go to the entry closest to the payment's time when that
is known, then by external date, then key. Identical payments therefore pair one to one, each with the
entry nearest to it.

An entry in another currency and a row that names an original amount in the same currency have **the same amount**
when those agree within half a minor unit, whatever the amounts in the account's currency are. The amount gap is
then 0. A row without an amount in the account's currency matches only like this, or in pass 11.

| # | Rule | Gap window | Output kind |
|---|---|---|---|
| 0 | Keep earlier automatic links that still pass the test of pass 1 or 9, and those of an entry whose amount came from the bank | −4 to +4 | `autoLinked` |
| 8 | A payment and the refund that cancels it out ([cancelled-pairs.md §3](cancelled-pairs.md#3-rules)) | — | `pairSuggested`, on both rows, or on the refund alone when a transaction is linked to the payment |
| 1 | Exact amount | −4 to +4 | `autoLinked` when §7.4.3 holds, else `suggested` |
| 12 | The amount of an entry together with its fees and what came back, on the same day and in the same account (`entryNet.dart`), in the entry's direction. What another row takes doesn't count. Runs after pass 9 | −4 to +4 | `suggested`, "net −1,201.50". The fees and what came back go to no other row |
| 2 | Exact amount | −12 to +12 | `suggested` |
| 3 | 2–3 external transactions sum to one Cashcaval transaction. Mixed signs only when all were booked the same day. Rows that share a `groupRef` go first. Skipped above 14 candidates in the window | ±3 around the Cashcaval date; ±12 when all were booked the same day, such as interest and its tax | `groupSuggested`: one match row per external transaction, with one `groupId` |
| 4 | One external transaction equals 2–4 plain transactions of W, transfer legs included. An account's part of a purchase, and a friend's share, are left out, because they belong to their composite | ±3 | `splitSuggested`, only once composite transactions exist. "Combine" calls `combineIntoComposite` (§9) |
| 9 | Within 5 % of an entry's estimate, when the row names no original amount. Runs after pass 1 | −4 to +4 | `autoLinked` when §7.4.3 holds, else `suggested` |
| 5 | Same direction, amount within 5 % (at least 1.00), or within 10 % of an entry's estimate | −2 to +2 | `suggested`, "amount differs" |
| 6 | Exact amount in another wallet. Not an account's part of a purchase in which W takes part too | −4 to +4 | `otherAccountSuggested` |
| 7 | Leftover rules: opposite amounts in two linked accounts within 3 days, or exchange pairs on the same day; a pending entry (below); a credit whose merchant key matches an earlier debit of at least that amount within 90 days, unless the row is from a person: the debit of exactly that amount, else the newest one | As stated | `transferSuggested`, `markPaidSuggested`, `refundSuggested` (the last only once linked transactions exist) |
| 10 | An entry that only rows without an amount in the account's currency are linked to: the same original amount, or within 10 % of its estimate | −4 to +4 | `suggested`. Linking merges the rows |
| 11 | Only one side states another currency, the names agree (similarity ≥ 0.5), and the amounts in the account's currency are within 25 %. A row without such an amount counts with the rate of its day. Takes the entries of pass 10 too, for a row that names no original amount. Runs last, after the pending entries and the refunds of pass 7 | −4 to +4 | `suggested`, "amount differs" |
| 13 | Money in of exactly the net amount of a purchase of the last 60 days, from any account (below). Runs last, for rows without any other result, and takes nothing from them | 0 to 60 days after the purchase | `refundSuggested`, never linked by itself |
| — | Nothing found | | `none` |

Pass 5 runs after the group passes: run earlier, it takes rows that belong to an exact group. Pass 12 runs before them:
run later, pass 4 would combine a payment with its own fee.

**Transfers between two linked accounts** are found by the run of each account. The other account's rows count while no
link, pair or decision settles them and its clean slate doesn't hold them. The review of what lies before a clean slate
(§7.9.9) also takes those. The pairs are taken by their gap, then by the row that the money left, then by the row that
it reached, so both runs pair the same rows of several equal transfers. A run gives a transfer only to the rows that no
other pass took, so one account can store it without the other. The queue of an account therefore reads the transfers
that the other accounts' runs stored for its rows as well, in one query however many accounts there are.

**A refund found by its amount** (pass 13) doesn't need the merchant to agree:

- Purchases are paid transactions, items of receipts and whole receipts that can have a refund. Transfers, loans and
  debts aren't purchases. They count from before the clean slate too, because the refund has its own day.
- The amount is the net of [linked-transactions.md](linked-transactions.md): what is left after the fees and the money
  that came back (`netOf`). A purchase that came back in full has nothing left. Neither do the items of a receipt that came back as
  a whole.
- When both sides name the same original currency, the amounts in it have to be equal. Otherwise an amount in any
  currency that both have counts. An estimate never does.
- A common amount, one without decimals such as 100.00, needs a name that agrees: a similarity of at least 0.5 with the
  name of the purchase or of its receipt. In an account without decimals, the common amounts are the multiples of 100.
  Most money between friends and accounts has such an amount, and so does some purchase of the last 60 days.
- Money from a person is left out, as in pass 7, and so are the kind hints of cash, exchange, top-ups, interest, tax,
  cashback and settle-ups. A transfer counts, because a shop can send the money back by one.
- Of several purchases, one whose name agrees goes first, then one of the account that the money reached, then the newest.
  An item goes before a receipt that comes to as much. Each purchase goes to one row, and a receipt and its items don't
  go to two.
- "Not a Refund" is stored in the rejected entries of the decision, as `refund:none`.
- The purchases are read only when a row may be a refund, and the engine looks them up by amount.

**Pending entries** fit an external transaction of the same direction in two ways:

- the amount is within 5 % (at least 0.50), and the due date within 7 days of the payment;
- the names share a word, and the due date is within 3 days of the payment, whatever the amount. An entry
  whose amount is still 0 can only fit this way.

Both windows reach as far before the due date as after it: a bill is paid when its invoice comes, on its due
date or a few days late. They end at 7 days because that is the shortest usual period of a series. Any
further, the next occurrence of a weekly payment would fit every payment of the week before. A name without
a close amount says less, so it gets 3 days.

A pending entry with a close amount goes before what the other passes propose when it fits better:

| The other passes propose | The pending entry goes first |
|---|---|
| An automatic link | Never. Cashcaval already has a paid entry with that amount and name |
| A payment and its refund | Never |
| Pass 1 or 12, a suggestion | At a lower cost, when its amount is exact as well or its name agrees better |
| Pass 2 or pass 5 | At a lower cost |
| A group or a split | With the exact amount within 4 days, as pass 1 goes before the groups |
| An entry of another account | At the same cost or a lower one |
| A transfer between linked accounts | When it is a leg of a transfer itself, or shares a word of the name |
| A refund, or nothing | Always |

The pairs are taken cheapest first, so an entry that fits several external transactions goes to the closest
one, and an external transaction that fits several entries gets the best one. The passes then run once more
without those external transactions, because the entries they leave may fit others. That second round only
suggests: automatic links come from the first one, so a pending entry neither makes nor breaks one. Last,
the pending entries that are left, such as those with only a name in common, go to the external transactions
that still have nothing.

Suggestions are computed afresh on every run. The order of pairs is fixed by cost, date and key,
so a suggestion stays put unless the data changes; only automatic links are kept by pass 0. A row
from a person with no candidate in W stays `none`: Unmatched offers Settle-up first (§5.6).

#### 7.4.3 Automatic links

A pair of pass 1 or 9 is linked without asking when all of these hold:

- the account's "Link automatically" is on;
- the gap is between −3 and +2 days;
- similarity ≥ 0.5, or the Cashcaval title equals the display name, ignoring case;
- it is unique: no other candidate that this external transaction has in the pass costs less than the pair's
  cost plus 1.0, and no other external transaction that could take this Cashcaval transaction does
  either. A competitor that is identical doesn't count: another Cashcaval entry with the same name, or
  another external transaction of the same merchant, for the same amount. It must be of the same day,
  or the pass must have paired it elsewhere at least as well. Which of two identical payments goes with
  which of two identical entries makes no difference.

Everything else is a suggestion. Groups are never linked automatically, and neither are pending entries:
linking one marks it paid, which only the user does. A payment that has a pending entry for a candidate also
isn't added as a new transaction by "Add directly" (§5.4).

Before a clean slate, a pair of pass 1 needs the same, and must also move no balance (§7.9.5). Pass 9 links nothing
there.

#### 7.4.4 Effective link

```dart
// Returns the Cashcaval entry that an external transaction is linked to, or null. Refs compare by
// their stored form, "t:<pk>" or "c:<pk>", which entryKey returns. exists is resolveEntry != null.
CashcavalEntryRef? effectiveLink(ExternalMatchDecision? decision, ExternalMatch? match,
    bool Function(CashcavalEntryRef ref) exists) {
  if (decision != null &&
      (decision.kind == ExternalDecisionKind.confirmed ||
          decision.kind == ExternalDecisionKind.created) &&
      decision.entryRef != null &&
      exists(decision.entryRef!)) {
    return decision.entryRef;
  }
  if (decision?.kind == ExternalDecisionKind.ignored) return null;
  List<String> rejected = decision?.rejectedEntryRefs ?? const [];
  if (match != null &&
      match.kind == ExternalMatchKind.autoLinked &&
      match.entryRef != null &&
      !rejected.contains(entryKey(match.entryRef!))) {
    return match.entryRef;
  }
  return null;
}
```

An external transaction with no link and no `ignored` decision is in the queue: under Suggested when
its match kind is a suggestion, under Unmatched otherwise.

#### 7.4.5 Writes and stickiness

The engine computes every match of an account, compares the result with `external_matches`, and
writes only the rows that changed. Pass 0 keeps earlier automatic links that still hold, so an
automatic link does not move to another candidate when new transactions arrive. An automatic link
whose amounts stop agreeing, such as after the bank corrected its amount, drops back to a
suggestion; a link the user confirmed stays and shows "Amounts differ". Saving another amount or day on the page of the
transaction confirms its automatic links (`keepAutomaticLinks`), also when the user splits or merges it there, updates
both sides of a transfer, or updates its fees and refunds with it: the page showed the link, and without it the bank
transaction would wait under Unmatched, where Add makes a duplicate. With another account or the other direction the engine
decides, and so it does for a transaction that waits to be paid now. Rows the engine no longer looks at because they are
voided get kind `none`; rows with a decision that settles them keep their match, so Matched can still say when they were
linked, and so do rows before the clean slate that get no new link (§7.9.5), except for a transfer, which the other
account's queue would go on showing. The run
ends with the bank's amounts of payments in another currency
([transaction-currency.md](transaction-currency.md#53-settlement)) and the balance corrections of the clean slates
(§7.9.5).

A decision runs the engine for its account at once, so the queue shows the next candidate. A sync
runs it for every account after consolidation, and the results go up with the sync. Otherwise a
watch on transactions, composites, external transactions, decisions, balances and external accounts runs it
2 seconds after the last change; the composite plan's split and merge callbacks (§9) commit with the
split or merge.

On Android a run reads its inputs and computes the passes in an isolate of its own (§7.10). The UI isolate only
writes the rows that changed. The isolate also tries out what follows the matches, with writes refused: the
statement rates, the bank's amounts and the balance corrections. Most runs change nothing, and then the UI isolate does
nothing. The isolate doesn't have the app's preferences, so code that follows the matches writes to the database first
and changes anything else after that: the trial ends at the first write. An error in the trial counts as something to
write, and the UI isolate then does the work itself. The runs for every account after a change share one isolate until
one of them has something to write.

#### 7.4.6 Conflicts

Conflicts are computed when the queue is read, not stored. The user can dismiss some; their bits go
into `dismissedConflicts`.

| Bit | Conflict | Test |
|---|---|---|
| 0 | Amounts differ | Linked, the amounts differ by more than half a minor unit, no accepted difference. An estimate of a payment in another currency takes the bank's amount instead, unless the original amounts differ or the rate is more than 10 % off the day's |
| 1 | Not confirmed by the bank, or Not on the statements | No booked PSD2 row and no statement row, and complete imports cover the whole posting window [event day, event day + D] (§7.7). The title names the covering source |
| 2 | Sources disagree | `sourcesDisagree` is set |
| 3 | None | Stays free: stored decisions can have it set |
| 4 | Group doesn't add up | Several external transactions that aren't voided link to one Cashcaval entry, all have an amount in the account's currency, and their sum differs from its total |
| 5 | Possible duplicate in Cashcaval | Cashcaval entries with the same name and the exact amount, on the external transaction's day, that no external transaction accounts for: none links them, and the engine proposes them to none whose name partly agrees, or agrees as well. The conflict shows once per entry left over, on the external transaction closest in time that is unlinked or linked automatically |
| 6 | Possible duplicate from the bank | §7.3, PSD2 booked |

### 7.5 Balance reconciliation

#### 7.5.1 Shown values and balances

- `offsetAt(d)`: 0 when the account's `shownBalanceMode` is `balance`; otherwise the amount of the
  `external_balance_offsets` row with the latest `effectiveFrom` on or before day d, or 0 when there
  is none. An amount that applies from the beginning has January 1, 1970 there, which 7.5.0 shows as that date. Saving an offset deletes the others of its day, and so does deleting it. Several can still exist for
  one day: Cashcaval 7.2.0 and older added a row each time, and two devices can each add one. Then the one that was
  modified last counts, and the page shows only that one. The others go when that one is changed or deleted. 7.2.0
  takes any of them, so a device that still runs it may show another balance until then.
- `isShown(row)`: whether the row's type is in `offsetAppliesTo`. `interimAvailable` also stands there for the
  `expected` and the `closingBooked` balances that the bank reported, each type on its own, when they are what the
  bank's app shows:
  - The bank has reported no `interimAvailable` balance: always in the mode `balancePlusAmount`, and in
    `availableCredit` when more of the type's balances are above zero than below.
  - It has reported some: when more of the type's balances are nearer to the `interimAvailable` one of their day than to
    that one less the offset.

  Those that the user entered, such as a clean slate (§7.9.5), are the balance itself. A clean slate that 7.4.0 made from
  one holds it as reported, so the line after it is off by the amount until the user sets it again.
- `balanceOf(row)`: for a shown value, `row.amount − offsetAt(row's day)`; for any other row, `row.amount`.
- `includesPending(row)`: true for `expected`, `interimAvailable` and `notification`, and for shown values when
  `shownIncludesPending` is set, but never for `closingBooked`.
- A row for which it is false holds booked payments only. It leaves out the payments that the bank
  lists as pending, those booked after its day, and those that only notifications or the user reported and
  whose posting delay (§7.7) runs past its day. After the delay, such a payment counts as booked.
- Nothing is stored converted, except in a clean slate that the user sets from an `expected` or `closingBooked` balance
  of the bank's: it keeps that type, and holds the balance itself. Changing the limit history changes the balances
  computed from old rows at once, and every device computes the same values.
- Defaults when an account is linked: a card gets `availableCredit` with `offsetAppliesTo` = {reading,
  appScreen, notification, interimAvailable}; any other kind gets `balance` with {reading, appScreen, notification}, and
  `interimAvailable` is added when the user picks another mode. The balance
  mode has no offset, so those bits only make readings and app scans follow
  `shownIncludesPending`: bank apps usually show the balance less card payments not booked yet.

#### 7.5.2 The check

Inputs:

- The newest balance `b` at time `t`: the last balance line (§7.9.3). A balance that a source gave with a date
  and no time stands for the end of its day. Of the balances that sources reported on one day, one counts: a
  `closingBooked` or `statementClosing` row first, then `interimAvailable` or `expected`, then `apiBalance`,
  then `appScreen`, then `notification`. On a card with two PSD2 balances of opposite sign, the negative one.
- `K(t)`: the sum of W's paid transactions dated up to `t`, without currency conversion (as
  `watchTotalOfWalletNoConversion` sums), balance corrections included. For day balances
  (`closingBooked`, `statementClosing`), `t` is the end of that day; for readings and fetched
  balances, the minute they were true.

Steps:

1. **What to compare.** With no balance row, there is nothing to compare with. Otherwise Cashcaval carries `b`
   forward to now: the bank value is the expected balance `E` of §7.9.4, and the Cashcaval value is `K(now)`.
   Record Balance compares a value that isn't saved yet at its own time, with `balanceOf(b)` and `K(t)`.
2. **Difference.** `d0` = the bank value − the Cashcaval value. Below half a minor unit, or within the
   tolerance of amounts at the day's rate, the result is OK.
3. **Timing.** When what is too new for one of the two sides makes up `d0`, the result is Timing (Waiting,
   §7.9.4). Otherwise the steps below explain `d0` without the entries newer than `b`.
4. **Anchor.** Walk back day by day from `t` to the clean slate. `Bank(d)` is `balanceOf(b)` minus the
   external transactions that `b` includes and that were booked after `d` (booking date, else event
   date). The anchor is the latest `d` on which `Bank(d)` and `K(d)` agree. For the days up to a first
   balance whose source lists everything, it is that balance or the start of its line
   ([balance-checks.md](balance-checks.md) §5.7). Every balance row is also a direct checkpoint at its own time: a statement's closing balance (with §7.5.3), a booked
   balance, and a reading that agreed with Cashcaval when it was taken.
   - **Older than the first statement.** Without an anchor, and unless a clean slate has a balance, the first
     statement says what the bank had on the day before it: its closing balance without its rows. When that differs from `K`, this
     part of `d0` has no bank row that could explain it. It gets a line of its own, and the steps below explain
     the rest. The day on which the bank posted a row decides which part it belongs to, and the Cashcaval entry
     linked to it goes along: a payment of Nov 30 that the December statement posts on Dec 2 belongs to the rest.
5. **Candidates** after the anchor, each with its effect on `K`:
   - an unlinked external transaction `x` that no refund cancels out: `+x.amount` (adding it);
   - a Cashcaval entry of W that no external transaction links: minus its total (deleting it; a
     composite counts once, as one entry). Without a clean slate, an entry from before the first bank row or
     statement is none, because nothing says what the bank had then;
   - a linked pair whose amounts differ: `x.amount − total(k)`;
   - a pending entry of W (§7.4.1) that is due by 7 days after the end of the check, as far ahead as the
     matching looks (§7.4.2): `+amount` (marking it paid). An unlinked `x` that the engine proposes to pay
     it with makes one candidate with it, `+x.amount`, so that one payment isn't two explanations. Open
     then leads to `x`, whose page has the Mark Paid card.
6. **Smallest explanation.** The smallest set of up to 4 candidates whose effects sum to that rest. Sizes
   1 and 2 are searched directly, sizes 3 and 4 by meet-in-the-middle over pair sums keyed in minor
   units, over at most 150 candidates (the ones nearest to `t`).
   - One smallest set: "Most likely: …", with an action per item.
   - Two or three sets of the same size: state the amount and list the candidates without picking
     one. With more, so many combinations fit that none says anything, and the
     result is the same as none.
   - None: "No single change explains it", with "Ask AI" (EA-46).
   - When no complete source covers the days after the anchor, the card adds "Rows from
     notifications and scans may be missing."

Rows before the anchor have netted out and are never candidates.

#### 7.5.3 Statement checkpoints

A statement's closing balance holds the payments posted by its last day. Payments made before that
day and posted later are not in it, but Cashcaval has them. The checkpoint therefore compares the closing
balance with `K(end) − w`, where `w` is the sum of the Cashcaval transactions dated up to `end` that are
linked to external transactions awaiting a later statement (§7.7). A payment that the balance holds and
that a later refund cancels out has no Cashcaval transaction, so it is added to `K(end)`
([cancelled-pairs.md §3](cancelled-pairs.md#3-rules)). EA-42: `K(Nov 5)` is −1,332.20,
the three waiting payments sum to −71.50, and −1,332.20 − (−71.50) = −1,260.70, the closing balance.

### 7.6 Worked examples

All data is invented.

**Example 1: one purchase, three sources.** External account "Northbank card", linked to the Cashcaval
account "Card".

| Row | Source | Arrives | Values |
|---|---|---|---|
| N1 | Notification | Nov 3, 18:42 | "Card ••4821: 23.40 RON paid at ZIPRIDE*TRIP". Event Nov 3, 18:42 (time known); −23.40; merchant key `ZIPRIDE*TRIP`. Stored as pending, which the pages don't show |
| P1 | PSD2 | Nov 5 | `entry_reference` 771204, DBIT 23.40, `transaction_date` Nov 3, `booking_date` Nov 5, text "POS 03/11/2026 ZIPRIDE*TRIP AMSTERDAM NL". Merchant key `ZIPRIDE*TRIP` (country and city stripped); booked |
| S1 | Statement | Dec 2 | Line "03.11 05.11 ZIPRIDE*TRIP AMSTERDAM 23.40". Event Nov 3, booking Nov 5 |

- N1 founds E1 = `e-<N1>`. With "Add directly" and a rename rule that puts ZipRide in Transport, Cashcaval
  adds the transaction "ZipRide" −23.40 at 18:42 and records it as E1's decision. Without a known
  category, or with a suggested match, it asks, and E1 gets its decision from the answer.
- P1: E1 is the only candidate. Same direction, same amount, both true event dates on Nov 3,
  similarity 1.0, cost −3.0. P1 joins E1. E1 becomes booked, takes P1's amount, and keeps N1's event
  time.
- S1 joins E1 the same way. E1's sources: Notification, Bank, Statement.
- The rename rule `ZIPRIDE*` gives the display name "ZipRide". The Cashcaval transaction created from N1
  stays linked through E1's decision; the later rows add no second transaction.

**Example 2: two equal coffees.** Nov 4: notifications N2 (08:10) and N3 (08:55), both −9.50 at
CAFE LUNA. Nov 5: PSD2 rows P2 and P3, both −9.50, event date Nov 4.

- N2 founds E2. N3 cannot join E2, which already has a notification row, so it founds E3.
- P2 and P3 each fit E2 and E3 at the same cost (−3.0). The tie goes by row key and external key, so
  each joins a different one, and every device picks the same pairs.
- The user typed both coffees as "Café Luna", at 08:12 and 08:56. Each fits E2 and E3 at the same cost,
  so the closest times decide: 08:12 goes with E2 and 08:56 with E3. The competitors are identical, so
  both link automatically (§7.4.3), and neither is a conflict.
- A third "Café Luna" −9.50 in Cashcaval at 08:58 has no bank row left. E3, the closest in time, shows
  "Possible duplicate in Cashcaval" with the entries of 08:56 and 08:58. E2 shows nothing.
- If only one coffee had been typed, at 08:56, it would link to E3, and E2 would wait under Unmatched.
- If only P2 had come (the second payment declined), E3 would keep its notification row alone. Once a
  complete import covers Nov 9 (Nov 4 plus 5 days), E3 shows "Not confirmed by the bank".

**Example 3: foreign currency.** Nov 12, 19:05, notification N4: "Card ••4821: 12.00 EUR paid at
BOOKNOOK LISBOA". Its row has no RON amount and an original amount of −12.00 EUR. Nov 14, PSD2 row
P4: −61.18 RON, with text that holds "Amount, 12.00 EUR, Settlement amount, 61.18 RON, Rate,
5.0983". The bank's parser fills P4's original amount, −12.00 EUR.

- Rule 3b: the original amounts are equal. P4's event date is Nov 12, and the merchants agree. P4
  joins N4's external transaction, which takes −61.18 RON from P4 and 19:05 from N4.
- Without an original amount in P4, rule 3c applies: 12.00 EUR at the day's rate of 4.97 is 59.64
  RON, and 61.18 is 2.6 % above it, within 5 %. Similarity is 1.0, so the soft match holds.

**Example 4: a statement after a CSV export.** Account "Meridian Card".

- Oct 21: the user uploads a CSV export for Oct 6 – Oct 20. Import I1: 12 rows and 12 external
  transactions, all linked to Cashcaval transactions.
- Nov 8: the PDF statement for Oct 6 – Nov 5. Import I2: 28 rows, totals pass. The CSV and PDF line
  texts differ, so no `sourceRef` repeats. I2 deletes the 12 CSV rows (12 delete logs) and inserts 28.
- The 12 emptied external transactions wait. 12 of the new rows fit them and join them first, so
  their keys, links and decisions stay. The other 16 rows found new external transactions.
- Uploading the same PDF again finds the same 28 references with the same values. Nothing is
  written.

**Example 5: round amounts.** Account "Current".

| Cashcaval | External |
|---|---|
| T1 "Rent Ilinca" −1,500.00, Nov 1 | X1 −1,500.00, Nov 2, counterparty "ILINCA BRAD", note "november" |
| T2 "Car service" −1,500.00, Nov 2 | X2 −1,500.00, Nov 2, counterparty "AUTOFIX SERVICE SRL" |

Tokens: T1 {rent, ilinca}, T2 {car, service}, X1 {ilinca, brad, november}, X2 {autofix, service}.
SRL is a stop word. Similarity is the share of the smaller token set that the other set matches.

| Pair | Gap | Similarity | Cost |
|---|---|---|---|
| X1–T1 | −1 | 1/2 = 0.5 | 1 − 1.5 = −0.5 |
| X1–T2 | 0 | 0 | 0 |
| X2–T2 | 0 | 1/2 = 0.5 | −1.5 |
| X2–T1 | −1 | 0 | 1.0 |

- Pass 1 takes X2–T2 (−1.5), then X1–T1 (−0.5). On gaps alone, X1 and X2 tie for T2 at gap 0, and X1
  could have taken it.
- X2–T2 links automatically: the gap is 0 and similarity 0.5. X2's next candidate, T1, costs 1.0, and
  T2's other possible external transaction, X1, costs 0. Neither is below −1.5 + 1.0 = −0.5.
- X1–T1 becomes a suggestion: X1's other candidate, T2, costs 0, which is below −0.5 + 1.0 = 0.5. The
  card reads "same amount · 1 day apart · names partly agree".

**Example 6: interest and its tax.** Account "Savings". Cashcaval T3 "Interest" +8.50 on Nov 30.
External X3 +10.00 "INTEREST CREDIT" and X4 −1.50 "INTEREST TAX", both booked Nov 30 under one shared
reference.

- Pass 1 finds nothing equal to 8.50.
- Pass 3: X3 + X4 = 8.50. Mixed signs are allowed because both were booked on the same day, and the
  shared reference puts them first. The engine writes two match rows of kind `groupSuggested` with
  one `groupId`.
- The card reads "Interest +10.00 and Interest tax −1.50 make 'Interest' +8.50". "Link all" writes
  two `confirmed` decisions that point at T3.

**Example 7: balance.** Account "Northbank card". On Dec 14 at 14:02 the expected balance is
−1,284.60, and Cashcaval's card balance is −1,272.10, so `d0` = −12.50.

- Timing: the only unlinked external transaction of the last two days is X7 "Café Luna" −9.50 (Dec 13,
  pending). −9.50 is not −12.50, so this is not timing.
- Anchor: walking back, the two series last agree on Nov 30.
- Candidates after Nov 30: X5 "Card fee" −12.50 on Dec 1 (effect −12.50); X7 (effect −9.50); T5
  "Parking" −9.50 on Dec 13, in Cashcaval but unlinked (effect +9.50). X7 and T5 are a pass-1 suggestion
  whose names differ, not a link.
- The smallest set that explains −12.50 is {X5}. The card reads "Most likely: 'Card fee' −12.50 on
  Dec 1 is missing in Cashcaval", with Add. X7 and T5 stay under Suggested.

**Example 8: a card that shows available credit.** Account "Northbank card", mode `availableCredit`,
offsets {Jun 1, 2025: 3,000.00; Mar 1, 2026: 5,000.00}, `offsetAppliesTo` = {reading, appScreen,
interimAvailable}.

- Dec 14, 09:30, the user records 3,715.40 (EA-39). `offsetAt(Dec 14)` is 5,000.00, so the balance is
  3,715.40 − 5,000.00 = −1,284.60. `K(09:30)` is −1,272.10, so `d0` = −12.50, explained by X5 as in
  Example 7.
- At 18:00 a notification brings "Café Luna" −9.50, and Cashcaval adds it. The
  check carries the reading forward: −1,284.60 − 9.50 = −1,294.10 against `K(18:00)` = −1,281.60.
  The difference is still 12.50 and still X5.
- An older reading of Feb 10, 2026 typed as 1,840.00 used the limit of that day: 1,840.00 − 3,000.00
  = −1,160.00. When the user adds the limit change of Mar 1, that reading keeps its balance, because
  each value is converted with the amount in force on its own day.
- A PSD2 `closingBooked` balance of −1,096.40 for Nov 30 is not in `offsetAppliesTo`; it is the
  balance as it is.

**Example 9: payments after the statement's end.** Account "Meridian Card", posting delay D = 3 days
(learned: booking minus event was at most 3 days in 46 of the 48 last rows that had both dates).

- The Oct 6 – Nov 5 statement arrives on Nov 8. The scan of Nov 6 had seen "Café Luna" −12.00 (Nov
  5), "ZipRide" −18.20 (Nov 4) and "BookNook" −41.30 (Nov 3), each linked to a Cashcaval transaction. The
  statement lists none of them.
- Nov 5 is the period's last day, and each of these payments could post up to 3 days after it was
  made, past Nov 5. So all three are awaiting the next statement. Nothing is deleted, and their
  links stay.
- The checkpoint: `K(Nov 5)` = −1,332.20; the waiting payments sum to −71.50; −1,332.20 + 71.50 =
  −1,260.70, which equals the closing balance.
- The Nov 6 – Dec 5 statement lists ZipRide (posted Nov 6) and BookNook (posted Nov 6). Each row
  fits its waiting external transaction (booking minus event: 2 and 3 days, within D) and joins it.
- It does not list Café Luna. Its posting window, Nov 5 to Nov 8, lies inside the new statement's
  period, so the queue now shows "Not on the statements · Café Luna −12.00, Nov 5", with Merge with…,
  Delete and Keep.

### 7.7 Posting delay and statements

A statement lists the payments posted in its period, by posting (booking) date. A card payment
usually posts one to three days after it was made, so a payment from the period's last days often
appears only on the next statement.

**Posting delay D**, per account:

- the user's value (`postingDelayDays`), when set in EA-41;
- else the smallest whole number of days that covers 95 % of (booking − event) over the account's
  statement and PSD2 rows of the last 12 months that have both dates, clamped to 2–14;
- else 5, while fewer than 20 such rows exist.

D is computed on read from synced rows, so every device gets the same value.

A complete import comes from a complete source (§4). Imports of notifications and scans never count as
one, however many days they show, neither here nor in the balance check (§7.5).

**States**, computed on read like conflicts (§7.4.6), for an external transaction `x` with no
statement row and no booked PSD2 row, with event day `e`:

| State | Test | Shown as |
|---|---|---|
| Awaiting statement | A complete statement import has `e` inside its period, and its period ends before `e + D` | "◷ by <next statement's expected end>" in EA-42, and "Not on the statement yet · next one by <the same day>" in EA-23 |
| Not confirmed (conflict bit 1) | Complete imports, one after another without a gap, cover every day from `e` to `e + D`, and none has a row that fits `x` | "Not on the statements" (or "Not confirmed by the bank" when PSD2 covers it) in Conflicts |
| Neither | No complete source covers `e` yet | Nothing |

The next statement's end is the last one's end plus one month, the usual statement cycle.

**What this guarantees:**

- A statement import never deletes rows of other sources (§7.3), and never touches Cashcaval
  transactions. An awaiting external transaction keeps its links and decisions.
- The later statement's row joins the waiting external transaction through the normal merge (§7.2),
  whose date window uses D.
- The statement checkpoint leaves awaiting payments out of Cashcaval's side (§7.5.3).
- Only the conflict asks the user anything, and only after a statement that should have listed the
  payment did not.

### 7.8 Gemini requests and Prompt Preview

Where this section says Gemini, a model of OpenRouter can answer in its place when the user picks one
([ai-providers.md](ai-providers.md)).

Gemini is used in three places, each only when the user asks: a statement template (EA-10), a scan
template (EA-44), and suggestions for unmatched rows (EA-46). For these, Cashcaval never calls Gemini in the
background or on its own; every request starts from a button the user pressed in an "Ask AI"
sheet. The sheets that ask for the category of a bank row can also show a suggested one, which has rules of its own
([ai-categories.md](ai-categories.md)). Each uses the user's own key and asks for consent before its first use of that
kind (§11.2).

**One request object.** For each use, one builder returns an `AiRequest`:

```dart
// Everything a Gemini call sends. The Prompt Preview page and the send path both take this
// object, so the preview always shows what is sent.
class AiRequest {
  final String purpose; // "statementTemplate", "scanTemplate" or "reconcile"
  final String instructions; // the system instruction
  final List<String> data; // text parts: sample rows, rows to pair, context lines
  final List<AiAttachment> attachments; // name, MIME type, bytes; empty for scans
  final List<AiQuestion>? questions; // for a decision model, which gets them and the instructions
  final Map<String, Object?> responseSchema;
  final String model;
  final double temperature;
}
```

- `GeminiClient.encodeBody` is the only code that turns a request into an HTTP body. No builder writes
  JSON for the API itself. `GeminiClient.send` asks a text model, and `GeminiClient.decide` asks a decision
  model.
- **Two kinds of model.** A text model writes an answer (`generateContent`). A decision model answers
  yes/no questions, each with a probability, and writes nothing (`POST /v1beta/decisions`).
  The comparison of unmatched rows asks both, the others a text model. Each kind has its own model in the
  AI settings ([gemini-prompts.md](gemini-prompts.md) §3.1).
- A request for a text model takes its instructions from `aiPrompt(purpose)`. Each kind adds its
  built-in prompt to `builtInAiPrompts`, and the user can change it on the Gemini Prompts page
  ([gemini-prompts.md](gemini-prompts.md)). The questions of a decision request can't be edited, because
  their wording decides what a probability means.
- `askAi` (`widgets/askAiSheet.dart`) shows the sheet and sends the request while the sheet
  stays open. While Gemini works, the sheet shows a progress bar and Cancel, after 3 seconds the
  elapsed seconds, and after 15 seconds that Gemini is taking longer than usual. When Gemini
  refuses the request because its servers are overloaded, the sheet says so, counts down and sends it again
  ([ai-providers.md](ai-providers.md) §5.3). After an error, Cancel or Back it is as it was before Send, with the user's options and with the error in a card at the top, so Send tries the same
  request again. A swipe or a tap outside does nothing while a request runs. Cancelling closes
  the connection, and nothing of a late answer is kept. An answer that comes while another page covers
  the sheet, such as one that a notification opened, waits until the user is back on the sheet.
- **Prompt Preview** (EA-45) renders the same object in three sections: Instructions, Data (each
  text part as it will be sent) and Attachments (name, type, size and, for images, pixel size; "None"
  when empty). For a decision request the sections are Instructions and Questions: every question as it
  is sent, and under the questions that share them, what a yes and a no mean. The page scrolls; Copy
  copies all of it as plain text. The composite plan's receipt scan uses the same object, sheet and page.
- A test builds each kind of request, serialises it through the client's body encoder, and checks
  that every text part and attachment in the body appears in the preview, and nothing else.

**Scan templates** (EA-44):

- Data: the account's currency and up to 10 rows of the failing screen as text, headings and noise
  rows included. With "Mask Digits" on (default), each digit becomes another digit chosen by a
  seeded generator, so separators, signs and lengths stay; the sheet shows the masked rows, which are
  exactly what is sent. Merchant names and status words are not masked.
- Dates keep their month and year and get another day, and times become other times
  (`printedDates.dart`). A date with every digit changed, such as `91.66.3131`, looks like no date at
  all: Gemini leaves it out, or writes the month's name into the pattern. A day above 12 stays above 12,
  so Gemini still sees whether the day or the month comes first. When the real dates don't show it, the
  masked ones don't either.
- What the built-in rules read from each of these rows, as a data part of its own. The template needs a
  pattern only for what they read wrong or miss (§5.4).
- The answer: a template (a regex per field with named groups, number separators, sign words, void
  statuses, the heading shape) and Gemini's own parse of every sample row.
- Self-check: Cashcaval runs the template, with the built-in rules for the fields without a pattern, on the
  samples and compares with Gemini's parse field by field (dates by their printed text). The template must
  also read the same rows with the dates of each of the next twelve months, whose names can be longer or
  have no dot, and in a list without headings every payment that prints a date must get one. Gemini's own
  parse can miss the same dates, so the comparison alone doesn't show that. Cashcaval corrects small slips itself: it
  adds the group that a pattern lacks, makes the dot after a month name optional and lets the day in
  front of the name have one digit. The decimal separator comes from the amounts when they show it. A
  currency that Gemini's parse gives by its symbol or word ("lei"), and an amount without its decimal
  separator, count as agreeing. So does a row that Gemini calls noise and the template leaves out as unread,
  because neither is imported. Disagreeing rows go back once with both results ("repair"). A template
  that still disagrees is rejected. A template that passes is shown on the scan preview for the user to confirm, then
  stored per app package and app version with its samples.
- Later scans use it on-device. When the share of unparsed rows on transaction screens rises above
  20 % after an app version change, the preview offers to ask again with fresh samples.

**Statement templates** (EA-10): the data is the statement's text lines with their positions, with
digits masked as for scan templates (`digitMask.dart`); the answer is a text template (§7.1.3: a row
regex with named groups, the formats and the patterns of the totals), validated against a JSON
schema before it is used. The request carries up to 260 text rows, with the digits masked unless the user
turns "Mask Digits" off. Cashcaval runs the template on the real statement and corrects or completes what
the device can tell by itself (`statementTemplateChecks.dart`), without another request:

- **Order of day and month.** A template with the wrong order can still reproduce the totals. When the
  statement's dates allow only one order, because a number above 12 is no month, that order wins over
  Gemini's. So does the decimal separator that the amounts show.
- **Totals.** Gemini often leaves out a total that the statement prints. The device looks among the lines
  that are no transactions for the sum of the debits, the sum of the credits, and two balances that differ
  by the sum of all rows, and stores a pattern for each line it finds. Later statements are then checked
  too. A total that Gemini names and the rows miss still fails the check, unless the device finds the
  right line for that figure.
- **Unsigned amounts.** When only the other direction reproduces the totals, that direction wins.
- **Narrow row patterns.** Gemini's pattern can miss a deposit without a sign, a shop with a number in its
  name or an amount above a thousand. The device tries wider versions: any text as the description, then a
  sign that can be missing, then an amount of any digits and separators. One is used only when its rows
  reproduce the printed totals.
- **Recognise words.** A word copied from the masked text, such as "Bank400" for "Bank365", is replaced by
  what the statement prints there. A word with a date or an amount is left out.
- **Patterns for a total or the period** that can't be used are left out. The template works without them.

A template is rejected when its answer breaks the schema, when its row pattern or formats do not compile,
when the row pattern repeats a group that contains another unbounded repeat (`patternSafety.dart`; such a
regex can take exponential time), when the statement is not recognised by it, when it reads no rows, when
it would not read the same lines next month, and when the totals it reads disagree with the rows it
parsed. The first template is also sent back when no total checks both money in and money out and lines
with a date or an amount were left over. The user can use such a template anyway; the preview then says
that the totals are not verified. A second one that is no better is accepted as unchecked, because some
statements print no totals.

A rejected template gets one repair round: a second request, behind its own Ask AI confirmation, that
carries the previous template and a report of what was wrong (no figures from the statement) and the rows
that no pattern read, masked the same way. A template that is still rejected ends in "Send to the
Developers". The user confirms the preview of parsed rows before anything is stored.

Template requests use Gemini's default temperature of 1. Google advises against a lower one for Gemini 3
models, because they can then repeat themselves until the answer is cut off. All fields of the answer are
required, and a figure that the statement doesn't print is null.

**Suggestions for unmatched rows** (EA-46). A language model adds up badly and judges texts well, so the device calculates
and two models judge:

- **What the app works out first** (`reconcileFits.dart`). Amounts are compared in minor units.

  | Fit | Rule |
  |---|---|
  | Same amount | Whatever the days, since the wrong month is a common slip |
  | Opposite sign | At most 5 days apart |
  | Same digits in another order | At most 5 days apart |
  | Close amounts | At most 20% and 3 days apart, the closest 60. Two payments at one shop are left out (below) |
  | A sum of bank rows | Two or three rows within 10 days, up to eight rows with one text within 31 days, or a row and one that took a part of it back |
  | A sum of entries | Two to four entries within 3 days of the bank row, none of them a receipt |
  | Money back | An earlier purchase, or one to three items of one receipt, with exactly the amount. A transfer is no purchase |
  | Typed twice | Two entries with one amount: an unlinked one at most 3 days from a linked one, or two unlinked ones when the bank has fewer rows of that amount |
  | Another account | One amount, at most 12 days apart, in the same currency |
  | Cancelled payment | A bank row, and one to three of the other direction within 3 days that add up to it |
  | Passed through | The same, when another account has the other side of one of these rows within 5 days: a transfer of that amount between other accounts, or a bank row with the opposite amount. It goes along as evidence |
  | Between accounts | Bank rows of two accounts with opposite amounts, at most 3 days apart |
  | A link whose amounts differ | The link itself, one to three unlinked rows that make up the rest on either side, and an unlinked entry with exactly the bank's amount |

  A row that passed through by the evidence of a transfer is neither in another account, between two accounts nor money
  back, so those fits are left out, and so are the matcher's guesses about it: they take one half of the way for the whole.

  When the bank and the title name the same shop, their texts fit each other whatever the amounts are, so no model can
  tell one payment with a wrong amount from two payments. At a shop where the user pays often, which means that either
  side has another row of it within 14 days, two rows of different days are one payment only when a slip explains the
  difference (`isSlip`):

  - digits in another order, or one digit that is wrong, missing or too many;
  - a title's amount that is rounded, such as 45 for 44.60 or 50 for 48;
  - a tip that was left out: 5, 10, 12 or 15%, or at most 20% up to a round sum, a multiple of 5.

  The same goes for what the text model reports: the device leaves out such a pair without asking for a correction. A
  payment in another currency can have been typed at another rate, so any close amount counts for it. Two rows of one day
  also count with any close amount, because most payments are typed with their own day, and a fee, a discount or a part that
  came back can explain the difference. A payment with such a difference that was typed with another day gets no suggestion,
  and the user can still link the two by hand.

  Measured on 2026-12-30 with yes/no questions about 18 accounts with 198 planted mistakes, of which 108 had a difference
  that no slip explains: without the rule, 165 were found and 24 suggestions were wrong. With the rule, 164 were found and
  15 were wrong. Without the exception for one day, 122 were found and 10 were wrong.

  More than three rows without a text in common add up to anything by chance, so they are left out. Of the sums for one
  row, the three with the most alike texts and the closest days count. Rows with one amount and one text, such as bus
  tickets, can stand in for each other, so a sum takes those with the closest days. A search ends after 50,000 steps or
  300 sums, because it runs before the sheet opens. A fit that the user rejected before is left out.
- **Who judges what.** A decision model says for each fit how likely its rows belong together
  (`reconcileQuestions.dart`): at most 90 yes/no questions in one request, each with the rows and with what a yes and a no
  mean for its kind. A text model then holds a conversation about everything: it fetches rows, finds what no fit covers,
  and writes the advice.
  - The decision model settles the fits, whatever the text model reports about them. It answers every question, and the
    same one alike each time. A text model that has to report a whole list leaves some out, and others on the next run.
  - What the text model finds beyond the fits goes to the decision model too, in a second request.
  - Of two findings with one row, an exact fit counts before a close amount, then the likelier one, then the one with the
    closer days.
  - When the decision model doesn't answer, the text model judges the fits (`judge`, below). When the text model doesn't
    hand in a report, the question fails: a yes of the decision model alone is no suggestion.
  - Asking again asks neither model anything twice. The conversation goes on after its last turn. One with another text
    model, or after the rounds ran out, starts over with the answers of the decision model. With another decision model, the
    questions are asked again, and the conversation goes on.
  - Both models are of one provider: the decision model that the user picked on the sheet, or else the one of the AI
    settings, when it is of the text model's provider, and else that provider's default. The sheet names it with the number
    of questions, and Prompt Preview shows them all.
  - The questions name the user as the texts do, because the bank prints their name on money between their own accounts.

  Measured on 2026-12-28 on invented accounts that the questions weren't written for: Gemini Decision 2 found 70 of 72
  planted cases in six accounts, `respan/span-01-lite:free` 44 of 48 in four, with one wrong. Flash-Lite, asked about the
  same rows several times, found between 70% and all of them.
- **The conversation** (`reconcileConversation.dart`). The first message has, for each account, the period, how many rows
  each side has and what they add up to, the difference, the entries that are newer than the last balance, and by how much
  the bank's rows add up to more or less than its balances moved. A newer entry is still on its way to the bank, such as a
  card repayment that takes some working days, so the model is told to leave it alone. Then come the unlinked rows of both
  sides, the fits and the matcher's guesses. Each row has a short ID, its account, its date, its amount and its text (at
  most 80 characters). A side of a transfer also says where the money went. The keys of
  the database stay on the device. The model has three functions:
  - `get_transactions` returns rows of the bank, of the linked accounts, or of the others in the same currencies, by
    account, days, amount and text (`reconcileLookup.dart`). It reaches 12 months back. A receipt comes with its items and
    is also found by them, and an entry is also found by what the bank printed for it. One answer holds at most 100 rows
    and receipts, a conversation 400 rows on top of the first message.
  - `report` hands in the findings: the kind, the IDs, how the texts fit, and how sure the model is. It can add advice.
  - `judge` answers the app's question about what the report left out. It is asked only when no decision model answered.
- **Links in conflict** (§7.4.6). "Amounts differ" and "Group doesn't add up" are a part of the difference, so a finding
  can use their rows: to take the bank's amount, to complete the link with unlinked rows, or to give the bank row another
  entry. An entry keeps every bank row that it is linked to. A difference that the user accepted isn't asked about, but
  counts in the explanation. The other open conflicts go along as one line each, and a finding can't change them.
- **The check.** The device checks every finding: the rows exist and are unlinked or in conflict, the sums agree, a
  refund isn't more than the purchase, a cancelled payment and money that passed through come to nothing, a transfer isn't
  in Cashcaval yet, and no row is in two findings. The model has one kind for rows that
  add up to nothing, and the device tells a cancelled payment from money that passed through: only the second has its
  other side in another account. Without another side, rows with different names are no finding. The model hears what is wrong and corrects it. Without
  a decision model, the app then lists the fits whose rows no finding uses, at most 40, with what their rows say. The model
  answers with `judge`: yes or no for each line, and how sure it is. The device makes findings of the lines with a yes.
  Asked for another report instead, a model tends to repeat the first one. Close amounts are not asked about again.
- **The rounds.** A conversation has at most 6 requests, and usually takes 1 to 3. In the last two, Gemini can only report.
  When they run out or a request fails, the findings that passed the check count. A conversation without any report is an
  answer that can't be read, and so is one whose reports hold nothing that passed.
- **No code execution.** Gemini can run code of its own next to functions. With what the app works out, it found no more
  and used several times the tokens, because it types all rows into the code again in each round. The models of
  OpenRouter have no such tool.
- A finding below 50%, or one whose texts Gemini calls unrelated, gives no card.
- Hidden: names of people become placeholders ("Person 1"), and long numbers become other numbers. A
  person or a number has the same replacement in every row, so Gemini still sees which rows share one,
  and the request says that they are hidden.
  - The people are the counterparties of the bank rows that look like a person (§5.6, rows
    from people). A name with a word that banks print for their own business, such as "Term deposit principal", is none.
    The user's own name becomes "the user": it is on the rows that are linked to transfers between their accounts. Merchants and titles go as they are, because the pairing needs them. The words of a
    name are read together: two people who share a name keep their own placeholders, and the shared part
    alone becomes "Person 1 or Person 2" ("a person" when more than three share it). A nickname that is
    no part of the bank's name stays as it is, and Gemini can't tell whose it is.
  - A long number has 5 digits or more in a row, or 9 or more in groups with a single space or dash
    between them ("1234 5678 9012 3456", "0722-123-456"), so a date stays readable. `NumberMask`
    (`digitMask.dart`) draws the replacements from a random seed of the request that stays on the
    device, so nobody can undo them from the source code. Digit groups that the bank prints after a
    person's name are not part of the name: the mask covers them.
  - A leak check refuses to send while the text of a row holds a known person's name. It runs when the
    request is built and again in the send path.
  - The user can turn hiding off for a request with "Hide Names and Numbers". The texts then go out as
    they are, and the leak check doesn't run. The combinations stay the same.
- **Explaining the difference.** The bank's balance less Cashcaval's is the sum of the bank rows that
  Cashcaval lacks less the entries that the bank lacks, when everything else agrees. The device splits it
  into the duplicates, the wrong accounts, the bank rows left over and the entries left over, each with its
  effect on the balance (§7.5.2), and shows the rest as not explained. Wrong amounts, refunds, transfers and links
  that keep another amount are parts of their own, and so is what the bank's balances moved by without a row in its list. An entry dated after the last
  balance (§7.9.4) counts only when a suggestion uses it. Otherwise neither the difference nor the entries
  left over contain it.
- The suggestions are shown in EA-46 and kept on the device (§6.6). Confirming one writes the same
  decision as the queue's own action, with the note "Suggested by AI". Rejecting one stores its
  fingerprint (kind and the rows' keys), so the same suggestion is not shown again.

### 7.9 Accuracy: lines, sums, corrections and typed or deleted rows

#### 7.9.1 What counts

An external transaction counts in the lines, in Transactions ± and in Expected balance when it isn't
voided and has an amount:

| Row | Counts | Amount |
|---|---|---|
| Booked | Yes | Its amount |
| Pending at the bank, or reported only by a notification or the user | Yes | Its amount. A balance that leaves pending payments out may not hold it yet (§7.9.2) |
| Ignored | Yes: it did happen | Its amount |
| In another currency, no amount from the bank yet | Yes | The amount of the payment in another currency that it is linked to, else the original amount at the day's rate, marked "≈" |
| The same, and no rate is known | No | The line that would hold it is grey: "1 transaction has no amount in RON" |
| Voided by the bank, or deleted by the user (§7.9.6) | No | |

A sum that holds "≈" amounts shows "≈" too, and matches when it is within 5 % of those amounts, the
tolerance of a soft merge (§7.2.1). Any other sum matches when it agrees to the minor unit.

The search for an explanation and for the last match (§7.5.2) takes the amount of a linked row from the same table,
with the same tolerance. A row without a known rate is no candidate, and the walk back stops at it.

#### 7.9.2 Which rows a balance holds

`V(b)` is `balanceOf(b)` (§7.5.1), so every comparison uses the offset of the balance's own day.
`holds(b, x)`, for a balance `b` at time `t` and a row `x` that counts:

1. **By day.** A row of an earlier day is held, a row of a later day is not.
2. **On the day of `b`.** A booked closing or a statement's closing holds the whole day. A balance
   that the user typed at 00:00 is the start of its day and holds none of it. Otherwise a row with a time is held when its
   time is not after `t`.
3. **Not posted yet.** A statement's closing doesn't hold payments that wait for a later statement, and
   a balance without pending payments doesn't hold the ones that weren't booked by then. Those that only
   notifications or the user reported count as booked after the posting delay (`_notYetIn`, as in §7.5.1).
   A payment whose statement gives only the day it was made has no booking date. When the statement before that
   one had not closed yet on that day and doesn't list it, it posted after that statement closed, so that closing
   doesn't hold it (`_postedFrom`).
4. **Unsure rows.** The data can't place these, so they start on a default side:
   - a row of the same day without a time: held;
   - a row whose only date is its booking date, booked up to D days (§7.7) after `b`: not held. A day that the user gave
     it is a true date;
   - for a bank balance that came with a date and no time (stored as 00:00), every row of that day:
     held. Its line stands at the end of the day.

When a line doesn't match with the defaults, Cashcaval moves unsure rows to the other side: one, then
two, then three at a time, over at most 12 rows, the nearest to `t` first and then by key. The first
choice that matches is kept, and the next line starts from it. When none matches, the defaults stay and
the line is red. The first line after a clean slate also tries the unsure rows of the clean slate itself.

**Two clean slates without a balance in between** have no line that compares them. Once all lines are settled,
Cashcaval compares each such pair, the newest first: when `V` moved by something else than the rows between
them, it tries the unsure rows of the older one in the same way. Those of the newer one stay, so what comes
after the newest clean slate never changes because of an older one. A row that the newer one lacks came later
still, so the older one lacks it too.

**A clean slate taken from Cashcaval's balance** holds what Cashcaval had by then, and not what the bank had. A
row that is linked to an entry dated up to the clean slate is therefore held, whatever its own date: a payment
of Dec 12 that the bank's app lists on Dec 14 is already in the balance of Dec 12. Later lines hold such a row
too, as an unsure one. Rows without a link go by their date, as everywhere.

Every device gets the same result, because the rows, their order and the balances are synced.

#### 7.9.3 The status of a line

Lines are ordered by time, then by the priority of §7.5.2, then by key. Balances at the same moment make
one line; a clean slate wins, then the user's reading. For a line `b` and the line `p` before it:

```
gap(b) = (Σ x held by b − Σ x held by p) − (V(b) − V(p))
```

This is the gap where a source lists all of the bank's transactions between `p` and `b`. Elsewhere,
[balance-checks.md](balance-checks.md) §5.2 decides.

- `gap` = 0, or it is made up of payments that the bank books later ([balance-checks.md](balance-checks.md) §5.6): green.
  Otherwise red, with the gap as its amount: "−9.50" when the transactions come to 9.50
  more spent than the balance shows, "+9.50" when they come to 9.50 less.
- The number of transactions on the line is how many rows are held by one of `b` and `p` only.
- Without a line before it, or after a start without a balance, `p` is the last day on which the bank and Cashcaval agreed
  ([balance-checks.md](balance-checks.md) §5.7).
- Lines before the newest clean slate have no status.

#### 7.9.4 The numbers of the card

`b` is the last line of the list, unless that is a start without a balance. `s` is the newest clean
slate.

```
Expected balance  E = V(b) + Σ x not held by b
Transactions ±    T = V(s) + Σ x not held by s      (without a clean slate: Σ x)
Account           A = K(now)
Difference            E − A
```

When no source is complete since `b`, `E` also has the Cashcaval entries after it that nothing links, and nothing waits
([balance-checks.md](balance-checks.md) §5.3).

**The rule that ties the card to the list:** `T − E` is the sum of the gaps of the lines after `s`, up to
`b`. Rows after `b` are in both sums. Transactions ± is therefore amber exactly when the balances between the
clean slate and the last one have gaps that don't cancel out, and a new payment can't make it amber. Without a
clean slate, `T − E` also holds the money that was there before the first line. The examples below check it.

The first line, one that Cashcaval's transactions check, and one whose amounts aren't known add nothing to `T − E`. After a
start without a balance, `T` therefore begins at the first line after it. Without any balance, `T` is `K` at that
start plus the rows since.

**The later balance wins.** A bank balance of 14:02 counts over a reading of 09:30 on the same day, since
otherwise the card would start from an older balance than the list ends with. The order of §7.5.2 only decides between balances of the same moment, and which
reported balance of a day gets the line.

**Waiting.** `U` is the sum of the unlinked external transactions of the last 2 days (Timing, §7.5.2,
step 3). `N` is the sum of the Cashcaval entries dated after `b` that no external transaction links: no
balance could confirm them yet. When `E − A` equals `U`, `−N` or `U − N`, the result is waiting, and the
reason names the rows. Otherwise `E − A + N` is what is wrong. It is the amount that the sentence under the
card, the home page and the search for an explanation (§7.5.2) use, and those newer entries are never
candidates.

Every balance is carried forward to now, so what the user entered since then can't raise a false difference.

#### 7.9.5 The clean slate

- **Which one applies:** the one with the latest `reference_date`, whenever it was set. The others only keep
  their line and their correction. Saving one with a balance deletes the starts without a balance dated after
  it, each with a delete log. Everything below is worked out from the stored rows on each read, so
  deleting the newest brings the one before it back without any other step.
- **Which rows are before it:** the ones it holds.
- **The engine** leaves them out as candidates, also for a transfer with a row of another account. It takes none of their
  stored links away, so a clean slate set today keeps every automatic link, and the entry of such a link goes to no other
  row. Only a proposed transfer goes. The sure pairs among them are linked after that (below).
- **The queue** leaves them out of all four segments, and conflicts on them don't show. The badge counts
  leave them out too.
- **Adding directly and asking** (§5.4) are only for rows that the newest clean slate doesn't hold. The asks
  that wait (`newRowAsks.dart`) are checked against it like against a link. Rows that come back when a clean
  slate is deleted wait in the queue: Cashcaval neither adds them nor asks about them.
- **Cashcaval entries** before it are never candidates in the balance check. The matching window still
  reaches 12 days back, as today (§7.4.1).
- **A start without a balance** works its value back from the first line `f` after it: `V(s) = V(f) − Σ
  x held by f and not by s`. Without such a line it is `K` at that time. It is computed on read, so rows
  that arrive late don't turn the first line red. It has no correction.
- **In the future:** not possible. The time is capped at now.
- **Removing it** (EA-54, EA-67) turns it back into the balance that it is. "Clean slate from
  here" leaves the balance it starts from in place, so that one shows again, with its kind and its source. A
  clean slate whose amount the user typed keeps its row, its type and its amount, and only stops being a clean
  slate. The type tells which payments the amount holds, so the other lines stay as they are: one for the end of a
  day (`closingBooked`) still leaves out a payment of that day that the bank booked later, which a reading may
  hold. Only a payment of the balance's own day whose time isn't known can change sides, because the line of an
  ordinary balance places it and that of a clean slate leaves it to the next one. A clean slate taken from
  Cashcaval's own balance goes, because the bank never gave that. The balance still tells which rows came after
  the older clean slate (§7.9.2). Without it, a row without a time on that clean slate's day could go back before it and change the
  account, and a deletion (EA-54) says so when it does: "Card 930.00 → 950.00".

**What it holds of Cashcaval's entries.** The bank says when money moved, so for an entry `e` that is linked, `s` holds what
its external transactions before `s` paid: all of `e` when they are all before `s`, nothing when they are all after it, and
otherwise `e` without the amounts of the later ones. Any other entry counts by its own date, up to `s` (for a clean slate
at 00:00, before its day). A clean slate taken from Cashcaval's balance also holds the external transactions of an entry
dated up to it that the bank dates later, as long as that is no more than the posting delay `D` (§7.7) after the entry:
Cashcaval's balance had the payment, and the bank listed it late.

**The correction.** `s` has one when the user corrected the account to it. What the account lacks to be at `V(s)` is worked
out from the oldest clean slate with a balance to the newest:

```
l(s) = V(s) − Σ e held by s − Σ c(r) of every older clean slate r with a correction
```

- **With a correction**, `c(s) = l(s)`.
- **Without one**, `l(s)` is how far the account is from `s`. The check reports it as a difference from before `s` when
  the difference now, `E − A`, gets smaller without it, and proposes no other explanation for that part.
- **As in Cashcaval and without a correction**, `V(s)` is what Cashcaval's account holds: `Σ e held by s + Σ c(r)`. So
  `l(s)` is 0. Correct It on the line after it (EA-60) moves `V(s)` by that line's gap and makes the correction, and from
  then on `V(s)` is the stored amount.

With a correction, the account is `A = V(s) + Σ e not held by s`, which mirrors `T` above. Three things follow:

- An entry that `s` holds can be added, changed or deleted, and an older clean slate can be deleted, without
  moving the account's balance today.
- After a clean slate, Account and Transactions ± can only differ by what came after it.
- A payment that the user entered before `s` and that the bank hadn't booked by then counts after `s` as soon
  as its row links to it. Until the bank reports it, the correction covers it.

**When it is written.** At the end of a match run (§7.4.5), which already follows every import, sync, decision
and change of a transaction. The run writes a correction only when its amount changes by a minor unit or more,
and deletes one that comes to 0. A stored correction also follows `V(s)`, such as when the user changes the amount that
the bank's app adds (§5.7). It makes a new one only for the clean slates that the caller names
(`slateActions.dart`): the one that the user sets or corrects, and the others with a balance of the bank's that the account
agreed with before. The run that this write starts finds nothing to change, and devices with the same data come to the same
amounts. Cashcaval 7.3.0 made corrections after any edit. A device that still runs it can add one, which then counts as the
user's.

**Links before it.** After the passes, a match run also links the sure pairs among the rows that the clean slate holds and
that nothing links yet (`slateLinks.dart`). It uses passes 8 and 1 with the rule of §7.4.3 and the account's "Link
automatically", in every stretch that ends at a clean slate with a balance and that the user doesn't ignore (§7.9.9). A
start without a balance ends no such stretch, since nobody reviews what lies before it. A pair is linked only when all of
these hold as well:

- **Every clean slate holds the external transaction and the whole entry, or neither of the two.** The link moves an entry
  from its own date to the day of the bank's row (above). On one side of every clean slate, that changes neither what a
  clean slate lacks, and so no correction, nor the account's balance today.
- **The amounts agree in the account's own currency**, and the entry has no original amount in another one. The bank's
  amount settles such an entry ([transaction-currency.md §5.3](transaction-currency.md#53-settlement)), which can change
  what it holds.
- **No row after the clean slate got the entry in this run**, as a link or as a proposal. Those rows go first. They, and the
  rows of a stretch that the user ignores, also count when the pair has to be unique.

The run only adds links there. It takes none away and moves none, also when an entry changes later. What isn't sure stays
a proposal of the review (§7.9.9). Every device makes the same links from the same data, and one with Cashcaval 7.5.0 or
older, which makes none there, leaves them as they are. Two devices can link one entry to two rows, when each has a row
that the other one doesn't know yet. After a sync both links stay, and the review shows the conflict "Group doesn't add
up" (§7.4.6).

The run follows every edit, so it looks for entries of a fitting amount and day among what the balance check has read
already. It reads names and notes only of the few entries that fit.

**What must know about it.** The engine leaves balance corrections out already, unless `paired_transaction_fk`
links two of them as the legs of a transfer. The correction of a clean slate never has that link. Two clean
slates set in the same minute can look like an old transfer without a link, so the search for those
(`linkTransfersByTime`) skips the keys that start with `correction-`.

#### 7.9.6 Deleting rows

- **What a deletion writes.** The external transaction and its source rows stay. Its decision becomes `ignored` with the
  note `void`, without an entry, and `rejected_entry_refs` holds `deleted:<seconds>`, the time of the deletion. A row that
  Cashcaval up to 7.1.1 marked void has no such time, and the time of its decision stands in. The bank's rate leaves the
  Cashcaval transaction it was linked to, the bank's amount of a payment in another currency becomes an estimate again,
  and that entry is free for another row.
- **It counts nowhere.** The link state (`linkState.dart`) gives a deleted transaction the status `voided`, so the balance
  lines, the balance check, the matching days, the queue, the match run and the questions to the AI all skip it.
- **Reported again by the same source.** The row has the same reference, so the import updates it and the deletion stays.
- **Reported under another reference, or by another source.** The new row joins the deleted transaction by the usual
  rules (§7.2.1), as long as it is certainly the same payment. A pair of equal cost with a transaction that the user kept
  goes first. "Certainly" means both of these:
  - The dates are the same day. When one side knows only the booking date, that lies up to the posting delay after the
    payment.
  - Both merchants are known and agree. This doesn't apply to a row that takes the place of one that the same source no
    longer lists.
- **What the source no longer lists.** An import usually deletes such rows (§7.2.2). It keeps those of a deleted
  transaction, since the source may list them again. When a new row takes their place, such as the booked one of a
  pending payment, they go. The same holds for a booked row of the bank connection that is missing from a fetch of its days:
  the bank has given it another reference.
- **Consolidation** (§7.2.3) merges a deleted transaction with one that isn't deleted only when Cashcaval first saw that one
  after the deletion, the user didn't link it, and each of its rows is certainly the same payment. One that was in the
  list at the time is what the user kept, such as the other one of a payment that was listed twice. A scan with another
  name proves nothing here.
- **Removing an import** (EA-41) keeps the rows of deleted transactions, without their import.
- **Restore** takes the decision away, and the match run then treats the row as a new one.
- **A transaction that only the user inserted** goes with its rows, its match and its decision, with a delete log for the
  transaction and for each row. Nothing remembers it.
- **Sync.** The deletion travels with the decision, and the newer decision wins. A device with 7.6.2 or older
  counts the row in no balance and shows it struck through. When it deletes the row there, the row goes from all
  devices, and a source can bring it back.
- **One reference stored twice.** Two devices that import the same statement before they sync store each
  row twice, under one source and one `sourceRef`. The pair search skips them, because they share a
  source, and a later import updates only one of the two. Consolidation (§7.2.3) therefore first keeps one row
  per source and reference: the one seen first, then the one with the smaller key. The other row goes, with a
  delete log. When its external transaction is left empty, that one goes too, and its decision moves if the kept
  one has none. A deletion also moves when other rows are left, and wins over any decision but a link that the user made later. Equal purchases of one day are safe, because their references differ in `#n`.

#### 7.9.7 Rows typed by hand

- They have a true event date, and the time when the user gave one. Like a notification, the user
  doesn't say whether the bank booked the payment: the row is stored as pending until another source
  joins it, and no page shows a status for it. The pages and the balance check treat a payment that only
  the user, or the user and notifications, reported as they treat one that only notifications reported.
- `fits` applies with two changes: the merchants needn't agree when the amounts are equal and both dates
  are true and at most a day apart, and only a row that Cashcaval first saw after the typed one can join
  it. Nobody types a merchant the way a bank prints it. Money that comes in may arrive later than the day the user typed:
  a statement or the bank connection joins it up to 10 days after ([balance-checks.md](balance-checks.md) §5.6). Once
  another source has joined the typed row, further
  rows need a merchant that agrees with that source's.
- In the merged values (§7.2.4) they come last for the amount, the event date and the counterparty.
- They are not a complete source. One that the bank or the statements never list becomes "Not confirmed
  by the bank" in the queue (§7.7), with Merge with…, Delete and Keep.
- No rename rule is offered for a row that only the user reported: its name isn't a merchant text.

#### 7.9.8 Worked examples

All data is invented. Examples 10 to 13 use the card of Example 8: available credit, limit 5,000.00.

**Example 10: a payment reported twice.**

| When | Row or line | Amount | Balance | Status |
|---|---|---|---|---|
| Nov 30, 20:00 | Clean slate, app 3,903.60 | | −1,096.40 | |
| Dec 1 | Monthly card fee (bank) | −12.50 | | |
| Dec 1 | Streambox (bank) | −39.99 | | |
| Dec 3 | Phone bill (bank) | −38.81 | | |
| Dec 10, 08:00 | Reading, app 3,812.30 | | −1,187.70 | −91.30 moved, rows −91.30: green |
| Dec 12 | FreshMart (bank) | −64.00 | | |
| Dec 13, 18:42 | ZipRide | −23.40 | | |
| Dec 13, 20:40 | Bank, available 3,724.90 | | −1,275.10 | −87.40 moved, rows −87.40: green |
| Dec 14, 08:12 | Café Luna (notification) | −9.50 | | |
| Dec 14, 08:13 | Café Luna (notification) | −9.50 | | |
| Dec 14, 09:30 | Reading, app 3,715.40 | | −1,284.60 | −9.50 moved, rows −19.00: red, gap −9.50 |

The account is set to Review later, so the second Café Luna isn't in Cashcaval.

- `T` = −1,096.40 − 91.30 − 87.40 − 19.00 = −1,294.10, `E` = −1,284.60, `T − E` = −9.50, the one gap.
- The card fee is missing in Cashcaval, so `A` = −1,272.10 and Difference is 12.50. Both sums are amber.
- The sheet of the red line finds a row of −9.50 with a twin on the same day, and offers to delete it.
  Then `T` = −1,284.60 and the line is green. Difference stays 12.50 until the fee is added.

**Example 11: a clean slate on the red line.** In Example 10, the user sets a clean slate on the reading
of Dec 14 instead. The one of Nov 30 has no correction, because the account agreed then.

- The new one gets the correction −1,284.60 − (−1,272.10) = −12.50. `A` = `T` = `E` = −1,284.60: green. The
  lines before it have no status, and the queue is empty.
- At 19:00 ZipRide −18.00 arrives, and the user enters it: all three are −1,302.60.
- The user removes the clean slate of Nov 30: nothing changes, since the newer one applies.
- The user removes the clean slate of Dec 14 instead: its correction goes, and that of Nov 30 applies again.
  `T` = −1,312.10 with the gap of −9.50, `A` = −1,290.10, `E` = −1,302.60, Difference 12.50. The card fee and
  the second Café Luna are back in the queue.

**Example 12: a limit change that wasn't recorded.** Clean slate on Feb 28 at −1,160.00 (app 1,840.00,
limit 3,000.00). One row of −25.00 on Mar 1. Reading on Mar 2: app 3,815.00.

- With the limit of 5,000.00 from Mar 1, the balance is −1,185.00, and the line is green.
- Without it, 3,815.00 − 3,000.00 = 815.00. The gap is −2,000.00, a multiple of 100, so the sheet asks
  whether the limit changed.

**Example 13: newer than the balance.** After Example 10 is put right, `A` = `E` = −1,284.60. At 14:20
the user enters "Parking" −9.50, which no source has reported. `A` = −1,294.10, `E − A` = 9.50 = `−N`:
waiting, grey, "1 newer transaction". When the notification arrives, `E` = −1,294.10
and the card is green.

**Example 14: rows without a time.** Clean slate on Dec 4 at −200.00, readings on Dec 5, 12:00 (−240.00)
and Dec 6, 12:00 (−255.00). The bank lists −40.00 and −15.00 on Dec 5, without times.

- By default the first reading holds both: −40.00 moved, rows −55.00, gap −15.00. With the row of −15.00
  on the other side the gap is 0, so the line is green.
- The second line then holds that row: −15.00 moved, rows −15.00, green. Without the move, both lines
  would be red, by −15.00 and +15.00.

**Example 15: a statement, then a reading.** The statement of Example 9 closes at −1,260.70 on Nov 5,
and three payments of −71.50 in total wait for the next one. A reading on Nov 6, 10:00, gives −1,332.20.
The closing doesn't hold the three payments and the reading does: −71.50 moved, rows −71.50, green.

**Example 16: another currency.** Clean slate on Nov 12, 09:00, at −500.00. At 19:05 a notification
reports 12.00 EUR at BookNook, which is ≈ −59.64 at the day's rate of 4.97. A reading at 21:00 gives
−561.18. The gap is +1.54, within 5 % of 59.64 (2.98): green, with "≈". When the bank books −61.18, the
gap is 0.

**Example 17: a start without a balance.** The account starts on Nov 14. The first line after it is the bank's
closing of Nov 30, −1,096.40, which holds rows of −44.60 (Nov 14) and −30.00 (Nov 20). The clean slate's
value is −1,096.40 + 74.60 = −1,021.80. The line of Nov 30 matches when Cashcaval had as much at the start, or since a later
day on which both agreed.

**Example 18: a declined payment.** N1 "ZipRide" −23.40 at 18:40 was declined, N2 −23.40 at 18:42 went
through. The user deletes N1.

- N1 counts in no balance, on every synced device, and shows under the chip Deleted.
- The bank books P1 −23.40, which joins N2's external transaction.
- Had the user deleted N2 as well, P1 would join one of the two, and stay deleted.

**Example 19: typed first, reported later.** On Dec 11 at 18:10 the user inserts "Phone credit" −25.00.
On Dec 13 the bank lists "LUMEN PREPAID" −25.00 of Dec 11.

- Same amount, same day, first seen later: the row joins, although the names differ. The external
  transaction reads "Lumen Prepaid", with the badges By hand and Bank, and keeps 18:10.
- Had the bank's row been there first, the form would have shown it, and inserting anyway would keep two
  transactions.

**Example 20: a backlog.** Clean slate on Nov 1 at 2,650.00, when the account agreed. Since then the bank
listed payments of −400.00, −230.00 and −120.00 (Dec 2), and the user entered none of them. On Dec 14 the
bank shows 1,900.00 and Cashcaval 2,650.00.

- The user sets a clean slate at 1,900.00. Its correction is −750.00, the card is green, and the three
  payments leave the queue.
- On Dec 15 the user enters a new payment of −35.00: `A` = `T` = `E` = 1,865.00.
- They add the payment of Dec 2 with the clean slate in place. The correction becomes −630.00, and the
  account stays at 1,865.00.
- They remove the clean slate. The correction goes: `A` = 2,495.00, `T` = `E` = 1,865.00, Difference 630.00, and
  the two payments that are left return to the queue. Once both are added, the card is green again.

**Example 21: a year of data from Cashew.** On Dec 23 the user imports it, links the account from Dec 12, and
takes the balance of that day from Cashcaval: 2,145.30. It holds a ZipRide of −18.40, entered on Dec 12. Since
then the user entered −60.00 (Dec 13) and −35.50 (Dec 16). A scan of the bank's app back to Dec 11 reads
a balance of 1,830.80 and these rows since Dec 12: −60.00, ZipRide −18.40 (listed on Dec 14), −35.50, −120.00
(Dec 18) and −99.00 (Dec 20).

- The row of ZipRide links to the entry of Dec 12, so the clean slate holds it. The line of Dec 23: −314.50
  moved, four rows −314.50, green. Nothing is missing since Dec 12, and Dec 12 was right.
- `T` = `E` = 1,830.80, `A` = 2,049.80, Difference 219.00: the payments of Dec 18 and Dec 20, which wait under
  Unmatched. Once both are added, the card is green.
- Had Cashcaval been 50.00 too high on Dec 12, the scan would read 1,780.80 and the line would be red, "+50.00 •
  4 transactions • since Dec 12". When no row is missing, Correct it moves the clean slate to 2,095.30, with
  a correction of −50.00, and the line is green. Or the user finds the payment of 50.00 that was missing on Dec 3 and adds
  it: the clean slate goes to 2,095.30 with the account, without a correction, and the line is green too.
- Had the user chosen "I'll set it later", the start would be on Nov 23 without a balance. The scan doesn't reach back that
  far, so all of Cashcaval's transactions would check the line of Dec 23, and it would be red with "+219.00"
  ([balance-checks.md](balance-checks.md) §5.2). Setting the clean slate on Dec 12 afterwards gives the same numbers as above. Had they linked the
  account so late that the start fell on Dec 15, setting it on Dec 12 would remove that start.

**Example 22: the stretch between two clean slates.** The account of Example 10, with clean slates on Nov 30 at
−1,096.40 and on Dec 14, 09:30 at −1,284.60. The second one has a correction of −12.50.

- The card as of Dec 14 shows Account −1,272.10, the clean slate −1,284.60 and Transactions ± −1,294.10. The
  correction of −12.50 is explained by the card fee, and the line of Dec 14 is off by −9.50, a Café Luna that is
  there twice.
- The user adds the fee, which lands on Dec 1. Account becomes −1,284.60 and the correction 0.00, which deletes
  its transaction. The account today stays where it was.
- They delete the second Café Luna. All three numbers are −1,284.60, and the clean slate of Dec 14 can go without
  changing a balance.

**Example 23: money that moves after the clean slate.** A purchase of −100.00 on Dec 3, linked, and a clean slate on Dec 5
at 900.00, where the account is too. On Dec 28 the bank books a refund of 30.00.

- The user adds the refund, dated Dec 28, with its link to the purchase: `A` = `T` = `E` = 930.00.
- Had they dated it Dec 3, the clean slate would be off by 30.00 until the bank's row is linked. The row of Dec 28 says
  when the money came, so with the link everything matches again.
- Had they lowered the purchase to −70.00 instead and linked both rows to it, the clean slate would hold −100.00 of it.
- A fee of −2.00 that they add on Dec 3, and that the bank has no row for, takes the account to 928.00. The line of the
  clean slate says "Differs by 2.00". They delete the fee, and the line says "No correction".

**Example 24: installments.** A sofa of 600.00 is bought in 12 installments. The bank took 600.00 from the balance on the
purchase day, and lists "SOFA STORE 2/12" −50.00 on Dec 12. The line after it is red with −50.00.

- The user deletes the row. The line is green, and the days from the purchase on match again (§7.9.10).
- The next update reads the last 10 days, with the row in them. It stays deleted, also when the bank gives it another
  reference.
- "SOFA STORE 3/12" −50.00 of Jan 12 is another payment, and shows.

#### 7.9.9 The stretch before a clean slate

For a clean slate `s` with a balance, and `r`, the clean slate before it by time, or none:

- **What it holds:** the external transactions that `s` and every newer clean slate hold, and `r` doesn't. Each
  row is therefore in one stretch, or comes after the newest clean slate.
- **The check** is the one of §7.9.4 at the time of `s`, over the balances before `s`, the external transactions
  and the Cashcaval entries that `s` holds, and the corrections of the older clean slates. `s` itself counts as an
  ordinary balance, the last one. Nothing comes after it, and nothing waits (`U` = `N` = 0). Which rows `s` and the
  older clean slates hold comes from the check up to now (§7.9.2), so the corrections and the stretches agree on
  it. With true balances, adding every row therefore brings each correction to 0.
- **Its difference is what the account lacks:** `E − A = V(s) − (Σ e held by s + Σ c(r))` = `l(s)`, which is the
  correction when `s` has one.
- **From before the start.** When `r` has no balance, its value `V(r)` is worked back, and `l(s)` also covers
  `V(r) − Σ e held by r − Σ c(q)` over the clean slates `q` before `r`: what Cashcaval was off by when the account
  started. That part shows apart.
- **Explained** means that `T` = `E`, and that `l(s)` is 0 or exactly that part, or that `s` is off without a correction
  while the account is right now. It can be 0 while the part isn't:
  Cashcaval's own entries after the start make up for it. That is so for a new account whose opening balance is
  dated after the start. The card then leaves the part out.
- **The engine** looks at the rows of the stretch that nothing links when the page loads, with automatic links off
  and the entries that other rows link left out. Its proposals stay in memory. The sure pairs are links by then, because
  the match run makes them after each change (§7.9.5).

Nothing of a stretch is stored but its links, so there is nothing else to sync or migrate.

#### 7.9.10 The days that match

`MatchingDays` tells for each day `d` whether Cashcaval's account `K(d)` has the bank's balance `B(d)` at the end of it (EA-73).

- **The balance to go by**, `b`, is the last one of the day itself. A day without one goes by the first balance after it, and
  the days after the last balance go by that one. The balances are those of the lines, from the clean slate that applies on.
  A start without a balance isn't one of them.
- **The bank's side** is `B(d) = V(b) − Σ e held by b + Σ e dated up to d`. Which rows `b` holds comes from the check
  (§7.9.2), and the days are those that the list shows the rows under.
- **Cashcaval's side** is every paid entry up to the end of `d`. A linked or proposed pair counts on the bank's day on both
  sides, so two dates of one payment never make a difference. A row that nothing pairs is a difference.
- **They match** when the two differ by no more than the tolerance of the lines. While a balance waits for payments that the
  bank books later ([balance-checks.md](balance-checks.md) §5.6), its day doesn't match. A row without a known amount between
  `b` and `d` leaves the day without a match.
- **Where no source lists all of the bank's transactions**, entries that only Cashcaval has don't rule a day out, because the
  bank may have them too. They are then taken as the bank's. After the last balance of the day itself, or of all, such a
  match counts only when a later balance agrees with it as well.
- **The first day** that can match is the one after the clean slate. Without a clean slate that has a balance, it is the day of
  Cashcaval's first entry. Today and later days never match.

Both sides are added up once for all days, the first time that a list asks, and each day then takes two lookups. Nothing is
stored.

---

### 7.10 One result for every screen

The review queue, its counts, the match states of the list (EA-22), the balance card and the home sections all come from
one result per account, which the `ReviewStore` (`reviewStore.dart`) keeps. The stretch before a clean slate
(§7.9.9) has a result of its own. Screens watch the store and never load a queue themselves.

**A screen opens with the last result**, in its first frame. The store then checks whether it still holds, and the screen
changes only when it doesn't. The review page then moves to the segment that it would have opened on with the new result,
unless the user has touched it. The last results stay in memory after their screens close. On Android the store also
brings them up to date after each matching run (§7.4.5), with the stretch before each clean slate, so a queue is usually
ready before the user opens it.

**Nothing moves while it loads.** Right after a start of the app there is no last result. A part that then came late would
push the rows below it down, under the user's finger. So the page of an external account shows its name and a loading
bar until the store and the account's sources have answered, and then all of its sections at once. The home sections
stand among parts that show at once, so they keep a place: `RememberedSpace` (`widgets/util/rememberedSpace.dart`) stores
the height that a section had last, on the device, and is as high until the section comes. The other sections of Home and
its bar for overdue transactions keep their places in the same way. They are empty while they load and don't tell when
they have, so `RememberedSpace.untilFilled` holds the place until the section is as high as before. A section that comes
back lower gives up the rest after a moment, and one that stays empty after two seconds.

**A result is worked out again only when what it read has changed.** A write names the table that changed, not the
account. So a `ReadSession` (`recordedReads.dart`) records each query of the computation with a fingerprint of the rows
that it returned. After a change, the store makes the recorded queries that read one of the changed tables again. When
all of them return the same rows, the result stands. No list of what a queue depends on has to be kept up to date:
a new query in the computation is recorded like the others. Two rules follow from this:

- The computation depends only on its queries, the exchange rates, the settings and the time. A result with amounts in
  another currency is also worked out again when the rates in memory were replaced.
- The time counts slowly: a transaction of tomorrow joins the balance, and links leave Matched after 14 days. A result
  older than a minute is worked out again when a screen opens, and one older than an hour, or of another day, after any
  change.

Changes that arrive while the store works are looked at together afterwards. After an error, the next change makes it check
every result as a whole. Nothing tells the store of changes while no screen listens, so it checks as a whole then, too.

**Off the UI thread.** `runReads` (`backgroundReads.dart`) runs the checks and the computing. On Android it starts an
isolate that is connected to the isolate of the database, so neither the rows nor the computing pass through the UI
isolate, and the result arrives without a copy. The computation gets the exchange rates and the settings, because the
globals of the app are empty there. It only reads, and what it returns has to be plain data. Inside a database transaction
it runs in place, since the other isolate would wait for the transaction to end. The web app has one thread: there the
work runs in place and lets the page draw before each query.

## 8. Background work

### 8.1 When work happens

| Work | Trigger | How often | Conditions |
|---|---|---|---|
| PSD2 fetch, user present | App start or resume when the last fetch is over 30 minutes old; pull to refresh on the account or external account page; "Update now" | As the user acts | Sends PSU headers, so it does not count toward the bank's 4 a day |
| PSD2 fetch, background | WorkManager periodic work | Every 8 hours with 2 hours of flex, so at most 3 a day per bank | Network connected, battery not low. No PSU headers |
| PSD2 history fetch | Right after a consent | Once | Foreground, within the hour after the consent |
| Notification capture | `CashcavalNotificationListener` | Per notification | Native; keeps the last 100 of all apps, queues only allowed packages |
| Notification processing | App start and resume, and each notification while the app runs; a one-time job for what is left | Per notification; the job batches 10 seconds | §8.3 |
| API fetch, per service | App start when the last fetch is over an hour old; WorkManager every 12 hours | At most 2 background fetches a day | Network connected |
| Renewal reminders | Local notifications scheduled at `valid_until` minus 14, 7 and 1 days | 3 per consent | Rescheduled after each renewal, and cancelled when the source goes |
| Consolidation and matching | After imports and syncs | — | UI isolate; matching reads and computes in an isolate of its own (§7.10) |
| Statement upload, scan, readings, Gemini requests | User only | — | — |
| Statement file upload | Right after an import, then as for attachments ([storage.md](storage.md) §8) | Once per file | Network connected |

### 8.2 The Enable Banking budget

- PSD2 rules allow four unattended reads a day per account. Cashcaval fetches all
  linked accounts of one bank in one run and counts runs per bank and device in a rolling 24 hours.
  It allows at most 3 background runs, at least 6 hours apart, which leaves one read spare.
- A user-present fetch sends `Psu-Ip-Address`, `Psu-User-Agent`, `Psu-Accept-Language` and the other
  headers the bank lists: all of them or none. The IP comes from the IP echo on
  cashcaval.cvjd.me and is cached for 10 minutes. When the echo fails and the bank requires
  the IP, the fetch goes without PSU headers and counts as a background run.
- `ASPSP_RATE_LIMIT_EXCEEDED` stops fetches from that bank for 6 hours. The source detail says until
  when (EA-34).
- Incremental fetches use `strategy=default` with `date_from` set to the newest booked event date
  minus 10 days, and follow `continuation_key` until it runs out. Banks
  that refuse a `date_from` older than their history get it clamped.
- The fetch state lives in `externalFetchState` (§6.6), so only the fetching device counts.

### 8.3 Notification listener lifetime

- Cashcaval's own `CashcavalNotificationListener` (Kotlin) takes the place of the
  `notification_listener_service` plugin. Android binds the service while notification access is
  granted, whether or not the app runs, and binds it again after a reboot. It runs in the process `:services`, so that
  the app's own process can end ([../architecture.md](../architecture.md#processes-on-android)).
- The service declares the `conversations` and `ongoing` filter types as unsupported, so from
  Android 12 chat messages and ongoing notifications never reach it. Notification access itself is
  all or nothing: the system's grant dialog always says that the app can read every notification
  and act on them, and no read-only form of the permission exists.
- Every notification (except ongoing ones, group summaries and Cashcaval's own) joins the recent list:
  the last 100 of all apps together, with each app's label. Its package is then checked against the
  allow-list, which Dart writes. During a notification setup (§5.4)
  the last 50 per app are also kept as samples until the setup ends or 24 hours pass. For an allowed
  package the service stores {key, package, post time, title, text} in the queue (at most 500
  entries, 30 days) and in the per-app sample list, and logs the post for diagnostics (§5.4).
- Android doesn't repeat what came while the listener wasn't running, such as after a crash or during an update. When
  Android connects it again, the notifications of allowed packages that are still in the shade and were posted since the
  last one it received join the queue. The ones from before their package was allowed don't.
- After each queued notification, the service calls the app's process and starts it when needed. When the Flutter engine
  is attached (the app is open), an `EventChannel` tells Dart, which drains the queue at once.
- The call also enqueues a unique one-time WorkManager job (`CashcavalBackgroundWorker`) with a
  10-second delay, which batches bursts. Expedited work can't be delayed, so the job is ordinary
  work. It ends at once when the queue is empty. While the UI is in memory, the job has the UI drain the queue, because
  Android can freeze or end an app that the user has left. Otherwise it starts a Flutter engine without a UI at the Dart entry point
  `cashcavalBackgroundMain`,
  which drains the queue, parses, writes rows, merges and matches. It then adds the transactions of
  accounts set to "Add directly" and posts a notification for each row it asks about (EA-17); the
  sheet of EA-47 opens with the app. A notification that arrives while a job runs makes another one follow it.
- Dart acknowledges an entry last, once its row is in the database and the account's setting for new rows is applied.
  When the app ends in between, the entry comes again: its source reference (§7.1.2) finds the row that is there, and the
  setting is applied to a payment that has no link and no decision yet. So nothing is lost or doubled.
- Some vendors stop background services to save battery. The notification setup links to Android's
  battery optimisation settings and explains why.

### 8.4 One database writer at a time

Drift's streams do not see writes made through another isolate's connection. A background job
therefore works on the database only while no UI isolate runs. The activity sets a native flag when
it configures its Flutter engine and clears it when it cleans the engine up: the UI isolate lives as
long as the engine, also while the activity is stopped, and it drains the queue itself, when a job asks it to as well. The job
checks the flag before it opens the database and before each account's write. When the UI comes up
during a job, the job stops there and leaves the rest of the queue to the UI, which drains it on
start. Every connection waits up to 5 seconds for another connection's lock (`busy_timeout`), since
the app reads and writes through separate connections.

### 8.5 WorkManager and battery

- Periodic work runs at most every 15 minutes. Cashcaval asks for 8 and 12 hours.
- Doze and App Standby buckets defer jobs. In the rare and restricted buckets a job may run only once
  a day. Background fetching is best effort; the user-present fetch on app start covers the rest.
- The listener is event-driven and filters in native code. Nothing polls.
- A normal day costs at most 3 PSD2 runs per bank, 2 runs per API service and a few short
  notification jobs.
- Cashcaval's own worker (`androidx.work`) starts the engine without a UI, so no Flutter plugin is needed
  for it.
- iOS and web do no background fetching.

---

## 9. Interface with composite and linked transactions

Other documents cover composite transactions (one purchase split into items) and linked transactions
(refunds, cashback, reimbursements, deposits and deposit refunds). This section states only what
external accounts use from them.

1. **The mapping.** An external transaction maps to at most one Cashcaval entry, named by the composite
   plan's `CashcavalEntryRef`: a plain transaction (`transactionPk`) or a composite (`compositePk`).
   Several external transactions may map to the same entry (the group pass, §7.4.2). Matches and
   decisions store the ref as text, `t:<pk>` or `c:<pk>` (§6.2).
2. **From composite transactions** (`struct/compositeTransactions.dart`):
   - `resolveEntry(db, ref)`: the entry's date, account, total and display name, or null when it no
     longer exists. A composite's total is the sum of its items, transfer items included, or its
     locked total; it is what the account moved, so the engine compares it with the bank amount.
   - `entryRefOf(Transaction t)`: the composite when `t.compositeFk` is set, else the transaction.
     Candidates go through it, so items are never candidates on their own (§7.4.1).
   - The mapping-store callbacks (`entryCallbacks.dart`): `onSplit(transactionPk, compositePk)` rewrites
     every decision and match that names `t:<transactionPk>` to `c:<compositePk>`, rejected refs
     included; `onMerge(compositePk, transactionPk)` does the reverse; `onDeleted(ref)` runs the
     engine, and a decision that named the ref counts as `rejected` (§5.6). The
     rewrites are user actions, so they write decision rows in the same database transaction as the
     split or merge (§6.1, principle 2).
   - `combineIntoComposite(List<String> transactionPks)`: turns 2–4 transactions of one account into a
     composite and returns its ref. Split suggestions (pass 4) use it; the decision becomes
     `confirmed` with the ref. A transfer leg among them becomes a transfer item with its pair, which
     is the common case of a shared bill: the user's share as an expense item plus the friends'
     share as a transfer item to the pending reimbursements account.
   - "Split…" on an unmatched row opens the add page with the box of the items
     ([transaction-editor.md](transaction-editor.md) §3.8). Once the user saves, the decision becomes `created`. The
     composite gets `source = external` and the bank amount as its locked total.
3. **Transfer items and paired legs are mappable.** A transfer item belongs to its composite, so a
   bank row in the composite's account maps to the composite. Its paired leg is a plain transaction
   in the other account (no `composite_fk`), so an external account that mirrors that account, such
   as a Splitwise account linked to the pending reimbursements account, maps its row to the leg
   directly (`t:<legPk>`). The legs of a plain transfer map the same way, each in its own account.
4. **From linked transactions:** `addAsRefund(targetPk, {amount, date, walletPk, type})`, with `type`
   one of the linked plan's `TransactionLinkType` values: `refund`, `cashback` or `reimbursement`.
   - Refund suggestions (passes 7 and 13) call it with `refund`, or `cashback` when the row's kind hint says
     so. "Add as refund, cashback or reimbursement…" in Unmatched lets the user choose;
     `reimbursement` is only for third parties such as an employer or an insurer.
   - `targetPk` is one row: a plain transaction or one item of a composite, never the composite
     itself. When the matched purchase is a composite, the linked plan's picker asks which item.
   - The decision names the new linked row (`t:<pk>`), which is its own Cashcaval transaction and maps one
     to one.
   - Money from friends is never a link: it is a transfer from the pending reimbursements account
     (§5.6). Deposits need nothing: a deposit is a normal expense in a "Deposits" category and a
     deposit refund is income in it, so a bank row for either, such as a festival bar's card refund
     of a cup deposit, maps one to one to its own Cashcaval transaction.
5. **From historical exchange rates** (`struct/exchangeRateHistory.dart`):
   - `DatedRates.rateOn(day, from, to)` for soft FX merges (§7.2.1). Without it, the latest rate is
     used.
   - `applyStatementRate(transactionPk, StatementAmounts amounts)` stores the rate the bank applied
     on the Cashcaval transaction as a fixed rate with origin `statement`. `StatementAmounts` holds
     `bookedAmount` (signed, account currency), `originalAmount` (signed) and `originalCurrency`
     (lower-case code). Cashcaval calls it when a mapping is confirmed, created or made automatically,
     and again when the merged amounts of a mapped external transaction change, such as a booked row
     replacing a pending one. It passes amounts only when both come from a statement, a booked bank
     row or an API row; pending rows, notifications and scans can still change, so they never set a
     rate. For a composite entry (`c:<pk>`) it passes any one item, since the rate is shared.
   - The result is one of `written`, `unchanged`, `keptUserRate` (a rate the user set is never
     overwritten), `notApplicable` (same currency, a zero amount or differing signs) and
     `implausible` (more than 10 % from the day's rate; nothing is written). A newer statement rate
     replaces an older one.
   - `implausible` shows as a note on the match's card in the review queue and under In Cashcaval in
     EA-23: "The bank's rate is more than 10 % from the day's rate, so Cashcaval didn't store it." Both
     compute it on read with the same check, so nothing is stored for it.
   - That holds for receipts and transfers. An ordinary payment gets the original amount instead of the rate alone
     ([transaction-currency.md §5.8](transaction-currency.md#58-an-original-amount-from-a-statement)), and the call returns
     `asOriginalAmount`.
   - A transaction in another currency has no statement rate. It takes the bank's amount, and its rate follows
     ([transaction-currency.md](transaction-currency.md#53-settlement)).
   - `clearStatementRate(transactionPk)` runs when a mapping is removed (Undo, Change, Unlink,
     unlinking the account or the source); it leaves a rate the user set.
6. **Transfers** between two linked accounts map leg by leg: each external transaction maps to the leg
   in its own wallet. `paired_transaction_fk` stays as it is.

---

## 10. Code and tests

Code paths are relative to `budget/lib/` and tests to `budget/`. A file named without
a folder is in `struct/external/` or `pages/external/`, and Kotlin files are in the Android app's package.

| Part | Code | Tests |
|---|---|---|
| EA1 Data model | `database/externalTables.dart`, `database/externalEnums.dart`, `database/externalAccountsDao.dart`, `externalExport.dart` | `test/external_dao_test.dart`, `test/external_backup_test.dart`, `test/migration_test.dart`, `test/cashew_export_test.dart` |
| EA2 Merge engine | `struct/merchantNames.dart`, `parsedRow.dart`, `merge.dart`, `replacement.dart`, `externalImporter.dart` | `test/external_merge_test.dart`, `test/external_consolidation_test.dart` |
| EA3 Statement upload (CSV and XLSX), statement files | `struct/csvParsing.dart`, `statementTableParser.dart`, `xlsxRows.dart`, `statementTotals.dart`, `statementImport.dart`, `statementFiles.dart`; `statementUploadPage.dart`, `statementColumnsPage.dart`, `statementPreviewPage.dart`, `statementSourcePage.dart` | `test/statement_table_test.dart`, `test/statement_files_test.dart`, `test/statement_upload_test.dart`, `test/statement_preview_test.dart` |
| EA3 The external account screens | `externalAccountsPage.dart`, `externalAccountPage.dart`, `externalAccountCards.dart`, `linkExternalAccountSheet.dart`, `addSourceSheet.dart`, `externalTransactionsPage.dart`, `externalTransactionPage.dart`, `unlinkSheets.dart` | `test/external_accounts_pages_test.dart`, `test/external_link_flow_test.dart`, `test/external_transactions_page_test.dart`, `test/external_unlink_test.dart` |
| EA3 The home section (EA-58) | `pages/homePage/homePageExternalAccounts.dart`, `pages/homePage/homeExternalData.dart` (one load for this section and the review queue's), `accountOrder.dart`, `widgets/accountCard.dart` (the card shared with the accounts), `struct/homeLayoutDefaults.dart` | `test/home_external_accounts_test.dart`, `test/home_layout_update_test.dart` |
| EA4 PDF statements and saved passwords | `pdfText.dart`, `pdfiumText.dart`, `issuers/`, `statementPasswords.dart`; `statementPasswordSheet.dart` | `test/statement_pdf_parsers_test.dart`, `test/statement_pdf_import_test.dart`, `test/statement_pdfium_test.dart`, `test/statement_passwords_test.dart`, `test/statement_password_sheet_test.dart` |
| EA5 Matching | `matching.dart`, `matchRunner.dart`, `entryNet.dart`, `links.dart`, `linkState.dart`, `decisions.dart`, `entryCallbacks.dart`, `postingDelay.dart`, `statementRates.dart`, `settlement.dart` | `test/external_matching_test.dart`, `test/pending_entry_matching_test.dart`, `test/net_matching_test.dart`, `test/external_match_runner_test.dart`, `test/posting_delay_test.dart`, `test/statement_rates_test.dart` |
| EA5 The review queue | `reviewQueue.dart`, `duePayments.dart`, `openAmount.dart`; `reviewQueuePage.dart`, `reviewActions.dart`, `addFromExternal.dart`, `awaitingStatementPage.dart`, `pages/homePage/homePageReviewQueue.dart`, `widgets/externalMatchCard.dart` | `test/review_queue_test.dart`, `test/review_queue_queries_test.dart`, `test/review_others_test.dart`, `test/add_from_external_test.dart`, `test/pending_entry_links_test.dart`, `test/pending_entry_reach_test.dart`, `test/due_payments_test.dart`, `test/entry_ranking_test.dart`, `test/home_review_queue_test.dart` |
| EA5 The bank box of the transaction page (EA-30) | `bankChoice.dart`, `decisions.dart` (`linkChosen`, `keepAutomaticLinks`); `widgets/externalTransactionChip.dart`, `widgets/legBankBox.dart`, `widgets/linkChip.dart`, `widgets/bankRowPicker.dart`, `widgets/pageBankLinks.dart`, `widgets/bankChoice.dart` | `test/bank_box_test.dart`, `test/leg_bank_box_test.dart`, `test/external_transaction_chip_test.dart`, `test/link_from_entry_test.dart`, `test/split_links_test.dart` |
| EA5 The link in transaction lists | `linkState.dart` (`watchLinkedEntries`); `widgets/watchAllWallets.dart`, `widgets/transactionEntry/transactionEntryTag.dart` (`AccountTag`), `widgets/transactionEntry/compositeRows.dart` | `test/linked_icon_test.dart` |
| EA6 Balance check, offsets and readings | `reconcile.dart`; `widgets/balanceCheckCard.dart`, `shownBalancePage.dart`, `balanceForm.dart`, `recordBalanceSheet.dart`, `balanceHistoryPage.dart` | `test/reconcile_test.dart`, `test/record_balance_test.dart`, `test/balance_form_test.dart` |
| EA7 Notifications | `notificationSource.dart`, `notificationRuntime.dart`, `newRowAsks.dart`, `notificationFailures.dart`, `notificationDiagnostics.dart`, `notificationDiagnosticsBundle.dart`, `struct/backgroundJobs.dart`; `notificationSetupPage.dart`, `notificationSourcePage.dart`, `newRowPrompt.dart`; the templates are in [notification-templates.md](notification-templates.md); `CashcavalNotificationListener.kt`, `NotificationIntake.kt`, `NotificationStore.kt`, `CashcavalNotifications.kt`, `NotificationDiagnostics.kt`, `CashcavalBackgroundWorker.kt` | `test/notification_source_test.dart`, `test/notification_runtime_test.dart`, `test/notification_pages_test.dart`, `test/new_row_prompt_test.dart`; `NotificationStoreTest.kt`, `ProcessesTest.kt` |
| EA8 Enable Banking | `enableBanking/`; `enableBankingSetupPage.dart`, `bankConsentPage.dart`, `bankAccountsMappingPage.dart`, `bankAccountPicker.dart`, `bankSourcePage.dart`; `KeystoreSigner.kt`; the callback page and the IP echo in `server/cashcaval-site/` | `test/enable_banking_client_test.dart`, `test/enable_banking_fetch_test.dart`, `test/psd2_rows_test.dart`, `test/bank_pages_test.dart`, `test/bank_login_test.dart` |
| EA9a Gemini templates for PDF statements | `statementTextTemplate.dart`, `statementTemplateSession.dart`, `statementTemplateChecks.dart`, `printedDates.dart`, `patternSafety.dart`, `struct/ai/digitMask.dart`, `struct/ai/schemaValidator.dart`; `statementTemplateFlow.dart` | `test/statement_template_test.dart`, `test/statement_template_flow_test.dart`, `test/printed_dates_test.dart`, `test/pattern_safety_test.dart` |
| EA9a Sending a file to the developers ([../diagnostics.md](../diagnostics.md)) | `struct/diagnostics/`, `widgets/diagnosticsSheet.dart`, `statementDiagnostics.dart` | `test/diagnostics_envelope_test.dart`, `test/diagnostics_sheet_test.dart` |
| EA9b App scan | `scan/`, `scannedDays.dart`, `struct/dateWords.dart`, `struct/recognizedLanguages.dart`; `recognizedLanguagesSetting.dart`, `scanSourcePage.dart`, `scanPreviewPage.dart`, `scanTemplateFlow.dart`, `scanTemplateEditorPage.dart`, `scanTemplateEditing.dart` (the editor on a source's saved scans), `scanDiagnosticsPage.dart`, `scanScreensPage.dart`; `CashcavalScanService.kt`, `ScanLink.kt`, `CashcavalScanBridge.kt` | `test/scan_classifier_test.dart`, `test/scan_aligner_test.dart`, `test/scan_run_test.dart`, `test/scan_import_test.dart`, `test/scan_pages_test.dart`, `test/scan_diagnostics_test.dart`, `test/scan_template_test.dart`, `test/scan_template_session_test.dart`, `test/scan_template_flow_test.dart`, `test/scan_template_editor_test.dart`, `test/scan_screen_tree_test.dart`, `test/scan_screens_page_test.dart`, `test/scan_statement_import_test.dart`, `test/scanned_days_test.dart`, `test/scan_bank_duplicates_test.dart` |
| EA10 Gemini reconciliation | `reconcilePairs.dart`, `aiReconcile.dart`, `aiSuggestionStore.dart`, `aiSuggestionActions.dart`, `aiReconcileDiagnostics.dart`, `reconcileFits.dart`, `reconcileLookup.dart`, `reconcileQuestions.dart`, `reconcileConversation.dart`; `aiReconcileFlow.dart`, `aiSuggestionsPage.dart`, `aiSuggestionsEntry.dart` | `test/reconcile_fits_test.dart`, `test/reconcile_conversation_test.dart`, `test/reconcile_pairs_test.dart`, `test/ai_reconcile_test.dart`, `test/ai_suggestions_page_test.dart` |
| EA12, EA13 The balance card and the balance lines | `balanceLines.dart`, `cashcavalLines.dart`, `completeDays.dart`, `reconcile.dart`; `widgets/balanceNumbersCard.dart`, `widgets/balanceCheckCard.dart`, `balanceLineRow.dart`, `externalTransactionsPage.dart`, `balanceHistoryPage.dart` | `test/balance_lines_test.dart`, `test/reconcile_test.dart`, `test/balance_card_test.dart`, `test/record_balance_test.dart` |
| EA14 Deleting | `deletion.dart`, `externalImporter.dart` (rows stored twice), `deletedRows.dart`, `decisions.dart` (`markDeleted`, `restoreDeleted`); `deleteExternalSheet.dart`, `reviewSelectionBar.dart`, `externalTransactionsPage.dart` | `test/external_delete_test.dart`, `test/external_delete_stays_test.dart`, `test/external_delete_sync_test.dart`, `test/external_delete_sheet_test.dart`, `test/external_consolidation_test.dart` |
| Merging by hand (EA-71) | `manualMerge.dart`, `pickedTexts.dart`, `merge.dart` (`fitsAnyRow`, `PickedTexts`), `externalImporter.dart` (`mergeByHand`, `splitByHand`); `mergeExternalsSheet.dart`, `splitSourcesSheet.dart`, `reviewSelectionBar.dart` | `test/external_manual_merge_test.dart`, `test/external_manual_merge_sync_test.dart`, `test/external_merge_sheet_test.dart` |
| EA15 Inserting by hand | `typedRows.dart`, `externalImporter.dart` (`insertTyped`, `updateTyped`), `merge.dart` (what a typed row joins); `typedTransactionSheet.dart`, `externalTransactionsPage.dart`, `balanceLineRow.dart`, `externalTransactionPage.dart` | `test/external_typed_test.dart`, `test/external_typed_sheet_test.dart`, `test/external_backup_test.dart`, `test/cashew_export_test.dart` |
| Editing (EA-72) | `editExternal.dart`, `editedValues.dart`, `merge.dart` (`withEdits`, `readings`), `externalImporter.dart`; `typedTransactionSheet.dart`, `externalTransactionPage.dart`, `reviewActions.dart` | `test/external_edit_test.dart`, `test/external_edit_sync_test.dart`, `test/external_edit_sheet_test.dart` |
| EA16 Clean slates | `slateKeys.dart`, `cleanSlates.dart` (corrections, previews, how far a scan must go), `balanceLines.dart`, `reconcile.dart`, `matchRunner.dart`, `reviewQueue.dart`; `cleanSlateSheet.dart`, `balanceLineRow.dart`, `linkExternalAccountSheet.dart`, `balanceHistoryPage.dart`, `scanSourcePage.dart`, `scanPreviewPage.dart` | `test/clean_slate_test.dart`, `test/clean_slate_database_test.dart`, `test/clean_slate_sheet_test.dart`, `test/external_accounts_pages_test.dart`, `test/migration_test.dart` |
| Days that match (EA-73) | `matchingDays.dart`, `reconcile.dart`; `matchingDay.dart`, `cleanSlateSheet.dart`, `externalTransactionsPage.dart`, `widgets/dateDivider.dart` | `test/matching_days_test.dart`, `test/matching_day_flags_test.dart` |
| EA17 The introduction, and the review before a clean slate | `slateStretch.dart`, `slateLinks.dart`, `slateHints.dart`, `reviewQueue.dart` (`loadStretchQueue`), `matchRunner.dart` (`proposalsFor`), `balanceLines.dart`, `reconcile.dart`; `slateIntroSheet.dart`, `slateReview.dart`, `reviewQueuePage.dart`, `externalTransactionsPage.dart`, `widgets/balanceNumbersCard.dart`, `widgets/balanceCheckCard.dart` | `test/slate_stretch_test.dart`, `test/slate_stretch_queue_test.dart`, `test/slate_links_test.dart`, `test/slate_links_sync_test.dart`, `test/slate_review_test.dart` |
| EA11 Other APIs | Not built. §5.4 describes the adapter; the first service also needs the pages of EA-43 and EA-20 and the API fetch of §8.1 | — |

- **PDF text.** Text that a PDF draws several times over itself counts once, and a glyph taller than two
  lines joins one row without merging them.
- **EA-51, EA-54, EA-57 and EA-61 depart from their mockups.** What a clean slate does shows as labels and values
  instead of sentences (§5.11). BC-04 to BC-06 of [balance-checks.md](balance-checks.md) replace EA-39, EA-51 and EA-61. EA-56 isn't built: the link sheet doesn't ask for a clean slate.
- **EA-62, EA-65 and EA-66 depart from their mockups.** The drawn list in EA-62 has the newest transaction on top,
  like the list of external transactions. The rows under Unmatched look as in EA-25, and a tap opens their
  actions.
- **EA-67 departs from its mockup.** Remove clean slate has no line under it. The sheet that asks says what follows.
- **EA-58 has no mockup.** It copies the row of accounts on the home page, and both are built from the same
  widgets.
- **EA-68 to EA-73 have no mockup.** They are built from the app's sheets, chips and rows.
- **The mockups show shadow accounts with names of their own**, and EA-03 has a Name field. The screens show the name of the
  Cashcaval account (§4), so a line that names both, such as "compared with Card" in EA-05, is left out.
- **EA-08 departs from its mockup.** It has the counts and the rows of the scan's preview (EA-19), built from the
  same widgets (`importPreview.dart`), instead of a match with Cashcaval on each row.
- **EA-46 departs from its mockup.** It has cards for payments entered in parts and for refunds, which the mockup doesn't
  show. Its footer has no "See prompt" link, because the request is not kept
  after the sheet and the preview open before it is sent; the page offers "Ask AI again" instead. The
  cards for a duplicate and a row in the wrong account use the layout of the link card. A card gives how
  sure Gemini is in place of a reason in Gemini's words, the explanation of the difference is a list of
  sums that Cashcaval works out, and the bank rows left over share one card that opens the review queue
  instead of a card each.
- **"Send to the Developers" after a reconciliation** is offered with the error when the answer was not
  readable. The latest request of each account is kept in memory only, so the offer ends with the app
  session.

---

## 11. Privacy and security

### 11.1 What leaves the device

| Data | Goes to | When |
|---|---|---|
| The database, external tables and raw payloads included | The user's own Google Drive appDataFolder | Sync and backups, as for all Cashcaval data |
| Signed requests; account and transaction data in the answers | `api.enablebanking.com`, which relays to the bank | PSD2 fetches |
| The phone's public IP address | The IP echo on cashcaval.cvjd.me | User-present PSD2 fetches. The server keeps no access log for that path |
| `code` and `state` | cashcaval.cvjd.me/eb/callback, in the URL | Once per consent. Useless without the key |
| API keys, and the answers | Each service's API (Splitwise, a broker) | API fetches |
| Statement files, original or without their password, when the user keeps them | The user's own storage, folder `Statements/<account>` in the folder of Cashcaval: Google Drive with the `drive.file` scope that attachments use, or the server that the user connected | After each import |
| A statement's transaction table, sample scan rows as text (digits masked by default), unmatched rows with their dates, amounts and texts, and the rows that Gemini asks for (pseudonymised) | Gemini, with the user's key | Only when the user asks, after consent for that use, and after the dialog showed what goes out |
| A reconciliation request whose answer could not be read, as sent (pseudonymised, digits masked), with Gemini's answer and a report, encrypted to the developers' public key | The developers, by email or as a file, as above | Only through the same sheet, which says that people and automated tools may read it |
| The log of the phone's notification sources: the full text of the chosen apps' notifications, what the app did with them, and the linked transactions, encrypted to the developers' public key | The developers, by email or as a file, as above | Only through the same sheet, from the source page |
| A statement that did not parse, in plain text, with the extracted text, its layout and a report, encrypted to the developers' public key | The developers, by email (cashcaval@cvjd.me) or as a file the user passes on | Only when the user ticks the confirmation in the "Send to the Developers" sheet and taps Send or Save ([../diagnostics.md](../diagnostics.md)) |
| The title of a bank row without a known category, its rounded amount, and what the user's categories are like ([ai-categories.md](ai-categories.md) §5.4) | The provider of the decision model, with the user's key | When a sheet asks for its category, only with Category Suggestions turned on |

Nothing goes to a Cashcaval server, because there is none.

### 11.2 Gemini

Requests can also go to OpenRouter, with the same rules and a consent of its own
([ai-providers.md](ai-providers.md) §5.4). This section describes Gemini.

- Only with the user's own key, kept in secure storage.
- The text model is `gemini-flash-lite-latest` and the decision model is `gemini-decision-2`, unless the
  user picks others in AI settings, or for one request on the Ask AI sheet (the suggested ones,
  the models listed for their key, or a typed ID; [gemini-prompts.md](gemini-prompts.md) §3.1). The free
  tier allows Flash-Lite hundreds of requests a day and Flash about twenty. For a decision model the limit
  that counts is 50,000 tokens a minute.
- A statement leaves the device only through a sheet that shows what goes out: to Gemini through the Ask
  AI sheet, to the developers through the "Send to the Developers" sheet. The second one says
  that the statement goes without its password and without protection of its content, that a person
  reads it, and that nothing is sent automatically.
- Only on request: every call starts from the user's tap in an Ask AI sheet. Nothing runs in the
  background, after a sync, or on a schedule (§7.8). The exception is a suggested category
  ([ai-categories.md](ai-categories.md)), which is asked for while a sheet or a page waits for one, once the user turned
  that on.
- Consent per kind of use (statement template, statement rows, scan template, comparing unmatched rows), asked before the first call of that kind (EA-10, EA-44). The dialog says what is
  sent, and that on the unpaid tier Google may use inputs and outputs to improve its products, and
  Google's human reviewers may read them. Google's terms say "human reviewers";
  they don't say these are only Google employees, so Cashcaval's wording doesn't either. Consent is kept
  per device and can be withdrawn in the AI settings.
- Every dialog has a "See prompt" link (EA-45), which shows the request object that the send path sends
  (§7.8), so what the user reviews is what goes out. For a conversation it shows the first message and the functions.
  Which rows Gemini then asks for isn't known before, so the sheet says what it can get and how many.
- Send the least: a statement's transaction table without its header block; up to 10 scan rows as
  text, never an image, with digits masked by default (merchant names and status words go as they
  are, because the template needs them); the unmatched rows with pseudonymised names, masked numbers, and a leak check
  that refuses to send while a real name remains, unless the user turns the hiding off for that request. A conversation
  sends the dates and amounts, which its findings depend on, and linked rows, older rows and those of other accounts only
  when their numbers fit or the model asks for them. The names of the user's accounts go along, with the same hiding, and
  the user's notes and categories never do.
- Deterministic parsers and templates come first. Gemini drafts a template once; later imports parse
  on the device.
- Gemini's output is a suggestion. Cashcaval checks totals and sums locally before it uses any of it,
  and the user confirms templates and every suggested link or deletion.

### 11.3 Secrets

- Where they live: §6.6. The Keystore key is non-exportable, made on the user's phone for the user's
  own Enable Banking application; no Cashcaval build contains a private key or any other secret. JWTs
  last one hour, well under the allowed 24.
- Secrets never enter the settings JSON, the database, backups, sync or the log. The in-app log
  (`struct/logging.dart`) redacts `Authorization` headers and API keys.
- Saved statement passwords are secrets too: stored only when the user ticks "Remember", per
  device, removable in EA-41, and removed when the account is unlinked. The web build never stores
  one, because the browser would hold the key that protects it.
- A decrypted statement copy is readable by anyone who can open the user's storage. It is off
  by default and EA-41 says so next to the choice.

### 11.4 Notification access

The listener receives every notification on the phone. Cashcaval keeps the last 100, of all apps
together, in its private storage on the device, so that a setup can pick the bank app and a sample
and a new template can read notifications that came before it, as Cashew did. A setup in progress
also keeps the last 50 of each app for at most 24 hours. Notifications from allowed packages stay in
the on-device queue, and the diagnostics logs (§5.4) keep only allowed packages. Only parsed
transactions enter the database, with the notification's title and text as their raw payload, and
sync like other Cashcaval data. The user grants notification access in Android's settings.

### 11.5 The accessibility scan and distribution

- Cashcaval is distributed as an APK from GitHub Releases, outside Google Play. The scan ships in every
  build, and nothing here waits on a store review.
- EA-18's disclosure and consent stay in every build, because the user should know what the scan
  reads before turning it on.
- Cashcaval is not an accessibility tool and declares `isAccessibilityTool="false"`. Claiming otherwise
  is blocked by Play Protect, on sideloaded installs too.
- The APK comes from outside an app store, so on Android 13 and later the user first allows
  restricted settings for Cashcaval (EA-18 explains where).
- Google Play Protect blocks an APK from a browser, a messaging app or a file manager when its manifest declares
  a notification listener or an accessibility service, whether or not the user turned one on. It does so in the
  countries where Google has switched this on
  ([Google's guidance](https://developers.google.com/android/play-protect/warning-dev-guidance)). Cashcaval declares
  both. The site's FAQ explains the message.
- **For a possible Play release later.** Play asks apps that use the Accessibility API for other
  purposes for a declaration in Play Console, a prominent in-app disclosure before the service is
  turned on (EA-18 is written as one), affirmative consent, and a video of all of it, and it may still judge reading
  another app's screen to be outside its policy. The store description in `fastlane/` says what the scan reads,
  which Play asks for too. The Data safety form would list financial
  information, collected on the device and stored in the user's Drive, and notification access.
  Check the policy text at that time; until then none of this constrains a build.

---

## 12. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| StrongBox holds RSA keys of 2048 bits only | The 4096-bit key can't use StrongBox | EA8 keeps it in the TEE, still non-exportable (§5.4) |
| Bank formats change | Remittance parsers, notification templates and scan rows stop parsing | "Couldn't read" states, failure counts per source, `parserVersion` for re-parsing old rows |
| Thresholds are tuned on little data | Wrong automatic links | The conservative rule of §7.4.3, "Link automatically" per account, the Matched segment with Undo |
| Sync size | The whole database uploads on every sync; external data, raw payloads included, adds about 3 MB a year and is kept for good | Parent tombstones for unlinking; writes only on change |
| Races on rows that both machine and user write (`mergeLocked`, splits) | A split made on one device might be undone by consolidation on another before they sync | The split sets `mergeLocked` in the same transaction as the move; consolidation skips locked rows once synced. Rare |
| Vendors that stop background work | Late notifications and fetches | Battery settings hint; fetch on app start; queued notifications are processed later, not lost |
| Restricted settings on an APK install | The scan's switch stays greyed out on Android 13 and later | EA-18 says where "Allow restricted settings" is |
| Two devices act as fetching device after a restore | Double fetches, wasted bank reads | Fetch only where `device_id` equals this device's `clientID`; others show "Set up here" |
| Notification transactions plus hand-typed ones | Duplicates in Cashcaval | The engine links a transaction the user typed first when the amount, day and name agree. With another name, the engine suggests the pair, and "Add directly" and "Ask me" show it before they add anything (EA-47). A transaction typed after its payment was added is a second one, which the user deletes |
| PSD3 and the Payment Services Regulation | The 4-a-day and 180-day figures may change | They are constants in `enableBanking/ebSources.dart` and `ebConsent.dart` |
| A service closes or changes its API, or needs a paid plan (a broker, Splitwise) | That source stops updating, or never ships | One adapter per service, each after its terms are checked; "Coming later" until then; the source shows the error and keeps its rows |
| The offset is out of date (a limit change not recorded) | Every reading differs by the same amount | When readings since a date all differ by one round amount, the card asks "Did the limit change?" and opens EA-38 |
| Gemini returns a wrong template | Scan rows parsed wrong | The self-check against Gemini's own parse, one repair round, the user's confirmation on the preview, and the re-ask when unparsed rows rise |
| Moving unsure rows across a line hides a real mistake (§7.9.2) | A line is green by coincidence | At most 3 rows move, only ones whose time isn't known, and the line's sheet names them |
| The user deletes a row that did happen | The next line turns red | The popup says so before. Undo, and Restore under the chip Deleted, bring it back |
| A deletion takes another payment with it (§7.9.6) | A real payment is missing, and the next line turns red | A new row joins a deleted one only on the same day and with the same merchant, after the ones that the user kept. An equal second payment of that day that only another source reports can still be hidden, until its own source lists both |
| A source reports a deleted row with another name or day | It shows again | The user deletes it once more |
| The correction of a clean slate covers a real mistake from before it (§7.9.5) | The account looks right, and the mistake isn't found | It is what the user asked for. The clean slate's line shows the amount of its correction, and removing it brings everything back |
| Masked digits change what Gemini infers | A template that misses a format | Masking keeps every separator, sign and length, and dates stay real dates; the self-check runs on the user's real rows on-device before the template is used |

---

## 13. Questions and decisions

> The part in brackets is the first one that depends on the decision.

1. **Numbering [EA1].** **Decided:** schema version 1004 (§6.4) and log types 14 to 24 (§6.3).
2. **Consent end in the database [EA1].** **Decided:** the consent's end date and the source status
   (never a session ID, token or key) live in the synced `external_source_states`, so every device
   shows the renewal banner. Secrets and session data still stay on the device (§6.6).
3. **`scanner_templates` [EA1].** **Decided:** Cashew's templates are converted on import into
   Cashcaval's notification templates. The original rows stay read-only, kept only so that Export to
   Cashew can write them back; Cashcaval's own backups and exports carry Cashcaval's templates (§6.7).
4. **Distribution and the app scan [EA9].** **Decided:** not on Google Play for now. The scan ships in
   every build. §11.5 keeps Play's constraints
   as a short note for a possible future Play release; nothing is blocked by them.
5. **Raw payload retention [EA1].** **Decided:** raw payloads are kept for good.
6. **API authentication [EA11].** **Decided:** the user pastes a personal API key per service. Cashcaval
   registers no OAuth application with any service and ships no secret.
7. **Default for new notification transactions [EA7].** **Decided:** "Add directly", with no system
   notification. "Ask me" (a notification, and a sheet when the app opens) and "Review later" (the row
   stays in the external account) are choices per account. A payment without a known category is asked
   about rather than added to a catch-all category, and so is a payment that Cashcaval may have already. A
   question that the user skips becomes Review later.
8. **Automatic links by default [EA5].** **Decided:** on, with the conservative rule of §7.4.3.
9. **Gemini [EA9].** **Decided:** only on request, everywhere: templates, reconciliation and any
   later use. Never in the background (§7.8, §11.2). Suggested categories are the one later exception to the first
   part ([ai-categories.md](ai-categories.md)).
10. **Enable Banking key [EA8].** **Decided:** each user registers their own Enable Banking
    application, and Cashcaval never ships a private key, so nothing needs to be asked of Enable
    Banking. The key is 4096-bit RSA in the TEE (§5.4, §6.6).
11. **One external account per Cashcaval account [EA1].** **Decided:** agreed. One bank account that
    feeds two Cashcaval accounts (pockets, for example) is out of scope.
12. **Excel statements [EA3].** **Decided:** XLSX is supported, as CSV is.
13. **API services [EA11].** **Decided:** later, one service at a time, each after checking its terms.
    Until then they show as "Coming later", Splitwise included. Splitwise's API appears to
    need a paid plan (to confirm). To check per broker before its adapter: Trading 212 (a public API with
    personal keys; which account types it covers), XTB (its public API was reported closed in 2025),
    Tradeville (whether clients get an API at all).
14. **Decrypted statement copies [EA4].** **Decided:** offered, off by default, with the warning
    (§5.4, EA-41).
15. **Saved statement passwords on the web [EA4].** **Decided:** never saved on the web; asked every
    time.
16. **Posting delay default [EA5].** **Decided:** 5 days until the account has 20 rows with both
    dates; then learned per account as the 95th percentile of booking minus event day, clamped to
    2–14 days. The user can override it in EA-41 (§7.7).
17. **Exports [EA1].** **Decided:** Cashcaval reads Cashew exports. Cashcaval's own backups and exports
    round-trip all external-account data. A separate "Export to Cashew" leaves external-account
    data out, except the `scanner_templates` rows of question 3. Nothing else has to stay
    Cashew-compatible (§6.7).
18. **Deposits [EA5].** **Decided:** a deposit is a normal expense in a "Deposits" category and a
    deposit refund is income in it; no pools. Bank rows for either map one to one (§9).
19. **Balances with friends [EA5].** **Decided:** money between friends moves by transfers to and
    from a separate pending reimbursements account, kept the way Splitwise keeps balances, never by
    reimbursement links. A friend's settlement row matches the transfer to
    or from that account (§5.6, §7.4.2).
20. **What Expected balance shows [EA12].** **Decided:** the last balance plus the external
    transactions seen since, with a faded line when the two differ. With the last balance as it was read,
    Account and Transactions ± would turn amber after every new payment.
21. **Which balances get a line [EA13].** **Decided:** every one the user typed, and at most one a day
    from the sources, left out when nothing changed. Balance history lists the same ones. All lines have the
    same height, and their status is a short list of facts, not a sentence.
22. **A deleted row that a source reports again [EA14].** **Decided:** it stays deleted. Cashcaval keeps the row, counts
    it nowhere, and lists it under the chip Deleted, where the user can restore it.
23. **The Cashcaval transaction of a deleted row [EA14].** **Decided:** the popup has a checkbox to delete it
    too whenever the row is linked, never ticked beforehand.
24. **What a clean slate does [EA16].** **Decided:** nothing from before the newest one shows in the review
    queue, links stay, and the Cashcaval account gets a balance correction that belongs to the clean slate.
    There can be several. Only the newest has an effect, and the one before it takes over when it is deleted.
25. **Accounts that exist [EA16].** **Decided:** Match from becomes a clean slate on the same day, with
    its balance worked back from the first balance after it, and without a correction.
26. **When something before a clean slate changes [EA16].** **Decided:** the correction takes up the change, so
    the account's balance today stays as it is. The alternative is a correction with a fixed amount: a
    transaction added before the clean slate would then move the balance away from the bank's.
27. **Correct balance… on the Balance check page [EA16].** **Decided:** replaced by Clean slate…, which does
    the same to the account and can be undone. The alternative is to offer both.
28. **The first clean slate [EA16].** **Decided:** a new account has none, and the link sheet doesn't ask. The clean
    slate sheet sets one at any time. The alternative is a start 30 days ago, which hides most of a first statement.
29. **Bank rows and pending entries [EA5].** **Decided:** linking a bank row to an upcoming, subscription or
    repetitive transaction marks that occurrence paid. Cashcaval only suggests it, when it is the best
    candidate (§7.4.2), and never does it by itself.
30. **Mismatches before a clean slate [EA17].** **Decided:** the review queue opens for the stretch between a clean
    slate and the one before it, while the clean slate stays. The alternative is to remove the clean slate, which
    brings the whole backlog back at once.
31. **Explaining clean slates [EA17].** **Decided:** an introduction before the first one is set, and a card in a
    long review queue that suggests one and can be hidden for good.
32. **How far a converted amount may be off [EA5].** **Decided:** 5 % (§7.2.1). Many banks charge more than the
    market rate, and a payment that doesn't merge waits in the review a second time. Beyond 1 %, the names must be
    nearly equal, because another payment of about that amount is as likely.
33. **Merging by hand [EA2].** **Decided:** other amounts and two rows of one source merge after a warning, because
    both happen with real payments. The picked title is stored with the user's decision, without a new column.
34. **Editing [EA2].** **Decided:** the bank connection and the APIs are taken at their word, and what every other
    source reports can be edited. An edited value stays whatever these sources report later, and nothing asks about it.
    The linked transaction isn't changed: "Amounts differ" asks, as for any other difference.
35. **Automatic links before a clean slate [EA17].** **Decided:** the match run links the sure pairs there too, as long as
    a link moves neither the account's balance nor a correction, and nothing else happens on its own. The alternative is
    to propose them all, which makes a user confirm every row of a statement that is imported after its clean slate.

---

## 14. Out of scope

- Payments (PIS) or any other write to a bank.
- A Cashcaval-run backend or relay for bank data. A relay the user runs, which would hold the key and let
  the web build fetch bank data, may come later.
- PSD2 fetching on iOS and web.
- OFX, QIF and CAMT statements, and old binary Excel (`.xls`) files, in the first versions.
- OAuth applications registered by Cashcaval with any service, and any secret shipped in a build.
- Publishing on Google Play, for now (§11.5).
- Holdings, positions and market values of broker accounts. An API source mirrors a broker's cash
  account only.
- Sharing external accounts between family members.
- Automatic balance corrections.
- Composite and linked transactions themselves, and historical exchange rates, which have their own
  documents.
