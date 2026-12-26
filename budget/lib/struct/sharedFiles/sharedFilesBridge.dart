import 'dart:io';

import 'package:budget/functions.dart';
import 'package:budget/struct/sharedFiles/sharedFile.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// The way from Android's share menu to the app. SharedFiles.kt copies the files of a share to the app's
// cache and answers on this channel. Nothing here logs a file's name, path or content.

abstract class SharedFilesBridge {
  const SharedFilesBridge();

  // Calls `onShared` each time the files of a share are ready to be taken.
  void listen(VoidCallback onShared);

  // Whether a share waits, also while its files are still being copied.
  Future<bool> waiting();

  // Takes the shares that are ready, oldest first. The app holds their files in memory from here on, and
  // the copies are deleted.
  Future<List<Share>> take();
}

class AndroidSharedFiles extends SharedFilesBridge {
  const AndroidSharedFiles();

  static const MethodChannel channel = MethodChannel(
    "me.cvjd.cashcaval/sharedFiles",
  );

  static bool get _supported =>
      !kIsWeb && getPlatform(ignoreEmulation: true) == PlatformOS.isAndroid;

  @override
  void listen(VoidCallback onShared) {
    if (!_supported) return;
    channel.setMethodCallHandler((call) async {
      if (call.method == "shared") onShared();
      return null;
    });
  }

  @override
  Future<bool> waiting() async {
    if (!_supported) return false;
    try {
      return await channel.invokeMethod<bool>("waiting") ?? false;
    } catch (e) {
      print("Could not ask for shared files: ${e.runtimeType}");
      return false;
    }
  }

  @override
  Future<List<Share>> take() async {
    if (!_supported) return [];
    List<Object?> shares;
    try {
      shares = await channel.invokeListMethod<Object?>("take") ?? [];
    } catch (e) {
      print("Could not take shared files: ${e.runtimeType}");
      return [];
    }
    return [
      for (Object? share in shares)
        if (share is Map) await readShare(share),
    ];
  }
}

// Reads the files of a share that SharedFiles.kt copied, and deletes the copies.
Future<Share> readShare(Map<Object?, Object?> share) async {
  List<SharedFile> files = [];
  int unreadable = share["unreadable"] as int? ?? 0;
  for (Object? entry in share["files"] as List? ?? const []) {
    if (entry is! Map) continue;
    File copy = File(entry["path"] as String);
    try {
      Uint8List bytes = await copy.readAsBytes();
      files.add(
        SharedFile(
          name: entry["name"] as String?,
          type: entry["type"] as String?,
          bytes: bytes,
        ),
      );
    } catch (e) {
      print("Could not read a shared file: ${e.runtimeType}");
      unreadable++;
    }
    try {
      await copy.delete();
      // The folder of the share goes with its last file.
      if (await copy.parent.list().isEmpty) await copy.parent.delete();
    } catch (e) {
      print("Could not delete a shared file: ${e.runtimeType}");
    }
  }
  return Share(
    files: files,
    unreadable: unreadable,
    tooLarge: share["tooLarge"] as int? ?? 0,
    left: share["left"] as int? ?? 0,
  );
}
