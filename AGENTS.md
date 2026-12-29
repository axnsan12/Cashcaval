# Working on Cashcaval

This file tells coding agents how changes are made in this repository. The [README](README.md)
covers the toolchain and the build. [docs/](docs/) covers the architecture, the storage format and
Cashcaval's own features.

Cashcaval is released and in use. The work is ongoing development: bug fixes, small improvements, and
now and then a larger feature. People keep their real finances in the app, so every change has to work
with the data, settings, backups and synced devices that already exist.

Read what the change touches:

- [docs/architecture.md](docs/architecture.md): how the app is put together, and where things are.
- [docs/features/](docs/features/README.md): how each of Cashcaval's own features works, and why. Read a
  feature's document before changing the feature. The README there has the UI quality bar.
- [docs/storage-format.md](docs/storage-format.md): before touching the database, settings, backups or
  sync.
- [docs/agents/public-text.md](docs/agents/public-text.md): before writing text for the site, a store
  description, a presentation, a guide or the changelog.

The Flutter app is in `budget/`. Run `flutter` and `dart` commands there.

Keep setup that belongs to one machine, such as device names, dataset paths and test accounts, in
an untracked local file. This file holds only what applies to everyone.

## 1. How a change is made

1. **Understand it.** Read the code the change touches, and the feature's document when there is one.
   Reproduce a bug before fixing it.
2. **Branch from `main`.** One change per pull request, big or small. Something unrelated that turns up on
   the way gets its own pull request, or a mention in the report.
3. **Write the code** (§2), with tests (§3).
4. **Run it** on the web build first and on the Android emulator last (§5), and check the screens
   against the UI quality bar in `docs/features/README.md`. A change to docs, tests or CI alone skips
   this step.
5. **Take a screenshot set** of every visible change (§6).
6. **Update the docs** that the change makes wrong, and the changelog (§2), in the same pull request.
7. **Open the pull request** (§7) and keep CI green. The maintainer merges.

### What each kind of change needs

- **A bug fix** fixes the cause, not only the symptom, and comes with a test that fails without it. Look
  for the same mistake in similar code. When the bug may have left wrong data behind, say in the pull
  request what happens to that data.
- **A small change**, such as a new option, a reworked row or a clearer message, needs no document of its
  own. When a feature's document describes what changes, update it.
