import 'dart:convert';

import 'package:shelf/shelf.dart';

// Every answer of the API: JSON that no cache may keep, because it can carry an access token.
const Map<String, String> noStore = {"cache-control": "no-store"};
const Map<String, String> _jsonHeaders = {
  ...noStore,
  "content-type": "application/json; charset=utf-8",
};

// The largest request body the API reads, in bytes.
const int maxBodyBytes = 16 * 1024;

Response jsonOk(Map<String, Object?> body, {List<String> cookies = const []}) =>
    Response.ok(json.encode(body), headers: {
      ..._jsonHeaders,
      if (cookies.isNotEmpty) "set-cookie": cookies,
    });

Response jsonError(int status, String error, {List<String> cookies = const []}) =>
    Response(status, body: json.encode({"error": error}), headers: {
      ..._jsonHeaders,
      if (cookies.isNotEmpty) "set-cookie": cookies,
    });

// Returns the request's body as a JSON object, or null when it isn't one or is larger than
// maxBodyBytes.
Future<Map<String, Object?>?> readJsonBody(Request request) async {
  int? declared = request.contentLength;
  if (declared != null && declared > maxBodyBytes) return null;
  List<int> bytes = [];
  await for (List<int> chunk in request.read()) {
    bytes.addAll(chunk);
    if (bytes.length > maxBodyBytes) return null;
  }
  try {
    return decodeJsonObject(utf8.decode(bytes));
  } on FormatException {
    return null;
  }
}

// Returns text as a JSON object, or null when it isn't one.
Map<String, Object?>? decodeJsonObject(String text) {
  try {
    Object? value = json.decode(text);
    return value is Map<String, Object?> ? value : null;
  } on FormatException {
    return null;
  }
}
