import 'dart:math';

import 'package:budget/struct/settings.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_avif_platform_interface/flutter_avif_platform_interface.dart'
    as avif;
import 'package:image/image.dart' as img;

// Compression of photo attachments: the settings, the quality of each format, and the step that
// prepares a picked file before it is uploaded.

// The default of the Compress box on each upload.
const String attachmentCompressSetting = "attachmentCompress";
// The longest the shorter side of a compressed photo may be, in pixels.
const String attachmentCompressMaxSideSetting = "attachmentCompressMaxSide";
// "avif" or "jpeg".
const String attachmentCompressFormatSetting = "attachmentCompressFormat";

// The sizes the settings offer, by the shorter side. Capping the shorter side keeps a long receipt
// readable: a 1080 px wide photo of it stays as tall as the photo allows.
const List<int> attachmentCompressSizes = [720, 1080, 1440, 2160];
const int defaultAttachmentCompressMaxSide = 1080;

enum AttachmentFormat { avif, jpeg }

extension AttachmentFormatNames on AttachmentFormat {
  String get settingValue => name;
  String get label => this == AttachmentFormat.avif ? "AVIF" : "JPEG";
  String get extension => this == AttachmentFormat.avif ? "avif" : "jpg";
  String get mimeType =>
      this == AttachmentFormat.avif ? "image/avif" : "image/jpeg";
}

AttachmentFormat attachmentFormatFromSetting(Object? value) =>
    value == AttachmentFormat.jpeg.settingValue
        ? AttachmentFormat.jpeg
        : AttachmentFormat.avif;

// The quality of each format. Every compressed photo uses these values.
abstract final class AttachmentQuality {
  // JPEG quality, from 1 to 100.
  static const int jpeg = 80;

  // libavif quantizers, from 0 (lossless) to 63 (smallest file). The encoder picks one in this range
  // for each part of the photo.
  static const int avifMinQuantizer = 20;
  static const int avifMaxQuantizer = 32;

  // libavif speed, from 0 (slowest, smallest file) to 10 (fastest). The fastest speed encodes a
  // 1080 x 1440 photo in about half the time of speed 8, and its file is still about half the size of
  // the JPEG.
  static const int avifSpeed = 10;

  // Threads for the encoder.
  static const int avifThreads = 4;
}

// The size and format the settings ask for.
class AttachmentCompression {
  const AttachmentCompression({
    this.maxSide = defaultAttachmentCompressMaxSide,
    this.format = AttachmentFormat.avif,
  });

  factory AttachmentCompression.fromSettings([Map<String, dynamic>? settings]) {
    settings ??= appStateSettings;
    Object? side = settings[attachmentCompressMaxSideSetting];
    return AttachmentCompression(
      maxSide: side is int && side > 0 ? side : defaultAttachmentCompressMaxSide,
      format:
          attachmentFormatFromSetting(settings[attachmentCompressFormatSetting]),
    );
  }

  final int maxSide;
  final AttachmentFormat format;
}

// Whether the Compress box starts ticked.
bool compressAttachmentsByDefault() =>
    appStateSettings[attachmentCompressSetting] != false;

// A file ready to upload: compressed, or the picked file as it is.
class PreparedAttachment {
  const PreparedAttachment({
    required this.name,
    required this.bytes,
    this.format,
  });

  final String name;
  final Uint8List bytes;

  // The format the photo was encoded in. Null when the file is uploaded as it was picked.
  final AttachmentFormat? format;

  bool get compressed => format != null;
}

// Returns whether this device can encode AVIF: Android 12 and later, with libavif. Older Android
// versions can't show AVIF photos in the app, so they save JPEG. The web build saves JPEG too: browsers
// can't encode AVIF, and libavif compiled to WebAssembly takes about 20 seconds a photo and shifts its
// colours. Other platforms have no encoder in the app.
Future<bool> deviceEncodesAvif() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
  AndroidDeviceInfo info = await DeviceInfoPlugin().androidInfo;
  return info.version.sdkInt >= 31;
}

// The AVIF check that compression calls. Tests replace it.
Future<bool> Function() avifEncodingAvailable = deviceEncodesAvif;

