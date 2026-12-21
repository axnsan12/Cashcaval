import 'dart:math';

import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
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

  @override
  String toString() => "ReceiptPhotoException($name)";
}

enum ReceiptPhotoSource { camera, gallery, file }

// Opens the camera, the gallery or the file picker. Returns the picked files, at most
// receiptPhotoLimit, or an empty list when the user picks nothing.
Future<List<PickedReceiptFile>> pickReceiptFiles(
    ReceiptPhotoSource source) async {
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

// The picker the receipt scan calls. Tests replace it with one that returns files they made.
Future<List<PickedReceiptFile>> Function(ReceiptPhotoSource source)
    receiptFilesPicker = pickReceiptFiles;

// Prepares one photo for Gemini: turned upright by its EXIF orientation, scaled so its long side is
// at most receiptPhotoMaxSide, and encoded again as a JPEG without the EXIF block, so the location and
// the device stay on the phone. Throws a ReceiptPhotoException when the bytes are not an image.
GeminiAttachment prepareReceiptImage(Uint8List bytes, {required String name}) {
  img.Image? decoded;
  try {
    decoded = img.decodeImage(bytes);
  } catch (e) {
    decoded = null;
  }
  if (decoded == null) throw ReceiptPhotoException(name);
  img.Image upright = img.bakeOrientation(decoded);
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
  return GeminiAttachment(
    name: name,
    mimeType: "image/jpeg",
    bytes: jpeg,
    width: upright.width,
    height: upright.height,
  );
}

GeminiAttachment _prepareInBackground(Map<String, Object> args) =>
    prepareReceiptImage(args["bytes"] as Uint8List, name: args["name"] as String);

// Prepares the picked files in order, named receipt-1.jpg, receipt-2.jpg… A PDF is sent as it is.
// Images are decoded off the main isolate where the platform has one.
Future<List<GeminiAttachment>> prepareReceiptFiles(
    List<PickedReceiptFile> files) async {
  List<GeminiAttachment> prepared = [];
  for (int i = 0; i < files.length; i++) {
    PickedReceiptFile file = files[i];
    String base = "receipt-${i + 1}";
    if (file.isPdf) {
      prepared.add(GeminiAttachment(
          name: base + ".pdf", mimeType: "application/pdf", bytes: file.bytes));
      continue;
    }
    try {
      prepared.add(await compute(
          _prepareInBackground, {"bytes": file.bytes, "name": base + ".jpg"}));
    } catch (e) {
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
  List<GeminiAttachment> photos,
  List<PickedReceiptFile> originals, {
  required bool compress,
}) async {
  List<PreparedAttachment> files = [];
  for (int i = 0; i < photos.length; i++) {
    GeminiAttachment photo = photos[i];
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
