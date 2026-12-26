import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/struct/sync/gzip.dart';
import 'package:crypto/crypto.dart' show sha256;

// The files of a sync (docs/features/storage.md §5.3): a snapshot of a device's database in gzip, named
// `<device>.<number>.<hash>.sqlite.gz`. The header of the gzip file names the device and gives the time, so a device
// can show them for a file whose database it can't open.

class SyncFileName implements Comparable<SyncFileName> {
  const SyncFileName(this.device, this.number, this.hash);

  // A random key of the installation that wrote the file.
  final String device;
  // Counts up with each file of the device.
  final int number;
  // The start of the SHA-256 of the file.
  final String hash;

  static final RegExp _pattern = RegExp(r'^([0-9a-z]+)\.(\d{1,15})\.([0-9a-f]{16})\.sqlite\.gz$');

  // Returns null for a file that is no sync file, such as a conflict copy of Syncthing.
  static SyncFileName? tryParse(String name) {
    RegExpMatch? match = _pattern.firstMatch(name);
    if (match == null) return null;
    return SyncFileName(match.group(1)!, int.parse(match.group(2)!), match.group(3)!);
  }

  static String hashOf(Uint8List bytes) => sha256.convert(bytes).toString().substring(0, 16);

  @override
  int compareTo(SyncFileName other) =>
      number != other.number ? number.compareTo(other.number) : hash.compareTo(other.hash);

  @override
  bool operator ==(Object other) => other is SyncFileName && other.toString() == toString();

  @override
  int get hashCode => toString().hashCode;

  @override
  String toString() => "$device.$number.$hash.sqlite.gz";
}

// What kind of device wrote a file. The names are part of the format.
enum SyncDeviceKind { phone, web, computer }

// The device that wrote a file, and when, by the storage's clock where it has one.
class SyncFileWriter {
  const SyncFileWriter({required this.name, required this.kind, required this.writtenAt});
  final String name;
  final SyncDeviceKind kind;
  final DateTime writtenAt;
}

// The optional parts of a gzip header (RFC 1952), in their order.
const int _flagHeaderCrc = 2, _flagExtra = 4, _flagName = 8, _flagComment = 16;
const String _extension = ".sqlite";

// Returns the parts of a gzip header, and where the compressed data starts. Throws for bytes that aren't gzip.
({String? name, String? comment, int seconds, int length}) _readHeader(Uint8List bytes) {
  if (bytes.length < 18 || bytes[0] != 0x1f || bytes[1] != 0x8b) throw const FormatException("Not a gzip file");
  int flags = bytes[3];
  int at = 10;
  if (flags & _flagExtra != 0) at += 2 + bytes[at] + (bytes[at + 1] << 8);
  String text() {
    int end = bytes.indexOf(0, at);
    if (end < 0) throw const FormatException("Unfinished gzip header");
    String value = utf8.decode(Uint8List.sublistView(bytes, at, end), allowMalformed: true);
    at = end + 1;
    return value;
  }

  String? name = flags & _flagName != 0 ? text() : null;
  String? comment = flags & _flagComment != 0 ? text() : null;
  if (flags & _flagHeaderCrc != 0) at += 2;
  int seconds = ByteData.sublistView(bytes, 4, 8).getUint32(0, Endian.little);
  return (name: name, comment: comment, seconds: seconds, length: at);
}

// Compresses a snapshot of the database into the file `number` of `device`.
Future<(SyncFileName, Uint8List)> packSyncFile(
  Uint8List database, {
  required String device,
  required int number,
  required SyncFileWriter writer,
}) async {
  Uint8List compressed = await compressGzip(database);
  Uint8List header = Uint8List.fromList([0x1f, 0x8b, 8, _flagName | _flagComment, 0, 0, 0, 0, 0, 255]);
  ByteData.sublistView(header, 4, 8)
      .setUint32(0, writer.writtenAt.millisecondsSinceEpoch ~/ 1000, Endian.little);
  Uint8List bytes = (BytesBuilder(copy: false)
        ..add(header)
        ..add(utf8.encode(writer.name.replaceAll("\u0000", "") + _extension))
        ..addByte(0)
        ..add(utf8.encode(writer.kind.name))
        ..addByte(0)
        ..add(Uint8List.sublistView(compressed, _readHeader(compressed).length)))
      .takeBytes();
  return (SyncFileName(device, number, SyncFileName.hashOf(bytes)), bytes);
}

// Returns the database in a file and the device that wrote it, or null when the content doesn't match the name, as for
// a file that is only half there.
Future<(Uint8List, SyncFileWriter)?> unpackSyncFile(SyncFileName name, Uint8List bytes) async {
  if (SyncFileName.hashOf(bytes) != name.hash) return null;
  try {
    var header = _readHeader(bytes);
    String writer = header.name ?? "";
    return (
      await decompressGzip(bytes),
      SyncFileWriter(
        name: writer.endsWith(_extension) ? writer.substring(0, writer.length - _extension.length) : writer,
        kind: SyncDeviceKind.values.asNameMap()[header.comment] ?? SyncDeviceKind.phone,
        writtenAt: DateTime.fromMillisecondsSinceEpoch(header.seconds * 1000),
      ),
    );
  } catch (e) {
    print("Error reading the sync file $name: " + e.toString());
    return null;
  }
}
