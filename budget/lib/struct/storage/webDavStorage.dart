import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException, TlsException;
import 'dart:math' show max;
import 'dart:typed_data';

import 'package:budget/struct/databaseGlobal.dart' show uuid;
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/sync/serverClock.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

// A folder on a WebDAV server, such as Nextcloud (docs/features/storage.md §6). It needs PROPFIND, GET, PUT, MKCOL and
// DELETE, and signs in with Basic authentication.
class WebDavStorage implements FileStorage {
  WebDavStorage({
    required this.address,
    required this.user,
    required this.password,
    required this.folder,
    this.serverMark,
    this.byUser = false,
    http.Client? client,
  }) : _client = client ?? http.Client();

  // The address of the user's files on the server.
  final Uri address;
  final String user;
  final String password;
  // The folder of Cashcaval below the address, such as "Cashcaval" or "Apps/Cashcaval".
  final String folder;
  // How a server without HTTPS is known again (readServerMark). Null for any other server.
  final String? serverMark;
  // Whether the user has just asked for what the storage is opened for.
  final bool byUser;
  final http.Client _client;

  // How long the server may take to answer a small request, and to send the next part of a file.
  static const Duration _answerTimeout = Duration(seconds: 20);

  // How long an upload may take: at least 10 KB a second.
  static Duration _uploadTimeout(int bytes) => _answerTimeout + Duration(seconds: bytes ~/ 10000);

  static List<String> _segments(String path) => [
        for (String segment in path.split("/"))
          if (segment.trim() != "") segment.trim(),
      ];

  // A folder's address ends with a slash. Some servers redirect without it.
  static Uri _uri(Uri base, List<String> segments, {bool isFolder = false}) => base.replace(
        pathSegments: [
          for (String segment in base.pathSegments)
            if (segment != "") segment,
          ...segments,
          if (isFolder) "",
        ],
      );

  Uri _file(String path) => _uri(address, [..._segments(folder), ...partsOfPath(path)]);

