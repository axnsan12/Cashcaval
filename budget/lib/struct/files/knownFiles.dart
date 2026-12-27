import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewAttachments.dart' show driveFileIdOf;
import 'package:budget/struct/files/namedFile.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';

// The rows of all named files in memory, so that a note can show the name of a file in the place of its link. Listeners
// hear of each change.
class KnownFiles extends ChangeNotifier {
  Map<String, NamedFile> _byKey = {};
  Map<String, NamedFile> _byDriveId = {};
  StreamSubscription<List<NamedFile>>? _rows;

  // Follows the rows of a database.
  Future<void> watch(FinanceDatabase db) async {
    await _rows?.cancel();
    _rows = db.select(db.namedFiles).watch().listen(show);
  }

  Future<void> stop() async {
    await _rows?.cancel();
    _rows = null;
  }

  void show(List<NamedFile> files) {
    _byKey = {for (NamedFile file in files) file.filePk: file};
    _byDriveId = {
      for (NamedFile file in files)
        if (file.driveFileId != null) file.driveFileId!: file,
    };
    notifyListeners();
  }

  // Returns the file behind a link, also behind one to Google Drive that has a row. Null for any other link.
  NamedFile? behind(String link) {
    String? filePk = fileKeyOfLink(link);
    if (filePk != null) return _byKey[filePk];
    if (!link.contains("drive.google.com")) return null;
    return _byDriveId[driveFileIdOf(link)];
  }

  // Returns what a note shows in the place of the link of a file, or null for a link that shows its address.
  String? labelOf(String link) {
    NamedFile? file = behind(link);
    if (file != null) return pickedNameOf(nameOf(file.path));
    return fileKeyOfLink(link) == null ? null : "file".tr();
  }
}

final KnownFiles knownFiles = KnownFiles();
