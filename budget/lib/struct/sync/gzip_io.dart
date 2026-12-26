import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

Future<Uint8List> compressGzip(Uint8List bytes) =>
    Isolate.run(() => Uint8List.fromList(gzip.encode(bytes)));

// Throws when the bytes aren't gzip.
Future<Uint8List> decompressGzip(Uint8List bytes) =>
    Isolate.run(() => Uint8List.fromList(gzip.decode(bytes)));
