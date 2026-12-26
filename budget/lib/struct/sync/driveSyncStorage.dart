import 'dart:typed_data';

import 'package:budget/struct/sync/sharedDatabaseFolder.dart';
import 'package:budget/struct/sync/syncStorage.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart' show DateFormat;

// Sync in the appDataFolder of Google Drive: the files of the devices in `devices`, and the shared database of the
// versions up to 7.2.0 in `sync`.

const String syncDevicesFolderName = "devices";
const String sharedDatabaseFolderName = "sync";
const String _folderMimeType = "application/vnd.google-apps.folder";

// Measures how far this device's clock is off, from the `Date` header of each answer. Google lets web pages read it.
class _ClockClient extends http.BaseClient {
  _ClockClient(this._client);
  final http.Client _client;
  int? clockError;

  // The format of RFC 9110, such as "Sat, 26 Dec 2026 14:29:31 GMT".
  static final DateFormat _format = DateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", "en_US");

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    DateTime sent = DateTime.now();
    http.StreamedResponse response = await _client.send(request);
    DateTime received = DateTime.now();
    DateTime? server = _format.tryParse(response.headers["date"] ?? "", true);
    clockError = server == null ? null : clockErrorFrom(server: server, sent: sent, received: received);
    return response;
  }

  @override
  void close() => _client.close();
}

bool _isGone(Object error) => error is drive.DetailedApiRequestError && error.status == 404;

// Lists the folders `name` in the appDataFolder, the oldest first. Two devices that create one at the same moment make
// two.
Future<List<String>> _foldersNamed(drive.DriveApi api, String name) async {
  drive.FileList folders = await api.files.list(
    spaces: "appDataFolder",
    q: "name = '$name' and mimeType = '$_folderMimeType' and 'appDataFolder' in parents and trashed = false",
    $fields: "files(id, createdTime)",
  );
  return _idsByAge(folders.files ?? []);
}

List<String> _idsByAge(List<drive.File> files) => [
      for (drive.File file in List.of(files)
        ..sort((a, b) => (a.createdTime ?? DateTime(0)).compareTo(b.createdTime ?? DateTime(0))))
        file.id!,
    ];

Future<Uint8List> _download(drive.DriveApi api, String fileId) async {
  drive.Media media =
      await api.files.get(fileId, downloadOptions: drive.DownloadOptions.fullMedia) as drive.Media;
  BytesBuilder bytes = BytesBuilder(copy: false);
  await for (List<int> chunk in media.stream) {
    bytes.add(chunk);
  }
  return bytes.takeBytes();
}

Future<String> _upload(
  drive.DriveApi api,
  String folderId,
  String name,
  String mimeType,
  Uint8List bytes,
) async {
  drive.File created = await api.files.create(
    drive.File(
      name: name,
      mimeType: mimeType,
      parents: [folderId],
    ),
    uploadMedia: drive.Media(Stream.value(bytes), bytes.length, contentType: mimeType),
    $fields: "id",
  );
  return created.id!;
}

Future<void> _delete(drive.DriveApi api, String fileId) async {
  try {
    await api.files.delete(fileId);
  } catch (e) {
    if (!_isGone(e)) rethrow;
  }
}

class DriveSyncStorage implements SyncStorage {
  DriveSyncStorage(http.Client client) : _client = _ClockClient(client);

  final _ClockClient _client;
  late final drive.DriveApi _api = drive.DriveApi(_client);
  late final SyncRemote sharedFolder = DriveSharedFolder(_api);
  // The ids of the files by name, from the last listing.
  Map<String, List<String>> _ids = {};
  String? _folderId;

