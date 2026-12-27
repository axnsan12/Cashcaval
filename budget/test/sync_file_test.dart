import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show GZipDecoder;
import 'package:budget/struct/sync/driveSyncStorage.dart';
import 'package:budget/struct/sync/syncFile.dart';
import 'package:budget/struct/sync/syncStorage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// The sync files (docs/features/storage.md §5.3) and their folder in Google Drive.
void main() {
  Uint8List database = Uint8List.fromList(List.generate(5000, (i) => i % 7));
  SyncFileWriter writer = SyncFileWriter(
    name: "Mira's Pixel · 10a",
    kind: SyncDeviceKind.phone,
    writtenAt: DateTime.fromMillisecondsSinceEpoch(1766743200000),
  );

  group("a sync file", () {
    test("says which device wrote it and when, and any gzip reader opens it", () async {
      var (SyncFileName name, Uint8List bytes) =
          await packSyncFile(database, device: "k3y", number: 12, writer: writer);
      expect(name.toString(), matches(r"^k3y\.12\.[0-9a-f]{16}\.sqlite\.gz$"));
      var (Uint8List content, SyncFileWriter read) = (await unpackSyncFile(name, bytes))!;
      expect(content, database);
      expect((read.name, read.kind, read.writtenAt), (writer.name, writer.kind, writer.writtenAt));
      expect(gzip.decode(bytes), database);
      // What a browser without compression streams uses.
      expect(GZipDecoder().decodeBytes(bytes), database);
    });

    test("that is cut off or changed counts as not there", () async {
      var (SyncFileName name, Uint8List bytes) =
          await packSyncFile(database, device: "k3y", number: 1, writer: writer);
      for (int length in [0, 5, bytes.length ~/ 2, bytes.length - 1]) {
        expect(await unpackSyncFile(name, Uint8List.sublistView(bytes, 0, length)), isNull);
      }
      expect(await unpackSyncFile(name, Uint8List.fromList(bytes)..[bytes.length ~/ 2] ^= 1), isNull);
      // A right hash over something else.
      Uint8List other = Uint8List.fromList(utf8.encode("not a gzip file at all"));
      expect(await unpackSyncFile(SyncFileName("k3y", 1, SyncFileName.hashOf(other)), other), isNull);
    });

    test("is told apart by its name", () {
      String hash = "0123456789abcdef";
      expect(SyncFileName.tryParse("abc.7.$hash.sqlite.gz")?.number, 7);
      for (String name in [
        "abc.7.$hash.sqlite",
        "abc.$hash.sqlite.gz",
        ".syncthing.abc.7.$hash.sqlite.gz.tmp",
        "abc.7.$hash.sqlite.sync-conflict-20261226-101500-ABCDEFG.gz",
        "syncdb.sqlite",
        "cashcaval-2026-12-26-093000-Pixel_10a-v1012.sqlite",
      ]) {
        expect(SyncFileName.tryParse(name), isNull, reason: name);
      }
    });
  });

  group("in Google Drive", () {
    late List<http.Request> requests;
    // The appDataFolder: each file as the API describes it, and the content by id.
    late List<Map<String, Object>> files;
    late Map<String, List<int>> contents;
    late DriveSyncStorage storage;
    // How far the server's clock is ahead.
    Duration clockAhead = Duration.zero;

    // The time in an answer is the one at which the server gives it, however long the test takes to get there.
    http.Response json(Object body) => http.Response(jsonEncode(body), 200, headers: {
          "content-type": "application/json",
          "date": HttpDate.format(DateTime.now().add(clockAhead)),
        });

    setUp(() {
      requests = [];
      files = [];
      contents = {};
      clockAhead = Duration.zero;
      storage = DriveSyncStorage(MockClient((request) async {
        requests.add(request);
        String path = request.url.path;
        if (request.method == "GET" && path.endsWith("/files")) return json({"files": files});
        String id = path.split("/").last;
        if (request.method == "GET") {
          if (!contents.containsKey(id)) return http.Response('{"error": {"code": 404, "message": "gone"}}', 404,
              headers: {"content-type": "application/json"});
          return http.Response.bytes(contents[id]!, 200, headers: {"content-type": "application/gzip"});
        }
        if (request.method == "DELETE") {
          bool there = files.any((file) => file["id"] == id);
          files.removeWhere((file) => file["id"] == id);
          return there
              ? http.Response("", 204)
              : http.Response('{"error": {"code": 404, "message": "gone"}}', 404,
                  headers: {"content-type": "application/json"});
        }
        return json({"id": "new${requests.length}"});
      }));
    });

    void add(String id, String name, String parent, {int size = 10, bool folder = false, int minute = 0}) => files.add({
          "id": id,
          "name": name,
          "parents": [parent],
          "size": "$size",
          "createdTime": DateTime.utc(2026, 12, 26, 9, minute).toIso8601String(),
          "modifiedTime": DateTime.utc(2026, 12, 26, 9, minute).toIso8601String(),
          "mimeType": folder ? "application/vnd.google-apps.folder" : "application/gzip",
        });

    test("one request lists the devices' files and the shared database", () async {
      add("root1", "devices", "app", folder: true, minute: 2);
      add("root2", "devices", "app", folder: true, minute: 1);
      add("root3", "sync", "app", folder: true);
      add("f1", "one", "root1", size: 11);
      add("f2", "two", "root2", size: 22);
      add("f3", "syncdb.sqlite", "root3", size: 33);
      add("f4", "an-old-backup.sqlite", "app");
      SyncListing listing = await storage.list();
      expect(requests, hasLength(1));
      expect({for (StoredFile file in listing.files) file.name: file.size}, {"one": 11, "two": 22});
      expect(listing.sharedFolder.map((file) => (file.id, file.name, file.size)), [("f3", "syncdb.sqlite", 33)]);
      expect(listing.clockError, 0);

      // Two devices that created the folder at once both write into the older one.
      await storage.write("three", Uint8List(3));
      expect(requests.last.body, contains("root2"));
      expect(requests, hasLength(2));
    });

    test("the first file creates the folder", () async {
      expect((await storage.list()).files, isEmpty);
      await storage.write("one", Uint8List(3));
      expect(requests.map((request) => request.method), ["GET", "POST", "POST"]);
      expect(requests[1].body, contains('"devices"'));
    });

    test("the listing measures the device's clock", () async {
      clockAhead = const Duration(hours: 2);
      expect((await storage.list()).clockError, closeTo(const Duration(hours: 2).inMilliseconds, 60000));
    });

    test("a file that is gone is told apart from a failure", () async {
      add("root", "devices", "app", folder: true);
      add("f1", "one", "root");
      add("f2", "two", "root");
      contents["f2"] = [1, 2, 3];
      await storage.list();
      expect(await storage.read("two"), [1, 2, 3]);
      await expectLater(storage.read("one"), throwsA(isA<MissingSyncFile>()));
      await expectLater(storage.read("never listed"), throwsA(isA<MissingSyncFile>()));
      files.clear();
      await storage.delete("one");
    });
  });
}
