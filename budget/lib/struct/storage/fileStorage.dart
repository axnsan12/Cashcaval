import 'dart:typed_data';

import 'package:easy_localization/easy_localization.dart';

// The folder of a storage provider (docs/features/storage.md §6). Paths are relative to it, such as
// "Backups/cashcaval-2026-12-26-093000-Pixel-v1012.sqlite". A file is written once and never changes. No code relies on
// a rename, a lock or the modification times of a server.
abstract class FileStorage {
  // Lists the files directly in a folder. The list is empty when the folder doesn't exist.
  Future<StorageListing> list(String folder);
  Future<Uint8List> read(String path);
  // Creates the folders that are missing.
  Future<void> write(String path, Uint8List bytes, {String? mimeType});
  // Does nothing when the file is gone.
  Future<void> delete(String path);
  // Ends the connection to the server.
  void close();
}

class StorageEntry {
  const StorageEntry({required this.name, required this.size, this.modified});
  final String name;
  // In bytes.
  final int size;
  // The time that the server gives, for a file whose name holds none.
  final DateTime? modified;
}

class StorageListing {
  const StorageListing(this.files, {this.clockError});
  final List<StorageEntry> files;
  // What to add to this device's clock to get the server's, in milliseconds. 0 when the clock is right, and null when
  // the storage has no clock that the device can read.
  final int? clockError;
}

// Why a storage didn't do what it was asked.
enum StorageProblem {
  // No server has the name in the address, or the device has no connection to ask for it.
  serverUnknown,
  // The server doesn't answer, or is down for maintenance.
  unreachable,
  // The browser gives no reason: the server can't be reached, or it doesn't allow web pages of other sites.
  blockedByBrowser,
  // The server is in the local network, and Android doesn't let the app reach it.
  localNetworkDenied,
  // The certificate of the server isn't trusted.
  certificate,
  // The server doesn't speak HTTPS at the address.
  noHttps,
  // The user name or the password is wrong.
  refused,
  // The user may not read the folder.
  denied,
  // The user may not write into the folder.
  readOnly,
  // The storage has no space left.
  full,
  missing,
  // Another kind of server answers at the address.
  wrongAddress,
  failed;

  // Whether the storage may work again later without the user, such as at home for a server in the home network. In
  // another network, another device can have the address of that server.
  bool get isConnection => switch (this) {
        serverUnknown || unreachable || blockedByBrowser || wrongAddress => true,
        _ => false,
      };
}

class StorageException implements Exception {
  const StorageException(this.problem, {this.status});
  final StorageProblem problem;
  // The HTTP status of the answer.
  final int? status;

  String get message {
    String text = switch (problem) {
      StorageProblem.serverUnknown => "storage-server-unknown".tr(),
      StorageProblem.unreachable => "storage-unreachable".tr(),
      StorageProblem.blockedByBrowser => "storage-blocked-by-browser".tr(),
      StorageProblem.localNetworkDenied => "storage-local-network-denied".tr(),
      StorageProblem.certificate => "storage-certificate".tr(),
      StorageProblem.noHttps => "storage-no-https".tr(),
      StorageProblem.refused => "storage-refused".tr(),
      StorageProblem.denied => "storage-denied".tr(),
      StorageProblem.readOnly => "storage-read-only".tr(),
      StorageProblem.full => "storage-full".tr(),
      StorageProblem.missing => "storage-missing".tr(),
      StorageProblem.wrongAddress => "storage-wrong-address".tr(),
      StorageProblem.failed => "storage-failed".tr(),
    };
    return status == null ? text : "$text · $status";
  }

  @override
  String toString() => message;
}
