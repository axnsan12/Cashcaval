import 'dart:typed_data';

import 'package:budget/struct/photoPixels.dart';
import 'package:budget/struct/platformPhotoDecoder_native.dart'
    if (dart.library.js_interop) 'package:budget/struct/platformPhotoDecoder_web.dart';

export 'package:budget/struct/platformPhotoDecoder_native.dart'
    if (dart.library.js_interop) 'package:budget/struct/platformPhotoDecoder_web.dart';

// AVIF and HEIC photos: the image package decodes neither, and Flutter on the web can't show them. The
// decoders of Android or the browser read them.

// Whether the bytes are an AVIF or HEIC photo. Both start with an "ftyp" box.
bool needsPlatformDecoder(Uint8List bytes) =>
    bytes.length > 12 && String.fromCharCodes(bytes, 4, 8) == "ftyp";

// The decoder that receipt photos and the attachment viewer call. Tests replace it.
Future<PhotoPixels> Function(Uint8List bytes) platformPhotoDecoder =
    decodePhotoOnPlatform;
