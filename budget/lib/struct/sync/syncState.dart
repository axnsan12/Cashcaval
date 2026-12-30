import 'package:budget/struct/databaseGlobal.dart' show uuid;
import 'package:budget/struct/sync/syncFile.dart';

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
      );
}
