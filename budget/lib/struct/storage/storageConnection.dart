import 'dart:convert';

import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/localNetwork.dart';
import 'package:budget/struct/storage/webDavStorage.dart';
import 'package:easy_localization/easy_localization.dart';

// The storage that this device uses for sync and cloud backups (docs/features/storage.md §7). Two devices can reach one
// storage by different addresses, so the connection stays on the device: SharedPreferences hold it, outside the
// settings, and the secret store holds the password.

enum StorageKind { googleDrive, webDav }

const String googleDrivePlace = "drive.google.com / Cashcaval";

class StorageConnection {
  const StorageConnection.googleDrive()
      : kind = StorageKind.googleDrive,
        address = "",
        user = "",
        folder = "",
        serverMark = null;
  const StorageConnection.webDav({required this.address, required this.user, required this.folder, this.serverMark})
      : kind = StorageKind.webDav;

  final StorageKind kind;
  // Where the folder is, for a WebDAV server.
  final String address;
  final String user;
  final String folder;
  // How a server without HTTPS is known again (WebDavStorage.serverMark).
  final String? serverMark;

  String get label => storageLabel(kind);

  // The provider and the folder in it, such as "cloud.example.org / Cashcaval".
  String get place => switch (kind) {
        StorageKind.googleDrive => googleDrivePlace,
        StorageKind.webDav => "$server / $folder",
      };

  // The host of the server, with its port when that isn't the usual one. The rows of files hold it, and they go into the
  // synced data and the backups, so it never has a user name or a password from the address.
  String get server => Uri.tryParse(address)?.replace(userInfo: "").authority ?? "";

  // Whether both reach the same folder as the same user, at the same address.
  bool isSameStorage(StorageConnection other) => kind == other.kind && place == other.place && user == other.user;

  Map<String, dynamic> toJson() =>
      {"kind": kind.name, "address": address, "user": user, "folder": folder, "serverMark": serverMark};

  static StorageConnection fromJson(Map<String, dynamic> json) => switch (StorageKind.values.byName(json["kind"])) {
        StorageKind.googleDrive => const StorageConnection.googleDrive(),
        StorageKind.webDav =>
          StorageConnection.webDav(
            address: json["address"],
            user: json["user"],
            folder: json["folder"],
            serverMark: json["serverMark"],
          ),
      };
}

String storageLabel(StorageKind kind) => switch (kind) {
      StorageKind.googleDrive => "google-drive".tr(),
      StorageKind.webDav => "WebDAV",
    };

// Where Cashcaval puts files, such as "My Drive › Cashcaval › Statements › ING" or "cloud.example.org / Cashcaval /
// Statements / ING". Only the folders without a storage.
String storageFolderPlace(List<String> folders) {
  StorageConnection? connection = storageConnection;
  return switch (connection?.kind) {
    null => folders.join(" › "),
    StorageKind.googleDrive => ["my-drive".tr(), "Cashcaval", ...folders].join(" › "),
    StorageKind.webDav => [connection!.place, ...folders].join(" / "),
  };
}

// SharedPreferences key of the connection. It holds `_noStorage` once the user has disconnected a storage other than
// Google Drive.
const String storageConnectionPreference = "storageConnection";
const String _noStorage = "none";
const String webDavPasswordSecret = "storage.webDavPassword";

// The connection that the user made to another storage than Google Drive.
StorageConnection? _connection;
// Whether Google Drive is the storage whenever the user is signed in to Google. A user who picked another storage, or
// disconnected one, can be signed in to Google for the attachments alone.
bool _followsGoogleSignIn = true;

// The storage in use, or null without one.
StorageConnection? get storageConnection =>
    _connection ??
    (_followsGoogleSignIn && appStateSettings["hasSignedIn"] == true ? const StorageConnection.googleDrive() : null);

bool get isGoogleDriveStorage => storageConnection?.kind == StorageKind.googleDrive;

// Whether a sign-in to Google makes Google Drive the storage.
bool get googleSignInConnectsStorage => _connection == null && _followsGoogleSignIn;

// Whether another storage than Google Drive refused the user name or the password since the last sync that the app or the
// user started.
bool storageRefused = false;

// Reads the connection at the start of the app.
void loadStorageConnection() {
  String? stored = sharedPreferences.getString(storageConnectionPreference);
  _connection = null;
  _followsGoogleSignIn = stored == null;
  if (stored == null || stored == _noStorage) return;
  try {
    _connection = StorageConnection.fromJson(json.decode(stored));
  } catch (e) {
    print("Error reading the storage connection: " + e.toString());
  }
}

Future<void> saveWebDavConnection(StorageConnection connection, String password) async {
  await secretStore.write(webDavPasswordSecret, password);
  await sharedPreferences.setString(storageConnectionPreference, json.encode(connection.toJson()));
  _connection = connection;
  _followsGoogleSignIn = false;
}

// Makes Google Drive the storage of a user who is signed in to Google.
Future<void> saveGoogleDriveConnection() async {
  await sharedPreferences.remove(storageConnectionPreference);
  await secretStore.write(webDavPasswordSecret, null);
  _connection = null;
  _followsGoogleSignIn = true;
}

// Forgets the connection to another storage than Google Drive.
Future<void> deleteStorageConnection() async {
  await sharedPreferences.setString(storageConnectionPreference, _noStorage);
  await secretStore.write(webDavPasswordSecret, null);
  _connection = null;
  _followsGoogleSignIn = false;
}

// Opens the storage of a connection. A connection that isn't in use yet comes with its password. `byUser` says that the
// user has just asked for it, and is not set for a sync or a backup that the app starts. Tests replace it.
Future<FileStorage> Function(StorageConnection connection, {String? password, bool byUser}) openFileStorage =
    _openFileStorage;

Future<FileStorage> _openFileStorage(StorageConnection connection, {String? password, bool byUser = false}) async {
  try {
    password ??= await secretStore.read(webDavPasswordSecret);
  } catch (e) {
    print("Error reading the password of the storage: " + e.toString());
  }
  // Android doesn't copy the secrets of an app to a new phone, so the user has to enter the password there again.
  if (password == null) throw const StorageException(StorageProblem.refused);
  Uri address = Uri.parse(connection.address);
  if (!await mayReachHost(address.host)) {
    throw const StorageException(StorageProblem.localNetworkDenied);
  }
  return WebDavStorage(
    address: address,
    user: connection.user,
    password: password,
    folder: connection.folder,
    serverMark: connection.serverMark,
    byUser: byUser,
  );
}
