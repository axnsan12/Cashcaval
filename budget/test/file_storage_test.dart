import 'dart:typed_data';

import 'package:budget/struct/files/fileWriter.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/storage/driveFileStorage.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/webDavStorage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_drive_files.dart';
import 'helpers/dav_server.dart';

// What attachments need from a storage: files directly in its folder, their ids, the progress of a transfer and an end of
// it (docs/features/storage.md §6). Data is invented.

void main() {
  final Uint8List photo = Uint8List.fromList(List.generate(200000, (i) => i % 251));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  group('a WebDAV server', () {
    late DavServer server;
    WebDavStorage open() => WebDavStorage(
          address: server.address,
          user: DavServer.user,
          password: DavServer.password,
          folder: "Cashcaval",
        );

    setUp(() async => server = await DavServer.start());
    tearDown(() => server.stop());

    test('tells how much of a file is on its way, in both directions', () async {
      WebDavStorage storage = open();
      List<int> sent = [], received = [];
      await storage.write("receipt.jpg", photo, onlyNew: true, onProgress: sent.add);
      expect(server.files["Cashcaval/receipt.jpg"], photo);
      expect(sent.last, photo.length);
      expect(sent.length, greaterThan(3));
      expect(await storage.read("receipt.jpg", onProgress: received.add), photo);
      expect(received.last, photo.length);
      expect((await storage.list("")).files.single.name, "receipt.jpg");
      storage.close();
    });

    test('leaves a file alone whose name is taken since the listing', () async {
      WebDavStorage storage = open();
      await storage.write("receipt.jpg", photo);
      await expectLater(
        storage.write("receipt.jpg", Uint8List(3), onlyNew: true),
        throwsA(isA<StorageException>().having((e) => e.problem, "problem", StorageProblem.taken)),
      );
      expect(server.files["Cashcaval/receipt.jpg"], photo);

      // Two devices that both saw no such file.
      FileWriter one = FileWriter(open(), place: "cloud"), two = FileWriter(open(), place: "cloud");
      Future<WrittenFile> write(FileWriter writer, Uint8List bytes) => writer.write(bytes,
          filePk: fileKeyOf(bytes), path: "bill.pdf", mimeType: null, takenPaths: const {});
      await one.filesIn("");
      await two.filesIn("");
      expect((await write(one, Uint8List(4))).path, "bill.pdf");
      expect((await write(two, Uint8List(5))).path, "bill (2).pdf");
      expect(server.files["Cashcaval/bill.pdf"], Uint8List(4));
      storage.close();
    });

    test('hears no more of an upload once the connection is closed', () async {
      WebDavStorage storage = open();
      server.refuse = (method, path) {
        storage.close();
        return null;
      };
      await expectLater(
        storage.write("receipt.jpg", photo, onProgress: (_) {}),
        throwsA(isA<StorageException>().having((e) => e.problem.isConnection, "isConnection", isTrue)),
      );
    });
  });

  test('no path leads out of the folder', () async {
    DavServer server = await DavServer.start();
    addTearDown(server.stop);
    FakeDriveFiles drive = FakeDriveFiles();
    String outside = drive.addContent("a.pdf", Uint8List(3));
    for (FileStorage storage in [
      WebDavStorage(address: server.address, user: DavServer.user, password: DavServer.password, folder: "Cashcaval"),
      DriveFileStorage(drive),
    ]) {
      for (String path in ["../a.pdf", "Statements/../../a.pdf", "/a.pdf", "Statements//a.pdf", r"..\a.pdf"]) {
        Matcher isRefused =
            throwsA(isA<StorageException>().having((e) => e.problem, "problem", StorageProblem.missing));
        await expectLater(storage.read(path), isRefused, reason: path);
        await expectLater(storage.write(path, Uint8List(3)), isRefused, reason: path);
        await expectLater(storage.delete(path), isRefused, reason: path);
        await expectLater(storage.list(path), isRefused, reason: path);
      }
    }
    expect(server.requests, isEmpty);
    expect(drive.files.keys, [outside]);
  });

  test('Google Drive keeps attachments directly in the folder, and gives the id of each file', () async {
    FakeDriveFiles files = FakeDriveFiles();
    DriveFileStorage storage = DriveFileStorage(files);
    String? id = await storage.write("receipt.jpg", photo);
    await storage.write("Statements/ING/a.pdf", Uint8List(3));
    expect(files.files[id]!.$1.name, "receipt.jpg");
    StorageEntry entry = (await DriveFileStorage(files).list("")).files.single;
    expect((entry.name, entry.size, entry.id), ("receipt.jpg", photo.length, id));
    expect(await DriveFileStorage(files).read("receipt.jpg"), photo);
    expect(await DriveFileStorage(files).read("Statements/ING/a.pdf"), Uint8List(3));
  });
}
