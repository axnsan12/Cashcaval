# Storage for sync, backups and files

Google Drive as one of several places that can hold a user's sync data, backups and files, next to WebDAV,
S3 and a local folder that another app copies between devices. Status: ST1 (row versions), ST2 (one sync file per
device), ST3 (WebDAV for sync and backups) and ST6 (attachments and statement files) are built, the rest is an agreed
design.

- Mockups: [mockups/storage.html](mockups/storage.html). Screens are cited as **ST-nn**.
- What the app does today: [backup-and-sync.md](backup-and-sync.md) and
  [../storage-format.md](../storage-format.md) §5.3 (sync), §4 (backup files).
- Parts that build on it: [external-accounts.md](external-accounts.md) §5.4 (statement files),
  [attachment-compression.md](attachment-compression.md) (what is uploaded).

Sample data is invented.

---

## 1. Goal

Sync, cloud backups and attachments need a Google account. A user without one, or who doesn't want Cashcaval's
data at Google, has only the local backups and the manual export.

The feature:

1. Lets the user choose where Cashcaval keeps its data: Google Drive, a WebDAV server such as Nextcloud, an
   S3 bucket, or a local folder on the phone that Syncthing or a similar app copies.
2. Makes sync work without a lock, because WebDAV, S3 and a copied folder have none that can be relied on.
3. Keeps everything that existing users have: their Drive data, their backups and the links in their notes.

## 2. User stories

1. A user with a Nextcloud account enters its address, user name and an app password. Their second phone does
   the same, and both show the same transactions.
2. A user picks the folder `Sync/Cashcaval`, which Syncthing copies between a phone and a tablet. Both devices
   change data while they are apart. After Syncthing has run, both hold all the changes.
3. A user with a bucket at any S3 provider uses it from the phone and from the web app.
4. A user on Google Drive updates the app. Nothing asks them anything, and sync goes on.
5. A user moves from Drive to WebDAV and takes the backups along. The Drive links in old notes still open.
6. A user attaches a receipt without a connection. The upload follows when the storage can be reached.
7. A user loses a phone and removes it from the list of devices.

## 3. The starting point

**The merge is almost a CRDT already.** Each synced row has a time of change, the newer version of a row
wins, and a deletion leaves a tombstone (`delete_logs`). A merge compares every row and needs no history. That
is a state-based CRDT, a map of last-writer-wins rows, apart from the two gaps in §5.2.

**The lock has one cause.** Up to version 7.2.0, all devices replace the same file, `syncdb.sqlite`. Two devices
that do so at once would lose the changes of one. When each device writes only its own files, nothing is left to lock.

A probe ran the merge and repairs of 7.2.0 between two devices that published and merged at the same moment,
without a lock:

| Case | Result |
|---|---|
| The date of a composite moved on one device, an item added on the other | Same data after 1 round |
| Notifications imported on one device, the statement on the other | Same data after 2 rounds |
| Two versions of a row from the same second | **Differs for good**: neither is newer |
| A deletion in the same second as the change of the row | **Differs for good**: one device keeps the row |

**Sizes**, from a test dataset of about 2,400 transactions:

| | Size |
|---|---|
| Sync file of 7.2.0, sent uncompressed both ways on each sync with a change | 1.54 MB |
| The same file with gzip | 0.54 MB |
| The same file with row versions (§5.1), with gzip | 0.67 MB |

A whole copy of the data is small enough to send after each change.

## 4. Decisions

1. **One file per device, holding all of its data. No lock, no shared file, no log of operations.** A log
   would send less per change, but needs compaction, gap handling and a second format next to the database.
   At 0.67 MB that isn't worth it.
2. **Rows merge whole, by last writer.** Columns of a row often belong together: an amount with its rate, a
   repeat with its end. A merge by column could combine two edits into a row that neither device had. The
   limit stays as today: when two devices change the same transaction while apart, the later change wins.
3. **No CRDT library.** §4.1 gives the reasons.
4. **A storage is a set of files that never change.** The interface has list, read, write and delete.
   It has no rename, lock or conditional write, and no code relies on a server's modification times.
5. **A file's hash is its identity, and a database row names it.** The row holds the provider and the path
   separately (§8), so the files keep readable names, and a move to another provider keeps the paths. Backups
   have no row: a restore on a new phone starts without a database.
6. **One storage at a time** holds sync, backups and new files.
7. **Google stays one of the choices.** Drive users keep their links and folders, and nothing moves
   unless the user asks for it.
8. **The files are not encrypted**, as in Drive today. A forgotten passphrase would lose the backups, so
   encryption needs a design of its own.
9. **The order is WebDAV, local folder, S3.**

### 4.1 Why not Yjs

- Yjs merges text and lists that several people edit at once. Cashcaval's data is rows, and SQL reads them. A
  Yjs document would be a second copy of the database in memory, to be kept in step with the first.
- For two concurrent changes of a map entry, Yjs picks the winner by client number, not by time. A user
  expects the later edit to stay.
- The Dart ports are young. In December 2026 `y_crdt` is at 0.2.0, runs a Rust library as WebAssembly and
  doesn't list the web as a platform. `dart_crdt` is at 0.4.0 and announces API changes before 1.0.
- `sqlite_crdt` has the right model, last-writer-wins rows with a logical clock, but is built on sqflite, and
  Cashcaval uses drift. The rule it would bring is the one in §5.2, and takes three triggers per table.

Actual Budget, a budgeting app that also syncs SQLite data, uses the same family: last-writer-wins with a
hybrid logical clock. It merges by cell and through a server of its own.

## 5. Sync

### 5.1 Row versions

A table holds the version of every synced row, and triggers write it (`database/rowVersions.dart`, schema
1010):

```dart
// The version of each synced row. A deleted row keeps its version, as its tombstone.
class RowVersions extends Table {
  TextColumn get syncedTable => text()();
  TextColumn get rowPk => text()();
  // Milliseconds since the epoch. Above the version that the change replaced.
  IntColumn get changedAt => integer()();
  // A random key of the run of the app that made the change. Empty for a row written with an explicit older time.
  TextColumn get origin => text()();
  BoolColumn get deleted => boolean()();
  // Whether this device made the change, and not a merge.
  BoolColumn get unsent => boolean()();
  @override
  Set<Column> get primaryKey => {syncedTable, rowPk};
}
```

- **Triggers** run after an insert and an update of each synced table, and after an insert into
  `delete_logs`. They are generated from `syncedTables`. More than 150 places in the code write
  `date_time_modified` by hand.
