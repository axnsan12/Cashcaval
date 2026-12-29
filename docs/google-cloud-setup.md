# Google Cloud setup for Cashcaval

This records how Cashcaval's Google Cloud project is configured: the project, the OAuth consent screen
(Google Auth Platform), every OAuth client, the signing keys and the App Links file. It holds no
secrets. OAuth client IDs are public by design. Client secrets, keystore passwords and key passwords
are never written here.

## 1. The project is permanent

| | |
|---|---|
| Project name | Cashcaval |
| Owner | The project owner's Google account |
| Organization | None ("No organization") |
| Billing | None. The Drive API and OAuth need no billing account |
| Enabled APIs | Google Drive API (`drive.googleapis.com`), Google Picker API (`picker.googleapis.com`). The web picker will also need a browser API key limited to the Picker API and to `cashcaval.cvjd.me` |

Google Drive's application data folder (`appDataFolder`) belongs to the Cloud project of the OAuth
client that wrote it. Every Cashcaval client (Android, web, iOS) must live in this one project, forever.
A client in any other project sees an empty app-data folder, so moving to a new project would hide
every user's cloud backups and sync database from the app ([storage-format.md §1](storage-format.md#1-where-everything-lives),
[§5.2](storage-format.md#52-web--app-sync)).

Consequences:

- Never delete the project. A deleted project can be restored only within 30 days.
- Give the owner's second Google account the Owner role (IAM), so losing one Google account does not
  lose the project.
- OAuth clients unused for six months are deleted automatically (Google sends a warning e-mail 30 days
  before, and a deleted client can be restored for about 30 days). Losing a client is recoverable: a
  new client in the same project sees the same app-data folder. Losing the project is not.

## 2. OAuth consent screen (Google Auth Platform)

Console: <https://console.cloud.google.com/auth/overview>, with the project selected

| Page | Setting | Value |
|---|---|---|
| Audience | User type | **External**. Not "Personal", which can never be changed to External |
| Audience | Publishing status | **In production** |
| Branding | App name | Cashcaval |
| Branding | User support e-mail | The owner's Gmail address |
| Branding | App logo | None. A logo on an External app in production triggers verification |
| Branding | Application home page | `https://cashcaval.cvjd.me/` |
| Branding | Privacy policy | `https://cashcaval.cvjd.me/policy.html` |
| Branding | Terms of service | `https://cashcaval.cvjd.me/policy.html#terms`. The privacy policy and the terms of use share one page |
| Branding | Authorized domains | `cvjd.me` |
| Branding | Developer contact | The owner's Gmail address |
| Data Access | Scopes | `openid`, `userinfo.email`, `userinfo.profile`, `drive.appdata`, `drive.file`. The console lists all five as non-sensitive |

Cashcaval requests no other scopes. Cashew's Gmail scopes (5.x, debug-only) are not carried over.

### Testing and production

- **Testing:** only listed test users (at most 100) can sign in. Every grant expires seven days after
  consent, because the Drive scopes are outside Google's name/e-mail/profile exemption. After a week
  the app gets an auth error on its next Drive call and must ask the user to sign in again.
- **Production** (Audience → Publish app): any Google account can sign in. With only non-sensitive
  scopes Google requires no scope verification, shows no "unverified app" screen and applies no
  100-user cap. Until **brand verification** passes, the consent screen shows the domain instead of
  the name "Cashcaval".
- **After publishing,** a grant that a user gave in Testing may have expired, because Google ends those
  after seven days, and publishing does not renew it. The first launch that finds the grant missing
  asks for **one** fresh consent through the Home banner, and later launches are silent. Nothing in the
  app or the Google Cloud project has to change for that.
- **Launches never show Google's UI.** On Android, Google's own lightweight sign-in opens an account
  sheet whenever it cannot select the account by itself, which is the prompt a user saw on every
  launch. Cashcaval's silent sign-in therefore does not call it: it restores the account stored by the
  last sign-in (`currentUserEmail`) and asks Google's authorization service for the scopes without a
  prompt. When the account or the grant is missing, the app records `googleSignInNeeded`, makes no
  further silent attempt and shows a banner on Home. One tap on the banner opens the account chooser
  and the consent screen, then syncs and backs up, and clears the state. When the user cancels that
  sign-in or refuses Drive access, the stored account and the banner stay. Only signing out forgets
  an account that was signed in.
- **An error from Google is not a missing grant.** Google answers a request without a grant with no
  token, but reports an error both for an account that it does not know and for a passing failure,
  such as Play services updating. The app then skips the sync and the backup of that launch and tries
  again on the next one. After three such launches in a row, counted in `googleSignInFailedLaunches`,
  it shows the same banner. A launch without a connection does not count, and a successful sign-in
  starts the count again.
- **Brand verification** (Branding → Verify branding) is automatic and usually takes minutes. A
  compliant result is valid for seven days. It requires:
  - `cvjd.me` verified in Google Search Console by this Google account (a DNS TXT record).
  - A public home page on `cashcaval.cvjd.me` that describes Cashcaval and links to the privacy policy, and
    that privacy policy at the URL above. The site image serves both as static pages, and the web
    app lives at `/app/` (§6).

## 3. OAuth clients

Console: <https://console.cloud.google.com/auth/clients>, with the project selected

| Name | Type | Settings |
|---|---|---|
| Cashcaval Android (debug) | Android | Package `me.cvjd.cashcaval`, debug SHA-1 (§4) |
| Cashcaval Android (release) | Android | Package `me.cvjd.cashcaval`, upload-key SHA-1 (§4) |
| Cashcaval Web | Web application | JavaScript origins `https://cashcaval.cvjd.me`, `http://localhost`, `http://localhost:8765`. No redirect URIs |

- The code holds the web client's ID (§7). Client IDs are public by design.
- Android clients have no secret. The app never sends their IDs. Google matches the calling app by
  package name and signing-certificate SHA-1, so each signing key needs its own Android client.
- The web client has a secret. Cashcaval's server (§6) uses it to exchange the web app's sign-in codes,
  and it lives only in the server's environment. Cloud Console shows a secret once, when it is
  added (Clients → Cashcaval Web → Add secret), and a client can hold two, so a new one can replace the
  old one without a gap.
- The web client ID also serves as `serverClientId` on Android and as `GIDServerClientID` on iOS (§7).
- Google Identity Services wants both `http://localhost` and `http://localhost:<port>` as origins for
  local development. The port is fixed at 8765 to match
  `flutter run -d chrome --web-hostname localhost --web-port 8765`. It stays clear of 5554–5585,
  which Android emulators take for their console and adb ports.
- A debug build signs with the machine's own `debug.keystore`. To build debug versions on a machine
  whose debug key is not the one in §4, add another Android client with that machine's debug SHA-1.

## 4. Signing keys and fingerprints

| Key | Keystore | Alias | SHA-1 | SHA-256 |
|---|---|---|---|---|
| Debug | `%USERPROFILE%\.android\debug.keystore` (Android SDK default, password `android`) | `androiddebugkey` | `3A:B0:0F:F7:0C:A0:D5:FB:B2:A9:E6:46:E5:BD:92:34:F7:04:2C:68` | `0B:5F:FF:2A:36:FC:87:7C:04:81:A6:41:EF:A3:73:3B:B3:AD:D3:A0:56:42:5F:DE:0A:D1:1B:DC:22:C4:D3:B5` |
| Release / upload | `cashcaval-upload.jks`, a keystore kept outside the repository (PKCS12, RSA 4096) | `upload` | `C7:13:D8:34:80:5B:B5:0F:15:2C:C1:EF:EF:6B:B3:AD:74:BA:E8:E9` | `0E:7F:72:D2:E1:F2:59:68:81:64:5A:BF:57:1A:9E:F1:21:CB:A3:D9:F1:07:18:EF:2F:61:60:30:90:32:63:41` |
| Play app signing | Held by Google once the app is on Play | — | Not yet | Not yet |

- The release keystore was created on 2026-12-21 and is valid until 2054-05-08:

  ```powershell
  keytool -genkeypair -v -keystore cashcaval-upload.jks -storetype PKCS12 -keyalg RSA -keysize 4096 -validity 10000 -alias upload -dname "CN=Cashcaval, O=cvjd.me"
  ```

  A PKCS12 store has one password for the store and the key. The password is kept in a password
  manager together with a backup of the `.jks` file. Losing the key means self-distributed builds
  can no longer be updated in place.
- Print fingerprints with
  `keytool -list -v -keystore <keystore> -alias <alias>`.
- **Play App Signing.** When the app is first uploaded to Play, Google signs the APKs users install
  with its own *app signing key*, and this keystore becomes the *upload key*. Then:
  1. Copy the app signing key's SHA-1 and SHA-256 from Play Console → Test and release → App
     integrity → App signing.
  2. Add an Android client `Cashcaval Android (Play)` with that SHA-1 (§3).
  3. Add its SHA-256 to `assetlinks.json` (§5).

  If Cashcaval is also distributed outside Play, Play Console can instead use this keystore as the app
  signing key ("Use a key from Java keystore"). Then Play installs and self-distributed installs
  share one signature and can update each other, and no extra client or fingerprint is needed. The
  choice is made once, at the first Play upload.

## 5. App Links: `assetlinks.json`

Served at `https://cashcaval.cvjd.me/.well-known/assetlinks.json` from
`server/cashcaval-site/content/well-known/assetlinks.json`, which the site image carries (§6):

```json
[
  {
    "relation": ["delegate_permission/common.handle_all_urls"],
    "target": {
      "namespace": "android_app",
      "package_name": "me.cvjd.cashcaval",
      "sha256_cert_fingerprints": [
        "0E:7F:72:D2:E1:F2:59:68:81:64:5A:BF:57:1A:9E:F1:21:CB:A3:D9:F1:07:18:EF:2F:61:60:30:90:32:63:41"
      ]
    }
  }
]
```

- The list holds the release key only. Append the Play app signing key's SHA-256 to
  `sha256_cert_fingerprints` once it exists. Add the debug SHA-256 only to test verified links in
  debug builds.
- Android requires the file to be served over HTTPS with `Content-Type: application/json`, with no
  redirects and no login.
- The app's intent filter (`android:autoVerify="true"`, scheme `https`, host `cashcaval.cvjd.me`) should
  list only the paths the app handles (for example `/addTransaction`), so the rest of the site still
  opens in the browser.
- Check verification on a device after installing a release build:

  ```powershell
  adb shell pm verify-app-links --re-verify me.cvjd.cashcaval
  ```

  ```powershell
  adb shell pm get-app-links me.cvjd.cashcaval
  ```

  Android 15+ picks up later changes to the file within about seven days. Android 14 and older
  re-check it only on install or update.
- Google's Digital Asset Links API reports whether the release key is linked:

  ```
  https://digitalassetlinks.googleapis.com/v1/assetlinks:check?source.web.site=https://cashcaval.cvjd.me&relation=delegate_permission/common.handle_all_urls&target.android_app.package_name=me.cvjd.cashcaval&target.android_app.certificate.sha256_fingerprint=<SHA-256>
  ```

## 6. Hosting and DNS

**DNS.** The records Cashcaval needs:

| Record | Type | Value |
|---|---|---|
| `cashcaval.cvjd.me` | CNAME | The host, proxied by Cloudflare |
| `cvjd.me` | TXT | `google-site-verification=…` (Search Console, §8) |

**Hosting.** Cloudflare's proxy stands in front of the site. It terminates the visitor's TLS, filters
attacks and forwards each request to the host over TLS, checking the host's certificate ("Full
(strict)"). The deploy workflow publishes two images to GitHub's container registry (GHCR): the site
and Cashcaval's server (below). The host runs both containers behind a reverse proxy that terminates
TLS with a Let's Encrypt certificate and redirects HTTP to HTTPS. The proxy takes the client's address
from Cloudflare's `CF-Connecting-IP` header, but only for requests from Cloudflare's address ranges,
and passes it to the site in `X-Real-IP`. The host pulls new images when the workflow publishes them.
The APK never reaches the host: the workflow publishes it as a GitHub release (below).

### The site image

`server/cashcaval-site/` in the repo builds the site's image, `ghcr.io/axnsan12/cashcaval-site`, a
package of the repository owner. The `Dockerfile` starts from `nginxinc/nginx-unprivileged:alpine`,
which runs nginx as an unprivileged user on port 8080, and adds `conf.d/default.conf` and
`content/`:

```
content/home/        the home page, policy.html, faq.html (with the guides), the styles, scripts, icons and media
content/eb/          the Enable Banking callback page
content/well-known/  assetlinks.json (§5)
content/app/         the Flutter web build, which the deploy workflow adds
content/download/    latest.json, which the deploy workflow adds
```

| Path | Answer |
|---|---|
| `/`, `/policy.html`, `/faq.html` | The pages in `home/`, with a Content-Security-Policy that allows requests to the site only. `policy.html` holds the privacy policy and the terms of use, under Cashew's name for that page. The OAuth consent screen links the home page and both parts of the policy (§2), and the app links the policy and the FAQ |
| `/privacy.html` | `301` to `/policy.html` |
| `/app/` | The web build, built with `--base-href /app/`, with `try_files` falling back to `/app/index.html` and `Cache-Control: no-cache`. `/app` redirects to `/app/` |
| `/download/latest.json` | The release of the last deploy (below): its version, tag, size, SHA-256 and commit, the APK's file name and URL, and the URL of its page on GitHub, with `Cache-Control: no-cache`. The home page shows them under its download button and points the button at that APK, whose name carries the version, so the page reads it from this file. Without the file the button leads to the page of the latest release |
| `/<route>` of an automation link | `302` to `/app/<route>` with the query, so a link opens the web app where Cashcaval isn't installed ([automation-links.md](automation-links.md)). The list matches `AppLinkRoute`, which `test/app_links_test.dart` checks |
| `/.well-known/assetlinks.json` | `well-known/assetlinks.json` as `application/json` (§5) |
| `/eb/callback` | `eb/callback/index.html` with `Cache-Control: no-store`, `Referrer-Policy: no-referrer` and a Content-Security-Policy that allows the page no requests |
| `/eb/ip` | The caller's public address as plain text with no trailing newline, taken from `X-Real-IP` (`$remote_addr` is the reverse proxy's address). `Cache-Control: no-store` |
| `/api/` | Cashcaval's server (below), at the host name `cashcaval-api`. 5 requests a second per client with bursts of 20, bodies up to 16 KB, no access log. nginx resolves that name when a request comes, so the site starts while the server is down and `/api/` answers `502` until it is up |

