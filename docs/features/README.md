# Cashcaval's own features: plans and mockups

These plans cover the features Cashcaval adds to the app it inherits from Cashew. Each plan has the
user stories, every screen, the data model with Drift definitions, the calculations with worked examples,
milestones with their tests, risks and open questions. Each has a mockup gallery built on
[mockups/kit.css](mockups/kit.css); open [mockups/index.html](mockups/index.html) in a browser.

| Feature | Plan | Mockups | Build steps |
|---|---|---|---|
| Composite transactions (items, quantities, transfer items, receipt scan) | [composite-transactions.md](composite-transactions.md) | 17 screens | 3, 6 |
| Linked transactions (refunds, cashback, reimbursements; the Deposits category) | [linked-transactions.md](linked-transactions.md) | 8 screens | 4 |
| Historical exchange rates | [historical-exchange-rates.md](historical-exchange-rates.md) | 9 screens | 2 |
| External accounts (statements, balance readings, notifications, Enable Banking, app scan, other APIs) | [external-accounts.md](external-accounts.md) | 46 screens | 7, 9–12 |
| Merchant rename rules | [merchant-rename-rules.md](merchant-rename-rules.md) | 12 screens | 7–9 |
| Backup and sync (data settings in synced tables, visible cloud backups, tiered retention, safety snapshots) | [backup-and-sync.md](backup-and-sync.md) | — | 1 |
| Attachment compression (a Compress box on each upload; AVIF or JPEG at 1080p) | [attachment-compression.md](attachment-compression.md) | — | outside the build order |
| Gemini prompts (one page to edit the system prompt of each kind of Gemini request) | [gemini-prompts.md](gemini-prompts.md) | — | 5 |
| Tags and people (tag picker for hundreds of tags, `#` and `@` read from the notes, People, searchable lists behind long chip rows) | [tags-and-people.md](tags-and-people.md) | 42 screens | outside the build order |

## UI quality bar

The mockups show layout and behaviour. The built screens use Cashcaval's own widgets and theme and are
finished to the standard of the rest of the app:

- Nothing is squeezed, clipped or overlapping; rows that don't fit wrap or scroll.
- Icons, dots and chevrons are vertically centred on the text they belong to, in a fixed-width column.
- Amounts in a list share one right-aligned column; nested rows (receipt items) hang from one continuous
  connector line.
- Outlined and dashed boxes keep at least 8 dp inside and 6 dp outside.
- Main and destructive actions are buttons, rows or menu items, and destructive ones ask first. A minor,
  ancillary action (such as "See prompt") may be a blue text link at the end of the text it belongs to.
- Every Gemini request goes through an "Ask Gemini" sheet that lists what is sent, with a "See prompt"
  link to the exact request (Prompt Preview), built from the same object that is sent.
- Each screen is checked on a phone at 360 dp width and at text scale 1.3 before its step is done.

## Build order

Each step needs only the steps above it. Steps on the same line of the dependency list can run in
parallel.

| # | Step | Plan milestones | Needs | Why here |
|---|---|---|---|---|
| 1 | Shared plumbing | K0 (= EA0) | | Table and sync registry, parent tombstones, `PRAGMA application_id`, Cashcaval's own backup format that round-trips every Cashcaval table, and the "Export to Cashew" action with one transform hook per feature. Cashew import stays as it is; the Google Picker gives Cashcaval access to the Drive attachments it brings in. Backup and sync: custom currencies, custom rates and pins in synced tables, scanner templates in sync, cloud backups in a visible folder with tiered retention, safety snapshots, backup status ([backup-and-sync.md](backup-and-sync.md)). |
| 2 | Historical exchange rates | FX1–FX8 | 1 | Small and self-contained, but it changes how every total converts: dated rates, budgets in their own currency, the net worth graph at each date. Landing it early means later features build on the final rate columns (composites share them; external accounts write statement rates into them). |
| 3 | Composite transactions | C1–C7, C9 | 1 | Items, quantities, transfer items (the user's share and the friends' share to Pending reimbursements), Split from the edit page, the selection menu and a swipe. Defines `CashcavalEntryRef`, which linked transactions and external accounts use. |
| 4 | Linked transactions | L1–L8 | 3 | Refunds, cashback and reimbursements counted with the purchase, refunds of several items of one receipt, the counting rule for discount and voucher items on a receipt, and the Deposits category. Defines `addAsRefund` for external accounts. |
| 5 | Gemini foundation | (shared by C8, EA9, EA10) | 1 | The user's key in secure storage, the model setting, `GeminiRequest`, the Ask Gemini sheet, Prompt Preview, clear errors (HTTP 402). Only ever runs on request. Independent of 2–4, so it can run in parallel with them. |
| 6 | Receipt scan | C8 | 3, 5 | Needs items and quantities (3) and Gemini (5). Photos attach through the existing Drive attachment flow. Built before 4: deposit lines go to the Deposits category, which Cashcaval creates by default. |
| 7 | External accounts, statements | EA1–EA3, with rename R1–R2 | 1, 3 | Data model, merge engine, statement upload (CSV and XLSX), statement files in Drive, the external account screens. No outside service needed. The merge engine needs the rename rules' normaliser (merchant keys, fallback names, R1), and EA1's migration creates the rules table (R2). |
| 8 | Merchant rename rules | R3, R5 | 7 | The rule list and editor (with Apply to past transactions), and display names for statement rows and CSV imports. Rules are worth having once raw statement rows exist. |
| 9 | External accounts, review and balances | EA4–EA6, with rename R4 and R6 | 2, 4, 7, 8 | PDF statements with saved passwords; matching and the review queue (which teaches rename rules, R4, and suggests rules from history, R6); balance checks with offsets and readings. Writes statement rates (2) and refunds (4). |
| 10 | Live sources | EA7, EA8 | 9 | Notifications from bank and wallet apps (new rows go to Review later), then Enable Banking with the user's own application and on-device key. |
| 11 | Gemini for external accounts | EA9, EA10 | 5, 9 | The accessibility scan with Gemini templates for apps and PDF statements, then Gemini reconciliation of unmatched rows. |
| 12 | Other APIs | EA11 | 9 | One service at a time, each after checking its terms; Splitwise first if its API doesn't need a paid plan. |

