# Sharing files to Cashcaval

Status: built, for Android. The web app is no share target (§7).

Mockups: [mockups/share-target.html](mockups/share-target.html), screens **SH-01** to **SH-05**. The statement
upload is in [external-accounts.md](external-accounts.md) §5.4 (cited as "external §n"), and the receipt scan in
[composite-transactions.md](composite-transactions.md). Paths are relative to `budget/`.

## 1. Goal

A user has a statement or a receipt in another app: a mail, the bank's app, the gallery. Today they save the file,
open Cashcaval, find the external account or the scan button, and pick the file again. With this feature they tap
Share, pick Cashcaval, and the app opens where the file belongs. Everything after that point is the flow that exists
already.

1. A user opens the monthly statement in their mail app and shares it. The preview of the import opens for the right
   account.
2. A user shares the photo of a receipt from the gallery and scans it.
3. A user shares an invoice that they only want to keep. A new transaction opens, with the file attached.
4. A user shares twelve statements from the file manager and imports them one after another.
5. A user without an external account shares a statement, links an account on the way, and goes on with the same file.

## 2. What Cashcaval offers itself for

| Shared | Offered | Goes to |
|---|---|---|
| CSV, XLSX, XLS | Yes | Statement import. An `.xls` file gets today's message that Cashcaval reads `.xlsx` |
| PDF | Yes | Statement import, receipt scan or attachment (§3) |
| Images | Yes | Receipt scan or attachment |
| Several files | Yes, up to 10 | Images: one receipt in up to 3 photos, or attachments. Statements: one after another |
| Text, links, files of an unknown type | No | Cashcaval would show up whenever a user shares a web address |

- Android matches the type that the sending app declares. An app that sends a CSV file as plain text or as unknown
  data doesn't list Cashcaval, and the user picks the file in Cashcaval as today.
- Cashcaval doesn't offer itself under "Open with": it is not a PDF viewer, and could become the default one by
  accident.
- A file may have up to 50 MB.

## 3. Where a file goes

What Cashcaval is sure of, it does. What it isn't, it asks, on one sheet. Nothing is imported, sent or saved before
the user confirms it on the screens that exist today.

1. **CSV, XLSX**: a statement. Go to step 4.
2. **PDF**: Cashcaval reads its text on the device. It is a statement when a built-in or stored format reads it
   (external §5.4, item 3), or when it has a password. Go to step 4. Any other PDF opens **SH-02**, which asks:
   Import Statement, Scan Receipt or New Transaction.
3. **Image**: **SH-01** asks: Scan Receipt or New Transaction. The sheet opens also when "Don't ask again for
   receipts" is on. A scan then starts from a tap in Cashcaval, never from the tap in the share menu.
4. **Which account?** The first line that names exactly one account decides, and the preview opens:
   1. the same file was imported there before (SHA-256);
   2. the account's saved password opened the PDF, or its IBAN is the first one on the statement. Transfers
      between the user's accounts can print another one further down. Only a text with the length and the checksum
      of an IBAN counts, so the bank's tax number before it doesn't;
   3. the account's saved CSV or XLSX format fits the file, or an earlier statement of the account was read by the
      same PDF format.

   Otherwise **SH-03** lists the external accounts, those that line 3 names first. So the first statement of an
   account asks, and later ones don't, unless two accounts have statements in one format.
5. **Preview** (SH-04, which is EA-08): names the account, which a tap changes. A wrong guess therefore shows before
   anything is imported. The account that the statement leaves loses the statement source that the preview added.

### Without something

| Case | What happens |
|---|---|
| No external account | SH-03 has only "Link External Account": pick the Cashcaval account, name the external one (EA-03 without the choice of a source), and the upload goes on with the file |
| No AI key | SH-01 says "No AI key" on Scan Receipt. A tap explains the feature and leads to the AI settings, where a key can be added, and the photo stays |
| Receipt Scanning turned off ([ai-providers.md](ai-providers.md) §5.8) | Without Scan Receipt. A photo then goes straight to a new transaction, since there is nothing to ask |
| A model that needs training allowed | The Ask AI sheet says so (AP-11), and Send waits until the user allows it or picks another model ([ai-providers.md](ai-providers.md) §5.4) |
| A PDF that doesn't open | SH-02. Import Statement says why it can't be read; the file can still be attached |
| PDF with a password | Cashcaval tries the passwords saved on the phone. When none opens it: SH-03, then the password sheet (EA-07) for the picked account |
| PDF statement in an unknown format | After Import Statement and the account: today's sheet with Ask AI, Send to the Developers and Pick Another File |
| A file that can't be read | Today's messages (external §5.9), with OK. The app stays open |
| The sending app no longer gives the file | "Couldn't Open the Shared File" and "Share it again, or save it and pick it in Cashcaval." |
| Photos and statements together | "Share statements and photos separately." Android offers Cashcaval for such a mix too: the sending app declares it as any type, which every filter matches |
| Files of other types in such a mix | They are left out, and a message says so. When nothing else is there: "Cashcaval reads PDF, CSV, Excel and image files." |

## 4. Several files

- **Which way.** One statement among several PDFs makes all of them statements.
- **Images and PDF receipts.** Scan Receipt takes up to three, as one receipt in parts. With more, that row is
  greyed and says "Up to 3 photos". New Transaction attaches all of them to one transaction.