// Encodes RGBA pixels as AVIF with libavif, without any metadata.
Future<Uint8List> encodeAvifWithLibavif(
    Uint8List rgba, int width, int height) {
  return avif.FlutterAvifPlatform.api.encodeAvif(
    width: width,
    height: height,
    speed: AttachmentQuality.avifSpeed,
    maxThreads: AttachmentQuality.avifThreads,
    timescale: 1,
    maxQuantizer: AttachmentQuality.avifMaxQuantizer,
    minQuantizer: AttachmentQuality.avifMinQuantizer,
    maxQuantizerAlpha: AttachmentQuality.avifMaxQuantizer,
    minQuantizerAlpha: AttachmentQuality.avifMinQuantizer,
    imageSequence: [avif.EncodeFrame(data: rgba, durationInTimescale: 1)],
    exifData: Uint8List(0),
  );
}

// The AVIF encoder that compression calls. Tests replace it.
Future<Uint8List> Function(Uint8List rgba, int width, int height) avifEncoder =
    encodeAvifWithLibavif;

// Returns the decoder for a still photo the app can compress: JPEG, PNG, WebP or BMP with one frame.
// Returns null for anything else, such as a PDF, a HEIC photo or an animation.
img.Decoder? stillPhotoDecoder(Uint8List bytes) {
  for (img.Decoder decoder in [
    img.JpegDecoder(),
    img.PngDecoder(),
    img.WebPDecoder(),
    img.BmpDecoder(),
  ]) {
    bool valid;
    try {
      valid = decoder.isValidFile(bytes);
    } catch (e) {
      valid = false;
    }
    if (!valid) continue;
    if (decoder is img.JpegDecoder) return decoder;
    img.DecodeInfo? info;
    try {
      info = decoder.startDecode(bytes);
    } catch (e) {
      info = null;
    }
    if (info == null || info.numFrames > 1) return null;
    return decoder;
  }
  return null;
}

bool isCompressiblePhoto(Uint8List bytes) => stillPhotoDecoder(bytes) != null;

// The largest factor a JPEG can be scaled down by while it is decoded, so its shorter side stays at
// least maxSide.
int jpegDecodeScale(int width, int height, int maxSide) {
  int shortSide = min(width, height);
  for (int scale in [8, 4, 2]) {
    if ((shortSide / scale).ceil() >= maxSide) return scale;
  }
  return 1;
}

// A photo turned upright, scaled down and stripped of its metadata, before it is encoded.
class ScaledPhoto {
  const ScaledPhoto({
    required this.width,
    required this.height,
    required this.bytes,
    required this.format,
    required this.resized,
    required this.hadMetadata,
  });

  final int width;
  final int height;

  // The encoded JPEG, or the RGBA pixels when the photo is to be encoded as AVIF.
  final Uint8List bytes;
  final AttachmentFormat format;

  // Whether the photo was larger than the size the settings allow.
  final bool resized;

  // Whether the picked file carried EXIF data, such as the place it was taken.
  final bool hadMetadata;
}

// Decodes a still photo, turns it upright by its EXIF orientation, scales it so its shorter side is at
// most maxSide, and drops its EXIF data. Transparent parts become white. For JPEG it encodes the
// result; for AVIF it returns the RGBA pixels. Returns null when the bytes are not a still photo the
// app can read.
ScaledPhoto? scalePhoto(Uint8List bytes,
    {required int maxSide, required AttachmentFormat format}) {
  img.Decoder? decoder = stillPhotoDecoder(bytes);
  if (decoder == null) return null;
  img.Image? decoded;
  // The shorter side of the photo as stored, before any scaling.
  int sourceShortSide = 0;
  try {
    if (decoder is img.JpegDecoder) {
      img.DecodeInfo? info = img.JpegDecoder().startDecode(bytes);
      int scale = 1;
      if (info != null) {
        scale = jpegDecodeScale(info.width, info.height, maxSide);
        sourceShortSide = min(info.width, info.height);
      }
      decoded = img.JpegDecoder(scale: scale).decode(bytes);
    } else {
      decoded = decoder.decode(bytes);
    }
  } catch (e) {
    decoded = null;
  }
  if (decoded == null) return null;
  sourceShortSide = max(sourceShortSide, min(decoded.width, decoded.height));

  bool hadMetadata = !decoded.exif.isEmpty;
  img.Image photo = img.bakeOrientation(decoded);
  photo.exif = img.ExifData();

  int shortSide = min(photo.width, photo.height);
  bool resized = sourceShortSide > maxSide;
  if (shortSide > maxSide) {
    double factor = maxSide / shortSide;
    photo = img.copyResize(
      photo,
      width: max(1, (photo.width * factor).round()),
      height: max(1, (photo.height * factor).round()),
      interpolation: img.Interpolation.average,
    );
  }

  bool transparent = photo.hasAlpha || photo.palette?.numChannels == 4;
  if (transparent) {
    img.Image background = img.Image(
        width: photo.width, height: photo.height, numChannels: 3);
    img.fill(background, color: img.ColorRgb8(255, 255, 255));
    photo = img.compositeImage(background,
        photo.convert(format: img.Format.uint8, numChannels: 4));
  } else if (photo.format != img.Format.uint8 ||
      photo.numChannels != 3 ||
      photo.hasPalette) {
    photo = photo.convert(format: img.Format.uint8, numChannels: 3);
  }

  Uint8List out = format == AttachmentFormat.jpeg
      ? img.encodeJpg(photo,
          quality: AttachmentQuality.jpeg, chroma: img.JpegChroma.yuv420)
      : photo.getBytes(order: img.ChannelOrder.rgba, alpha: 255);
  return ScaledPhoto(
    width: photo.width,
    height: photo.height,
    bytes: out,
    format: format,
    resized: resized,
    hadMetadata: hadMetadata,
  );
}

