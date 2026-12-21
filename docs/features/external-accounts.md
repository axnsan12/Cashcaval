# External accounts

Implementation plan for Cashcaval's external accounts (milestone M4). Status: EA1–EA6 built (data model,
merge engine, CSV, XLSX and PDF statements with saved passwords, statement files in Drive, the
external account screens, matching and the review queue, balance checks with offsets and readings),
EA7 (notifications), EA8 (bank connection through Enable Banking), EA9a (Gemini templates for PDF
statements and sending a statement to the developers) and EA9b (the accessibility scan with its Gemini
templates and diagnostics); EA10 and EA11 planned.

- Mockups: [mockups/external-accounts.html](mockups/external-accounts.html). Screens are cited as
  **EA-nn**.
- Merchant names come from the rename rules in [merchant-rename-rules.md](merchant-rename-rules.md)
  (cited as "rename plan §n").
- The plan follows the project decisions listed in [README.md](README.md#decisions); the ones it
  relies on are stated where they apply.
- Composite transactions, linked transactions and historical exchange rates have their own plan. §9
  describes the interface from this side only.

Sample data in this document and in the mockups is invented: "Northbank", "Meridian Card",
"ZipRide", "FreshMart" and the people's names do not exist. Splitwise, Trading 212, XTB and Tradeville
are real services, named as examples of API sources; what each one's API offers must be checked
before its adapter is built (§13, question 13).

---

## 1. Goal

Cashcaval's own accounts and transactions are what the user keeps. An external account is a read-only
mirror of one real account: a bank account, a card, a broker's cash account, or a balance that
another service keeps, such as Splitwise. It shows what the real account saw, so that Cashcaval can:

- point out transactions the user has not entered yet, and offer to create them;
- confirm transactions the user entered, by linking each to what the bank booked;
- check that the Cashcaval account's balance agrees with the real one, and explain a difference.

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
4. A user's bank app sends a notification for each card payment. Cashcaval quietly puts the payment in the
   user's review list, or, if the user chooses, asks at once or adds it right away. When the bank books
   the payment two days later, Cashcaval links the booked row to the same transaction instead of adding a
   second one.
5. A user's card has no API and no CSV export. The user scrolls its list in the issuer's app while
   Cashcaval reads it.
6. A user splits bills in Splitwise and invests with a broker that has an API. Cashcaval's accounts for
   them follow those services' balances and transactions. (The last milestone, one service at a time.)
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
    ones on its own. The user can keep each statement, or a copy without the password, in a Drive
    folder they can see.
13. A user's statement ends on the 5th, and what they paid on the 3rd to the 5th posts later. Cashcaval
    keeps those transactions, expects them on the next statement, and asks the user only if that one
    lacks them too.
14. A user's card app shows the credit left, not what is owed. The user tells Cashcaval the limit once, and
    it compares the right numbers.
15. A user opens their bank's app, reads the balance and types it into Cashcaval. Cashcaval tells the user at
    once whether it agrees, and checks what happens afterwards against that reading.
16. When Cashcaval can't read the bank app's rows, or can't pair some rows, the user asks Gemini. The user
    sees exactly what will be sent before anything is, and confirms what comes back.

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

| Term | Meaning |
|---|---|
| External account | Mirror of one real account. Linked to exactly one Cashcaval account (wallet) with the same currency |
| Source | One feed into an external account: `psd2` (Enable Banking), `notification`, `statement`, `scan`, `api` (another service's API). An external account has at most one source of each kind |
| API provider | The adapter for one service behind an `api` source, such as Splitwise or a broker. Each one ships in the last milestone, after its service's terms are checked (§5.4, Other APIs) |
| Import | One run of a source that covers a period: a statement upload, a stretch of PSD2 fetches, a scan session |
| Source row | One transaction as one source saw it, with its origin and raw payload |
| External transaction | One real transaction: the merge of the source rows that describe it, with at most one row per source |
| Cashcaval entry | What a mapping names: a plain transaction or a composite, through the composite plan's `CashcavalEntryRef` (§9). A composite's items are never mapped on their own |
| Match | The engine's output for an external transaction: an automatic link, a suggestion, or nothing |
| Decision | What the user decided for an external transaction: confirmed, created, ignored, or candidates rejected |
| Complete source | A source that holds every transaction of the period it covers: PSD2 and statements for bank accounts and cards, an API whose provider returns the full ledger (Splitwise). Notifications and scans are never complete |
| Fetching device | The one device that holds a source's secrets or listener (PSD2, notifications, scan, API). Statements have none |
| Match from | Per external account: transactions dated earlier are listed but never queued for review or used for balance checks |
| Shown value, balance | The balance is what counts toward net worth (a card that owes 1,284.60 has −1,284.60). The shown value is what the bank's app displays, such as the available credit |
| Balance offset | Per account, with effective dates: shown value = balance + offset. For a card that shows its available credit, the offset is the credit limit (§5.7) |
| Balance reading | A value the user read in the bank's app and typed into Cashcaval, with its time (§5.7) |
| Pending reimbursements account | The Cashcaval account for pending reimbursements: what friends owe the user and what the user owes them, kept the way Splitwise keeps balances. Money between friends moves by transfers to and from it, never by reimbursement links (§5.6) |
| Posting delay | Per account: how many days a payment usually takes to post. A statement lists payments by posting date, so the last days' payments may appear only on the next one (§7.7) |
| Awaiting statement | A transaction from another source, made near the end of a statement's period, that the next statement should list (§7.7) |
| Prompt Preview | The page that shows exactly what a Gemini request sends, built from the same request object that is sent (§7.8) |

---

## 5. UX

### 5.1 Entry points

- **Home page**: the Review Queue section, on by default in place of Pinned Transactions (which stays in
  Customize home). It shows "N to review in M accounts" with the counts per segment and Review All, and under
  them the newest suggestion card, with the same Link and Not this actions as the queue. While nothing needs
  review, it reads "Balances match" over "in N external accounts" (or "Nothing to review" when no balance
  matches yet) and opens the External Accounts list. While no account is linked, it invites the user to link
  one and opens the same, empty, list. It takes no space only while it loads. A home layout that was
  customized before the section existed keeps what it shows, with the section off; a layout that still equals
  the old defaults gets the new ones.
- **More page**: an External Accounts tile opens the External Accounts page, in the place Bill Splitter had.
  Bill Splitter stays in the More page's editor, hidden by default, and in Settings. A More page that was
  customized before the tile existed keeps its order and what it shows, with the tile off; a layout that still
  equals the old defaults gets the new ones.
- **Account page** (`pages/walletDetailsPage.dart`): when the account is linked, a status card sits
  under the totals (EA-01). It shows the external account, its sources as badges, the balance check
  and "N to review". A tap opens the external account page.
- **Edit account** (`pages/addWalletPage.dart`): a new "External account" row next to Correct
  Balance and Transfer Balance (EA-02). Not linked, it reads "Not linked. Mirror a bank account, card
  statement, bank app or other external API." with "Link". Linked: its name and sources, and a tap
  opens it.
- **Settings → Tools and extras → External accounts** (EA-04): every external account with its Cashcaval
  account, review count and source health, plus "Review all". This page replaces the debug-only
  "Notification Transactions" entry in `pages/settingsPage.dart`.
- **Transaction page**: a chip "Seen by Northbank card · Bank · Notif" (EA-30).
- **Android notifications**: new transactions with Add and Edit actions, only for accounts set to
  "Ask me" or "Add at once" (EA-17; the default posts none), renewal reminders,
  sources that stopped working.

### 5.2 Linking an external account (EA-02, EA-03)

Edit account → Link external account opens a sheet (EA-03):

- **Name**, defaulting to the Cashcaval account's name. **Kind**: bank account, card, or other (Splitwise,
  a broker's cash account, a wallet). A card starts with "Balance in the bank app" set to available
  credit (§5.7). **Institution**: free text ("Northbank"). The currency is the Cashcaval account's and
  cannot change.
- **Match from**: default today minus 30 days. Help text: "Older rows that are missing from Cashcaval
  won't be suggested."
- **First source**: Statement upload (PDF, CSV or XLSX; works everywhere, no setup), Bank
  connection (Enable Banking, Android), Notifications (Android), Scan the bank's app
  (Android), Other API (EA-43, where each service reads "Coming later" until its adapter ships).

Saving creates the external account and opens the first source's setup. The Enable Banking flow can
also create several external accounts at once, one per bank account it returns (EA-14).

Rules:

- One external account per Cashcaval account, and the same currency on both.
- Deleting a Cashcaval account first asks to unlink its external account, with the counts of EA-36.
- "Merge account" (`addWalletPage.dart`) moves the link to the target account. When both are linked,
  it asks which external account to keep and unlinks the other.

### 5.3 External account page (EA-05)

1. **Header**: name, institution, masked number, the linked Cashcaval account.
2. **Balance**: the balance check (§5.7) with both values, and the bank's shown value when an offset
   applies ("Northbank (app: 3,715.40 available) −1,284.60 · Cashcaval −1,272.10"). Actions: "Record
   balance" (EA-39) and "Balance check".
3. **Review**: counts per section and a "Review" button (§5.6).
4. **Sources**: one row per source with a status line, for example "Bank · updated 14:02 · access
   ends in 142 days", "Notifications · on Work phone · last 18:42", "Statements · Oct 6 – Nov 5 ·
   totals OK · password saved". A tap opens the source's detail. Below: "Add source" (EA-06).
5. **Coverage**: a strip for the last six months, one line per source. Days that a complete source
   covers are filled in. It explains where the balance check can start.
6. **Settings**: Balance in the bank app (the offset, EA-38); Match from; Link automatically (on by
   default); "New transactions from notifications": Review later (default), Ask me, or Add at once;
   Balance history (EA-40); Upload statement; Unlink (EA-36).

### 5.4 Sources

#### Statement upload (EA-07 to EA-11)

Works on every platform and needs no external service. It is the first source to build (§10).

1. Add source → Statement, or "Upload statement" on the external account page. The file picker
   accepts PDF, CSV and XLSX.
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
     values, so the date format and the decimal separator apply only to cells that hold text. "Save
     as this account's format" stores a template.
   - **PDF** (EA9a): a sheet, "Cashcaval Can't Read This Statement Yet", with three actions.
     "Ask Gemini" opens the Ask Gemini sheet (EA-10, §11; EA-45, §7.8), which lists what is sent,
     offers "Mask Digits" and has a "See prompt" link. Gemini's template runs on the statement and
     is checked against the statement's own totals. The preview shows the rows it read, and the
     template is stored, per issuer and layout, only when the user imports. "Send to the Developers"
     (§11.2) sends the plain statement, encrypted, to the developers by email. "Pick Another File"
     goes back to the picker. Without a Gemini key the sheet says so and cannot send.
   - A password-protected XLSX file or an old binary `.xls` file is refused with the reason and
     what to do instead (§5.9).
5. **Preview** (EA-08): the period (taken from the statement, editable), the parser, the totals check
   (opening, debits, credits, closing, each ✓ or ✗), and the rows with a match preview: ✓ already
   in Cashcaval, + new, ? to check (the match preview arrives with matching in EA5; before that the
   preview lists the rows alone). When rows that other sources saw near the end of the period are
   missing, a row says so: "3 payments from Nov 3–5 (−71.50) aren't on this statement yet. They
   stay, and wait for the next one." (EA-42, below). A note above Import: "Replaces 31 statement rows
   from Oct 6 – Nov 5. Rows from other sources stay."
6. **Totals do not add up** (EA-09): "The rows don't add up to the statement: debits 1,262.30 on the
   statement, 1,240.10 in the rows. 22.20 is missing." Actions: Review rows (edit a row, add a
   missing one), Import anyway (the import is marked "totals not verified"), Cancel. When a stored
   Gemini template read the statement, the bank may have changed its layout, so the preview also
   offers "Ask Gemini for a New Format" (the Ask Gemini sheet of item 4) and "Send to the
   Developers". The new template's rows replace the preview, and importing puts the new template in
   place of the stored one. Until then the stored one stays.
7. **Same file again** (same SHA-256): "You imported this statement on Nov 8. Importing it again
   changes nothing." Importing again is harmless (§7.3).
8. **Chained statements**: when the opening balance differs from the previous statement's closing
   balance, the preview shows a warning line.

After the import the rows merge (§7.2) and the engine runs (§7.4). A result line reads "31 rows ·
24 already in Cashcaval · 5 to add · 2 to check", with "Review".

The statement source's page (EA-41) lists the imports: period, file name, totals check and row count.
"Remove this import" deletes its rows. External transactions left without rows go too, with their
matches and decisions. Cashcaval transactions stay, and so does the file in Drive unless the user ticks
"Also move the file to Drive's trash". The page also holds the saved password, the choice of which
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
| Decrypted copy | Uploads a copy without the password. Never the default; EA-41 warns next to it: "No password: anyone who can open your Drive can read it." CSV and XLSX files have no password, so the two values give the same file |

- The files go to the user's visible Google Drive, the way transaction attachments do: same
  `drive.file` scope and the same upload code (`struct/uploadAttachment.dart`), extended with a
  folder path. The folder is `My Drive › Cashcaval › Statements › <external account name>`, created on
  the first upload; attachments stay directly in `Cashcaval`.
- The file name is `<period end> <account> statement` with the file's own extension (`.pdf`,
  `.csv` or `.xlsx`), for example `2026-11-05 Meridian Card statement.pdf`. A second upload of the
  same period gets " (2)".
- The import stores the Drive file ID and which copy it is (§6.2), and EA-41 opens the folder.
- The upload runs after the import and never blocks it. A failed upload shows "The statement was
  imported, but Cashcaval couldn't save the file to Drive." with "Try again".
- The decrypted copy is written by PDFium without the security handler (`FPDF_SaveAsCopy` with
  `FPDF_REMOVE_SECURITY`), so text and layout stay as they were. If pdfrx doesn't expose that call,
  EA4 adds a small FFI binding to PDFium for it.

**Transactions that post after the statement (EA-42).** A statement lists the payments posted in
its period. A payment made in the last days often posts after the period ends and appears only on
the next statement. Cashcaval handles this as follows (§7.7 has the rules):

- A statement import never deletes rows of other sources. Only the statement source's own rows in
  the period are replaced (§7.3).
- An external transaction that only notifications or scans saw, dated within the statement's
  posting delay before the period's end, and not on the statement, is
  **awaiting** the next statement: "◷ by Dec 5" in EA-42 and the "Awaiting" filter of EA-22. It
  keeps its links and decisions.
- The statement's balance checkpoint leaves those payments out of Cashcaval's balance on the closing
  day, since the closing balance doesn't include them yet (EA-42: −1,332.20 less 3 payments of
  −71.50 is −1,260.70, the closing balance).
- When the next statement arrives, its row for such a payment merges into the waiting external
  transaction as any row does (§7.2), using the account's posting delay as the date window.
