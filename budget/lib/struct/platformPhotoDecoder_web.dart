import 'dart:js_interop';
import 'dart:typed_data';

import 'package:budget/struct/photoPixels.dart';
import 'package:web/web.dart' as web;

// Decodes a photo and turns it upright by its orientation. Throws when the browser can't read the format,
// such as HEIC outside Safari. Draws the photo on a canvas of its own, because Flutter's web engine fails to
// decode AVIF photos.
Future<PhotoPixels> decodePhotoOnPlatform(Uint8List bytes) async {
  web.ImageBitmap bitmap = await web.window
      .createImageBitmap(web.Blob([bytes.toJS].toJS))
      .toDart;
  try {
    web.HTMLCanvasElement canvas = web.HTMLCanvasElement()
      ..width = bitmap.width
      ..height = bitmap.height;
    web.CanvasRenderingContext2D context =
        canvas.getContext("2d") as web.CanvasRenderingContext2D;
    context.drawImage(bitmap, 0, 0);
    Uint8List rgba = Uint8List.sublistView(context
        .getImageData(0, 0, bitmap.width, bitmap.height)
        .data
        .toDart);
    PhotoPixels photo =
        PhotoPixels(width: bitmap.width, height: bitmap.height, rgba: rgba);
    // An empty canvas gives its memory back at once.
    canvas
      ..width = 0
      ..height = 0;
    return photo;
  } finally {
    bitmap.close();
  }
}