  Future<http.StreamedResponse> _send(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    Uint8List? body,
    void Function(int bytes)? onSent,
    Duration timeout = _answerTimeout,
  }) async {
    if (serverMark != null && !await (_isKnownServer ??= _checkServerMark())) {
      throw const StorageException(StorageProblem.wrongAddress);
    }
    http.BaseRequest request;
    // A browser takes the whole file before it sends any of it, so there is no progress to tell.
    if (body != null && onSent != null && !kIsWeb) {
      http.StreamedRequest streamed = http.StreamedRequest(method, uri)..contentLength = body.length;
      unawaited(streamed.sink.addStream(countedChunks(body, onSent)).whenComplete(streamed.sink.close));
      request = streamed;
    } else {
      request = http.Request(method, uri)..bodyBytes = body ?? Uint8List(0);
    }
    // Only a download may go on at another address. The other methods would turn into a GET there.
    request.followRedirects = method == "GET";
    request.headers.addAll({
      "Authorization": "Basic ${base64.encode(utf8.encode("$user:$password"))}",
      ...headers,
    });
    try {
      return await _client.send(request).timeout(timeout);
    } catch (e) {
      throw _connectionProblem(e);
    }
  }

  Future<Uint8List> _bodyOf(http.StreamedResponse response, {void Function(int bytes)? onProgress}) async {
    BytesBuilder bytes = BytesBuilder(copy: false);
    try {
      await for (List<int> chunk in response.stream.timeout(_answerTimeout)) {
        bytes.add(chunk);
        onProgress?.call(bytes.length);
      }
    } catch (e) {
      throw _connectionProblem(e);
    }
    return bytes.takeBytes();
  }

  // Reads the rest of an answer that has no content of interest, so that the connection can be used again. Returns its
  // status.
  Future<int> _statusOf(http.StreamedResponse response) async {
    await _bodyOf(response);
    return response.statusCode;
  }

  static final Uint8List _listingRequest = utf8.encode('<?xml version="1.0" encoding="utf-8"?>'
      '<d:propfind xmlns:d="DAV:"><d:prop>'
      '<d:resourcetype/><d:getcontentlength/><d:getlastmodified/>'
      '</d:prop></d:propfind>');

  Future<http.StreamedResponse> _propfind(Uri uri, {required int depth}) => _send(
        "PROPFIND",
        uri,
        headers: {"Depth": "$depth", "Content-Type": "application/xml; charset=utf-8"},
        body: _listingRequest,
      );

  // Returns the files of a folder and the error of this device's clock, or null when the server answers 404.
  Future<StorageListing?> _list(Uri uri, {required int depth}) async {
    DateTime sent = DateTime.now();
    http.StreamedResponse response = await _propfind(uri, depth: depth);
    int? clockError = clockErrorOfAnswer(response.headers, sent: sent, received: DateTime.now());
    Uint8List body = await _bodyOf(response);
    if (response.statusCode == 404) return null;
    if (response.statusCode != 207) throw _refusal(response.statusCode);
    return StorageListing(readMultiStatus(body), clockError: clockError);
  }

  @override
  Future<StorageListing> list(String folder) async {
    StorageListing? listing =
        await _list(_uri(address, [..._segments(this.folder), ...partsOfPath(folder)], isFolder: true), depth: 1);
    if (listing != null) return listing;
    // The folder is missing only when the user's files are there. In another network, another device can have the address
    // of a server at home. It would get all data into a folder that looks empty, and its clock would count.
    StorageListing? root = await _list(_uri(address, const [], isFolder: true), depth: 0);
    if (root == null) throw const StorageException(StorageProblem.wrongAddress, status: 404);
    return StorageListing(const [], clockError: root.clockError);
  }

  // Whether the server at the address is the one that the user connected. Without HTTPS nothing proves that, and a device
  // with the same address in another network would get the password. So the first request goes without it, and the server
  // has to answer it as it did then.
  Future<bool>? _isKnownServer;

  // Many devices give the same answer when it names no realm, so it counts only while the user waits for the result. An
  // open WebDAV server counts always, because hardly any other device answers 207.
  Future<bool> _checkServerMark() async {
    String mark = await _askWithoutPassword();
    if (mark != serverMark) return false;
    if (byUser || mark.contains(" ") || mark == "207") return true;
    throw const StorageException(StorageProblem.needsUser);
  }

  // Returns the status of the answer, and the realm in which the server asks for the password: "401 Nextcloud".
  Future<String> _askWithoutPassword() async {
    http.Request request = http.Request("PROPFIND", _uri(address, const [], isFolder: true))
      ..followRedirects = false
      ..headers.addAll({"Depth": "0", "Content-Type": "application/xml; charset=utf-8"})
      ..bodyBytes = _listingRequest;
    http.StreamedResponse response;
    try {
      response = await _client.send(request).timeout(_answerTimeout);
    } catch (e) {
      throw _connectionProblem(e);
    }
    int status = await _statusOf(response);
    // A server that is busy or out of order says nothing about which one it is.
    if (status == 429 || status >= 500) throw _refusal(status);
    RegExpMatch? realm = _realm.firstMatch(response.headers["www-authenticate"] ?? "");
    return "$status ${realm?.group(1) ?? realm?.group(2) ?? ""}".trim();
  }

  // The name is in quotes, but some servers leave them out.
  static final RegExp _realm = RegExp(r'\brealm\s*=\s*(?:"([^"]*)"|([^\s",]+))', caseSensitive: false);

  // Returns how the server answers a request without the password, by which it is known again. Null for a server with
  // HTTPS, which proves its name, and in a browser, which hides the answer.
  Future<String?> readServerMark() async =>
      kIsWeb || !address.isScheme("http") ? null : await _askWithoutPassword();

  @override
  Future<Uint8List> read(String path, {void Function(int bytes)? onProgress}) async {
    http.StreamedResponse response = await _send("GET", _file(path));
    Uint8List body = await _bodyOf(response, onProgress: response.statusCode == 200 ? onProgress : null);
    if (response.statusCode != 200) throw _refusal(response.statusCode);
    return body;
  }

  Future<int> _put(
    String path,
    Uint8List bytes,
    String mimeType, {
    required bool onlyNew,
    void Function(int bytes)? onProgress,
  }) async =>
      _statusOf(await _send(
        "PUT",
        _file(path),
        // A browser asks the server for permission to send the header, and not every server gives it.
        headers: {"Content-Type": mimeType, if (onlyNew && !kIsWeb) "If-None-Match": "*"},
        body: bytes,
        onSent: onProgress,
        timeout: _uploadTimeout(bytes.length),
      ));

  static bool _isDone(int status) => status >= 200 && status < 300;

  @override
  Future<String?> write(
    String path,
    Uint8List bytes, {
    String? mimeType,
    bool onlyNew = false,
    void Function(int bytes)? onProgress,
  }) async {
    Future<int> put() => _put(
          path,
          bytes,
          mimeType ?? "application/octet-stream",
          onlyNew: onlyNew,
          onProgress: onProgress,
        );
    int status = await put();
    // The server answers that way when the folder of the file is missing.
    if (status == 404 || status == 409) {
      List<String> parts = partsOfPath(path);
      await _createFolders(parts.sublist(0, parts.length - 1));
      status = await put();
    }
    if (!_isDone(status)) throw _refusal(status, writing: true);
    return null;
  }

  // Creates the folders of the path one after another. Whether a folder can't be created or exists already differs
  // little from server to server, so the write that follows tells.
  Future<void> _createFolders(List<String> path) async {
    List<String> created = [];
    for (String segment in [..._segments(folder), ...path]) {
      created.add(segment);
      int status = await _statusOf(await _send("MKCOL", _uri(address, created, isFolder: true)));
      if (status == 401 || status == 507) throw _refusal(status, writing: true);
    }
  }

  @override
  Future<void> delete(String path) async {
    int status = await _statusOf(await _send("DELETE", _file(path)));
    if (!_isDone(status) && status != 404 && status != 410) throw _refusal(status, writing: true);
  }

  // Looks for WebDAV at the address. Returns the storage at the address to use from now on, which differs when the server
  // sent the request on, such as from HTTP to HTTPS. Both share the connection.
  Future<WebDavStorage> find() async {
    Uri base = address;
    for (int redirects = 0;; redirects++) {
      http.StreamedResponse response = await _propfind(_uri(base, const [], isFolder: true), depth: 0);
      int status = await _statusOf(response);
      Uri? next = redirects < 3 ? _redirectOf(base, response) : null;
      if (next != null) {
        base = next;
        continue;
      }
      if (status == 207) break;
      // Any other answer than these comes from a server without WebDAV at the address, or from its sign-in page.
      if (status == 401 || status == 403 || status == 429 || status >= 500) throw _refusal(status);
      throw StorageException(StorageProblem.wrongAddress, status: status);
    }
    return WebDavStorage(address: base, user: user, password: password, folder: folder, client: _client);
  }

  // Checks the address, the user and the folder: looks for WebDAV at the address, then writes a small file into the
  // folder, reads it and deletes it. Returns the address to use from now on.
  Future<Uri> check() async {
    WebDavStorage storage = await find();
    String name = "connection-test-${uuid.v4().substring(0, 8)}.txt";
    Uint8List content = utf8.encode("Cashcaval writes this file to check the connection, and deletes it.");
    await storage._createFolders(const []);
    await storage.write(name, content, mimeType: "text/plain");
    Uint8List read = await storage.read(name);
    await storage.delete(name);
    if (!listEquals(read, content)) throw const StorageException(StorageProblem.failed);
    return storage.address;
  }

  // Returns the names of the folders directly in a path below the address, for the user to pick one. Null when the path
  // is missing.
  Future<List<String>?> foldersIn(String path) async {
    http.StreamedResponse response = await _propfind(_uri(address, _segments(path), isFolder: true), depth: 1);
    Uint8List body = await _bodyOf(response);
    if (response.statusCode == 404) return null;
    if (response.statusCode != 207) throw _refusal(response.statusCode);
    return readFolders(body);
  }

  // Returns the address that a server sends the request on to, or null. The password goes only to the same host, and
  // never from HTTPS to HTTP.
  static Uri? _redirectOf(Uri base, http.StreamedResponse response) {
    if (!const [301, 302, 307, 308].contains(response.statusCode)) return null;
    String? location = response.headers["location"];
    if (location == null) return null;
    Uri? next = Uri.tryParse(location);
    if (next == null) return null;
    next = _uri(base, const [], isFolder: true).resolveUri(next);
    if (next.host != base.host || next.hasQuery || (base.isScheme("https") && !next.isScheme("https"))) return null;
    next = _uri(next, const []);
    return next == _uri(base, const []) ? null : next;
  }

  @override
  void close() => _client.close();

  static StorageException _refusal(int status, {bool writing = false}) => StorageException(
        switch (status) {
          401 => StorageProblem.refused,
          403 => writing ? StorageProblem.readOnly : StorageProblem.denied,
          405 || 423 when writing => StorageProblem.readOnly,
          404 || 410 when !writing => StorageProblem.missing,
          412 when writing => StorageProblem.taken,
          502 || 503 || 504 => StorageProblem.unreachable,
          507 => StorageProblem.full,
          _ => StorageProblem.failed,
        },
        status: status,
      );

  static StorageException _connectionProblem(Object error) {
    print("Error reaching the WebDAV server: " + errorForLog(error));
    if (error is StorageException) return error;
    if (kIsWeb && error is! TimeoutException) return const StorageException(StorageProblem.blockedByBrowser);
    if (error is TlsException) {
      return StorageException(error.toString().contains("CERTIFICATE")
          ? StorageProblem.certificate
          : StorageProblem.noHttps);
    }
    if (error is SocketException && error.toString().contains("host lookup")) {
      return const StorageException(StorageProblem.serverUnknown);
    }
    return const StorageException(StorageProblem.unreachable);
  }
}

