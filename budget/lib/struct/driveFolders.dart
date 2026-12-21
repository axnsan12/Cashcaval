import 'package:googleapis/drive/v3.dart' as drive;

// The Drive calls Cashcaval's folders and cloud backups need. DriveApiFiles talks to Google Drive; tests use
// a fake.
abstract class DriveFiles {
  Future<List<drive.File>> list(String query, {String spaces = "drive"});
  Future<drive.File> create(drive.File file, {drive.Media? media});
  Future<void> delete(String fileId);
}

class DriveApiFiles implements DriveFiles {
  DriveApiFiles(this.api);
  final drive.DriveApi api;

  @override
  Future<List<drive.File>> list(String query, {String spaces = "drive"}) async {
    List<drive.File> files = [];
    String? pageToken;
    do {
      drive.FileList page = await api.files.list(
        q: query,
        spaces: spaces,
        pageToken: pageToken,
        $fields: 'nextPageToken, files(id, name, mimeType, modifiedTime, size, parents)',
      );
      files.addAll(page.files ?? []);
      pageToken = page.nextPageToken;
    } while (pageToken != null);
    return files;
  }

  @override
  Future<drive.File> create(drive.File file, {drive.Media? media}) =>
      api.files.create(
        file,
        uploadMedia: media,
        $fields: 'id, name, modifiedTime, size, parents',
      );

  @override
  Future<void> delete(String fileId) => api.files.delete(fileId);
}

const String driveFolderMimeType = "application/vnd.google-apps.folder";

// The folder in My Drive that holds Cashcaval's attachments and its Backups folder.
const String cashcavalDriveFolderName = "Cashcaval";

String _quotedForQuery(String value) =>
    "'" + value.replaceAll("\\", "\\\\").replaceAll("'", "\\'") + "'";

// Returns the id of the folder `name`, inside `parentId` when given, and creates the folder when
// Cashcaval can see none. Under the drive.file scope, Cashcaval sees only folders it created.
Future<String> findOrCreateDriveFolder(
  DriveFiles files,
  String name, {
  String? parentId,
}) async {
  String query =
      "mimeType = '$driveFolderMimeType' and name = " +
      _quotedForQuery(name) +
      " and trashed = false";
  if (parentId != null) {
    query += " and " + _quotedForQuery(parentId) + " in parents";
  }
  List<drive.File> found = await files.list(query);
  if (found.isNotEmpty && found.first.id != null) return found.first.id!;
  drive.File folder = drive.File()
    ..name = name
    ..mimeType = driveFolderMimeType;
  if (parentId != null) folder.parents = [parentId];
  drive.File created = await files.create(folder);
  if (created.id == null) throw "Folder could not be created in Google Drive";
  return created.id!;
}

Future<String> cashcavalDriveFolderId(DriveFiles files) =>
    findOrCreateDriveFolder(files, cashcavalDriveFolderName);

// Returns the id of the last folder of `path`, a chain of folder names that starts in My Drive, and
// creates each folder Cashcaval can't see.
Future<String> findOrCreateDriveFolderPath(
  DriveFiles files,
  List<String> path,
) async {
  if (path.isEmpty) throw ArgumentError("A Drive folder path needs at least one folder");
  String? parentId;
  for (String name in path) {
    parentId = await findOrCreateDriveFolder(files, name, parentId: parentId);
  }
  return parentId!;
}

// Returns the names of the files that Cashcaval can see in the folder `folderId`.
Future<Set<String>> driveFileNamesIn(DriveFiles files, String folderId) async {
  List<drive.File> found = await files.list(
    _quotedForQuery(folderId) + " in parents and trashed = false",
  );
  return {for (drive.File file in found) if (file.name != null) file.name!};
}
