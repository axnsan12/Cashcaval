import 'dart:async';
import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/driveFolders.dart';
import 'package:budget/struct/files/fileUploads.dart' show namedFileOf;
import 'package:budget/struct/files/localFiles.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/storage/driveFileStorage.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:drift/drift.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:googleapis/drive/v3.dart' show DetailedApiRequestError;

// Reads the files that notes and imports name (docs/features/storage.md §8).

enum FileProblem {
  // The database has no row for the key in the link.
  unknown,
  // The file is only on the device that added it.
  notUploaded,
  // The storage has no file with the path of the row.
  missing,
  // The file there has other content than the one that was saved. It never opens.
  changed,
}

class FileProblemException implements Exception {
  const FileProblemException(this.problem, {this.place = ""});
  final FileProblem problem;
  // Where the file was saved, for one that is missing, or where the other content is.
  final String place;

  String get title => switch (problem) {
        FileProblem.unknown => "file-unknown".tr(),
        FileProblem.notUploaded => "file-not-uploaded".tr(),
        FileProblem.missing => "file-missing".tr(),
        FileProblem.changed => "file-changed".tr(),
      };

  String get description => switch (problem) {
        FileProblem.unknown => "file-unknown-description".tr(),
        FileProblem.notUploaded => "file-not-uploaded-description".tr(),
        FileProblem.missing => "file-missing-description".tr(args: [place]),
        FileProblem.changed => "file-changed-description".tr(args: [place]),
      };

  @override
  String toString() => title;
}

// The Drive files that are read by their id, after a sign-in with Drive access when that is needed. Tests replace it.
Future<DriveFiles> Function() attachmentDriveFiles = () async {
  await signInForDriveFiles();
  return await openDriveFiles();
};

bool isMissingInDrive(Object error) => error is DetailedApiRequestError && error.status == 404;

// Returns the row of a file in Google Drive, or null for one that has none, such as an attachment from before version 1017.
Future<NamedFile?> namedFileInDrive(FinanceDatabase db, String driveFileId) => (db.select(db.namedFiles)
      ..where((file) => file.driveFileId.equals(driveFileId))
      ..limit(1))
    .getSingleOrNull();

// Returns the content of a file: from this device, else from the storage in use, whatever provider the row names, else from
// Google Drive. Calls `onProgress` with the share that has arrived, from 0 to 1. Throws a FileProblemException when the
// file is nowhere, and the error of the storage when it can't be asked.
Future<Uint8List> readNamedFile(
  FinanceDatabase db,
  String filePk, {
  void Function(double share)? onProgress,
}) async {
  Uint8List? local = await localFiles.read(filePk);
  if (local != null && fileKeyOf(local) == filePk) return local;
  NamedFile? file = await namedFileOf(db, filePk);
  if (file == null) throw const FileProblemException(FileProblem.unknown);
  void onBytes(int bytes) => onProgress?.call(file.size == 0 ? 0 : (bytes / file.size).clamp(0, 1));

  Uint8List? bytes;
  Object? storageError;
  // Where a file with other content is.
  String? changedIn;
  bool alsoInDrive = file.driveFileId != null && !isGoogleDriveStorage;
  if (storageConnection != null) {
    FileStorage? storage;
    try {
      storage = await openStorage(interactive: true);
      bytes = await readFrom(storage, file, onProgress: onBytes, onOther: () => changedIn = storageConnection?.place);
    } catch (e) {
      if (!alsoInDrive) rethrow;
      storageError = e;
    } finally {
      storage?.close();
    }
  }
  if (bytes == null && alsoInDrive) {
    DriveFiles files = await attachmentDriveFiles();
    try {
      bytes = await _readById(files, file, onBytes, () => changedIn = googleDrivePlace);
    } finally {
      files.close();
    }
  }
  if (bytes == null) {
    if (storageError != null) throw storageError;
    if (changedIn != null) throw FileProblemException(FileProblem.changed, place: changedIn!);
    throw FileProblemException(
      file.provider == "" ? FileProblem.notUploaded : FileProblem.missing,
      place: file.provider,
    );
  }
  await localFiles.keepCopy(filePk, bytes);
  return bytes;
}

// Returns the content of a file from a storage, or null when the storage has no file with the content of the row. Calls
// `onOther` when it has another file in its place.
Future<Uint8List?> readFrom(
  FileStorage storage,
  NamedFile file, {
  void Function(int bytes)? onProgress,
  void Function()? onOther,
}) async {
  bool isRight(Uint8List? bytes) => bytes != null && fileKeyOf(bytes) == file.filePk;
  Future<Uint8List?> read(String path) async {
    try {
      return await storage.read(path, onProgress: onProgress);
    } on StorageException catch (e) {
      if (e.problem == StorageProblem.missing) return null;
      rethrow;
    }
  }

  // Drive finds a file by its id also after the user renamed or moved it.
  if (storage is DriveFileStorage && file.driveFileId != null) {
    Uint8List? bytes = await _readById(storage.files, file, onProgress, onOther);
    if (bytes != null) return bytes;
  }
  if (!isPathInside(file.path)) return null;
  Uint8List? bytes = await read(file.path);
  if (isRight(bytes)) return bytes;
  if (bytes != null) onOther?.call();
  // Two devices that wrote the same path while apart leave a copy next to it, with a name that Syncthing or the app of the
  // server made. And a copy to another storage can have changed the number in the name, which this one doesn't know.
  String folder = folderOf(file.path);
  for (StorageEntry entry in (await storage.list(folder)).files) {
    if (entry.size != file.size || !isPathInside(entry.name) || !isCopyName(entry.name, of: nameOf(file.path))) continue;
    bytes = await read(folder == "" ? entry.name : "$folder/${entry.name}");
    if (isRight(bytes)) return bytes;
  }
  return null;
}

Future<Uint8List?> _readById(
  DriveFiles files,
  NamedFile file,
  void Function(int bytes)? onProgress,
  void Function()? onOther,
) async {
  try {
    Uint8List bytes = await files.download(file.driveFileId!, onReceived: onProgress);
    if (fileKeyOf(bytes) == file.filePk) return bytes;
    onOther?.call();
    return null;
  } catch (e) {
    if (isMissingInDrive(e)) return null;
    rethrow;
  }
}