Dependency list, top to bottom: 1 → (2, 3, 5 in parallel) → 4 → (6, 7) → 8 → 9 → (10, 11, 12).

Schema versions and log type values are placeholders in every plan. They are assigned when each step
merges, in this order: K0 takes the first Cashcaval schema version (1000), exchange rates the next, then
composites, linked transactions, external accounts and rename rules. K0 takes log types 9–12 (custom
currencies, custom rates, pinned transactions, scanner templates), composites take 13, and external
accounts and rename rules take the next values in the order their tables merge.

## Decisions

Every open question in the five plans is decided; each plan's open-questions section records the
decision next to its question. The ones that shape the first milestones:

- **Distribution:** a closed beta for a small group of testers, not Google Play, for now. The
  accessibility scan ships in every build; Play policy is a note for a possible later release.
- **Exports:** Cashcaval reads Cashew exports. Cashcaval's own backup format round-trips all Cashcaval data. A
  separate "Export to Cashew" writes a Cashew-readable file; Cashew-compatible shapes (such as
  "<composite>: <item>" names) exist only there.
- **Backups and sync:** custom currencies, custom rates and pinned transactions move from settings
  into synced tables; other settings sync only on a device's first sync. Cloud backups go to a visible
  My Drive › Cashcaval › Backups folder, kept daily for 7 days, weekly for 8 weeks and monthly for 12
  months. Backups keep links to attachments, not the files.
- **Cashew attachments:** Cashcaval reaches the Drive files of imported attachments through the Google
  Picker, which grants `drive.file` access to the files the user picks. Cashcaval requests no broader
  Drive scope.
- **Composites:** items count as transactions (as now); quantities and unit prices are structured;
  transfer items carry shares owed by friends; repeating composites are out of scope.
- **Refunds:** a linked refund counts with the purchase by default; discounts and vouchers on a receipt
  always count against it; the Transactions header keeps real dates. Link kinds are Refund, Cashback
  and Reimbursement (employers, insurers). Money between friends moves by transfers to and from a
  Pending reimbursements account; loans are for explicit, longer-term debts.
- **Deposits:** ordinary expenses in a Deposits category, refunds and vouchers ordinary income in it;
  no deposits page.
- **Exchange rates:** dated rates on for everyone; dates before March 2024 use the earliest rate, marked
  approximate; custom rates apply from the day they are set; budgets show in their own currency; the net
  worth graph converts balances at each point's date; statement rates are written as fixed rates (also
  on main-currency transactions paid abroad) unless they are more than 10 % off the day's rate.
- **External accounts:** one per Cashcaval account; consent dates and source status may live in the synced
  database; raw payloads are kept; automatic links use the conservative rule; new notification rows go
  to Review later; posting delay starts at 5 days and is learned; decrypted statement copies are off by
  default; statement passwords are never saved on the web; Enable Banking keys stay on the device and
  each user registers their own application; API services use personal keys and come last.
- **Rename rules:** a rule may set a category; renaming past transactions (titles, and the rule's
  category when it has one) is offered unchecked, and again from the rule's page and on every save; rules are offered only for transactions linked to an
  external row; account rules become global when the account is unlinked.
- **Gemini:** only on request, never in the background, always through the Ask Gemini sheet with
  Prompt Preview. The system prompt of each kind of request is editable on one page (Gemini settings ›
  Prompts); the response schema stays Cashcaval's.
