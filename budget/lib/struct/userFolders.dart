import 'dart:io' show Directory, File, Platform;

import 'package:budget/struct/storage/errorForLog.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

// The folders that the user has files saved to, such as an export: Downloads, or one that they pick. Only Android has
// them. A browser saves files by itself, and iOS opens the share sheet.

// Whether files are saved to a folder that the user chooses.
bool get savesToFolder => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

class UserFolder {
  const UserFolder.picked(this.uri, String this._name);
  const UserFolder._downloads()
      : uri = null,
        _name = null;
  static const UserFolder downloads = UserFolder._downloads();

  // What Android's picker granted access to. Null for Downloads.
  final Uri? uri;
  final String? _name;

  // How the user knows the folder, such as "Documents/Bank".
  String get name => _name ?? "downloads-folder".tr();
}

// Android lists the folder, but refuses new files in it.
class FolderNotWritable implements Exception {
  const FolderNotWritable(this.name);
  final String name;

  @override
  String toString() => "folder-not-writable".tr(args: [name]);
}

abstract class UserFolders {
  // Whether files can go to Downloads without asking the user for a permission or a folder.
  Future<bool> canWriteToDownloads();

  // Asks for a folder with the system's picker. Returns null when the user closes it, and throws FolderNotWritable for a
  // folder that takes no files.
  Future<UserFolder?> pick();

  // Writes a new file and returns where it is, such as "Downloads/export.csv". Throws when the folder can't be written.
  Future<String> write(UserFolder folder, {required String fileName, required List<int> bytes});
}

// Talks to UserFolders.kt.
class PlatformUserFolders implements UserFolders {
  const PlatformUserFolders();
  static const MethodChannel channel = MethodChannel("me.cvjd.cashcaval/user_folders");

  @override
  Future<bool> canWriteToDownloads() async {
    try {
      return await channel.invokeMethod<bool>("canWriteToDownloads") ?? false;
    } catch (e) {
      print("Error looking for the Downloads folder: " + errorForLog(e));
      return false;
    }
  }

  @override
  Future<UserFolder?> pick() async {
    Uri? uri = await FilePicker.pickDirectory();
    if (uri == null) return null;
    Map<Object?, Object?> folder =
        (await channel.invokeMapMethod<Object?, Object?>("describe", {"folder": uri.toString()}))!;
    String name = folder["name"] as String;
    if (folder["writable"] != true) throw FolderNotWritable(name);
    return UserFolder.picked(uri, name);
  }

  @override
  Future<String> write(UserFolder folder, {required String fileName, required List<int> bytes}) async {
    // The file goes to Android as a path, because a backup can be too large for a message to the native code.
    Directory directory = await (await getTemporaryDirectory()).createTemp("save");
    try {
      File file = File("${directory.path}${Platform.pathSeparator}file");
      await file.writeAsBytes(bytes, flush: true);
      String? name = await channel.invokeMethod<String>("write", {
        "path": file.path,
        "folder": folder.uri?.toString(),
        "fileName": fileName,
      });
      return "${folder.name}/${name ?? fileName}";
    } finally {
      // The file is saved even when its copy stays behind. Android clears the cache by itself.
      await directory.delete(recursive: true).then<void>((_) {}, onError: (_) {});
    }
  }
}

// The folders that the app uses. Tests replace them.
UserFolders userFolders = const PlatformUserFolders();