- **The version** is the row's `date_time_modified`, or the clock in milliseconds when that time is the
  current one. A write whose time isn't later than the version goes one millisecond above it. A change made
  after seeing another one therefore beats it, also when the other device's clock is ahead.
- **Every write to a row counts**, also one that took its time long before the write, as an import does. The
  content of a row never changes under the same version.
- **A cleanup that every device makes by itself** leaves the row's time alone, as `releaseLeftoverItems` does.
  It gets only that one millisecond, so a real change that the cleanup hasn't seen wins over it, however late
  the cleanup runs. It needs no exception and doesn't turn the triggers off.
- **A row written with a time before 1970**, as `DateTime(0)`, gets that time as its version, also over a
  newer one. The app writes defaults that way, and puts them back that way after the demo.
- **Rows with a fixed old time** keep it. A new device's default categories are older than any change, so
  they don't replace the ones that the user renamed. Such a write doesn't bring back a deleted row either.
- **Deletions** come from `delete_logs`. A row that goes without a log, with its parent, gets its tombstone from a
  trigger on the deletion. A duplicate title, which each device removes by itself, gets none.
- **Links to tags and people and turned-off words** travel with their transaction. The app saves the transaction with
  them.
- **Merging** turns the triggers off inside its transaction and stores the version that it received. A
  merged row is no change of this device.
- **The triggers are temporary.** They belong to the connection, so no backup, sync file or Export to Cashew
  holds one.
- **Existing rows** and those of a Cashew file get `date_time_modified` as their version and an empty
  origin, and delete logs become tombstones. Two devices that hold the same row give it the same version. A
  Cashcaval backup keeps its versions.
- **A row next to a delete log of the same second** came back after its deletion, so it goes above it. The
  app deletes a known title and adds it again at the top whenever a transaction is saved with it
  (`addAssociatedTitles`), so many titles have such a log.
- `delete_logs` is still written and merged, for the activity page and for Export to Cashew.

### 5.2 Which version wins

Versions are ordered by `changedAt`, then a deletion before a change, then `origin`. Versions that are equal
without an origin are ordered by the content of the row. Every device picks the same winner, in whatever
order the files arrive. The `date_time_modified` of a row and the time in a delete log count only where no version is
stored, because a wrong clock isn't corrected in them (§5.6).

| Device A | Device B | Winner |
|---|---|---|
| Changed 10:00:00.000 | Changed 10:00:00.250 | B |
| Changed 10:00:00.000 | Deleted 10:00:00.000 | B, the deletion |
| Clock one hour ahead, changed "11:00:00.000" | Synced, then changed at 10:05 | B, as 11:00:00.001 |
| Clock one hour ahead, changed "11:00:00.000" | Never synced, changed at 10:30 | A, although B's change is later. With the correction of §5.6, B |
| Both from before the update, same second, different text | | The same one on every device, by content |

A simulation of three devices ran the triggers in SQLite with random changes, deletions, late writes and
merges, and clocks up to a day apart. All 1,500 runs ended with the same data on every device.
`test/row_versions_test.dart` does the same with the app's own merge.

The merge applies everything in one transaction. A row that changed on this device while the merge was
reading keeps its change, and the sync merges the same file again to compare it. A change that the user makes waits until
the transaction ends, so the merge writes each row once and sends the rows to the database in batches of 500
(`rowsPerBatch`). Between two batches, the app can draw.

What stays as it is:

- The parent rule (`SyncParent`): a row added under a deleted account goes with it. The merge gives the row a tombstone
  with the version of the parent's deletion, and sends it on. This also holds when another change brought the account
  back: its older rows are gone on some devices, so they go on all of them. Without the tombstones, a device that knows
  only the newer version of the account would keep its rows.
- `SyncChoice`, for columns that an older version doesn't know.
- `repairComposites`, `repairTransferLinks`, `repairLinks`, `repairTransactionCurrencies` and `repairExternalAccounts`
  after each merge. Two devices can now repair the same data at the same time. They write the same content, and one more
  sync settles the versions.
- The safety snapshot before a merge that deletes 20 or more rows.

### 5.3 The files

```
Sync/<device>.<number>.<hash>.sqlite.gz
```

- **Content**: a snapshot of the database, with `row_versions` and the settings without secrets, in gzip. It stays
  a SQLite file, so a file from an older version goes through the migrations when it is read.
- **The gzip header** holds the name of the device, its kind and the time of the file, in the fields that gzip has
  for a file's name, comment and time. The sync sheet shows them, also for a file whose database is too new to open.
  An Android phone goes by the name in its settings, and a browser by its name and system.
- **`<device>`** is a random key of the installation. A restored or imported database gets a new one, because it may
  lack changes that the old files hold. So does a device that finds a file under its own key that it didn't write, as
  after Android copied the app's data to a second phone. The device then merges the files under its old key like those
  of another device, writes a file, and deletes the old ones.
- **`<number>`** counts up. **`<hash>`** is the start of the SHA-256 of the file. A reader skips a file
  whose content doesn't match, such as a half-written one, reads the one before it if it hasn't yet, and tries again
  at the next sync.
- **What a device knows** about the files is in SharedPreferences, outside the database and the settings: its key and
  last number, the names of its last files, what it has merged, and the devices for the sync sheet. It stores the name
  of a file before it writes it, so a sync that stops there doesn't make its own file look like another device's.
- **Only the owner** writes or deletes a device's files. It keeps the last two, so that a device which just
  listed the folder can still read the older one.
- **Other names are ignored**, such as Syncthing's temporary files, conflict copies and `.stfolder`.
  Conflict copies come from two devices that write the same file, which can't happen here.

### 5.4 One sync

1. List `Sync`, and correct the versions of this device's own changes when its clock is wrong (§5.6).
2. For each other device, read its highest number, unless this device has merged that file already. When none of its
   merged files is there any more, the highest number counts even if it is lower: the device may have started again from
   an older copy of its data.
3. Merge each file in one transaction, then run the repairs.
4. When there is something to send, write a new file, then delete the ones before the last two.

There is something to send when:

- a row is `unsent`. The mark goes once the storage has the file, and only from the versions that are in the file. A row
  that changes meanwhile waits for the next sync;
- this device's newest file isn't in the folder, or its upload broke off. Some servers keep a part of such a file under its
  name;
- the files of a device that it had merged went away. The data of that device may otherwise reach no new device;
- it has merged a file under a key that it had before.

A sync without changes costs one listing. A device doesn't publish what it only received, so two devices don't
answer each other's files forever. A sync that stops anywhere can start again: merging a file twice changes
nothing.

