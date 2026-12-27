import 'package:budget/widgets/accountAndBackup.dart' show dropGoogleToken, googleAuthHeaders;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

// Sends requests to Google with the access token of the signed-in account. A token holds for an hour, and a copy, a long
// upload or a question to the user can take longer, so the client asks for the token again on its way.
class GoogleAuthClient extends http.BaseClient {
  GoogleAuthClient._(this._headers, this._client, this._reuseFor);

  // Throws GoogleGrantMissing when only a sign-in helps. Tests pass a client of their own.
  static Future<GoogleAuthClient> open({
    http.Client? client,
    Duration reuseTokenFor = const Duration(minutes: 1),
  }) async =>
      GoogleAuthClient._(await googleAuthHeaders(), client ?? http.Client(), reuseTokenFor);

  // The longest body that is kept to send it a second time. Longer ones are files, whose progress follows the sending.
  static const int _longestKeptBody = 64 * 1024;

  final http.Client _client;
  // Google Play services keep a token until it runs out, so asking again is cheap, and needless for every request.
  final Duration _reuseFor;
  Map<String, String> _headers;
  DateTime _takenAt = DateTime.now();

  Future<void> _renewHeaders() async {
    Duration age = DateTime.now().difference(_takenAt);
    if (!age.isNegative && age < _reuseFor) return;
    try {
      _headers = await googleAuthHeaders();
      _takenAt = DateTime.now();
    } catch (e) {
      // The answer to the request tells whether the old token still holds.
      print("Asking for a new Google token failed: " + e.toString());
    }
  }

  // Replaces a token that Google has refused. Returns whether there is another one.
  Future<bool> _replaceToken(Map<String, String> refused) async {
    try {
      await dropGoogleToken(refused["Authorization"]?.replaceFirst("Bearer ", ""));
      _headers = await googleAuthHeaders();
      _takenAt = DateTime.now();
      return _headers["Authorization"] != refused["Authorization"];
    } catch (e) {
      print("Replacing the refused Google token failed: " + e.toString());
      return false;
    }
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    await _renewHeaders();
    int? length = request.contentLength ?? int.tryParse(request.headers["content-length"] ?? "");
    // On the web, a new token can need the user.
    if (kIsWeb || length == null || length > _longestKeptBody) {
      return _client.send(request..headers.addAll(_headers));
    }
    List<int> body = await request.finalize().toBytes();
    http.Request withToken() => http.Request(request.method, request.url)
      ..followRedirects = request.followRedirects
      ..maxRedirects = request.maxRedirects
      ..persistentConnection = request.persistentConnection
      ..bodyBytes = body
      ..headers.addAll({...request.headers, ..._headers});
    Map<String, String> used = _headers;
    http.StreamedResponse response = await _client.send(withToken());
    if (response.statusCode != 401 || !await _replaceToken(used)) return response;
    await response.stream.drain<void>();
    return _client.send(withToken());
  }

  // Ends the requests that are still running.
  @override
  void close() => _client.close();
}