- **Redirects** carry only the path (`absolute_redirect off`). nginx would otherwise build them from
  its own scheme and port, `http` and 8080.
- **Callback page.** Enable Banking returns the user to
  `https://cashcaval.cvjd.me/eb/callback?code=…&state=…`, or with `error` and `error_description`
  instead of `code`. Cashcaval's App Link normally opens the app first. When a browser loads the page
  anyway, it shows "Back to Cashcaval", a link that carries the query unchanged, and asks the user to
  open Cashcaval on the phone where the bank connection started. With `error` it says that the bank
  login didn't finish. On Android the link is
  `intent://cashcaval.cvjd.me/eb/callback?…#Intent;scheme=https;package=me.cvjd.cashcaval;S.browser_fallback_url=…;end`:
  browsers don't reliably hand a link to the page's own URL to an app, and an intent that names the
  package also opens a build whose App Links aren't verified, such as a debug build. The page loads
  nothing from elsewhere and sends nothing anywhere.
- **IP echo.** Cashcaval reads `/eb/ip` for the `Psu-Ip-Address` header of fetches the user starts.
  Fetches without the PSU headers count as background fetches, which many banks limit to a few a
  day, and some banks require `Psu-Ip-Address` among them. A phone does not know its public address.
  Behind Cloudflare the address comes from `CF-Connecting-IP`, as above, so the echo shows the
  phone's address and not Cloudflare's.
