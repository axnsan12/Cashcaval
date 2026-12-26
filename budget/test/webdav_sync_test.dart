import 'dart:io';
import 'dart:typed_data';

import 'package:budget/struct/storage/webDavStorage.dart';
import 'package:budget/struct/sync/folderSyncStorage.dart';
import 'package:budget/struct/sync/syncFile.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/dav_server.dart';
import 'helpers/sync_harness.dart';

// Devices that sync through a WebDAV server on this machine (docs/features/storage.md §5.4, §6). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late SyncTestDevices bed;
  late DavServer server;

  setUpAll(() async {
    await SyncTestDevices.setUpAll();
    // The binding of the tests answers every request with an error. These go to the server of the test.
    HttpOverrides.global = null;
  });

  setUp(() async {
    bed = SyncTestDevices();
    server = await DavServer.start();
  });

  tearDown(() async {
    await server.stop();
    await bed.close();
  });

  DateTime at(int minute) => DateTime(2026, 1, 1, 9, minute);

  Future<SyncResult> sync(Device device) async {
    WebDavStorage storage = WebDavStorage(
      address: server.address,
      user: DavServer.user,
      password: DavServer.password,
      folder: "Cashcaval",
    );
    try {
      return await device.sync(null, storage: FolderSyncStorage(storage));
    } finally {
      storage.close();
    }
  }

  test('two devices exchange their changes, and a sync without any is one listing', () async {
    Device a = bed.device("a"), b = bed.device("b");
    await a.addTransaction("t1", at(1));
    expect((await sync(a)).uploaded, isTrue);
    await b.addTransaction("t2", at(2));
    await b.addTransaction("t1", at(3), name: "changed");
    await sync(b);
    await b.removeTransaction("t2");
    await sync(b);
    await sync(a);
    expect(await a.transactionNames(), {"t1": "changed"});
    expect(await a.content(), await b.content());
    expect(b.devices.keys, {"a", "b"});

    server.requests.clear();
    expect((await sync(b)).uploaded, isFalse);
    expect(server.requests, ["PROPFIND Cashcaval/Sync"]);
  });

  test('a device keeps its last two files on the server', () async {
    Device a = bed.device("a");
    for (int i = 1; i <= 4; i++) {
      await a.addTransaction("t$i", at(i));
      await sync(a);
    }
    List<SyncFileName?> names = [
      for (String path in server.files.keys) SyncFileName.tryParse(path.substring("Cashcaval/Sync/".length)),
    ];
    expect([for (SyncFileName? name in names) name!.number], [3, 4]);
  });

  test('a file that an upload left half written waits for the next one of its device', () async {
    Device a = bed.device("a"), b = bed.device("b");
    await a.addTransaction("t1", at(1));
    await sync(a);
    String path = server.files.keys.single;
    Uint8List whole = server.files[path]!;
    server.files[path] = Uint8List.sublistView(whole, 0, whole.length ~/ 2);
    await sync(b);
    expect(await b.transactionNames(), isEmpty);
    expect(b.state.devices[a.state.device]!.unreadable, isTrue);

    await a.addTransaction("t2", at(2));
    await sync(a);
    await sync(b);
    expect((await b.transactionNames()).keys, {"t1", "t2"});
  });

  test('an upload that broke off is sent again, also when nothing has changed since', () async {
    Device a = bed.device("a"), b = bed.device("b");
    await a.addTransaction("t1", at(1));
    // Everything has gone to another storage before.
    await a.sync(bed.remote);
    server.refuse = (method, path) {
      if (method != "PUT") return null;
      // The server keeps what arrived.
      server.folders.addAll(["Cashcaval", "Cashcaval/Sync"]);
      server.files[path] = Uint8List(10);
      return 500;
    };
    await expectLater(sync(a), throwsA(anything));
    expect(server.files, hasLength(1));
    server.refuse = null;
    expect((await sync(a)).uploaded, isTrue);
    expect((await sync(a)).uploaded, isFalse);
    await sync(b);
    expect((await b.transactionNames()).keys, {"t1"});
  });

  test('a device that changes the storage brings all of its data along', () async {
    Device a = bed.device("a"), b = bed.device("b");
    await a.addTransaction("t1", at(1));
    // Both sync with another storage first.
    await a.sync(bed.remote);
    await b.sync(bed.remote);
    expect((await sync(b)).uploaded, isTrue);
    expect((await sync(a)).uploaded, isTrue);
    Device c = bed.device("c");
    await sync(c);
    expect((await c.transactionNames()).keys, {"t1"});
    // Back at the first storage, the device's own files there are still its own.
    String key = a.state.device;
    await a.addTransaction("t2", at(2));
    await a.sync(bed.remote);
    expect(a.state.device, key);
    await b.sync(bed.remote);
    expect((await b.transactionNames()).keys, {"t1", "t2"});
  });

  test('a wrong clock is corrected by the clock of the server', () async {
    Device a = bed.device("a")..skew = const Duration(hours: 1);
    Device b = bed.device("b");
    await a.addTransaction("t1", a.now(), name: "earlier");
    await b.addTransaction("t1", b.now().add(const Duration(minutes: 5)), name: "later");
    // The client of both devices goes by the clock of this machine. For the device whose clock is ahead, the server's is
    // behind instead.
    Future<void> syncA() async {
      server.clockAhead = -a.skew;
      await sync(a);
      server.clockAhead = Duration.zero;
    }

    await syncA();
    await sync(b);
    await syncA();
    expect(await a.transactionNames(), {"t1": "later"});
    expect(await b.transactionNames(), {"t1": "later"});
  });
}
