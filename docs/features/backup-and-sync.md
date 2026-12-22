# Backup and sync

Implementation plan for what Cashcaval keeps in its backups and what it syncs through Google Drive. Status:
design, not started. It is part of build step 1 (K0, [README.md](README.md#build-order)) and needs no
mockups: the screens it touches gain a status line, a banner and a different description of the
backup schedule.

- Storage background: [../storage-format.md](../storage-format.md). §4 covers backup files and §5.3
  Cashcaval's sync.
- The other plans state what their own tables do: exchange rates (§Sync), composites (registry entry),
  links (columns on the transaction row), external accounts (§6.2 and §6.6, the latter for data kept
  on the device only), rename rules (§Sync).

---

## 1. What Cashcaval keeps where

The state of Cashcaval before this plan:

| Data | On the device | In backups (Drive and local) | Synced | Notes |
|---|---|---|---|---|
| Wallets, categories, budgets, category limits, transactions, associated titles, objectives, tags | Database | Yes | Yes, through `syncedTables` | A transaction's tag links travel with it |
| `scanner_templates` (notification parsing) | Database | Yes | **No** | The v47+ delete-log numbering has no scanner template type (§4.2) |
| `delete_logs` | Database | Yes | Merged from both sides | |
| Settings JSON | SharedPreferences, copied into `app_settings` before each backup or upload | Yes, without secrets | **Only on a device's first sync after sign-in** | Device keys keep their local values (`deviceSettingsKeys`) |
| Secrets: the Gemini key now, statement passwords and Enable Banking keys later | `apiKey` in settings until EA0 moves it to secure storage | No | No | By design. External plan §6.6 shows "Set up on this device" after a restore |
| Attachments, receipt photos, statement files | The user's Drive (`Cashcaval` folder) | Links only | Links travel with their rows | |
| Home-screen widget data, `clientID`, other SharedPreferences | Device | No | No | Device state |
| Local backups | App-private folder: daily, the newest 7 kept | — | — | Not on the web |
| Cloud backups | Drive app-data folder (hidden): every 3 days on app start, the newest 20 kept | — | — | |

The feature plans already sync every new table and keep it in backups, except what external plan
§6.6 lists as device-only.

## 2. Gaps

1. **Settings that hold user data sync only once.** A device takes the shared settings on its first
   sync after sign-in, then never again. A change on one phone never reaches the others. The keys
   that carry data:
   - `customCurrencies` (currencies the user added) and `customCurrencyAmounts` (custom rates).
     The exchange rates plan adds `customCurrencyAmountsHistory`. With these out of step, two devices
     convert the same transactions to different totals.
   - `pinnedTransactionPks` (the shortcuts on the home page and the Pinned Transactions page).

   Layout keys (home and More page order, the primary account, the widget's budget) also sync only on
   the first sync. They stay that way: after the first sync they are each device's own preference.
2. **Scanner templates don't sync**, so notification parsing set up on one phone is missing on the
   others.
3. **Cloud backups are hidden.** Only Cashcaval's Cloud project can read the app-data folder. The user
   cannot download a backup from drive.google.com, and every backup disappears if the user deletes
   Cashcaval's hidden app data in Drive's settings or the project goes away.
4. **History is short.** 20 backups three days apart cover about two months. Sync deletes rows on
   every device at once, so a backup is the only way back from a mistake found later.
5. **No snapshot before risky steps.** Only CSV import takes a local backup first. A schema upgrade
   (the build order adds five), a restore and a bulk delete take none.
6. **Backups can stop without notice.** The automatic backup runs on app start, only when signed in.
   While the OAuth app is in Testing, the Drive grant expires seven days after consent
   ([../google-cloud-setup.md](../google-cloud-setup.md#testing-and-production)), and from then on
   every automatic backup fails. Nothing tells the user.

## 3. Decisions

1. The settings that hold data move into synced tables: custom currencies, custom rates (dated) and
   pinned transactions. Every other setting keeps the first-sync behaviour.
2. Cloud backups go to a visible folder, My Drive › Cashcaval › Backups.
3. Automatic cloud backups are kept in tiers: daily for 7 days, weekly for 8 weeks and monthly for 12
   months.
4. Backups keep links to attachments and statement files. The files stay in Drive.
5. Secrets stay out of backups and sync, as the external accounts plan decided.

## 4. Design

### 4.1 Synced tables for data settings

Three tables, each with a primary key, `date_time_modified` and an entry in `syncedTables`:

```dart
// A currency the user added on the Exchange Rates page.
@DataClassName('CustomCurrency')
class CustomCurrencies extends Table {
  TextColumn get currencyCode => text()();
  DateTimeColumn get dateCreated => dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified =>
      dateTime().clientDefault(() => DateTime.now()).nullable()();
  @override
  Set<Column> get primaryKey => {currencyCode};
}

// A custom rate for a currency from `day` on. A null rate removes the custom rate from that day.
@DataClassName('CustomRate')
class CustomRates extends Table {
  TextColumn get customRatePk => text()(); // "<currency>:<day>"
  TextColumn get currencyCode => text()();
  TextColumn get day => text().withLength(min: 10, max: 10)(); // YYYY-MM-DD
  RealColumn get unitsPerUsd => real().nullable()();
  DateTimeColumn get dateTimeModified =>
      dateTime().clientDefault(() => DateTime.now()).nullable()();
  @override
  Set<Column> get primaryKey => {customRatePk};
}

// A pinned transaction and its place in the pinned list.
@DataClassName('PinnedTransaction')
class PinnedTransactions extends Table {
  TextColumn get transactionPk => text().references(Transactions, #transactionPk)();
  IntColumn get order => integer()();
  DateTimeColumn get dateTimeModified =>
      dateTime().clientDefault(() => DateTime.now()).nullable()();
  @override
  Set<Column> get primaryKey => {transactionPk};
}
```

- **Custom rates.** A currency's current custom rate comes from its row with the latest day. Until
  the exchange rates plan lands, conversions use that value alone, as they do now. That plan's
  `customRateChanges` then reads the whole table in place of `customCurrencyAmountsHistory`. The
  primary key comes from the currency and the day. Two devices that set a rate for the same currency
  on the same day write the same row, and the newer one wins.
- **Pinned transactions.** One row per pin. Unpinning writes a delete log. Deleting the transaction
  deletes its pin through K0's parent tombstones.
- **Moving the keys.** After the upgrade to K0's schema, a one-time step copies `customCurrencies`,
  `customCurrencyAmounts` and `pinnedTransactionPks` from the live settings into the tables. Rates
  are dated on the day of the upgrade. From then on the app reads only the tables. The same step runs
  after a Cashew backup or an older Cashcaval backup is restored, from the settings it brought. When
  several devices each make the move, sync merges their rows: currencies and pins by key, rates by
  their derived key.
- **Export to Cashew** writes the three keys back into the settings JSON from the tables (each
  currency's current rate), so Cashew shows the same currencies, rates and pins.
- **Log types.** `CustomCurrency` (9), `CustomRate` (10) and `PinnedTransaction` (11), after Cashew's
  last value, `Tag` (8).

### 4.2 Scanner templates

- `scanner_templates` joins `syncedTables` with a new log type, `ScannerTemplate` (12). Cashew 5.x had
  a scanner template type, but the v47 migration deletes those logs, as the v47+ numbering has no
  such type.
- Export to Cashew keeps the table and drops every delete log of Cashcaval's own types (above 8).

### 4.3 Cloud backups in a visible folder

- **Folder.** My Drive › Cashcaval › Backups. `Cashcaval` is the folder that attachments already use. Cashcaval
  creates both through `drive.file`, so it sees them and the files it wrote, and nothing else in My
  Drive. It looks the folders up by name. If the user deleted or trashed the folder, the next backup
  creates a new one; a moved folder is still found.
- **Scope.** Backups need `drive.file`, which sign-in otherwise asks for only when attachments are
  first used. A backup the user starts asks for it. An automatic backup cannot, so it stops, and the
  home page banner asks the user to sign in again.
- **Unticked scopes.** Google's consent screen lets the user untick a Drive scope. Without
  `drive.appdata`, Cashcaval refuses the sign-in and asks the user to sign in again and tick every box.
  Refusing `drive.file` later leaves the account signed in without it.
- **Name.** `cashcaval-<yyyy-MM-dd-HHmmss>-<device>-v<schema>.sqlite`, with `-manual` before the
  extension for a backup the user started. The contents are unchanged: a compacted SQLite snapshot
  with the settings, without secrets.
- **Restore.** The list shows the Backups folder, newest first. Below it, under "Older backups", are
  the backups in the app-data folder. Those can still be restored or deleted, but no new backup goes
  there.
- **Files Cashcaval didn't write.** `drive.file` hides a backup that another app or the user put into the
  folder. The user restores such a file through Import (the file picker), or picks it in the Google
  Picker through K0's Picker bridge, which grants Cashcaval access to it.

### 4.4 Tiered retention

- **Schedule.** One automatic cloud backup a day: on start, and on resume when the last successful
  cloud backup is a day old or more.
- **Rotation.** After each upload, `backupsToDelete(files, now)` keeps the newest automatic backup in
  each bucket:
  - each of the last 7 days;
  - each of the last 8 ISO weeks;
  - each of the last 12 months.

  It deletes the other automatic backups. The buckets span every device's backups, since sync gives
  them the same data. About 27 files cover a year.
- **Manual backups** are never deleted automatically.
- **Settings.** The Automatic backups switch stays. The frequency and limit fields give way to a line
  that describes the tiers. `autoBackupsFrequency` and `backupLimit` stay in the settings JSON for
  Cashew round trips, unread.
- **Local backups** stay daily, with the newest 7 kept (`autoBackupsFrequencyLocalBackup`,
  `backupLimitLocalBackup`).

### 4.5 Safety snapshots

Local snapshots go into the local backups folder, with their own limit of 5, so they never push out
the daily backups. Cashcaval takes one:

- before a schema upgrade. It copies the database file before drift opens it, when the file's
  `user_version` is below the app's schema version;
- before restoring a backup or importing a Cashew file (CSV import already takes one);
- before deleting 20 or more transactions at once from a selection;
- before a sync merge that would delete 20 or more local rows;
- before adding tags from notes, when the run changes 20 or more transactions
  ([tags-and-people.md](tags-and-people.md) §4.7).

Their names give the reason and the time (`pre-upgrade-49-1000-…`, `pre-restore-…`, `pre-delete-…`,
`pre-sync-…`, `pre-tags-…`). The local backups popup lists them with their reason. The web build has no local
backups, so it takes no snapshots.

### 4.6 Backup status

- The Backups section shows when the last cloud backup and the last local backup succeeded. A failed
  automatic backup records its error there.
- When automatic backups are on and the last successful cloud backup is more than 3 days old, the home
  page shows a banner: "Cloud backups stopped 4 days ago", with "Sign in" when the Drive grant has
  expired and "Back up now" otherwise.
- While the OAuth app is in Testing, the seven-day grant expiry is the usual cause. Publishing the app
  removes the expiry (google-cloud-setup §8).

The thresholds (20 rows, 3 days, 5 snapshots) are starting values.

## 5. Code plan (part of K0)

### B1 — Synced tables for data settings

- `CustomCurrencies`, `CustomRates`, `PinnedTransactions` in `database/tables.dart`, with their log
  types and `syncedTables` entries. The schema bump is K0's, with dumps and regenerated schema code.
- `struct/customCurrencies.dart` (new): reads and writes for the Exchange Rates page and the currency
  picker. `struct/pinnedTransactions.dart` moves from the settings key to the table.
- The one-time move from settings (§4.1), after the upgrade and after a restore.
- The Export to Cashew transform writes the three keys back.
- Tests:
  - `test/migration_test.dart`: 49 → K0's version keeps data; a fresh database equals the dump.
  - `test/custom_settings_tables_test.dart`: the move from live settings; a restored Cashew backup's
    settings moved the same way; the current rate is the row with the latest day.
  - `test/shared_sync_test.dart`: two devices pin, unpin and reorder; both set a rate for the same
    currency on the same day, and the newer one wins; a deleted transaction takes its pin along.
  - `test/cashew_export_test.dart`: the three keys come back into the settings JSON.

### B2 — Scanner templates in sync

- The `syncedTables` entry with log type 12; deleting a template writes its delete log. Export to
  Cashew drops delete logs of Cashcaval's types.
- Tests: `test/shared_sync_test.dart` merges template edits and deletions; `test/cashew_export_test.dart`
  keeps no delete log above type 8.

### B3 — Visible backup folder and tiers

- `widgets/accountAndBackup.dart`: `createBackup` writes to the Backups folder with the new names.
  `createBackupInBackground` runs daily, on start and on resume, and records success or failure.
  `deleteRecentBackups` gives way to `backupsToDelete`. `chooseBackup` lists both places.
- `struct/backupRetention.dart` (new): `backupsToDelete(files, now)`, a pure function.
- The Backups settings: the tier description in place of frequency and limit.
- Tests:
  - `test/backup_retention_test.dart`: generated dates over two years and several devices. It checks
    that the newest backup in each bucket is kept, that manual backups are never deleted, and that
    backups younger than a day are left alone.
  - A fake Drive client: the folder is created once and found again by ID or name; a missing folder
    is recreated.

### B4 — Safety snapshots

- `struct/localBackups.dart`: `createSafetySnapshot(reason)` with its own limit.
- `database/platform/native.dart`: the file copy before the database opens, when `user_version` is
  below the schema version.
- Calls before a restore, a Cashew import, a selection delete of 20 or more transactions, and a sync
  merge that deletes 20 or more local rows.
- Tests: a v49 file gets a pre-upgrade snapshot before it opens, and a current file gets none. Safety
  snapshots never remove daily backups. A sync merge with 20 deletions takes a snapshot first.

### B5 — Backup status

- The last-success and last-error lines in the Backups section. The home banner, from a pure function
  `backupWarning(lastSuccess, lastError, now, autoBackups)`.
- Tests: the banner shows only past the threshold with automatic backups on, and offers "Sign in" for
  an expired grant.
