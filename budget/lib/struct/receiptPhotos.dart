import 'dart:math';

import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/photoPixels.dart';
import 'package:budget/struct/platformPhotoDecoder.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

// Receipt photos: picking up to three of them, and preparing each one before anything is sent.

// Long receipts can be photographed in parts, up to this many.
const int receiptPhotoLimit = 3;

// The long side of a photo as it is sent to Gemini, in pixels.
const int receiptPhotoMaxSide = 1600;

// The picker scales photos down to this first, so the prepare step decodes fewer pixels. It stays above
// receiptPhotoMaxSide: the prepare step makes the final size after turning the photo upright.
const double _pickerMaxSide = 2400;

const List<String> receiptFileExtensions = [
  "jpg",
  "jpeg",
  "png",
  "webp",
  "pdf",
];

// A photo or file as the user picked it, before it is prepared.
class PickedReceiptFile {
  const PickedReceiptFile({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;

  bool get isPdf =>
      name.toLowerCase().endsWith(".pdf") ||
      (bytes.length > 4 &&
          bytes[0] == 0x25 &&
          bytes[1] == 0x50 &&
          bytes[2] == 0x44 &&
          bytes[3] == 0x46);
}

class ReceiptPhotoException implements Exception {
  const ReceiptPhotoException(this.name);

  // The file that could not be read as an image.
  final String name;

  // The name stays out, because errors go to the log.
  @override
  String toString() => "ReceiptPhotoException";
}

// The photos of one receipt: as the user picked them, and as they are sent, in the same order.
class ReceiptPhotoSet {
  const ReceiptPhotoSet({
    required this.files,
    required this.photos,
    this.links = const [],
  });

  final List<PickedReceiptFile> files;
  final List<AiAttachment> photos;
  // The attachment link of each file, in the same order, when the files were read from a transaction's
  // attachments. Empty for new photos.
  final List<String> links;
}

// The photos of the last scan, until a receipt uses them or the transaction that the scan was started
// in is saved. A scan that the user closes or stops leaves them here, and the next scan offers them
// again. They stay in memory only.
ReceiptPhotoSet? keptReceiptPhotos;

enum ReceiptPhotoSource { camera, gallery, file }

// SharedPreferences flag, outside the settings: the camera or the gallery is open for a receipt. It is
// still set at startup when Android ended the app meanwhile.
const String receiptPickerOpenPreference = "receiptPickerOpen";

// Opens the camera, the gallery or the file picker. Returns the picked files, at most
// receiptPhotoLimit, or an empty list when the user picks nothing.
Future<List<PickedReceiptFile>> pickReceiptFiles(
    ReceiptPhotoSource source) async {
  // The camera and the gallery run in other apps, and Android can end this one meanwhile.
  bool lostPossible = source != ReceiptPhotoSource.file;
  if (lostPossible) {
    await sharedPreferences.setBool(receiptPickerOpenPreference, true);
  }
  try {
    return await _openPicker(source);
  } finally {
    if (lostPossible) {
      await sharedPreferences.remove(receiptPickerOpenPreference);
    }
  }
}

Future<List<PickedReceiptFile>> _openPicker(ReceiptPhotoSource source) async {
  ImagePicker picker = ImagePicker();
  switch (source) {
    case ReceiptPhotoSource.camera:
      XFile? photo = await picker.pickImage(
        source: ImageSource.camera,
        maxWidth: _pickerMaxSide,
        maxHeight: _pickerMaxSide,
        requestFullMetadata: false,
      );
      if (photo == null) return [];
      return [
        PickedReceiptFile(name: photo.name, bytes: await photo.readAsBytes())
      ];
    case ReceiptPhotoSource.gallery:
      List<XFile> photos = await picker.pickMultiImage(
        maxWidth: _pickerMaxSide,
        maxHeight: _pickerMaxSide,
        limit: receiptPhotoLimit,
        requestFullMetadata: false,
      );
      return [
        for (XFile photo in photos.take(receiptPhotoLimit))
          PickedReceiptFile(name: photo.name, bytes: await photo.readAsBytes())
      ];
    case ReceiptPhotoSource.file:
      List<PlatformFile> files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: receiptFileExtensions,
      );
      return [
        for (PlatformFile file in files.take(receiptPhotoLimit))
          PickedReceiptFile(name: file.name, bytes: await file.readAsBytes())
      ];
  }
}

// Returns the photos of a receipt that the camera or the gallery delivered after Android had ended the
// app to free memory, or an empty list. Android hands them over once.
Future<List<PickedReceiptFile>> readLostReceiptFiles() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return [];
  // Without the flag, a lost photo belongs to another picker, such as Add Attachment.
  if (sharedPreferences.getBool(receiptPickerOpenPreference) != true) return [];
  await sharedPreferences.remove(receiptPickerOpenPreference);
  LostDataResponse lost = await ImagePicker().retrieveLostData();
  List<XFile> photos = lost.files ?? [if (lost.file != null) lost.file!];
  return [
    for (XFile photo in photos.take(receiptPhotoLimit))
      PickedReceiptFile(name: photo.name, bytes: await photo.readAsBytes())
  ];
}

// The reader the app calls at startup. Tests replace it.
Future<List<PickedReceiptFile>> Function() lostReceiptFilesReader =
    readLostReceiptFiles;

