import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:googleapis/drive/v3.dart' as drive;

// Access to the Drive files of attachments imported from Cashew. Cashew uploads each attachment into a
// "Cashew" folder in My Drive and appends its link to the transaction's note. Cashcaval's Cloud project did
// not create those files, so the drive.file scope does not cover them and Drive answers 404. A file the
// user picks in Google's file picker joins the files drive.file covers, so Cashcaval needs no broader scope.

// The first startup after an import of a Cashew file offers access to these files. Importing a file sets
// this setting to whether the file came from Cashew, and that startup clears it. A device setting:
// restores and sync keep this device's value.
const String cashewAttachmentsOfferSetting = "cashewAttachmentsOfferPending";

final RegExp _driveLink = RegExp(r'https?://(?:drive|docs)\.google\.com/\S+');
final RegExp _pathId = RegExp(r'/d/([a-zA-Z0-9_-]{10,})');
final RegExp _queryId = RegExp(r'[?&]id=([a-zA-Z0-9_-]{10,})');

// The Drive file id in a link such as https://drive.google.com/file/d/<id>/view?usp=drivesdk, or
// open?id=<id>.
String? driveFileIdOf(String url) {
  return _pathId.firstMatch(url)?.group(1) ??
      _queryId.firstMatch(url)?.group(1);
}

// The ids of the Drive files linked in the notes, each once, in the order they first appear.
List<String> driveFileIdsInNotes(Iterable<String?> notes) {
  Set<String> ids = {};
  for (String? note in notes) {
    if (note == null) continue;
    for (RegExpMatch link in _driveLink.allMatches(note)) {
      String? id = driveFileIdOf(link.group(0)!);
      if (id != null) ids.add(id);
    }
  }
  return ids.toList();
}

// Returns the ids `canRead` reports as unreadable, in their order. `canRead` answers false when Drive
// does not let Cashcaval see the file; other errors pass through.
Future<List<String>> unreadableDriveFiles(
  List<String> ids,
  Future<bool> Function(String id) canRead,
) async {
  List<String> unreadable = [];
  for (String id in ids) {
    if (!await canRead(id)) unreadable.add(id);
  }
  return unreadable;
}

// Asks Drive whether Cashcaval may read a file. Drive answers 404 for a file outside drive.file.
Future<bool> Function(String id) driveReadCheck(drive.DriveApi api) =>
    (String id) async {
      try {
        await api.files.get(id, $fields: "id");
        return true;
      } on drive.DetailedApiRequestError catch (error) {
        if (error.status == 404) return false;
        rethrow;
      }
    };

// How many files one picker shows. A long list of ids makes a long request, so larger sets open the
// picker more than once.
const int drivePickerBatchSize = 50;

List<List<String>> drivePickerBatches(List<String> ids) => [
  for (int start = 0; start < ids.length; start += drivePickerBatchSize)
    ids.sublist(start, (start + drivePickerBatchSize).clamp(0, ids.length)),
];

const MethodChannel _pickerChannel = MethodChannel(
  "me.cvjd.cashcaval/drive_picker",
);

// Google's file picker runs through the Android app's Play services. The web build has no picker yet.
bool get canPickDriveFiles =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

// Opens Google's file picker showing the given files, and returns the ids the user picked.
Future<List<String>> pickDriveFiles(
  List<String> fileIds, {
  bool allowFolders = false,
}) async {
  List<dynamic>? picked = await _pickerChannel.invokeMethod<List<dynamic>>(
    "pick",
    {"fileIds": fileIds, "allowFolders": allowFolders},
  );
  return [for (dynamic id in picked ?? []) id.toString()];
}
