import 'dart:async';
import 'dart:typed_data';

import 'package:budget/functions.dart' show driveFileLinkPattern;
import 'package:budget/struct/cashewAttachments.dart';
import 'package:budget/struct/driveFolders.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/uploadAttachment.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;

// Receipts that are attached to a transaction already. An attachment is a link in the note to a file in
// the user's Google Drive, uploaded by Cashcaval or by Cashew. The link names neither the file nor its
// type, so Drive is asked for both when the user starts a scan.

final RegExp _driveFileLink =
    RegExp(driveFileLinkPattern + r'|https?://drive\.google\.com/\S+');

// Returns the Drive file id of an attachment link, or null for any other link. Google documents, on
// docs.google.com, are not files that can be downloaded, so their links return null too.
String? attachedFileIdOf(String link) {
  RegExpMatch? match = _driveFileLink.matchAsPrefix(link) as RegExpMatch?;
  return match == null ? null : driveFileIdOf(match.group(0)!);
}

// Returns the attachment links of a note in their order, each file once.
List<String> attachedFileLinks(String note) {
  Set<String> ids = {};
  return [
    for (RegExpMatch match in _driveFileLink.allMatches(note))
      if (attachedFileIdOf(match.group(0)!) case String id when ids.add(id))
        match.group(0)!,
  ];
}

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

// The Drive client that reads attachments. Signs in with Drive access when needed. Tests replace it.
Future<DriveFiles> Function() attachmentDriveFiles =
    () async => DriveApiFiles(await driveFileApi());

// The Drive client when this session can use it without asking the user anything, or else null. Tests
// replace it.
Future<DriveFiles?> Function() signedInAttachmentDriveFiles = () async =>
    await ensureDriveFileAccess() ? DriveApiFiles(await driveFileApi()) : null;

// How long Drive may take to answer.
const Duration _driveTimeout = Duration(seconds: 30);

const List<String> _imageExtensions = [
  "jpg",
  "jpeg",
  "png",
  "webp",
  "avif",
  "heic",
  "heif",
  "bmp",
  "gif",
];

// The upload puts the time in front of the file's name: "2026-03-04-093000receipt-1.avif".
final RegExp _uploadTime = RegExp(r'^(\d{4})-(\d{2})-(\d{2})-\d{6}');

// What Drive says about an attachment.
class AttachedFile {
  AttachedFile(drive.File file)
      : fullName = file.name ?? "",
        mimeType = file.mimeType ?? "",
        size = int.tryParse(file.size ?? "");

  final String fullName;
  final String mimeType;
  final int? size;

  // The name of the file as it was picked, without the time of the upload.
  String get name {
    String rest = fullName.replaceFirst(_uploadTime, "");
    return rest.trim().isEmpty ? fullName : rest;
  }

  // The day of the upload, or null for a file that was not uploaded as an attachment.
  DateTime? get uploaded {
    RegExpMatch? time = _uploadTime.firstMatch(fullName);
    return time == null
        ? null
        : DateTime(int.parse(time.group(1)!), int.parse(time.group(2)!),
            int.parse(time.group(3)!));
  }

  // Whether the file is an image or a PDF. Drive doesn't recognize every format, so the name counts too.
  bool get canBeReceipt {
    String extension = fullName.split(".").last.toLowerCase();
    return mimeType.startsWith("image/") ||
        mimeType == "application/pdf" ||
        extension == "pdf" ||
        _imageExtensions.contains(extension);
  }
}

// Returns what Drive says about the files behind the links, by link. Returns nothing about a file that
// Drive doesn't answer for, and an empty map when the user would have to sign in first.
Future<Map<String, AttachedFile>> describeAttachedFiles(
    List<String> links) async {
  try {
    DriveFiles? files = await signedInAttachmentDriveFiles();
    if (files == null) return {};
    Map<String, AttachedFile> described = {};
    await Future.wait([
      for (String link in links)
        files
            .details(attachedFileIdOf(link)!)
            .timeout(_driveTimeout)
            .then((file) => described[link] = AttachedFile(file))
            .then((_) {}, onError: (_) {}),
    ]);
    return described;
  } catch (e) {
    return {};
  }
}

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

// Reads the files behind the attachment links from the user's Drive, in order, as if the user had picked
// them. Takes the files that `kept` still holds from there instead. Calls onProgress with the share of the
// content that has arrived, from 0 to 1. Throws an AttachedReceiptException that names the problem, before
// anything is downloaded when a file is missing or is neither an image nor a PDF.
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
  if (missing.isNotEmpty) {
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
      read.addAll(await _download(files, missing, onProgress));
    } catch (e) {
      throw _driveProblem(e);
    }
  }
  return [for (String link in links) read[link]!];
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
  for (AttachedFile file in details.values) {
    if (!file.canBeReceipt) {
      throw AttachedReceiptException(AttachedReceiptProblem.notReceipt,
          name: file.name);
    }
  }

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
