import 'dart:async';

import 'package:budget/pages/storage/storageChoices.dart';
import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/files/attachFiles.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

// Attaching the files that the user picks. The link is there at once, and the upload follows (struct/files/).

// Takes a photo with the camera or picks one from the gallery, and attaches it. Returns its link, or null. With compress
// set, the photo is compressed by the settings first.
Future<String?> pickAndAttachPhoto({required ImageSource source, required bool compress}) => _attachPicked(() async {
      final ImagePicker picker = ImagePicker();
      final XFile? photo = await picker.pickImage(source: source);
      if (photo == null) {
        if (source == ImageSource.camera) throw ("no-photo-taken".tr());
        if (source == ImageSource.gallery) throw ("no-file-selected".tr());
        throw ("error-getting-photo");
      }
      return (await photo.readAsBytes(), photo.name);
    }, compress: compress);

// Picks a file and attaches it. Returns its link, or null. With compress set, a photo is compressed by the settings
// first; other files stay as they are.
Future<String?> pickAndAttachFile({required bool compress}) => _attachPicked(() async {
      PlatformFile? pickedFile = await FilePicker.pickFile();
      if (pickedFile == null) throw ("no-file-selected".tr());
      return (await pickedFile.readAsBytes(), pickedFile.name);
    }, compress: compress);

Future<String?> _attachPicked(Future<(Uint8List, String)> Function() pick, {required bool compress}) async {
  dynamic link = await openLoadingPopupTryCatch(() async {
    var (Uint8List bytes, String name) = await pick();
    return await addAttachment(database, await prepareAttachment(bytes, name: name, compress: compress));
  }, onError: showAttachError);
  if (link is! String) return null;
  unawaited(fileUploads.run(interactive: true));
  return link;
}

void showAttachError(dynamic e) {
  openSnackbar(
    SnackbarMessage(
      title: "error-attaching-file".tr(),
      description: e.toString(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.error_outlined
          : Icons.error_rounded,
    ),
  );
}

// Attaches files to a saved entry behind a loading popup, because compressing them takes a moment. Asks for a storage
// first when there is none. Returns whether every file is attached.
Future<bool> attachFilesToSaved(
  BuildContext context,
  CashcavalEntryRef entry, {
  required Future<List<PreparedAttachment>> Function() prepare,
}) async {
  if (!await ensureStorageForFiles(context)) return false;
  dynamic attached = await openLoadingPopupTryCatch(() async {
    await attachToEntry(database, entry, await prepare());
    return true;
  }, onError: showAttachError);
  unawaited(fileUploads.run(interactive: true));
  return attached == true;
}
