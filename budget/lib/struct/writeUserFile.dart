import 'dart:io' show File, Platform;

import 'package:file_picker/file_picker.dart';

// The Download folder of an Android phone's owner. Another user of the phone can't reach it.
const String androidDownloadFolder = "/storage/emulated/0/Download";

// Asks the user for a folder and returns its path, or null when they pick none. Tests replace it.
Future<String?> Function() userFolderPicker = () => FilePicker.getDirectoryPath();

// Writes a file for the user into `folder`, and into a folder that they pick when that one can't be written. Returns
// the file's path, or null when the user picks no folder. Throws when the picked folder can't be written either.
Future<String?> writeUserFile({
  required String folder,
  required String fileName,
  required List<int> bytes,
}) async {
  Future<String> write(String folder) async {
    File file = File("$folder${Platform.pathSeparator}$fileName");
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  try {
    return await write(folder);
  } catch (e) {
    print("Error saving a file, asking for a folder: " + e.toString());
  }
  String? picked = await userFolderPicker();
  return picked == null ? null : await write(picked);
}