**A newer version.** A device skips the files of a device with a newer schema, says so in the sync sheet
(ST-08), and goes on with the others. Its own changes still reach everyone. It downloads such a file only once.

**A file that can't be read**, because its database is damaged or half of it is missing, never stops a sync. The device
goes on with the others and sends its own changes. The sync sheet names the device, and each sync tries the file again.

**A step that fails.** An error in the work on the data doesn't keep this device's changes back: in a merge, in a repair, in
the settings of a first sync, or with the shared database of older versions (§5.5). The sync goes on with the next step and
writes its file. This is safe, because no device writes another one's file. A merge is one transaction, so one that failed
leaves nothing behind. A repair writes in transactions that leave valid data by themselves. For the external accounts, that
is one per account and a few for its matching, and an account that fails doesn't keep the others from being repaired. So
every device can work with what a failed step leaves.

- The next sync runs the step again. A file whose merge failed doesn't count as merged, and the shared database gets no
  marker. The files under a former key of this device stay until the newest one is merged and a file under its new key
  holds their changes.
- While a new device hasn't taken over the settings of the others, its file has none. Another new device would take its
  defaults otherwise. It sends them once it has the others' settings.
- The app tells the user once, with "Sync Incomplete". It says so again only for another error, or when the same one
  comes back after a sync without it. The sync sheet shows it for as long as it lasts, and also the last error that ended a
  sync, unless the storage couldn't be reached.
- An error that says that this device's own database can't be read, or lacks a table, stops the sync before the upload. So
  does an error of the storage in the listing or in the upload. When only a download fails, this device still sends its
  changes.
- Old notes that couldn't be tidied stop the sync too, because the other devices would take the data for tidied and drop
  tags (`OldNotesUnreadException`).

**Removing a device.** The device that removes it first syncs and writes its own file, which holds everything it
merged from the other one, and then deletes the files that it had listed. A removed device that comes back publishes
again. A device with a newer schema can't be removed, because its last changes would be lost. One whose latest file
can't be read goes after a warning.

**The first sync of a device** reads the newest file of every device and takes the settings of the newest one, before it
writes a file of its own. When it stops before that, or can't take them, the next sync does it.

A popup covers the app meanwhile (ST-19, `pages/storage/firstSyncPopup.dart`), because the data of a whole device can take
seconds to write, and the user would look at a part of it:

- It opens with the first download and closes when the sync ends. A device that finds no other device's file doesn't
  show it. A sync that fails closes it and shows the reason.
- It names the step: downloading, saving on this device, uploading.
- "Continue in Background" closes it while the sync waits for the server, which can be slow or out of reach. While the
  device writes the data, the button is off, and a popup that was closed comes back for that step. A change that the user
  makes then waits until all of the data is written, and is lost when the app ends before that.
- In a first sync that the app starts by itself, such as at its start, it covers only that step.
- A sync counts as the first one again after a restored backup (§5.3) and with another storage (§7).

### 5.5 From the shared database

Existing Drive users change over by updating:

1. The first updated device takes the old lock, merges `syncdb.sqlite` one last time and writes its own file. While
   an older version holds the lock, the device syncs without the shared database and tries again at the next sync.
2. It replaces `syncdb.sqlite` with a marker: a SQLite header with a schema version that no app will reach.
   Every older version refuses it with the message it already has for a newer version.
3. The other devices update and publish. Changes they had not synced are in their databases, so nothing is
   lost.
4. A `syncdb.sqlite` that isn't the marker, because an old version reset sync, is merged and replaced again. The
   listing tells the marker by its size of 100 bytes.

A user who never had an older version gets no marker.

### 5.6 A wrong clock

Devices end up with the same data whatever their clocks show (§5.2). A wrong clock can only make the earlier of
two changes win, when neither device had seen the other's. Each sync therefore measures how far the device's
clock is off, and corrects the versions of the changes that haven't left the device.

- **The server's time** is the `Date` header of the listing, which costs no request of its own. It holds whole
  seconds, and the request takes time too, so it gives a range for the difference. When the range includes zero,
  the clock counts as right and nothing changes. Otherwise the difference is the middle of the range.
- **Two columns** in `row_versions` hold what the correction needs. The triggers write them, and the sync
  file leaves them empty:

  | Column | Holds |
  |---|---|
  | `written_at` | The device's clock at the change, in milliseconds. Only for a change whose time is at most ten minutes old |
  | `replaced_at` | The last version of the row that may have left the device or came from another one |

- **The corrected version** is `written_at` plus the difference, but always above `replaced_at`. A change made
  after seeing another one still beats it.
- **A cleanup, a default and a row with an older time** keep their versions. An update that leaves the row's
  time alone doesn't touch `written_at`, and always goes one millisecond up. The row's time can lie above its corrected
  version.
- **A version changes only before it leaves the device.** The correction runs before the merge and again on the
  snapshot that is sent, and it empties both columns. The database takes the versions of the snapshot before the file
  is written. A row that has changed since goes above the version in the file, and waits for the next sync.
- **Backups** leave both columns empty, so that a restore isn't corrected by the clock of another day.
- **The difference is never stored.** A stored one would shift new changes the wrong way after the user sets the
  clock right.
- **`date_time_modified` stays** as the device wrote it.

What it can't correct:

- Changes from before the user set the clock, when no sync ran in between. They count by the clock they were
  made with.
- Changes less than about a second apart.
- A storage without a server's time (§6). There each device goes by its own clock.

A simulation of three devices, with clocks up to a day apart, ran 1,500 histories with the correction and 1,500
without it. The devices agreed in all of them, also when a clock was set in the middle. In as many runs with
changes at least four seconds apart, the last change to a row always won with the correction. Without it, it lost
in 2,617 of 7,500 rows.

### 5.7 When a sync runs

A sync runs at each start of the app and when the user asks for one. That isn't enough for a server at home, which can be
out of reach for days, or for a phone without a connection. So syncs also start by themselves
(`struct/sync/syncTriggers.dart`):