- Only when a complete statement that covers the payment's whole posting window lacks it does the
  queue show "Not on the statements" (EA-27, §5.6), with Merge with…, Mark void and Keep.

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
changeable; beta banks marked). Next: "You'll log in at Northbank in your browser. Cashcaval asks for
read access for 180 days, the most Northbank allows." Continue opens a Custom Tab
(`url_launcher`, `LaunchMode.inAppBrowserView`). The bank returns the user through the App Link
`https://cashcaval.cvjd.me/eb/callback?code=…&state=…`. A bank that returns the user in another browser
lands on the static page, which offers "Back to Cashcaval" with the same `code` and `state`. A login that ends with `error=server_error` shows "The bank login didn't finish. Try
again." and makes a new authorization link (links are single-use).

**Accounts** (EA-14): `POST /sessions` returns the accounts. Each row shows the bank's account name,
masked IBAN, currency and type, and the Cashcaval account it goes to, picked in Cashew's account
picker, or "Don't link". A Cashcaval account without an external account gets one when it is linked. Accounts already known by `identification_hash` are preselected, which makes renewals and
reconnects one tap. "Fetch history" runs at once with `strategy=longest`, inside the hour after the
consent in which banks allow a full history read, with progress per account.

**Source detail** (EA-21): status; access valid until (date and days left); last update; next
background update (approximate); fetching device; an update history (time, new rows, result);
balance types seen. Actions: Update now, Renew access, Pause, Remove source.

**Renewal** (EA-33): 14, 7 and 1 day before `valid_until`, a banner on the external account page and
on the account card, and a notification on the fetching device. "Renew" runs a new `/auth` for the
same bank and matches accounts by `identification_hash`; the mapping screen appears only when a new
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
3. **Template** (EA-16): pick a sample, then tap words to mark the amount (required), the merchant
   (required), and optionally the currency, the card or account number, and direction words
   ("paid", "received", "refund"). Cashcaval runs the template on every other sample from that app and
   shows ✓ or ✗ with the reason. A "contains" filter keeps out notifications that are not
   transactions, such as login codes and offers.
4. **Route**: "Card ••4821 → Northbank card". Several external accounts can share one app, each with
   its own number. Without a number field, every match goes to this account.
5. **New transactions**: Review later (the default), Ask me, or Add at once (the account setting of
   §5.3).

**New rows** (EA-17). What happens to a row with no match depends on the account's setting:

- **Review later** (default): the row goes silently into the account's review list (Unmatched,
  §5.6), and the review count on the account card goes up. Cashcaval posts no system notification.
