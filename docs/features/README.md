# Cashcaval's own features

Each larger feature that Cashcaval adds to the app it inherits from Cashew has a document here. It says
what the feature does and why: the user stories, the screens, the data model, the calculations with worked
examples, the risks and the decisions. The status at the top says what isn't built. The documents and the
code comments also call them plans, as in "rename plan §6.1".

| Feature | Document | Mockups |
|---|---|---|
| Composite transactions (items, quantities, transfer items, purchases paid from several accounts, receipt scan) | [composite-transactions.md](composite-transactions.md) | 21 screens |
| Repeating receipts and transfers with fees | [repeating-receipts-and-fees.md](repeating-receipts-and-fees.md) | 19 screens |
| One editor for plain and itemized transactions (the box of the items on the add and edit page) | [transaction-editor.md](transaction-editor.md) | 20 screens |
| Linked transactions (refunds, cashback, reimbursements; the Deposits category) | [linked-transactions.md](linked-transactions.md) | 8 screens |
| Historical exchange rates | [historical-exchange-rates.md](historical-exchange-rates.md) | 9 screens |
| Transactions in another currency (an amount of their own beside the account's, estimated until the bank books it) | [transaction-currency.md](transaction-currency.md) | 16 screens |
| External accounts (statements, balance readings, notifications, Enable Banking, app scan, other APIs) | [external-accounts.md](external-accounts.md) | 66 screens |
| Balance checks (shadow accounts with balances and no bank transactions, reminders to check them) | [balance-checks.md](balance-checks.md) | 16 screens |
| Notification templates (marked words of a sample, accounts by card or currency, a list of all templates) | [notification-templates.md](notification-templates.md) | 7 screens |
| Payments that a refund cancels out (two bank rows linked to each other) | [cancelled-pairs.md](cancelled-pairs.md) | 6 screens |
| Merchant rename rules, and names for the lines of receipts | [merchant-rename-rules.md](merchant-rename-rules.md) | 12 screens |
| Tags and people (`#` and `@` words in the notes that are the tags and people, a picker for hundreds of them, People, searchable lists behind long chip rows) | [tags-and-people.md](tags-and-people.md) | 43 screens |
| Budgets that keep past periods (a change counts from the current period on) | [budget-history.md](budget-history.md) | 10 screens |
| Backup and sync (data settings in synced tables, visible cloud backups, tiered retention, safety snapshots) | [backup-and-sync.md](backup-and-sync.md) | — |
| Storage (sync, backups, attachments and statement files on Google Drive or WebDAV; a local folder and S3 are designed, not built) | [storage.md](storage.md) | 17 screens |
| Attachment compression (a Compress box on each upload; AVIF or JPEG at 1080p) | [attachment-compression.md](attachment-compression.md) | — |
| Gemini prompts (one page to edit the system prompt of each kind of Gemini request) | [gemini-prompts.md](gemini-prompts.md) | — |
| Private mode (hides all amounts, or the large ones, while the app is shown to somebody) | [private-mode.md](private-mode.md) | — |
| AI providers (OpenRouter beside Gemini; Ollama and vLLM are designed, not built) | [ai-providers.md](ai-providers.md) | 15 screens |
| AI category suggestions (a category for a new title, asked by itself) | [ai-categories.md](ai-categories.md) | 9 screens |
| Sharing files to Cashcaval (statements and receipts from Android's share menu) | [share-target.md](share-target.md) | 5 screens |

The mockups are built on [mockups/kit.css](mockups/kit.css). Open [mockups/index.html](mockups/index.html)
in a browser.

## Changing a documented feature

- Read the document first. It holds rules and decisions that the code alone doesn't explain.
- Update it in the same pull request when the change makes it wrong. When a decision changes, replace it
  and give the new reason.
- Code and tests cite sections (§5.4), screen IDs (EA-12, RR-05) and parts (EA5, TP4). Add new ones at the
  end of their list, and don't renumber the existing ones.
- "Code and tests", near the end of most documents, maps each part to its files. Update it when a file is
  added, moved or removed.
- A mockup is the design a screen was built from, not a picture of the app. A small change to a screen
  doesn't need a new one. The document says where a screen departs from its mockup.

## Documenting a new feature

A large feature gets its document before its code, and the maintainer agrees to it first. A feature is
large when it adds several screens, new tables or an outside service, or takes more than one pull request.
Smaller ones need no document.

Write as much as the feature needs, in this order:

1. **Status**: what is built, and what isn't.
2. **Goal and user stories**, and how the app handles the case without the feature.
3. **Screens**, each with an ID of two or three letters and a number. Draw the new ones in
   `mockups/<feature>.html`, starting from [mockups/_template.html](mockups/_template.html), and add the
   gallery to `mockups/index.html`.
4. **Data model**: the drift definitions, the migration, and what happens in sync, backups, CSV and Export
   to Cashew.
5. **Calculations and rules**, with worked examples that the tests can use.
6. **Risks**, **open questions** and what is **out of scope**. Settle a question before writing the code
   that depends on it, and keep the decision next to it.
7. **Parts**, when the feature takes several pull requests. Each part leaves `main` ready to release. Once
   the parts are built, "Code and tests" takes the place of this list.

## UI quality bar

The mockups show layout and behaviour. The built screens use Cashcaval's own widgets and theme and are
finished to the standard of the rest of the app:

- Nothing is squeezed, clipped or overlapping; rows that don't fit wrap or scroll.
- Nothing that loads late moves what the user can already tap. A page waits until everything that decides its layout is
  known, or a part keeps its place while it loads (`RememberedSpace`).
- Icons, dots and chevrons are vertically centred on the text they belong to, in a fixed-width column.
- Amounts follow the Number Format setting: they come from `convertToMoney`, or from `signedMoneyText` when they
  carry a sign. Its Currency Label shows the symbol ("lei123") or the code ("RON 123"). Only the total on an account's
  page, the list in Edit Accounts and the net worth show both, "€140 EUR".
- Amounts can be hidden (private mode): draw them with `TextFont`, or with `FogRichText` in a rich text of your own. A text that
  is compared, stored, copied or sent is formatted with `allWallets.unhidden`.
- Amounts in a list share one right-aligned column; nested rows (receipt items) hang from one continuous
  connector line.
- Outlined and dashed boxes keep at least 8 dp inside and 6 dp outside.
- Main and destructive actions are buttons, rows or menu items, and destructive ones ask first. A minor,
  ancillary action (such as "See prompt") may be a blue text link at the end of the text it belongs to.
- Buttons at the bottom edge of a page are a `BottomButtonBar` (one button, or a main one with a smaller
  one beside it) or a `BottomButtonPair` (two of the same width). Both continue under the system
  navigation bar in a darker shade and keep the system's icons readable on it. Buttons in a sheet stay
  above the bar: a sheet that ends in buttons opens with `fullSnap: true`, so it shows all of its content
  when that fits the screen. When the content can be higher than the screen, the buttons go in the sheet's
  `footer`.
- A button that takes its width from the screen, such as the ones above, keeps its label at full size when the
  text size is below 100 %. A button that is as wide as its label, a chip and a row follow the text size.
- The last row of a page can scroll clear of the navigation bar, the system's and the floating one, and of the
  "+". `PageFramework` sees to it. A page that builds its own scroll view ends each list with a
  `PageBottomPadding`.
- A feature that only the Android app can have shows in the web app too, greyed and with the label "Android app only"
  (`AndroidAppOnlySetting`).
- Every AI request goes through an "Ask AI" sheet that lists what is sent, with a "See prompt"
  link to the exact request (Prompt Preview), built from the same object that is sent. The category suggestions run by
  themselves, so they have a consent sheet and a list of what was sent instead ([ai-categories.md](ai-categories.md)).
- Each screen is checked on a phone at 360 dp width and at text scale 1.3 before its pull request is
  opened.

## Decisions

The main decisions behind these features. Each document records its own in full.

- **Distribution:** the APK from GitHub Releases and the web app, not Google Play, for now. The
  accessibility scan ships in every build; Play policy is a note for a possible later release.
- **Exports:** Cashcaval reads Cashew exports. Cashcaval's own backup format round-trips all Cashcaval data. A
  separate "Export to Cashew" writes a Cashew-readable file; Cashew-compatible shapes (such as
  "<composite>: <item>" names) exist only there.
- **Backups and sync:** custom currencies, custom rates and pinned transactions live in synced
  tables; other settings sync only on a device's first sync. Cloud backups go to a visible
  My Drive › Cashcaval › Backups folder, kept daily for 7 days, weekly for 8 weeks and monthly for 12
  months. Backups keep links to attachments, not the files. Attachments and statement files go to the same storage.
- **Cashew attachments:** Cashcaval reaches the Drive files of imported attachments through the Google
  Picker, which grants `drive.file` access to the files the user picks. Cashcaval requests no broader
  Drive scope.
- **Composites:** items count as transactions; quantities and unit prices are structured;
  transfer items carry shares owed by friends; repeating composites are designed as a feature of their own.
- **Refunds:** a linked refund counts with the purchase by default; discounts and vouchers on a receipt
  always count against it; the Transactions header keeps real dates. Link kinds are Refund, Cashback
  and Reimbursement (employers, insurers). Money between friends moves by transfers to and from a
  Pending reimbursements account; loans are for explicit, longer-term debts.
- **Deposits:** ordinary expenses in a Deposits category, refunds and vouchers ordinary income in it;
  no deposits page.
- **Exchange rates:** dated rates on for everyone; dates before March 2024 use the earliest rate, marked
  approximate; custom rates apply from the day they are set; budgets and the pages of accounts show in
  their own currency; the net worth graph converts balances at each point's date; statement rates are
  written as fixed rates (also on main-currency transactions paid abroad) unless they are more than 10 %
  off the day's rate.
- **External accounts:** one per Cashcaval account; consent dates and source status may live in the synced
  database; raw payloads are kept; automatic links use the conservative rule; new notification
  payments are added directly, and asked about when their category isn't known; posting delay starts at
  5 days and is learned; decrypted statement copies are off by default; statement passwords are never saved on the web; Enable Banking keys stay on the device and
  each user registers their own application; API services, when they come, use personal keys.
- **Rename rules:** a rule may set a category; renaming past transactions (titles, and the rule's
  category when it has one) is offered unchecked, and again from the rule's page and on every save; rules
  are offered only for transactions linked to an external row; account rules become global when the
  account is unlinked.
- **AI (Gemini and OpenRouter):** only on request, never in the background, always through the Ask AI sheet with
  Prompt Preview. The exception is the category suggestions, which ask by themselves once the user turned them
  on. The system prompt of each kind of request is editable on one page (AI settings ›
  Prompts); the response schema stays Cashcaval's. AI settings hold the default model, and the sheet
  can pick another for one request.
