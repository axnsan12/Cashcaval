import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:budget/struct/photoPixels.dart';

// Decodes a photo and turns it upright by its orientation. Throws when the platform can't read the format,
// such as AVIF on Android 11.
Future<PhotoPixels> decodePhotoOnPlatform(Uint8List bytes) async {
  ui.Codec codec = await ui.instantiateImageCodec(bytes);
  try {
    ui.Image image = (await codec.getNextFrame()).image;
    try {
      ByteData? pixels = await image.toByteData();
      return PhotoPixels(
        width: image.width,
        height: image.height,
        rgba: Uint8List.sublistView(pixels!),
      );
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}
