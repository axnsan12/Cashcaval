import 'dart:convert';
import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/userFolders.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:universal_html/html.dart' show AnchorElement;

// On Android -> Save the file to `folder`, or to one that the user picks when it is null or can't be written -> Share file
// On Web -> Download file via web
// On iOS -> Share file

Future<bool> saveFile({
  // Wrap the caller in a builder and pass its context
  required BuildContext boxContext,
  // One of dataStore or dataString
  required List<int>? dataStore,
  required String? dataString,
  required String fileName,
  required String successMessage,
  required String errorMessage,
  // Null when the user has picked none, and where files go to no folder.
  required UserFolder? folder,
  bool shareFile = false,
}) async {
  if (dataStore == null && dataString == null) {
    throw ("Both arguments cannot be null");
  }
  if (kIsWeb) {
    try {
      String base64String = base64Encode(
          dataStore != null ? dataStore : utf8.encode(dataString!));
      AnchorElement anchor = AnchorElement(
          href: 'data:application/octet-stream;base64,$base64String')
        ..download = fileName
        ..style.display = 'none';
      anchor.click();
      openSnackbar(SnackbarMessage(
        title: successMessage,
        description: fileName,
        icon: appStateSettings["outlinedIcons"]
            ? Icons.download_done_outlined
            : Icons.download_done_rounded,
      ));
      return true;
    } catch (e) {
      openSnackbar(SnackbarMessage(
        title: errorMessage,
        description: e.toString(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.warning_outlined
            : Icons.warning_rounded,
      ));
      print("Error saving file to device: " + e.toString());
      return false;
    }
  }

  if (shareFile || !savesToFolder) {
    try {
      int lastIndex = fileName.lastIndexOf('.');
      String? fileExtension;
      if (lastIndex != -1 && lastIndex < fileName.length - 1) {
        fileExtension = fileName.substring(lastIndex + 1);
      }
      List<XFile> files = [];
      if (dataStore != null) {
        Uint8List convertedDataStore = Uint8List.fromList(dataStore);
        files = [
          XFile.fromData(
            convertedDataStore,
            name: fileName,
            mimeType: fileExtension,
          )
        ];
      } else if (dataString != null) {
        Uint8List convertedDataString =
            Uint8List.fromList(utf8.encode(dataString));
        files = [
          XFile.fromData(
            convertedDataString,
            name: fileName,
            mimeType: fileExtension,
          )
        ];
      }

      final box = boxContext.findRenderObject() as RenderBox?;
      if (box != null) {
        ShareResult result = await Share.shareXFiles(
          files,
          subject: fileName,
          sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
          fileNameOverrides: [fileName],
        );
        if (result.status != ShareResultStatus.success) {
          throw ("No application selected");
        }
      } else {
        throw ("Share sheet origin could not be found!");
      }

      openSnackbar(SnackbarMessage(
        title: successMessage.tr(),
        description: fileName,
        icon: appStateSettings["outlinedIcons"]
            ? Icons.download_done_outlined
            : Icons.download_done_rounded,
        timeout: Duration(milliseconds: 5000),
      ));
      return true;
    } catch (e) {
      openSnackbar(SnackbarMessage(
        title: errorMessage.tr(),
        description: e.toString(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.warning_outlined
            : Icons.warning_rounded,
      ));
      print("Error saving file to device: " + e.toString());
      return false;
    }
  }

  try {
    String? filePath = await _writeToFolder(
      folder,
      fileName: fileName,
      bytes: dataStore ?? utf8.encode(dataString!),
      errorTitle: errorMessage.tr(),
    );
    if (filePath == null) {
      openSnackbar(SnackbarMessage(
        title: errorMessage.tr(),
        description: "no-folder-selected".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.warning_outlined
            : Icons.warning_rounded,
      ));
      print("No folder selected");
      return false;
    }

    openSnackbar(SnackbarMessage(
      title: successMessage.tr(),
      description: filePath,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.download_done_outlined
          : Icons.download_done_rounded,
      timeout: Duration(milliseconds: 5000),
    ));
    return true;
  } catch (e) {
    print("Error saving file to device: " + e.toString());
    return await saveFile(
      boxContext: boxContext,
      dataStore: dataStore,
      dataString: dataString,
      fileName: fileName,
      successMessage: successMessage,
      errorMessage: errorMessage,
      folder: null,
      shareFile: true,
    );
  }
}

// Writes the file and returns where it is. Without a folder, and when the file can't be written to it, the user picks
// another one. Returns null when they pick none.
Future<String?> _writeToFolder(
  UserFolder? folder, {
  required String fileName,
  required List<int> bytes,
  required String errorTitle,
}) async {
  UserFolder? target = folder;
  while (true) {
    String failed;
    try {
      target ??= await userFolders.pick();
      if (target == null) return null;
      return await userFolders.write(target, fileName: fileName, bytes: bytes);
    } on FolderNotWritable catch (e) {
      failed = e.name;
    } catch (e) {
      // Without a folder, the picker itself failed.
      if (target == null) rethrow;
      print("Error saving a file: " + errorForLog(e));
      failed = target.name;
    }
    dynamic another = await openPopup(
      null,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.folder_off_outlined
          : Icons.folder_off_rounded,
      title: errorTitle,
      description: FolderNotWritable(failed).toString(),
      onSubmit: () => popRoute(null, true),
      onSubmitLabel: "choose-folder".tr(),
      onCancel: () => popRoute(null, false),
      onCancelLabel: "cancel".tr(),
    );
    if (another != true) return null;
    target = null;
  }
}