- **After a change**, with "Sync on Every Change" on (`syncAfterChange`). It is on by default in the web app only, because
  each of these syncs sends the whole file (§10).
  - **What counts** is a write to any table of the sync registry, so a new table joins by itself. Tables with `isDerived`
    don't count: the app works out their rows by itself, such as matches, the shown values of bank rows and the state of a
    bank connection. These rows go along with the next sync.
  - **When.** The sync starts 5 seconds after the last write, so an import, a tidy run or a CSV file makes one sync. Work
    that can write more in a while holds it back: the matching, an update of the banks, the upload of files and the start of
    the app. Two minutes after the first change, the sync starts whatever goes on, so a longer import makes several.
  - **Only with something to send.** The app looks for unsent versions first (§5.1). What a sync merges isn't unsent, so it
    starts no other sync. An update of a bank writes the balance of the day, also when the amount is the same, so each one
    starts a sync. A write that came while a sync ran gets a sync of its own after it.
  - **After a sync that failed**, the next change or one of the triggers below tries again. When the storage was there and
    refused something, such as a file that has no room, a change tries again only after 15 minutes, because each try sends
    the whole file. A sync that comes through ends that wait. The syncs that the app starts by itself say the same reason
    only once, and the sync sheet shows it (§5.4).
- **The user comes back to the app.** A sync runs when there are unsent changes, or when the last one is an hour old.
  After a failure it waits 15 minutes, unless the network changes.
- **The phone joins a Wi-Fi network** while the app is in memory. When the app isn't in front, only unsent changes start
  a sync.
- **While the app is closed**, on Android, for every storage in a network. A job exists only while changes or files wait
  on the device, so that a lost phone doesn't take them along. The changes of other devices wait until the app is open.
  - **Schedule.** The first unsent change schedules one-time work with WorkManager (`StorageSync.kt`). It runs an hour
    later, or as soon as there is a connection after that, and not while the battery is low. A try that fails is repeated
    after one hour, then after two, and so on up to five. The job ends once nothing waits that it may send. WorkManager
    keeps it over a restart of the phone and an update of the app. After a forced stop, Android runs nothing of the app
    until the user opens it. The app looks what waits at its start and when the user leaves it, and schedules the job
    again.
  - **Cost.** Many changes in a row make one sync, an hour after the first, and it sends the device's copy once (§3). A
    storage out of reach for a day gets seven tries, after 1, 2, 4, 7, 11, 16 and 21 hours. Each only asks for a
    connection for up to five seconds.
  - **A look first.** Before Flutter starts for it, `StorageSync.kt` looks whether something still waits and whether the
    storage accepts a connection. When it doesn't and the phone isn't on Wi-Fi, a second job waits for Wi-Fi and runs as
    soon as it is there.
  - **What waits** stands in SharedPreferences. The app notes the first change at once, and looks again when it loses the
    focus, because Android ends it within a second when the user swipes it away. Nothing outside the app's own SQLite may
    open the database file: Android's SQLite deletes a file that it finds damaged, and closing a handle on the file ends
    the locks that the app's SQLite holds on it. The jobs for notifications and banks (external-accounts.md §8) also note
    their changes and schedule the job.
  - **Google Drive** needs an access token that a job can get without a screen. Google Play services gives one for the
    account of the last sign-in as long as the user's consent holds. When Google wants the user, that counts as a refusal:
    the job says nothing, and the app asks for the sign-in at its next start. A token that Google refuses is dropped, and
    the job tries once more with a new one. Without the access to My Drive, the job syncs and makes no backup.
  - **Reminders** of scheduled transactions follow what the sync brought, such as a deletion on another device. A phone
    whose own changes are all sent has no job, so it learns of the deletion when the app opens, and the reminder can
    come until then.
  - **The daily backup** goes along when it is due.
  - **With sync off**, the job runs only for files.
- **Files that wait for their upload** (§8) go up after each of these syncs, also when no sync was due. The job uploads
  them last, because the sync matters more when it runs out of time, and then syncs once more, so that the other devices
  learn where the files are.
- **After a refusal**, such as from a server that is full, read-only or refuses one file, the job waits for 12 hours, or
  until the user opens the app or changes the connection. It would send the same again every few hours otherwise, on
  mobile data too. A server that wants the user (§6) counts the same. A storage that can't be reached is no refusal, and
  neither is Google Drive while it is overloaded. When the server refuses one file, the job still sends the others and
  tells the other devices about them.
- **None of them says anything** when the storage can't be reached. A refused password shows up at the next start.
- **The job leaves to the app** what needs the user or belongs to a start: the upgrade of the database after an update, the
  settings of a first sync, the question after a restored backup, and a sign-in to Google.

**No two syncs at once.** The app and a job are isolates of one process with a database connection each.

| What could collide | What prevents it |
|---|---|
| Two syncs, which share the file for another device's database and the state of the sync | One lock for both (`SyncLock.kt`, `struct/sync/syncLock.dart`). A job that doesn't get it ends. The app waits for it, and a job stops within a moment when the app starts |
| Two background jobs, also those for notifications and banks | They run one after another. Each ends after five minutes at the latest |
| A job that Android stops, such as when the network goes | It gets ten seconds to end as it does for the app, so that no transaction stays open |
| A restore or the reset of a damaged database during a job | Both take the lock until the restart, so that no job stores what it knows about the old data |
| Settings that the app changes while a job ends | The job writes no settings. It keeps the times of its sync and its backup under keys of their own |
| A change that the user makes while a merge runs | The merge compares the row again inside its transaction (§5.2) |
| The app's copy of the state of the sync, and its open pages | The app reads the state again once it has the lock, and refreshes the pages when a job has synced since |
| Two backups of the day | One at a time in the app. The job and the app both go by the later of their times |
| An upload of the app and one of a job that was at work when the app started | The app waits for the lock once before its first upload, and then reads which file the job was writing. No other job starts while the app is in memory |
| An upload and a change of the storage, a restore or the reset of a damaged database | The app ends the upload and waits for its end first. While the user changes the storage, no upload starts |

The job needs a connection that Android has checked for internet access. A Wi-Fi network without internet starts it only
through the app.

## 6. Providers

A provider is a place and a folder in it, such as "drive.google.com / Cashcaval" or "cloud.example.org /
Cashcaval". The folder's name belongs to the provider's configuration and is `Cashcaval` unless the user
changes it. Every path is relative to that folder and is the same on every provider:

| Path | Content |
|---|---|
| `Sync/` | The files of §5.3 |
| `Backups/` | Cloud backups |
| `2026-12-26-093000receipt-1.avif` | An attachment, by the time at which it was added and its name |
| `Statements/ING/2026-12-31 ING statement.pdf` | A statement file, by the name of its account at the import and the end of its period |

