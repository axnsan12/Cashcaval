# Backup and sync

What Cashcaval keeps in its backups, and what it syncs. Google Drive holds both, or the WebDAV server that the user
picked ([storage.md](storage.md) §6, §7). Status: built. The web build has
no local backups, and it can't yet open the attachments of a Cashew import (§4.7).

- Storage background: [../storage-format.md](../storage-format.md). §4 covers backup files and §5.3
  Cashcaval's sync. [storage.md](storage.md) §5 has the design of the sync.
- The other feature documents state what their own tables do: exchange rates ("Sync"), composites and
  links ("Sync"), external accounts (§6.5, and §6.6 for data kept on the device only), rename rules (§5),
  tags and people (§7).

---

## 1. What Cashcaval keeps where

| Data | On the device | In backups (cloud and local) | Synced | Notes |
|---|---|---|---|---|
| Cashew's data: wallets, categories, budgets, category limits, transactions, associated titles, objectives, tags | Database | Yes | Yes, through `syncedTables` | A transaction's tag links travel with it |
| Cashcaval's data: people, composites, external accounts, rename rules | Database | Yes | Yes, through `syncedTables` | Links to tags and people and the turned-off words of a note travel with the transaction |
| Custom currencies, custom rates, pinned transactions | Database (§4.1) | Yes | Yes, through `syncedTables` | |
| `scanner_templates` (Cashew's notification parsing) | Database | Yes | Yes (§4.2) | |
| `exchange_rates` (the cache of daily rates) | Database | Yes | Rows that a device lacks are copied to it | |
| `delete_logs` | Database | Yes | Merged from all devices | |
| Settings JSON | SharedPreferences, copied into `app_settings` before each backup or upload | Yes, without secrets | **Only on a device's first sync after sign-in** | Device keys keep their local values (`deviceSettingsKeys`) |
| Secrets: the Gemini key, saved statement passwords, the Enable Banking application and sessions, the password of a WebDAV server | Secure storage | No | No | By design. External plan §6.6 shows "Set up on this device" after a restore |
| Attachments, receipt photos, statement files | The user's storage, with copies on the device ([storage.md](storage.md) §8) | Links and `named_files`, which says where they are | Links and `named_files` | Files wait on the device until their upload |
| Home-screen widget data, `clientID`, the state of the sync, the address of a WebDAV server, other SharedPreferences | Device | No | No | Device state |
| Local backups | App-private folder: daily, the newest 7 kept, and up to 5 safety snapshots (§4.5) | — | — | Not on the web |
| Cloud backups | The `Backups` folder of the storage, in Google Drive My Drive › Cashcaval › Backups: daily, kept in tiers (§4.4) | — | — | |

## 2. The problems it solves

In Cashew's way of keeping backups and syncing:

1. **Settings that hold user data sync only once.** A device takes the shared settings on its first
   sync after sign-in, then never again, so a custom currency, a custom rate or a pinned transaction
   changed on one phone never reaches the others. With rates out of step, two devices convert the same
   transactions to different totals. Layout keys (home and More page order, the primary account, the
   widget's budget) stay that way on purpose: after the first sync they are each device's own preference.
2. **Scanner templates don't sync**, so notification parsing set up on one phone is missing on the
   others.
3. **Cloud backups are hidden** in Drive's app-data folder, which only the app's own Cloud project can
   read. The user cannot download a backup from drive.google.com, and every backup disappears if the user
   deletes the app's hidden data in Drive's settings or the project goes away.
4. **History is short.** 20 backups three days apart cover about two months. Sync deletes rows on
   every device at once, so a backup is the only way back from a mistake found later.
5. **There is no snapshot before risky steps**, such as a schema upgrade, a restore or a bulk delete.
6. **Backups can stop without notice.** The automatic backup runs only when signed in, and nothing tells
   the user when it fails.

## 3. Decisions

1. The settings that hold data move into synced tables: custom currencies, custom rates (dated) and
   pinned transactions. Every other setting keeps the first-sync behaviour.
2. Cloud backups go to a visible folder, My Drive › Cashcaval › Backups.
3. Automatic cloud backups are kept in tiers: daily for 7 days, weekly for 8 weeks and monthly for 12
   months.
4. Backups keep links to attachments and statement files. The files stay in the storage.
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

- **Custom rates.** A currency's current custom rate comes from its row with the latest day. Conversions of
  past days read the whole table ([historical-exchange-rates.md](historical-exchange-rates.md)). The
  primary key comes from the currency and the day. Two devices that set a rate for the same currency
  on the same day write the same row, and the newer one wins.
- **Pinned transactions.** One row per pin. Unpinning writes a delete log. Deleting the transaction
  deletes its pin through the parent tombstones of the sync registry (external plan §6.5).
- **Moving the keys.** After the upgrade to schema 1000, a one-time step copies `customCurrencies`,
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

- `scanner_templates` is in `syncedTables` with a log type of its own, `ScannerTemplate` (12). Cashew 5.x had
  a scanner template type, but the v47 migration deletes those logs, as the v47+ numbering has no
  such type.
- Export to Cashew keeps the table and drops every delete log of Cashcaval's own types (above 8).

### 4.3 Cloud backups in a visible folder

- **Folder.** My Drive › Cashcaval › Backups. `Cashcaval` is the folder that attachments already use. Cashcaval
  creates both through `drive.file`, so it sees them and the files it wrote, and nothing else in My
  Drive. It looks the folders up by name. If the user deleted or trashed the folder, the next backup
  creates a new one; a moved folder is still found.
- **Scope.** Backups need `drive.file`, which sign-in otherwise asks for only when files are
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
- **On a WebDAV server** the folder is `Backups` in the folder that the user picked, and holds no older backups. The list
  also shows a `.sqlite` file that the user put there. It counts a backup's age by the time in its name.
- **Changing the storage** offers to copy the backups to the new one, along with the files ([storage.md](storage.md) §8).
- **Files Cashcaval didn't write.** In Google Drive, `drive.file` hides a backup that another app or the user put into the
  folder. The user restores such a file through Import (the file picker), or picks it in the Google
  Picker (§4.7), which grants Cashcaval access to it.

### 4.4 Tiered retention

- **Schedule.** One automatic cloud backup a day: on start, and on resume when the last successful
  cloud backup is a day old or more. On Android also while the app is closed, with the sync of a background job that sends
  changes ([storage.md](storage.md) §5.7).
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
the daily backups. Except for the one before a schema upgrade, they hold the current settings too.
Cashcaval takes one:

- before a schema upgrade. It copies the database file before drift opens it, when the file's
  `user_version` is below the app's schema version;
- before restoring a backup or importing a Cashew file (CSV import already takes one);
- before deleting 20 or more transactions at once from a selection;
- before a sync merge that would delete 20 or more local rows;
- before renaming or deleting a tag or a person, or editing the tags of a selection, when 20 or more transactions change
  ([tags-and-people.md](tags-and-people.md) §4.7).

Their names give the reason and the time (`pre-upgrade-49-1000-…`, `pre-restore-…`, `pre-delete-…`,
`pre-sync-…`, `pre-tags-…`). The local backups popup lists them with their reason. The web build has no local
backups, so it takes no snapshots.

### 4.6 Backup status

- The Backups section shows when the last cloud backup and the last local backup succeeded. A failed
  automatic backup records its error there.
- When automatic backups are on and the last successful cloud backup is more than 3 days old, the home
  page shows a banner: "Cloud backups stopped 4 days ago", with "Sign in" when the Drive grant has
  expired or a WebDAV server refused the password, and "Back up now" otherwise.
- When Google needs the user, the home page asks for a sign-in right away
  ([../google-cloud-setup.md](../google-cloud-setup.md#testing-and-production)).

The thresholds (20 rows, 3 days, 5 snapshots) are starting values.

### 4.7 Attachments imported from Cashew

Cashew uploads each attachment with `drive.file` into a My Drive folder named "Cashew" and appends its
`webViewLink` to the note. Cashcaval's Cloud project did not create those files, so Drive answers 404 for
them: the link still opens in a browser, but the photo button next to it fails. A file the user picks in
the Google Picker joins the files `drive.file` covers, so Cashcaval needs no broader Drive scope.

- **Finding them.** `driveFileIdsInNotes` lists the file IDs of the Drive links in all notes, each once.
  `unreadableDriveFiles` checks each with `files.get`; a 404 means not granted.
- **Android.** `DrivePicker.kt`, on the method channel `me.cvjd.cashcaval/drive_picker`, asks for
  `drive.file` with the Picker's own parameters, filtered to the unreadable IDs in batches of 50.
  `google_sign_in` does not pass these parameters. The result lists the files granted.
- **Web: not built.** It needs the JavaScript Picker, a browser API key and the project number. The web
  build hides the action.
- **Entry points.** "Cashew attachments" under Import & Export; the photo and scan buttons of a link that
  returns 404, which open the picker for that one file; and an offer at the first startup after a Cashew
  import.
- **The offer.** Importing a data file sets the device setting `cashewAttachmentsOfferPending` to whether
  the file is Cashew's (schema version below 1000). Restores keep the device's value. The first startup
  after the restart clears it, and on Android shows a popup when notes link Drive files. That startup
  leaves the changelog, the rating popup, the Cashew support dialog and the backup reminder for the next
  one.
- The files stay where they are, and notes keep their links, until the user copies them to another storage
  ([storage.md](storage.md) §8). Cashcaval's own files go to its "Cashcaval" folder.

Not known: whether picking the "Cashew" folder grants the files in it, how many IDs one picker accepts,
and whether a grant made through the web client also covers the Android client.

### 4.8 The restart after a restore

Importing a data file, restoring a cloud or local backup and resetting a damaged database all change the
data under the running app. The app then restarts by itself.

- **Why a real restart.** `main()` sets up the database, the settings, the streams on them and the
  background work (sync, matching, exchange rates, bank fetches, notifications) once per process, in
  globals. Rebuilding the widgets, as `RestartApp` does for the icon style, leaves all of it on the
  replaced file: SQLite would write pages it had cached from the old database into the new one, and
  the old settings would go on. Setting everything up a second time would need every global,
  subscription and timer to be found and reset, and would break with each new one.
- **Closing first.** `closeAppData` (`struct/appRestart.dart`) stops the background work and closes the
  database before its file changes, so every later write fails. Queued notifications and automation
  links stay in their queues for the next start.
- **Replacing the file.** On Android the new file is written next to the old one, and takes its place in
  one step once the database is closed. When it can't be written, such as on a full device, the import
  shows the error and the app goes on with its data. The journals of the old file are deleted before
  that step and again after it, because SQLite would replay one that a background job left behind into
  the new file, and mix old rows into it.
- **On the web** the file goes to IndexedDB in steps that run after the write call returns. A reload cuts
  off the steps still waiting, and the steps after a failed one still run. So the restart waits for all
  of them, and the rest of a longer old file is cut off only once the new content is stored
  (`database/platform/storedFile.dart`). When the browser refuses the content, the old file stays whole.
- **An app that ends in the middle.** `databaseJustImported` makes the next start load the settings of
  the database file. It is set before the new file takes its place, after the current settings went into
  the old one. A start then finds either the new file with its own settings, or the old file with the
  current ones.
- **Android** starts `RestartActivity` in a process of its own, which ends the app's process and opens the
  app again, with the app's icon on the splash screen. From Android 12 on, that screen has the app's theme, which
  the app tells Android at each start (`setStartScreenTheme`). It waits until Cashcaval is in front, because
  Android opens no activity for an app in the background.
- **The web** reloads the page at the app's base address, so an app link in the address bar doesn't run
  again on the new data.
- **Fallback.** When the app still runs after 10 seconds, or the platform can't restart it (iOS), a popup
  asks the user to restart it. The popup can't be dismissed.
- **After the restart** a snackbar says that the backup was restored. When a safety snapshot holds the
  data from before (§4.5), it says so, and a tap opens Data Recovery. When the file could not be put
  in place after the database had closed, a popup shows the error, and the data is as it was. The rest of
  the start waits until the user closes it. The notice waits in SharedPreferences, outside the settings,
  which the restore replaces.
- **Sync** waits for the user after a restore, because it merges the backup into the data in the storage. The
  restored data may lack changes that this device had sent, so it starts over as a new device and merges its own last
  file too ([storage.md](storage.md) §5.3).
  Before the first sync, also the one that follows a sign-in, Cashcaval asks whether to sync now, turn
  sync off or open the sync settings (`confirmSyncAfterRestore`). At a start the question waits until
  the other dialogs are closed. A flag in SharedPreferences, `askBeforeSyncAfterRestore`, keeps it until
  the user answers, also over several starts, and a change syncs nothing until then.
- **Resetting a damaged database** also deletes the settings and the files on the device, those that wait for their upload
  included. It keeps the settings from being written again until the restart. When the app ends
  between the database and the settings, the next start deletes the rest (`finishDeletingAppData`), so it
  isn't empty but still signed in, with a sync that brings the data back.
- **Deleting all data** has no button in the app. Android's settings can clear the app's storage, and a browser the
  site's data.

## 5. Code and tests

Code paths are relative to `budget/lib/` and tests to `budget/`.

| Part | Code | Tests |
|---|---|---|
| Sync registry and merge | `struct/syncRegistry.dart`, `struct/sharedSync.dart`, `database/rowVersions.dart` | `test/sync_registry_test.dart`, `test/shared_sync_test.dart`, `test/row_versions_test.dart` |
| Sync files and devices ([storage.md](storage.md) §5) | `struct/sync/`, `struct/syncClient.dart`, `widgets/syncSheet.dart` | `test/device_sync_test.dart`, `test/clock_correction_test.dart`, `test/shared_database_folder_test.dart`, `test/sync_file_test.dart`, `test/sync_sheet_test.dart` |
| Synced tables for data settings (§4.1) | `struct/settingsTables.dart`, `struct/pinnedTransactions.dart` | `test/settings_tables_test.dart`, `test/pinned_transactions_test.dart` |
| Cloud backups and tiers (§4.3, §4.4) | `struct/cloudBackups.dart`, `struct/backupRetention.dart`, `struct/storage/`, `widgets/accountAndBackup.dart` | `test/cloud_backups_test.dart`, `test/backup_retention_test.dart` |
| Local backups and safety snapshots (§4.5) | `struct/localBackups.dart`, `widgets/localBackupsSettings.dart`, `database/platform/native.dart` | `test/safety_snapshots_test.dart` |
| Backup status (§4.6) | `struct/backupRetention.dart` (`backupWarning`), `pages/homePage/homePageBackupBanner.dart` | `test/backup_retention_test.dart`, `test/google_sign_in_test.dart` |
| Cashew attachments (§4.7) | `struct/cashewAttachments.dart`, `widgets/cashewAttachmentsAccess.dart` | `test/cashew_attachments_test.dart`, `test/cashew_attachments_offer_test.dart` |
| The restart after a restore (§4.8) | `struct/appRestart.dart`, `struct/webReload.dart`, `database/platform/`, `widgets/restartNotice.dart`, `restartAppAfterDataChange` in `functions.dart`, `AppRestart.kt` | `test/app_restart_test.dart`, `test/stored_file_test.dart` |
| Backup files, restore, Export to Cashew | `struct/cashewExport.dart`, `widgets/exportToCashew.dart`, `database/cashewSchemaV49.dart` | `test/round_trip_test.dart`, `test/backup_compatibility_test.dart`, `test/settings_restore_test.dart`, `test/cashew_export_test.dart` |