- **Access logs.** The site's container logs no requests to `/eb/callback`, `/eb/ip` and `/api/`. The
  privacy policy states that the site keeps no log of the `/eb/` requests, so the reverse proxy in
  front of it must not log them either. Cloudflare handles them like every other request, as the
  privacy policy also says.
- **Web build.** Its output names (`main.dart.js`, `flutter_bootstrap.js`) carry no content hash, so
  it is served with `no-cache`: browsers revalidate each file and get `304 Not Modified` when it is
  unchanged. nginx sends `sqlite3.wasm` as `application/wasm`. The site sends no cross-origin
  isolation headers (COOP/COEP), which would break Google's sign-in popup. The web app reads
  automation links after its base path (`webBasePath()`). The OAuth web client lists origins only,
  so the path needs no change in Google Cloud.
- `server/cashcaval-site/test-image.sh IMAGE [--full] [--api API_IMAGE]` runs an image the way the
  host does (read-only, no capabilities) and checks every row of the table; `--full` also checks
  the web app and `latest.json`, and `--api` runs Cashcaval's server beside it and checks `/api/` through
  nginx.

### Cashcaval's server

`server/cashcaval-server/` is a small Dart program behind `cashcaval.cvjd.me/api`, built into its
own image, `ghcr.io/axnsan12/cashcaval-server`: one native binary with the Dart runtime's minimal
files (libc and the CA certificates) on `scratch`, about 11 MB, run as an unprivileged user. Its
routes:

