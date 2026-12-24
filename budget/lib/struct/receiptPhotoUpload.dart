import 'dart:async';
import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/logging.dart';
import 'package:budget/struct/uploadAttachment.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

// The upload of a receipt's photos to the user's Drive. It starts once the transaction is saved, so
// nothing that goes wrong here can lose the transaction.

// Uploads one photo and returns its link. `onSent` gets the number of the photo's bytes that are on their
// way. With `mayAskForAccess`, it can sign in to Google again when the upload is refused.
typedef ReceiptPhotoUploader = Future<String> Function(
  PreparedAttachment photo, {
  required bool mayAskForAccess,
  required UploadCancellation cancellation,
  required void Function(int bytes) onSent,
});

// The uploader the receipt editor calls. Tests replace it.
ReceiptPhotoUploader receiptPhotoUploader = uploadReceiptPhoto;

Future<String> uploadReceiptPhoto(
  PreparedAttachment photo, {
  required bool mayAskForAccess,
  required UploadCancellation cancellation,
  required void Function(int bytes) onSent,
}) async {
  Future<String> upload() async {
    cancellation.throwIfCancelled();
    String? link = await uploadFileToDrive(
      fileBytes: photo.bytes,
      fileName: photo.name,
      // A browser takes the whole file before it sends any of it, so there is no progress to show.
      mediaStream: kIsWeb
          ? Stream.value(photo.bytes)
          : countedChunks(photo.bytes, onSent),
      cancellation: cancellation,
    );
    if (link == null) throw "Google Drive returned no link";
    return link;
  }

  try {
    return await upload();
  } catch (e) {
    cancellation.throwIfCancelled();
    // Signing in again doesn't bring back a lost connection.
    if (!mayAskForAccess || e is http.ClientException) rethrow;
    await signOutGoogle(forgetAccount: false);
    await signInGoogle(drivePermissionsAttachments: true);
    return await upload();
  }
}

// Yields `bytes` in chunks and tells `onSent` how many the connection has taken so far.
Stream<List<int>> countedChunks(
    Uint8List bytes, void Function(int bytes) onSent,
    {int chunkSize = 16 * 1024}) async* {
  for (int start = 0; start < bytes.length; start += chunkSize) {
    int end = min(start + chunkSize, bytes.length);
    yield Uint8List.sublistView(bytes, start, end);
    onSent(end);
  }
}

// The photos of one saved receipt on their way to Drive. `run` uploads those that are left, so after a
// failure it can be called again without sending a photo twice.
class ReceiptPhotoUpload extends ChangeNotifier {
  ReceiptPhotoUpload({required this.prepare, required this.onUploaded});

  // Returns the files to upload. Called once.
  final Future<List<PreparedAttachment>> Function() prepare;
  // Stores the link of a photo as soon as it is uploaded.
  final Future<void> Function(String link) onUploaded;

  List<PreparedAttachment>? _photos;
  int _uploaded = 0;
  int _sentBytes = 0;
  UploadCancellation _cancellation = UploadCancellation();

  // Why the last run failed, or null.
  Object? error;
  // Whether the last run ended by itself, with every photo uploaded or with an error.
  bool finished = false;

  bool get cancelled => _cancellation.isCancelled;

  bool get complete => _photos != null && _uploaded == _photos!.length;

  // The number of photos, or null while they are being prepared.
  int? get count => _photos?.length;

  // The number of the photo that is uploading, starting at 1.
  int get current => min(_uploaded + 1, count ?? 1);

  // The part of all the photos that is sent, or null while there is nothing to measure: before the first
  // byte, and after the last one, when Drive still has to answer. The system takes a small photo at once.
  double? get progress {
    List<PreparedAttachment>? photos = _photos;
    if (photos == null) return null;
    int total = photos.fold(0, (sum, photo) => sum + photo.bytes.length);
    int done = photos
        .take(_uploaded)
        .fold(_sentBytes, (sum, photo) => sum + photo.bytes.length);
    return done == 0 || done >= total ? null : done / total;
  }

  Future<void> run() async {
    UploadCancellation cancellation = _cancellation = UploadCancellation();
    error = null;
    finished = false;
    _sentBytes = 0;
    Object? failure;
    try {
      List<PreparedAttachment> photos = _photos ??= await prepare();
      while (_uploaded < photos.length) {
        cancellation.throwIfCancelled();
        notifyListeners();
        String link = await receiptPhotoUploader(
          photos[_uploaded],
          mayAskForAccess: _uploaded == 0,
          cancellation: cancellation,
          onSent: (bytes) {
            if (cancellation.isCancelled) return;
            _sentBytes = bytes;
            notifyListeners();
          },
        );
        cancellation.throwIfCancelled();
        await onUploaded(link);
        _uploaded++;
        _sentBytes = 0;
      }
    } catch (e, stackTrace) {
      if (cancellation.isCancelled) return;
      logService.logError(e, stackTrace);
      failure = e;
    }
    // Cancel closes the popup by itself, so a run that was cancelled at the last moment stays quiet.
    if (cancellation.isCancelled) return;
    error = failure;
    finished = true;
    notifyListeners();
  }

  void cancel() => _cancellation.cancel();
}

// Adds a link on a line of its own at the end of a saved entry's note: the composite's note, or the
// transaction's. Does nothing when the entry is gone.
Future<void> addLinkToEntryNote(
    FinanceDatabase db, CashcavalEntryRef entry, String link) async {
  String withLink(String note) =>
      [if (note.trim().isNotEmpty) note.trimRight(), link].join("\n");
  await db.transaction(() async {
    if (entry.compositePk != null) {
      SimpleSelectStatement<$CompositeTransactionsTable, CompositeTransaction>
          query = db.select(db.compositeTransactions)
            ..where((c) => c.compositePk.equals(entry.compositePk!));
      CompositeTransaction? header = await query.getSingleOrNull();
      if (header == null) return;
      await (db.update(db.compositeTransactions)
            ..where((c) => c.compositePk.equals(entry.compositePk!)))
          .write(CompositeTransactionsCompanion(
        note: Value(withLink(header.note)),
        dateTimeModified: Value(DateTime.now()),
      ));
      return;
    }
    Transaction? row = await db.tryGetTransactionFromPk(entry.transactionPk!);
    if (row == null) return;
    await (db.update(db.transactions)
          ..where((t) => t.transactionPk.equals(entry.transactionPk!)))
        .write(TransactionsCompanion(
      note: Value(withLink(row.note)),
      dateTimeModified: Value(DateTime.now()),
    ));
  });
}
