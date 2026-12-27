import 'dart:async';
import 'dart:typed_data';

import 'package:budget/database/tables.dart' show NamedFile;
import 'package:budget/functions.dart' show driveFileLinkPattern;
import 'package:budget/struct/cashewAttachments.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/driveFolders.dart';
import 'package:budget/struct/files/fileReader.dart';
import 'package:budget/struct/files/fileUploads.dart' show namedFileOf;
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;

// Receipts that are attached to a transaction already. An attachment is a link in the note: the link of a named file, or
// one to a file in the user's Google Drive, which Cashew and Cashcaval up to 7.2.0 uploaded. A Drive link names neither
// the file nor its type, so Drive is asked for both when the user starts a scan.

final RegExp _attachmentLink =
    RegExp(fileLinkPattern + '|' + driveFileLinkPattern + r'|https?://drive\.google\.com/\S+');

// Returns the key of a named file or the id of a Drive file, or null for any other link. Google documents, on
// docs.google.com, are not files that can be downloaded, so their links return null too.
String? attachedFileIdOf(String link) {
  String? match = _attachmentLink.matchAsPrefix(link)?.group(0);
  return match == null ? null : fileKeyOfLink(match) ?? driveFileIdOf(match);
}

// Returns the attachment links of a note in their order, each file once.
List<String> attachedFileLinks(String note) {
  Set<String> ids = {};
  return [
    for (RegExpMatch match in _attachmentLink.allMatches(note))
      if (attachedFileIdOf(match.group(0)!) case String id when ids.add(id))
        match.group(0)!,
  ];
}

// Returns the note with `link` in the place of every link to a Drive file.
String withoutDriveLink(String note, {required String driveFileId, required String link}) => note.replaceAllMapped(
    _attachmentLink, (match) => attachedFileIdOf(match.group(0)!) == driveFileId ? link : match.group(0)!);

// Whether every file of a photo set is attached to the note. False for photos that came from the camera,
// the gallery or the file picker.
bool photosAreAttachedTo(ReceiptPhotoSet photos, String note) {
  if (photos.links.isEmpty) return false;
  Set<String?> ids = attachedFileLinks(note).map(attachedFileIdOf).toSet();
  return photos.links.every((link) => ids.contains(attachedFileIdOf(link)));
}

enum AttachedReceiptProblem {
  offline,
  // Google needs the user to sign in, or to grant access to Drive again.
  signedOut,
  // Drive answers 404 both for a deleted file and for one that Cashcaval may not see, such as Cashew's.
  unavailable,
  notReceipt,
  // Drive answered with another error, or not at all.
  failed,
}

class AttachedReceiptException implements Exception {
  const AttachedReceiptException(
    this.problem, {
    this.name,
    this.fileIds = const [],
  });

  final AttachedReceiptProblem problem;
  // The file that is neither an image nor a PDF.
  final String? name;
  // The files that Drive did not find.
  final List<String> fileIds;

  @override
  String toString() => "AttachedReceiptException(${problem.name})";
}

// The Drive client when this session can use it without asking the user anything, or else null. Tests
// replace it.
Future<DriveFiles?> Function() signedInAttachmentDriveFiles = () async =>
    await ensureDriveFileAccess() ? await openDriveFiles() : null;

// How long Drive may take to answer.
const Duration _driveTimeout = Duration(seconds: 30);

// What the row of an attachment or Drive says about it.
class AttachedFile {
  AttachedFile(drive.File file)
      : fullName = file.name ?? "",
        mimeType = file.mimeType ?? "",
        size = int.tryParse(file.size ?? "");

  AttachedFile.named(NamedFile file)
      : fullName = nameOf(file.path),
        mimeType = file.mimeType ?? "",
        size = file.size;

  final String fullName;
  final String mimeType;
  final int? size;

  // The name of the file as it was picked, without the time of the upload.
  String get name => pickedNameOf(fullName);

  // The day on which it was attached, or null for a file that was not uploaded as an attachment.
  DateTime? get uploaded => attachedDayOf(fullName);

  // Whether the file is an image or a PDF.
  bool get canBeReceipt => isImageFile(fullName, mimeType) || isPdfFile(fullName, mimeType);
}

// Returns the rows of the attachments that have one, by link. A file in Google Drive has one since version 1017, or since
// it was copied to another storage.
Future<Map<String, NamedFile>> _rowsOf(List<String> links) async {
  Map<String, NamedFile> rows = {};
  for (String link in links) {
    String id = attachedFileIdOf(link)!;
    NamedFile? row =
        fileKeyOfLink(link) != null ? await namedFileOf(database, id) : await namedFileInDrive(database, id);
    if (row != null) rows[link] = row;
  }
  return rows;
}

