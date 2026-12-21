import 'dart:typed_data';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/driveFolders.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:intl/intl.dart';

// Statement files in the user's Drive (docs/features/external-accounts.md §5.4, "Keeping statement
// files"): My Drive › Cashcaval › Statements › <external account name>.

const String statementsDriveFolderName = "Statements";

List<String> statementFolderPath(String accountName) => [
  cashcavalDriveFolderName,
  statementsDriveFolderName,
  accountName.trim(),
];

// Returns the extension of a picked file, lowercased and with its dot, or "" when it has none.
String fileExtensionOf(String fileName) {
  int dot = fileName.lastIndexOf(".");
  if (dot <= 0 || dot == fileName.length - 1) return "";
  return fileName.substring(dot).toLowerCase();
}

// Names a statement file "<period end> <account> statement<extension>". A name that the folder
// already holds gets " (2)", " (3)" and so on.
String statementFileName({
  required DateTime periodEnd,
  required String accountName,
  required String extension,
  Set<String> taken = const {},
}) {
  String base =
      DateFormat("yyyy-MM-dd").format(periodEnd) +
      " " +
      accountName.trim() +
      " statement";
  String name = base + extension;
  for (int copy = 2; taken.contains(name); copy++) {
    name = "$base ($copy)$extension";
  }
  return name;
}

String statementMimeType(String extension) => switch (extension) {
  ".pdf" => "application/pdf",
  ".csv" => "text/csv",
  ".xlsx" =>
    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  _ => "application/octet-stream",
};

class StatementUpload {
  const StatementUpload({
    required this.fileId,
    required this.fileName,
    required this.folderId,
  });
  final String fileId;
  final String fileName;
  final String folderId;
}

// Uploads one statement file to its account's folder, creating the folders on the first upload.
Future<StatementUpload> uploadStatementFile(
  DriveFiles files, {
  required Uint8List bytes,
  required String accountName,
  required DateTime periodEnd,
  required String extension,
}) async {
  String folderId = await findOrCreateDriveFolderPath(
    files,
    statementFolderPath(accountName),
  );
  String name = statementFileName(
    periodEnd: periodEnd,
    accountName: accountName,
    extension: extension,
    taken: await driveFileNamesIn(files, folderId),
  );
  String mimeType = statementMimeType(extension);
  drive.File file = drive.File()
    ..name = name
    ..mimeType = mimeType
    ..parents = [folderId]
    ..modifiedTime = DateTime.now().toUtc();
  drive.File created = await files.create(
    file,
    media: drive.Media(
      Stream.value(bytes),
      bytes.length,
      contentType: mimeType,
    ),
  );
  if (created.id == null) throw "The statement could not be saved to Google Drive";
  return StatementUpload(
    fileId: created.id!,
    fileName: name,
    folderId: folderId,
  );
}

// Reads the "keep files" setting from a statement source's config. The original file is the
// default.
ExternalKeptCopy keptCopyOf(Map<String, dynamic> config) {
  Object? value = config["keepFiles"];
  for (ExternalKeptCopy copy in ExternalKeptCopy.values) {
    if (copy.name == value) return copy;
  }
  return ExternalKeptCopy.original;
}