```dart
// The folder of a storage provider. Paths are relative to it, such as "Backups/a.sqlite". A file is written once and
// never changes.
abstract class FileStorage {
  // Lists the files directly in a folder, with the error of the device's clock (§5.6). The list is empty when the
  // folder doesn't exist.
  Future<StorageListing> list(String folder);
  Future<Uint8List> read(String path, {void Function(int bytes)? onProgress});
  // Creates the folders that are missing. Returns the id of the new file in a storage that finds files by id.
  Future<String?> write(String path, Uint8List bytes,
      {String? mimeType, bool onlyNew = false, void Function(int bytes)? onProgress});
  // Does nothing when the file is gone.
  Future<void> delete(String path);
  // Ends the connection, with the request that runs.
  void close();
}
```

- **`onlyNew`** asks a WebDAV server to refuse a file under a taken name (`If-None-Match: *`). It closes the moment between
  the listing and the upload, on a server that knows the header. No code relies on it. A browser doesn't send it, because
  a server would have to allow it for the web app.
- **Errors** are one `StorageException` with a `StorageProblem`, such as a refused password, a folder that can only be
  read or a full storage, and the HTTP status. The errors of Google's API pass through, because the app renews a refused
  sign-in there.
- **Sync** goes through `SyncStorage`. `DriveSyncStorage` is its own class, because it lists the app-data folder and the
  shared database of older versions with one request. `FolderSyncStorage` puts sync on any other `FileStorage`.

| | Google Drive | WebDAV | Local folder | S3 |
|---|---|---|---|---|
| Calls | Drive API | `PROPFIND`, `GET`, `PUT`, `MKCOL`, `DELETE` | Android's document tree, in Kotlin | `ListObjectsV2`, `GET`, `PUT`, `DELETE` |
| Provider name | drive.google.com / Cashcaval | cloud.example.org / Cashcaval | Local folder / Cashcaval | s3.example.com / mira-data / Cashcaval |
| `Sync/` | App-data folder › `devices` | In the folder | In the folder | Under the prefix |
| Android | Yes | Yes | Yes | Yes |
| Web app | Yes | Only with CORS headers on the server | No | With a CORS rule on the bucket |
| Server's time (§5.6) | Yes | Yes. In the web app only when the server exposes `Date` | No | Yes. In the web app only when the rule exposes `Date` |

- **WebDAV and S3** are small clients of Cashcaval's own on `http`, `crypto` and `xml`, which the app
  already ships with. Four or five requests each don't justify a package, and `webdav_client` doesn't list
  the web as a platform.
- **WebDAV requests.** Each one signs in with Basic authentication. A new file goes up with one `PUT`. Only when the
  server answers that its folder is missing, `MKCOL` creates the folders and the `PUT` runs again. A server that doesn't
  answer within 20 seconds counts as unreachable. An upload may take longer, by its size.
- **Half a file.** Some servers keep what arrived of an upload that broke off. A sync skips such a file, because its hash
  doesn't match (§5.3). A restore refuses it, because the header of a database holds its number of pages.
- **WebDAV in a browser.** Nextcloud sends no CORS headers by default, so a browser refuses the requests.
  The web app offers WebDAV, and a failed connection names this cause. Routing it through Cashcaval's server
  is out of scope, because the server would see the user's password and data.
- **Local folder.** The user picks it in Android's own picker, and the permission survives restarts. Android
  doesn't allow the root of the storage or the Download folder itself, only folders inside them. The web
  equivalent works in Chromium browsers only and isn't planned.
- **A server at home** needs Android's permission for the local network from Android 17 on. Without it, a connection gets
  no answer. The form asks for it when the address leads to a local network, and only then, after a popup that says why, because
  Android's own question speaks of the position of nearby devices. When it is missing later,
  such as after an update of Android, a sync asks for it.
- **Plain HTTP** is accepted for a server at home, with a warning in the form (ST-04). A certificate that the phone
  doesn't trust is refused.
- **Another device with the server's address.** Addresses such as 192.168.1.20 exist in many networks, and syncs start by
  themselves in all of them. Without HTTPS nothing proves which server answers. So the app stores how the server answers
  a request without the password: the status, and the name (realm) in which it asks for one. In each connection over plain
  HTTP, the first request goes without the password, and the app goes on only when the answer is the same. That keeps the
  password from devices that have the address by chance, not from one that imitates the server. A missing folder counts as
  an empty storage only when the server has the user's files at the address. Otherwise the sync ends, before anything is
  sent and before the clock of that device counts.
- **A server that names no realm** gives an answer that many devices give. Over plain HTTP, it gets the password only when
  the user starts a sync or a backup, attaches or opens a file, or opens the list of the backups. The syncs, backups and
  uploads that the app starts leave it out. The files wait meanwhile: their rows say "Start it on Data Backup", and the
  row there says "Tap to upload" (ST-14, ST-16). The standard for Basic authentication asks for a realm, so this is rare.
  A server that is open to everybody is known by its WebDAV answer (207).

## 7. Connection and sign-in

- **The connection** stays on the device: its kind, address, user name and folder in SharedPreferences
  (`storageConnection`), and its password in the secret store. It never enters the settings, the database, backups or
  sync. Only the server's host, with its port, and the folder do, as the provider in the rows of files (§8). After a
  restore, the device keeps its own connection. Two devices can reach one provider by different addresses, or pick the
  local folder at different places.
- **Android's own backup** of the phone includes the connection without the password, and the privacy policy says so. A
  phone that Android sets up from another one asks for the password at the first sync.
- **"Connected"** takes the place of "signed in to Google" for sync, backups, the backup banner, pull to refresh and
  onboarding.
- **Google Drive** has no stored connection. It is the storage of a device that is signed in to Google and never picked
  another one, so nothing changes for existing users. After another storage was picked or disconnected, the choice of
  Google Drive has to come from the user.
- **Google sign-in** at the start of the app runs only while Drive is the storage. A user of WebDAV signs in to Google only
  to open or copy files that are still in Drive (§8). That doesn't change the storage. Data Backup shows how many files
  these are and the account below the connected storage, and lets the user copy the files and log out.
- **Google's access tokens** hold for an hour, and a copy or an open question can take longer. So the client that talks to
  Google (`struct/googleAuthClient.dart`) asks Google Play services for the token again once its own is a minute old. When
  Google refuses a token, the client drops it and sends the request once more with a new one. A request with a file as its
  body goes to the caller instead, which starts the step again. In the web app, a new token can need the user, so there the
  refusal goes to the caller too.
- **Reasons of a failure** are in words, also those from Google (`struct/storage/storageErrorText.dart`). When Google wants
  the user, the message leads to the sign-in, and a copy then goes on where it stopped.
