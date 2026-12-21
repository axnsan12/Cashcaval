import 'dart:typed_data';

import 'package:budget/struct/sharedSync.dart';
import 'package:googleapis/drive/v3.dart' as drive;

const String _folderMimeType = "application/vnd.google-apps.folder";

// The sync folder in the Google Drive appDataFolder. The folder is looked up on the first call and
// created when it does not exist yet.
class DriveSyncRemote implements SyncRemote {
  DriveSyncRemote(this.driveApi);

  final drive.DriveApi driveApi;
  String? _folderId;

  Future<String> _folder() async {
    if (_folderId != null) return _folderId!;
    drive.FileList folders = await driveApi.files.list(
      spaces: "appDataFolder",
      q: "name = '$syncFolderName' and mimeType = '$_folderMimeType' "
          "and 'appDataFolder' in parents and trashed = false",
      $fields: "files(id, createdTime)",
    );
    List<drive.File> found = List.of(folders.files ?? [])
      ..sort((a, b) => (a.createdTime ?? DateTime(0))
          .compareTo(b.createdTime ?? DateTime(0)));
    if (found.isNotEmpty) return _folderId = found.first.id!;

    drive.File created = await driveApi.files.create(
      drive.File(
        name: syncFolderName,
        mimeType: _folderMimeType,
        parents: ["appDataFolder"],
      ),
      $fields: "id",
    );
    return _folderId = created.id!;
  }

  @override
  Future<List<RemoteFile>> listFiles() async {
    String folderId = await _folder();
    List<RemoteFile> files = [];
    String? pageToken;
    do {
      drive.FileList page = await driveApi.files.list(
        spaces: "appDataFolder",
        q: "'$folderId' in parents and trashed = false",
        $fields: "nextPageToken, files(id, name, modifiedTime)",
        pageSize: 1000,
        pageToken: pageToken,
      );
      for (drive.File file in page.files ?? []) {
        if (file.id == null || file.name == null) continue;
        files.add(RemoteFile(
          id: file.id!,
          name: file.name!,
          modifiedTime: file.modifiedTime ?? DateTime(0),
        ));
      }
      pageToken = page.nextPageToken;
    } while (pageToken != null);
    return files;
  }

  @override
  Future<Uint8List> download(String fileId) async {
    drive.Media media = await driveApi.files.get(fileId,
        downloadOptions: drive.DownloadOptions.fullMedia) as drive.Media;
    BytesBuilder bytes = BytesBuilder(copy: false);
    await for (List<int> chunk in media.stream) {
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  @override
  Future<String> upload(String name, String mimeType, Uint8List bytes) async {
    drive.File created = await driveApi.files.create(
      drive.File(
        name: name,
        mimeType: mimeType,
        parents: [await _folder()],
        modifiedTime: DateTime.now().toUtc(),
      ),
      uploadMedia: drive.Media(Stream.value(bytes), bytes.length,
          contentType: mimeType),
      $fields: "id",
    );
    return created.id!;
  }

  @override
  Future<void> rename(String fileId, String name) async {
    await driveApi.files.update(drive.File(name: name), fileId, $fields: "id");
  }

  @override
  Future<void> delete(String fileId) async {
    await driveApi.files.delete(fileId);
  }

  @override
  Future<void> touch(String fileId) async {
    await driveApi.files.update(
        drive.File(modifiedTime: DateTime.now().toUtc()), fileId,
        $fields: "id");
  }
}