// Describes the files behind the links, by link. Returns nothing about a file that has no row and that Drive doesn't
// answer for, or that would need the user to sign in first.
Future<Map<String, AttachedFile>> describeAttachedFiles(
    List<String> links) async {
  Map<String, AttachedFile> described = {};
  try {
    for (MapEntry<String, NamedFile> row in (await _rowsOf(links)).entries) {
      described[row.key] = AttachedFile.named(row.value);
    }
    List<String> inDrive = _withoutRow(links, described);
    DriveFiles? files = inDrive.isEmpty ? null : await signedInAttachmentDriveFiles();
    if (files == null) return described;
    await Future.wait([
      for (String link in inDrive)
        files
            .details(attachedFileIdOf(link)!)
            .timeout(_driveTimeout)
            .then((file) => described[link] = AttachedFile(file))
            .then((_) {}, onError: (_) {}),
    ]);
    files.close();
  } catch (e) {
    print("Error describing attachments: " + errorForLog(e));
  }
  return described;
}

// The links to Google Drive of files that Cashcaval has no row for.
List<String> _withoutRow(List<String> links, Map<String, Object> rows) =>
    [for (String link in links) if (!rows.containsKey(link) && fileKeyOfLink(link) == null) link];

AttachedReceiptException _driveProblem(Object error) {
  if (error is AttachedReceiptException) return error;
  if (error is http.ClientException) {
    return const AttachedReceiptException(AttachedReceiptProblem.offline);
  }
  if (error is drive.DetailedApiRequestError &&
      (error.status == 401 ||
          error.errors.any((e) => e.reason == "insufficientPermissions"))) {
    return const AttachedReceiptException(AttachedReceiptProblem.signedOut);
  }
  return const AttachedReceiptException(AttachedReceiptProblem.failed);
}

// Reads the files behind the attachment links, in order, as if the user had picked them. Takes the files that `kept`
// still holds from there instead. Calls onProgress with the share of the content that has arrived, from 0 to 1. Throws an
// AttachedReceiptException that names the problem with a file in Google Drive, before anything is downloaded when a file
// is missing or is neither an image nor a PDF. Other files throw as readNamedFile does.
Future<List<PickedReceiptFile>> readAttachedReceipts(
  List<String> links, {
  ReceiptPhotoSet? kept,
  void Function(double share)? onProgress,
}) async {
  Map<String, PickedReceiptFile> read = {
    if (kept != null)
      for (int i = 0; i < kept.links.length; i++)
        if (links.contains(kept.links[i])) kept.links[i]: kept.files[i],
  };
  List<String> missing = [
    for (String link in links)
      if (!read.containsKey(link)) link
  ];
  if (missing.isEmpty) return [for (String link in links) read[link]!];

  Map<String, NamedFile> rows = await _rowsOf(missing);
  for (String link in missing) {
    if (fileKeyOfLink(link) != null && !rows.containsKey(link)) {
      throw const FileProblemException(FileProblem.unknown);
    }
  }
  for (NamedFile row in rows.values) {
    _checkReceipt(AttachedFile.named(row));
  }
  List<String> inDrive = _withoutRow(missing, rows);
  // The files without a row come first, because most problems are theirs.
  int parts = rows.length + (inDrive.isEmpty ? 0 : 1), done = 0;
  void onPart(double share) => onProgress?.call((done + share) / parts);
  if (inDrive.isNotEmpty) {
    if (!await googleConnectionCheck()) {
      throw const AttachedReceiptException(AttachedReceiptProblem.offline);
    }
    DriveFiles files;
    try {
      files = await attachmentDriveFiles();
    } catch (e) {
      throw AttachedReceiptException(e is http.ClientException
          ? AttachedReceiptProblem.offline
          : AttachedReceiptProblem.signedOut);
    }
    try {
      read.addAll(await _download(files, inDrive, onPart));
    } catch (e) {
      throw _driveProblem(e);
    } finally {
      files.close();
    }
    done++;
  }
  for (MapEntry<String, NamedFile> row in rows.entries) {
    read[row.key] = PickedReceiptFile(
      name: AttachedFile.named(row.value).name,
      bytes: await readNamedFile(database, row.value.filePk, onProgress: onPart),
    );
    done++;
  }
  return [for (String link in links) read[link]!];
}

void _checkReceipt(AttachedFile file) {
  if (!file.canBeReceipt) {
    throw AttachedReceiptException(AttachedReceiptProblem.notReceipt, name: file.name);
  }
}

Future<Map<String, PickedReceiptFile>> _download(DriveFiles files,
    List<String> links, void Function(double share)? onProgress) async {
  Map<String, AttachedFile> details = {};
  List<String> unavailable = [];
  for (String link in links) {
    String id = attachedFileIdOf(link)!;
    try {
      details[link] =
          AttachedFile(await files.details(id).timeout(_driveTimeout));
    } on drive.DetailedApiRequestError catch (e) {
      if (e.status != 404) rethrow;
      unavailable.add(id);
    }
  }
  if (unavailable.isNotEmpty) {
    throw AttachedReceiptException(AttachedReceiptProblem.unavailable,
        fileIds: unavailable);
  }
  details.values.forEach(_checkReceipt);

  int total = details.values.fold(0, (sum, file) => sum + (file.size ?? 0));
  int before = 0;
  Map<String, PickedReceiptFile> read = {};
  for (String link in links) {
    Uint8List bytes =
        await files.download(attachedFileIdOf(link)!, onReceived: (received) {
      if (total > 0) onProgress?.call((before + received) / total);
    });
    before += bytes.length;
    read[link] = PickedReceiptFile(name: details[link]!.name, bytes: bytes);
  }
  return read;
}