| Route | What it does |
|---|---|
| `GET /api/health` | Answers `{"ok": true}`. The container's health check runs `cashcaval-server --health`, which asks it |
| `POST /api/auth/google/code` | Exchanges a code from Google's sign-in popup for tokens, with the web client's secret and the site's origin as `redirect_uri`. Answers with the access token, its lifetime and scopes, and `session` |
| `POST /api/auth/google/token` | Answers with a fresh access token from the browser's session |
| `POST /api/auth/google/signout` | Deletes the browser's session cookie |

**Why it exists.** In a browser, Google Identity Services gives an access token for about an hour
and no refresh token, and a new token needs a popup, which browsers allow only right after a tap.
The web app therefore lost Drive access an hour after each sign-in. Google gives refresh tokens only
through the authorization code flow, and redeeming a code needs the client secret, which must not
reach the browser.

**Sessions.** The refresh token goes back to the browser in the cookie `__Host-cashcaval-google`
(`Secure`, `HttpOnly`, `SameSite=Strict`, path `/`, 400 days, renewed with each token), encrypted
with AES-256-GCM under `CASHCAVAL_COOKIE_KEY`. The cookie also holds the Google account's id (`sub`, read
from Google's tokeninfo endpoint), so a sign-in with another account never renews the old one. The
server stores nothing: a lost cookie means signing in again, and a new `CASHCAVAL_COOKIE_KEY` signs every
browser out.

