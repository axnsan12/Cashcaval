import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/driveFolders.dart';
import 'package:budget/struct/external/statementFiles.dart' show statementsFolderName;
import 'package:budget/struct/files/driveFilesLeft.dart';
import 'package:budget/struct/files/fileReader.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/fileWriter.dart';
import 'package:budget/struct/files/localFiles.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/storage/driveFileStorage.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageCopy.dart';
import 'package:drift/drift.dart';
import 'package:googleapis/drive/v3.dart' as drive;

// Copies attachments, receipts and statement files to another storage (docs/features/storage.md §8). The files keep their
// paths. Files in Google Drive that only a link in a note or an import names get a row on the way, so that the link opens
// them from the new storage.
class FilesCopy {
  FilesCopy._(this._db, this._from, this._to);

  final FinanceDatabase _db;
  final FileWriter _from;
  final FileWriter _to;

  // The files that the new storage doesn't have yet.
  final List<CopyItem> items = [];
  // The ids of the files in Google Drive that Cashcaval may not read, such as Cashew's, that are gone, or that have other
  // content by now. A run of the copy can add more.
  final List<String> unreadable = [];
  // The ones of them without a row, such as Cashew's. Google's file picker can give Cashcaval access to them. A file with a
  // row was readable once, so it is gone.
  final List<String> pickable = [];
  // Where the files are in the new storage, by key.
  final Map<String, WrittenFile> _places = {};

  // Compares the files in `from` with those in `to`. A file that has no row and is in the new storage already comes from
  // another device, whose row comes with the first sync there. With `adopt`, there is no such sync to come, so the file
  // gets its row from here.
  static Future<FilesCopy> prepare(
    FinanceDatabase db, {
    required FileStorage from,
    required String fromPlace,
    required FileStorage to,
    required String toPlace,
    bool adopt = false,
  }) async {
    FilesCopy copy = FilesCopy._(db, FileWriter(from, place: fromPlace), FileWriter(to, place: toPlace));
    Map<String, drive.File> inSource = await copyStep(() => _filesInDrive(from), whileReading: true);
    Map<String, drive.File> inTarget = await copyStep(() => _filesInDrive(to), whileReading: false);

    Set<String> waiting = (await localFiles.waiting()).toSet();
    // The files with an id that no list of Google Drive has.
    List<NamedFile> unlisted = [];
    for (NamedFile file in await (db.select(db.namedFiles)
          ..orderBy([(file) => OrderingTerm.desc(file.dateCreated)]))
        .get()) {
      // The upload takes it to the new storage.
      if (file.provider == "" && waiting.contains(file.filePk)) continue;
      if (inTarget.containsKey(file.driveFileId)) {
        copy._places[file.filePk] = WrittenFile(file.path, id: file.driveFileId);
        continue;
      }
      StorageEntry? there = await copyStep(() => copy._to.find(file.path), whileReading: false);
      if (there?.size == file.size) {
        copy._places[file.filePk] = WrittenFile(file.path, id: there!.id);
        continue;
      }
      if (inSource.containsKey(file.driveFileId) ||
          (await copyStep(() => copy._from.find(file.path), whileReading: true))?.size == file.size) {
        copy.items.add(_NamedItem(copy, file));
      } else if (file.driveFileId != null) {
        unlisted.add(file);
      }
    }
    if (from is DriveFileStorage) {
      Map<String, drive.File> found =
          await _detailsOf(from.files, [for (NamedFile file in unlisted) file.driveFileId!]);
      for (NamedFile file in unlisted) {
        if (found.containsKey(file.driveFileId)) {
          copy.items.add(_NamedItem(copy, file));
        } else {
          copy._noteUnreadable(file);
        }
      }
      await copy._addLinkedFiles(from.files, inSource, adopt: adopt);
    }
    return copy;
  }

  // Notes a file that can't be copied, when its row says that Google Drive has it.
  void _noteUnreadable(NamedFile file) {
    if (_from.storage is DriveFileStorage && file.driveFileId != null && file.provider == _from.place) {
      unreadable.add(file.driveFileId!);
    }
  }

  // Returns the files that Cashcaval can see in Google Drive, by id. Nothing for another storage.
  static Future<Map<String, drive.File>> _filesInDrive(FileStorage storage) async => storage is! DriveFileStorage
      ? {}
      : {
          for (drive.File file
              in await storage.files.list("mimeType != '$driveFolderMimeType' and trashed = false"))
            if (file.id != null) file.id!: file,
        };

  // Asks Google Drive for each file, because its list can lack one: a file in the trash, or one that the user gave
  // Cashcaval access to. The result has no entry for a file that is gone or that Cashcaval may not read.
  static Future<Map<String, drive.File>> _detailsOf(DriveFiles files, List<String> ids) async {
    Map<String, drive.File> found = {};
    const int atOnce = 8;
    for (int start = 0; start < ids.length; start += atOnce) {
      await copyStep(
        () => Future.wait([
          for (String id in ids.sublist(start, min(start + atOnce, ids.length)))
            files.details(id).then<void>((file) {
              found[id] = file;
            }).catchError((Object _) {}, test: isMissingFile),
        ]),
        whileReading: true,
      );
    }
    return found;
  }