- **Connecting** looks for WebDAV at the address, then writes, reads and deletes a small file in the folder. A server
  that sends the request on to another address of the same host, such as from HTTP to HTTPS, is stored with that address.
  The password never goes to another host, or from HTTPS to HTTP. A failure shows its reason under the field that it is
  about.
- **Picking the folder** (ST-18) starts with the button in the folder's box, once the form has an address, a user name and
  a password. The page lists the folders on the server one level at a time, from the folder in the box or the closest one
  above it that exists. It offers a new folder named Cashcaval where none exists, and the server gets it when the user
  connects. The top level can't be picked, because Cashcaval needs a folder of its own. Hidden folders, whose names start
  with a dot, are left out.
- **Changing the storage** (ST-10) starts on Data Backup. The old storage stays in use until the new one works. The device
  then syncs with the old one for the last time, which brings what the other devices wrote there, and offers to copy the
  files and the backups (§8). After that it publishes to the new storage. The device takes the settings of the newest device there, as in
  its first sync (§5.4), and its first backup is due at once. The old storage keeps its files, and no longer gets new ones.
  Each device changes by itself. A user can also disconnect the old storage first, but then nothing is copied, because its
  password is gone.
- **A storage that can't be reached**, such as a server at home while the user is out, is no error for a sync or a backup
  that the app starts. When backups fail for three days, Home says so ([backup-and-sync.md](backup-and-sync.md) §4.6). A
  sync that the user starts tells the reason.
- **A refused password** opens a message that leads to the form, filled in apart from the password. Until the next sync
  that the user or a start of the app begins, no change starts one, because some servers lock out a user after several
  wrong passwords.

## 8. Backups and files

**Backups** keep their names, their tiers and their retention ([backup-and-sync.md](backup-and-sync.md)
§4.3, §4.4). `CloudBackups` works on `FileStorage`. The age of a backup comes from its name, because the time of a file on
a server can be the one at which the user copied it there. Rotation leaves files with other names alone. Two devices can
delete the same old backup, which is harmless.

**Copying to a new storage** (ST-11, ST-12) happens before the storage changes. When the user cancels, goes back
while the form still connects, or the app ends in the middle of it, the old storage stays in use, and the next try copies
only what is missing. The files go first
and then the backups, the newest ones first: the new storage gets a new backup right after the change, but nothing else
brings the files there. The originals stay. When a copy fails, the user sees which of the two storages failed and why, and
can try again or change without the rest.

- **A backup** with the same name and another size counts as missing, because its upload was cut off. The older backups of
  Drive's app-data folder have no time in their names, so their copies get names with the time, marked as manual to keep
  rotation away from them.
- **A file** keeps its path, or gets a number when another file has it in the new storage. The rows name the new storage
  once the copy ends and the storage changes.
- **A file with the same path and size** in the new storage counts as copied. Its content isn't compared, because that
  would download every file. When two devices used different storages and gave one name to two files of the same size, the
  row then leads to the other file, and opening it says that the file has changed. The original stays in the old storage.

**Files with a row.** Attachments, receipts and statement files get a row in a synced table (schema 1017):

```dart
// A file that Cashcaval saved in the folder of a storage. Notes and imports name the row, the row says where the file is,
// and the key says whether a file is the right one.
@DataClassName('NamedFile')
class NamedFiles extends Table {
  // The first 128 bits of the SHA-256 of the content, in lower-case base32: 26 characters.
  TextColumn get filePk => text()();
  // The provider that the file was written to, such as "cloud.example.org / Cashcaval". Empty until the device that
  // added the file has uploaded it.
  TextColumn get provider => text()();
  // Relative to the folder of the provider, such as "Statements/ING/2026-12-31 ING statement.pdf".
  TextColumn get path => text()();
  TextColumn get mimeType => text().nullable()();
  // In bytes.
  IntColumn get size => integer()();
  // Set for a file in Google Drive, which finds files by id.
  TextColumn get driveFileId => text().nullable()();
  DateTimeColumn get dateCreated => dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().clientDefault(() => DateTime.now()).nullable()();
  @override
  Set<Column> get primaryKey => {filePk};
}
```

- **Folders and names** are those that Cashcaval has always used in Drive. Characters that a file system forbids become a
  dash, and a name takes at most 200 bytes.
- **A path stays in the folder of the provider.** A row can come from another device or a backup, so every storage refuses
  a path that is absolute or has an empty part, `.`, `..` or a backslash. Such a file isn't read. A file that waits with
  such a path goes up under its name alone.
- **The same content** is one row and one file, however often it is attached.
- **A row stays** when its links, its import or its external account are deleted, because another note or a restored backup
  can name it. Only the reset of a damaged database removes the rows, and it leaves the files in the storage.
- **The note** holds `https://cashcaval.cvjd.me/file#<filePk>`, 57 characters. The part after `#` never
  reaches a server. A note holds at most 2,000 characters, and a Drive link takes 83. The app shows the file's name from the
  row, in the note's field, the rows below it and the note of a list. The link also opens the file from another app or a
  browser, in the Android app or in the web app.
- **Adding a file** needs a storage. Without one, the app asks for it first (ST-13). The import of a statement doesn't ask:
  it is done, and its card offers to connect a storage for the file.

**Uploads wait.** The file and its row are on the device before the note gets the link, so the link works at once, also
without a connection.

- **Where the file lies** says whether it waits: in one folder until its upload, and in another as a copy
  (`struct/files/localFiles.dart`). There is no other list of the queue, so the app can end at any step, and a background
  job sees the same. The web app uses two stores of an IndexedDB database in the same way.
- **The row's provider is empty** until the upload, so another device can tell a file that is on its way from one that is
  gone. It says "Not Uploaded Yet" for it, and that the file is only on the device that added it. That stays so when the
  device never comes back. Attaching the same file again, on any device, uploads it for the row that is there.
- **The same file added on two devices** that are apart is one row after a sync, with the place from the one that uploaded
  it (`SyncChoice`). A file that still waits on the other device then finds its content at that place, and isn't sent.
  When both have uploaded it, both files stay in the storage, and both devices open the one that the row names.
- **When.** Right after the user adds a file, at the start of the app, after a sync that the user starts, with the syncs of
  §5.7, and in the background job. After a failure it waits 15 minutes, unless the network changes. A refused password
  stops the uploads until the next start or sync of the user, as for sync.
- **A taken name** gets " (2)": one that the storage has, that differs only in upper and lower case, or that another row has.
  A file with the same content there is not sent again. This also ends an upload whose app ended before it stored the
  result.
