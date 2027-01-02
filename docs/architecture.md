# Architecture overview

Cashcaval is built from Cashew's last public source (**5.4.3+416**, the `upstream` remote's `main` at
`9cfbe50c`) plus its own changes. This document describes how the app is put together and, where
Cashcaval changed it, how it differs from the 5.4.3 source. Storage, sync and backups are in
[storage-format.md](storage-format.md). Cashcaval's own features are described in
[features/README.md](features/README.md).

Paths are relative to `budget/`.

---

## 1. Stack

| | 5.4.3 (source) | Cashcaval |
|---|---|---|
| Language / UI | Dart + Flutter, Material, single codebase for Android, iOS and web | Same, on Flutter 3.50 |
| Persistence | drift 2.14 on SQLite; SharedPreferences | drift 2.36 on SQLite, schema 1020 ([storage-format.md §2.5](storage-format.md#25-cashcavals-schema-versions)); sqlite3 WASM in the browser; SharedPreferences; `flutter_secure_storage` for secrets |
| State | Global `appStateSettings` map, global `database`, GlobalKeys, two `StreamProvider`s, drift streams in `StreamBuilder`s | Same, with more app-wide watchers (tags, people, dated exchange rates, composites, links) |
| Cloud | google_sign_in + googleapis (Drive, Gmail); Firebase core/auth/firestore | google_sign_in 7 + googleapis with Drive scopes only (`drive.appdata`, `drive.file`), the Google Picker, and Cashcaval's own server for the web app's sign-in ([google-cloud-setup.md §6](google-cloud-setup.md#cashcavals-server)). No Firebase |
| Native Android | Empty `MainActivity` (Kotlin); 4 home_widget providers; `notification_listener_service` plugin | Kotlin in `me.cvjd.cashcaval`: its own notification listener service, an accessibility service that scans bank apps, an exported broadcast receiver for automation apps (`UriReceiver`), a background worker, **10 home-screen widget providers** with a configure screen for the budget widget, the Google Picker, and a Keystore signer for Enable Banking |
| Platforms in repo | `android/`, `ios/`, `web/` (no desktop folders) | Android and web are built and released. `ios/` is kept but not set up ([google-cloud-setup.md §9](google-cloud-setup.md#9-later-ios)) |

---

## 2. Startup

`lib/main.dart`. Everything runs inside `captureLogs()` (`lib/struct/logging.dart`), a
`runZonedGuarded` that sends `print` to an in-memory log. The log records `print` lines only when the
`logging` setting is on. It always records errors that nothing caught, and errors passed to
`logService.logError`. A released app writes none of these lines to Android's system log, because a bug
report of the phone includes it, and an error can quote the user's data. A build for development does, and so
does the website to the browser's console. A line still names only a key, a count or a kind, and
`errorForLog` (`lib/struct/storage/errorForLog.dart`) leaves the data out of an error's text.

In 5.4.3:

1. `WidgetsFlutterBinding.ensureInitialized()`, then `Firebase.initializeApp`, then `EasyLocalization.ensureInitialized`
2. `sharedPreferences = await SharedPreferences.getInstance()`
3. `database = await constructDb('db')`. A conditional import picks `platform/native.dart` or `platform/web.dart`.
4. `initializeNotifications()` (reads the launch payload), `loadCurrencyJSON()`, `loadLanguageNamesJSON()`
5. `initializeSettings()`: loads the settings JSON, restores it from the DB after an import, creates `clientID`
6. Timezone setup (`flutter_timezone`, falling back to America/New_York), icon sorting, high refresh rate
7. `runApp(DevicePreview → EasyLocalization → RestartApp → InitializeApp(appStateKey) → MaterialApp)`

Cashcaval keeps this order without Firebase and DevicePreview. On the web it loads Google's sign-in
script early, so the sign-in popup can open right from a tap, and restores the web sign-in. After the
settings it checks whether a first start shows the guide for moving from Cashew, then starts four
services that run for the app's lifetime: external-account matching, the exchange rate updates
(`lib/struct/exchangeRateUpdates.dart`), the notification source (Android) and the bank connections,
which fetch on start and resume when due.
After an import, a restore or the reset of a damaged database, the app closes its database and starts again from
`main()`, in a new process on Android and by reloading the page on the web (`lib/struct/appRestart.dart`).
On Android the database works in two background isolates, one for reads and one for writes, so a slow
query doesn't hold up the UI. A write keeps up to 48 MB of changes in memory until it commits, so the pages go on
reading the data from before it during a long one, such as a first sync. The web app runs its queries on the page's only
thread. Computing that reads many rows, such as the review queue, runs in an isolate that is connected to the database by
itself ([features/external-accounts.md §7.10](features/external-accounts.md#710-one-result-for-every-screen)).
Android also starts a separate entry point, `cashcavalBackgroundMain`, in an engine without a UI for
background jobs while Cashcaval is closed: reading queued notifications and fetching banks.

`MaterialApp.builder` wraps the app in: `OnAppResume → InitializeBiometrics → InitializeAppLinks →
WatchForDayChange → WatchSelectedWalletPk → WatchAllWallets`. 5.4.3 also has
`InitializeNotificationService`. Cashcaval adds `WatchAllTags → WatchAllPeople → WatchDatedRates →
WatchBudgetHistories → WatchAllComposites → WatchAllLinks → WatchLinkedEntries`, with `TextSizeScope` around
all of them for the Text Size setting.
On Android, `AppSystemBarStyle` (`lib/widgets/systemBarStyle.dart`) sits around that. It gives the system's
status and navigation bars the style of the theme on every page. `NavigationButtonsShade`
(`lib/widgets/navigationButtonsShade.dart`) keeps Android's three navigation buttons readable over what
scrolls behind them. `PageFramework`, `openBottomSheet` and the floating bottom bar place it.

Each `Watch…` widget opens a new database stream whenever it is built, so this builder must not build
again for changes that don't concern it. Android sends new insets on every frame while the keyboard opens
or closes, and `MediaQuery.of(context)` rebuilds its reader for each of them. Code that needs one part of
the `MediaQuery` reads that part (`MediaQuery.sizeOf`, `paddingOf`, `viewInsetsOf`), and a widget that
only changes it for its child, such as `MediaQuery.removePadding`, sits in a small `Builder` of its own.
`test/keyboard_frames_test.dart` counts what builds again during such an animation.

Work after the first frame happens in `PageNavigationFrameworkState.initState`
(`lib/widgets/navigationFramework.dart`):

- database-corrupted popup, the notice after a restore (Cashcaval), notification permission, changelog.
  A start that brings shared files (Cashcaval) opens them and leaves these dialogs for the next
  start. When the changelog doesn't show, Cashcaval shows its dialog about supporting Cashew when one is
  due (`openCashewSupportPromptCheck`)
- daily notifications, default categories and wallet
- notification and quick-action payloads
- a local backup when one is due (Cashcaval)
- **`runAllCloudFunctions`**: Google sign-in, Drive sync, auto backup. Cashcaval signs in only while Google Drive is
  the storage, and syncs and backs up to the storage in use ([features/storage.md](features/storage.md) §7). 5.4.3 also fetches exchange rates
  here and runs Gmail parsing, the shared-budget queue, and store and purchase restore. Cashcaval asks
  before the first sync after a restore, once the dialogs above are closed, and checks the exchange
  rates again after a sync
- backup reminder, unless a popup showed earlier in the startup
- auto-pay subscriptions and upcoming transactions, upcoming-transaction notifications
- DB cleanup
- `entireAppLoaded = true`, then `database.watchAllForAutoSync()`

---

## 3. State and settings

- `Map<String,dynamic> appStateSettings` (`lib/struct/settings.dart`) is the single settings store. It is
  persisted as one JSON string in SharedPreferences (`userSettings`) and merged with `getDefaultPreferences()`
  (`lib/struct/defaultPreferences.dart`) on load.
- `updateSettings(key, value, {updateGlobalState, pagesNeedingRefresh, setStateAllPageFrameworks})` writes the
  map and prefs. It then either rebuilds the whole `MaterialApp` (`appStateKey.currentState.refreshAppState()`),
  refreshes particular pages through their GlobalKeys, or toggles the `callRefreshToPages` ValueNotifier.
- Globals: `lib/struct/databaseGlobal.dart` holds `database`, `sharedPreferences`, `clientID` and `uuid`.
  `navigatorKey`, `appStateKey`, `pageNavigationFrameworkKey`, snackbar and loading keys are top-level.
- Provider is used minimally: `AllWallets` and `SelectedWalletPk` stream providers
  (`lib/widgets/watchAllWallets.dart`). Most screens subscribe to drift `watch…()` streams directly.
- A navigation tab that was opened once stays built. Widgets that can sit in one use `TabStreamBuilder`
  (`lib/widgets/util/tabStreamBuilder.dart`) instead of `StreamBuilder`: it pauses its stream while the tab is hidden behind
  another tab or under a page, so a write doesn't refresh pages that nobody sees.
- A total that several queries add up to combines them with `newestOfEach` (`lib/struct/newestOfEach.dart`), not with
  `StreamZip`. That one pairs values by their count, so after a pause, or two writes close together, its total stays one
  write behind.
- A save that writes several rows does it in one `database.transaction`. Closing the app then leaves all of it or nothing,
  and the streams run once.
- Cashcaval keeps secrets (the Gemini API key) out of `appStateSettings`, in secure storage
  (`lib/struct/secureSecrets.dart`). Custom currencies, custom rates and pinned transactions live in
  synced tables, with a copy in the settings map for code that reads them synchronously
  (`lib/struct/settingsTables.dart`).
- The search on the Settings page and on the More page finds the settings listed in
  `lib/pages/settingsSearch/settingsEntries.dart`: the section pages, the tools, the pages and pop-ups below
  them, and the ⋮ menus of the Transactions and Calendar pages. The settings root builds its own rows from the same list. Every other new or removed row of
  a settings page or pop-up needs a change of the list too, with the condition that hides the row.
  `test/settings_index_test.dart` opens the pages and pop-ups in several states of the app and fails when the
  two differ.
- A search result opens its page in a `SettingHighlightScope` (`lib/widgets/settingHighlight.dart`), which
  scrolls to the row with the setting's title and tints it. `SettingsContainer` takes part by itself. A row
  built from another widget needs a `SettingHighlightTarget` around it.
- A `SettingsActionEntry` is a button of a page, such as Add Source of a shadow account. Its result opens the page,
  which presses the button by itself. A `SettingsTapEntry` opens a sheet or a website right away.
- A page entry with `isOneAccount` belongs to one of the user's accounts. The results on it come after all others, unless
  the search names the account.
- On the More page the search also finds the tiles (`morePageTiles` in the same file), hidden ones too. A tile that
  opens a page of the settings is found there. An entry with `isMorePageTile` opens the same as a tile, and the More page
  finds only the tile. `test/more_page_search_test.dart` looks for every tile by its name. With side navigation the More
  page holds the settings as well, under one field for both.

### Lists that grow with the user's data

Somebody who uses the app for years has thousands of transactions, dozens of accounts, and hundreds of titles, bank rows
and balances. A screen with such a list builds only the rows near the visible part, and does little after a change:

- A list that a page scrolls is a lazy sliver, such as `SliverList.builder`, in the `slivers` of `PageFramework`. Its
  `listWidgets` build one by one as they come near, so a `Column` among them builds all of its rows at once.
- A list in a sheet, or in a section of a page, is a `LongColumn` (`lib/widgets/util/longColumn.dart`). `openBottomSheet`
  scrolls the whole sheet as one child, so a plain `Column` there builds every row when the sheet opens. `RadioItems`,
  `CheckItems` and `SelectItems` use `LongColumn` themselves.
- A page with a list for each group, such as a day, puts each into a `SliverWhenNear`
  (`lib/widgets/util/sliverWhenNear.dart`). A sliver list always lays out its first row, however far down the page it is.
  The groups below the screen are built one by one while nothing moves.
- A list lays out everything that it scrolls past. Search opens at a row far down by starting its list at the day of that
  row (`ListOpening` in `lib/widgets/util/scrollToRow.dart`). The rows above come when the page scrolls to them.
- The arrows of a page and a tap on the open tab scroll to an end of the page with `lib/widgets/util/fastScroll.dart`. Its
  speed is limited. On a long way, pictures fly by while the list builds the rows at the end, a few in each frame: in
  Search, days from all over the way, drawn by `lib/widgets/transactionEntry/passingRows.dart`, and elsewhere the rows that
  were on the screen, over and over. Only the lists of `lib/widgets/util/skippingList.dart` can do that, so a page with
  these arrows and a list of its own that gets long uses `SkippingSliverList` in place of `SliverList`.
- A `TransactionEntries` with `limit: null`, such as the one of Search, lists any number of transactions
  (`lib/widgets/transactionEntry/pagedTransactions.dart`). `lib/struct/transactionDays.dart` reads the days of the whole
  list in the background, each with its count and total, and the transactions themselves in pages of about 120 around the
  screen. What concerns the whole list, such as the total, the count or Select All, comes from the days. It needs the newest
  day first. A list in another order has a limit.
- `AnimatedExpanded` builds what it hides when it first opens. Whatever has to work before that, such as a query that
  another widget waits for, stays outside it.
- A write runs every stream that reads the table again, and each gives all of its data. A list leaves the rows alone whose
  data stayed the same with `KeptRows` (`lib/widgets/util/keptRows.dart`). What the rows compare needs `==` by value.
- A row runs no query of its own. What many rows need, such as categories, tags and links, comes from the `Watch…` widgets
  (§2), which emit only when it changed.
- A total over several accounts runs one query for each currency (`accountsByCurrency` in `tables.dart`), not one for each
  account.
- Every row that a query returns becomes an object on the UI thread, again after each write. A sum, a count or the first
  date is left to SQL. What the app has to compute from many rows itself runs in `runReads`, or in `watchReads` when it
  follows the writes (`lib/struct/external/backgroundReads.dart`). Code that only needs to know that something changed
  listens to `tableUpdates`.
- A chart sits in a `RepaintBoundary`. Without one, each number that counts up on the page paints the chart again in every
  frame.

`test/large_data_pages_test.dart`, `test/large_data_external_pages_test.dart` and `test/large_data_sheets_test.dart` open
the screens on such data. They fail when a screen builds rows far from the visible part, runs many queries, reads many
rows on the UI thread, loads the same data twice after one change, or builds most of its widgets again. A new screen with a
growing list is one more line there, and a new kind of row goes into `test/helpers/large_data.dart`. A screen that needs
more than the usual limits gets its own `ScreenLimits`, with the reason.

---

## 4. Navigation

- `InitialPageRouteNavigator` is a nested `Navigator(key: navigatorKey)`. It shows `FirstStartPage` until
  `hasOnboarded` is set, then `PageNavigationFramework`. On Android with Cashew installed, `FirstStartPage`
  opens on `MoveFromCashewPage`, a guide that imports Cashew's exported data file, and otherwise on
  `OnBoardingPage`, whose illustrations in `assets/landing/` come in a light and a dark version.
- Instructions that lead through another app or Android's settings show a picture of the screen, with the
  thing to tap highlighted. The pictures are widgets in `lib/widgets/guidePictures/`, built from the
  parts in `guidePictureParts.dart`, so they follow the theme, the language and the text size.
- `PageNavigationFramework` is a `FadeIndexedStack` of about 18 page slots:
  - 0 Home, 1 Transactions, 2 Budgets, 3 More
  - Subscriptions, Notifications, All Spending, Accounts, the edit lists, About
  - Goals, Upcoming/Overdue, Loans
- Users can reassign three of the bottom-bar tabs (`customNavBarShortcut0..2`). A sidebar replaces the bottom
  bar when the window is at least 700 px wide.
- `pushRoute` / `popRoute` (`lib/functions.dart`) wrap a custom `PageRouteBuilder`.
  `pageFramework.dart` and `popupFramework.dart` are the base page scaffold and bottom-sheet scaffold.
- A page that saves and then closes calls `popPage`, which closes that page and whatever opened above it, where `popRoute`
  closes the top route. The pages that save transactions take no taps while they save
  (`lib/widgets/util/savesOnce.dart`).
- In Cashcaval the More page can be reordered and its entries hidden (`morePageOrder`,
  `lib/struct/morePageEntries.dart`). Bill Splitter and Activity Log start hidden there, because the settings have them
  too. A left-handed mode moves the add button and the bars (`leftHandedFAB`, `leftHandedNavbar`, `leftHandedTabBar`),
  and Android can show a floating tab bar.

### App links and automation entry points

| Entry | 5.4.3 | Cashcaval |
|---|---|---|
| Domain | `https://cashewapp.web.app/…` | `https://cashcaval.cvjd.me/…`, verified as Android App Links with Cashcaval's own `assetlinks.json` ([google-cloud-setup.md §5](google-cloud-setup.md#5-app-links-assetlinksjson)) |
| `/addTransaction?…` | Creates the transaction immediately (`methodAdded = appLink`) | Same |
| `/addTransactionRoute?…` | Opens the add page pre-filled | Same, also as `/addTransactionPage` |
| Query params | `amount` (positive means income), `title`/`name`, `note(s)`, `date`/`dateCreated`, `category(Pk)`, `subcategory(Pk)`, `account`/`wallet(Pk)`, `JSON={"transactions":[…]}` | Adds `FallbackCategory`, `budget`, `goal`, `prompt=false`, `categoryPolarity`, `subcategory=none\|-` |
| More routes | — | `/addTransferRoute`, `/correctTotalBalance(Route)`, `/budgetPage`, `/searchTransactionsPage`, `/upcomingOverdueTransactionsPage`, `/allSpendingPage`, `/addBudgetPage`, `/notificationSettingsPage`, `/transactionPage`, `/walletPage` (`lib/struct/appLinkRoutes.dart`) |
| Broadcast intent | — | `me.cvjd.cashcaval.UriReceiver` (**exported**): an intent with extra `uri`, or data, is queued and handled in the background. Only `addTransaction` and `correctTotalBalance`, and only while the Automation Apps setting is on |
| Quick actions | `addTransaction`, `transferTransaction`, `openBudget-<pk>` | Same |
| Android's share menu | — | Statements, receipts and photos: PDF, CSV, Excel and image files ([features/share-target.md](features/share-target.md)) |
| Home widgets | Plus, Transfer, Net Worth, Net Worth Plus | Adds Shortcuts, Net Worth Wide, Accounts List, Income/Expense, Budget, Budget Square Compact (with a configure activity) |

The routes and parameters are listed in [automation-links.md](automation-links.md). The web app
serves the same links under `/app/`.

---

## 5. Source layout

| Folder / file | Role |
|---|---|
| `lib/main.dart` | Entry point, including the background entry point |
| `lib/colors.dart` | Themes, `AppColors` extension, `HexColor` |
| `lib/functions.dart` | Money/date formatting, routing helpers, `getPlatform()`, `openUrl`, clipboard |
| `lib/database/` | drift `tables.dart` (+ `.g.dart`), `externalTables.dart` and its DAO, `schema_versions.dart`, `cashewSchemaV49.dart` (Cashew's v49 tables for Export to Cashew), `platform/{native,web,shared}.dart`, default data, demo data |
| `lib/struct/` | Non-UI logic: settings, defaults, currency/exchange rates (with dated rates), languages, notifications, biometrics, quick actions, Drive sync and backups, attachments, recurrence, icons, logging, app links and the automation receiver, composites, links, rename rules, tags and people, secrets |
| `lib/struct/files/` | Attachments and statement files: their keys, links and paths, the files kept on the device, the uploads that wait, opening and copying them ([features/storage.md §8](features/storage.md#8-backups-and-files)) |
| `lib/struct/sharedFiles/` | Files shared from other apps: what each one is, where it goes and when it opens |
| `lib/struct/external/` | External accounts: statement import (CSV, XLSX, PDF), notification sources and templates, Enable Banking (`enableBanking/`), the app scan (`scan/`), per-bank statement parsers (`issuers/`), the merge and matching engine, the review queue |
| `lib/struct/ai/` | The clients of Gemini and OpenRouter, requests, retries, settings and prompts (the built-in system prompts and the user's own), used only on request with the user's own key, and by the category suggestions once they are turned on |
| `lib/struct/diagnostics/` | The encrypted files a user can send to the developers ([diagnostics.md](diagnostics.md)) |
| `lib/widgets/` | Reusable UI: page/popup frameworks, transaction rows, CSV and DB import/export, Export to Cashew, account and backup UI, app links, widget launch, notification settings, feedback sheet |
| `lib/pages/` | Screens (below); `pages/external/` and `pages/renameRules/` hold the external-account and rename-rule screens, `pages/settingsSearch/` the search on the More page and in the settings |
| `lib/modified/` | Forked Flutter widgets |
| `packages/` | Vendored and modified `sliding_sheet-0.5.2`, `implicitly_animated_reorderable_list-0.4.2` |
| `assets/` | Category icons, fonts, translations (`translations.csv` plus generated JSON), static currency/language JSON |
| `drift_schemas/` | drift schema dumps v33–v49 and v1000 onwards, for migration tests |
| `test/` | Unit and widget tests, with Cashew schema fixtures in `test/fixtures/` |

### Search and typed text

Every search ignores case and diacritics, and matches the typed text character by character, so `%` and `_`
have no special meaning. Spaces around the typed text don't count. `SearchQuery`
(`lib/struct/textSearch.dart`) decides whether a text matches. A search in the database uses the same code
through the SQL functions `search_matches` and `search_fold` (`lib/database/searchFunctions.dart`), because
SQLite's `LIKE` and `NOCASE` know only the letters A to Z. `constructDb` registers the functions on every
connection. A test that searches a database of its own passes `setup: registerSearchFunctions` to its
`NativeDatabase`.

The search on the More page and in the settings (§3) folds texts with `foldForSearch` too, but it compares them word by
word: the typed words match in any order, and punctuation only separates words (`lib/struct/settingsSearch.dart`).

`foldForSearch` folds the letters that Unicode writes as a base letter with marks, in the Latin, Greek and
Cyrillic alphabets, and a few more such as `ß`. It builds on `foldDiacritics` (`lib/struct/merchantNames.dart`),
which folds only the letters of European languages in Latin script. The merchant keys that are stored depend on
that one, so letters that only searches need go into `foldForSearch`.

What the app looks up by itself keeps names apart that differ only in diacritics: the names in app links and
imports, and the check whether an associated title exists already.

Text that the user types is stored without the whitespace around it. The functions that save a row
(`createOrUpdate…` in `tables.dart`, `saveComposite`) trim it, and the add pages take a name of spaces for no
name. A link in a note counts as one only once whitespace follows it, so `withSpaceAfterLastLink`
(`lib/functions.dart`) gives a note that ends in a link its space back in the text field and in Export to
Cashew.

Main pages: Home (with about 15 optional sections), Transactions list and search, Add/Edit Transaction
(the largest file), Budgets list, detail, history, add and limits; Goals and Loans; Accounts and the
All-Spending summary; Categories and Associated Titles; Subscriptions; Upcoming/Overdue; Settings (More);
Notifications; Edit Home; Accounts & Backup; Exchange Rates; About; Debug; Activity log; Onboarding;
Bill Splitter. 5.4.3 also has Premium, Auto-transactions (e-mail and notification, debug-only) and the
scanner-template editor; Cashcaval edits notification templates in its external-account screens.

Cashcaval adds, among others: Tags, People, Calendar, Pinned Transactions, Transfer Balance and Correct Balance
pages, Add Transaction Steps (input prompts), composite transactions with receipt review, external
accounts with their review queue, merchant and item rename rules, AI settings with editable prompts, and Prompt
Preview. [features/README.md](features/README.md) lists the documents of these features.

---

## 6. Platform integrations

| Area | 5.4.3 | Cashcaval |
|---|---|---|
| Local notifications | `flutter_local_notifications`. Daily reminder (14 days pre-scheduled, three reminder modes) and upcoming-transaction reminders; payloads `addTransaction`, `upcomingTransaction` | Same plugin. A native check tells Dart which scheduled alarms still exist, so Cashcaval skips scheduling them again. The reminders of scheduled transactions follow every change to the transactions (`watchUpcomingNotifications`), so code that writes one doesn't think of them |
| Biometric lock | `local_auth`, whole-app gate, `requireAuth` | `requireAuth` turns the lock on and `authType` picks when it asks: on launch, or also after one or five minutes away |
| Purchases | `in_app_purchase`. Pro = `purchaseID != null`. Unlocks multiple budgets, multiple goals/loans, past budget periods | None. Cashcaval has no Pro tier |
| Notification listener | Plugin `notification_listener_service`, debug-only | Cashcaval's own `NotificationListenerService`. It keeps the notifications of the apps the user allows, which feed external accounts through notification templates. Cashew's scanner templates are converted to them |
| App scan | — | An accessibility service (`CashcavalScanService`) reads the transaction list of the bank app the user picks, only while the user runs a scan |
| E-mail parsing | Gmail API, debug-only | Removed. Cashcaval requests no Gmail scope |
| Shared budgets | Firestore, debug-only | Removed with Firebase (the columns remain in the schema) |
| Background work | — | A worker runs queued notifications and bank fetches while Cashcaval is closed |
| Widgets | `home_widget`, 4 providers | 10 providers, a budget picker activity, configurable widgets |
| CSV | Import with header detection, Mint-style debit/credit, Google Sheet URL; export of paid transactions (15 columns) | Adds date-format detection and checking, and composite columns in Cashcaval's own export. Statement upload reads CSV, XLSX and PDF |
| Translations | `translations.csv` → `generate-translations.py` (pulls the upstream Google Sheet) → `generated/<lang>.json`; easy_localization | 49 locales. `assets/translations/translations.csv` in the repository is the source; `generate-translations.py` writes the JSON from it and pulls nothing |
| Scrolling screenshots | None. Android 12+ offers no "Capture more" | The frontmost list answers Android's scroll capture (see below) |

### Processes on Android

Android never ends a process while it has an accessibility service or a notification listener bound in it, and it keeps
both bound for as long as the user leaves them on. The two services therefore run in a process of their own, `:services`
(`AndroidManifest.xml`), which holds no Flutter and takes a few megabytes. The app's own process can then go when the
phone needs memory. With both services off, `:services` never starts.

The code in `:services` shares nothing in memory with the rest: `CashcavalNotificationListener`,
`CashcavalScanService`, `ScanControlService` and what they call. A static field or a `SharedPreferences` file that both
processes use would silently hold two different states. They work together in four ways:

- **Files.** Notifications wait in the files of `NotificationStore.kt`, which both processes change. A change reads the
  file, changes it and replaces it in one step, under a lock that the kernel takes back from a process that ends
  (`ProcessLock.kt`). A process that ends at any point leaves the state before or after its change. Waiting for the
  lock has an end, because Android can freeze the app's process while it holds it. The listener tries again later, with
  everything behind the notification that waits.
- **A call to the app.** After a new notification, the listener sends a broadcast to `NotificationQueueReceiver`, which
  starts the app's process when needed and confirms once a WorkManager job is stored
  (`NotificationIntake.kt`). An unconfirmed call is repeated.
- **A restart.** Android restarts a service whose process has ended, but it waits longer each time, up to hours. It starts
  both at once when their process runs for another reason, so the app starts that process whenever it opens or runs a job
  (`ServicesProcess.kt`), unless both services are off.
- **A scan's line.** While a scan runs, the two processes are bound to each other
  (`ScanLink.kt`). That keeps the app's process from being cleared or frozen behind the bank's app, brings the screens over
  whole and in their order, and tells each side when the other one ends.

While the scan service is the only accessibility service that is on, Flutter's accessibility tree stays off
(`AccessibilityTree.kt`). Flutter would otherwise build the tree and send its changes to Android with every frame, though
the scan service reads only other apps. With any other service on, the tree is there. A lookup of texts with `uiautomator`
finds none while only the scan service is on.

With another service on, Flutter would still update the tree after every frame, which takes the UI thread longer than the
frame itself while a list scrolls. Unless a screen reader is on, the app leaves 100 ms between two updates
(`struct/accessibilityTreePace.dart`). A list keeps the tree small as well: a row is one stop for a screen reader, and the
button on it another (`test/row_semantics_test.dart`).

An activity in a third process, `:restart`, restarts the app after its data was replaced
([features/backup-and-sync.md §4.8](features/backup-and-sync.md)).

The tests of the native code run on the computer, with `gradlew :app:testDebugUnitTest` in `budget/android/`. The ones
that kill real processes need Linux, and CI runs them.

### Scrolling screenshots

Android's scrolling screenshot ("Capture more", Android 12 and later) looks for a scrolling view in the
window. Flutter draws the whole UI into one surface and its embedding has no scroll capture support,
so the system finds none. Cashcaval sets a `ScrollCaptureCallback` on the FlutterView
(`ScrollCapture.kt`, attached in `MainActivity.onResume`), which asks Dart over the
`me.cvjd.cashcaval/scrollCapture` channel (`lib/struct/scrollCapture.dart`):

- **search**: Dart hit-tests the middle of the screen and takes the innermost tall vertical
  `Scrollable` there that can scroll. For a `NestedScrollView`, such as Transactions or an account's
  page, that is the inner list, and the outer and inner positions are driven as one offset. The
  scroll bounds leave out the status bar and the bottom padding, which covers the navigation bar
  and the gesture bar. With no such list, Dart returns null, and the system offers no "Capture more".
- **start**: Dart remembers the offset. `scrollCaptureActive` turns true, which hides the floating
  buttons (`HiddenDuringScrollCapture` in `PageFramework` and the navigation framework) and makes the
  scrollbar thumb clear, so they don't repeat down the long image.
- **image request**: the system asks for a band of content, relative to the bounds at the start
  offset. Content scrolls by exactly the change of the offset, so each row keeps one coordinate.
  Pinned app bars, the month selector and sticky date headers stay in place instead. Dart measures
  where they end from the first visible sliver that scrolls freely: its `constraints.overlap` says
  how far pinned slivers and its sticky header paint over it. Dart scrolls the band's top just below
  that, measures again, and returns the part of the band that shows, with the view row it starts
  at. At offset 0 every header is where it was laid out, so the top of the page comes out whole.
  Kotlin copies those rows with `PixelCopy` from the `FlutterSurfaceView` (a copy of the window
  leaves the SurfaceView out) and draws them into the session's surface with a `HardwareRenderer`.
- **end**: Dart scrolls back and shows the buttons again. A capture that Android stops calling ends
  by itself after ten seconds.

Rows above can change height in the middle of a capture. On Home, a banner that scrolled away is
built again on the way back up and reloads its data. Dart notes where the list rows on screen fall
after each band. Before the next band, it checks the row nearest to it and moves the band coordinates
by however far that row moved, so the new band lines up with the last one. It uses only rows on
screen, because a sticky header lays out the rows below the viewport one header too high.

After a scroll, Dart answers only after two more frames, since the engine starts a frame only while
fewer than two earlier frames wait for the raster thread. By then the requested scroll position is
on the surface that `PixelCopy` reads. A band that needs no scroll, such as one Android asks for a
second time, is answered at once, and Kotlin draws its last copy again. On the API 37 emulator, the screenshot UI dismissed itself about
six seconds after "Capture more" was tapped, which cancels a capture still running. A debug build there
captures Transactions from the middle of its list in about four seconds.

The copy relies on Flutter drawing into the `FlutterSurfaceView`'s own surface. Flutter's
SurfaceControl swapchain (`enable-hcpp-and-surface-control`) draws into a layer of its own instead,
which `PixelCopy` doesn't see. It is off by default, and Cashcaval leaves it off.

---

### Files saved for the user

Every file that Cashcaval saves for the user asks for its folder first: exports, downloaded backups, the CSV template, logs,
diagnostics files and attachments that no other app opens. The sheet that confirms it has a `FolderField`
(`lib/widgets/folderField.dart`), which starts with Downloads each time. A tap opens Android's own folder picker. A file
that a single tap saves gets such a sheet from `askToSaveFile`.

Without a file permission, Android 10 and later let an app write to few folders by their path, and never to an SD card or a
cloud folder. So `lib/struct/userFolders.dart` leaves the writing to `UserFolders.kt`:

- **Downloads** is written through the media store. It finds the folder of the phone's current user, who may not be the
  owner. On Android 9 and older, Downloads needs a permission that Cashcaval doesn't ask for, so the field starts empty.
- **A picked folder** is written through the access that the picker grants for it. It lasts for this one file. Android's
  picker refuses the root of the storage and Downloads itself, so the field has a button that goes back to Downloads.

Android numbers the file when the folder already has one of that name, and the message after saving gives the real name.
When a folder can't be written, `saveFile` says so and asks for another one. The web app hands the file to the browser, and
iOS opens the share sheet, so neither shows the field.

## 7. Building from the 5.4.3 source

Building the 5.4.3 source today runs into these problems. Cashcaval's changes for each:

| Problem in 5.4.3 | Cashcaval |
|---|---|
| Old Android toolchain: AGP 7.3.1, Gradle 7.5, Kotlin 1.9.0, `jcenter()`, imperative `apply from: flutter.gradle`, `compileSdk`/`targetSdk` 34 | AGP 9.3.1, Gradle 9.5.0, Kotlin 2.4.20, declarative plugins, target API 37 (minimum 24). See the repository README for the toolchain |
| `intl: ^0.18.1` conflicts with current `flutter_localizations` | `intl: ^0.20` |
| Firebase and Google OAuth are bound to the upstream project `budget-app-flutter` and its signing SHA-1s | No Firebase. Google sign-in uses Cashcaval's own Cloud project ([google-cloud-setup.md](google-cloud-setup.md)) |
| No `key.properties` / keystore, so only debug builds work | Release builds read `android/key.properties` (git-ignored); the deploy workflow writes it from repository secrets |
| Git dependencies (`file_picker` fork, `reorderable_grid_view`) resolve against third-party repos | Both come from pub.dev |
| The App Links domain and iOS associated domains point at `cashewapp.web.app` | `cashcaval.cvjd.me` |
| No tests to speak of: `test/widget_test.dart` is the stock template with its body commented out | Unit and widget tests in `test/`, run by CI on pushes to `main` and on pull requests |
| The only CI workflow is Firebase Hosting boilerplate and would fail | `.github/workflows/ci.yml` (analyze and test), `server.yml` (server tests and image checks), `deploy-site.yml` (site, server, web build and APK; [google-cloud-setup.md §6](google-cloud-setup.md#deployment-from-github)) and `gradle-cache.yml` (the release build's Gradle cache) |