  Future<void> _addLinkedFiles(DriveFiles files, Map<String, drive.File> seen, {required bool adopt}) async {
    Map<String, String?> linked = await driveFilesWithoutRow(_db);
    List<String> unseen = [for (String id in linked.keys) if (!seen.containsKey(id)) id];
    Map<String, drive.File> found = await _detailsOf(files, unseen);
    pickable.addAll(unseen.where((id) => !found.containsKey(id)));
    unreadable.addAll(pickable);
    for (var MapEntry(key: String id, value: String? account) in linked.entries) {
      drive.File? file = seen[id] ?? found[id];
      int? size = int.tryParse(file?.size ?? "");
      // A document of Google's own apps has no size, and can't be downloaded.
      if (file == null || size == null) continue;
      String name = safeFileName(file.name ?? id);
      String path = account == null ? name : "$statementsFolderName/${safeFileName(account)}/$name";
      bool isThere = (await copyStep(() => _to.find(path), whileReading: false))?.size == size;
      if (isThere && !adopt) continue;
      items.add(_LinkedItem(
        this,
        driveFileId: id,
        path: path,
        mimeType: file.mimeType,
        size: size,
        read: isThere ? () => _to.storage.read(path) : () => files.download(id),
      ));
    }
  }

  Future<void> _write(NamedFile file, Uint8List bytes) async {
    _places[file.filePk] = await _to.write(
      bytes,
      filePk: file.filePk,
      path: file.path,
      mimeType: file.mimeType,
      takenPaths: await pathsOfOtherFiles(_db, file.filePk),
    );
  }

  // Stores that the files are in the new storage, once it takes the place of the old one. Until then a row names the old
  // one, which still has the file.
  Future<void> finish() => _db.transaction(() async {
        for (var MapEntry(key: String filePk, value: WrittenFile written) in _places.entries) {
          NamedFile? file = await namedFileOf(_db, filePk);
          if (file != null) await setPlaceOfFile(_db, file, place: _to.place, written: written);
        }
      });
}

class _NamedItem implements CopyItem {
  _NamedItem(this._copy, this._file);
  final FilesCopy _copy;
  final NamedFile _file;

  @override
  int get size => _file.size;

  @override
  Future<Uint8List?> read() async {
    Uint8List? local = await localFiles.read(_file.filePk);
    if (local != null && fileKeyOf(local) == _file.filePk) return local;
    Uint8List? bytes = await readFrom(_copy._from.storage, _file);
    if (bytes == null) _copy._noteUnreadable(_file);
    return bytes;
  }

  @override
  Future<void> write(Uint8List bytes) => _copy._write(_file, bytes);
}

// A file in Google Drive without a row.
class _LinkedItem implements CopyItem {
  _LinkedItem(
    this._copy, {
    required this.driveFileId,
    required this.path,
    required this.mimeType,
    required this.size,
    required Future<Uint8List> Function() read,
  }) : _read = read;
  final FilesCopy _copy;
  final String driveFileId;
  final String path;
  final String? mimeType;
  @override
  final int size;
  final Future<Uint8List> Function() _read;

  @override
  Future<Uint8List?> read() async {
    try {
      return await _read();
    } catch (e) {
      if (!isMissingFile(e)) rethrow;
      _copy.unreadable.add(driveFileId);
      return null;
    }
  }

  @override
  Future<void> write(Uint8List bytes) async => _copy._write(await _row(bytes), bytes);

  // Returns the row of the file, and makes the notes and imports that name the Drive file lead to it. That holds also when
  // the user keeps the old storage, so it doesn't wait for the end of the copy.
  Future<NamedFile> _row(Uint8List bytes) async {
    FinanceDatabase db = _copy._db;
    String filePk = fileKeyOf(bytes);
    return await db.transaction(() async {
      NamedFile? file = await namedFileOf(db, filePk);
      if (file == null) {
        Set<String> taken = await pathsOfOtherFiles(db, filePk);
        int number = 1;
        while (taken.contains(numberedPath(path, number).toLowerCase())) number++;
        await db.into(db.namedFiles).insert(NamedFilesCompanion.insert(
              filePk: filePk,
              provider: _copy._from.place,
              path: numberedPath(path, number),
              mimeType: Value(mimeType ?? mimeTypeOf(path)),
              size: bytes.length,
              driveFileId: Value(driveFileId),
            ));
      } else if (file.driveFileId == null) {
        await setPlaceOfFile(db, file, place: file.provider, written: WrittenFile(file.path, id: driveFileId));
      } else if (file.driveFileId != driveFileId) {
        await replaceDriveLinks(db, driveFileId: driveFileId, filePk: filePk);
      }
      await (db.update(db.externalImports)
            ..where((i) => i.driveFileId.equals(driveFileId) & i.namedFileFk.isNull()))
          .write(ExternalImportsCompanion(
        namedFileFk: Value(filePk),
        dateTimeModified: Value(DateTime.now()),
      ));
      return (await namedFileOf(db, filePk))!;
    });
  }
}