- **Half a file** from an upload that broke off, which some servers keep, is replaced only by the device that wrote it. The
  device notes the place, the path and the key before each upload, and compares the start of the content.
- **One file that the storage doesn't take**, such as one over the server's limit, leaves the others to go on.
- **A change of the storage** ends an upload that runs. The files that wait go to the new storage.
- **Resetting a damaged database** deletes the files that wait, too. A restored backup keeps them: a file without a row waits until its
  row is back, with the next sync or another restore.
- **What the user sees.** The row of the attachment says "Waiting to upload" with the reason, or how far the upload is. Data
  Backup counts the files that wait, and a tap tries again (ST-14). After a refused password, the tap opens the form, and
  without Android's permission for the local network, it asks for that.

**Opening a file** reads the device's copy, then `path` from the storage in use, also when the row names another provider,
and checks the hash. A user who copies the `Cashcaval` folder from one provider to another keeps every attachment without a
change to a row.

- In Drive, the id comes before the path, so a file that the user renamed or moved still opens.
- Two devices that wrote the same path while apart can leave a conflict copy. When the content at the path isn't the right
  one, the reader looks at the files of the same size next to it whose names start the same.
- A file that isn't in the storage in use, but has an id in Drive, opens from there after a sign-in to Google.
- A copy to another storage changes `provider`, and `path` when the name was taken there. A device that still uses the old
  storage opens the file from there: by the same path, or by the name without the number.
- When the file is nowhere, the message names the provider of the row, or says that the file was never uploaded.
- When another file is in its place, or the user changed the file there, it never opens and never goes to another storage.
  The message says that the file isn't the one that was saved (ST-17).
- An image opens in the app, any other file in the app that Android has for it. Without such an app, Cashcaval says so and
  asks where to save the file. The web app downloads it. A file that is open already doesn't open again, because Android
  can hand over a link twice.
- Copies take at most 200 MB on a phone and 50 MB in a browser. The ones that nobody opened for the longest time go first.

**Files in Google Drive from before.**

- **Drive links** in existing notes stay and open as before, until their file has a row.
- **Copying** gives such a file a row with its `driveFileId`, so the link in the note opens the file from the new storage,
  without Google. The notes stay as they are. Only when two Drive files have the same content does the second link
  become the link of the row, because a row holds one id. An import from before gets the key of its file.
- **A user who changed the storage without copying**, or before ST6, is asked once at the start of the app (ST-15). Data
  Backup shows how many files are still in Drive, and copies them on a tap.