// The picker the receipt scan calls. Tests replace it with one that returns files they made.
Future<List<PickedReceiptFile>> Function(ReceiptPhotoSource source)
    receiptFilesPicker = pickReceiptFiles;

// Decodes a photo. A JPEG is scaled down on the way, as far as receiptPhotoMaxSide allows, because a decoded
// photo takes three bytes for each of its pixels.
@visibleForTesting
img.Image? decodeReceiptPhoto(Uint8List bytes) {
  img.JpegDecoder jpeg = img.JpegDecoder();
  if (!jpeg.isValidFile(bytes)) return img.decodeImage(bytes);
  img.DecodeInfo? info = jpeg.startDecode(bytes);
  if (info == null) return null;
  int scale = jpegDecodeScale(max(info.width, info.height), receiptPhotoMaxSide);
  return img.JpegDecoder(scale: scale).decode(bytes);
}

// Prepares one photo for Gemini: turned upright by its EXIF orientation, scaled so its long side is
// at most receiptPhotoMaxSide, and encoded again as a JPEG without the EXIF block, so the location and
// the device stay on the phone. Throws a ReceiptPhotoException when the bytes are not an image.
AiAttachment prepareReceiptImage(Uint8List bytes, {required String name}) {
  img.Image? decoded;
  try {
    decoded = decodeReceiptPhoto(bytes);
  } catch (e) {
    decoded = null;
  }
  if (decoded == null) throw ReceiptPhotoException(name);
  return _receiptJpeg(img.bakeOrientation(decoded), name: name);
}

// Scales an upright photo and encodes it as the JPEG that is sent.
AiAttachment _receiptJpeg(img.Image upright, {required String name}) {
  int longSide = max(upright.width, upright.height);
  if (longSide > receiptPhotoMaxSide) {
    upright = upright.width >= upright.height
        ? img.copyResize(upright,
            width: receiptPhotoMaxSide, interpolation: img.Interpolation.average)
        : img.copyResize(upright,
            height: receiptPhotoMaxSide,
            interpolation: img.Interpolation.average);
  }
  upright.exif = img.ExifData();
  Uint8List jpeg = img.encodeJpg(upright, quality: 85);
  return AiAttachment(
    name: name,
    mimeType: "image/jpeg",
    bytes: jpeg,
    width: upright.width,
    height: upright.height,
  );
}

AiAttachment _prepareInBackground(Map<String, Object> args) =>
    prepareReceiptImage(args["bytes"] as Uint8List, name: args["name"] as String);

AiAttachment _preparePixelsInBackground(Map<String, Object> args) {
  Uint8List rgba = args["rgba"] as Uint8List;
  return _receiptJpeg(
    img.Image.fromBytes(
      width: args["width"] as int,
      height: args["height"] as int,
      bytes: rgba.buffer,
      bytesOffset: rgba.offsetInBytes,
      numChannels: 4,
    ),
    name: args["name"] as String,
  );
}

Future<AiAttachment> _prepareImage(Uint8List bytes, String name) async {
  if (!needsPlatformDecoder(bytes)) {
    return await compute(_prepareInBackground, {"bytes": bytes, "name": name});
  }
  PhotoPixels photo = await platformPhotoDecoder(bytes);
  return await compute(_preparePixelsInBackground, {
    "rgba": photo.rgba,
    "width": photo.width,
    "height": photo.height,
    "name": name,
  });
}

// Prepares the picked files in order, named receipt-1.jpg, receipt-2.jpg… A PDF is sent as it is.
// Images are decoded off the main isolate where the platform has one, except AVIF and HEIC photos, which
// the platform decodes.
Future<List<AiAttachment>> prepareReceiptFiles(
    List<PickedReceiptFile> files) async {
  List<AiAttachment> prepared = [];
  for (int i = 0; i < files.length; i++) {
    PickedReceiptFile file = files[i];
    String base = "receipt-${i + 1}";
    if (file.isPdf) {
      prepared.add(AiAttachment(
          name: base + ".pdf", mimeType: "application/pdf", bytes: file.bytes));
      continue;
    }
    try {
      prepared.add(await _prepareImage(file.bytes, base + ".jpg"));
    } catch (e) {
      print("Error reading a receipt photo: " + e.toString());
      // An error thrown in another isolate can arrive as a RemoteError, so any failure counts.
      throw ReceiptPhotoException(file.name);
    }
  }
  return prepared;
}

// The receipt files to upload when the composite is saved, in order. With compress set, each photo
// starts again from the file the user picked and follows the compression settings. Otherwise, and for
// a PDF or a photo that can't be compressed, the copy sent to Gemini goes up: scaled to
// receiptPhotoMaxSide, as JPEG, without EXIF data.
Future<List<PreparedAttachment>> receiptAttachments(
  List<AiAttachment> photos,
  List<PickedReceiptFile> originals, {
  required bool compress,
}) async {
  List<PreparedAttachment> files = [];
  for (int i = 0; i < photos.length; i++) {
    AiAttachment photo = photos[i];
    if (compress && i < originals.length && !originals[i].isPdf) {
      PreparedAttachment compressed = await prepareAttachment(
          originals[i].bytes,
          name: photo.name,
          compress: true);
      if (compressed.compressed) {
        files.add(compressed);
        continue;
      }
    }
    files.add(PreparedAttachment(name: photo.name, bytes: photo.bytes));
  }
  return files;
}
