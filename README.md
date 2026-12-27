# Cashcaval

Cashcaval is a budget and expense tracker for Android and the web. It is a fork of
[Cashew](https://github.com/jameskokoska/Cashew) by James Kokoska, based on Cashew 5.4.3, the latest
version published as source. Cashcaval is an independent project, not affiliated with or endorsed
by Cashew or its author.

- App id: `me.cvjd.cashcaval`
- Website: <https://cashcaval.cvjd.me>, with the web app at <https://cashcaval.cvjd.me/app/>
- Android APK: [Releases](https://github.com/axnsan12/Cashcaval/releases). Each tag `v<version>` on
  `main` publishes one, as `cashcaval-<version>.apk` ([docs/google-cloud-setup.md §6](docs/google-cloud-setup.md#deployment-from-github))
- License: GPL-3.0, the same as Cashew (see [LICENSE](LICENSE)); third-party assets are listed in
  [NOTICE.md](NOTICE.md)

Cashcaval reads and writes Cashew's backup format, so data moves between the two apps through an
exported backup file. On its first start next to an installed Cashew, Cashcaval walks the user
through exporting Cashew's data and imports it. Cashcaval has no Pro tier and no Firebase.

## Repository layout

| Path | What |
|---|---|
| `budget/` | The Flutter app (Dart package name `budget`, kept from upstream) |
| `docs/` | Architecture, storage format, Cashcaval's own features and setup notes |
| `server/cashcaval-site/` | The cashcaval.cvjd.me site image: home page, guides, privacy policy, FAQ, the web app at `/app/` and the APK |
| `server/cashcaval-server/` | Cashcaval's server behind `cashcaval.cvjd.me/api` (Dart): renews the web app's Google sign-in |
| `scripts/` | Helper scripts |
| `showcase/` | The invented data, the mock bank app and the scripts that make the pictures and animations of the site and the stores ([showcase/README.md](showcase/README.md)) |
| `fastlane/` | The store listing: texts, screenshots and graphics |

## Docs

| Document | Contents |
|---|---|
| [docs/architecture.md](docs/architecture.md) | How the app is put together |
| [docs/storage-format.md](docs/storage-format.md) | Database schema, settings JSON and backup files, including the Cashew backups Cashcaval imports and exports |
| [docs/google-cloud-setup.md](docs/google-cloud-setup.md) | Google Cloud project, OAuth clients and App Links setup |
| [docs/automation-links.md](docs/automation-links.md) | Cashcaval's app links and the automation receiver |
| [docs/diagnostics.md](docs/diagnostics.md) | The encrypted files a user can send to the developers, and how to decrypt them |
| [docs/features/README.md](docs/features/README.md) | How each of Cashcaval's own features works, with mockups, the UI quality bar and the decisions behind them |
| [AGENTS.md](AGENTS.md) | How changes are made in this repository |

## Building

Toolchain: Flutter 3.50.3 (Dart 3.14.3), JDK 17, Android SDK with platform 37 and NDK 30.0.16248370.
The Android build uses AGP 9.3.1, Kotlin 2.4.20 and Gradle 9.5.0, and targets API 37 (minimum API 24).

```
cd budget
flutter pub get
dart run build_runner build --delete-conflicting-outputs   # after changing drift tables
flutter build apk --debug
```

Release builds read `budget/android/key.properties` (git-ignored) with `storeFile`, `storePassword`,
`keyAlias` and `keyPassword`. Without it they fall back to the debug key.

Google sign-in uses the OAuth clients of Cashcaval's own Cloud project
([docs/google-cloud-setup.md](docs/google-cloud-setup.md)). The web client id is `googleWebClientId`
in `budget/lib/widgets/accountAndBackup.dart` and the `google-signin-client_id` meta tag in
`budget/web/index.html`. Google recognizes Android builds by package name and signing SHA-1, so a
build signed with another debug key needs its own Android client. The web client accepts
`http://localhost:8765`:

```
flutter run -d chrome --web-hostname localhost --web-port 8765
```

`flutter build web` writes the site to `budget/build/web`; the deployed site builds it with
`--base-href /app/` ([deploy-site.yml](.github/workflows/deploy-site.yml)). It needs no cross-origin isolation headers,
and those would break Google's sign-in popup. The server must send `sqlite3.wasm` as
`application/wasm`. That file comes from the
[sqlite3.dart releases](https://github.com/simolus3/sqlite3.dart/releases) and must match the
`sqlite3` version in `pubspec.lock`. The package lists the expected SHA-256 in
`lib/src/hook/asset_hashes.dart`.

## Upstream

The history starts with Cashew's public history up to its `main` branch at `9cfbe50c` (5.4.3). The
commits after it are Cashcaval's.