- **Files that Cashcaval may not read**, such as Cashew's, need the user's pick in Google's file picker first
  ([backup-and-sync.md](backup-and-sync.md#47-attachments-imported-from-cashew)). The copy offers it on Android.
- **A file that is in Drive's trash** is copied like any other. One that is gone from Drive, or that has other content there
  by now, stays in Data Backup's count, and the offer and the message after a copy say how many there are.

**Elsewhere.**

- **Statement files**: `external_imports` has `named_file_fk` next to `drive_file_id`, which only imports from before
  version 1017 have. The sheet of an import opens the file.
- **Removing a link** never deletes the file, as today.
- **Names in a path**, such as those of accounts, and the provider go only into the user's storage, backups and sync files,
  as the privacy policy says. The log leaves them out (`struct/storage/errorForLog.dart`), and so do Export to Cashew and
  the requests to AI.
- **Export to Cashew** and the CSV export write the Drive link in the place of the short one when the row has a
  `driveFileId`. The other links stay in the notes. The export popup says that Cashew can't open them.

## 9. Screens

| ID | Screen |
|---|---|
| ST-01 | Data Backup without a provider: the four choices |
| ST-02 | Data Backup, connected to WebDAV |
| ST-03 | Connect to WebDAV |
| ST-04 | The same form after a failed connection, and with a plain HTTP address |
| ST-05 | Connect to S3 |
| ST-06 | Local folder picked |
| ST-07 | Sync sheet: the devices, and the menu of one |
| ST-08 | Sync sheet with a device on a newer version |
| ST-09 | Last page of onboarding |
| ST-10 | Change Storage: the storages to change to |
| ST-11 | The offer to copy the files and the backups, and its progress |
| ST-12 | A copy that failed |
| ST-13 | The storages to pick from, for a user who adds an attachment without one |
| ST-14 | Data Backup: the files that wait for their upload, and the files still in Google Drive |
| ST-15 | The offer to copy the files from Google Drive, after the storage has changed |
| ST-16 | The attachments of a transaction: uploaded, on their way and waiting |
| ST-17 | An opened image, and a file that can't be opened |
| ST-18 | The folders on the server, to pick one from |
| ST-19 | The popup of the first sync (§5.4) |
| ST-20 | Sync Incomplete: what went wrong in a sync that sent this device's changes, and its row in the sync sheet |

ST-07 and ST-08 differ from their mockups in one way: the link to the web app stays, below the devices. The sheet shows what the last sync saw, so it opens without a connection. The
devices are hidden while sync is off.

ST-01 lists the storages that are built: Google Drive and WebDAV, then Local Folder with ST4 and S3 with ST5. For that
reason ST-09 has a WebDAV button in the place of Other Storage until there is a second one. In ST-02, a user who is signed
in to Google, or has files there, has a row for it below the buttons (ST-14). On the web, ST-01 leaves out Local Folder.
ST-10 to ST-20 have no mockup.

## 10. Risks

- **Old data merges wrongly.** The change touches every row of every user. ST1 ships with the lock still in
  place, so the new order is in use before the protocol changes. A safety snapshot is taken before the
  upgrade, as for every schema version.
- **A write path that the triggers miss.** A test goes through `syncedTables` and checks that an insert, an
  update, a replace, a deletion and a restored row each get a newer version.
- **Synced folders that other apps clean up.** A user can delete or move files. A missing device file costs
  nothing: its owner writes a new one at its next sync, and the others keep what they merged.
- **Syncthing isn't running.** Cashcaval can't tell. The sync sheet shows when each device last wrote its
  file.
- **Cost of a change on a large database.** Each change sends the whole file. At 25,000 transactions that is
  about 7 MB. Sync after every change stays optional on Android. A file with only the changes since the last
  full one can be added later without changing the rule in §5.2.
- **A server with a wrong clock**, such as one at home. All devices that use it share its error, so their changes
  are still in the right order. The web app goes by its own clock when it can't read the server's.
- **Data on someone else's server.** The files aren't encrypted (§4). The connection forms say so.

## 11. Settled questions

1. **Encryption**: not now (§4).
2. **Readable file names**: yes, from the row that names the file (§8).
3. **Attachments without a provider**: they need one, as they need Google today. On the device alone they
   would be lost with the phone, and no backup holds them. A local folder needs no account.
4. **Order**: WebDAV, local folder, S3.
5. **Moving to another storage**: the app offers to copy the files and the backups (§8). A folder that the
   user copies by hand works too.

**Out of scope:** encryption, more than one storage at a time, other providers (Dropbox, OneDrive), sharing
data between users, background syncs that only fetch, merging by column, and a build without
Google's libraries.

## 12. Parts

Each part is one pull request and leaves `main` ready to release.

| Part | Delivers | Needs |
|---|---|---|
| ST1 (built) | Row versions, triggers and the order of §5.2, in schema 1010 | — |
| ST2 (built) | One file per device on Google Drive, no lock, the change-over of §5.5, the correction of a wrong clock (§5.6, schema 1012), the list of devices (ST-07, ST-08) | ST1 |
| ST3 (built) | `FileStorage`, the connection, Google sign-in only for Drive, WebDAV for sync and backups (ST-01 to ST-04, ST-09, ST-18), copying the backups to a new storage (ST-10 to ST-12) | ST2 |
| ST4 | Local folder on Android (ST-06) | ST3 |
| ST5 | S3 (ST-05) | ST3 |
| ST6 (built) | Named files: attachments and statement files on every provider, with the upload queue, and copying them to a new storage (§8, schema 1017, ST-13 to ST-17) | ST3 |

ST1 and ST2 help Drive users on their own: smaller transfers, no "Another device is syncing", and no lockout
by a newer version. ST4 and ST5 don't depend on each other.

ST2 and later are tested with several devices on one fake storage that delays, reorders and truncates files
(`sync_harness.dart`), on a real Nextcloud and a MinIO server, and with Syncthing between two emulators.

### Code and tests

Code paths are relative to `budget/lib/` and tests to `budget/test/`.

| Part | Code | Tests |
|---|---|---|
| Row versions and the merge (§5.1, §5.2) | `database/rowVersions.dart`, `struct/sharedSync.dart`, `struct/syncRegistry.dart` | `row_versions_test.dart`, `shared_sync_test.dart`, `sync_registry_test.dart`, `merge_writes_test.dart` |
| Files and protocol (§5.3, §5.4) | `struct/sync/syncFile.dart`, `struct/sync/syncState.dart`, `struct/sync/deviceSync.dart` | `sync_file_test.dart`, `device_sync_test.dart` |
| Storages (§6) | `struct/storage/fileStorage.dart`, `struct/storage/webDavStorage.dart`, `struct/storage/driveFileStorage.dart` | `webdav_storage_test.dart`, `cloud_backups_test.dart` |
| Sync on a storage | `struct/sync/driveSyncStorage.dart` and `struct/sync/folderSyncStorage.dart` behind `struct/sync/syncStorage.dart` | `sync_file_test.dart`, `webdav_sync_test.dart` |
| Connection (§7) | `struct/storage/storageConnection.dart`, `pages/storage/storageFlow.dart` | `storage_connection_test.dart` |
| Google's tokens and the reasons of a failure (§7) | `struct/googleAuthClient.dart`, `struct/storage/storageErrorText.dart` | `google_auth_client_test.dart`, `storage_pages_test.dart` |
| Syncs by themselves (§5.7) | `struct/sync/syncTriggers.dart`, `struct/syncClient.dart`, `struct/sync/syncLock.dart`, `StorageSync.kt`, `SyncLock.kt`, `CashcavalBackgroundWorker.kt` | `sync_triggers_test.dart`, `sync_after_change_test.dart`, `sync_lock_test.dart` |
| Storage screens (ST-01 to ST-04, ST-18) | `pages/accountsPage.dart`, `pages/storage/` | `storage_pages_test.dart` |
| The popup of the first sync (§5.4, ST-19) | `pages/storage/firstSyncPopup.dart`, `struct/syncClient.dart` | `first_sync_popup_test.dart` |
| Cloud backups (§8) | `struct/cloudBackups.dart`, `widgets/accountAndBackup.dart` | `cloud_backups_test.dart` |
| Copying to another storage (§8, ST-10 to ST-12, ST-15) | `struct/storage/storageCopy.dart`, `struct/files/filesCopy.dart`, `struct/files/driveFilesLeft.dart`, `pages/storage/copyToStorage.dart` | `storage_copy_test.dart`, `files_copy_test.dart`, `storage_pages_test.dart` |
| Keys, links and paths of files (§8) | `struct/files/namedFile.dart`, `struct/files/knownFiles.dart`, `database/namedFilesTable.dart` | `named_file_test.dart`, `named_files_sync_test.dart` |
| Adding and uploading files (§8, ST-13, ST-14, ST-16) | `struct/files/fileUploads.dart`, `struct/files/fileWriter.dart`, `struct/files/attachFiles.dart`, `struct/files/localFiles.dart`, `struct/uploadAttachment.dart` | `file_uploads_test.dart`, `file_writer_test.dart`, `local_files_test.dart` |
| Opening files (§8, ST-17) | `struct/files/fileReader.dart`, `widgets/openAttachment.dart`, `OpenFile.kt` | `file_reader_test.dart`, `open_attachment_test.dart` |
| Change-over (§5.5) | `struct/sync/sharedDatabaseFolder.dart` | `shared_database_folder_test.dart` |
| Wrong clock (§5.6) | `database/rowVersions.dart`, `struct/sync/serverClock.dart` | `clock_correction_test.dart` |
| Sync sheet (ST-07, ST-08) | `widgets/syncSheet.dart`, `struct/syncClient.dart` | `sync_sheet_test.dart` |
| A step that fails (§5.4, ST-20) | `struct/sync/deviceSync.dart`, `pages/storage/syncFailurePopup.dart` | `device_sync_test.dart`, `shared_database_folder_test.dart`, `first_sync_popup_test.dart` |

`helpers/sync_harness.dart` runs several devices, each with a clock of its own, on one storage. The storage can stop a
sync at any step, run another device's sync in the middle of it, or bring the files late, in any order and in halves.
`helpers/dav_server.dart` is a WebDAV server inside the test that answers as Nextcloud does.
`fakes/fake_google_server.dart` is Google Drive behind HTTP, which refuses access tokens that no longer hold.
`helpers/file_storage.dart` connects the app to a storage in memory, for the tests of pages that attach files.
