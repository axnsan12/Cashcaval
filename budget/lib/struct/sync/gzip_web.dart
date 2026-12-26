import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:archive/archive.dart' show GZipDecoder, GZipEncoder;
import 'package:web/web.dart' as web;

// Browsers from before 2023 have no compression streams. There it runs in Dart, on the page.
final bool _browserCompresses = globalContext.has("CompressionStream");

Future<Uint8List> compressGzip(Uint8List bytes) async {
  if (!_browserCompresses) return GZipEncoder().encodeBytes(bytes);
  web.CompressionStream stream = web.CompressionStream("gzip");
  return _through(bytes, stream.readable, stream.writable);
}

// Throws when the bytes aren't gzip.
Future<Uint8List> decompressGzip(Uint8List bytes) async {
  if (!_browserCompresses) return GZipDecoder().decodeBytes(bytes);
  web.DecompressionStream stream = web.DecompressionStream("gzip");
  return _through(bytes, stream.readable, stream.writable);
}

Future<Uint8List> _through(
  Uint8List bytes,
  web.ReadableStream readable,
  web.WritableStream writable,
) async {
  web.ReadableStream result = web.Blob([bytes.toJS].toJS)
      .stream()
      .pipeThrough(web.ReadableWritablePair(readable: readable, writable: writable));
  JSArrayBuffer buffer = await web.Response(result).arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}