- **A large feature** adds several screens, new tables or an outside service, or takes more than one pull
  request. Write its document first, with mockups of the new screens
  ([docs/features/README.md](docs/features/README.md#documenting-a-new-feature)), and agree on it with the
  maintainer before writing the code. Split it into pull requests that each leave `main` ready to
  release.
- **Maintenance**, such as a dependency update, a refactor or a CI change, keeps the app's behaviour as it
  is. Keep it apart from changes that don't.

When it isn't clear how large a change should be, do the small version and say what the larger one would
add.

### Pull requests that build on each other

Most pull requests branch from `main` and merge on their own. Stack them only when a change needs code
from one that isn't merged yet, or when the maintainer wants several changes to land together. In a stack,
each chunk of the work gets a child session of its own, not a subagent, and that session opens one pull
request for all of it. Read
[docs/agents/stacked-prs.md](docs/agents/stacked-prs.md) before starting a stack, writing a step of one,
changing a pull request in one, or merging one.

## 2. Code

- Put new features in their own files and folders, such as `lib/struct/external/` and
  `lib/pages/external/`. Keep edits to inherited files small and focused.
- Build screens from the app's existing widgets: the page and popup frameworks, buttons, pickers and
  transaction rows. A new screen should look like the rest of the app, not like the mockup kit.
- Keep the analyzer free of new warnings and infos. CI fails on errors only, because the inherited code
  still carries warnings.

### Text in the app

These rules cover all the text on a screen: titles, subtitles, buttons, chips, hints and messages.

- State facts as short labels and values, not as sentences: "Confidence 95%", not "Gemini is 95% sure of
  the match." A subtitle with several facts separates them with dots: "3 rows · since May 2".
- Don't repeat the same sentence on every item of a list. A secondary value, such as a confidence, goes in
  small text at the edge of the card, usually the top right corner.
- Leave out what the screen already shows, such as in another row, an icon, a colour or greyed text. Don't
  add text that explains how a feature works when a user can do without it.
- Keep the tone matter-of-fact, not conversational: "As of 14:05", not "This is the balance you read at
  14:05."
- Keep button labels to a few words, without account names or other text of unpredictable length.
- Where a user needs an explanation to decide, such as before data is sent or replaced, write one plain
  sentence that states the consequence: "Existing transactions will not be deleted."

### Comments

- Comments describe the code as it stands. Leave out its history: no "used to", "previously" or
  "the old implementation", and no measurements from the change that introduced them. Rationale for
  why the code is shaped this way is welcome.
- Write plain, direct sentences. Lead with a verb or a clear subject ("Requests a name index...",
  "Returns the first entry..."), and name the trigger ("on the first lookup", "after a complete
  iteration"). Split long chains of clauses into separate sentences.

### Commits

- Each commit is one logical change that builds and passes the tests. Fold fix-ups into the commit
  they fix before the pull request is reviewed.
- The message is a subject line, plus one to three sentences of body only when the change needs
  explaining. Keep longer write-ups for large changes.
- Name the screen ID (EA-12) or the part (EA5) when the change is about something that a feature's document
  names.

### Changelog

The About page's changelog (`lib/widgets/cashcavalChangelog.dart`) has one section per version, newest
first, with one card per feature. It is edited by hand. Its last section lists what Cashcaval up to 7.1.0
adds and changes compared with Cashew 6.8.4, then what it leaves out.

- A pull request that adds or changes a feature in a way a user can see adds a card to
  `nextVersionChanges` in the same pull request. The release moves those cards to a section of their
  own (§8).
- A pull request that changes something whose card is still in `nextVersionChanges` updates that card
  instead of adding one. The cards of released versions stay as they are.
- `changelog-left-out` is the exception, because it describes the app as it stands. When Cashcaval stops
  leaving a feature out, take the feature off that description and add a card to `nextVersionChanges`.
- A card is an icon, a title key and a one-line description key, written for a user rather than a
  developer. Add both keys to `translations.csv` with English and Romanian (see Translations).
- Fixes, refactors and wording changes get no card.
- Leave `lib/widgets/showChangelog.dart` alone. It is Cashew's per-version popup, and it holds
  Cashew's history.

### Docs

- Docs describe the app as it is. Change them in the pull request that makes them wrong, and leave the
  history to git.
- Write docs in a neutral third person. User stories say "A user…", and decisions belong to the project.
- Code and tests cite sections (§5.4), screen IDs (EA-12) and parts (EA5) of the feature documents. Add new
  ones at the end of their list, and don't renumber the existing ones.
- Cashew 6.x is closed source. Describe its behaviour only as seen in the app and in its backup
  files.

## 3. Tests

Before a push, run the analyzer and the tests for the change, unless it changes only Markdown files:

```
flutter analyze --no-fatal-infos --no-fatal-warnings
flutter test -j 4 <test files>
```

- The tests for a change are the new and changed test files, and those of the code that it touches. The
  full suite is CI's job: it runs on every pull request. Never run it locally, not for a stack either.
- Every behaviour change and every layout change gets a test wherever one is possible. A bug fix gets a
  test that fails without it. For a layout fix, write a widget test that checks positions or overflow.
- Pump layout tests at text scale 1.0 and at a larger one, such as 1.3 or 1.5, on a 360 dp wide
  screen.
- Shared helpers are in `test/helpers/`. `widget_harness.dart` has `loadTestSettings`,
  `EnglishTranslations`, `loadAppFonts` and `dismissSnackbars`. The page harnesses
  (`external_pages_harness.dart`, `review_harness.dart`, `statement_harness.dart`) open whole screens
  on a test database, and `sync_harness.dart` simulates several devices syncing through one remote.
  Fakes for Drive, PDF reading and secure storage are in `test/fakes/`.
- CI runs the test files in four jobs of similar length. `scripts/split_tests.py` estimates each file's
  time from its content, so a new test file needs no entry anywhere. A file that takes much longer than
  the others holds up its whole job, so split it by topic.
- Run calls that write settings or do real I/O, such as sign-in, inside `tester.runAsync`. Under fake
  async they hang.
- Never sleep in wall time to let a timer run out, such as a snackbar's timeout or a debounce. Cancel
  the timer, or advance fake time with `tester.pump(duration)`. A snackbar opened inside `runAsync`
  times out on a real timer, so end such a test with `dismissSnackbars` from `widget_harness.dart`.
- Let a page settle with `settle(tester)` from `settle_io.dart`, which drains the test's event queue
  between frames and never sleeps. Don't write a settle loop of your own.
- To wait for real I/O, poll for its result with `settleIo(tester, until: ...)` from
  `settle_io.dart`, which stops as soon as the condition holds. Outside a widget test, and inside
  `runAsync`, use `waitUntil(...)` from the same file.
- A test has to pass on a very fast machine and on a very slow, busy one:
  - Never expect work to finish within a time, and never give up on a result after a few seconds or
    rounds. `dart_test.yaml` ends a test that hangs, after ten minutes.
  - The times of a row, such as `dateCreated`, `firstSeen` and `dateTimeModified`, are stored in whole seconds.
    A test that compares such a time before and after a write, or goes by an order that comes from it, calls
    `letTimePass(...)` from `passing_time.dart` between the writes. Which change wins a sync goes by row versions
    and needs no call. Don't wait for the clock.
- Open a database file of a test with `throwawayDatabase(file)` from `throwaway_database.dart`. It
  keeps SQLite's journal in memory, because a virus scanner makes every write to disk slow.
- The native Android code has its own tests in `budget/android/app/src/test/`. Run them with
  `gradlew :app:testDebugUnitTest` in `budget/android/`. The ones that start and kill processes run on Linux only, as in CI.
- Build fixtures from invented data. Never base a test on a real statement, receipt, backup or bank
  response.

## 4. Database, backups and translations

### Schema changes

1. Change the tables in `lib/database/` and add the next schema version after the last one in
   `docs/storage-format.md` §2.5. Never change the migration of a version that was released: add a new
   version instead. Making such a step safe to run twice is allowed, when its result stays the same.
2. Write the migration in `tables.dart`. Make each step safe to run twice, because an upgrade that is cut
   off starts over: add columns with `_addColumnOnce`. Enums are stored by index, so new values go at
   the end. That includes `DeleteLogType` and `UpdateLogType`.
3. Regenerate:

   ```
   dart run build_runner build --delete-conflicting-outputs
   dart run drift_dev schema dump lib/database/tables.dart drift_schemas/drift_schema_v<version>.json
   dart run drift_dev schema steps drift_schemas/ lib/database/schema_versions.dart
   dart run drift_dev schema generate drift_schemas/ test/generated_migrations/
   ```

4. Add a migration test, and register new synced tables for sync (`struct/sharedSync.dart`).
5. Cover new tables and columns in the round-trip and Export to Cashew tests. Cashew must still
   import what Export to Cashew writes (schema v49).
6. Update the version table in `docs/storage-format.md` §2.5.

### Translations

- `budget/assets/translations/translations.csv` is the source. Run `python generate-translations.py`
  in that folder to write `generated/<lang>.json`, and commit both.
- Every new key carries English and Romanian.

## 5. Running the app

Check a change on the web build first and on the Android emulator last. Web builds run side by side,
one per session, while the emulators are shared. The ports, emulator names and test account of one
machine are kept in local notes outside the repository, not here.

### Building on a shared machine

Several sessions build and test on one machine at once, so its processors are the bottleneck.

- Run `flutter pub get` without `--offline`. All checkouts share one pub cache, so it downloads only what
  is new. Offline, pub lists that whole cache once for every package, which takes minutes in a fresh
  checkout.
- Build for the web with `--no-wasm-dry-run`. The dry run compiles the app a second time, only to report
  whether it could run as WebAssembly.
- Build a debug APK for the emulator with `--target-platform android-x64`. Without it, the APK holds every
  processor type.
- Run a few test files with `-j 4`. By default, one run takes half of the processors.
- Send builds and test runs, short ones too, through the machine's job queue when the local notes name
  one.
- Put `org.gradle.caching=true` in the user's `~/.gradle/gradle.properties`, so that all checkouts share
  the outputs of Gradle's tasks.

### Web build

- The main web port is the one the web OAuth client accepts, so Google sign-in, Drive and sync work
  only on it. One session serves on it at a time. Coordinate with the other sessions working on the
  repository before taking it, and free it when the check is done.
- Everything else, such as a first look at a change, runs on a random free port, so several sessions
  can test at once. Move to the main port only for what needs Google.
- Use a debug server, and keep it running while you work:
  `flutter run -d web-server --web-hostname localhost --web-port <port>`. After a change, press `R` in
  its terminal and reload the page. It recompiles only what changed, which takes about a second.
- Make a release build only for what a debug build can't show, such as performance. It takes minutes
  after every change: `flutter build web --release --no-wasm-dry-run`, then serve `build/web`.
- To drive it with a browser tool, first turn on Flutter's semantics tree with
  `document.querySelector('flt-semantics-placeholder').click()`. Then find and click elements by
  their accessibility reference rather than by coordinates.
- The browser tool can't see the native file dialog. Stub `HTMLInputElement.prototype.click` for file
  inputs, set the file on the input that stays in the page, then reload.
- A viewport 360 to 412 px wide gives phone-sized screenshots.

### Android emulator

- Use the emulator for what the web build can't show, such as Android-only features, notifications
  and the system file picker. Change its settings and data freely.
- At most two emulators run at once. Use one that is already running rather than starting another.
- The first emulator has Google Play services and is signed in to the test Google account. Use it
  for sign-in, Drive backups and sync. The second starts from an image without Play services. Use
  it for everything that doesn't need Google, and to see how the app behaves where Google isn't
  there.
- Two agents tapping on one emulator clash. Before installing or tapping, ask the other sessions
  working on the repository which emulator they are using, and tell them when you are done.
- Load the anonymized test dataset through Import & Export, never real data.
- When every DNS lookup in the emulator fails after the host's network changed, restart the emulator
  with `-dns-server` set to the host's current resolvers.
- Stop the app with `adb shell run-as me.cvjd.cashcaval kill -9 <pid>`. `am force-stop` and
  `am start -S` make Android 15 and later send `BOOT_COMPLETED` on the next start, and every
  notification is rescheduled then.
- To profile startup, use a `--profile` build with `atrace` and `am start ... --ez trace-systrace true`.
  On an x86_64 emulator the Dart CPU sampler shows only native frames.

### Physical phones

- A personal phone holds real data. Install on it or drive it with adb only when its owner says so
  for that occasion.
- Debug and release builds share the application id but not the signing key. Switching between them
  on one device needs an uninstall, which deletes the app's data: back it up to Drive first.

### Accounts and keys

- Test Google sign-in, Drive backups and sync with a dedicated test Google account, never a personal
  one. Agents may click through the account chooser and consent screens for that account. They never
  type a password or a second-factor code.
- Test Enable Banking with a sandbox application and its mock banks. The application must list
  `https://cashcaval.cvjd.me/eb/callback` as a redirect URL.
- The Gemini key is the user's own and lives in secure storage. Never print it or put it in a backup.
- Debug and profile builds take the test keys for AI from a JSON file outside the repository, with
  `GEMINI_TEST_KEY` and `OPENROUTER_TEST_KEY`: pass `--dart-define-from-file=<file>` to `flutter run` or
  `flutter build`. At the start, the app saves each key in secure storage, unless its provider already
  has one. The keys are readable in such a build, so never share or upload it. A check that needs an app
  without keys uses a build without the flag, on fresh data.

## 6. Screenshot sets

Every change a user can see gets a captioned screenshot set: a new screen, a reworked layout, a new
dialog, sheet or flow, or a layout fix. The set is as small as the change: a small fix needs only its
before and after, and a change to wording alone needs one shot or none. Give the page (see "The page")
to the user with the report on the change. The pull request description neither posts nor mentions the
set.

### What to capture

- Take the shots from the running app, on the emulator or the web build, after the change is final.
  When a shot predates a later commit, retake it or say so in its caption.
- On the web, take them from the running debug server (§5), not from a release build. Rebuild it
  incrementally after each change, for the "after" shots too.
- Follow the flow in order: where it starts, each state the change touches (empty, loading, filled,
  error), and the result.
- For a fix, show before and after: the same screen with the same data, without the fix and with it.
- When the layout could break, add one shot at text scale 1.3 or more, or at 360 dp width.
- Show only the test dataset or invented data. No real names, banks, account numbers, amounts or
  notifications.

### Captions

Each shot gets a number, a short title and one or two sentences under it:

- what the screen shows, and what to look at;
- the screen ID, when a feature's document has one, and where the screen departs from its mockup;
- any bug seen on the way that the change doesn't fix, and whether it was there before.

One caption for a whole batch isn't enough.

### The page

Put the set on one self-contained HTML page. Its lead line names the build, the device or viewport,
and the data. Below it come the screenshots in a grid, each with its caption under it.
`scripts/screenshot_sheet.py` builds the page from a JSON spec. It lists Pillow as its dependency, so
`uv run` installs it.

```json
{
  "title": "Bank source page (EA-21): renewal",
  "lead": "Emulator, debug build, sandbox application with mock data.",
  "shots": [
    {"file": "01-source-page.png", "title": "The bank source page",
     "caption": "Access end date, last and next update, and the balances the bank reports. Renew is the first action."},
    {"file": "02-renew-preselected.png", "title": "Renewing: accounts preselected",
     "caption": "A second login finds both accounts again, so both are already ticked. Matches EA-14."}
  ]
}
```

```
uv run scripts/screenshot_sheet.py <scratch>/shots/spec.json <scratch>/shots/index.html
```

Build the screenshots, the spec and the page in local scratch space, such as the session's scratchpad
directory. Don't publish them as an artifact or upload them anywhere, and keep them out of the
repository.

## 7. Pull requests

- The title says what the pull request delivers, because the release notes are made of the titles (§8).
- The description opens with what changes for a user and why, and the issue it closes ("Fixes #12") when
  there is one. For a bug, it gives the cause. A small change needs no more than that. A large one gets a
  short section per area, with bullets that name screens by their IDs.
- The description ends with a "Tests:" paragraph: the new tests, and what was checked by hand on the
  emulator and the web build. The full suite's result is on the pull request itself. List anything left
  undone or unchecked.
- Leave screenshots and screenshot sets out of the description: no images, links or mentions.
- Never post a claude.ai link to GitHub: not in a pull request, a comment, an issue, a commit message
  or a file.
- Keep CI green. A pull request that changes only `docs/` and Markdown files starts no CI run and needs
  no checks. For any other, watch the checks after each push with `gh pr checks <number> --watch` and
  fix what fails. Once every check has passed, the agent's work on the pull request is done. Don't turn
  on an app's automatic CI fixing or monitoring, such as Claude's Auto-fix, and don't offer it.
- Answer review comments with changes or a reason.
- Agents don't merge, don't push to `main` and don't push tags unless the maintainer asks.

## 8. Releases

1. Check that `nextVersionChanges` covers every user-visible change since the last release (see
   Changelog in §2), and that the English and Romanian texts read well. Open About › Changelog in the
   app to see it as a user does.
2. Bump `version:` in `budget/pubspec.yaml`. The build number after the `+` is
   major × 10000 + minor × 100 + patch, so 7.0.1 is `7.0.1+70001`. In the same commit, move the cards of
   `nextVersionChanges` to a new `CashcavalRelease` with that version, first in `cashcavalReleases`, and
   leave `nextVersionChanges` as `[]`. A release without cards gets no section.
3. Add `fastlane/metadata/android/en-US/changelogs/<build number>.txt` for the stores, with up to 500 characters. When a
   screen that the site or the stores show has changed, record it again ([showcase/README.md](showcase/README.md)).
4. Merge to `main`.
5. Push the tag `v<version>` on that commit.

The in-app changelog lists the features of each version for users. The release page lists every pull
request: GitHub generates its notes from the titles of the pull requests merged since the previous tag,
which is why a pull request's title says what it delivers (§7). The workflow leaves the repository
owner's name off those lines and keeps the names of other contributors.

The Deploy site workflow then builds the web app and the APK, checks the signing certificate,
publishes the GitHub release and pushes the images. The release's APK is named
`cashcaval-<version>.apk`, such as `cashcaval-7.0.1.apk`, after the version in `pubspec.yaml`
without its build number. A local `flutter build apk --release` keeps Flutter's own file name,
`app-release.apk`. It runs only for the repository owner, and it
refuses a tag that doesn't match the version, isn't on `main` or still has cards in
`nextVersionChanges`. Agents start it only when asked.

## 9. What never goes in the repository

Check the diff and the commit messages for these before every push:

- Secrets: `key.properties`, keystores, passwords, OAuth client secrets, API keys, Enable Banking keys
  and application IDs, tokens and session IDs.
- Personal data: real transactions, statements, receipts, backups, bank responses, notifications,
  account numbers, people's names, device details and local paths.
- Cashew 6.x code, or anything taken from its binaries.
- Details of the server's host beyond what `server/` contains: the provider, other sites on it,
  network names and host paths.