// Returns the entries in the answer to a PROPFIND request.
Iterable<XmlElement> _entriesIn(Uint8List body) {
  try {
    return XmlDocument.parse(utf8.decode(body, allowMalformed: true))
        .findAllElements("response", namespaceUri: "DAV:");
  } on XmlException {
    throw const StorageException(StorageProblem.failed);
  }
}

String? _textOf(XmlElement entry, String name) =>
    entry.findAllElements(name, namespaceUri: "DAV:").firstOrNull?.innerText.trim();

bool _isFolder(XmlElement entry) => entry.findAllElements("collection", namespaceUri: "DAV:").isNotEmpty;

// Returns the files in the answer to a PROPFIND request, without the folders.
List<StorageEntry> readMultiStatus(Uint8List body) {
  List<StorageEntry> files = [];
  for (XmlElement entry in _entriesIn(body)) {
    if (_isFolder(entry)) continue;
    String? name = _partsOfHref(entry)?.lastOrNull;
    if (name == null) continue;
    files.add(StorageEntry(
      name: name,
      size: int.tryParse(_textOf(entry, "getcontentlength") ?? "") ?? 0,
      modified: parseHttpDate(_textOf(entry, "getlastmodified")),
    ));
  }
  return files;
}

// Returns the names of the folders in the answer to a PROPFIND request of depth 1, in alphabetical order. Leaves out the
// hidden ones.
List<String> readFolders(Uint8List body) {
  List<(List<String>, bool)> entries = [
    for (XmlElement entry in _entriesIn(body))
      if (_partsOfHref(entry) case List<String> parts) (parts, _isFolder(entry)),
  ];
  // The folder itself is an entry, too. Its address has one part less than those of its content. It isn't compared with
  // the address of the request, because a proxy in front of the server can change the start of it.
  int depth = entries.fold(0, (depth, entry) => max(depth, entry.$1.length));
  if (entries.length < 2 || depth == 0) return [];
  return [
    for (var (List<String> parts, bool isFolder) in entries)
      if (isFolder && parts.length == depth && !parts.last.startsWith(".") && _fitsInPath(parts.last)) parts.last,
  ]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}

// Whether a path can lead to a folder with the name. Slashes separate the parts of a path, and the spaces around a part
// get lost.
bool _fitsInPath(String name) => !name.contains("/") && name.trim() == name;

// Returns the parts of an entry's address or path. Null when it can't be read, such as one that isn't UTF-8.
List<String>? _partsOfHref(XmlElement entry) {
  try {
    return Uri.parse(_textOf(entry, "href") ?? "").pathSegments.where((segment) => segment != "").toList();
  } catch (e) {
    return null;
  }
}
