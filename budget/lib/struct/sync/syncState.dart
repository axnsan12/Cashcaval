import 'package:budget/struct/databaseGlobal.dart' show uuid;
import 'package:budget/struct/sync/syncFile.dart';
import 'package:drift/isolate.dart' show DriftRemoteException;
import 'package:sqlite3/common.dart' show SqliteException;

// What this installation knows about the sync files. It lives in SharedPreferences, outside the database and the
// settings, so no backup or sync file carries it to another device.

// A device as the sync sheet shows it, from the newest file that this device has seen of it.
class SyncedDevice {
  const SyncedDevice({
    required this.name,
    required this.kind,
    required this.writtenAt,
    required this.file,
    required this.size,
    required this.schemaVersion,
    this.unreadable = false,
  });

  // Empty for a device whose files this one could never read.
  final String name;
  final SyncDeviceKind kind;
  final DateTime writtenAt;
  final String file;
  // In bytes.
  final int size;
  // The schema version of the file. A device skips a file with a newer one than its own.
  final int schemaVersion;
  // Whether this device couldn't read or merge the file, for another reason than its version.
  final bool unreadable;

  Map<String, dynamic> toJson() => {
        "name": name,
        "kind": kind.name,
        "writtenAt": writtenAt.millisecondsSinceEpoch,
        "file": file,
        "size": size,
        "schemaVersion": schemaVersion,
        "unreadable": unreadable,
      };

  static SyncedDevice fromJson(Map<String, dynamic> json) => SyncedDevice(
        name: json["name"],
        kind: SyncDeviceKind.values.asNameMap()[json["kind"]] ?? SyncDeviceKind.phone,
        writtenAt: DateTime.fromMillisecondsSinceEpoch(json["writtenAt"]),
        file: json["file"],
        size: json["size"],
        schemaVersion: json["schemaVersion"],
        unreadable: json["unreadable"] == true,
      );
}

// What went wrong in the last sync. The next one tries it again.
class SyncFailure {
  const SyncFailure({required this.step, required this.kind, required this.text, this.endedSync = false});

  // The error that ended a sync, as the user has read it.
  const SyncFailure.ofSync(this.text)
      : step = "sync",
        kind = "",
        endedSync = true;

  // The first line of the error only, because SQLite adds the values that it was given on the next ones.
  SyncFailure.of(this.step, Object error)
      : endedSync = false,
        kind = _kindOf(error),
        text = error.toString().split("\n").first;

  // The kind of an error: its type, and for an error of the database also SQLite's code and message, which name tables and
  // columns but no values. The queries run in another isolate, which wraps every error in the same type.
  static String _kindOf(Object error) => switch (error) {
        DriftRemoteException(:var remoteCause) => _kindOf(remoteCause),
        SqliteException(:var extendedResultCode, :var message) => "SqliteException $extendedResultCode $message",
        _ => error.runtimeType.toString(),
      };

  // What the sync was doing, such as "links".
  final String step;
  final String kind;
  final String text;
  // Whether it ended the sync. Without that, only one step failed, and this device sent its changes.
  final bool endedSync;

  // The same for the same problem at the next sync, also when the text names another row.
  String get key => "$step $kind";

  Map<String, dynamic> toJson() => {"step": step, "kind": kind, "text": text, "endedSync": endedSync};

  static SyncFailure? fromJson(Map<String, dynamic>? json) => json == null
      ? null
      : SyncFailure(
          step: json["step"],
          kind: json["kind"],
          text: json["text"],
          endedSync: json["endedSync"] == true,
        );
}

String _newDeviceKey() => uuid.v4().replaceAll("-", "").substring(0, 16);

class SyncState {
  SyncState({
    String? device,
    this.number = 0,
    this.delivered = true,
    List<String>? written,
    Map<String, List<String>>? merged,
    Map<String, SyncedDevice>? devices,
    Set<String>? formerDevices,
    this.formerMerged = false,
    this.settingsLeftOut = false,
    this.failure,
  })  : device = device ?? _newDeviceKey(),
        written = written ?? [],
        merged = merged ?? {},
        devices = devices ?? {},
        formerDevices = formerDevices ?? {};

  // The key of this installation in the names of its files.
  String device;
  // The number of its last file.
  int number;
  // The names of its last files, the newest last. A name is here before the file is written, so a file that the device
  // finds under its key and not here was written by another device.
  List<String> written;
  // Whether the storage took the last of these files. After an upload that broke off, a server can hold a part of it
  // under its name.
  bool delivered;
  // The files that are merged into this database, by device.
  Map<String, List<String>> merged;
  // The devices that the sync sheet shows, this one included.
  Map<String, SyncedDevice> devices;
  // Keys that this installation had before. Their files are merged like those of another device, and deleted once this
  // one has written a file.
  Set<String> formerDevices;
  // Whether this database holds changes from a file under a former key that no file of this device holds yet. They came
  // through a merge, so no row says that they are unsent.
  bool formerMerged;
  // Whether the last file of this device lacks its settings, because it hadn't taken over those of the other devices yet.
  bool settingsLeftOut;
  // What went wrong in the last sync, or null when it came through without an error. A storage that can't be reached doesn't
  // count while the app syncs by itself.
  SyncFailure? failure;

  static const int _keptNames = 6;

  void addWritten(String name) {
    written = [...written, name];
    if (written.length > _keptNames) written = written.sublist(written.length - _keptNames);
  }

  // Gives this installation a new key. `sameData` says that the database still holds what the files under the old key
  // hold. After a restored backup it doesn't, so all of them are merged again, and so are those of the other devices.
  void startNewDevice({required bool sameData}) {
    merged = sameData ? {...merged, device: written} : {};
    formerDevices = {...formerDevices, device};
    devices.remove(device);
    device = _newDeviceKey();
    number = 0;
    written = [];
    delivered = true;
    failure = null;
  }

  Map<String, dynamic> toJson() => {
        "device": device,
        "number": number,
        "written": written,
        "delivered": delivered,
        "merged": merged,
        "devices": {for (var MapEntry(:key, :value) in devices.entries) key: value.toJson()},
        "formerDevices": formerDevices.toList(),
        "formerMerged": formerMerged,
        "settingsLeftOut": settingsLeftOut,
        "failure": failure?.toJson(),
      };

  static SyncState fromJson(Map<String, dynamic> json) => SyncState(
        device: json["device"],
        number: json["number"],
        written: List<String>.from(json["written"]),
        delivered: json["delivered"] != false,
        merged: {
          for (var MapEntry(:key, :value) in (json["merged"] as Map<String, dynamic>).entries)
            key: List<String>.from(value),
        },
        devices: {
          for (var MapEntry(:key, :value) in (json["devices"] as Map<String, dynamic>).entries)
            key: SyncedDevice.fromJson(value),
        },
        formerDevices: Set<String>.from(json["formerDevices"]),
        formerMerged: json["formerMerged"] == true,
        settingsLeftOut: json["settingsLeftOut"] == true,
        failure: SyncFailure.fromJson(json["failure"]),
      );
}
