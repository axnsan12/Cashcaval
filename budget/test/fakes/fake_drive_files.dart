import 'dart:typed_data';

import 'package:budget/struct/driveFolders.dart';
import 'package:googleapis/drive/v3.dart' as drive;

// An in-memory Drive that understands the queries Cashcaval sends.
class FakeDriveFiles implements DriveFiles {
  final Map<String, (drive.File file, String space, bool trashed)> files = {};
  int _nextId = 0;
  int creates = 0;

  String add(drive.File file, {String space = "drive", bool trashed = false}) {
    String id = "f${_nextId++}";
    files[id] = (file..id = id, space, trashed);
    return id;
  }

  bool _matches(drive.File file, bool trashed, String condition) {
    RegExpMatch? match;
    if ((match = RegExp(r"^mimeType (!?=) '(.*)'$").firstMatch(condition)) !=
        null) {
      bool equal = file.mimeType == match!.group(2);
      return match.group(1) == "=" ? equal : !equal;
    }
    if ((match = RegExp(r"^name = '(.*)'$").firstMatch(condition)) != null) {
      return file.name == match!.group(1);
    }
    if (condition == "trashed = false") return !trashed;
    if ((match = RegExp(r"^'(.*)' in parents$").firstMatch(condition)) !=
        null) {
      return file.parents?.contains(match!.group(1)) ?? false;
    }
    throw "Unknown condition: $condition";
  }

  @override
  Future<List<drive.File>> list(
    String query, {
    String spaces = "drive",
  }) async => [
    for ((drive.File, String, bool) entry in files.values)
      if (entry.$2 == spaces &&
          query
              .split(" and ")
              .every((c) => _matches(entry.$1, entry.$3, c.trim())))
        entry.$1,
  ];

  // The media of each uploaded file, by file id.
  final Map<String, drive.Media> media = {};
  // How many of the next creates fail, as when the network drops.
  int failingCreates = 0;

  @override
  Future<drive.File> create(drive.File file, {drive.Media? media}) async {
    if (failingCreates > 0) {
      failingCreates--;
      throw "Drive is unreachable";
    }
    creates++;
    String id = add(file);
    if (media != null) {
      this.media[id] = media;
      file.size = media.length?.toString();
    }
    return file;
  }

  // The content of each file that can be downloaded, by file id.
  final Map<String, Uint8List> contents = {};
  // Thrown by every details and download while set, as when the network is down.
  Object? readFailure;
  int downloads = 0;

  // Adds a file with content and returns its id. The id is long enough for a Drive link.
  String addContent(String name, Uint8List content, {String? mimeType}) {
    String id = "drive-file-${_nextId++}";
    drive.File file = drive.File()
      ..id = id
      ..name = name
      ..mimeType = mimeType
      ..size = content.length.toString();
    files[id] = (file, "drive", false);
    contents[id] = content;
    return id;
  }

  // Moves a file to Drive's trash. It is in no list any more, and its details and content can still be read.
  void trash(String fileId) => files[fileId] = (files[fileId]!.$1, files[fileId]!.$2, true);

  // Drive answers 404 for a deleted file and for one outside the drive.file scope alike.
  drive.File _readable(String fileId) {
    if (readFailure != null) throw readFailure!;
    drive.File? file = files[fileId]?.$1;
    if (file == null) {
      throw drive.DetailedApiRequestError(404, "File not found: $fileId.");
    }
    return file;
  }

  @override
  Future<drive.File> details(String fileId) async => _readable(fileId);

  @override
  Future<Uint8List> download(String fileId,
      {void Function(int bytes)? onReceived}) async {
    _readable(fileId);
    downloads++;
    // The content of an uploaded file can be read from its media only once.
    Uint8List content = contents[fileId] ??= Uint8List.fromList(
      [for (List<int> chunk in await media[fileId]!.stream.toList()) ...chunk],
    );
    onReceived?.call(content.length);
    return content;
  }

  @override
  Future<void> delete(String fileId) async => files.remove(fileId);

  @override
  void close() {}
}
