# Sending a file to the developers

Some files Cashcaval cannot read: a PDF statement in a layout no parser knows and no Gemini template
fits, or one that does not open at all. The user can send such a file to the developers, who look
into it, also with automated tools such as AI coding assistants, and add support for it. PDF
statements, the app scan, the reconciliation with Gemini, the notification log and the receipt scan
share the module, each with its own files and report.

Code: `budget/lib/struct/diagnostics/` (key, envelope, bundle, delivery),
`budget/lib/widgets/diagnosticsSheet.dart` (the confirmation sheet), and
`budget/lib/struct/external/statementDiagnostics.dart` (the statement's bundle). Where each kind is
offered is in [features/external-accounts.md](features/external-accounts.md) (§5.4, §5.6, §11), and for
receipts in [features/composite-transactions.md](features/composite-transactions.md#receipt-scan-screens-7-8-12-13).

## 1. What the user sees

The "Send to the Developers" sheet opens only from the user's tap, where a statement fails to parse,
after a Gemini template is rejected, and in the preview when a stored template's rows don't add up to
the statement's totals. It states, before anything else:

- the statement goes **in plain text**, without its password and without any protection of its
  content, so its real names, account numbers and transactions are in the file;
- people and automated tools, including AI coding assistants, may read the file;
- nothing is sent automatically.

It lists the files of the bundle with their sizes, says what is never included, and shows the
fingerprint of the key the file is encrypted to. "Send by Email" and "Save Encrypted File" stay
disabled until the user ticks "I understand". "Save Unencrypted File", under the list of files, saves them as a
plain zip, for the user's own inspection. Nobody else gets it, so it needs no tick. A line under the button
says that anyone who gets the unencrypted file can read everything in it. A failed attempt keeps the
sheet's outcome with "Try Again".

## 2. The bundle

A bundle is a kind (such as `statement`), the app version, the build number and the platform, a JSON
`report.json`, and the files that the feature adds. The statement kind adds:

| File | Content |
|---|---|
| `report.json` | Environment, the parser stages and where each failed, the template attempts and their rejections, the totals check results, the timing |
| `statement.pdf` | The statement without its password (the decrypted copy), or the file as it is when it could not be opened |
| `text.txt` | The extracted text, one row per line |
| `layout.json` | The pages, rows and cell positions of the extracted text |

The `scan` kind adds `scan-session.json`, one recorded scan: the raw accessibility snapshots, what the
classifier and the aligner decided, the template results and the Gemini attempts. The snapshots hold
what the bank's app showed. The user can look at them in the app before sending anything, under "Recorded
screens" of the recording (EA-69). `struct/external/scan/scanDiagnosticsBundle.dart` builds the bundle.

The `reconcile` kind (EA10) adds `request.txt`, the first message of a reconciliation exactly as it
was sent (names replaced and long numbers masked, unless the user turned that off for the request; the
sheet's warning says which), and `answer.json`, every call of the
conversation with what the app returned for it. Its
report holds the counts of the rows. It is offered when the answer was not readable, and
the sheet says who may read the file, as for the other kinds.
`struct/external/aiReconcileDiagnostics.dart` builds it.

The `notifications` kind (EA7) adds `notifications.json`, the log of this phone's notification sources:
the full text of every logged notification from the chosen apps, what the app did with each, the
sources' rows of the last 60 days and the linked transactions. A chosen app also posts notifications that
aren't payments, such as sign-in codes, and the sheet's warning says so. Its report holds only counts. It
covers all notification sources of the phone, so the sheet's sentence on what is never included is one of
its own. `struct/external/notificationDiagnosticsBundle.dart` builds the bundle.

The `receipt` kind (C8) holds one receipt scan. The user sends it from the menu of Review Receipt, or from
the Ask AI sheet when the scan failed:

| File | Content |
|---|---|
| `report.json` | Environment, the photos' sizes, whether the category names were shared, whether the items add up, and one stage per request with its model, its time and its error |
| `receipt-1.jpg` … | The photos or the PDF as the model got them |
| `requests.json` | Every request of the scan in order, also the failed ones: the instructions, the data parts, the schema, the model and its settings, the raw answer, why it ended and the error. The photos are named, not repeated. A second look at the receipt ([the sum check](features/composite-transactions.md#the-sum-check)) also has the first answer and the message that went with it, and one that ran out of time has the error `tooSlow` |
| `preview.json` | Which request's answer the review shows, the lines as the app read them, the ones it left out as repeated, and the items: amounts, discounts, categories and where each came from, which names an item rename rule gave, the total and the difference. A changed item also has its values from before |

A failed scan has no review, so its bundle has no `preview.json`. The sheet offers it when the answer holds
no receipt or can't be read, and when the provider refused the request itself. Errors of the key, the quota
or the connection are not for the developers.

The photo shows everything on the receipt, and the request holds the names of all categories when the user
shares them, so the sheet says both. A changed item can carry the user's note, tags, people, goal, budgets
or another account; the preview only names these fields. The bundle has neither the account's name nor
another transaction. A scan into a saved transaction adds its amount, which the items must make up. The same
goes for one that the review found and that takes the items; its name, note, date and account stay out. The
shop stands as printed: when the user has a name of their own for it, the bundle only says so.

The data of a receipt scan is never stored. `ReceiptScanRecord` lives as long as the Ask AI sheet and the
review page of the scan, and the bundle as long as its own sheet. Three photos at the size they are sent,
1600 px on the long side, fit in an email. A PDF goes in as it is, so a very large one can be too big for an
email. The encrypted file can still be saved then.
`struct/receiptDiagnostics.dart` builds the bundle, and `widgets/sendReceiptScan.dart` opens the sheet.

Never in the bundle: the statement's password, the Gemini key, any token, and the data of other
accounts. The report is built from facts the parser states, and the tests check that the password appears
nowhere in it.

## 3. Delivery

- **Android:** an `ACTION_SEND` email intent to `cashcaval@cvjd.me`, with the subject
  `Cashcaval <kind> diagnostics <version>` and a short body that holds no statement data. The
  encrypted file is attached through a `FileProvider` URI (authority `<applicationId>.diagnostics`,
  folder `cache/diagnostics/`). Chat and file apps accept such an intent too, but take only the file,
  without the address, the subject and the body. So Android's list of apps leaves out every app that
  doesn't handle `mailto:` links. With a single email app, Android opens it without showing the list.
  The app learns neither which app the user picks nor whether the email is sent, so the sheet only
  tells the user to press Send in their email app.
- **Web, desktop and iOS:** the encrypted file is saved (a browser download, the downloads folder, or
  the share sheet on iOS), then a `mailto:` link starts an email. A link can't carry a file, so the
  sheet says where the file is and that the user attaches it.
- **Save Encrypted File:** always offered, for any mail app or a later send. On Android the sheet has a field
  for the folder of both files that it can save, which starts with Downloads
  ([architecture.md §6](architecture.md#files-saved-for-the-user)). Closing the folder picker leaves the sheet as
  it was. When the folder can't be written, the sheet names it, and Try Again leads back to the field.
- **Save Unencrypted File:** always offered, saved in the same place under the same name, as a `.zip`.

## 4. Encryption

The file is encrypted to a public key built into the app. Only the public half is in the code: a
private key inside the app would let anyone who reads it decrypt what users send. The private key is
held by the maintainer, outside the repository.

| | |
|---|---|
| Public key | X25519, 32 bytes, hex `cc7ae39d39c805aeb3695e506ca12d8b74fe4e6ec18d4fc6ef555a267f57cf24` |
| Fingerprint | SHA-256 of the 32 bytes, `7cf15296d8cf41eac6fca938e1e104bb547f13af757229a1e55eb50612e91147` |
| Key agreement | X25519 with a fresh ephemeral key pair for every file |
| Key derivation | HKDF-SHA256, salt `ephemeralPublic ‖ recipientPublic`, info `cashcaval-diagnostics-v1`, 32 bytes |
| Cipher | AES-256-GCM, 12-byte random nonce, 16-byte tag |

### 4.1 Envelope, version 1

A `.ccdg` file:

| Offset | Size | Field |
|---|---|---|
| 0 | 4 | Magic `CCDG` |
| 4 | 1 | Version, `1` |
| 5 | 4 | Key ID: the first 4 bytes of the SHA-256 of the recipient public key |
| 9 | 32 | The ephemeral X25519 public key |
| 41 | 12 | Nonce |
| 53 | n + 16 | Ciphertext, then the GCM tag |

Bytes 0 to 52 are the additional authenticated data, so changing the version, the key ID, the
ephemeral key or the nonce fails the tag check, as does changing any ciphertext byte. The plaintext
is a zip of the bundle's files. A later version changes the version byte; a reader refuses a version
it does not know. A key ID that does not match the reader's key says that the file was encrypted to
another key.

### 4.2 Rotating the key

Generate a pair with `openssl genpkey -algorithm X25519`, put the new public key and its fingerprint
in `diagnosticsKey.dart`, and keep the old private key for the files already sent. The key ID shows
which key a file needs.

## 5. Decrypting

`scripts/decrypt_diagnostics.py` takes the envelope, the private key (PKCS#8 PEM) and an output
folder, and unpacks the zip into it. It lists its one dependency, the `cryptography` package, in a
[PEP 723](https://peps.python.org/pep-0723/) block, so `uv run` installs it:

```
uv run scripts/decrypt_diagnostics.py <envelope.ccdg> <private-key.pem> <output-folder>
```

It refuses an envelope whose key ID does not match the key and an archive entry that would write
outside the output folder.

## 6. Tests and fixtures

- `test/diagnostics_envelope_test.dart`: the round trip, a flipped byte at every position, a wrong
  key and a cut file, the bundle's zip, the production key's fingerprint, and the committed fixture
  through the Python script (skipped where `cryptography` is missing).
- `test/diagnostics_sheet_test.dart`: the plain-statement warning, the confirmation that gates the
  buttons for the developers and not the unencrypted file, what the sheet says about sending on Android and on
  desktop, a bundle that never holds the password, and the sheet at 360 dp and text scale 1.5.
- `test/user_folders_test.dart`: the folder that a file goes to, a closed picker, and a folder that can't be
  written.
- `test/receipt_diagnostics_test.dart`: the bundle of a receipt scan from the menu of the review, with
  failed tries and the user's changes, and of a scan that failed; what it leaves out, its size with three
  photos, and that nothing of it is stored.
- `test/fixtures/diagnostics/` holds a throwaway **test-only** private key and an envelope made to
  its public half. The key protects nothing: it only lets the Python script's test run. See the
  README there. The production private key is never in the repository.
