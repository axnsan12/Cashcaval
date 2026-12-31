# Storage format

This document describes where Cashcaval keeps its data and in what format. Cashcaval inherits its storage
from Cashew 5.4.3 and imports and exports Cashew backup files, including those of Cashew 6.x
(database schema v47–v49), for compatibility. It covers:

| Part | Source |
|---|---|
| Cashew **5.4.3+416** | The `upstream` remote, `main` at `9cfbe50c` (last public source, `budget/pubspec.yaml`), read directly |
| Cashew backup files | Four files confirm the on-disk format: one at schema v46, one at v48, one legacy sync file, and one at v49. Only their schema, key names and aggregate counts were read |
| Cashcaval | Its own source in this repository: schema versions from 1000, backups, sync and web storage |

Claims about Cashew are tagged with where they come from:

- **[src]**: read in the 5.4.3 source.
- **[bak]**: observed in a Cashew backup file.
- **[inf]**: inferred from the above; verify before relying on it.

---

## 1. Where everything lives

Cashew 5.4.3:

| Data | Location | Format | Notes |
|---|---|---|---|
| Main database | App documents dir: `db.sqlite` | SQLite, managed by drift | [src] `database/platform/native.dart` |
| User settings (live copy) | SharedPreferences key `userSettings` | JSON object as a string | [src] `struct/settings.dart` |
| User settings (backup copy) | DB table `app_settings`, row `settings_pk = 0` | Same JSON string | Written by `backupSettings()` before each backup [src] |
| Other app prefs | SharedPreferences: `clientID`, `dateOfLastSyncedWithClient`, `globalCollapsedFutureID`, `labelsFromNotesPending` (set by the upgrade to schema 1018 until the notes are read), `labelsFromNotesWritten` (set while only the last step of that is left) and `labelsFromNotesResult` (what that did, as JSON, until its card on Home is closed), `askBeforeSyncAfterRestore` (a restored backup whose sync the user hasn't decided on yet), `deletingAppData` (a reset of a damaged database that hasn't ended), `balanceRemindersPlan` and `balanceRemindersTold` (the scheduled notifications about balance checks, and the checks that this device told of), … | Strings / JSON strings | [src] |
| Home-screen widget data | Android SharedPreferences `HomeWidgetPreferences` (the `home_widget` plugin's store) | Strings written from Dart via `home_widget` | [src] `widgets/util/checkWidgetLaunch.dart` |
| Sync scratch DB | App documents dir: `syncdb.sqlite` | SQLite | Downloaded copy of a remote sync DB [src] |
| Cloud backups | Google Drive **appDataFolder** (hidden, per-app), root level | `db-v<schema>-<deviceName>.sqlite` | [src] |
| Cloud sync | Google Drive appDataFolder, root level | `sync-<clientID>.sqlite`, one per device | [src], see §5.1 |
| Attachments (photos, files) | User's **visible** Google Drive, folder `Cashew` in My Drive | Original file named `yyyy-MM-dd-hhmmss<originalName>`; its `webViewLink` is appended to the transaction **note** | [src] `struct/uploadAttachment.dart`; a v48 backup note contains a `drive.google.com` link [bak] |
| Manual export | User-chosen location via share/save dialog | `cashew-<timestamp>.sql`. This is the raw SQLite file despite the `.sql` extension. | [src] `widgets/accountAndBackup.dart:1518` |
| CSV export | User-chosen location | CSV, see §6 | [src] |
| Web build | Browser IndexedDB `db` via drift `WebDatabase` (fallback: localStorage key `moor_db_str_db`) | SQLite bytes | [src] `database/platform/web.dart`. Syncs with the apps through the same Drive appDataFolder (§5.2) |
| Android OS backup | Google One / Android Auto Backup | Whole app data dir | [src][inf] The 5.4.3 manifest sets no `allowBackup`, so the default (`true`) applies and the OS may back up `db.sqlite` and prefs on its own. |

**Photos are never stored in the database or in appDataFolder.** They are uploaded to the visible
`Cashew` folder in the signed-in user's Drive, and only a link is kept inside the transaction's
`note` text. A transaction carries no attachment column.

Cashcaval keeps the database, the settings and the widget data in the same places. It differs in these
points:

| Data | Cashcaval |
|---|---|
| Cloud backups | My Drive › Cashcaval › Backups, or `Backups` in the user's folder on a WebDAV server, visible to the user, named `cashcaval-<yyyy-MM-dd-HHmmss>-<device>-v<schema>.sqlite` with `-manual` before the extension for a backup the user started (`struct/cloudBackups.dart`). Automatic backups are kept in tiers: the newest of each of the last 7 days, 8 ISO weeks and 12 months. Manual backups are never deleted automatically (`struct/backupRetention.dart`). Backups from Cashcaval builds that wrote to appDataFolder are listed as older backups |
| Local backups | "Data Recovery" snapshots in the app's private storage (`cashcaval-recovery-…`), removed on uninstall. Safety snapshots (`cashcaval-safety-…`, at most 5) before a schema upgrade, a restore or an import of a data file, deleting 20 or more transactions at once, a sync merge that deletes 20 or more local rows, and renaming, deleting or changing tags in 20 or more notes at once (`struct/localBackups.dart`). The web build has none |
| Cloud sync | One file per device, in the `devices` folder of appDataFolder or the `Sync` folder on a WebDAV server (§5.3) |
| Storage connection | SharedPreferences key `storageConnection`: the kind, address, user name and folder of a WebDAV server, or `none` after the user disconnected one. Without the key, a device that is signed in to Google uses Google Drive (`struct/storage/storageConnection.dart`). `storageSyncedAt` and `storageBackedUpAt` hold the times of the last sync and of the last backup by a background job, in milliseconds, `storageUnsentChanges` whether there are changes to send, which starts and ends the background job, `storageRefusedAt` when the storage last refused a sync or a file, and `startedSchemaVersion` the schema version of the app's last start |
| Android OS backup | As in Cashew, without the diagnostics folders `scan_diagnostics/` and `diagnostics/`, Gemini's suggestions `externalGeminiSuggestions.json`, the sent requests of the category suggestions `aiCategoryRequests.json`, the failed AI requests `aiErrors.json` and the notifications that couldn't be read `externalNotificationFailures.json` of the app support directory, and without the other notifications that the app keeps, in the folder `no_backup/notifications`, which Android always leaves out, or in the SharedPreferences file `CashcavalNotificationQueue` of versions up to 7.3.0, which all stay on the phone, and without the files that wait for their upload, which would take the space of Google's backup (`res/xml/data_extraction_rules.xml`, `res/xml/backup_rules.xml`) |
| Attachments and statement files | The folder of the storage, `Cashcaval` in My Drive or the user's folder on a WebDAV server: attachments directly in it, statement files in `Statements/<account>`. A note holds the link `https://cashcaval.cvjd.me/file#<key>`, and `named_files` says where the file is ([features/storage.md §8](features/storage.md#8-backups-and-files)) |
| Files on the device | `file_uploads/` in the app support directory: the files that wait for their upload, by their key. `files/` in the cache directory: copies of files that were added or opened, up to 200 MB. The web app keeps both in the IndexedDB database `cashcaval-files`, with up to 50 MB of copies. `storageFilesWaiting` in SharedPreferences says whether files wait, and `fileBeingWritten` which file is being uploaded |
| Manual export | `cashcaval-<timestamp>.sql`, Cashcaval's own format (§4). **Export to Cashew** writes `cashew-<timestamp>.sql` at schema v49 |
| Secrets | The API keys of Gemini and OpenRouter, the saved statement passwords, the password of a WebDAV server and the Enable Banking application and sessions live in secure storage: Keystore-backed on Android, browser storage encrypted with WebCrypto on the web (`struct/secureSecrets.dart`). They never enter the settings JSON, the database, backups, exports or sync |
| Gemini's model list | SharedPreferences key `geminiModelList`: the models Gemini listed for the saved key, and when. Kept until the key changes, and never in the settings JSON, backups, exports or sync (`struct/ai/aiModels.dart`) |
| OpenRouter's model list | SharedPreferences key `openRouterModelList`: the models of OpenRouter that can answer, and when they were loaded. Kept until the key changes, and never in the settings JSON, backups, exports or sync (`struct/ai/openRouterModels.dart`) |
| Private mode | SharedPreferences key `privateMode`: which amounts are hidden, and the limit with its currency. It belongs to the device: never in the settings JSON, backups, exports or sync (`struct/privateMode.dart`). Android's own backup of the phone has it, with all other SharedPreferences |
| Web build | sqlite3 WASM over IndexedDB (§5.2) |

### Is there a server?

Cashew has **no first-party backend for user data**. All user data stays on the device or in the
user's own Google Drive. The network services Cashew 5.4.3 talks to are [src]:

| Endpoint | Purpose | Data sent | Notes |
|---|---|---|---|
| Google Sign-In + Drive v3 (`drive.appdata`, `drive.file`, `userinfo.email`, `userinfo.profile`) | Backups, sync, attachments | Whole DB file, attachment files | |
| Gmail API (`gmail.readonly`, `gmail.modify`) | Auto-create transactions from bank e-mails (scanner templates) | Reads mail | Only behind the debug-only `emailScanning` flag |
| Firebase project `budget-app-flutter`: Firestore + Auth | Shared budgets (behind the debug-only `sharedBudgets` flag, so off in release builds); **feedback** submissions | Shared budget entries; feedback text | FlutterFire SDK |
| Firebase Hosting `cashewapp.web.app` | Marketing site, FAQ, privacy policy, and the verified App Links domain (`/addTransaction…` etc.) | none | Not in the repo |
| Firebase Hosting `budget-track.web.app` | The Flutter **web build** of the app (`budget/firebase.json`, site `budget-track`) | none (data stays in the browser and the user's Drive) | |
| `docs.google.com/spreadsheets/d/<id>/gviz/tq?tqx=out:csv` | Import a public Google Sheet as CSV | none | |
| `cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@latest/v1/currencies/usd.min.json` | Exchange rates (third-party, free) | none | |
| Google Play Billing / StoreKit | Cashew Pro | Purchase | |

Consequences for Cashcaval:

1. **A Drive appDataFolder belongs to the Google Cloud project of the OAuth client.** Cashcaval has
   its own OAuth clients and project, so it **cannot read Cashew's cloud backups or sync
   folder**. Data moves from Cashew to Cashcaval only through an exported backup file (§4). Cashew's
   attachment files are out of reach at first too, because `drive.file` only covers files the app
   itself created or the user opened with it. The attachment links stored in notes still open in a
   browser. Files the user picks in the Google Picker join what `drive.file` covers, so Cashcaval gets
   access to them that way
   ([features/backup-and-sync.md §4.7](features/backup-and-sync.md#47-attachments-imported-from-cashew)).
2. The feedback endpoint and the App Links domain belong to the original author. Cashcaval has no
   feedback endpoint, no Firebase and no Pro tier, and uses its own domain, `cashcaval.cvjd.me`, with its
   own `assetlinks.json` ([google-cloud-setup.md §5](google-cloud-setup.md#5-app-links-assetlinksjson)).

---

## 2. The database

### 2.1 Conventions

- Engine: SQLite (`sqlite3` + `drift` Dart packages). [src]
- `PRAGMA user_version` is the drift **schema version**: **46** in source 5.4.3, **47–49** in Cashew
  6.x backup files (a v49 export carries `user_version = 49`), and **1000** and up in Cashcaval (§2.5).
  [src][bak]
- `PRAGMA application_id` is 0 in Cashew's files and `0x4343564C` ("CCVL") in Cashcaval's. Cashcaval
  writes it each time it opens a database, so an imported Cashew file carries it from then on.
- Cashew 6.x exports use `page_size 4096`, `journal_mode delete`, and no free pages (compacted).
  Cashcaval's exports are compacted the same way. [bak]
- Primary keys are `TEXT` UUID v4 strings (`uuid.v4()` client default). The seeded defaults use short
  ids: the default wallet is `"0"` and the default categories are `"1"`… [src][bak]
- `DateTime` columns are `INTEGER` **Unix seconds** (drift default encoding). [bak]
- Booleans are `INTEGER 0/1` with `CHECK (x IN (0,1))`. [bak]
- Enums are `INTEGER` = Dart enum **index**, so declaration order is part of the format (§2.4).
- Names, titles and notes that the user types in Cashcaval are stored without whitespace at their start and end.
  Rows from an import, a restored backup or a sync keep theirs until the user saves them.
- Lists are `TEXT` holding JSON arrays: string lists (`["uuid", …]`) or index lists (`[1,0,2]`). [src][bak]
- `amount` is a signed `REAL`: expenses are negative and income positive, consistent with the
  `income` flag. Floating point is used and no minor-unit integer is stored. [src][bak]
- `date_time_modified` (where present) drives sync conflict resolution: the latest wins (§5).
- Artifact: drift `withDefault(Constant(DateTime.now()))` is evaluated **when the table is created**,
  so the `DEFAULT` of `date_time_modified` / `original_date_due` is a frozen timestamp from the
  device's first install or migration. Never rely on it.
- Foreign keys are declared but drift only enforces them if `PRAGMA foreign_keys = ON`.

### 2.2 Tables (schema v49)

The tables of a v49 export are **identical** to v48 (`budget/test/fixtures/cashew_schema_v49.sql`,
from a Cashew v49 export). Columns marked **(v47–48)** are not in source 5.4.3.

**`wallets`** (accounts). Dart class `TransactionWallet`.

| Column | Type | Meaning |
|---|---|---|
| `wallet_pk` | TEXT PK | UUID; `"0"` = default/primary-seed account |
| `name` | TEXT | ≤250 chars |
| `colour` | TEXT? | Hex colour string; null means theme colour |
| `icon_name` | TEXT? | Asset icon name |
| `emoji_icon_name` | TEXT? | **(v47–48)** emoji used as the icon |
| `date_created`, `date_time_modified` | INTEGER | Unix seconds |
| `order` | INTEGER | Display order |
| `currency` | TEXT? | Currency code (lower-case keys of the exchange-rate map, e.g. `usd`) |
| `currency_format` | TEXT? | Custom number format for the account |
| `decimals` | INTEGER | Default 2. Decimal places for the account |
| `home_page_widget_display` | TEXT? | JSON index list of `HomePageWidgetDisplay` |
| `archived` | INTEGER bool | **(v47–48)** hidden account |

**`categories`**. Dart class `TransactionCategory`.

| Column | Type | Meaning |
|---|---|---|
| `category_pk` | TEXT PK | UUID or seeded `"1"`… |
| `name`, `colour`, `icon_name`, `emoji_icon_name` | | as above |
| `date_created`, `date_time_modified`, `order` | | |
| `income` | bool | Category defaults new transactions to income |
| `method_added` | INTEGER? | `MethodAdded` |
| `main_category_pk` | TEXT? FK→categories | null = main category; otherwise this row is a subcategory |
| `archived` | bool | **(v47–48)** hidden category |

**`transactions`**

| Column | Type | Meaning |
|---|---|---|
| `transaction_pk` | TEXT PK | UUID |
| `paired_transaction_fk` | TEXT? FK→transactions | The other half of a transfer. One of the two rows holds it (§2.6) |
| `name` | TEXT | Title, ≤250 |
| `amount` | REAL | Signed (expense < 0) |
| `note` | TEXT | ≤500, which nothing enforces. Attachment links are appended here |
| `category_fk` | TEXT FK | Required |
| `sub_category_fk` | TEXT? FK | |
| `wallet_fk` | TEXT FK | Default `"0"` |
| `date_created` | INTEGER | **The transaction date**, not the row creation time |
| `date_time_modified` | INTEGER? | Last edit; sync key |
| `original_date_due` | INTEGER? | For scheduled items: due date before being paid |
| `income` | bool | |
| `period_length`, `reoccurrence` | INTEGER? | Repeat every `period_length` × `BudgetReoccurence` |
| `end_date` | INTEGER? | Repeat end |
| `upcoming_transaction_notification` | bool? | |
| `type` | INTEGER? | `TransactionSpecialType` (null = normal) |
| `paid` | bool | For credit/debt the semantics are inverted (paid=true until settled) |
| `created_another_future_transaction` | bool? | Next instance already generated |
| `skip_paid` | bool | Skipped instance |
| `method_added` | INTEGER? | `MethodAdded` |
| `transaction_owner_email`, `transaction_original_owner_email`, `shared_key`, `shared_old_key`, `shared_status`, `shared_date_updated`, `shared_reference_budget_pk` | | Firestore shared-budget fields. Unused, but **still present in v49 files and part of an index**; keep them |
| `objective_fk` | TEXT? FK→objectives | Goal the transaction contributes to |
| `objective_loan_fk` | TEXT? FK→objectives | Long-term loan |
| `budget_fks_exclude` | TEXT? | JSON string list of budget pks this transaction is excluded from |

**`budgets`**

| Column | Type | Meaning |
|---|---|---|
| `budget_pk` | TEXT PK | |
| `name`, `amount`, `colour` | | |
| `start_date`, `end_date` | INTEGER | |
| `wallet_fks`, `category_fks`, `category_fks_exclude` | TEXT? | JSON string lists |
| `income` | bool | Savings budget (true) vs expense budget |
| `archived`, `pinned` | bool | |
| `added_transactions_only` | bool | "Added only" budgets: only transactions added to the budget count |
| `period_length`, `reoccurrence` | INTEGER | Cycle (`period_length` × `BudgetReoccurence`) |
| `date_created`, `date_time_modified`, `order` | | |
| `wallet_fk` | TEXT | Currency/base account |
| `budget_transaction_filters` | TEXT? | JSON index list of `BudgetTransactionFilters` (null = defaults) |
| `member_transaction_filters` | TEXT? | JSON string list (shared budgets) |
| `shared_key`, `shared_owner_member`, `shared_date_updated`, `shared_members`, `shared_all_members_ever` | | Shared-budget leftovers |
| `is_absolute_spending_limit` | bool | Category limits are absolute amounts rather than percentages |

**`category_budget_limits`**: `category_limit_pk` PK, `category_fk`, `budget_fk`, `amount` REAL,
`date_time_modified`, `wallet_fk`.

**`associated_titles`** (title → category autocomplete): `associated_title_pk` PK, `category_fk`, `title`,
`date_created`, `date_time_modified`, `order`, `is_exact_match` bool, `archived` bool **(v47–48)**.

**`objectives`** (goals and long-term loans): `objective_pk` PK, `type` (`ObjectiveType`), `name`, `amount`,
`order`, `colour`, `date_created`, `end_date`, `date_time_modified`, `icon_name`, `emoji_icon_name`,
`income` (for loans: true = lent, false = borrowed), `pinned`, `archived`, `wallet_fk`.

**`scanner_templates`** (notification/e-mail parsing rules): `scanner_template_pk` PK, `date_created`,
`date_time_modified`, `template_name`, `contains` (match text), `title_transaction_before/after`,
`amount_transaction_before/after` (delimiters around the value), `default_category_fk`, `wallet_fk`,
`ignore` bool, `default_title` TEXT? **(v47–48)**. In 5.x these drove Gmail scanning. Cashcaval converts
them into its own notification templates (schema 1004, §2.5) and keeps the rows as imported.

**`delete_logs`** (sync tombstones): `delete_log_pk` PK, `entry_pk` (pk of the deleted row), `type`
(`DeleteLogType`), `date_time_modified`.

**`app_settings`**: `settings_pk` INTEGER PK AUTOINCREMENT (always 0), `settings_j_s_o_n` TEXT, `date_updated`
INTEGER. Note the column name `settings_j_s_o_n` (drift snake-cased `settingsJSON`).

**`tags`** **(v47–48)**: `tag_pk` TEXT PK, `name`, `colour`, `icon_name`, `emoji_icon_name`, `order`,
`archived`, `date_created`, `date_time_modified`.

**`transaction_to_tag_links`** **(v47–48)**: (`transaction_pk` FK→transactions, `tag_pk` FK→tags), composite PK.
This table has no `date_time_modified`.

### 2.3 Schema history

| Version | Change | Evidence |
|---|---|---|
| ≤46 | Everything in `budget/drift_schemas/drift_schema_v33…v46.json` and the migrations in `tables.dart` | [src] |
| 47–48 | `archived` on `wallets`, `categories`, `associated_titles`. `emoji_icon_name` on `wallets`. `default_title` on `scanner_templates`. New tables `tags` and `transaction_to_tag_links`. (Which change landed in v47 and which in v48 cannot be told apart from the backups.) | [bak] diff of the v46 and v48 backups (`cashew_schema_v46.sql`, `cashew_schema_v48.sql` in `budget/test/fixtures/`) |
| 49 | No table or column change: the v49 export has exactly the v48 tables. Version 49 adds five indexes on `transactions` (`budget/test/fixtures/cashew_schema_v49_indexes.sql`) that live only in the app's own database: the export contains **none** of them, only SQLite's automatic PK indexes | [bak] |

```sql
CREATE INDEX transactions_category_date      ON transactions (category_fk, date_created);
CREATE INDEX transactions_subcategory_date   ON transactions (sub_category_fk, date_created);
CREATE INDEX transactions_date_time_modified ON transactions (date_time_modified);
CREATE INDEX transactions_wallet_date_totals ON transactions (wallet_fk, date_created, paid, amount, category_fk, sub_category_fk, income, type, skip_paid, objective_fk, objective_loan_fk, shared_reference_budget_pk, transaction_pk);
CREATE INDEX transactions_date_wallet_totals ON transactions (date_created, wallet_fk, paid, amount, category_fk, sub_category_fk, income, type, skip_paid, objective_fk, objective_loan_fk, shared_reference_budget_pk, transaction_pk);
```

Cashcaval treats these indexes, and the ones its own schema versions add, as **local-only**: it creates
them with `IF NOT EXISTS` whenever a database is opened or restored (`createLocalIndexes`), never
expects them in an imported file, and drops them from export snapshots
(`database/platform/shared.dart`).

### 2.4 Enums (stored as index)

Source 5.4.3 [src] compared with the values in Cashew v47–v49 files.

| Enum | 5.4.3 (index order) | v47–v49 files | Used in |
|---|---|---|---|
| `BudgetReoccurence` | custom, daily, weekly, monthly, yearly | same | `transactions.reoccurrence`, `budgets.reoccurrence` |
| `TransactionSpecialType` | upcoming, subscription, repetitive, credit (lent), debt (borrowed) | same | `transactions.type` |
| `ObjectiveType` | goal, loan | same | `objectives.type` |
| `MethodAdded` | email, shared, csv, preview, appLink | same | `transactions.method_added`, `categories.method_added` |
| `SharedStatus` | waiting, shared, error | same | `transactions.shared_status` |
| `SharedOwnerMember` | owner, member | same | `budgets.shared_owner_member` |
| `BudgetTransactionFilters` | addedToOtherBudget, sharedToOtherBudget, includeIncome, includeDebtAndCredit, addedToObjective, defaultBudgetTransactionFilters, includeBalanceCorrection | same | `budgets.budget_transaction_filters` |
| `HomePageWidgetDisplay` | WalletSwitcher, WalletList, NetWorth, AllSpendingSummary, PieChart | **+5 StackedBarGraph, +6 LineGraph** | `wallets.home_page_widget_display` |
| `DeleteLogType` / `UpdateLogType` | 0 TransactionWallet, 1 TransactionCategory, 2 Budget, 3 CategoryBudgetLimit, 4 Transaction, 5 TransactionAssociatedTitle, **6 ScannerTemplate, 7 Objective, 8 Unused** | 0–5 same, **6 Objective, 7 Unused, 8 Tag**. ScannerTemplate is gone | `delete_logs.type` |

**`delete_logs.type` was renumbered after 5.4.3.** The v47+ numbering drops `ScannerTemplate`, so
`Objective` moved from 7 to 6, and the placeholder `Unused` (added in Aug 2024 by upstream commit
`53a79b58`, "Fix sync client missing enum") moved from 8 to 7. `Tag` takes 8. A tombstone written by
≤ 5.4.3 therefore reads differently in a v47+ database: 6 (scanner template) reads as an objective
deletion, which is a harmless no-op because no objective has that key; 7 (objective) reads as
`Unused` and is ignored.

Cashcaval uses the v47+ numbering. Its v47 migration, which runs on a file with `user_version ≤ 46`,
deletes rows of type 6 and moves types 7 and 8 down by one. Tombstones only matter for sync, so this is
a safety measure rather than a compatibility requirement. Cashcaval's own types follow `Tag`: 9
`CustomCurrency`, 10 `CustomRate`, 11 `PinnedTransaction`, 12 `ScannerTemplate` (Cashcaval syncs scanner
templates again), 13 `CompositeTransaction`, 14–24 the external-account tables, 25 `MerchantRenameRule`,
26 `Person`, 27 `BudgetSpan` and 28 `NamedFile` (`DeleteLogType` in `tables.dart`). A new type goes at the end. Export to Cashew removes
delete logs of these types.

Biweekly and quarterly repeats are 2 × weekly and 3 × monthly through `period_length`, not separate
enum values. [inf]

### 2.5 Cashcaval's schema versions

Cashcaval's schema versions start at **1000**, so a Cashew file is never taken for a Cashcaval one. Each
version migrates from the one before; a Cashew file migrates through v47–v49 first.

| Version | Change |
|---|---|
| 1000 | Tables `custom_currencies`, `custom_rates` and `pinned_transactions`: data that Cashew keeps in its settings JSON (§3) moves into synced tables |
| 1001 | Historical exchange rates: table `exchange_rates` (a cache of daily rates) and columns `exchange_rate`, `exchange_rate_currency` and `exchange_rate_origin` on `transactions` (a rate fixed per transaction) |
| 1002 | Composite transactions: table `composite_transactions` and columns `composite_fk`, `composite_order`, `quantity`, `quantity_unit` and `unit_price` on `transactions` |
| 1003 | Linked transactions: columns `linked_transaction_fk` and `link_type` on `transactions` |
| 1004 | External accounts and merchant rename rules: tables `external_accounts`, `external_sources`, `external_source_states`, `external_imports`, `external_source_rows`, `external_transactions`, `external_matches`, `external_match_decisions`, `external_balances`, `external_balance_offsets`, `external_parse_templates` and `merchant_rename_rules`. Cashew's `scanner_templates` rows are converted into notification templates |
| 1005 | Tags and people: tables `people`, `transaction_to_person_links` and `transaction_dismissed_hashtags` (the `#` and `@` words of a transaction's note that are turned off, by kind and key), and the local index `transaction_to_tag_links_tag`. See [features/tags-and-people.md](features/tags-and-people.md) |
| 1006 | Repeat day: column `repeat_day` on `transactions`, the day of the month (1–31) that a monthly or yearly repeat falls on. A shorter month uses its last day, so 31 is the last day of every month. It counts only while `date_created` falls on it, because a new date moves the series. A series on March 30 that is moved to February 28 goes on from the 28th, and one on March 31 stays on the last day. 0 means the day of `date_created`. Null means the same, on a row that does not repeat by the month or that a version without the column wrote, which is what existing transactions keep. The rules are in `struct/repeatDay.dart` |
| 1007 | Columns `category_fk` and `sub_category_fk` on `composite_transactions`: the category chosen for a composite as a whole. Null, also for every composite that existed before, means that it follows its items. See [features/composite-transactions.md](features/composite-transactions.md#the-category-of-the-whole-receipt) |
| 1008 | The value `manual` of `external_sources.kind`, for the external transactions that the user inserts by hand. No table changes. The version rises so that an older app refuses a file with a source kind that it doesn't know. See [features/external-accounts.md](features/external-accounts.md#68-accuracy-clean-slates-and-rows-typed-by-hand) |
| 1009 | Clean slates: column `clean_slate` on `external_balances`, and the value `cashcaval` of its `type`. Each external account gets one without a balance on its `match_from` day, with the key `slate-<external_account_pk>` and the account's `date_created` as its modified time, so every device adds the same row. The balance correction of a clean slate is a transaction with the key `correction-<external_balance_pk>`; the upgrade writes none. See the same section |
| 1010 | Row versions: table `row_versions`, the version of each synced row and of each deletion. Existing rows and delete logs start with their modification time. Temporary triggers write it from then on (`database/rowVersions.dart`). See [features/storage.md §5.1](features/storage.md#51-row-versions) |
| 1011 | Budgets that keep their past periods: table `budget_spans`, the values that a budget has in its periods before a day. It starts empty. The `budgets` row and `category_budget_limits` hold the values of the last periods. See [features/budget-history.md §7](features/budget-history.md#7-data-model-and-calculations) |
| 1012 | Correction of a wrong clock: columns `written_at` and `replaced_at` on `row_versions`. Both are null for every existing version. See [features/storage.md §5.6](features/storage.md#56-a-wrong-clock) |
| 1013 | Links for old transfers: the upgrade fills `paired_transaction_fk` of the transfers without one and repairs the links that break the rules (§2.6). No table changes |
| 1014 | Payments that a refund cancels out: `external_match_decisions.paired_external_fk`, and the match kind `pairSuggested`. The column holds the key of the other half of a pair, `""` in a decision without one, and null in a decision that an older version wrote, which says nothing about a pair. A pair counts only when both decisions are `ignored` and name each other. A decision that names one half alone settles nothing. See [features/cancelled-pairs.md §4](features/cancelled-pairs.md#4-what-is-stored) |
| 1015 | Transactions in another currency: columns `original_amount`, `original_currency` and `amount_source` on `transactions`, all three or none. `original_amount` is what was paid, signed like `amount`, in `original_currency`, a lower-case code that is never the account's. `amount_source` says where `amount` comes from: 0 the rate of the day, 1 a rate that the user typed, 2 an amount that the user typed, 3 pending at the bank, 4 booked by the bank. 0, 1 and 3 are estimates. The rate columns of such a row hold the rate that follows from the two amounts, with origin `user`. Existing rows stay null, which means the currency of the account. See [features/transaction-currency.md §4](features/transaction-currency.md#4-data-model) |
| 1016 | Links to a whole composite: column `linked_composite_fk` on `transactions`, the composite that a row is linked to instead of a transaction. An empty text says that the link was taken off, and null that there is none or that a version without the column wrote the row. `link_type` gets the value `fee`, which an older app doesn't know, and upcoming and repeating rows can be items of a composite. See [features/repeating-receipts-and-fees.md §5](features/repeating-receipts-and-fees.md#5-data-model) |
| 1017 | Files with a row: table `named_files`, the attachments and statement files that Cashcaval saved, by the hash of their content, and column `named_file_fk` on `external_imports`. The table starts empty: attachments from before are links to Google Drive in the notes, and statement files keep their `drive_file_id`, until a copy to another storage gives them a row. See [features/storage.md §8](features/storage.md#8-backups-and-files) |
| 1018 | Tags and people in the notes: column `dismissed_hashtags` on `composite_transactions`, the turned-off words of a receipt's note as a JSON list of their keys with the sigil. Null means that a version without the column wrote the row. From this version on, a transaction has a tag or a person exactly when its note, or that of its receipt, has the word, and no two tags have the same name. The first start after the upgrade reads all notes, writes the missing words and merges the tags with the same name (`struct/tidyLabels.dart`). A note may hold 2,000 characters instead of 500. See [features/tags-and-people.md](features/tags-and-people.md).<br>Money that comes back for a transfer or an income: a refund, cashback or reimbursement that is an income can name a side of a transfer or another income as its main transaction. No table changes for it. See [features/linked-transactions.md](features/linked-transactions.md#invariants).<br>The version rises so that an older app refuses the file. It would take such a link off after a sync or an import, and it doesn't keep tags and notes together |
| 1019 | Balance checks: column `check_every_days` on `external_accounts`, every how many days the balance of a shadow account is due to be checked. 0 turns the checks off. Null stands for the default of 14 days: the user hasn't picked another value, or a version without the column wrote the row. See [features/balance-checks.md §4](features/balance-checks.md#4-data-model) |
| 1020 | Balances from notifications: the value `notification` (9) of the `type` of `external_balances`, the balance after a payment as a notification printed it. No table changes. Earlier versions can't read the value, so the version keeps such rows away from them. On the upgrade, accounts whose `offset_applies_to` has the bit of the readings (64) get the one of the notifications (512) too, without a new modified time, so every device makes the same change. See [features/external-accounts.md §7.1.4](features/external-accounts.md#714-balances-from-notifications) |

**The key "-1".** The add page gives a transaction this key until it is saved, and no stored row may have
it. Cashcaval up to 7.1.0 could store one item of a new refund receipt there. `rekeyPlaceholderTransaction`
(`database/placeholderTransaction.dart`) runs whenever a database opens, one of another device in a sync and a
restored backup included. It gives such a row a key derived from its receipt, so every device comes to
the same key, moves everything that names the row, and leaves a delete log for "-1".

The documents in [features/](features/README.md) describe each table. A new version takes the next number
and adds a row here. The migrations are in
`tables.dart` (`from49To1000` onwards).

drift writes `user_version` only after the whole upgrade and the work that `beforeOpen` does for it. An
upgrade that is cut off, such as by a closed app or browser tab, starts again at its first step on a file
that already has some of the changes. The steps from 49 on can therefore run twice: `_addColumnOnce`
skips a column that exists, and `createTable` a table.

**Import.** `databaseFileProblem` in `tables.dart` reads `user_version` from the SQLite header. A
version below 1000 is a Cashew file, accepted up to v49 (`newestCashewSchemaVersion`); a version from
1000 is a Cashcaval file, accepted up to the app's own version. A newer file is refused with a message
for the user.

### 2.6 The two sides of a transfer

A transfer is two Balance Corrections (category "0") in two accounts, in opposite directions. One of them names
the other in `paired_transaction_fk`, and only that link makes a pair. The functions are in
`database/transferLinks.dart`.

**One to one.** A row is in one pair at most, as the row that names or as the one that is named.

- A row that gets another category has no link, and neither has the row that named it. The same holds when one
  side is deleted. A side that is restored from the activity log gets its partner back, unless that one has
  another partner by then.
- While three rows share a link, none of them has another side, so "Update Both", "Delete Both" and paying
  change one row only.
- `repairTransferLinks` runs after a sync merge, after a restored backup and in the upgrade to 1013. It clears
  links that name a missing row or a row of another category. Of several links that share a row, it keeps the
  one of a receipt's item, then one whose amounts fit, then the one of the older row, by `date_created` and by
  key. A transfer item of a receipt keeps the key of a missing side, which the editor offers to replace.

**Linking by time.** Old Cashew files hold transfers without a link, and so does a CSV file.
`linkTransfersByTime` links them once. It runs in the upgrade to 1013, which a Cashew file, an older Cashcaval
backup and the file of another device in a sync go through too. After a CSV import it runs for the rows of that
import. Two rows become a pair when all of this holds:

- neither is in a pair, belongs to a receipt or is the correction of a clean slate;
- they are at most one second apart, in different accounts and opposite directions;
- they have the same type and payment state;
- their amounts are opposite in one currency, or they have the same note;
- neither has another candidate.

A transfer writes one note on both sides ("Transferred Balance", then "Card → Cash"), and a correction names its own
account there. So the note joins a transfer between two currencies, whose amounts say nothing, and one of which a
side was edited to another amount. An account without a currency counts as having the other one's. Transfers of one
minute between the same accounts share their note, so rows with both signs find each other first.

The outgoing row names the incoming one. Everything else stays without a link, such as two corrections in the same
minute, or an old transfer of which one side got another amount and another note.

**Times.** Saving a Balance Correction moves it to second :30 when it is negative and :31 when it is positive.
This keeps the outgoing side first in lists, and Cashew pairs rows by time when they have no link.

**Sync.** These functions leave `date_time_modified` alone, because every device makes the same changes by
itself. The row's version goes up by one millisecond, so a change that the user made on another device wins over
them. The upgrade raises the versions itself (`raiseRowVersion`), because the triggers don't run during an upgrade.
Two devices whose rows differ can come to different links, and the next sync settles on one of them. The upgrade of
a file from another device only adds links: that device can lack a row that is there for the others.

---

## 3. Settings JSON

`appStateSettings` is one flat JSON object. It lives in SharedPreferences under `userSettings`, and a copy
goes into `app_settings` before every backup or sync upload. On restore, `databaseJustImported = true`
makes the next launch load the JSON from the DB, fill in missing keys from `getDefaultPreferences()`,
run key migrations, and reset `locale` to `"System"`. [src]

- Source 5.4.3 defines **217** default keys (`struct/defaultPreferences.dart`).
- The v48 backup holds **372** keys: **158 new**, and 3 dropped (`emailScanning`,
  `emailScanningPullToRefresh`, `colorTintCategoryIcon`).
- The v49 export holds **423** keys: 51 more than the v48 backup, none removed. [bak]
  Notable additions:
  - Local backups: `autoBackupsLocal(Backup)`, `autoBackupsFrequencyLocal(Backup)`, `backupLimitLocal(Backup)`,
    `numBackupsLocal(Backup)`, `lastAutoLocalBackup`, `lastManualLocalBackup`, `lastLocalBackup`,
    `lastCloudBackup`. Each exists in two spellings, which suggests a rename with a migration.
  - Sync and data: `shouldSyncSettings` (whether settings travel with sync), `customExchangeRatesAPI`,
    `cachedCurrencyExchangeRetrievedDate`.
  - Intelligence provider toggles: `intelligenceGemini`, `intelligenceAppleIntelligence`,
    `intelligenceAndroidAICore`, `appleIntelligenceConfigured`, `autoRecommendCategoryOnlyForNewTransactions`.
  - Mailbox: `outboxFeature`, `addInboxToHomePage`.
  - Layout: `leftHandedFAB`, `leftHandedNavbar`, `leftHandedTabBar`, `tabBarLabels`, `alwaysShowMoreOptions`,
    `walletsListPageStackedBarGraph`, `walletsListPageCurrencyBreakdown`, `heatmapIncomeAndExpenseOnly`,
    `allSpendingAverageHistoryStats`, `customPeriodNextDaysOverdueUpcoming`.
  - Widgets: `widgetAccentColor`, `widgetAppColor`.
  - Bookkeeping: `firstLoginDate`, `appOpenedDateTime`, `lastChangelogVersion`, and several tips plus
    `*Debug` flags.

Groups of new keys (v48 backup):

| Feature | Keys |
|---|---|
| Add-transaction flow | `addTransactionOrder`, `addTransactionAfterPrompts`, `askForTransaction{Amount,Title,Category,Account,Date,Time,Budget,Goal,Loan,NoteSeparate}`, `askForDateTimeWith{Title,NoteSeparate}`, `askForOptionalParams`, `autoDecimals`, `transactionTypingTitleDelay` |
| Intelligence (Gemini) | `intelligenceFeature`, **`apiKey`**, `nextGenModelId`, `nextGenChosenDefaultModelId`, `nextGenEditBeforeAdding`, `extraRules`, `autoRecommendCategory`, `share{Account,Category,Budget,Goal,Loan}Names` |
| Mailbox | `mailboxFeature`, `mailboxDriveLink` |
| Notification parsing | `notificationScanningEditBeforeAdding` (plus `notificationScanning*` from 5.x) |
| Pinned transactions | `pinnedTransactionPks`, `pinnedTransactionsDisplayType`, `pinnedTransactionsEditBeforeAdding`, `pinnedTransactionsShowFrequent`, `showPinnedTransactions*` |
| Security | `authType` (0 disabled, then: on launch, after 1 min, after 5 min), `initialBiometricDelay` |
| Look & feel | `categoryIconPack`, `categoryBackgroundShape`, `fontScale`, `scrollBehavior`, `linearProgressBarStyle`, `amountTotalsStyle`, `transactionEntry{LayoutType,Compact,ShowTime,ShowTagIcon,ShowObjectivePercentage}`, `iOSModern*`, `androidFloatingTabBar`, `bouncyButtons`, `animatedBudgetBackground` |
| Navigation customisation | `morePage*` (order and visibility of each More-page shortcut), `sidebar*`, `homePageEditState` |
| Date/time | `dateFormat`, `dateOrder`, `datePickerType`, `timePickerType` |
| Graph periods | `*LineGraph`, `*StackedBarGraph` variants of the `cycle*` / `customPeriod*` / `selectedPeriodCycleType*` family |
| Onboarding tips | `*Tip`, `hasOnboarded*` |
| Widgets | `widgetBudgetPk` |

**Secrets.** `apiKey` holds the user's Gemini key in plain text in these files, so a Cashew backup
carries it into every copy of the file. Cashcaval moves `apiKey` out of imported settings into secure
storage (§1) and writes no secrets into the settings JSON (`moveSecretsOutOfSettings` in
`struct/secureSecrets.dart`).

**Table-backed keys.** In Cashcaval, `customCurrencies`, `customCurrencyAmounts` and
`pinnedTransactionPks` live in the tables of schema 1000 (§2.5). The settings keep a copy for code
that reads them synchronously, but the copy never goes into the `app_settings` row. Import copies
the keys of a Cashew file into the tables, and Export to Cashew writes them back
(`struct/settingsTables.dart`).

---

## 4. Backup files

- **Format:** a byte copy of the SQLite database (`db.sqlite`), with the settings JSON in
  `app_settings`. Manual exports use the extension `.sql`; Drive copies use `.sqlite`. Both are the
  same binary format. [src][bak]
- **Cashew 5.x creation:** reads the live `db.sqlite` file into memory and uploads or shares it. [src]
- **Cashew 6.x exports** are consistent, compacted snapshots with no free pages (§2.1), not byte
  copies of the live file. [bak]
- **Cashew cloud backup naming:** `db-v<schemaVersion>-<deviceName>.sqlite` in appDataFolder root,
  where `deviceName = clientID.split("-")[0]`. A time-based rotation keeps `backupLimit` files and
  never deletes sync files. Auto backups run every `autoBackupsFrequency` days when `autoBackups` is
  on. [src]
- **Restore:** overwrite `db.sqlite`, set `databaseJustImported`, clear `dateOfLastSyncedWithClient`,
  then restart. Cashcaval sets `databaseJustImported` and closes the database first, and restarts by itself
  ([features/backup-and-sync.md §4.8](features/backup-and-sync.md#48-the-restart-after-a-restore)). On next launch drift migrates the file up to the app's schema version. [src]
- **Compatibility rule:** drift migrates **up** but cannot open a file whose `user_version` is
  **higher** than its own `schemaVersion`.
- **Cashcaval's backups** are compacted snapshots, with the local indexes dropped, of its whole
  database at its own schema version, with `application_id` "CCVL". They round-trip every Cashcaval
  table.
  Cashew cannot open them, because their version is above 49.
- **Export to Cashew** turns a snapshot into a file Cashew 6.x can import (`prepareCashewExport` in
  `struct/cashewExport.dart`). Each Cashcaval feature first folds what it can into Cashew's tables
  (linked transactions and fixed rates become note lines, composites become their items, table-backed
  settings go back into the settings row, and `transactionEntryLayoutType` 2, a list layout of
  Cashcaval's own, becomes 0). A note that ends in a link gets a space after it, because Cashew lists a
  link only when whitespace follows it. The link of a file that is in Google Drive becomes the link there. People and turned-off words have no place in Cashew's
  format and are left out; the notes keep their `#` and `@` text. A repeat loses its repeat day, so Cashew
  counts on from the day of the next date. Then the export drops the tables Cashew lacks, rebuilds
  the Cashew tables that gained columns from their v49 definitions (`database/cashewSchemaV49.dart`),
  removes delete logs of Cashcaval's own types, and sets `user_version = 49` and `application_id = 0`.
  The export popup lists what Cashew's format cannot hold.

---

## 5. Sync

Sync merges rows by `date_time_modified` and applies `delete_logs` tombstones (`processSyncLogs` in
5.4.3). Cashew 5.4.3 and Cashcaval differ in what is stored remotely.

### 5.1 Cashew 5.x: per-device snapshots [src]

1. Each device has a `clientID` = first 17 chars of the device model with `-` replaced by `_`, then `-`,
   then the epoch ms at first launch. It is stored in SharedPreferences.
2. On sync, a device deletes its own `sync-<clientID>.sqlite` from appDataFolder and uploads a fresh full
   copy of its DB under that name.
3. It lists all `sync-*.sqlite` files. For every other device's file whose Drive `modifiedTime` is
   newer than the last time it merged that device (`dateOfLastSyncedWithClient[deviceId]`), it downloads
   the file to `syncdb.sqlite` and collects:
   - every row in wallets, categories, budgets, category limits, transactions, associated titles,
     scanner templates and objectives with `date_time_modified > lastSynced`, and
   - every `delete_logs` row newer than `lastSynced`.
4. `processSyncLogs` applies them in timestamp order. Upserts win when they are newer than the local
   row. Deletes remove the row with that pk.
5. Triggers: app start, pull-to-refresh, and on web optionally every change (5 s debounce).
   `app_settings` is not merged.

### 5.2 Web ↔ app sync

**By design, the web app and the mobile apps sync with each other.**

- The Drive appDataFolder belongs to the Google Cloud **project**, not to one OAuth client. In Cashew,
  the web client ID in `web/index.html`, the Android client in `google-services.json` and the iOS
  client in `firebase_options.dart` all carry the same project number. All three platforms therefore
  see the same backups and sync files. [src]
- The sync code is shared Dart, with web-specific branches [src]:
  - The browser has no file system, so a downloaded sync DB is opened in memory (`InMemoryWebStorage`
    with `initialDataWeb`).
  - The local DB lives in IndexedDB and is read out as bytes for uploads.
  - `syncEveryChange` defaults to `true` on web only. Every change triggers an upload after a 5 s
    debounce, because a browser tab can close at any moment.
  - Silent Google sign-in on web no longer grants Drive access, so the web build always uses the
    interactive sign-in.
  - In 5.x the web device id is built from the browser's user agent, so each browser counts as its own
    "device" with its own `sync-<clientID>.sqlite`.

The Cashcaval web build syncs with the Cashcaval apps on the same terms, because its web OAuth
client and the Android clients belong to the same Cloud project. It cannot sync with Cashew's web
app (§1). Cashcaval's web storage differs from Cashew's:

- The database runs on the page with sqlite3 WASM (drift `WasmDatabase`) over the sqlite3 package's
  `IndexedDbFileSystem`. It lives in the IndexedDB database `cashcaval`, stores `files` and `blocks`, as
  file `/db.sqlite` in 4 KiB blocks keyed `[fileId, offset]`.
- The file is still a plain SQLite database. Uploads and backups read it out whole, and a restore
  writes it whole.
- A Web Lock named `cashcaval-database` keeps the database to one tab. A second tab waits with a notice
  until the first one closes, or takes the database over with "Use here": it asks the first tab over
  the BroadcastChannel `cashcaval-tabs` to close its database, then steals the lock. The first tab reloads
  and waits in turn.
- Downloaded sync databases open in an in-memory file system and are never persisted.
- Web sign-in requests the scopes through Google's authorization popup (Google Identity Services
  token model, called directly). Google gives the browser a token for about an hour and no refresh
  token. Cashcaval keeps the token in local storage under `cashcaval.googleAuth` until it expires, so a reload
  within the hour signs in silently, and keeps the email as `login_hint` so that the next popup skips
  the account chooser. Sign-out clears it. Where Cashcaval's server is reachable, it renews the token
  for longer ([google-cloud-setup.md §6](google-cloud-setup.md#cashcavals-server)).

### 5.3 Cashcaval's sync

Each Cashcaval device writes sync files of its own into the Drive appDataFolder, or into the `Sync` folder of a WebDAV
server, and reads those of the other devices. No file has two writers, so there is no lock. The design and its reasons are in
[features/storage.md §5](features/storage.md#5-sync). The code is in `budget/lib/struct/sync/`
(`deviceSync.dart` for the protocol, `driveSyncStorage.dart` for Drive, `folderSyncStorage.dart` for other storages),
`struct/sharedSync.dart` (merge) and
`struct/syncClient.dart` (app wiring).

**Remote layout** in Google Drive. A WebDAV server has the files of the first row, in `Sync/`.

| File | Purpose |
|---|---|
| `devices/<device>.<number>.<hash>.sqlite.gz` | A full copy of the database of one device, in gzip |
| `sync/syncdb.sqlite` | A marker of 100 bytes that keeps versions up to 7.2.0 from syncing: a SQLite header with the schema version 2147483647. Before the change-over, the shared database of those versions |

- `<device>` is a random key of the installation, `<number>` counts up, and `<hash>` is the start of the SHA-256
  of the file: 16 hexadecimal digits.
- The gzip header names the device (`FNAME`, as "Pixel 10a.sqlite"), its kind (`FCOMMENT`: `phone`, `web` or
  `computer`) and the time of the file (`MTIME`). A device reads them also from a file whose database is too new
  for it.
- The database in the file has `unsent` at 0 and no `written_at` or `replaced_at`.

**Protocol.**

- **A sync** lists the appDataFolder once, merges the newest file of each device that it hasn't merged yet, runs
  the repairs, and writes a file of its own when it has something to send. It keeps its last two files.
- **Something to send** is a row or a deletion marked `unsent` in `row_versions`. A device also writes a file when
  its newest one isn't in the folder, when the files of a device it had merged went away, and before it deletes the
  files of a device that the user removes.
- **Merge.** Every synced table is compared row by row through a registry (`syncedTables` in
  `syncRegistry.dart`: table, primary key, log types, parent tables). Each row and each deletion has a version
  in `row_versions`, and the newer one wins on every device, also between changes of the same second
  ([features/storage.md §5.2](features/storage.md#52-which-version-wins)). A row or a delete log without a version
  counts with its `date_time_modified`. When only the older version of a row holds a choice that a later schema version
  added, the merged row keeps it and becomes a version of its own (`SyncChoice` in `syncRegistry.dart`).
  This is how a repeat day, or the category chosen for a composite, survives a change made on a device
  without the column. A row that goes with its parent, such as the rows of an unlinked external account, has one delete
  log for the parent and a tombstone of its own in `row_versions`. Delete logs are copied into the local database, for the activity page and Export to Cashew. The
  merge tells drift which tables it changed, so open pages show the merged rows.
- **What a device knows** about the files, such as its key and what it has merged, is in SharedPreferences under
  `syncState`, outside the settings and the database. A restored or imported database gives the device a new key, so
  that it merges everything again, its own last file included.
- **What syncs.** Cashew's tables, tags and tag links, people and person links, and the turned-off words of notes (a
  transaction's links and turned-off words travel with the transaction row), and every Cashcaval table except the exchange-rate cache: custom currencies, custom
  rates, pinned transactions, scanner templates, composites and the external-account and rename-rule
  tables. A file from before schema 1005 has no people or turned-off words: the merge keeps the local ones. After each
  merge, `tidyLabels` brings the notes that it took and their tags and people together
  ([features/tags-and-people.md §7](features/tags-and-people.md#7-sync-backups-exports)).
- **Settings.** A file carries the settings row without secrets (§3). A device restores the settings of the newest
  file on its first sync after signing in (`shouldSyncSettings`), and keeps its own values
  for device settings such as theme, locale, sign-in state and sync switches. The Gemini models picked on
  this device stay too, as on a restored backup, because they go with this device's key; a device
  without a pick takes the other one's (`keepGeminiModel`).
- **Sync every change.** With this switch on, a change starts a sync after 5 seconds without further changes.
- **Versions up to 7.2.0** share the database `syncdb.sqlite` and guard it with a lock
  (`current::<sessionId>::<yyyyMMdd_HHmmss>.txt`). The first device that updates merges that database under the lock
  and leaves the marker in its place (`sharedDatabaseFolder.dart`). Cashew 5.x style `sync-<clientID>.sqlite` files
  are not read or written.

Backup listings exclude the sync files. See also
[features/backup-and-sync.md](features/backup-and-sync.md).

---

## 6. CSV

Export columns in 5.4.3 [src] (`widgets/exportCSV.dart`): `account, amount, currency, title, note, date,
income, type, category name, subcategory name, color, icon, emoji, budget, objective`.
