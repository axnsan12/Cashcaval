import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:intl/intl.dart';

// The names, keys and links of the files that Cashcaval saves in the user's storage (docs/features/storage.md §8).

const String _base32Digits = "abcdefghijklmnopqrstuvwxyz234567";

// Returns the key of a file: the first 128 bits of the SHA-256 of its content, in lower-case base32.
String fileKeyOf(List<int> bytes) {
  List<int> hash = sha256.convert(bytes).bytes;
  StringBuffer key = StringBuffer();
  int buffer = 0, bits = 0;
  for (int i = 0; i < 16; i++) {
    buffer = (buffer << 8) | hash[i];
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      key.write(_base32Digits[(buffer >> bits) & 31]);
    }
    buffer &= (1 << bits) - 1;
  }
  key.write(_base32Digits[(buffer << (5 - bits)) & 31]);
  return key.toString();
}

const String _fileLinkStart = "https://cashcaval.cvjd.me/file#";

// The link of a file in a note. A browser never sends the part after the # to the server.
String fileLinkOf(String filePk) => _fileLinkStart + filePk;

// The link of a file, up to its last character. Text can follow it directly.
const String fileLinkPattern = r'https:\/\/cashcaval\.cvjd\.me\/file#[a-z2-7]{26}';

final RegExp _fileLink = RegExp(fileLinkPattern);

// Returns the key in the link of a file, or null for any other link.
String? fileKeyOfLink(String link) => _fileLink.matchAsPrefix(link)?.group(0)?.substring(_fileLinkStart.length);

// The keys of the files that a note links, each once.
Set<String> fileKeysIn(String note) => {
      for (RegExpMatch link in _fileLink.allMatches(note)) fileKeyOfLink(link.group(0)!)!,
    };

// The link to a file in Google Drive, as Drive writes it.
String driveLinkOf(String driveFileId) => "https://drive.google.com/file/d/$driveFileId/view?usp=drivesdk";

// Returns the note with a link to Google Drive in the place of each file link that has a Drive file, for an export that
// another app reads.
String withDriveLinks(String note, Map<String, String> driveFileIds) => note.replaceAllMapped(_fileLink, (link) {
      String? driveFileId = driveFileIds[fileKeyOfLink(link.group(0)!)];
      return driveFileId == null ? link.group(0)! : driveLinkOf(driveFileId);
    });

// The longest name of a file or folder, in bytes of UTF-8. Most file systems take 255, and a taken name gets a number.
const int _longestName = 200;

// Returns a name that every storage takes for a file or a folder. Slashes separate folders, and the other characters are
// forbidden on Windows and on the shared storage of a phone.
String safeFileName(String name) {
  String safe = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f\x7f]'), "-").trim();
  safe = safe.replaceFirst(RegExp(r'[. ]+$'), "");
  if (safe.isEmpty) return "file";
  if (utf8.encode(safe).length <= _longestName) return safe;
  var (String stem, String extension) = _splitName(safe);
  if (extension.length > 10) (stem, extension) = (safe, "");
  while (utf8.encode(stem + extension).length > _longestName) {
    stem = String.fromCharCodes(stem.runes.take(stem.runes.length - 1));
  }
  return stem.trimRight() + extension;
}

// Splits a name into the part before its extension, and the extension with its dot.
(String, String) _splitName(String name) {
  int dot = name.lastIndexOf(".");
  return dot <= 0 ? (name, "") : (name.substring(0, dot), name.substring(dot));
}

// Returns the path with a number in front of the extension, such as "receipt (2).jpg". The first one has no number.
String numberedPath(String path, int number) {
  if (number == 1) return path;
  String folder = folderOf(path);
  var (String stem, String extension) = _splitName(nameOf(path));
  return "${folder == "" ? "" : "$folder/"}$stem ($number)$extension";
}

// Whether a path stays in the folder of the provider. Rows come from other devices and from backups, so a path can hold
// anything.
bool isPathInside(String path) =>
    !path.contains(RegExp(r'[\\\x00-\x1f\x7f]')) &&
    path.split("/").every((part) => !const ["", ".", ".."].contains(part.trim()));

// Returns the path, or its name as one directly in the folder of the provider when the path leads out of it.
String pathInside(String path) => isPathInside(path) ? path : safeFileName(nameOf(path));

// The folder of a path, or "" for a file directly in the folder of the provider.
String folderOf(String path) => path.contains("/") ? path.substring(0, path.lastIndexOf("/")) : "";

String nameOf(String path) => path.substring(path.lastIndexOf("/") + 1);

// Whether two names can belong to the same file: they differ in the number of a taken name, or in the mark that Syncthing
// and Nextcloud's apps put on a copy when two devices wrote the same file.
bool isCopyName(String name, {required String of}) =>
    name != of && name.startsWith(_splitName(of).$1.replaceFirst(RegExp(r' \(\d+\)$'), ""));

// The time in front of an attachment's name: "2026-03-04-093000receipt-1.avif".
final RegExp _attachedTime = RegExp(r'^(\d{4})-(\d{2})-(\d{2})-\d{6}');

// The path of a new attachment. Attachments lie directly in the folder of the provider.
String attachmentPath(String name, DateTime attached) =>
    safeFileName(DateFormat("yyyy-MM-dd-HHmmss", "en_US").format(attached) + name);

// The name of an attachment as it was picked, without the time.
String pickedNameOf(String fileName) {
  String rest = fileName.replaceFirst(_attachedTime, "").trim();
  return rest.isEmpty ? fileName : rest;
}

// The day on which an attachment was added, or null for another file.
DateTime? attachedDayOf(String fileName) {
  RegExpMatch? time = _attachedTime.firstMatch(fileName);
  return time == null
      ? null
      : DateTime(int.parse(time.group(1)!), int.parse(time.group(2)!), int.parse(time.group(3)!));
}

const Map<String, String> _mimeTypes = {
  "jpg": "image/jpeg",
  "jpeg": "image/jpeg",
  "png": "image/png",
  "webp": "image/webp",
  "avif": "image/avif",
  "heic": "image/heic",
  "heif": "image/heif",
  "bmp": "image/bmp",
  "gif": "image/gif",
  "pdf": "application/pdf",
  "csv": "text/csv",
  "txt": "text/plain",
  "zip": "application/zip",
  "doc": "application/msword",
  "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  "xls": "application/vnd.ms-excel",
  "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  "odt": "application/vnd.oasis.opendocument.text",
  "ods": "application/vnd.oasis.opendocument.spreadsheet",
};

// Returns the type of a file by the extension of its name.
String mimeTypeOf(String name) => _mimeTypes[_extensionOf(name)] ?? "application/octet-stream";

String _extensionOf(String name) => name.contains(".") ? name.split(".").last.toLowerCase() : "";

// Google Drive doesn't recognize every format, so the name counts too.
bool isImageFile(String name, String? mimeType) =>
    (mimeType ?? "").startsWith("image/") || mimeTypeOf(name).startsWith("image/");

bool isPdfFile(String name, String? mimeType) => mimeType == "application/pdf" || _extensionOf(name) == "pdf";