**Requests.** The auth routes answer only requests with the site's `Origin` and
`X-Requested-With: XmlHttpRequest`, which a page on another site cannot send, as Google's guide for
the popup code flow asks. Answers carry `Cache-Control: no-store`. The log has the method, the path,
the status and the time, and nothing from queries, headers or bodies.

**Refresh tokens.** Google issues one only when the user consents. A user who consented before
(through the browser token flow or on Android) gets none, and the server answers `session: false`.
The web app then offers once, in a dialog, to keep the browser signed in: it revokes the grant and
asks Google again, and the consent screen then yields a refresh token. A revocation removes the grant
for every client of the project, so Cashcaval on Android asks to sign in once more too. Sign-out on web
deletes the cookie and revokes nothing, for the same reason.

**Without the server**, for example the local web build on `localhost:8765`, `/api/health` doesn't
answer and the web app signs in with the browser token flow as before.

**Settings.** The server reads its settings from the environment. On the host they live in an env
file that only the account running the containers can read:

| Variable | Value |
|---|---|
| `CASHCAVAL_GOOGLE_CLIENT_ID` | The web client's ID (§3) |
| `CASHCAVAL_GOOGLE_CLIENT_SECRET` | A secret of the web client (§3). Cloud Console shows it once, when it is added |
| `CASHCAVAL_COOKIE_KEY` | 32 random bytes in base64, for example `head -c 32 /dev/urandom \| base64` |
| `CASHCAVAL_ORIGIN` | Optional: the site's origin, `https://cashcaval.cvjd.me` when unset |
| `PORT` | Optional: the port the server listens on, 8081 when unset |

The server refuses to start without the first three, with a message that names each missing or
malformed variable. Its tests (`dart test` in
`server/cashcaval-server/`, or `docker build --target test`) run every route against a stand-in for
Google.

Further services, such as end-to-end encrypted shared transactions, add their routes to the same
server under `/api/`.

### Deployment from GitHub

`.github/workflows/deploy-site.yml` publishes a version: the APK as a GitHub release, and the images.

- **Checks.** `.github/workflows/server.yml` runs the server's tests, builds both images (the site
  without the web app), and runs `test-image.sh --api` on them. Every push to `main` and every pull
  request that touches `server/` runs it, and every deploy runs it as its `check` job before
  `release` and `publish`. `deploy-site.yml` itself runs only for a tag or a manual run.
