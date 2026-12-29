import 'dart:async';
import 'dart:io' show SocketException;

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/files/fileWriter.dart';
import 'package:budget/struct/files/localFiles.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/sync/syncLock.dart';
import 'package:budget/struct/sync/syncTriggers.dart' show scheduleBackgroundSync;
import 'package:budget/struct/syncClient.dart' show noteRefusal, storageSignInFailed;
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:googleapis/drive/v3.dart' show DetailedApiRequestError;
import 'package:http/http.dart' as http;

// The files that the user adds, on their way to the storage (docs/features/storage.md §8). A file is on the device and has
// its row first, so its link works at once. The upload follows when the storage can be reached.

// Adds a file, and returns its key. The same content is one row and one file, however often it is added.
Future<String> addFile(
  FinanceDatabase db, {
  required Uint8List bytes,
  required String path,
  String? mimeType,
}) async {
  String filePk = fileKeyOf(bytes);
  // Before the row, which would never open without the file. A file without a row waits for nothing.
  await localFiles.addWaiting(filePk, bytes);
  await db.transaction(() async {
    if (await namedFileOf(db, filePk) != null) return;
    Set<String> taken = await pathsOfOtherFiles(db, filePk);
    int number = 1;
    while (taken.contains(numberedPath(path, number).toLowerCase())) number++;
    await db.into(db.namedFiles).insert(NamedFilesCompanion.insert(
          filePk: filePk,
          provider: "",
          path: numberedPath(path, number),
          mimeType: Value(mimeType ?? mimeTypeOf(path)),
          size: bytes.length,
        ));
  });
  fileUploads.added(filePk);
  return filePk;
}

Future<NamedFile?> namedFileOf(FinanceDatabase db, String filePk) =>
    (db.select(db.namedFiles)..where((file) => file.filePk.equals(filePk))).getSingleOrNull();

// Returns the paths of all other files, in lower case.
Future<Set<String>> pathsOfOtherFiles(FinanceDatabase db, String filePk) async => {
      for (NamedFile file
          in await (db.select(db.namedFiles)..where((file) => file.filePk.equals(filePk).not())).get())
        file.path.toLowerCase(),
    };

// Stores where a file is.
Future<void> setPlaceOfFile(FinanceDatabase db, NamedFile file, {required String place, required WrittenFile written}) async {
  String? driveFileId = written.id ?? file.driveFileId;
  if (file.provider == place && file.path == written.path && file.driveFileId == driveFileId) return;
  await (db.update(db.namedFiles)..where((row) => row.filePk.equals(file.filePk))).write(NamedFilesCompanion(
    provider: Value(place),
    path: Value(written.path),
    driveFileId: Value(driveFileId),
    dateTimeModified: Value(DateTime.now()),
  ));
}

// Whether an error concerns the storage and not the file that was on its way, so that the next file would fail too.
bool _concernsStorage(Object error) => switch (error) {
      StorageException(:StorageProblem problem) => switch (problem) {
          StorageProblem.failed || StorageProblem.taken || StorageProblem.missing => false,
          _ => true,
        },
      DetailedApiRequestError(:int? status) => status == 401 || status == 403,
      http.ClientException() || SocketException() || TimeoutException() => true,
      DriveFileAccessMissing() => true,
      _ => false,
    };

// Uploads the files that wait on this device, one after the other, and returns how many. A file whose row isn't in the
// database waits on, because the row can come back with the next sync. A file that the storage doesn't take leaves the
// others to go on, and the error follows at the end. Uses nothing of the UI, so that it also runs while the app is
// closed.
Future<int> uploadWaitingFiles(
  FinanceDatabase db,
  FileStorage storage, {
  required String place,
  required bool Function() shouldStop,
  void Function(String filePk, double share)? onProgress,
  void Function(String filePk)? onUploaded,
}) async {
  FileWriter writer = FileWriter(storage, place: place);
  int uploaded = 0;
  Object? failure;
  for (String filePk in await localFiles.waiting()) {
    if (shouldStop()) return uploaded;
    NamedFile? file = await namedFileOf(db, filePk);
    Uint8List? bytes = file == null ? null : await localFiles.read(filePk);
    if (file == null || bytes == null || fileKeyOf(bytes) != filePk) continue;
    try {
      onProgress?.call(filePk, 0);
      WrittenFile written = await writer.write(
        bytes,
        filePk: filePk,
        path: file.path,
        mimeType: file.mimeType,
        takenPaths: await pathsOfOtherFiles(db, filePk),
        onProgress: (sent) => onProgress?.call(filePk, sent / bytes.length),
      );
      // A sync can have changed the row since. When it brought the place of another device's upload, the row keeps that
      // one, and all devices open the same file.
      NamedFile now = await namedFileOf(db, filePk) ?? file;
      bool hasPlace = now.provider == place && (now.provider, now.path) != (file.provider, file.path);
      if (!hasPlace) await setPlaceOfFile(db, now, place: place, written: written);
      await localFiles.markUploaded(filePk);
      uploaded++;
      onUploaded?.call(filePk);
    } catch (e) {
      if (shouldStop()) return uploaded;
      print("Error uploading a file: " + errorForLog(e));
      if (_concernsStorage(e)) rethrow;
      failure ??= e;
    }
  }
  if (failure != null) throw failure;
  return uploaded;
}

