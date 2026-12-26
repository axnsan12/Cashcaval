# Attachment compression

Status: built. It has no mockup gallery; its three screens are described below.

Paths are relative to `budget/lib/` unless they start with `docs/` or `test/`. The feature adds no tables,
schema versions or log types.

## Goal

Attachments go to the user's Google Drive as they were picked. A phone photo of a receipt is 3 to
6 MB, so a year of receipts fills Drive and takes long to upload on a mobile connection. A receipt
stays readable at a fraction of that size.

With compression, a photo is turned upright, scaled down, stripped of its EXIF data (the place it
was taken among it) and saved as AVIF or JPEG before it is uploaded. Every upload has a Compress box,
so the user decides per photo; the settings hold its default, the size and the format.

### User stories

1. A user photographs a receipt and attaches it. The photo goes to Drive at 1080 px on its shorter
   side, a few hundred KB instead of several MB, and without the place it was taken.
2. A user attaches a photo of a contract they want to keep sharp. They untick Compress for that upload
   and the photo goes up as it is.
3. A user who would rather keep originals turns "Compress by Default" off. Each upload starts unticked
   and they tick it when they want a smaller file.
4. A user scans a receipt with Gemini and keeps "Attach the Photo" on. The attached photo follows the
   same compression settings as any other attachment.
5. A user attaches a PDF statement with Compress ticked. The PDF goes up as it is.
6. A user on an Android 11 phone or in the web app has AVIF selected. Their photos are saved as JPEG.
7. A user shares a photo with Cashcaval for a new transaction. It uploads after Save, and the add page has the
   Compress box under it ([share-target.md](share-target.md)).
8. A user scans a receipt that is attached already. The attachment stays as it is: nothing is compressed or
   uploaded again.

### What Cashew does

The Add attachment sheet under a transaction's notes offers Take Photo, Select Photo (both not on the
web) and Select File. The picked bytes go to the `Cashew` folder in Drive unchanged, EXIF included,
and the note gets the file's link. Cashcaval keeps this flow and its `Cashcaval` folder.

The receipt scan (C8) already prepares its photos before Gemini sees them: upright, at most 1600 px
on the long side, JPEG, no EXIF (`struct/receiptPhotos.dart`). With "Attach the Photo" on, that copy
was the one uploaded when the composite was saved.

## Screens

### AC-1: Add attachment sheet

The sheet gains a Compress box above its buttons:

```
Add Attachment
Attachments are added to your Google Drive

[x] Compress photos
    Shorter side up to 1080 px, AVIF, without location data. Other files are attached as they are.

[ Take Photo   ]
[ Select Photo ]
[ Select File  ]
```

- The box starts ticked when "Compress by Default" is on. Ticking or unticking it changes this upload
  only; the setting stays as it is.