- **Statements.** The previews open one after another, titled "Statement 2 of 3". Each one decides its own account.
  When the user closes a preview without importing it, Cashcaval asks: Next Statement or Stop.

## 5. When the app isn't ready

One rule covers every case: a shared file waits until the user can see Cashcaval's main pages.

| Case | What happens |
|---|---|
| Cashcaval is closed | It starts, and the file opens as soon as Home shows, before the sync. The changelog, the rating question and the other startup dialogs wait for the next start |
| App lock | Nothing about the file shows until the user unlocks. An unlock that fails keeps the file waiting while the app runs |
| Introduction | The file waits until the introduction is done. When the introduction ends in an import from Cashew, the app restarts and the file is gone |
| A page is open, such as a preview or a transaction being edited | The share opens on top of it. Closing it returns to that page, with its edits |
| A loading popup is open | The share waits until it closes: the work behind it closes whatever is on top |
| An AI model is answering, or a photo is uploading | The share opens on top. Both wait for their sheet to be in front again |
| Another share is open | The new one opens on top |
| Questions about new bank rows (EA-47) | They come after the share |
| Opened again from the recent apps | Android sends the old share again. Cashcaval ignores it |

## 6. New transaction with the file

SH-05 is the add page with the file in a row under the note. It is attached on Save, and its upload follows by itself
([storage.md](storage.md) §8). So nothing that goes wrong with it can lose the transaction, and a discarded transaction
leaves no file in the storage. Photos have the Compress box ([attachment-compression.md](attachment-compression.md)). Scan Receipt on this page reads the
waiting files. With more than three it is greyed, as in SH-01, and a tap says "Up to 3 photos". The Transfer tab is
hidden, because a transfer has no attachments.

A scan, and a refund of several items, open the box of the items on the page. The
waiting files stay under the note, and they are attached on the save. A review that read them takes them off, because
its "Attach the photo" switch decides about them. A scan that is cancelled or fails leaves them there. The same holds
for a scan from SH-01, unless "Attach Receipt Photos" is off in the AI settings.

## 7. The web app

An installed web app can be a share target in Chromium browsers (Chrome 76 on Android, 89 on desktops). It isn't in
all the major browsers. With today's hosting it works, and takes:

- a `share_target` entry in `web/manifest.json` that sends the files to `/app/share`;
- a service worker that takes that request in the browser, keeps the files there and opens the app. A page can't read
  such a request itself, and Cashcaval registers no service worker today;
- code that reads the files and deletes them from the browser.

**The risk:** when the service worker isn't there, for example after the user cleared the browser's data, the browser
sends the file to cashcaval.cvjd.me. The server would refuse it, but the statement has left the device.

**Recommendation:** not now. On Android the app covers it, and on a computer Cashcaval's own file picker is as quick.
The code after §3 is the same on every platform, so this can be added later.

## 8. Privacy

- The app that shares gives access to that file only, and Cashcaval needs no new permission.
- Kotlin copies the file to `cache/shared/`, named by number. Dart reads it into memory when it opens and deletes the
  copy at once. Copies that waited in vain are deleted at the next start.
- File names, contents and addresses go in no log. A failed read is logged as its kind only.
- Cashcaval accepts only `content://` addresses, and none that point to its own files. Otherwise another app could
  make it read its own private data.

## 9. Code and tests

| Part | Files |
|---|---|
| Android | The `SEND` and `SEND_MULTIPLE` filters of `MainActivity` in `AndroidManifest.xml`, and `SharedFiles.kt`, which copies the files and holds them until Dart takes them |
| Taking and holding back | `lib/struct/sharedFiles/sharedFilesBridge.dart` (the channel), `sharedFilesInbox.dart` (§5) |
| Deciding | `lib/struct/sharedFiles/sharedFile.dart` (what a file is), `shareRouting.dart` (§3) |
| Screens | `lib/pages/sharedFiles/`: `sharedFilesFlow.dart` (the flow), `sharedFileSheet.dart` (SH-01, SH-02), `statementAccountSheet.dart` (SH-03), `filesToAttach.dart` (SH-05) |
| SH-04 | `lib/pages/external/statementUploadPage.dart` and `statementPreviewPage.dart`, which take a `SharedStatement` |
| Tests | `test/shared_file_routing_test.dart`, `shared_files_inbox_test.dart`, `shared_files_flow_test.dart`, `shared_files_add_page_test.dart` |

No package: `receive_sharing_intent` would do the same copying, but it keeps the files under their names, never deletes
them, and accepts an address of Cashcaval's own files. No table, setting or dependency is new.

## 10. Decisions

1. **A shared photo asks** (SH-01) instead of scanning at once. It costs a tap, and a photo can also just be kept.
   Nothing goes to an AI model without a tap in Cashcaval, also for a user who turned the Ask AI sheet off.
2. **A shared file can be attached to a new transaction** (SH-05). It uploads after the save.
3. **The account question is skipped** when the file names one account, and the preview shows the account.
4. **Several statements** open one after another.
5. **A share opens on top of an open page.**
6. **The web app is left out** (§7).

## 11. Out of scope

Sharing into a transaction that is being edited, external accounts as targets of their own in the share menu, CSV
files of transactions (Settings › Import CSV), Cashcaval's backups, and iOS.
