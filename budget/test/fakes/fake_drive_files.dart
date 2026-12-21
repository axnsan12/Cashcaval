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
    if (media != null) this.media[id] = media;
    return file;
  }

  @override
  Future<void> delete(String fileId) async => files.remove(fileId);
}