- The line under it names the size and the format this device will write: JPEG where AVIF can't be
  encoded (see [Formats](#formats)).
- The box sits above the buttons because a button closes the sheet and starts the upload.
- The sheet is `widgets/addAttachmentSheet.dart`; it pops an `AttachmentChoice` (source and box), and
  the notes field in `pages/addTransactionPage.dart` runs the upload as before.

### AC-2: Receipt review, "Attach the Photo"

Under the "Attach the Photo" switch of the review page (C8), the same box appears while the switch is
on, with the summary line without "Other files…". It starts from "Compress by Default" and changes
this scan only. The review result carries `compressPhotos`.

When the composite is saved:

- Ticked: each photo is compressed again from the file the user picked, not from the Gemini copy, so
  it is scaled once. A PDF goes up as it is.
- Unticked: the Gemini copy goes up, as before (long side 1600 px, JPEG, no EXIF). The receipt scan
  never uploads a photo with its EXIF data.

A photo that the scan read from the transaction's own attachments
([composite-transactions.md](composite-transactions.md#scanning-an-attachment)) shows neither the switch
nor the box, because it is in Drive already.

### AC-3: Settings › Transactions › Adding Transactions › Photo Compression

A row under "Attachment Button" sums the settings up ("Compress by default, 1080p AVIF") and opens a
sheet:

| Row | Control | Values | Default |
|---|---|---|---|
| Compress by Default | Switch | on, off | on |
| Photo Size | Dropdown | 720p, 1080p, 1440p, 2160p | 1080p |
| Photo Format | Dropdown | AVIF, JPEG | AVIF |

The sheet's description: "Each upload has a Compress box. A compressed photo is turned upright, scaled
down and saved without its location data." Photo Size: "The shorter side, at most. Smaller photos keep
their size." Photo Format: "AVIF files are about half the size of JPEG. The web app and Android 11 and
older save JPEG instead."

Both sheets open at their full height (`fullSnap`): on a tall phone a sheet otherwise opens at 60 % of
the screen, which at 360 dp and text scale 1.3 hides the last button below the Compress box.

The row also shows in the settings sheet of the add-transaction page, which reuses
`AddingTransactionsSettings`.

## Compression

`struct/attachmentCompression.dart`, `prepareAttachment(bytes, name:, compress:)`:

1. Unticked, the file goes up as picked.
2. Only still JPEG, PNG, WebP and BMP files are compressed. Anything else goes up as picked: PDFs,
   CSVs, HEIC photos (the `image` package can't decode them), GIFs and animated PNG or WebP files
   (compressing would keep only the first frame).
3. The photo is decoded off the main isolate (on the web, where there are no isolates, on the main
   thread). A large JPEG is decoded at 1/2, 1/4 or 1/8 of its size when its shorter side still
   covers the cap, which makes the decode several times faster.
4. It is turned upright by its EXIF orientation, then scaled with area averaging so its shorter side
   is at most the Photo Size. Transparent parts become white. All EXIF data is dropped.
5. It is encoded in the chosen format, and its name gets the new extension (`IMG_0042.jpg` becomes
   `IMG_0042.avif`).
6. When the photo carried no EXIF data, needed no scaling and the compressed copy is no smaller, the
   picked file goes up instead. A small screenshot is not made larger.

### Why the shorter side

"1080p" caps the shorter side, as it does for video. A receipt is long and narrow: a phone photo of
one is portrait, and a long receipt is often photographed in parts or as a tall crop. Capping the long
side at 1080 px would leave a 3:4 photo 810 px wide and a 1:4 crop 270 px wide, where small print is
no longer readable. Capping the short side keeps the width that carries the text and lets the height
follow. A photo smaller than the cap keeps its size.

### Formats

| Platform | Format | Why |
|---|---|---|
| Android 12 and later | AVIF | libavif with the rav1e AV1 encoder, in `flutter_avif_android`, called through FFI. The encode runs on native threads |
| Android 7 to 11 | JPEG | Those versions can't decode AVIF, so the app could not show its own attachments |
| Web | JPEG | Browsers can't encode AVIF, and the WebAssembly build of libavif is too slow and shifts colours (below) |
| iOS, desktop | JPEG | No encoder in the app |

Neither platform encodes AVIF by itself: Android's `Bitmap.CompressFormat` has no AVIF, and
`canvas.toBlob("image/avif")` writes a PNG in Chromium. Cashcaval depends on
`flutter_avif_platform_interface` and `flutter_avif_android` directly; the `flutter_avif` package
itself adds an image cache (with sqflite), decoders and the WebAssembly encoder, which Cashcaval
doesn't use. The encoder takes RGBA pixels, so the `image` package does the decoding, orientation and
scaling for both formats.

The web build was tried with `flutter_avif_web`, libavif compiled to WebAssembly and run in a Web
Worker on one thread. A 1080 × 1440 photo took 20.5 s at speed 8 and 9.7 s at speed 10 on a fast
laptop, and the files decode darker: the encoder writes limited-range YUV and labels it full range, so
white paper (233) comes back grey (217). The Android library labels its files correctly. Chromium's
WebCodecs can encode AV1, so a later version could wrap an AV1 frame in an AVIF container on the web.

When the AVIF encoder fails, the photo is saved as JPEG. `deviceEncodesAvif()` decides per device at
upload time, so a synced "avif" setting works on every device.

Cost: the arm64 APK grows by `libflutter_avif.so` (3.3 MB). `flutter_avif_android` declares
`compileSdkVersion 31` and ships its plugin class both in Java and in Kotlin; `android/build.gradle.kts`
gives it the app's compileSdk and leaves the Kotlin copy out of its Kotlin compile.

### Quality

`AttachmentQuality` holds every quality value in one place:

| Format | Setting | Value |
|---|---|---|
| JPEG | quality | 80, 4:2:0 chroma |
| AVIF | quantizer range | 20 to 32 (of 0 to 63) |
| AVIF | speed | 10 (of 0 to 10) |
| AVIF | threads | 4 |

At this quantizer range the receipt's smallest print reads as well as in the JPEG.

### Measurements

An invented receipt photo: 4000 × 3000 px stored sideways with EXIF orientation 6 and a GPS position,
2.7 MB. Compressed at the default 1080p, it is 1080 × 1440, upright, without EXIF data.

| Where | Format | Size | Time |
|---|---|---|---|
| Android 14 emulator, x86_64, 4 cores, profile build | AVIF, speed 10 | 60 KB | 2.2 s encode, 1.7 s decode and scale |
| Same | AVIF, speed 9 | 45 KB | 3.9 s encode |
| Same | AVIF, speed 8 | 33 KB | 4.8 s encode |
| Same | AVIF, speed 6 | 34 KB | 9 s encode |
| Web, release build, Chromium | JPEG 80 | 124 KB | 1.6 s in all, on the main thread |

Speed 10 encodes in half the time of speed 8, and its file is still half the size of the JPEG and
about 2 % of the photo. Flutter on Android 14 decodes the AVIF with the right colours, so the
attachment preview (`RenderImageData`) shows it. Flutter's web engine can't decode AVIF, although the
browsers can. When Flutter fails on an AVIF or HEIC photo, the preview has Android or the browser decode it
(`struct/platformPhotoDecoder.dart`), so an attachment from the phone shows in the web app too. The receipt
scan reads such attachments the same way.

## Settings, backups and sync

| Key | Default | Meaning |
|---|---|---|
| `attachmentCompress` | `true` | The Compress box starts ticked |
| `attachmentCompressMaxSide` | `1080` | The shorter side's cap, in px |
| `attachmentCompressFormat` | `"avif"` | `"avif"` or `"jpeg"` |

They are ordinary settings ([../storage-format.md](../storage-format.md) §3): they go into every backup
in the settings JSON, and a device takes them on its first sync after sign-in, as it does the other
settings. They are not device settings: what a device can encode is checked when it uploads, not
stored. Cashew ignores the keys in an exported file.

The compressed files themselves live in Drive like any attachment; backups keep only their links.

## Code

- `struct/attachmentCompression.dart`: compression, the three settings and the quality values. AVIF on
  Android 12 and later, JPEG elsewhere and whenever the AVIF encoder fails.
- `widgets/attachmentCompressionWidgets.dart`: the Compress box and the settings row and sheet (AC-3), used
  by the Add attachment sheet (AC-1, `widgets/addAttachmentSheet.dart`) and the receipt review (AC-2).
- `widgets/platformDecodedPhoto.dart`: the AVIF and HEIC photos of the attachment preview that Flutter can't
  decode.

## Tests

- `test/attachment_compression_test.dart`: the shorter side is capped and the aspect kept, a long
  receipt keeps its width, EXIF orientation is applied and all EXIF data (GPS included) dropped,
  transparent PNGs go on white, the JPEG decode scale, JPEG and AVIF output with the right names, the
  JPEG fallback when AVIF is unavailable or fails, the settings and their defaults, non-images and
  animations passing through unchanged, small photos that compression would grow, and the receipt
  photos with and without Compress.
- `test/attachment_compression_ui_test.dart`: the Add attachment sheet's box follows the setting and
  goes into the choice; the summary names JPEG where AVIF can't be encoded; the settings row and
  sheet change the settings; the sheet and the settings at 360 dp wide, text scale 1.0 and 1.3, with no
  overflow.
- `test/attachment_viewer_test.dart`: the preview shows an AVIF photo that Flutter can't decode, a JPEG
  without the platform's decoder, and "Failed to Preview Image" with the link for anything else.
- `test/receipt_scan_flow_test.dart`: the review page's box follows the setting, hides with "Attach the
  Photo", goes into the result, and fits 360 dp at text scale 1.0 and 1.3.

The AVIF encoder itself runs only on a device: the tests replace it. The emulator checks cover it.

## Risks and open questions

- **Drive previews.** Drive's own viewer may not preview AVIF in every browser; the file still opens
  in the app and downloads. Decided: AVIF stays the default, since the app shows the photo itself.
- **Colour profiles.** Photos are re-encoded as sRGB pixels without their ICC profile. Receipts don't
  depend on wide-gamut colour.
- **Web decode time.** On the web the `image` package decodes on the main thread. A 12 MP JPEG decodes
  at 1/2 scale, which keeps the pause short; the loading popup covers it.
- **AVIF on the web.** Decided: JPEG for now (see [Formats](#formats)). An encoder built on WebCodecs
  AV1 is a possible follow-up.
- **Encode time on slow phones.** The emulator timings come from a fast laptop. A low-end phone may
  take a few seconds longer; the loading popup stays up meanwhile.