// SharedPreferences key of whether files wait for their upload. StorageSync.kt reads it.
const String filesWaitingPreference = "storageFilesWaiting";

// The keys of the files that wait on this device and have a row.
Future<Set<String>> _waitingWithRow(FinanceDatabase db) async => {
      for (String filePk in await localFiles.waiting())
        if (await namedFileOf(db, filePk) != null) filePk,
    };

// Notes whether files wait, before and after a background job uploads them, and returns it.
Future<bool> noteWaitingFiles(FinanceDatabase db) async {
  bool waiting = (await _waitingWithRow(db)).isNotEmpty;
  await sharedPreferences.setBool(filesWaitingPreference, waiting);
  return waiting;
}

// How long the app waits after an upload that failed, unless the network changes or the user adds a file.
const Duration retryUploadsAfter = Duration(minutes: 15);

// The uploads of the app while it is open. Tells its listeners what waits, how far the upload is, and why it failed.
class FileUploads extends ChangeNotifier {
  // The keys of the files that wait on this device and have a row.
  Set<String> waiting = {};
  // The file that is on its way, and how much of it is sent, from 0 to 1.
  String? current;
  double share = 0;
  // Why the files still wait, or null.
  Object? problem;

  Future<void>? _running;
  // Counts the calls that stopped the uploads. A run that began before the last one uploads nothing any more, also when
  // it ends late, such as after a sign-in that the user left open.
  int _stops = 0;
  bool _paused = false;
  // Whether the run that a call asked for while another one was at work is interactive. Null without such a call.
  bool? _next;
  FileStorage? _storage;
  DateTime? _lastTry;
  bool _jobIsOver = false;

  bool get isRunning => _running != null;

  @visibleForTesting
  void reset() {
    waiting = {};
    current = null;
    share = 0;
    problem = _lastTry = null;
    _jobIsOver = _paused = false;
    // A run that a failed test cut off never ends.
    _stops++;
    _running = _next = null;
  }

  void added(String filePk) {
    waiting = {...waiting, filePk};
    problem = null;
    _noteWaiting();
    notifyListeners();
  }

  // Finds the files that wait, such as at the start of the app and after a sync.
  Future<void> refresh() async {
    try {
      Set<String> found = await _waitingWithRow(database);
      if (setEquals(found, waiting)) return;
      waiting = found;
      _noteWaiting();
      notifyListeners();
    } catch (e) {
      print("Error looking for files to upload: " + errorForLog(e));
    }
  }

  void _noteWaiting() {
    if (kIsWeb || appDataClosed || sharedPreferences.getBool(filesWaitingPreference) == waiting.isNotEmpty) return;
    sharedPreferences.setBool(filesWaitingPreference, waiting.isNotEmpty);
    if (waiting.isNotEmpty) scheduleBackgroundSync(restart: true);
  }

  // Uploads the files that wait. A second call while an upload runs makes it look again at the end. An `interactive` one
  // follows an action of the user, and may ask them to sign in to Google.
  Future<void> run({bool interactive = false}) async {
    if (_paused || appDataClosed) return;
    if (_running != null) {
      _next = interactive || _next == true;
      return _running;
    }
    Completer<void> done = Completer();
    _running = done.future;
    int stops = _stops;
    bool shouldStop() => stops != _stops || appDataClosed;
    try {
      bool? next = interactive;
      while (next != null && !shouldStop()) {
        _next = null;
        await _run(next, shouldStop);
        next = _next;
        // Only the user can help with a problem.
        if (problem != null && next == false) next = null;
      }
    } finally {
      _running = null;
      current = null;
      done.complete();
      if (!appDataClosed) {
        notifyListeners();
        // Asked for after the stop, for the storage that is in use since.
        if (stops != _stops && _next != null) unawaited(run(interactive: _next!));
      }
    }
  }

