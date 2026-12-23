import 'dart:typed_data';

// An upright photo as RGBA pixels.
class PhotoPixels {
  const PhotoPixels(
      {required this.width, required this.height, required this.rgba});

  final int width;
  final int height;
  final Uint8List rgba;
}