- **Deploys** start from a tag. The owner sets `version` in `budget/pubspec.yaml`, merges it to
  `main`, and pushes the tag `v<version>` on that commit, with the version's name before the `+`.
  Cashcaval's versions start at 7.0.0, above every Cashew version, and the build number after the
  `+` is major × 10000 + minor × 100 + patch (`7.0.1+70001`):

  ```sh
  git tag v7.0.1 && git push origin v7.0.1
  ```

  Actions → Deploy site → Run workflow on that tag, or `gh workflow run deploy-site.yml --ref v7.0.1`,
  deploys it again. Then:
  1. `authorize` fails the run unless the repository owner started it, as `github.actor`, and started
     this attempt, as `github.triggering_actor` (a re-run). The ref must be a tag `v<version>` that
     names the version in `budget/pubspec.yaml`, on a commit of `main`. The other jobs run only after
     it succeeds.
  2. `web` builds the web app with `--base-href /app/`.
  3. `apk` takes the APK of the tag's GitHub release when it exists. Otherwise it runs
     `.github/actions/release-key`, which decodes the keystore secret, checks with `keytool` that its
     key `upload` has the release certificate (§4) and that the password opens the keystore and the
     key, and writes `android/key.properties`. Then `apk` builds the release APK for 64-bit ARM only
     (`--target-platform android-arm64`, about 58 MB, less than half of what all three types take)
     and deletes the keystore and the file. The names of Dart's functions stay out of the APK
     (`--split-debug-info`), because they would take memory in the running app. Either way it refuses the APK unless `apksigner` reports
     the release certificate's SHA-256 for every signer, and writes `latest.json`.
  4. `release` publishes the APK as `cashcaval-<version>.apk` (the version from `budget/pubspec.yaml`
     without its build number, such as `cashcaval-7.0.1.apk`) in the GitHub release of the tag, titled
     "Cashcaval <version>", with its SHA-256 and notes that GitHub generates from the changes since
     the previous release, and marks it as the latest release. It creates the release as a draft,
     attaches the APK and `cashcaval-<version>.symbols`, the names of its functions, and then
     publishes it, as a repository with immutable releases requires. A
     release that exists already must hold the same APK. A release made while the APK was still called
     `cashcaval.apk` keeps that name, and a deploy of its tag reuses it under that name. This job alone
     has `contents: write`.
  5. `publish` builds the site image with the web app and `latest.json`, and the server image, runs
     `test-image.sh --full --api` on them, and pushes both as `latest`, `v<version>` and
     `sha-<commit>` with the workflow's own token (`packages: write`, in this job only). The first
     push creates each package, private and linked to the repository.
  6. `live` waits up to 18 minutes for `https://cashcaval.cvjd.me/download/latest.json` to name the
     commit, which shows that the host pulled the images, then checks `/api/health`.
- **Reused builds.** `web` and `apk` keep their output in the Actions cache under the git tree of
  `budget/` and the hash of the job's own section of the workflow and of the local actions. A deploy
  that changes neither reuses them and skips the Flutter build; `apk` still checks the reused APK's
  signature. A tag whose release exists deploys that release's APK again, so each tag stands for one
  APK.
- **Gradle cache.** When `apk` builds, `.github/actions/setup-gradle` restores Gradle's downloads and
  task outputs from the Actions cache. A run on a tag can read the caches of `main` but not those of
  another tag, so `.github/workflows/gradle-cache.yml` fills the cache on `main`. It runs when a push
  changes the Android build files or `pubspec.lock`, builds the release APK without
  `android/key.properties`, which signs it with the debug key, and saves the cache under a key of
  those files. `apk` saves no cache, so no cache holds anything of the release key.
- **Reading a stack trace.** The stack traces in a log from the released app hold addresses instead of names. Dart's
  decoder puts the names back, with the symbols of the same release. `flutter symbolize` of Flutter 3.50 can't read these
  traces.

  ```sh
  dart pub global activate native_stack_traces
  dart pub global run native_stack_traces:decode translate -d cashcaval-<version>.symbols -i <log file>
  ```
- **Runner memory.** `apk` caps Gradle at 3 GB and has it compile Kotlin in its own process, because
  the project's `gradle.properties` allows 8 GB, which the Kotlin daemon would also take, and the
  Dart compiler needs its share. With the cap the build fits a runner with 8 GB of memory, the
  smallest standard GitHub runner. A runner short of memory can stop mid-build with "The runner has
  received a shutdown signal".
- **Checking the signing key.** Run the workflow on `main` or a tag with "Only check the signing key
  secrets" ticked, or `gh workflow run deploy-site.yml --ref main -f signing_key_only=true`. After
  `authorize`, the `signing-key` job runs the same key check as `apk` and nothing else, in under a
  minute.
- Every action is pinned to a full commit SHA, and all come from GitHub or the repository.
  `.github/actions/setup-flutter` installs Flutter from Google's release archive after checking the
  SHA-256 in Google's release index. It restores the SDK and the pub cache from the Actions cache,
  and only CI's `test` job on `main` saves them, where every pull request and tag can read them.
  Docker login, build and push, and the release, are plain commands (`docker`, `gh`).

Repository secrets (Settings → Secrets and variables → Actions → Repository secrets):

| Secret | Value |
|---|---|
| `CASHCAVAL_UPLOAD_KEYSTORE` | The release keystore (§4), base64-encoded |
| `CASHCAVAL_UPLOAD_KEYSTORE_PASSWORD` | Its password, which the store and the key share (PKCS12) |

The workflow holds no credentials for the host. Its token can push this repository's packages and
create its releases, each in a job of its own, and nothing else.