  // Uploads the files that wait, unless the last try has just failed.
  Future<void> runIfDue({bool networkChanged = false}) async {
    DateTime now = DateTime.now();
    DateTime? last = _lastTry;
    if (!networkChanged &&
        problem != null &&
        last != null &&
        !last.isAfter(now) &&
        now.difference(last) < retryUploadsAfter) return;
    await run();
  }

  // Ends the upload that runs, before the storage or all data changes. The files go on waiting.
  Future<void> stop() async {
    if (_running == null) return;
    _stops++;
    _next = null;
    _storage?.close();
    await _running?.timeout(const Duration(seconds: 10), onTimeout: () {});
  }

  // Runs `action` without an upload meanwhile, such as while the user changes the storage: a file must not go to the old
  // one once its files are compared with the new one. The files that wait go up afterwards.
  Future<T> whilePaused<T>(Future<T> Function() action) async {
    _paused = true;
    try {
      await stop();
      return await action();
    } finally {
      _paused = false;
      if (!appDataClosed) unawaited(run());
    }
  }

  Future<void> _run(bool interactive, bool Function() shouldStop) async {
    await refresh();
    StorageConnection? connection = storageConnection;
    if (waiting.isEmpty || connection == null || shouldStop()) return;
    if (appStateSettings["previewDemo"] == true) return;
    if (storageSignInFailed && !interactive) return;
    _lastTry = DateTime.now();
    try {
      await _untilJobIsOver();
      await _upload(connection, interactive, shouldStop);
      if (!shouldStop()) problem = null;
    } catch (e) {
      if (shouldStop()) return;
      problem = e;
      await noteRefusal(e);
      // Until the next sync that the user or a start of the app begins, nothing tries the password again.
      if (e is StorageException && e.problem == StorageProblem.refused) storageRefused = true;
    }
  }

  Future<void> _upload(
    StorageConnection connection,
    bool interactive,
    bool Function() shouldStop, {
    bool signInAgain = true,
  }) async {
    // Without a connection, a sign-in would only fail.
    bool mayAsk = interactive && (connection.kind != StorageKind.googleDrive || await googleConnectionCheck());
    // With sync and automatic backups off, the app doesn't sign in to Google at its start.
    if (connection.kind == StorageKind.googleDrive) await restoreGoogleAccount(filesGoogleScopes);
    if (shouldStop()) return;
    FileStorage storage = await openStorage(interactive: mayAsk);
    try {
      if (shouldStop()) return;
      _storage = storage;
      await uploadWaitingFiles(
        database,
        storage,
        place: connection.place,
        shouldStop: shouldStop,
        onProgress: (filePk, sent) {
          // A step of less than a percent shows nowhere.
          if (current == filePk && sent < 1 && sent - share < 0.01) return;
          current = filePk;
          share = sent;
          notifyListeners();
        },
        onUploaded: (filePk) {
          waiting = {...waiting}..remove(filePk);
          _noteWaiting();
          notifyListeners();
        },
      );
    } on DetailedApiRequestError catch (e) {
      if (e.status != 401 || !signInAgain || shouldStop() || (kIsWeb && !interactive)) rethrow;
      if (!await refreshGoogleSignIn()) rethrow;
      await _upload(connection, interactive, shouldStop, signInAgain: false);
    } finally {
      storage.close();
      if (_storage == storage) _storage = null;
    }
  }

  // Waits for a background job that was at work when the app started. It ends as soon as it sees the app, and no other one
  // starts while the app is in memory.
  Future<void> _untilJobIsOver() async {
    if (_jobIsOver) return;
    await syncLock.acquire();
    try {
      // The job has its own copy of the SharedPreferences. It notes there which file it writes (FileWriter).
      await sharedPreferences.reload();
    } finally {
      await syncLock.release();
    }
    _jobIsOver = true;
  }
}

final FileUploads fileUploads = FileUploads();