ScaledPhoto? _scaleInBackground(Map<String, Object> args) => scalePhoto(
      args["bytes"] as Uint8List,
      maxSide: args["maxSide"] as int,
      format: AttachmentFormat.values[args["format"] as int],
    );

Future<ScaledPhoto?> _scale(
    Uint8List bytes, int maxSide, AttachmentFormat format) async {
  try {
    return await compute(_scaleInBackground, {
      "bytes": bytes,
      "maxSide": maxSide,
      "format": format.index,
    });
  } catch (e) {
    // An error thrown in another isolate can arrive as a RemoteError, so any failure counts.
    return null;
  }
}

// Gives a file name the extension of its new format: "IMG_1.png" becomes "IMG_1.avif".
String nameWithExtension(String name, String extension) {
  int slash = max(name.lastIndexOf("/"), name.lastIndexOf("\\"));
  String base = name.substring(slash + 1);
  int dot = base.lastIndexOf(".");
  if (dot >= 0) base = base.substring(0, dot);
  if (base.isEmpty) base = "photo";
  return base + "." + extension;
}

// Prepares a picked file for upload. Unless compress is set, or when the file is not a still photo,
// the file goes up as it is. A compressed photo is encoded in the format the settings ask for, or as
// JPEG when this device can't encode AVIF. The picked file is kept when it carries no EXIF data, needs
// no scaling and is no larger than the compressed copy.
Future<PreparedAttachment> prepareAttachment(
  Uint8List bytes, {
  required String name,
  required bool compress,
  AttachmentCompression? options,
}) async {
  PreparedAttachment asPicked = PreparedAttachment(name: name, bytes: bytes);
  if (!compress) return asPicked;
  options ??= AttachmentCompression.fromSettings();
  Stopwatch timer = Stopwatch()..start();

  AttachmentFormat format = options.format;
  if (format == AttachmentFormat.avif && !await _avifAvailable()) {
    format = AttachmentFormat.jpeg;
  }

  ScaledPhoto? scaled = await _scale(bytes, options.maxSide, format);
  if (scaled == null) return asPicked;

  Uint8List? encoded;
  if (scaled.format == AttachmentFormat.avif) {
    try {
      encoded = await avifEncoder(scaled.bytes, scaled.width, scaled.height);
    } catch (e) {
      print("AVIF encoding failed, saving JPEG instead: " + e.toString());
      encoded = null;
    }
    if (encoded == null || encoded.isEmpty) {
      format = AttachmentFormat.jpeg;
      scaled = await _scale(bytes, options.maxSide, format);
      if (scaled == null) return asPicked;
      encoded = scaled.bytes;
    }
  } else {
    encoded = scaled.bytes;
  }

  print("Compressed an attachment from " +
      bytes.length.toString() +
      " to " +
      encoded.length.toString() +
      " bytes, " +
      format.label +
      " " +
      scaled.width.toString() +
      "x" +
      scaled.height.toString() +
      ", in " +
      timer.elapsedMilliseconds.toString() +
      " ms");
  if (!scaled.resized &&
      !scaled.hadMetadata &&
      bytes.length <= encoded.length) {
    return asPicked;
  }
  return PreparedAttachment(
    name: nameWithExtension(name, format.extension),
    bytes: encoded,
    format: format,
  );
}

Future<bool> _avifAvailable() async {
  try {
    return await avifEncodingAvailable();
  } catch (e) {
    return false;
  }
}