- **Ask me**: Cashcaval posts "Northbank card · −23.40 ZipRide" with "Add" and "Edit". "Add" creates the
  transaction with the renamed merchant and its category (rename rule, else associated titles, else
  the template's default category). "Edit" opens the prefilled add page, like Cashew's "Edit
  Transaction Before Adding".
- **Add at once**: Cashcaval adds the transaction the same way and posts "Added −23.40 ZipRide" with
  "Undo".

When the user typed the transaction first, the engine links it silently and posts nothing, whatever
the setting.

**Earlier notifications.** Notifications the phone still holds from before the source could read
them (its app's recent notifications and samples) show on the source page when the template reads
them and the source has no row for them: the merchant, the time and card number, and the amount in
its color, drawn like a transaction that isn't in Cashcaval yet. A tap keeps the row and opens the add
page on it; "Keep All Under Unmatched" keeps every one as a row to review later. Neither posts a
system notification. When a new setup saves a source that has earlier notifications, the source page
opens right after it.

**Parse failures** (EA-35). A notification that passes the "contains" filter but yields no amount or
merchant stays on the device for 30 days, never synced. The source shows "3 notifications couldn't be
read. The format may have changed." A tap opens the template editor with those notifications as
samples.

**Diagnostics.** For tracing duplicate or missing rows, the listener logs every post and removal of
an allowed app: the keys, ids, tags, post and `when` times, flags, group, channel, the text extras,
and whether the notification was queued, repeated a queued one, or was skipped as ongoing, a group
summary or empty. The drain logs, per notification, each template's parse, the sources it routed to,
its source reference and outcome; per import, the counts and the stored row each reference now
holds; and what it did with new rows. Each log keeps between 1 and 2 MB in the app's private files.
"Share diagnostics" on the source page shares one JSON report with both logs, the device's
notification sources and templates, their rows of the last 60 days, the external transactions,
matches and decisions behind them, and the linked transactions.

#### Scan of the bank's app (EA-18, EA-19, EA-44, EA-45)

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

Buttons: "Turn on in Settings" (Android's accessibility settings) and "Not now". On Android 13 and
later, an app installed from outside an app store, as every beta install is, also needs "Allow
restricted settings" before the switch works; the screen explains where it is. The notification
setup shows the same hint, because the same Android rule applies to notification access. Then the
user picks the app. The app list shows each app's icon. Android draws the icons off the main thread
and the list asks only for the rows in view, with a placeholder until a picture arrives.

In Android 14's sources the consent dialog of an accessibility service is a fixed layout ("View and perform
actions"), so no declaration in the service's configuration changes it. The service declares only
`canRetrieveWindowContent`. It asks for no gestures, touch exploration or key events, and it never
performs an action; the disclosure above says so in the app's own words and explains the standard wording.

**Scan** (EA-19): "Start scan" opens the chosen app. An overlay (`TYPE_ACCESSIBILITY_OVERLAY`, no
overlay permission needed) shows "Cashcaval · reading · 27 rows" and "Done". The user scrolls the list
down and back up. Then:

1. **Is this a transaction list?** Decided per screen, not per app, since one app also shows share
   sheets and watchlists: a screen counts when most of its rows parse into a known currency and a
   date or a date heading.
2. **Rows by structure.** Each child of the scrollable list is a row; its texts and content
   descriptions are read in order. A row that holds only a date ("Azi", "12 decembrie", "Today") is
   a sticky heading that dates the rows below it, carried across snapshots because a heading often
   scrolls out before its rows.
3. **Fields by shape**, in code and the same for every app: an amount with a sign and a currency
   code or symbol, dates (numeric, Romanian and English month names, relative words), an
   `MCC=NNNN` tag, status words ("Pending", "În procesare"). The first remaining text is the
   merchant. Rows whose currency is not a known code or symbol are dropped, which keeps prices on
   non-transaction screens out.
4. **The account header** (account name, IBAN, balance) is not a transaction. Its balance becomes an
   `appScreen` balance, shown in the balance history with the user's readings (EA-40): "Available
   credit 1,481.10" with the account's 3,000.00 limit is −1,518.90 (§5.7).
5. **Merge.** Snapshots are placed where all their overlapping rows agree, so identical rows (two
   coffees of the same price on one day) keep their count (§7.3). Two rows with the same texts do not
   agree when both have a known date and the dates differ, so the same bus ticket on four days in a
   row counts four times. A row whose heading has scrolled out has no date yet and agrees with either.

Done returns to Cashcaval with a preview like the statement's: the days covered, the rows, "Replaces scan
rows for Nov 29 – Dec 12", and the rows that did not parse.

A scan replaces stored rows only on the days it read in full: the days strictly between the oldest and
the newest day it shows. The user may have started or stopped scrolling partway into those two days, so
on them the import only adds and updates rows. A row that did not parse may belong to the day above it,
or be a day heading that was not understood, so the days from there to the next different one are not
replaced either. A list that is not in date order (pending rows printed on top) or a scan that skipped
rows replaces nothing. The preview's "Replaces" line counts the stored rows of the replaced days, and is
left out when there are none.

**When the shape rules fail: a template from Gemini (EA-44, EA-45).** When more than 20 % of a
screen's rows don't parse (no amount, two amounts, an unknown date format, status words that change
the meaning), the preview offers "Ask Gemini for a template". Gemini is never asked to parse the
user's data, only to describe the app's row format:

1. The sheet shows exactly which sample rows go out, as text: up to 10 rows of the failing screen,
   headings and noise rows included. "Mask digits" is on by default: every digit is replaced by
   another digit, keeping the shape, so amounts and dates keep their format (−49,90 can become
   −73,40). Merchant names and status words are sent as they are, because the template needs them;
   the sheet says so. It also states the Gemini terms (§11.2) and has a "See prompt" link (EA-45).
   A second option, "Include the screen's structure", is on by default and adds the tree of the
   screen the rows came from: one view per line, indented by depth, with class, view id, whether it
   scrolls or is tapped, and its text with the digits masked on their own (up to 150 lines). It
   shows Gemini which texts form one row and which view is the list. It is a data part of its own in
   the sheet and in the Prompt Preview, and turning it off sends the rows alone.
2. Gemini returns a template (a regex per field with named groups, number separators, sign words,
   void statuses, the heading shape) and its own expected parse of every sample row. Month names,
   currency codes and number formats stay in Cashcaval's code; the template holds only what belongs to
   the app.
3. Cashcaval runs the template on-device on the samples and compares the result with Gemini's expected
   parse. Rows that disagree go back to Gemini once for a repair. A template that still disagrees is
   not used.
4. Cashcaval shows the scan preview parsed with the template and asks the user to confirm it.
5. The template is stored per app package and app version, with the samples it was built and checked
   on (`external_parse_templates`, kind `scan`). Later scans parse on-device with no call. When the
   share of unparsed rows rises after an app update, the preview offers to ask again.
6. A Gemini project with prepaid billing and no credit refuses every call with HTTP 402; Cashcaval says
   so plainly (§5.9).
7. A template is a pattern per field, not one pattern per row: each of amount, original amount, date,
   merchant, note, status, MCC and balance after has its own expression with named groups, matched
   against the texts of a row joined with " | ". The self-check compares the captured date text, not
   a parsed date, because masked digits make impossible dates. The repair round is a second request
   and goes through the Ask Gemini sheet like the first, so every call to Gemini starts with the
   user's tap on Send.
8. A template can also say where the list is: `list_view_id` and `list_class` name the scrollable
   node whose children are the rows, for an app whose list is not the node with the most rows. The
   classifier looks for a node that matches the hint first and falls back to its own search when none
   does. An answer whose hint matches no node of the screen structure is rejected as unusable.
9. The user can write or edit a template by hand (EA-19 and the source page's Template row). The
   editor lists the fields as text (the eight patterns, the heading and ignore patterns, the list
   hint, the decimal separator, the words and the unsigned rule) and reads the latest scan again
   with the template as it stands, a moment after each change: the rows it reads, and the rows it
   leaves out with their reasons. When no screen reads as a transaction list, it says what the
   closest screen reads as, for example that rows lack a date. Nothing leaves the phone. Saving
   stores the template with origin `user`; the editor can also remove the stored template. The
   latest scan is the newest recording of the source's own app in the scan diagnostics.
10. A pattern that repeats a group with another unbounded repeat inside makes the template unusable,
   whether Gemini or the user wrote it (`patternSafety.dart`, §7.8). The prompt says so.

**Scan diagnostics.** A scan is recorded only while it runs, on the phone only, and never sent
automatically. A recording holds the raw accessibility snapshots (class, text, content description,
bounds, view id, flags, scroll state), the classifier's decision for each screen and row, the
aligner's decisions, the template results, the Gemini attempts, timings, the app's package and
version and Cashcaval's version. It lives in `scan_diagnostics/` in the app's support directory as
one JSON file each, capped at 80 snapshots and 3 MB and deleted after 5 days. The latest three
sessions are kept; a fourth scan deletes the oldest. Android's backup rules
(`data_extraction_rules.xml`, and `backup_rules.xml` up to Android 11) leave out `scan_diagnostics/` and
the notification diagnostics in `diagnostics/`, both from the cloud backup and from the transfer to a new
phone. "Scan diagnostics" (from the scan source page and from the preview)
shows the session with a one-line verdict, shows why rows were left out,
flags a session as "didn't parse properly", and offers "Send to the developers" (the shared
encrypted-bundle sheet, `cashcaval@cvjd.me`, with a plain-words warning that real names, amounts and
account numbers are in the bundle and that a person reads it), the encrypted file, and an
unencrypted JSON export for the user's own inspection. A preview with no rows, or a template that
failed its check, shows "Send diagnostics" inline: three taps from a bad scan to the mail.

**Blockers**: an app can mark views `accessibilityDataSensitive`, which hides
them from services that are not accessibility tools, and Cashcaval cannot claim to be one; sideloaded
installs on Android 13 and later need "Allow restricted settings"; a banking app may warn about or
refuse to run with an unknown accessibility service. The
source shows "Meridian Pay hides its rows from Cashcaval" when every row of a transaction screen comes
back sensitive or empty.

#### Other APIs (EA-43, EA-20)

One source kind, `api`, covers every service that has an API. API sources are the last milestone
(EA11), after every other source. Each service gets its adapter only after its API and terms are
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
- **Status**: "pending" for pending rows; void rows struck through.
- **Right side**: the amount, and the match state: ✓ Linked, ✓ Added, ? Suggested, • Unmatched,
  ◷ Awaiting statement, ⚠ Conflict, – Ignored. Rows before Match from are faint and carry no state.
- **Filters**: All, Awaiting, Pending, and one chip per source. Search by merchant or amount.
  Rows to review are the review queue's (§5.6), so the list has no filter for them.

**Detail** (EA-23):

- **Merged values**: event and booking dates, amount (with the original amount and rate for FX),
  merchant, note, status.
- **Seen by**: one card per source row with its own values, its raw text (expandable) and when it
  arrived. Values that disagree are marked ("Notification said 23.00").
- **In Cashcaval**: the linked Cashcaval entry (§9): a transaction row, or a composite's header row with its
  items (a tap opens it), and how it was linked: "Linked automatically: same amount, same day, names
  agree" or "You linked it on Dec 3". Actions: Change, Unlink. A row without a link shows its
  suggestion card from the review queue, when it has one, above Add or Link….
- **Menu**: Ignore; Split sources (move rows that were merged by mistake into a new external
  transaction); Merge with… (another external transaction that is the same purchase); Rename
  merchant (rename plan).

**Transaction page chip** (EA-30): "Seen by Northbank card · Bank · Notif". A tap opens the external
transaction. When several external transactions map to one Cashcaval entry, the chip reads "2 bank
rows". A composite shows the chip in its editor, not on each item. A paid entry that no external
transaction maps to, dated on or after Match from in an account with an external account, shows a
faded chip, "No bank row linked". A tap lists that account's unlinked rows within 31 days of the
entry, those of the same amount first; one picked row links to the entry, several link as a group.

### 5.6 Review queue (EA-24 to EA-29)

One queue per external account, and a combined one on the External accounts page. Four segments
with counts: **Suggested**, **Unmatched**, **Conflicts**, **Matched**. Badge counts leave out
Matched.

**Suggested** (EA-24, EA-28): cards that pair an external transaction with a Cashcaval proposal, and say
why in words ("same amount · 1 day apart · names agree", "amount differs by 0.60 · same day").
Actions: Link; Not this (rejects the candidate, and the engine tries the next one); ⋮ for other
candidates, Add instead, or Ignore. Kinds:

| Kind | Example | Action |
|---|---|---|
| One to one | "−23.40 ZipRide ↔ ZipRide −23.40, same day" | Link |
| Several bank rows, one Cashcaval entry | "Interest +10.00 and Interest tax −1.50 make 'Interest' +8.50" | Link all |
| Other account | "FreshMart −84.00 is in Cashcaval under Cash on the same day" | Move to Card and link |
| Transfer between linked accounts | "−500.00 from Current and +500.00 into Savings on Dec 1" | Create transfer (both legs linked), or link to an existing one |
| Mark paid | "'Phone bill', due Dec 3, is unpaid in Cashcaval. The bank paid −52.10 on Dec 3" | Mark paid with the bank's amount and date |
| Transfer with the pending reimbursements account | "+60.00 from Tudor Sava, 'pizza friday' ↔ the transfer +60.00 from Pending reimbursements into Card on Dec 8" | Link |
| Split (needs composite transactions, §9) | "−90.00 Pizzeria = 'Pizza' −30.00 + friends' share −60.00, a transfer to Pending reimbursements" | Combine: one composite with an expense item and a transfer item, whose paired leg stays in Pending reimbursements |
| Refund or cashback (needs linked transactions, §9) | "+49.00 GadgetHub looks like a refund of −249.00 on Nov 20" | Add as refund (Add as cashback when the row's kind hint says cashback) |

**Unmatched** (EA-25): external transactions with no candidate. Multi-select is available. The row
actions sheet offers:

- Add: quick add with the renamed merchant and its category; asks for a category when none is known.
- Add and edit (EA-26).
- Link to existing…: Cashcaval entries (transactions and composites) of this account within 30 days,
  closest amount first.
- Transfer to or from another account….
- Split… (§9).
- Add as refund, cashback or reimbursement… (§9), on a credit row: picks the purchase in the
  linked plan's picker and creates the linked row. Reimbursement is for a third party such as an
  employer or an insurer; a friend's payment is a settle-up instead (below).
- Ask Gemini: about this row and the other unmatched ones (EA-46, below).
- Ignore, with an optional reason. "Ignore everything before this date" moves Match from.

**Rows from people.** Balances with friends live in the pending reimbursements account (§4), so a
row whose counterparty looks like a person offers, before a plain Add:

- **Settle-up**: a transfer between this account and the pending reimbursements account. Tudor
  Sava's +60.00 becomes a transfer of 60.00 from Pending reimbursements into Card; money the user
  paid a friend goes the other way. The bank row links to the transfer's leg in this account.
- **Shared expense**: Split… with the user's share as an expense item and the others' share as a
  transfer item to the pending reimbursements account (§9).
- **Income or expense**: a plain Add, for money that isn't between friends.

The pending reimbursements account is one setting for all accounts, asked the first time it is
needed. Cashcaval never records a friend's payment as a reimbursement link. When the user already
entered the settle-up as a transfer, the bank row matches the transfer's leg in this account like
any other transaction (§7.4); the friend's name in the bank text counts toward the similarity with
the transfer's title and note.

**Conflicts** (EA-27):

| Conflict | Meaning | Actions |
|---|---|---|
| Amounts differ | A linked pair whose amounts no longer agree: FX settlement, a tip, an edit | Use bank amount; Keep mine (stored as an accepted difference); Unlink |
| Not confirmed by the bank, or Not on the statements | A transaction that only notifications or scans saw, which no complete source confirmed, although complete sources now cover its whole posting window: the payment day plus the account's posting delay (§7.7). The title names the source that covers it | Merge with… a booked row; Mark void (offers to delete the Cashcaval transaction created from it, and asks first); Keep |
| Sources disagree | Two source rows of one external transaction differ beyond rounding. Booked data wins | Dismiss; Split sources |
| Cashcaval transaction deleted | The linked entry is gone: a deleted transaction or composite | Add again; Link to another; Ignore |
| Group doesn't add up | Several external transactions link to one Cashcaval entry, and their sum differs from its total | Edit the amount; Unlink one |
| Possible duplicate in Cashcaval | Two Cashcaval entries fit one bank row exactly | Delete one; Link one and keep both |

**Matched** (EA-29): links the engine made in the last 14 days, newest first, each with "Undo". This
is where the user spot-checks automatic links.

**What the actions store.** Every action writes the external transaction's decision row and then
runs the engine for the account. Link, Link all and Move… write `confirmed`; Add, Add and edit,
Settle-up, Transfer…, Split… and the refund actions write `created` with the new entry. Not this,
Undo and Unlink add the entry to `rejectedEntryRefs`; when it was the link, the kind becomes
`rejected` and the row returns to the queue. Ignore writes `ignored` with the optional reason, and
Mark void writes `ignored` with the note "void". Keep mine sets `acceptedDifference`; Keep and
Dismiss set the conflict's bit in `dismissedConflicts`; keeping an automatic link's conflict turns
the link into a `confirmed` decision, so the dismissal stays with it. "Ignore everything before this
date" moves the account's Match from.

**Gemini's suggestions** (EA-46). From Unmatched ("Ask Gemini") or from a balance check that no
small set explains (EA-32), the user can ask Gemini to pair what the engine could not:

- The request holds the unmatched external transactions and the unlinked Cashcaval entries (§9) after
  the balance anchor (at most 100 of each, nearest first), pseudonymised as §11.2 says, and the
  difference to explain. Rows that the Suggested segment already proposes an entry for stay out, on
  both sides. For "transactions in the wrong account", the request adds the unlinked transactions of
  other accounts in the same currency whose amount equals an unmatched bank row's, and nothing else of
  those accounts. An equal number in another currency is another amount, and Move keeps the number. The
  dialog shows the terms and a "See prompt" link (EA-45).
- When suggestions from an earlier request are still on the device, "Ask Gemini" first offers to open
  them or to ask again. The page has an "Ask Gemini again" button as well.
- Cashcaval validates the answer (§7.8): every ID exists, each row is used once, amounts add up. It
  shows only what passes, each card marked "Gemini" with Gemini's reason in its own words. Above the
  cards sits Gemini's summary of why the balances differ, in its own words and marked as not checked
  by Cashcaval ("Gemini's own words. Cashcaval checks only the suggestions below."). The cards are:
  links
  ("same payment, 2 days apart"), groups, duplicates in Cashcaval, rows missing from Cashcaval, and
  transactions in the wrong account.
- Each card needs its own confirmation: Link, Add, Move, or "Delete one…", which asks which entry
  and confirms before deleting. A confirmed card writes the same decision the queue's own action
  writes, with the note "Suggested by Gemini". Reject hides that suggestion for good.
- Nothing is written before a confirmation, and a card is checked again against the current rows
  when it is confirmed: when a row was linked or deleted meanwhile, the card says so and goes away.
  A transaction of another account counts as linked when a bank row of any external account links it,
  and it no longer fits when it is in another currency or part of a composite.
  Suggestions that are neither confirmed nor rejected stay on the device for 30 days and are never
  synced (§6.6).
- Cancel, Back or a tap outside while Gemini works drops the answer: the suggestions of the earlier
  request stay.
- Unlinking the external account removes its suggestions, its rejected fingerprints and what its last
  request asked about.

**Add and edit** (EA-26): `AddTransactionPage` opens with the values and a banner above the form:
"From Northbank card · Nov 3 · −23.40". The account is the linked one and cannot change. The date is
the event date, with the notification's time when known and 12:00 otherwise. The title is the
renamed merchant, the category comes from the rename rule or associated titles, and the note is
empty. Saving records the decision `created`. The rename prompt (rename plan §4.2) appears when the
user changes the title.

"Add 5" in Unmatched quick-adds the rows whose category is known. The others go through a category
picker one by one.

### 5.7 Balance check, offset and readings (EA-31, EA-32, EA-38 to EA-40)

Shown on the external account page and as a line on the account card:

- **OK**: "Balance matches Northbank: −1,284.60 · checked 14:02".
- **Timing**: "Northbank shows 42.00 more spent. 2 recent payments aren't booked yet." Grey, not a
  warning.
- **Difference** (EA-31): both values with their times, and for a value the bank's app showed, the
  shown value and the offset ("app showed 3,715.40 available − limit 5,000.00"). Then "Difference
  12.50. Northbank shows 12.50 more spent. Both agreed on Nov 30." and "Most likely: Monthly card fee
  −12.50 on Dec 1, bank row not in Cashcaval", with its own action (Add). Below: "All 9 rows since Nov
  30" and "Balance history". When no small set explains the difference: "No single change explains
  the 31.80 difference. 9 scanned rows and 3 Cashcaval transactions since Nov 5 are unmatched." with
  "Review them" and "Ask Gemini" (EA-46). As a last resort, "Correct balance…" opens the existing
  Correct Balance page with the difference filled in.
- **Can't check** (EA-32): "Can't check the days since Nov 30. Only notifications cover them, and
  there's no balance reading since." with "Record balance" and "Upload a statement".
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
- **Balance plus another amount**: for an app that adds some other fixed amount.

The limit (or other amount) has a history with dates, because limits change: "From Mar 1, 2026:
5,000.00 · From Jun 1, 2025: 3,000.00 · + The limit changed". Each shown value is converted with the
amount in force on its own date, so old readings stay right after a change.

"Use it for" says which values are shown values: balances the user records and app scans (on by
default), the bank connection's available balance (on for cards, since banks usually report the
available credit there), and statements (off: statements print what is owed). "Includes pending
payments" (on by default) says the shown value already subtracts card payments that aren't booked
yet, so the check counts pending rows as it does for PSD2's expected balance. Even so, a hold that
no source reported can make the shown value differ for a few days; the check then reports timing
when recent unbooked payments explain it.

**Recording a balance (EA-39).** "Record balance" on the external account page or the balance check
opens a sheet. The user opens the bank's app and types the value it shows; the field's label follows
the account's setting ("Available credit in the app"). The time defaults to now and can be set back.
Before saving, the sheet shows the conversion and the comparison: "Balance: 3,715.40 − limit 5,000.00
= −1,284.60 · Cashcaval at 09:30 −1,272.10 · Difference 12.50", with the most likely cause. "Save reading"
stores it. A value that is further from Cashcaval than the offset itself, or that has the wrong sign for
the setting, asks "Did the app show available credit?" before saving.

**Balance history (EA-40).** The readings the user recorded and the balances sources reported
(booked balances, statement closings, app scan headers, API balances), newest first, each with
Cashcaval's balance at that time and ✓ or the difference. A tap on one of the user's readings opens it
to change the value or time, or to delete it (with a confirmation). Balances from sources are
read-only. Readings sync like other Cashcaval data. While a reading is the starting point, an outlined
card at the top shows "As of" its time, the change since that balance, and the balance expected now.

**Readings as the starting point.** The newest reading anchors later checks until a newer balance
arrives: the expected balance now is the reading plus every external transaction seen after it, from
any source, pending ones included. A reading that agreed with Cashcaval is also an agreement point, so
the explanation search starts after it (§7.5). Deleting or editing a reading recomputes every check
that used it.

### 5.8 Unlinking (EA-36, EA-37)

- **Unlink the external account**, from its page or from Edit account. The sheet states the counts:
  "Removes the external account, its 3 sources, 412 external transactions and their links, 4 balance
  readings and the credit limit, and the saved statement password on this phone. Your Cashcaval
  transactions stay, including the 58 created from it. Statement files in your Drive stay. Its 3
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
| Certificate rejected | The test | "Enable Banking didn't accept the key. Add the certificate to the application again, or forget the application below and start over." | Copy Certificate, Forget the Application |
| Login returned `server_error` or `access_denied` | Consent flow | "The bank login didn't finish." | Try again (new link) |
| IP echo unreachable | Silent; source detail | "Couldn't read this phone's address. The update counted as automatic." | None (§8.2) |
| No network | Silent | — | Retry with backoff |
| Notification template finds no amount | Source (EA-35) | "3 notifications couldn't be read." | Edit template |
| Notification access revoked | External account page | "Notification access is off." | Open settings, asking first (§5.4) |
| Statement totals don't add up | Preview (EA-09) | "22.20 is missing." | Review rows, Import anyway, Cancel; for a stored Gemini template also Ask Gemini for a new format, Send to the developers |
| Statement format unknown | Upload | "This format isn't supported yet." | Column mapping for CSV and XLSX; Gemini for PDF |
| Password-protected XLSX | Upload | "Cashcaval can't open password-protected Excel files. Save a copy without the password, or export CSV." | Pick another file |
| Old binary `.xls` file | Upload | "Cashcaval reads .xlsx files. Save this one as .xlsx or CSV first." | Pick another file |
| Wrong PDF password | Password prompt | "Wrong password." | Retry |
| Saved password doesn't open a statement | Password prompt | "The saved password didn't open this statement." | Type the new one; "Remember" replaces the saved one |
| Statement file not saved to Drive | Statement source, after an import | "The statement was imported, but Cashcaval couldn't save the file to Drive." | Try again. The import stays |
| A reading far from Cashcaval, or with the wrong sign | Record balance sheet | "Did the app show available credit?" | Change "Shown as", or save anyway |
| Scan rows don't parse (over 20 %) | Scan preview | "Most rows couldn't be read." | Ask Gemini for a template, Cancel |
| A template that fails its self-check after one repair | Scan preview | "Gemini's template doesn't read the samples the way Gemini does. Cashcaval won't use it." | Try again later, Cancel |
| Rows hidden from accessibility services | Scan source | "Meridian Pay hides its rows from Cashcaval." | None; use statements or notifications |
| Accessibility service turned off | Scan source | "Scanning is off in Android's settings." | Turn on |
| API key rejected (HTTP 401) | Source | "The Splitwise key no longer works." | Paste a new key |
| Gemini HTTP 402, 429 or invalid key | Where Gemini was asked | "Gemini refused: this project has prepaid billing and no credit left" (402), "too many requests" (429), "key not valid" | Fix in Gemini settings |
| Gemini's answer fails validation | Where Gemini was asked | "Gemini's answer didn't check out, so Cashcaval didn't use it: 2 suggested links name rows that don't exist." | Try again, or go on without it |
| Secrets missing on this device (restored backup) | Source | "Set up on this device to keep updating." | Set up |

### 5.10 Platforms

| | Android | iOS | Web |
|---|---|---|---|
| Statements (CSV, XLSX, PDF) | Yes | Yes | Yes (pdfrx has a web build; the XLSX reader is pure Dart) |
| Enable Banking | Yes, fetching device | View only (Keychain signing is possible later) | View only (Enable Banking's API sends no CORS headers) |
| Notifications | Yes | No (no notification access on iOS) | No |
| Saved statement passwords | Yes, per device | Yes, per device | Never: asked at every upload |
| Statement files in Drive | Yes | Yes | Yes |
| App scan | Yes | No | No |
| Other APIs (EA11) | Yes | Yes | Depends on each service's CORS, checked with its terms |
| View, review, balance check, readings, offset | Yes | Yes | Yes |
| Gemini templates and suggestions | Yes | Yes | Yes |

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

enum ExternalSourceKind { psd2, notification, statement, scan, api }

// What the bank's app shows as the balance (§5.7).
enum ExternalShownBalanceMode { balance, availableCredit, balancePlusAmount }

// Which copy of a statement the import kept in the user's Drive (§5.4).
enum ExternalKeptCopy { none, original, decrypted }

enum ExternalSourceStatus { active, paused, needsSetup, needsAttention, expired }

enum ExternalRowStatus { booked, pending, voided }

enum ExternalImportStatus { applied, removed }

enum ExternalTotalsCheck { notApplicable, passed, failed, acceptedByUser }

// What happens to a new notification or scan row that matches no Cashcaval transaction.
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
  other,
}

// statementTable: a column mapping for CSV and XLSX files. statementText: a PDF layout.
enum ExternalTemplateKind { notification, scan, statementTable, statementText }

enum ExternalTemplateOrigin { user, gemini, builtIn, cashewImport }

@DataClassName('ExternalAccount')
class ExternalAccounts extends Table {
  TextColumn get externalAccountPk => text().clientDefault(() => uuid.v4())();
  TextColumn get name => text().withLength(max: NAME_LIMIT)();
  IntColumn get kind => intEnum<ExternalAccountKind>()();
  TextColumn get institution => text().withLength(max: NAME_LIMIT).nullable()();
  // The linked wallet's currency code, lower case as in wallets.currency.
  TextColumn get currency => text()();
  // The Cashcaval account this external account mirrors. The app allows one external account per
  // wallet; consolidation resolves duplicates that a sync brings.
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
  // Review later by default: new rows wait in the review list, with no system notification.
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
  // notification {"packages": ["…"], "templatePk": "…", "number": "4821"};
  // scan {"package": "…", "templatePk": "…"};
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
  // The statement file kept in the user's Drive, set by the importing device after the upload.
  TextColumn get driveFileId => text().nullable()();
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
  // "e-" followed by the primary key of the row that founded it (§7.2.2).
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
  // Set when the user split or merged it by hand. The automatic merge leaves it alone.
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
  // Entries the user turned down, as stored refs. The engine never proposes them again for this
  // external transaction.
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

New `DeleteLogType` and `UpdateLogType` values go after `Tag` (8), the last value Cashew's files use,
in this order: `ExternalAccount`, `ExternalSource`, `ExternalSourceState`, `ExternalImport`,
`ExternalSourceRow`, `ExternalTransaction`, `ExternalMatch`, `ExternalMatchDecision`,
`ExternalBalance`, `ExternalBalanceOffset`, `ExternalParseTemplate`, then `MerchantRenameRule`
(rename plan). Their index values are assigned when EA1 merges, as §6.4 says.

Which deletions write logs:

- Unlinking an account writes one log, `ExternalAccount`. Every row below it goes with it (§6.5).
- Removing a source writes one `ExternalSource` log. External transactions left without rows are
  deleted with their own logs; their match and decision rows go with them.
- Statement and pending replacements write one log per deleted row, plus one per emptied external
  transaction.
- The engine never deletes match rows: "nothing found" is a row of kind `none`. This avoids a stream
  of delete logs as suggestions come and go.

### 6.4 Schema version and migration

Schema versions and log type values are assigned in build order when each step merges, in the
order of [README.md](README.md#build-order); any such number in this plan is a placeholder. EA1
takes the next free Cashcaval schema version, 1000 + n, written here as v100N, and the
next free log type values (§6.3). If no Cashcaval schema has landed yet, EA1 also sets
`PRAGMA application_id`.

The migration creates the tables and converts Cashew's notification configurations:

```dart
// In migrationSteps(...), generated by drift_dev from drift_schemas/drift_schema_v100N.json.
fromPreviousTo100N: (m, schema) async {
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
  await convertCashewScannerTemplates();
},
```

- The new `@TableIndex`es join `localIndexes`. Exports leave them out and `createLocalIndexes()`
  creates them on open, as it does for Cashew's indexes today (`tables.dart`).
- drift_dev writes `drift_schemas/drift_schema_v100N.json`,
  `test/generated_migrations/schema_v100N.dart` and the steps in `schema_versions.dart`.
- `databaseFileProblem` already accepts Cashcaval files up to `schemaVersionGlobal` and refuses Cashew
  files above 49.

### 6.5 Sync

- Every table above gets an entry in `syncedTables` (`struct/sharedSync.dart`).
- **Prerequisite: generic sync through a table registry.** `processSyncLogs` (`tables.dart`) handles each table by hand. EA0
  adds a generic path for registry tables: an upsert writes `table.map(row)` with
  `InsertMode.insertOrReplace` when the local row is older or missing, and a delete removes the row
  by primary key when its `date_time_modified` is older than the delete log. Cashew's tables can move
  to it later; the Cashcaval tables use only the generic path.
- **Parent tombstones.** `SyncedTable` gains `parents`, a list of (table, foreign key column). The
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
| Gemini suggestions not yet confirmed or rejected, the fingerprints of rejected ones (the newest 2,000), and what the last request of each account asked about | App-private file `externalGeminiSuggestions.json` (the browser's local storage on the web); suggestions expire after 30 days, and everything of an account goes when the account is unlinked on this device. Android's backup rules leave the file out | Gemini's output is not deterministic, so it stays out of the synced tables, which every device must compute alike (§6.1, principle 3) |
| Notification queue, recent notifications per app | Native app-private SharedPreferences file `CashcavalNotificationQueue` | Raw text of the user's notifications, including ones that are not transactions |
| Notifications that failed to parse, per source | SharedPreferences key `externalNotificationFailures`, outside `userSettings` | The same; kept 30 days, never synced |
| Fetch counters, "back off until", last user-present fetch, per bank | SharedPreferences key `externalFetchState`, outside `userSettings` | Per device and day; neither synced nor backed up |
| Scan session state | Memory | Transient |

A restored backup or a newly synced device has the sources but not their secrets. Such a source
shows "Set up on this device" when its `device_id` is not this device's `clientID` or its secrets
are missing.

### 6.7 Backups, exports and Cashew files

Cashcaval reads Cashew's exports, round-trips its own, and writes Cashew's format only through a
separate "Export to Cashew" action. Nothing else has to stay Cashew-compatible.

- **Cashcaval's own backups and exports** round-trip all external-account data. Backups, local Data
  Recovery snapshots and the shared sync database contain all the tables above, because they are
  part of `db.sqlite`; restoring one brings back every external account with its rows, matches,
  decisions, readings, offsets and templates. Device-local state (§6.6) is not in them, and neither
  are the statement files kept in Drive: those are the user's files in My Drive.
- **Export to Cashew** (the per-feature transform of EA0, K0 in the composite plan)
  leaves external-account data out: it drops `external_*` and `merchant_rename_rules`. The only
  exception is `scanner_templates`, whose rows it writes back as they were imported (below).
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

  The conversion runs on the migration, on every Cashew import, and once on the first start of the
  EA7 build, which picks up configurations that the debug page added in between. It skips scanner
  templates it already converted. The notification setup offers these templates ("Use a
  configuration imported from Cashew"), routed to the external account linked to their wallet.
- **`scanner_templates` stays, read-only.** Cashcaval stops reading it once EA7 ships, never writes to
  it, and keeps its rows for one purpose: Export to Cashew writes them back. Edits the user makes go
  to the converted Cashcaval templates, which Cashcaval's own backups carry. The table stays for good (§13,
  question 3).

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
| Statement | `s:<date>\|<amount>\|<normalised line text>#n`. For CSV and XLSX, the line text is the row's mapped description and note cells | No period in the key: an overlapping statement with the same text updates rows instead of adding them |
| Scan | `a:<date>\|<amount>\|<merchantKey>#n` | n comes from the aligned sequence (§7.3) |
| API | `w:<provider>:<the service's ID>` | Updated in place when the service changes the row (a Splitwise expense, a broker's cash movement) |

#### 7.1.3 Templates

A notification template's `definition`:

```json
{
  "type": "marked",
  "contains": ["Card ••", "paid at"],
  "pattern": "Card ••(?<number>\\d{4}): (?<amount>[\\d.,]+) (?<currency>[A-Z]{3}) paid at (?<merchant>.+)",
  "creditWords": ["received", "refund"],
  "decimalSeparator": "auto",
  "defaultCategoryFk": "12"
}
```

The template builder (EA-16) writes `pattern` from the words the user marked, with the fixed words
around them as anchors. `"type": "delimiters"` keeps Cashew's fields (§6.7). Amount parsing handles
`1.234,56`, `1,234.56` and `1234,56`, a sign, and currency codes or symbols. With
`"decimalSeparator": "auto"`, the decimal separator is the last `.` or `,` that is followed by
exactly two digits.

Scan templates hold a regex per field with named groups, number separators,
sign rules, void statuses, month names, and the view id and class of the list when the generic search
does not find it. Statement table templates (CSV and XLSX) hold the sheet name
for XLSX, the header row, the column mapping, the sign convention and the date format for text
cells. Statement text templates (PDF) hold a regex for a row's text (the cells of one text row joined by
two spaces), with named groups for the date, the amount or the debit and credit columns, and the
optional description, sign and balance. They also hold the date format, the decimal separator, how
unsigned amounts read, the patterns that read the printed totals (opening, closing, debits, credits)
and the statement period, and the words that recognise the layout. They hold no column x-ranges:
the rows' text carries the columns' order, and the regex names them. The template is stored as an
`ExternalParseTemplate` of kind `statementText`, with the issuer, and applies to any account's PDF
upload. A statement imported through one has the parser ID `statementText:<template pk>`. A new
template for a layout whose stored one no longer adds up is saved under the same key, so a layout has
one template and earlier imports still name it.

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
     be within 3 % of the other. This is a soft match: rule 5 must hold with similarity ≥ 0.5.
4. The dates agree:
   - both are true event dates: at most 1 day apart (time zones);
   - one comes from a booking date: booking minus event between −1 day and the account's posting
     delay D (§7.7, at least 5 days);
   - both come from booking dates: at most 2 days apart.
5. The merchants agree: equal display names after the rename rules, or similarity of the merchant
   keys ≥ 0.5, or one side has no merchant and the amounts matched by a or b.
6. `e` is not merge-locked.

#### 7.2.2 Assigning a batch

The rows of one import come from one source.

1. Candidates for a row: external transactions of the account dated within 6 days of it.
2. Keep the pairs where `fits` holds. Cost = |date gap in days| + |amount gap| / 100 − 3 × similarity
   The amount gap is 0 for original-amount matches and the converted gap for
   soft ones.
3. Sort by cost, then by row date, row key and external transaction key. Take pairs greedily: each
   row once, each external transaction once.
4. Each row left over founds a new external transaction with primary key `"e-" + row.pk` and
   `dateCreated = row.firstSeen`.
5. Recompute the merged values of every external transaction the batch touched (§7.2.4).

#### 7.2.3 Consolidation

Runs after each import, and after each sync that brought external rows, on whichever device did it.

1. Delete external transactions without rows, with their match and decision. During an import,
   emptied external transactions wait until the import's new rows have tried them (§7.3), so links
   survive a re-upload.
2. Find pairs of external transactions in one account that are not merge-locked, share no source,
   and where every row of the one with fewer rows fits the other. Rank the pairs by the cost of their
   primary rows and take them greedily, cheapest first.
3. Merge each pair. The survivor is the one created first, then the one with the smaller key. Rows
   move to the survivor. A decision moves only when the survivor has none. When both have different
   decisions, the survivor's stays and the queue shows a "Sources disagree" conflict that names the
   other Cashcaval transaction.
4. Recompute the survivor and delete the other one (one delete log; its match and decision go with
   it).

Each step depends only on synced data, so two devices that run it on the same data make the same
writes.

#### 7.2.4 Merged values

| Field | Taken from |
|---|---|
| Amount, original amount and currency | The first row that has it, in the order: PSD2 booked, statement, API, PSD2 pending, scan, notification |
| Event date | A row with a known time (a notification); else the first true event date in the order scan, PSD2, statement; else the earliest booking date |
| Booking date | PSD2 booked, then statement |
| Status | Voided when the first row in amount order is voided; else booked when any row is booked; else pending |
| Counterparty | The first non-empty one in the order scan, PSD2, statement, notification, API. Scans carry the bank's cleaned names |
| Display name, rename rule | The first rule hit, trying rows in counterparty order; else the fallback name of the chosen counterparty (rename plan §6.7) |
| MCC | Any row that has one |
| Sources disagree | Two rows' amounts in one currency differ by more than half a minor unit |

The external transaction row is written only when one of these values changes.

### 7.3 Replacement per source

| Source | Rule |
|---|---|
| Statement | An import covers [period start, period end] by posting date. A row with the same `sourceRef` is updated in place. The source's other rows inside the period are deleted; rows outside it stay. Rows of other sources are never deleted by a statement, inside its period or not; one that the statement lacks may be waiting for a later statement (§7.7). External transactions that lose their statement row keep their other rows. Those left empty wait: the import's new rows try them first, then the other candidates. Empty ones that nothing joined are deleted |
| PSD2, booked | Upsert by `sourceRef`. A fetch never deletes a booked row. When a later fetch over its date no longer returns it and a new booked row with the same amount and day appears, the queue shows "Possible duplicate from the bank" (some banks change a row's ID when they book it) |
| PSD2, pending | The source's pending rows that a fetch no longer returns are deleted. Their external transaction keeps its other rows, usually the notification, which the booked row then joins |
| Scan | Rows with the same `sourceRef` are updated and new ones are inserted. The source's other rows are deleted only on the days the scan read in full: strictly between its oldest and its newest day, without the days that a row which did not parse may belong to, and none when the scan skipped rows or the list is not in date order (§5.4). The snapshot merge places each snapshot where all overlapping rows agree, in their texts and in their dates where both are known, so identical rows keep their count, on one day or across days |
| Notification | Append only. The same `sourceRef` updates the row |
| API | Upsert by the service's ID. A row the service reports deleted (a Splitwise expense with `deleted_at`) deletes its row. A service whose history covers only a window is complete only for that window |

### 7.4 Matching against Cashcaval transactions

#### 7.4.1 Inputs

For external account A, linked to wallet W:

- **External transactions** of A dated on or after Match from, not voided, with no decision of kind
  `confirmed`, `created` or `ignored`.
- **Cashcaval candidates**: the Cashcaval entries of W (§9). Each qualifying transaction of W gives
  `entryRefOf(t)`: its composite when it is an item, else the transaction itself. A composite is
  therefore one candidate, with its total, and its items never stand alone. A transaction qualifies
  when it is
  - paid (lent and borrowed entries use Cashew's inverted `paid` flag, which already counts them
    while open). `skip_paid` doesn't count: Cashew sets it on every ordinary transaction, and a
    skipped scheduled entry is unpaid anyway;
  - dated between Match from minus 12 days and tomorrow;
  - not a balance correction, unless it is a transfer leg (`paired_transaction_fk` set). The legs of
    a plain transfer, a transfer item inside a composite, and the paired leg that another account's
    transfer item keeps in W all count, so settle-ups and friends' shares can be matched;
  - in an entry that no other external transaction links (§7.4.4), except inside a group.
- A decision's rejected entries are left out for that external transaction.
- An entry's amount, date and name come from `resolveEntry(db, ref)`: for a composite, the sum of
  its items, transfer items included (or its locked total), its shared date, and its name.

The gap is the Cashcaval date (local day) minus the event date, in days. Similarity, from 0 to 1,
compares the entry's name (a transaction's title or a composite's name) and note with the
external display name, raw counterparty and note. The stop words include legal forms (SRL, SA, LTD,
GMBH, INC).

#### 7.4.2 Passes

Each pass uses a Cashcaval entry at most once. Within a pass the cheapest pair wins, with cost =
|gap| + |amount gap| / 100 − 3 × similarity. Ties go by external date, then key.

| # | Rule | Gap window | Output kind |
|---|---|---|---|
| 0 | Keep earlier automatic links that still pass pass 1's test | −4 to +4 | `autoLinked` |
| 1 | Exact amount | −4 to +4 | `autoLinked` when §7.4.3 holds, else `suggested` |
| 2 | Exact amount | −12 to +12 | `suggested` |
| 3 | 2–3 external transactions sum to one Cashcaval transaction. Mixed signs only when all were booked the same day. Rows that share a `groupRef` go first. Skipped above 14 candidates in the window | ±3 around the Cashcaval date; ±12 when all were booked the same day, such as interest and its tax | `groupSuggested`: one match row per external transaction, with one `groupId` |
| 4 | One external transaction equals 2–4 plain transactions of W, transfer legs included | ±3 | `splitSuggested`, only once composite transactions exist. "Combine" calls `combineIntoComposite` (§9) |
| 5 | Same direction, amount within 5 % (at least 1.00) | −2 to +2 | `suggested`, "amount differs" |
| 6 | Exact amount in another wallet | −4 to +4 | `otherAccountSuggested` |
| 7 | Leftover rules: opposite amounts in two linked accounts within 3 days, or exchange pairs on the same day; an unpaid past-due recurring entry within 5 % (at least 0.50) and 7 days, or sharing a name word within 3 days; a credit whose merchant key matches an earlier debit of at least that amount within 90 days, unless the row is from a person | As stated | `transferSuggested`, `markPaidSuggested`, `refundSuggested` (the last only once linked transactions exist) |
| — | Nothing found | | `none` |

Pass 5 runs after the group passes: run earlier, it takes rows that belong to an exact group.

Suggestions are computed afresh on every run. The order of pairs is fixed by cost, date and key,
so a suggestion stays put unless the data changes; only automatic links are kept by pass 0. A row
from a person with no candidate in W stays `none`: Unmatched offers Settle-up first (§5.6).

#### 7.4.3 Automatic links

A pass-1 pair is linked without asking when all of these hold:

- the account's "Link automatically" is on;
- the gap is between −3 and +2 days;
- similarity ≥ 0.5, or the Cashcaval title equals the display name, ignoring case;
- it is unique: no other pass-1 candidate of this external transaction costs less than the pair's
  cost plus 1.0, and no other external transaction that could take this Cashcaval transaction does
  either.

Everything else is a suggestion. Groups are never linked automatically.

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
whose amounts stop agreeing, after the user edits the Cashcaval transaction, drops back to a
suggestion; a link the user confirmed stays and shows "Amounts differ". Rows the engine no longer
looks at (voided, or before Match from) get kind `none`; rows with a decision that settles them keep
their match, so Matched can still say when they were linked.

A decision runs the engine for its account at once, so the queue shows the next candidate. A sync
runs it for every account after consolidation, and the results go up with the sync. Otherwise a
watch on transactions, composites, external transactions, decisions and external accounts runs it
2 seconds after the last change; the composite plan's split and merge callbacks (§9) commit with the
split or merge. Runs with more than 400 external transactions, such as two years of PSD2 history,
compute the passes on a background isolate (`compute`; in place on the web).

#### 7.4.6 Conflicts

Conflicts are computed when the queue is read, not stored. The user can dismiss some; their bits go
into `dismissedConflicts`.

| Bit | Conflict | Test |
|---|---|---|
| 0 | Amounts differ | Linked, the amounts differ by more than half a minor unit, no accepted difference |
| 1 | Not confirmed by the bank, or Not on the statements | No booked PSD2 row and no statement row, and complete imports cover the whole posting window [event day, event day + D] (§7.7). The title names the covering source |
| 2 | Sources disagree | `sourcesDisagree` is set |
| 3 | Cashcaval transaction deleted | The decision names an entry that `resolveEntry` no longer finds |
| 4 | Group doesn't add up | Several external transactions link to one Cashcaval entry, and their sum differs from its total |
| 5 | Possible duplicate in Cashcaval | Two Cashcaval entries with the same name are pass-1 candidates at gap 0 for one external transaction |
| 6 | Possible duplicate from the bank | §7.3, PSD2 booked |

### 7.5 Balance reconciliation

#### 7.5.1 Shown values and balances

- `offsetAt(d)`: 0 when the account's `shownBalanceMode` is `balance`; otherwise the amount of the
  `external_balance_offsets` row with the latest `effectiveFrom` on or before day d, or 0 when there
  is none.
- `balanceOf(row)`: for a row whose type is in `offsetAppliesTo`, `row.amount − offsetAt(row's day)`;
  for any other row, `row.amount`.
- `includesPending(row)`: true for `expected` and `interimAvailable`, and for shown values when
  `shownIncludesPending` is set.
- Nothing is stored converted. Changing the limit history changes the balances computed from old
  rows at once, and every device computes the same values.
- Defaults when an account is linked: a card gets `availableCredit` with `offsetAppliesTo` = {reading,
  appScreen, interimAvailable}; any other kind gets `balance` with {reading, appScreen}. The balance
  mode has no offset, so those bits only make readings and app scans follow
  `shownIncludesPending`: bank apps usually show the balance less card payments not booked yet.

#### 7.5.2 The check

Inputs:

- The newest balance row `b` at time `t`. On the same day, a `closingBooked` or `statementClosing`
  row comes first, then `reading`, then `interimAvailable` or `expected`, then `apiBalance`, then
  `appScreen`. On a card with two PSD2 balances of opposite sign, the negative one.
- `K(t)`: the sum of W's paid transactions dated up to `t`, without currency conversion (as
  `watchTotalOfWalletNoConversion` sums), balance corrections included. For day balances
  (`closingBooked`, `statementClosing`), `t` is the end of that day; for readings and fetched
  balances, the minute they were true.

Steps:

1. **What to compare.** With no balance row, the result is "Can't check". Otherwise:
   - When `b` is a reading, or complete sources cover the days from `t` to now, Cashcaval carries `b`
     forward: the bank value is `balanceOf(b)` plus the external transactions with an event time
     after `t`, pending ones included (and, when `includesPending(b)` is false, pending ones from
     before `t` too), and the Cashcaval value is `K(now)`. When the rows after `t` change the value, the
     card adds "Expected now" with the carried value. The reading stays the starting point until a
     newer balance row arrives.
   - Otherwise Cashcaval compares `balanceOf(b)` with `K(t)` at `t` only. When `t` is more than 2 days
     ago, the card says "Can't check the days since Nov 30", with "Record balance" and "Upload a
     statement" (EA-32).
2. **Difference.** `d0` = the bank value − the Cashcaval value. Below half a minor unit, the result is OK.
3. **Timing.** If the unlinked external transactions of the last 2 days before `t` sum to `d0`, the
   result is Timing. Pending ones count when `includesPending(b)`.
4. **Anchor.** Walk back day by day from `t` to Match from. `Bank(d)` is `balanceOf(b)` minus the
   external transactions that `b` includes and that were booked after `d` (booking date, else event
   date). The anchor is the latest `d` on which `Bank(d)` and `K(d)` agree. Every balance row is also
   a direct checkpoint at its own time: a statement's closing balance (with §7.5.3), a booked
   balance, and a reading that agreed with Cashcaval when it was taken.
5. **Candidates** after the anchor, each with its effect on `K`:
   - an unlinked external transaction `x`: `+x.amount` (adding it);
   - a Cashcaval entry of W that no external transaction links: minus its total (deleting it; a
     composite counts once, as one entry);
   - a linked pair whose amounts differ: `x.amount − total(k)`;
   - a past-due, unpaid recurring entry of W: `+amount` (marking it paid).
6. **Smallest explanation.** The smallest set of up to 4 candidates whose effects sum to `d0`. Sizes
   1 and 2 are searched directly, sizes 3 and 4 by meet-in-the-middle over pair sums keyed in minor
   units, over at most 150 candidates (the ones nearest to `t`).
   - One smallest set: "Most likely: …", with an action per item.
   - Two or three sets of the same size: state the amount and list the candidates without picking
     one. With more, so many combinations fit that none says anything, and the
     result is the same as none.
   - None: "No single change explains it", with "Ask Gemini" (EA-46).
   - When no complete source covers the days after the anchor, the card adds "Rows from
     notifications and scans may be missing."

Rows before the anchor have netted out and are never candidates.

#### 7.5.3 Statement checkpoints

A statement's closing balance holds the payments posted by its last day. Payments made before that
day and posted later are not in it, but Cashcaval has them. The checkpoint therefore compares the closing
balance with `K(end) − w`, where `w` is the sum of the Cashcaval transactions dated up to `end` that are
linked to external transactions awaiting a later statement (§7.7). EA-42: `K(Nov 5)` is −1,332.20,
the three waiting payments sum to −71.50, and −1,332.20 − (−71.50) = −1,260.70, the closing balance.

### 7.6 Worked examples

All data is invented.

**Example 1: one purchase, three sources.** External account "Northbank card", linked to the Cashcaval
account "Card".

| Row | Source | Arrives | Values |
|---|---|---|---|
| N1 | Notification | Nov 3, 18:42 | "Card ••4821: 23.40 RON paid at ZIPRIDE*TRIP". Event Nov 3, 18:42 (time known); −23.40; merchant key `ZIPRIDE*TRIP`; pending |
| P1 | PSD2 | Nov 5 | `entry_reference` 771204, DBIT 23.40, `transaction_date` Nov 3, `booking_date` Nov 5, text "POS 03/11/2026 ZIPRIDE*TRIP AMSTERDAM NL". Merchant key `ZIPRIDE*TRIP` (country and city stripped); booked |
| S1 | Statement | Dec 2 | Line "03.11 05.11 ZIPRIDE*TRIP AMSTERDAM 23.40". Event Nov 3, booking Nov 5 |

- N1 founds E1 = `e-<N1>`, pending.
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
- If only P2 had come (the second payment declined), E3 would stay pending. Once a complete import
  covers Nov 9 (Nov 4 plus 5 days), E3 shows "Not confirmed by the bank".

**Example 3: foreign currency.** Nov 12, 19:05, notification N4: "Card ••4821: 12.00 EUR paid at
BOOKNOOK LISBOA". Its row has no RON amount and an original amount of −12.00 EUR. Nov 14, PSD2 row
P4: −61.18 RON, with text that holds "Amount, 12.00 EUR, Settlement amount, 61.18 RON, Rate,
5.0983". The bank's parser fills P4's original amount, −12.00 EUR.

- Rule 3b: the original amounts are equal. P4's event date is Nov 12, and the merchants agree. P4
  joins N4's external transaction, which takes −61.18 RON from P4 and 19:05 from N4.
- Without an original amount in P4, rule 3c applies: 12.00 EUR at the day's rate of 4.97 is 59.64
  RON, and 61.18 is 2.6 % above it, within 3 %. Similarity is 1.0, so the soft match holds.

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
- At 18:00 a notification brings "Café Luna" −9.50 (pending), and the user enters it in Cashcaval. The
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
  Mark void and Keep.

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
| Awaiting statement | A complete statement import has `e` inside its period, and its period ends before `e + D` | "◷ by <next statement's expected end>" in EA-42 and the "Awaiting" filter |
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

Gemini is used in three places, each only when the user asks: a statement template (EA-10), a scan
template (EA-44), and suggestions for unmatched rows (EA-46). Cashcaval never calls Gemini in the
background or on its own; every request starts from a button the user pressed in an "Ask Gemini"
sheet. Each uses the user's own key and asks for consent before its first use of that
kind (§11.2).

**One request object.** For each use, one builder returns a `GeminiRequest`:

```dart
// Everything a Gemini call sends. The Prompt Preview page and the send path both take this
// object, so the preview always shows what is sent.
class GeminiRequest {
  final String purpose; // "statementTemplate", "scanTemplate" or "reconcile"
  final String instructions; // the system instruction
  final List<String> data; // text parts: sample rows, rows to pair, context lines
  final List<GeminiAttachment> attachments; // name, MIME type, bytes; empty for scans
  final Map<String, Object?> responseSchema;
  final String model;
  final double temperature;
}
```

- `GeminiClient.send(GeminiRequest)` is the only code that turns a request into an HTTP body. No
  builder writes JSON for the API itself.
- Each builder takes its instructions from `geminiPrompt(purpose)`. Each kind adds its built-in
  prompt to `builtInGeminiPrompts`, and the user can change it on the Gemini Prompts page
  ([gemini-prompts.md](gemini-prompts.md)).
- **Prompt Preview** (EA-45) renders the same object in three sections: Instructions, Data (each
  text part as it will be sent) and Attachments (name, type, size and, for images, pixel size; "None"
  when empty). The page scrolls; Copy copies all of it as plain text. The composite plan's receipt
  scan (its step C8) uses the same object, sheet and page; whichever step lands first builds them.
- A test builds each kind of request, serialises it through the client's body encoder, and checks
  that every text part and attachment in the body appears in the preview, and nothing else.

**Scan templates** (EA-44):

- Data: the account's currency and up to 10 rows of the failing screen as text, headings and noise
  rows included. With "Mask digits" on (default), each digit becomes another digit chosen by a
  seeded generator, so separators, signs, lengths and date shapes stay; the sheet shows the masked
  rows, which are exactly what is sent. Merchant names and status words are not masked.
- The answer: a template (a regex per field with named groups, number separators, sign words, void
  statuses, the heading shape) and Gemini's own parse of every sample row.
- Self-check: Cashcaval runs the template on the samples and compares with Gemini's parse field by
  field (dates by their printed text when the digits are masked). Disagreeing rows go back once with both results ("repair"). A template that still disagrees
  is rejected. A template that passes is shown on the scan preview for the user to confirm, then
  stored per app package and app version with its samples.
- Later scans use it on-device. When the share of unparsed rows on transaction screens rises above
  20 % after an app version change, the preview offers to ask again with fresh samples.

**Statement templates** (EA-10): the data is the statement's text lines with their positions, with
digits masked as for scan templates (`digitMask.dart`); the answer is a text template (§7.1.3: a row
regex with named groups, the formats and the patterns of the totals), validated against a JSON
schema before it is used. The request carries up to 260 text rows, with the digits masked unless the user
turns "Mask Digits" off. Cashcaval runs the template on the real statement. A template is rejected when its
answer breaks the schema, when its regexes or formats do not compile, when a regex repeats a group
that contains another unbounded repeat (`patternSafety.dart`; such a regex can take exponential
time), when the statement is not recognised by it, when it reads no rows, and when the totals it
reads disagree with the rows it parsed. A statement that prints no totals leaves the check at "not
applicable": the template is accepted and shown as unchecked. A rejected template gets one repair
round: a second request, behind its own Ask Gemini confirmation, that carries the previous template
and a report of what was wrong (no figures from the statement) and the rows that no pattern read,
masked the same way. A template that is still rejected ends in "Send to the Developers". The user
confirms the preview of parsed rows before anything is stored.

**Suggestions for unmatched rows** (EA-46):

- Data: the difference to explain (bank minus Cashcaval), and the unmatched external transactions and
  unlinked Cashcaval entries after the anchor (at most 100 each, nearest first), each as one line
  `token | day | amount | text`. The token is `x1…` for a bank row, `c1…` for an entry of the account and
  `o1…` for a transaction of another account, instead of the key. The day counts from the anchor day
  instead of the date. The text is at most 80 characters. Names of people are replaced by placeholders
  ("Person 1"), long numbers are masked with the digit mask, and a leak check refuses
  to send while a known person's name remains. A long number has 5 digits or more in a row, or 9 or
  more in groups with a single space or dash between them ("1234 5678 9012 3456", "0722-123-456"), so
  a date stays readable. Digit groups that the bank prints after a person's name are not part of the
  name: the mask covers them, and the leak check ignores them. The people are the counterparties of the account's bank
  rows that look like a person (§5.6, rows from people); merchants and titles go as they are, because
  the pairing needs them. The leak check runs when the request is built and again in the send path, and
  a request that fails it is not sent.
- The answer: a list of suggestions, each a kind (`link`, `group`, `duplicate`, `missing`,
  `wrong_account`), the tokens it uses, a reason, and optionally the amount it explains, and after
  them a `summary`: two to four plain sentences for the user about why the balances differ, naming
  the causes the suggestions cover and what they leave unexplained. The response schema lists the
  kinds and the request's tokens, and asks for the summary after the suggestions. Cashcaval trims the
  summary to 700 characters and puts the people's names back, on the device only. It does not check
  the summary against the rows, and the page says so. The summary is kept with the saved run (§6.6)
  and shown above the cards.
- Validation, on-device: every token exists; no row appears in two suggestions; a link or group adds
  up within half a minor unit; a duplicate's two Cashcaval rows have the same amount and dates at most a
  day apart; a claimed explanation of the difference equals the suggestion's own effect on the balance
  (§7.5.2: adding a bank row adds its amount, deleting an entry removes it, moving an entry in adds it).
  Suggestions that fail are dropped and counted ("2 of Gemini's suggestions didn't check out").
  Suggestion shapes: a link has one bank row and one entry; a group has two or more bank rows and one
  entry; a duplicate has two entries and optionally the bank row they match; missing has one bank row;
  wrong account has one bank row and one entry of another account in the same currency. Cashcaval
  computes what a suggestion explains itself, so a card never shows Gemini's arithmetic.
- What passes is shown in EA-46 and kept on the device (§6.6). Confirming one writes the same
  decision as the queue's own action, with the note "Suggested by Gemini". Rejecting one stores its
  fingerprint (kind and the rows' keys), so the same suggestion is not shown again.

---

## 8. Background work

### 8.1 When work happens

| Work | Trigger | How often | Conditions |
|---|---|---|---|
| PSD2 fetch, user present | App start or resume when the last fetch is over 30 minutes old; pull to refresh on the account or external account page; "Update now" | As the user acts | Sends PSU headers, so it does not count toward the bank's 4 a day |
| PSD2 fetch, background | WorkManager periodic work | Every 8 hours with 2 hours of flex, so at most 3 a day per bank | Network connected, battery not low. No PSU headers |
| PSD2 history fetch | Right after a consent | Once | Foreground, within the hour after the consent |
| Notification capture | `CashcavalNotificationListener` | Per notification | Native; keeps the last 100 of all apps, queues only allowed packages |
| Notification processing | App start and resume, and each notification while the app runs; otherwise a one-time job | Per notification; the job batches 10 seconds | §8.3 |
| API fetch, per service | App start when the last fetch is over an hour old; WorkManager every 12 hours | At most 2 background fetches a day | Network connected |
| Renewal reminders | Local notifications scheduled at `valid_until` minus 14, 7 and 1 days | 3 per consent | Rescheduled after each renewal |
| Consolidation and matching | After imports and syncs | — | UI isolate; large runs in `Isolate.run` |
| Statement upload, scan, readings, Gemini requests | User only | — | — |
| Statement file upload to Drive | Right after an import | Once per import, retried on the next app start when it failed | Network connected |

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
  granted, whether or not Cashcaval's process runs, and binds it again after a reboot.
- The service declares the `conversations` and `ongoing` filter types as unsupported, so from
  Android 12 chat messages and ongoing notifications never reach it. Notification access itself is
  all or nothing: the system's grant dialog always says that the app can read every notification
  and act on them, and no read-only form of the permission exists.
- Every notification (except ongoing ones, group summaries and Cashcaval's own) joins the recent list:
  the last 100 of all apps together, with each app's label. Its package is then checked against the
  allow-list, which Dart writes into native SharedPreferences. During a notification setup (§5.4)
  the last 50 per app are also kept as samples until the setup ends or 24 hours pass. For an allowed
  package the service stores {key, package, post time, title, text} in the queue (at most 500
  entries, 30 days) and in the per-app sample list, and logs the post for diagnostics (§5.4).
- When the Flutter engine is attached (the app is open), the service passes the notification to Dart
  over an `EventChannel`, and Dart handles it at once.
- Otherwise the service enqueues a unique one-time WorkManager job (`CashcavalBackgroundWorker`) with a
  10-second delay, which batches bursts. Expedited work can't be delayed, so the job is ordinary
  work. The job starts a Flutter engine without a UI at the Dart entry point `cashcavalBackgroundMain`,
  which drains the queue, parses, writes rows, merges and matches, and posts a notification only for
  accounts set to "Ask me" or "Add at once" (EA-17). A notification that arrives while a job runs
  makes the job run once more when it ends.
- Some vendors stop background services to save battery. The notification setup links to Android's
  battery optimisation settings and explains why.

### 8.4 One database writer at a time

Drift's streams do not see writes made through another isolate's connection. A background job
therefore works on the database only while no UI isolate runs. The activity sets a native flag when
it configures its Flutter engine and clears it when it cleans the engine up: the UI isolate lives as
long as the engine, also while the activity is stopped, and it drains the queue itself. The job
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
- New dependency: `androidx.work`. Cashcaval's own worker starts the engine without a UI, so no Flutter
  plugin is needed for it.
- iOS and web do no background fetching in this plan.

---

## 9. Interface with composite and linked transactions

The other plans own composite transactions (one purchase split into items) and linked transactions
(refunds, cashback, reimbursements, deposits and deposit refunds). This section states only what
external accounts need from them.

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
   - The mapping-store callbacks, which EA5 registers: `onSplit(transactionPk, compositePk)` rewrites
     every decision and match that names `t:<transactionPk>` to `c:<compositePk>`, rejected refs
     included; `onMerge(compositePk, transactionPk)` does the reverse; `onDeleted(ref)` runs the
     engine, and a decision that named the ref shows "Cashcaval transaction deleted" (§7.4.6). The
     rewrites are user actions, so they write decision rows in the same database transaction as the
     split or merge (§6.1, principle 2).
   - `combineIntoComposite(List<String> transactionPks)`: turns 2–4 transactions of one account into a
     composite and returns its ref. Split suggestions (pass 4) use it; the decision becomes
     `confirmed` with the ref. A transfer leg among them becomes a transfer item with its pair, which
     is the common case of a shared bill: the user's share as an expense item plus the friends'
     share as a transfer item to the pending reimbursements account.
   - `openCompositeEditor(total, walletPk, date, title)`: for "Split…" on an unmatched row. It returns
     the new ref once the user saves, and the decision becomes `created`. The composite gets
     `source = external` and the bank amount as its locked total.
3. **Transfer items and paired legs are mappable.** A transfer item belongs to its composite, so a
   bank row in the composite's account maps to the composite. Its paired leg is a plain transaction
   in the other account (no `composite_fk`), so an external account that mirrors that account, such
   as a Splitwise account linked to the pending reimbursements account, maps its row to the leg
   directly (`t:<legPk>`). The legs of a plain transfer map the same way, each in its own account.
4. **From linked transactions:** `addAsRefund(targetPk, {amount, date, walletPk, type})`, with `type`
   one of the linked plan's `TransactionLinkType` values: `refund`, `cashback` or `reimbursement`.
   - Refund suggestions (pass 7) call it with `refund`, or `cashback` when the row's kind hint says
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
5. **From historical exchange rates** (`struct/exchangeRateHistory.dart`, built in that plan's
   FX1–FX8):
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
   - `clearStatementRate(transactionPk)` runs when a mapping is removed (Undo, Not this, Unlink,
     unlinking the account or the source); it leaves a rate the user set.
6. **Until those features ship**, every entry is a plain transaction (`t:<pk>`), pass 4 is off,
   "Split…" and the refund actions are hidden, and the queue offers Link to one, Add, or Ignore.
   Refs written before composites ship stay valid, and the callbacks move them when the user splits.
7. **Transfers** between two linked accounts map leg by leg: each external transaction maps to the leg
   in its own wallet. `paired_transaction_fk` stays as it is.

---

## 10. Code plan

Milestones in order. Each is one reviewable series that ends with `flutter analyze`, the tests below,
and a manual run on the emulator with invented data. Sizes: S days, M one to two weeks, L several
weeks.

| # | Milestone | Size | Needs |
|---|---|---|---|
| EA0 | Shared prerequisites | M | — |
| EA1 | Data model | M | EA0 |
| EA2 | Merge engine | M | EA1, rename plan R1 |
| EA3 | Statement upload (CSV and XLSX), statement files in Drive, and the external account screens | L | EA2 |
| EA4 | PDF statements, saved passwords and decrypted copies | M | EA3 |
| EA5 | Matching and the review queue | L | EA3; rates plan FX3 for statement rates |
| EA6 | Balance check, offsets and readings | M | EA5 |
| EA7 | Notification source | L | EA5 |
| EA8 | Enable Banking | L | EA5; the callback page and IP echo on cashcaval.cvjd.me |
| EA9 | App scan, and Gemini templates for scans and PDF statements | L | EA4, EA5, the Gemini key in secure storage |
| EA10 | Gemini reconciliation | M | EA6, EA9 |
| EA11 | Other APIs, one service at a time | S–M per service | EA5; that service's terms checked |

Statement import comes first: it needs no external service, works on every platform, and exercises
the whole model (imports, periods, replacement and merge). EA3 and EA4 cover every statement file
type; EA5 adds matching and EA6 the balance check, so statements alone are useful before any other
source exists. Then come the sources that need a phone or an outside service: notifications,
Enable Banking and the app scan. Gemini arrives with the scan, the first place that needs it, and
reconciliation follows. API sources come last, each after its service's terms are checked (§5.4).

### EA0 Shared prerequisites

- `struct/sharedSync.dart`, `database/tables.dart`: the generic registry path in `processSyncLogs`
  and parent tombstones (§6.5).
- `struct/secureSecrets.dart`: a small wrapper over `flutter_secure_storage` (new dependency). Move
  the Gemini key into it.
- The first Cashcaval schema bump with `PRAGMA application_id`, and Export to Cashew with
  one transform per feature (§6.7), if the composite plan's K0 has not done them.
- Tests:
  - `test/shared_sync_test.dart`: a test-only parent and child table in the registry. Deleting the
    parent writes one log; the child disappears on both sides and is not re-uploaded.
  - `test/secure_secrets_test.dart`: the wrapper against a fake store; secrets never appear in the
    settings JSON.

### EA1 Data model

- New: `lib/database/externalTables.dart` (§6.2, with `CashcavalEntryRefConverter` for the stored
  `t:`/`c:` refs; until composites ship it writes `t:` refs only),
  `lib/database/externalAccountsDao.dart` (watch accounts, sources with states, rows and external
  transactions with their match and decision; insert and update helpers that write delete logs;
  unlink).
- `database/tables.dart`: the tables in `@DriftDatabase`, `schemaVersionGlobal = 100N`, the migration
  step and `convertCashewScannerTemplates()`, the new log types, and `deleteWallet` unlinking first.
- `struct/sharedSync.dart`: registry entries with parents.
- The external accounts transform for Export to Cashew: drop `external_*` and
  `merchant_rename_rules`, keep `scanner_templates` rows as imported (§6.7).
- Generated: `drift_schemas/drift_schema_v100N.json`, `test/generated_migrations/schema_v100N.dart`,
  `database/schema_versions.dart`.
- Tests:
  - `test/migration_test.dart`: from 49 to 100N the tables exist, the indexes are created on open,
    and scanner templates convert once (running the conversion again adds nothing).
  - `test/external_dao_test.dart` (in-memory database): add an account, a source and rows; unlink
    writes one delete log and removes the children.
  - `test/shared_sync_test.dart`: two in-memory databases exchange accounts, rows and decisions; an
    account deleted on one side disappears on both.
  - `test/round_trip_test.dart` and `test/backup_compatibility_test.dart` still pass: a Cashew v49
    file opens, with empty external tables. A Cashcaval backup with rows in every external table
    restores them unchanged.
  - `test/cashew_export_test.dart`: Export to Cashew holds no external table and no rename rule, and
    its `scanner_templates` rows equal the imported ones, also after the converted templates were
    edited.

### EA2 Merge engine

- New: `lib/struct/merchantNames.dart` (`normalizeMerchant`, `textSimilarity`; shared with rename
  plan R1), `lib/struct/external/parsedRow.dart`, `merge.dart` (`fits`, batch assignment,
  consolidation, merged values), `replacement.dart` (statement periods, pending rows, scan days),
  `externalImporter.dart` (applies one import in one database transaction: upserts, deletions,
  merge, consolidation).
- Tests:
  - `test/external_merge_test.dart`: examples 1–4, soft FX, merge-locked transactions, sources that
    disagree.
  - `test/external_consolidation_test.dart`: two in-memory databases import different sources of the
    same purchases in different orders and sync. Both end with the same external transactions, the
    same keys and values, and decisions moved to the survivor.

### EA3 Statement upload (CSV and XLSX), files in Drive, and the external account screens

- New pages under `lib/pages/external/`:
  - `externalAccountsPage.dart` (EA-04), `externalAccountPage.dart` (EA-05),
    `linkExternalAccountSheet.dart` (EA-03), `addSourceSheet.dart` (EA-06);
  - `statementUploadPage.dart` (file, parser choice), `statementColumnsPage.dart` (EA-11, with the
    Sheet field for XLSX), `statementPreviewPage.dart` (EA-08, EA-09; rows without match states
    until EA5), `statementSourcePage.dart` (EA-41: imports, remove one, which copy to keep);
  - `externalTransactionsPage.dart` (EA-22), `externalTransactionPage.dart` (EA-23),
    `unlinkSheets.dart` (EA-36, EA-37).
- New logic: `lib/struct/external/statementTableParser.dart` (CSV and XLSX rows to `ParsedRow`s,
  with one table template kind for both), `xlsxRows.dart` (sheets, rows and typed cells from a
  workbook; Excel serial dates; refuses encrypted workbooks and `.xls`), `statementTotals.dart`,
  `statementFiles.dart` (the upload to `Cashcaval/Statements/<account>` after an import, the file name,
  the retry). Header detection and date parsing move from `widgets/importCSV.dart` into
  `lib/struct/csvParsing.dart`, used by both.
- New dependency: a pure-Dart XLSX reader, such as `excel`, so the web build reads XLSX too.
- `struct/uploadAttachment.dart`: `uploadFileToDrive` takes a folder path (default `["Cashcaval"]`) and
  returns the file ID with the link, so attachments and statements share one upload.
- Changes: `pages/addWalletPage.dart` (EA-02 row), `pages/settingsPage.dart` (Tools and extras
  entry), `pages/walletDetailsPage.dart` (EA-01 card, without review counts yet).
- Tests:
  - `test/statement_table_test.dart`: CSV mapping, sign conventions, `1.234,56`, date formats,
    period detection, the totals check; XLSX with several sheets, a header row below a title block,
    numeric and date cells, text cells that hold `1.234,56`; an encrypted workbook and an `.xls`
    file are refused with their messages. Fixtures are invented and built in the test.
  - Widget `test/external_link_flow_test.dart`: link sheet → upload a fixture CSV → preview → import →
    the list shows the rows; the same with a fixture XLSX.
  - Widget `test/statement_preview_test.dart`: the totals-failed state and "Import anyway".
  - Widget `test/external_unlink_test.dart`: the counts, and the result in the database.
  - `test/statement_files_test.dart` (fake Drive API): the folder path is created once, the file name
    with its extension, the stored file ID, a failed upload leaves the import in place and retries.

### EA4 PDF statements, saved passwords and decrypted copies

- New dependency: `pdfrx`. New: `lib/struct/external/pdfText.dart` (open with a password, text
  fragments with positions, rows by vertical overlap, columns by x; text drawn several times over
  itself counts once, and a glyph taller than two lines joins one row without merging them; save a
  copy without the security
  handler, through a small FFI binding to PDFium if pdfrx doesn't expose it),
  `lib/struct/external/issuers/` with one parser per issuer, starting with BT Direct credit card
  statements and UniCredit current account statements, `statementPasswords.dart` (saved passwords
  over `secureSecrets.dart`; a no-op on the web),
  and `pages/external/statementPasswordSheet.dart` (EA-07: Remember, hidden on the web; the copy to
  keep). The chained-statement check. `statementSourcePage.dart` gains the saved password and the
  decrypted-copy choice with its warning.
- An unknown PDF layout shows the sheet of §5.4 (EA9a).
- Tests: each parser on fragment fixtures in its issuer's layout with invented rows. No real statement
  enters the repository. A fixture with a dropped row that the totals check catches. The saved
  password is tried first, saved only after it opened a file, and replaced after a failure; it never
  appears in the settings JSON or the database; on the web nothing is saved and the prompt has no
  Remember switch. A decrypted copy of an invented protected fixture opens without a password and
  has the same text. The kept copy defaults to the original.

### EA5 Matching and the review queue

- New: `lib/struct/external/matching.dart` (passes over Cashcaval entries through `entryRefOf` and
  `resolveEntry`, the automatic rule, effective links, conflicts), `entryCallbacks.dart` (registers
  the composite plan's `onSplit`, `onMerge` and `onDeleted`, §9),
  `postingDelay.dart` (D, the awaiting and not-confirmed states of §7.7),
  `matchRunner.dart` (triggers, debounce, writes on change, isolate for large runs),
  `pages/external/reviewQueuePage.dart` (EA-24, EA-25, EA-27, EA-28, EA-29),
  `pages/homePage/homePageReviewQueue.dart` (the home section, §5.1), `struct/homeLayoutDefaults.dart` (its
  default for settings stored before it existed),
  `widgets/externalMatchCard.dart`, `widgets/externalTransactionChip.dart` (EA-30).
- The statement preview gains its match states and the awaiting line (EA-08, EA-42);
  `statementSourcePage.dart` gains the posting delay.
- `statementRates.dart`: calls `applyStatementRate` and `clearStatementRate` from the rates plan
  (§9, item 5) when mappings appear, change amounts or go away, and the `implausible` note for the
  match cards and EA-23.
- Rows from people (§5.6): Settle-up as a transfer with the pending reimbursements account, Shared
  expense through Split…, and the pending reimbursements account setting, asked the first time it is
  needed.
- `pages/addTransactionPage.dart`: an optional `fromExternalTransaction` parameter: prefill, the
  banner, the locked account, the `created` decision on save, the rename prompt hook.
- `pages/walletDetailsPage.dart`: review count on the card.
- Tests:
  - `test/external_matching_test.dart`: examples 5 and 6; windows; the automatic rule's margins;
    stickiness when new transactions arrive; rejected candidates; decisions over matches;
    other-account, transfer and mark-paid suggestions; a friend's payment matches a settle-up
    transfer the user entered earlier, and never becomes a refund suggestion; a composite is one
    candidate with its total, transfer items included, and its items never match alone; a paired
    leg in a mirrored pending reimbursements account matches as a plain transaction; a refund
    suggestion calls `addAsRefund` with `refund` or `cashback`, and an item of a composite as the
    target.
  - `test/statement_rates_test.dart` (in-memory): a confirmed, a created and an automatic link to a
    booked EUR row write the rate (`written`); the same amounts again give `unchanged`; a user-set
    rate gives `keptUserRate` and stays; a same-currency row gives `notApplicable`; a rate 12 % off
    the day's gives `implausible`, writes nothing and shows the note; a booked row replacing a
    pending one calls it again; notification and scan amounts never call it; a composite entry
    passes one item and every item gets the rate; Undo, Not this and Unlink clear a statement rate
    and leave a user rate.
  - `test/external_entry_callbacks_test.dart` (in-memory, once composites exist): splitting a linked
    transaction moves its decision and rejected refs to the composite; merging moves them back;
    deleting the composite raises "Cashcaval transaction deleted"; "Combine" stores the ref that
    `combineIntoComposite` returns.
  - Widget `test/review_queue_test.dart`: Link, Not this, Add with a category, Ignore before a date,
    Undo under Matched; a row from a person offers Settle-up first, which writes a transfer with
    the pending reimbursements account and links the bank row to its leg in this account.
  - `test/external_decisions_test.dart` (in-memory): deleting a Cashcaval transaction raises "Cashcaval
    transaction deleted"; editing its amount raises "Amounts differ".
  - `test/posting_delay_test.dart`: D learned, clamped and overridden; example 9 (awaiting, joined by
    the next statement, "Not on the statements" for the one that never posts); a statement import
    never deletes notification or scan rows.
  - As built, `test/external_matching_test.dart` holds the passes on plain inputs, and
    `test/external_match_runner_test.dart` the database side: candidates, writes on change, decisions,
    conflicts, settle-ups, Undo, Merge with… and Split sources, and the composite callbacks. Widget
    tests: `review_queue_test.dart`, `add_from_external_test.dart`,
    `external_transaction_chip_test.dart`.

### EA6 Balance check, offsets and readings

- New: `lib/struct/external/reconcile.dart` (shown values and offsets, carrying a balance forward,
  anchor, candidates, smallest explanation), `widgets/balanceCheckCard.dart` (EA-31, EA-32), the
  statement checkpoint on each import with awaiting payments left out (§7.5.3).
- Pages: `pages/external/shownBalancePage.dart` (EA-38: mode, limit history, "Use it for", pending),
  `recordBalanceSheet.dart` (EA-39), `balanceHistoryPage.dart` (EA-40: edit and delete readings).
- Tests: `test/reconcile_test.dart`: examples 7 and 8, timing, no explanation, two explanations of the
  same size, card signs, statement checkpoints with awaiting payments, a limit change between two
  readings, `shownIncludesPending` on and off, a reading carried forward with rows since, 150
  candidates in under 200 ms. Widget `test/record_balance_test.dart`: the conversion and the
  comparison before saving, the wrong-sign question, edit and delete in the history.

### EA7 Notification source

- Android: `CashcavalNotificationListener.kt` (allow-list, recent list, capture during a setup, queue
  and samples in `CashcavalNotificationQueue`), `NotificationDiagnostics.kt` (the listener's log), `CashcavalNotifications.kt` (the method channel `me.cvjd.cashcaval/notifications`
  and the event channel that passes each queued notification to the open app),
  `CashcavalBackgroundWorker.kt` (the WorkManager job, the engine without a UI, the channel
  `me.cvjd.cashcaval/background` and the flag of §8.4), and the manifest service in place of the
  plugin's. `notification_listener_service` leaves `pubspec.yaml`.
- Dart: `lib/struct/external/notificationTemplate.dart` (marked and delimiter templates, the
  template builder's pattern, amount parsing, the row and its reference),
  `notificationSource.dart` (the bridge to the listener, drain, route by number, parse failures, the
  hand-off to "Ask me" and "Add at once", a message given by hand), `notificationRuntime.dart` (the
  drain on start, on resume and per notification; local notifications with Add, Edit and Undo; the
  background task), `lib/struct/backgroundJobs.dart` (the job's side of `cashcavalBackgroundMain`). The
  native database connections wait for each other's locks (§8.4).
- Pages: `pages/external/notificationSetupPage.dart` (EA-15), `notificationTemplatePage.dart`
  (EA-16), `notificationSourcePage.dart` (EA-35, with the account's setting for new rows); the link
  sheet and Add Source offer Notifications on Android.
- Removed: `pages/autoTransactionsPageEmail.dart`, `pages/addEmailTemplate.dart` and the debug
  setting `notificationScanningDebug`. `widgets/util/appLinks.dart` sends `messageToParse` (refused
  from automation apps) to the notification templates; its rows always wait for review. Cashew's
  configurations are converted on the first start (§6.7) and offered in the setup.
- Tests:
  - `test/notification_template_test.dart`: number formats and currencies, marked templates (a
    merchant before the amount, a sentence after the merchant), credit words and a plus sign,
    converted Cashew configurations, the contains filter, the reference of a repost, rows in another
    currency.
  - `test/notification_source_test.dart`: drain a fake queue → rows → merge with a later PSD2 row;
    the same text twice within 10 minutes makes one row; routing by card number, ignored
    notifications and parse failures; with the default "Review later" a new row posts no
    notification and appears under Unmatched, while "Ask me" and "Add at once" post theirs; a drain
    told to stop leaves its rows queued; the drain's diagnostics events and the report; earlier
    notifications the template reads, imported without posting anything.
  - Widget `test/notification_pages_test.dart`: the setup lists the apps seen since it started; the
    template builder reads the other samples live and saves the source; the source page lists the
    notifications it couldn't read, at text scale 1.3, and the earlier notifications its template
    reads, which Keep All keeps.

### EA8 Enable Banking

- Outside the app: `server/cashcaval-site`, the Compose project of cashcaval.cvjd.me, with the callback page
  at `/eb/callback` and the IP echo at `/eb/ip`, deployed by
  `.github/workflows/deploy-site.yml` (docs/google-cloud-setup.md §6). Nothing waits on Enable
  Banking: each user registers their own application, and Cashcaval ships no key.
- Android: `KeystoreSigner.kt` on channel `me.cvjd.cashcaval/keystore`: RSA keys with a self-signed
  certificate (`CN=Cashcaval`): the setup asks for 4096 bits, which go into the TEE, and the channel
  puts a 2048-bit key into StrongBox where the phone has it; SHA256withRSA with a Keystore key or with an imported PEM. The
  `me.cvjd.cashcaval/backgroundSchedule` channel runs a background task as unique periodic WorkManager
  work. The `/eb/callback` App Link in the manifest.
- Dart, under `lib/struct/external/enableBanking/`: `jwt.dart` (RS256 JWTs valid for one hour,
  cached), `client.dart` (ASPSPs, auth, sessions, accounts, balances, paged transactions, error
  codes, PSU headers all or none), `remittanceParsers.dart` (one parser per bank format, with a
  generic one for other banks), `psd2Rows.dart` (transactions to rows, balance types), `ebApp.dart` (the
  application, the key channel, the signers), `ebSources.dart` (the source config, the session
  secret, the per-bank budget, the IP echo), `ebConsent.dart` (state, the login, linking the
  session's accounts), `ebFetch.dart` (fetches, the budget, backoff, the periodic schedule) and
  `ebRuntime.dart` (start, resume, Update Now and the background task `bank`). The importer deletes
  pending bank rows that a fetch over their dates no longer returns (§7.3).
- Pages: `enableBankingSetupPage.dart` (EA-12), `bankConsentPage.dart` (EA-13 and the callback),
  `bankAccountsMappingPage.dart` (EA-14), `bankSourcePage.dart` (EA-21 with the banners of EA-33
  and EA-34). Each bank account goes to a Cashcaval account picked in Cashew's account picker (colored
  radio buttons, balances, search; accounts in the bank account's currency first), or nowhere; a
  Cashcaval account without an external account gets one when the bank account is linked.
- Renewal: `ebReminders.dart` schedules local notifications at 10:00, 14, 7 and 1 days before access
  ends, on the fetching device; a tap opens the source page. The external account page shows the
  renewal banner (`BankAccessBanner`). Not built yet: the banner on the account card, and the "rows
  may be missing" notice after a lapse.
- Tests: `test/enable_banking_client_test.dart` (the JWT with a fake signer; the client against a
  fake HTTP client in Enable Banking's shapes: paging, an empty page with a key,
  `EXPIRED_SESSION`, 429, `WRONG_TRANSACTIONS_PERIOD`), `test/psd2_rows_test.dart` (each bank's
  format on invented lines), `test/enable_banking_fetch_test.dart` (a login linked by state and
  identification hash; the longest history first, then from 10 days before the newest booked row;
  a vanished pending row deleted; balances kept; three background runs a day, 6 hours apart, while a
  fetch with PSU headers doesn't count; an ended session, a rate limit and a missing session).

### EA9 App scan, and Gemini templates for scans and PDF statements

EA9 is built in two parts. **EA9a** (built) holds the Gemini template flow for PDF statements and
the send-to-the-developers module. **EA9b** holds the app scan, the scan templates and the scan
preview.

**EA9a.**

- `lib/struct/gemini/digitMask.dart` and `schemaValidator.dart`. The built-in
  `GeminiPurpose.statementTemplate` prompt in `geminiPrompts.dart`.
- `lib/struct/external/statementTextTemplate.dart` (the template and its parser),
  `statementTemplateSession.dart` (the request, the checks and the repair round),
  `statementDiagnostics.dart` (the statement's diagnostics bundle),
  `patternSafety.dart` (the nested-repeat check, which EA9b's scan templates share),
  `lib/pages/external/statementTemplateFlow.dart` (the sheet, the Ask Gemini loop, also opened from
  the preview when a stored template's totals fail).
- The send-to-the-developers module in `lib/struct/diagnostics/` and
  `lib/widgets/diagnosticsSheet.dart`, which EA9b and EA10 reuse; see
  [../diagnostics.md](../diagnostics.md).
- Tests: `statement_template_test.dart`, `statement_template_flow_test.dart`,
  `pattern_safety_test.dart`,
  `diagnostics_envelope_test.dart`, `diagnostics_sheet_test.dart`.

**EA9b and the rest of EA9.**

- Needs Gemini settings and the key in secure storage.
- Android: `CashcavalScanService.kt` (accessibility service with a package filter set at runtime, the
  overlay pill), `res/xml/cashcaval_scan_service.xml`. In every build.
- Dart: `lib/struct/external/scan/classifier.dart` (the generic rules of §5.4: rows by
  structure, fields by shape, sticky headings carried across snapshots, the per-screen
  transaction-list test, the account header as an `appScreen` balance), `snapshotAligner.dart`,
  `templateInterpreter.dart` (runs a stored scan template), `pages/external/scanSourcePage.dart`
  (EA-18), the scan preview.
- Gemini plumbing, built here unless the composite plan's C8 built it first:
  `lib/struct/gemini/geminiRequest.dart` (`GeminiRequest`, `GeminiAttachment`), `geminiClient.dart`
  (the only body encoder; 402, 429 and key errors as §5.9 words them), the Ask Gemini sheet and
  `pages/promptPreviewPage.dart` (EA-45).
- Scan runs and diagnostics: `scanRun.dart` (snapshots in, replayed in the service's order into a
  recorded session), `scanDiagnostics.dart` (the ring buffer and its store),
  `scanDiagnosticsBundle.dart`, and `pages/external/scanDiagnosticsPage.dart`.
- Scan templates with masked samples (using `digitMask.dart`), the self-check and one repair
  round, user confirmation, storage per package and version, and the re-ask after an app update
  (EA-44). Statement templates for unknown PDF layouts, checked against the statement's totals
  (EA-10), are built in EA9a.
- Tests: the classifier on invented label sets in the shapes banking apps use; non-transaction
  screens yield no rows; the aligner with identical rows, scrolling back, and gaps after a fast
  fling; the interpreter on invented templates and samples. The preview shows exactly the parts the
  encoded body holds, for the scan and statement template requests; masking keeps separators,
  signs, lengths and date shapes and changes every digit; responses validated against the JSON
  schema; a template that disagrees with Gemini's own parse after the repair is rejected; a
  statement template that doesn't reproduce the totals is rejected; no code path calls the client
  without a user action.

### EA10 Gemini reconciliation

- New: `pages/external/geminiSuggestionsPage.dart` (EA-46) with its device-local store
  `struct/external/geminiSuggestionStore.dart` (§6.6), the reconcile request builder
  `struct/external/geminiReconcile.dart` (pseudonymisation, day offsets, masked numbers, the leak
  check, the response schema), on-device validation, `geminiSuggestionActions.dart` (what a
  confirmation writes), `pages/external/geminiReconcileFlow.dart` (the Ask Gemini sheet, the call and
  the errors), and the "Ask Gemini" entries in EA-25 and EA-32. The built-in prompt joins the Gemini
  Prompts page. `geminiReconcile.dart` masks each run of 5 digits or more, and
  digit groups of 9 digits or more together, with `maskDigits` (`struct/gemini/digitMask.dart`).
  `struct/external/geminiReconcileDiagnostics.dart` builds the diagnostics bundle of a request.
- Departures from the mockup: the footer of EA-46 has no "See prompt" link, because the request is not
  kept after the sheet and the preview open before it is sent; the page offers "Ask Gemini again"
  instead. EA-46's cards for a duplicate, a missing row and a row in the wrong account use the same
  layout as the link card.
- "Send to the Developers" uses the shared encrypted diagnostics flow (`docs/diagnostics.md`). It is
  offered on EA-46 when the checks dropped suggestions, and in the error dialog when the answer was
  not readable. The bundle holds `report.json` (counts and the outcome of each check), `request.txt`
  (the request as sent: pseudonymised, digits masked) and `answer.json` (Gemini's answer as it came).
  The latest request of each account is kept in memory only, so the offer ends with the app session.
- Tests: the preview shows exactly the parts the encoded body holds for the reconcile request;
  suggestion validation rejects wrong sums and unknown or reused tokens; the leak check blocks a
  prompt that still holds a real name; nothing is written before a confirmation; a confirmed card
  writes the queue's own decision with the note "Suggested by Gemini"; rejected suggestions do not
  come back.

### EA11 Other APIs, one service at a time

- Each service is its own small series, started only after its API and terms are checked: a
  personal key, rate limits, which accounts it covers, and whether it needs a paid plan (Splitwise's
  appears to). Until then EA-43 lists it as "Coming later".
- The first series also builds the shared parts: `lib/struct/external/api/provider.dart`
  (`ExternalApiProvider`: what the user enters, accounts, rows, balance, completeness, fetch
  schedule), `apiSource.dart` (fetch, upsert, delete), `pages/external/apiProvidersPage.dart`
  (EA-43), `apiSourcePage.dart` (EA-20, shared by services), and the API fetch in the background
  jobs of §8.1.
- Per service: `lib/struct/external/api/<service>.dart`. Splitwise: expenses as net-share rows,
  settle-ups, balances per currency. A broker: cash movements as rows (instrument and quantity in
  the note) and its free cash as the balance.
- Tests: a fake HTTP client per service, with invented values in the service's shapes. Splitwise:
  expenses to net-share rows, settle-ups, deleted expenses, balances per currency. A shared contract
  test that every provider's rows have stable references and signed amounts. A 401 marks the source
  "The key no longer works".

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
| Statement files, original or without their password, when the user keeps them | The user's own Google Drive, folder `Cashcaval/Statements/<account>`, with the `drive.file` scope that attachments use | After each import |
| A statement's transaction table, sample scan rows as text (digits masked by default), unmatched rows (pseudonymised) | Gemini, with the user's key | Only when the user asks, after consent for that use, and after the dialog showed what goes out |
| A reconciliation request whose answer failed the checks, as sent (pseudonymised, digits masked), with Gemini's answer and a report, encrypted to the developers' public key | The developers, by email or as a file, as above | Only through the same sheet, which says that a person reads it |
| A statement that did not parse, in plain text, with the extracted text, its layout and a report, encrypted to the developers' public key | The developers, by email (cashcaval@cvjd.me) or as a file the user passes on | Only when the user ticks the confirmation in the "Send to the Developers" sheet and taps Send or Save ([../diagnostics.md](../diagnostics.md)) |

Nothing goes to a Cashcaval server, because there is none.

### 11.2 Gemini

- Only with the user's own key, kept in secure storage.
- The model is `gemini-flash-lite-latest` unless the user picks another in Gemini settings (the
  suggested Flash-Lite and Flash aliases, the models listed for their key, or a typed ID). The free
  tier allows Flash-Lite hundreds of requests a day and Flash about twenty.
- A statement leaves the device only through a sheet that shows what goes out: to Gemini through the Ask
  Gemini sheet, to the developers through the "Send to the Developers" sheet. The second one says
  that the statement goes without its password and without protection of its content, that a person
  reads it, and that nothing is sent automatically.
- Only on request: every call starts from the user's tap in an Ask Gemini sheet. Nothing runs in the
  background, after a sync, or on a schedule (§7.8).
- Consent per kind of use (statement template, statement rows, scan template, suggestions for
  unmatched rows), asked before the first call of that kind (EA-10, EA-44). The dialog says what is
  sent, and that on the unpaid tier Google may use inputs and outputs to improve its products, and
  Google's human reviewers may read them. Google's terms say "human reviewers";
  they don't say these are only Google employees, so Cashcaval's wording doesn't either. Consent is kept
  per device and can be withdrawn in the Gemini settings.
- Every dialog has a "See prompt" link (EA-45), which shows the request object that the send path sends
  (§7.8), so what the user reviews is what goes out.
- Send the least: a statement's transaction table without its header block; up to 10 scan rows as
  text, never an image, with digits masked by default (merchant names and status words go as they
  are, because the template needs them); unmatched rows with pseudonymised names, day offsets
  instead of dates, masked numbers, and a leak check that refuses to send while a real name remains;
  from other accounts only the transactions whose amount equals an unmatched bank row's.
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
- A decrypted statement copy in Drive is readable by anyone who can open the user's Drive. It is off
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

- Cashcaval is distributed as a closed beta to a small group of testers, outside Google Play. The scan
  ships in every build; nothing in this plan waits on a store review.
- EA-18's disclosure and consent stay in every build, because the user should know what the scan
  reads before turning it on.
- Cashcaval is not an accessibility tool and declares `isAccessibilityTool="false"`. Claiming otherwise
  is blocked by Play Protect, on sideloaded installs too.
- Beta installs come from outside an app store, so on Android 13 and later the user first allows
  restricted settings for Cashcaval (EA-18 explains where).
- **For a possible Play release later.** Play asks apps that use the Accessibility API for other
  purposes for a declaration in Play Console, a prominent in-app disclosure before the service is
  turned on (EA-18 is written as one), and affirmative consent, and it may still judge reading
  another app's screen to be outside its policy. The Data safety form would list financial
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
| Restricted settings on beta installs | The scan's switch stays greyed out on Android 13 and later | EA-18 says where "Allow restricted settings" is; the beta's install notes repeat it |
| Two devices act as fetching device after a restore | Double fetches, wasted bank reads | Fetch only where `device_id` equals this device's `clientID`; others show "Set up here" |
| Notification transactions plus hand-typed ones | Duplicates in Cashcaval | "Review later" is the default, so nothing is added unasked; with "Add at once", the engine links a typed one when it exists, otherwise "Possible duplicate in Cashcaval" |
| PSD3 and the Payment Services Regulation | The 4-a-day and 180-day figures may change | Keep them as constants in `fetchScheduler.dart` |
| A service closes or changes its API, or needs a paid plan (a broker, Splitwise) | That source stops updating, or never ships | One adapter per service, each after its terms are checked; "Coming later" until then; the source shows the error and keeps its rows |
| The offset is out of date (a limit change not recorded) | Every reading differs by the same amount | When readings since a date all differ by one round amount, the card asks "Did the limit change?" and opens EA-38 |
| Gemini returns a wrong template | Scan rows parsed wrong | The self-check against Gemini's own parse, one repair round, the user's confirmation on the preview, and the re-ask when unparsed rows rise |
| Masked digits change what Gemini infers | A template that misses a format | Masking keeps every separator, sign and length; the self-check runs on the user's real rows on-device before the template is used |
| Effort | Roughly 6–8 months for one developer for all milestones | Ship in order; EA3–EA6 (statements, matching, balance) already give value without any external service |

---

## 13. Open questions

> Every question is decided. The milestone in brackets is the first one that depends on the
> decision.

1. **Numbering [EA1].** **Decided:** schema versions and log type values are assigned in build order
   when each step merges, in the order of [README.md](README.md#build-order). The numbers in this
   plan are placeholders (§6.4).
2. **Consent end in the database [EA1].** **Decided:** the consent's end date and the source status
   (never a session ID, token or key) live in the synced `external_source_states`, so every device
   shows the renewal banner. Secrets and session data still stay on the device (§6.6).
3. **`scanner_templates` [EA1].** **Decided:** Cashew's templates are converted on import into
   Cashcaval's notification templates. The original rows stay read-only, kept only so that Export to
   Cashew can write them back; Cashcaval's own backups and exports carry Cashcaval's templates (§6.7).
4. **Distribution and the app scan [EA9].** **Decided:** a closed beta for a small group of
   testers, not on Google Play for now. The scan ships in every build. §11.5 keeps Play's constraints
   as a short note for a possible future Play release; nothing is blocked by them.
5. **Raw payload retention [EA1].** **Decided:** raw payloads are kept for good.
6. **API authentication [EA11].** **Decided:** the user pastes a personal API key per service. Cashcaval
   registers no OAuth application with any service and ships no secret.
7. **Default for new notification transactions [EA7].** **Decided:** "Review later". A new row
   without a match is queued silently in the account's review list (Unmatched), and no system
   notification is posted. "Ask me" (a notification with Add and Edit) and "Add at once" (with Undo)
   are choices per account.
8. **Automatic links by default [EA5].** **Decided:** on, with the conservative rule of §7.4.3.
9. **Gemini [EA9].** **Decided:** only on request, everywhere: templates, reconciliation and any
   later use. Never in the background (§7.8, §11.2).
10. **Enable Banking key [EA8].** **Decided:** each user registers their own Enable Banking
    application, and Cashcaval never ships a private key, so nothing needs to be asked of Enable
    Banking. The key is 4096-bit RSA in the TEE (§5.4, §6.6).
11. **One external account per Cashcaval account [EA1].** **Decided:** agreed. One bank account that
    feeds two Cashcaval accounts (pockets, for example) is out of scope.
12. **Excel statements [EA3].** **Decided:** XLSX is supported from the start, in the same milestone
    as CSV statement import.
13. **API services [EA11].** **Decided:** later. All API sources move to the last milestone, after
    the core sources, each after checking its terms; until then EA-43 shows them as "Coming later",
    Splitwise included. Splitwise's API appears to need a paid plan (to confirm). To check per broker
    before its adapter: Trading 212 (a public API with personal keys; which account types it
    covers), XTB (its public API was reported closed in 2025), Tradeville (whether clients get an API
    at all).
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
- Composite and linked transactions themselves, and historical exchange rates (the other plans).
