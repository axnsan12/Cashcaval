import 'dart:typed_data';

import 'package:googleapis/drive/v3.dart' as drive;

// How long Drive may take to send the next part of a file.
const Duration _downloadTimeout = Duration(seconds: 30);

// The Drive calls that Cashcaval's folders, cloud backups and attachments need. DriveApiFiles talks to
// Google Drive; tests use a fake.
abstract class DriveFiles {
  Future<List<drive.File>> list(String query, {String spaces = "drive"});
  // Returns the file's id, name, mimeType and size. Throws a DetailedApiRequestError with status 404 for a
  // file that is gone or that Cashcaval may not see.
  Future<drive.File> details(String fileId);
  // Returns the file's content. Calls onReceived with the number of bytes that have arrived. Throws a
  // TimeoutException when Drive stops sending.
  Future<Uint8List> download(String fileId, {void Function(int bytes)? onReceived});
  Future<drive.File> create(drive.File file, {drive.Media? media});
  Future<void> delete(String fileId);
  // Ends the connection to Drive, with the request that runs.
  void close();
}

class DriveApiFiles implements DriveFiles {
  DriveApiFiles(this.api, {this.onClose});
  final drive.DriveApi api;
  final void Function()? onClose;

  @override
  void close() => onClose?.call();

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
  Future<drive.File> details(String fileId) async =>
      await api.files.get(fileId, $fields: 'id, name, mimeType, size')
          as drive.File;

  @override
  Future<Uint8List> download(String fileId,
      {void Function(int bytes)? onReceived}) async {
    drive.Media media = await api.files.get(fileId,
        downloadOptions: drive.DownloadOptions.fullMedia) as drive.Media;
    BytesBuilder content = BytesBuilder(copy: false);
    await for (List<int> chunk in media.stream.timeout(_downloadTimeout)) {
      content.add(chunk);
      onReceived?.call(content.length);
    }
    return content.takeBytes();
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

// Returns the id of the folder `name`, inside `parentId` when given, or null when Cashcaval can see none. Under the
// drive.file scope, Cashcaval sees only folders it created.
Future<String?> findDriveFolder(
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
  return (await files.list(query)).firstOrNull?.id;
}

// Returns the id of the folder `name`, inside `parentId` when given, and creates the folder when
// Cashcaval can see none.
Future<String> findOrCreateDriveFolder(
  DriveFiles files,
  String name, {
  String? parentId,
}) async {
  String? found = await findDriveFolder(files, name, parentId: parentId);
  if (found != null) return found;
  drive.File folder = drive.File()
    ..name = name
    ..mimeType = driveFolderMimeType;
  if (parentId != null) folder.parents = [parentId];
  drive.File created = await files.create(folder);
  if (created.id == null) throw "Folder could not be created in Google Drive";
  return created.id!;
}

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