### Who can deploy

The repository is public. Only its owner has write access, so only the owner pushes to `main`,
pushes tags, edits workflows on the repository's branches and starts runs. Others contribute through
pull requests from forks. The workflow holds its own gates: the `authorize` job above, no deploy on a
branch push or a pull request, and pinned actions.

- **Deploys** run only for a tag `v<version>` on `main`, pushed or started by the owner. `authorize`
  refuses a run that anyone else started or re-ran.
- **Releases** keep their tag and APK once published: a tag ruleset for `v*` blocks updates and
  deletions, and immutable releases block changes to a published release (§6, "Setting up the
  deployment").
- **Pull requests from forks** run the CI checks (`ci.yml`), and the image checks of `server.yml`
  when they touch `server/`, with a read-only token and no repository secrets: GitHub passes no
  secrets to workflows triggered from a fork. A run for an
  outside contributor waits until the owner approves it (Settings → Actions → General → "Require
  approval for all external contributors"). Read a fork's changes to workflows, local actions and
  scripts before approving its run.

The gates live in the workflow file. They stop mistakes and runs started by anyone else, but not
someone who can push: a branch can change them, and any workflow run on the repository's own branches
that names a repository secret can read it. The owner's GitHub account, with two-factor
authentication, is therefore the boundary that matters. Whoever controls it can publish an image,
which then serves the web app on the origin where Cashcaval's Google sign-in runs, and can sign APKs with
the release key.

The host runs the published images read-only, with no host mounts, no capabilities and no privilege
escalation.

Public repositories can use environments on any GitHub plan. A `production` environment whose
deployment branches and tags are limited to `main` and the tags `v*`, holding the keystore secrets,
makes GitHub enforce the ref, so a workflow edited on another branch can't read them. The `apk` and
`signing-key` jobs then name the environment (`environment: production`).

### Setting up the deployment

1. Set the keystore secrets, with the path of the keystore kept outside the repository:

   ```powershell
   [Convert]::ToBase64String([IO.File]::ReadAllBytes("<path to cashcaval-upload.jks>")) | gh secret set CASHCAVAL_UPLOAD_KEYSTORE --repo axnsan12/Cashcaval
   ```

   ```powershell
   gh secret set CASHCAVAL_UPLOAD_KEYSTORE_PASSWORD --repo axnsan12/Cashcaval
   ```

   The second command asks for the password.

2. In Settings → Actions → General:
   - Actions permissions: "Allow axnsan12, and select non-axnsan12, actions and reusable
     workflows", with "Allow actions created by GitHub" ticked and nothing else listed, and
     "Require actions to be pinned to a full-length commit SHA" ticked. The workflows install
     Flutter with the repository's own `.github/actions/setup-flutter`, because third-party Flutter
     actions call other actions by tag, which that rule refuses.
   - Approval for running fork pull request workflows: "Require approval for all external
     contributors".
   - Workflow permissions: "Read repository contents and packages permissions", and "Allow GitHub
     Actions to create and approve pull requests" off.
3. Protect the releases:
   - Settings → Rules → Rulesets → New tag ruleset: target the tags `v*`, and tick "Restrict
     updates" and "Restrict deletions".
   - Settings → General → Releases: tick "Enable release immutability".
4. Push the first tag (above). Its run publishes the first release, and its push creates the packages
   `cashcaval-site` and `cashcaval-server`, linked to the repository. Check them under the owner's
   profile → Packages.
5. Give the host the server's settings (above) and have it run the two images behind its reverse
   proxy. The web client's secret comes from Cloud Console → Clients → Cashcaval Web → Add secret, which
   shows it once.

### Checks

```sh
curl https://cashcaval.cvjd.me/eb/ip
```

prints the public address of the machine that runs it.

```sh
curl -I "https://cashcaval.cvjd.me/eb/callback?code=test&state=test"
```

answers `200` with `Content-Type: text/html; charset=utf-8` and `Cache-Control: no-store`.

- `https://cashcaval.cvjd.me/eb/callback?code=test&state=test` in a browser shows "Almost done" and
  "Back to Cashcaval". On an Android phone with a Cashcaval that handles `/eb/callback`, the button opens
  Cashcaval with that query.
- `https://cashcaval.cvjd.me/eb/callback?error=access_denied&error_description=Cancelled&state=test`
  says that the bank login didn't finish.
- `https://cashcaval.cvjd.me/` shows the home page, `/app/` opens the web app, and
  `https://cashcaval.cvjd.me/download/latest.json` names the tag and commit of the last deploy. The
  home page's download button leads to that release's APK on GitHub.
- `https://cashcaval.cvjd.me/addTransaction?amount=-1&title=Test` in a desktop browser opens the web app
  with that link.
- The `assetlinks.json` checks of §5 still apply.

## 7. Values the code needs

| Value | Where | Setting |
|---|---|---|
| Android `applicationId` | `android/app/build.gradle(.kts)` | `me.cvjd.cashcaval` |
| Web client ID | `googleWebClientId` in `lib/widgets/accountAndBackup.dart`, which `GoogleSignIn.instance.initialize(clientId: …)` takes on web, and the `google-signin-client_id` meta tag in `web/index.html` | The web client's ID (§3) |
| `serverClientId` | `GoogleSignIn.instance.initialize(serverClientId: …)` on Android. Cashcaval has no `google-services.json`, so google_sign_in 7.x fails with "serverClientId must be provided on Android" without it | The web client ID above |
| Android client IDs | Not used in code. Google identifies the app by package name and signing SHA-1 | §3 |
| Scopes | Passed to `authorizationClient.authorizeScopes(…)` | `https://www.googleapis.com/auth/drive.appdata`, `https://www.googleapis.com/auth/drive.file`. Sign-in itself covers `openid`, `email`, `profile` |
| Release signing | `android/key.properties`, which must be git-ignored: `storeFile`, `keyAlias=upload`, `storePassword`, `keyPassword` (the same password, PKCS12) | Keystore path from §4. The passwords are typed locally and never committed |
| App Links | `AndroidManifest.xml` intent filter with `android:autoVerify="true"`, scheme `https`, host `cashcaval.cvjd.me`, and only the app's own path prefixes | §5 |
| Local web origin | `flutter run -d chrome --web-hostname localhost --web-port 8765` | Must match the web client's origins |
| iOS (later) | `ios/Runner/Info.plist`: `GIDClientID` (iOS client ID), `GIDServerClientID` (web client ID), `CFBundleURLSchemes` (reversed iOS client ID) | §9 |

google_sign_in 7.x (7.2.0 on 2026-12-13) notes that affect these values:

- Call `GoogleSignIn.instance.initialize(...)` once before anything else.
- The web build cannot call `authenticate()`. It must show the button from
  `google_sign_in_web`'s `renderButton` (`web_only.dart`).
- Web access tokens last one hour and are not refreshed.
- Where `authorizationRequiresUserInteraction()` is true, `authorizeScopes` must start from a user
  gesture.
- Google's consent screen lets the user untick each Drive scope. On Android, `authorizeScopes`
  still succeeds and doesn't report which scopes were granted, so Cashcaval then calls
  `authorizationForScopes`, which returns null unless every scope was granted. On web, the token
  and the server's code exchange list the granted scopes. Either way Cashcaval refuses the sign-in and
  asks the user to tick every box.

## 8. Publishing the OAuth app

The app is published. These are the steps, for a new project or when the branding changes:

1. Confirm that `cvjd.me` is a verified **Domain** property in Google Search Console for the account
   that owns the project. A `google-site-verification` TXT record already exists on the apex. If it
   belongs to another account, add this account as an owner of the property in Search Console.
2. Deploy the site (§6), which serves the home page at `https://cashcaval.cvjd.me/` and the privacy
   policy and terms at `https://cashcaval.cvjd.me/policy.html`.
3. Branding → **Verify branding**, then Audience → **Publish app**. Only non-sensitive scopes are
   used, so no scope verification, demo video or security assessment is needed.
4. Add the owner's second Google account as Owner of the project (IAM).
5. After the first Play upload, register the Play app signing key (§4): a new Android client with its
   SHA-1, and its SHA-256 in `server/cashcaval-site/content/well-known/assetlinks.json`, then deploy
   the site (§6).

## 9. Later: iOS

iOS is optional and not set up. When it is needed:

1. Create an iOS client in the project (Clients → Create client → iOS) with bundle ID
   `me.cvjd.cashcaval`. The App Store ID and Team ID fields are optional.
2. In `ios/Runner/Info.plist`:
   - `GIDClientID`: the iOS client ID.
   - `GIDServerClientID`: the web client's ID (§7).
   - `CFBundleURLTypes` → `CFBundleURLSchemes`: the reversed iOS client ID
     (`com.googleusercontent.apps.<project number>-…`).
3. Set `googleIosClientId` in `lib/widgets/accountAndBackup.dart` to the iOS client ID.

It must be the same project, for the reason in §1.