  // Lists the whole appDataFolder at once, which tells with a single request whether anything is new, the shared
  // database included.
  @override
  Future<SyncListing> list() async {
    List<drive.File> found = [];
    int? clockError;
    String? pageToken;
    do {
      drive.FileList page = await _api.files.list(
        spaces: "appDataFolder",
        q: "trashed = false",
        $fields: "nextPageToken, files(id, name, mimeType, size, parents, createdTime, modifiedTime)",
        pageSize: 1000,
        pageToken: pageToken,
      );
      if (pageToken == null) clockError = _client.clockError;
      found.addAll(page.files ?? []);
      pageToken = page.nextPageToken;
    } while (pageToken != null);

    List<String> foldersNamed(String name) => _idsByAge([
          for (drive.File file in found)
            if (file.mimeType == _folderMimeType && file.name == name) file,
        ]);
    List<drive.File> filesIn(Iterable<String> folders) => [
          for (drive.File file in found)
            if (file.name != null && folders.any((folder) => file.parents?.contains(folder) ?? false)) file,
        ];

    List<String> folders = foldersNamed(syncDevicesFolderName);
    _folderId = folders.firstOrNull;
    _ids = {};
    Map<String, int> sizes = {};
    for (drive.File file in filesIn(folders)) {
      _ids.putIfAbsent(file.name!, () => []).add(file.id!);
      sizes[file.name!] = int.tryParse(file.size ?? "") ?? 0;
    }
    return SyncListing(
      [for (var MapEntry(key: name, value: size) in sizes.entries) StoredFile(name, size)],
      clockError: clockError,
      sharedFolder: [
        for (drive.File file in filesIn(foldersNamed(sharedDatabaseFolderName).take(1))) _remoteFile(file),
      ],
    );
  }

  @override
  Future<Uint8List> read(String name) async {
    String? id = _ids[name]?.first;
    if (id == null) throw MissingSyncFile(name);
    try {
      return await _download(_api, id);
    } catch (e) {
      if (_isGone(e)) throw MissingSyncFile(name);
      rethrow;
    }
  }

  @override
  Future<void> write(String name, Uint8List bytes) async {
    if (_folderId == null) {
      drive.File created = await _api.files.create(
        drive.File(name: syncDevicesFolderName, mimeType: _folderMimeType, parents: ["appDataFolder"]),
        $fields: "id",
      );
      _folderId = created.id!;
    }
    _ids[name] = [await _upload(_api, _folderId!, name, "application/gzip", bytes)];
  }

  @override
  Future<void> delete(String name) async {
    for (String id in _ids[name] ?? const []) {
      await _delete(_api, id);
    }
  }
}

RemoteFile _remoteFile(drive.File file) => RemoteFile(
      id: file.id!,
      name: file.name!,
      modifiedTime: file.modifiedTime ?? DateTime(0),
      size: int.tryParse(file.size ?? "") ?? 0,
    );

// The folder that the versions up to 7.2.0 share. It is there whenever it holds a database to merge.
class DriveSharedFolder implements SyncRemote {
  DriveSharedFolder(this._api);

  final drive.DriveApi _api;
  String? _folderId;

  Future<String> _folder() async =>
      _folderId ??= (await _foldersNamed(_api, sharedDatabaseFolderName)).first;

  @override
  Future<List<RemoteFile>> listFiles() async {
    String folderId = await _folder();
    List<RemoteFile> files = [];
    String? pageToken;
    do {
      drive.FileList page = await _api.files.list(
        spaces: "appDataFolder",
        q: "'$folderId' in parents and trashed = false",
        $fields: "nextPageToken, files(id, name, size, modifiedTime)",
        pageSize: 1000,
        pageToken: pageToken,
      );
      files.addAll([
        for (drive.File file in page.files ?? [])
          if (file.id != null && file.name != null) _remoteFile(file),
      ]);
      pageToken = page.nextPageToken;
    } while (pageToken != null);
    return files;
  }

  @override
  Future<Uint8List> download(String fileId) => _download(_api, fileId);

  @override
  Future<String> upload(String name, String mimeType, Uint8List bytes) async =>
      _upload(_api, await _folder(), name, mimeType, bytes);

  @override
  Future<void> delete(String fileId) => _delete(_api, fileId);

  @override
  Future<void> setModifiedTime(String fileId, DateTime time) async {
    await _api.files.update(drive.File(modifiedTime: time.toUtc()), fileId, $fields: "id");
  }
}
