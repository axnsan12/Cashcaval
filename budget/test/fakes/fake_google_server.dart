import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_drive_files.dart';

// Google Drive behind HTTP: lists the files of `files` and gives out their content, and refuses every access token but
// the one that `token` returns.
class FakeGoogleServer {
  FakeGoogleServer(this.files, {required this.token});

  final FakeDriveFiles files;
  final String Function() token;
  int refused = 0;
  int answered = 0;
  // What happens before a request, by the number of those answered so far. Each runs once.
  final Map<int, void Function()> before = {};

  late final http.Client client = MockClient((request) async {
    before.remove(answered)?.call();
    if (request.headers["Authorization"] != "Bearer ${token()}") {
      refused++;
      return _json({"error": {"code": 401, "message": "Request had invalid authentication credentials."}}, status: 401);
    }
    answered++;
    List<String> path = request.url.pathSegments;
    Map<String, String> query = request.url.queryParameters;
    if (request.method != "GET") return http.Response("", 405);
    try {
      if (path.last == "files") {
        List<drive.File> found = await files.list(query["q"]!, spaces: query["spaces"] ?? "drive");
        return _json({"files": [for (drive.File file in found) file.toJson()]});
      }
      if (query["alt"] != "media") return _json((await files.details(path.last)).toJson());
      return http.Response.bytes(await files.download(path.last), 200, headers: _headers("application/octet-stream"));
    } on drive.DetailedApiRequestError catch (e) {
      return _json({"error": {"code": e.status, "message": e.message}}, status: e.status!);
    }
  });

  Map<String, String> _headers(String type) =>
      {"content-type": type, "date": HttpDate.format(DateTime.now())};

  http.Response _json(Object body, {int status = 200}) =>
      http.Response(json.encode(body), status, headers: _headers("application/json; charset=utf-8"));
}
