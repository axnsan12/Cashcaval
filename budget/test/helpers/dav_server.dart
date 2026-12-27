import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// A WebDAV server on this machine, with the files of one user below /dav/files/mira. It answers as Nextcloud does: a
// missing folder of a new file is a conflict, an existing folder can't be created again, and only the user with the
// password gets in. The addresses in its listings are encoded paths.
class DavServer {
  DavServer._(this._server) : _port = _server.port {
    _server.listen(_handle);
  }

  static Future<DavServer> start() async => DavServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;
  final int _port;
  static const String user = "mira";
  // With a character outside ASCII, which the client has to send as UTF-8.
  static const String password = "invented-pässword";
  static const List<String> root = ["dav", "files", user];

  // The files by their path below the user's address, such as "Cashcaval/Sync/x.gz".
  final Map<String, Uint8List> files = {};
  final Set<String> folders = {""};
  // The method and the path of each request.
  final List<String> requests = [];

  // What to answer before anything else, for a request that should fail. Null lets the request through.
  int? Function(String method, String path)? refuse;
  // The status and the `WWW-Authenticate` header of the answer to a request without the right password.
  int refusal = 401;
  String? challenge = 'Basic realm="files", charset="UTF-8"';
  // Lets everybody in, without a password.
  bool isOpen = false;
  // The `Authorization` header of each request.
  final List<String?> passwords = [];
  // How far the server's clock is ahead.
  Duration clockAhead = Duration.zero;
  // Sends requests for a folder without a slash at the end, or with another path, on to this address.
  String? Function(Uri uri)? redirect;
  // Lists the files with whole addresses instead of paths, in a namespace without a prefix.
  bool listsWholeAddresses = false;

  late final Uri address = Uri(scheme: "http", host: "127.0.0.1", port: _port, pathSegments: root);

  Future<void> stop() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    HttpResponse response = request.response;
    response.headers.set("Date", HttpDate.format(DateTime.now().add(clockAhead)));
    BytesBuilder body = BytesBuilder(copy: false);
    await for (Uint8List chunk in request) {
      body.add(chunk);
    }
    List<String> segments = request.uri.pathSegments.where((segment) => segment != "").toList();
    String path = segments.skip(root.length).join("/");
    requests.add("${request.method} $path");
    passwords.add(request.headers.value("authorization"));
    String? next = redirect?.call(request.uri);
    if (next != null) {
      response.statusCode = 301;
      response.headers.set("Location", next);
    } else if (!isOpen &&
        request.headers.value("authorization") != "Basic ${base64.encode(utf8.encode("$user:$password"))}") {
      response.statusCode = refusal;
      if (challenge != null) response.headers.set("WWW-Authenticate", challenge!);
    } else if (segments.take(root.length).join("/") != root.join("/")) {
      response.statusCode = 405;
      response.write("<html>Not here</html>");
    } else {
      int? refused = refuse?.call(request.method, path);
      var (int status, List<int> content) =
          refused != null ? (refused, const <int>[]) : _answer(request, path, body.takeBytes());
      response.statusCode = status;
      if (request.method == "PROPFIND") {
        response.headers.contentType = ContentType("application", "xml", charset: "utf-8");
      }
      response.add(content);
    }
    await response.close();
  }

  static String _parentOf(String path) => path.contains("/") ? path.substring(0, path.lastIndexOf("/")) : "";

  // Returns the status and the content.
  (int, List<int>) _answer(HttpRequest request, String path, Uint8List body) {
    (int, List<int>) empty(int status) => (status, const []);
    switch (request.method) {
      case "PROPFIND":
        if (!folders.contains(path)) return empty(404);
        if (!utf8.decode(body).contains("getcontentlength")) return empty(400);
        return (207, utf8.encode(_listing(path, withContent: request.headers.value("depth") == "1")));
      case "MKCOL":
        if (folders.contains(path) || files.containsKey(path)) return empty(405);
        if (!folders.contains(_parentOf(path))) return empty(409);
        folders.add(path);
        return empty(201);
      case "PUT":
        if (!folders.contains(_parentOf(path))) return empty(409);
        bool existed = files.containsKey(path);
        if (existed && request.headers.value("if-none-match") == "*") return empty(412);
        files[path] = body;
        return empty(existed ? 204 : 201);
      case "GET":
        Uint8List? content = files[path];
        return content == null ? empty(404) : (200, content);
      case "DELETE":
        return empty(files.remove(path) == null ? 404 : 204);
    }
    return empty(405);
  }

  String _listing(String folder, {required bool withContent}) {
    String prefix = listsWholeAddresses ? "" : "d:";
    String entry(String path, {int? size}) {
      Uri uri = address.replace(
        pathSegments: [...root, if (path != "") ...path.split("/"), if (size == null) ""],
      );
      String type = size == null ? "<${prefix}resourcetype><${prefix}collection/></${prefix}resourcetype>" : "<${prefix}resourcetype/>";
      return "<${prefix}response>"
          "<${prefix}href>${listsWholeAddresses ? uri : uri.path}</${prefix}href>"
          "<${prefix}propstat><${prefix}prop>$type"
          "${size == null ? "" : "<${prefix}getcontentlength>$size</${prefix}getcontentlength>"}"
          "<${prefix}getlastmodified>Sat, 26 Dec 2026 14:29:31 GMT</${prefix}getlastmodified>"
          "</${prefix}prop><${prefix}status>HTTP/1.1 200 OK</${prefix}status></${prefix}propstat>"
          "</${prefix}response>";
    }

    bool isIn(String path) => path != "" && _parentOf(path) == folder;
    return '<?xml version="1.0"?><${prefix}multistatus xmlns${prefix == "" ? "" : ":d"}="DAV:">'
        "${entry(folder)}"
        "${withContent ? [
            for (String child in folders)
              if (isIn(child)) entry(child),
            for (MapEntry<String, Uint8List> file in files.entries)
              if (isIn(file.key)) entry(file.key, size: file.value.length),
          ].join() : ""}"
        "</${prefix}multistatus>";
  }
}
