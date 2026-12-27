import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/webDavStorage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'helpers/dav_server.dart';

// The WebDAV client (docs/features/storage.md §6) against a server on this machine. Names and passwords are invented.

class _FailingClient extends http.BaseClient {
  _FailingClient(this.answer);
  final Future<http.StreamedResponse> Function(http.BaseRequest request) answer;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => answer(request);
}

Matcher throwsProblem(StorageProblem problem, [int? status]) => throwsA(
      isA<StorageException>()
          .having((e) => e.problem, "problem", problem)
          .having((e) => e.status, "status", status),
    );

void main() {
  late DavServer server;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    // The binding answers every request with an error. These go to the server of the test.
    HttpOverrides.global = null;
  });
  setUp(() async => server = await DavServer.start());
  tearDown(() => server.stop());

  WebDavStorage open({
    Uri? address,
    String password = DavServer.password,
    String folder = "Cashcaval",
    String? serverMark,
    bool byUser = false,
    http.Client? client,
  }) {
    WebDavStorage storage = WebDavStorage(
      address: address ?? server.address,
      user: DavServer.user,
      password: password,
      folder: folder,
      serverMark: serverMark,
      byUser: byUser,
      client: client,
    );
    addTearDown(storage.close);
    return storage;
  }

  Uint8List bytes(String text) => utf8.encode(text);

  test('writes, lists, reads and deletes a file, and creates the folders on the way', () async {
    WebDavStorage storage = open(folder: "Apps/Cashcaval");
    expect((await storage.list("Sync")).files, isEmpty);
    await storage.write("Sync/a.1.gz", bytes("one"));
    expect(server.folders, containsAll(["Apps", "Apps/Cashcaval", "Apps/Cashcaval/Sync"]));

    // The folders are there now, so the next file takes one request.
    server.requests.clear();
    await storage.write("Sync/b.1.gz", bytes("three"));
    expect(server.requests, ["PUT Apps/Cashcaval/Sync/b.1.gz"]);

    List<StorageEntry> files = (await storage.list("Sync")).files;
    expect({for (StorageEntry file in files) file.name: file.size}, {"a.1.gz": 3, "b.1.gz": 5});
    expect(files.first.modified, DateTime.utc(2026, 12, 26, 14, 29, 31));
    expect(utf8.decode(await storage.read("Sync/a.1.gz")), "one");

    await storage.delete("Sync/a.1.gz");
    await storage.delete("Sync/a.1.gz");
    expect((await storage.list("Sync")).files.single.name, "b.1.gz");
    await expectLater(storage.read("Sync/a.1.gz"), throwsProblem(StorageProblem.missing, 404));
  });

  test('a listing leaves out the folders, and reads encoded names and whole addresses', () async {
    WebDavStorage storage = open(folder: "Bani & acte");
    for (String name in ["cashcaval-Ana's phone + 100% #1.sqlite", "poză ș.sqlite"]) {
      await storage.write("Backups/$name", bytes(name));
    }
    await storage.write("Backups/Old/x.sqlite", bytes("x"));
    for (bool whole in [false, true]) {
      server.listsWholeAddresses = whole;
      List<StorageEntry> files = (await storage.list("Backups")).files;
      expect(files.map((file) => file.name), ["cashcaval-Ana's phone + 100% #1.sqlite", "poză ș.sqlite"]);
      for (StorageEntry file in files) {
        expect(utf8.decode(await storage.read("Backups/${file.name}")), file.name);
      }
    }
  });

  test('a listing tells how far the clock of this device is off', () async {
    WebDavStorage storage = open();
    expect((await storage.list("Sync")).clockError, 0);
    server.clockAhead = const Duration(hours: 1);
    expect((await storage.list("Sync")).clockError, closeTo(3600000, 60000));
  });

  test('an answer of the server becomes the problem that the user can solve', () async {
    await expectLater(open(password: "wrong").list("Sync"), throwsProblem(StorageProblem.refused, 401));
    await expectLater(open(password: "wrong").write("Sync/a", bytes("a")), throwsProblem(StorageProblem.refused, 401));

    WebDavStorage storage = open();
    await storage.write("Sync/a", bytes("a"));
    for (var (int status, StorageProblem reading, StorageProblem writing) in [
      (403, StorageProblem.denied, StorageProblem.readOnly),
      (423, StorageProblem.failed, StorageProblem.readOnly),
      (500, StorageProblem.failed, StorageProblem.failed),
      (503, StorageProblem.unreachable, StorageProblem.unreachable),
      (507, StorageProblem.full, StorageProblem.full),
    ]) {
      server.refuse = (method, path) => status;
      await expectLater(storage.list("Sync"), throwsProblem(reading, status));
      await expectLater(storage.read("Sync/a"), throwsProblem(reading, status));
      await expectLater(storage.write("Sync/b", bytes("b")), throwsProblem(writing, status));
      await expectLater(storage.delete("Sync/a"), throwsProblem(writing, status));
    }
  });

  group('another device with the address of the server', () {
    // As in another network, where a router has the address of the server at home.
    test('is no empty storage, and its clock counts for nothing', () async {
      server.refuse = (method, path) => 404;
      await expectLater(open().list("Sync"), throwsProblem(StorageProblem.wrongAddress, 404));
      expect(StorageProblem.wrongAddress.isConnection, isTrue, reason: "a sync that the app starts stays quiet");
    });

    test('gets no password when it asks for it in another name', () async {
      expect(await open().readServerMark(), "401 files");
      WebDavStorage storage = open(serverMark: "401 files");
      expect((await storage.list("Sync")).files, isEmpty);
      await storage.write("Sync/a", bytes("a"));
      expect(server.requests.where((request) => request == "PROPFIND "), hasLength(3),
          reason: "the name is asked for once, and the missing folder looks at the address");

      server.challenge = 'Basic realm="Router"';
      server.passwords.clear();
      WebDavStorage elsewhere = open(serverMark: "401 files");
      await expectLater(elsewhere.list("Sync"), throwsProblem(StorageProblem.wrongAddress));
      await expectLater(elsewhere.write("Sync/b", bytes("b")), throwsProblem(StorageProblem.wrongAddress));
      expect(server.passwords, everyElement(isNull));
      expect(server.files.keys, ["Cashcaval/Sync/a"]);
    });

    // Opens the storage with what the server answers now, as at the connection.
    Future<WebDavStorage Function({bool byUser})> connect() async {
      String? mark = await open().readServerMark();
      return ({bool byUser = false}) => open(serverMark: mark, byUser: byUser);
    }

    // Puts another device in the place of the server, and expects that it gets no password.
    Future<void> expectNoPassword(
      WebDavStorage storage, {
      required int answers,
      String? challenge,
      StorageProblem problem = StorageProblem.wrongAddress,
    }) async {
      server
        ..isOpen = false
        ..refusal = answers
        ..challenge = challenge
        ..passwords.clear();
      await expectLater(storage.list("Sync"), throwsProblem(problem));
      await expectLater(storage.write("Sync/b", bytes("b")), throwsProblem(problem));
      expect(server.passwords, [null], reason: "it answers $answers");
    }

    test('gets no password when it asks for none', () async {
      for (String challenge in [
        'Basic realm="files"',
        "Basic realm=files",
        'basic charset="UTF-8", REALM = "files"',
      ]) {
        server
          ..refusal = 401
          ..challenge = challenge;
        var open = await connect();
        expect((await open().list("Sync")).files, isEmpty);
        for (int status in [200, 302, 401, 403, 404]) {
          await expectNoPassword(open(byUser: true), answers: status);
          await expectNoPassword(open(byUser: true), answers: status, challenge: 'Basic realm=""');
        }
      }
    });

    test('gets no password from a sync that the app starts when the server names no realm', () async {
      for (String? challenge in [null, "Basic", 'Basic realm=""']) {
        server
          ..refusal = 401
          ..challenge = challenge;
        var open = await connect();
        expect((await open(byUser: true).list("Sync")).files, isEmpty);
        await expectNoPassword(open(), answers: 401, challenge: challenge, problem: StorageProblem.needsUser);
        for (int status in [200, 404]) {
          await expectNoPassword(open(byUser: true), answers: status);
        }
      }
    });

    test('gets no password in the place of a server that is open to everybody', () async {
      server.isOpen = true;
      var open = await connect();
      expect((await open().list("Sync")).files, isEmpty);
      for (int status in [200, 401, 404]) {
        await expectNoPassword(open(byUser: true), answers: status);
      }
    });

    test('is not suspected while the server is out of order', () async {
      var open = await connect();
      server.refusal = 503;
      await expectLater(open().list("Sync"), throwsProblem(StorageProblem.unreachable, 503));
      await expectLater(open().readServerMark(), throwsProblem(StorageProblem.unreachable, 503));
    });
  });

  test('a failed connection says why', () async {
    Uri address = server.address;
    await expectLater(
      open(address: address.replace(scheme: "https")).list("Sync"),
      throwsProblem(StorageProblem.noHttps),
    );
    await server.stop();
    await expectLater(open(address: address).list("Sync"), throwsProblem(StorageProblem.unreachable));

    http.Client failing(Object error) => _FailingClient((_) async => throw error);
    for (var (Object error, StorageProblem problem) in [
      (const SocketException("Failed host lookup: 'cloud.example.org'"), StorageProblem.serverUnknown),
      (const HandshakeException("CERTIFICATE_VERIFY_FAILED: self signed certificate"), StorageProblem.certificate),
      (http.ClientException("Connection closed while receiving data"), StorageProblem.unreachable),
    ]) {
      await expectLater(open(client: failing(error)).list("Sync"), throwsProblem(problem));
    }
  });

  // The clock of a widget test runs only when the test moves it.
  testWidgets('a server that never answers counts as unreachable after a while', (tester) async {
    Object? error;
    open(client: _FailingClient((_) => Completer<http.StreamedResponse>().future))
        .list("Sync")
        .then((_) {}, onError: (Object e) {
      error = e;
    });
    await tester.pump(const Duration(seconds: 19));
    expect(error, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect((error as StorageException).problem, StorageProblem.unreachable);
  });

  testWidgets('a download that stops halfway fails', (tester) async {
    StreamController<List<int>> body = StreamController()..add([1, 2, 3]);
    Object? error;
    open(client: _FailingClient((_) async => http.StreamedResponse(body.stream, 200)))
        .read("Sync/a")
        .then((_) {}, onError: (Object e) {
      error = e;
    });
    await tester.pump();
    await tester.pump(const Duration(seconds: 21));
    // Ending the download takes a real turn of the event loop.
    await tester.runAsync(pumpEventQueue);
    expect((error as StorageException).problem, StorageProblem.unreachable);
  });

  group('the folders to pick from', () {
    test('are the ones directly in a path, in alphabetical order, without files and hidden folders', () async {
      server.folders.addAll(["Photos", "apps", "Документы", "Apps & more", "apps/Budget", "apps/Budget/Old", ".trash"]);
      server.files["note.txt"] = bytes("x");
      server.files["apps/list.txt"] = bytes("x");
      WebDavStorage storage = open(folder: "");
      expect(await storage.foldersIn(""), ["apps", "Apps & more", "Photos", "Документы"]);
      expect(await storage.foldersIn("apps"), ["Budget"]);
      expect(await storage.foldersIn("apps/Budget"), ["Old"]);
      expect(await storage.foldersIn("apps/Budget/Old"), isEmpty);
      server.listsWholeAddresses = true;
      expect(await storage.foldersIn("apps/Budget"), ["Old"]);
    });

    test('are none of a path that is missing, and an error where the user may not look', () async {
      expect(await open(folder: "").foldersIn("Missing"), isNull);
      server.refuse = (method, path) => 403;
      await expectLater(open(folder: "").foldersIn(""), throwsProblem(StorageProblem.denied, 403));
      server.refuse = null;
      await expectLater(open(folder: "", password: "wrong").foldersIn(""), throwsProblem(StorageProblem.refused, 401));
    });

    test('are read at the address that the server sent the request on to', () async {
      server.folders.add("Photos");
      server.redirect = (uri) => uri.path.startsWith("/files") ? "/dav/files/mira/" : null;
      WebDavStorage storage = await open(address: server.address.replace(path: "/files"), folder: "").find();
      expect(storage.address, server.address);
      expect(await storage.foldersIn(""), ["Photos"]);
    });

    test('are found behind a proxy that changes the start of the paths', () {
      String entry(String href, {bool isFolder = true}) => "<d:response><d:href>$href</d:href><d:propstat><d:prop>"
          "<d:resourcetype>${isFolder ? "<d:collection/>" : ""}</d:resourcetype></d:prop></d:propstat></d:response>";
      List<String> foldersOf(List<String> entries) =>
          readFolders(utf8.encode('<d:multistatus xmlns:d="DAV:">${entries.join()}</d:multistatus>'));
      expect(foldersOf([entry("/inside/dav/"), entry("/inside/dav/One/"), entry("/inside/dav/Two%20%26%20Three")]),
          ["One", "Two & Three"]);
      expect(foldersOf([entry("/"), entry("/One/"), entry("/a.txt", isFolder: false)]), ["One"]);
      expect(foldersOf([entry("/dav/One/"), entry("/dav/One/a.txt", isFolder: false)]), isEmpty);
      expect(foldersOf([entry("/dav/One/")]), isEmpty);
      expect(foldersOf([]), isEmpty);
      // Names that a path can't hold.
      expect(foldersOf([entry("/dav/"), entry("/dav/A%2FB/"), entry("/dav/%20C/"), entry("/dav/D/")]), ["D"]);
      // Names that aren't UTF-8 can't be read.
      expect(foldersOf([entry("/dav/One/"), entry("/dav/One/%E9t%E9/")]), isEmpty);
      expect(foldersOf([entry("/"), entry("/%E9t%E9/"), entry("/One/")]), ["One"]);
      expect(foldersOf([entry("::"), entry("::")]), isEmpty);
    });
  });

  group('the check of a new connection', () {
    test('writes a small file into the folder and deletes it', () async {
      expect(await open().check(), server.address);
      expect(server.folders, contains("Cashcaval"));
      expect(server.files, isEmpty);
      expect(
        server.requests.map((request) => request.split(" ").first),
        ["PROPFIND", "MKCOL", "PUT", "GET", "DELETE"],
      );
    });

    test('leaves the files of other devices alone', () async {
      server.folders.addAll(["Cashcaval", "Cashcaval/Sync"]);
      server.files["Cashcaval/Sync/x.gz"] = bytes("x");
      await open().check();
      expect(server.files.keys, ["Cashcaval/Sync/x.gz"]);
    });

    test('refuses an address without WebDAV, a wrong password and a folder that can only be read', () async {
      await expectLater(
        open(address: server.address.replace(path: "/")).check(),
        throwsProblem(StorageProblem.wrongAddress, 405),
      );
      await expectLater(
        open(address: server.address.replace(path: "/dav/files/mira/Missing")).check(),
        throwsProblem(StorageProblem.wrongAddress, 404),
      );
      await expectLater(open(password: "wrong").check(), throwsProblem(StorageProblem.refused, 401));
      server.refuse = (method, path) => method == "PROPFIND" ? null : 403;
      await expectLater(open().check(), throwsProblem(StorageProblem.readOnly, 403));
      server.refuse = (method, path) => method == "PUT" ? 507 : null;
      await expectLater(open().check(), throwsProblem(StorageProblem.full, 507));
    });

    test('follows the server to another address on the same host, and keeps that address', () async {
      Uri short = server.address.replace(path: "/files");
      server.redirect = (uri) => uri.path.startsWith("/files") ? "/dav/files/mira/" : null;
      expect(await open(address: short).check(), server.address);
    });

    test('never sends the password to another host', () async {
      server.redirect = (uri) => "http://elsewhere.example.org${uri.path}";
      await expectLater(open().check(), throwsProblem(StorageProblem.wrongAddress, 301));
      expect(server.requests, hasLength(1));
    });

    test('ends when the server sends the request around in circles', () async {
      int count = 0;
      server.redirect = (uri) => "/dav/files/mira/${count++}/";
      await expectLater(open().check(), throwsProblem(StorageProblem.wrongAddress, 301));
      expect(server.requests, hasLength(4));
    });
  });
}
