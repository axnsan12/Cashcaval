import 'dart:convert';

import 'package:cryptography/cryptography.dart';

// A browser's Google session: the refresh token and the account it belongs to. The server keeps
// no copy. The browser holds it in a cookie, encrypted, which the page's scripts cannot read.
class GoogleSession {
  GoogleSession({required this.refreshToken, required this.subject, required this.created});

  final String refreshToken;
  // Google's id for the account (`sub`). A sign-in with another account never reuses the session.
  final String subject;
  final DateTime created;

  Map<String, Object> toJson() => {
        "rt": refreshToken,
        "sub": subject,
        "iat": created.millisecondsSinceEpoch ~/ 1000,
      };

  static GoogleSession? fromJson(Object? json) {
    if (json is! Map) return null;
    Object? refreshToken = json["rt"];
    Object? subject = json["sub"];
    Object? created = json["iat"];
    if (refreshToken is! String || subject is! String || created is! int) return null;
    return GoogleSession(
      refreshToken: refreshToken,
      subject: subject,
      created: DateTime.fromMillisecondsSinceEpoch(created * 1000, isUtc: true),
    );
  }
}

// Encrypts sessions into cookie values with AES-256-GCM, and opens them again. A value is
// "v1." followed by the base64url of the nonce, the ciphertext and the authentication tag. A value
// that was changed, or sealed with another key, does not open.
class SessionSealer {
  SessionSealer(List<int> key) : _key = SecretKey(List<int>.unmodifiable(key)) {
    if (key.length != 32) throw ArgumentError("The cookie key must be 32 bytes");
  }

  static const String _prefix = "v1.";
  // Binds a sealed value to this use, so a value sealed for another purpose with the same key
  // does not open here.
  static final List<int> _aad = utf8.encode("cashcaval google session v1");

  final SecretKey _key;
  final AesGcm _algorithm = AesGcm.with256bits();

  Future<String> seal(GoogleSession session) async {
    SecretBox box = await _algorithm.encrypt(
      utf8.encode(json.encode(session.toJson())),
      secretKey: _key,
      aad: _aad,
    );
    return _prefix + base64Url.encode(box.concatenation()).replaceAll("=", "");
  }

  // Returns the session, or null when the value is not one this key sealed.
  Future<GoogleSession?> open(String? value) async {
    if (value == null || !value.startsWith(_prefix)) return null;
    try {
      String encoded = value.substring(_prefix.length);
      List<int> bytes = base64Url.decode(base64Url.normalize(encoded));
      SecretBox box = SecretBox.fromConcatenation(
        bytes,
        nonceLength: _algorithm.nonceLength,
        macLength: _algorithm.macAlgorithm.macLength,
      );
      List<int> clear = await _algorithm.decrypt(box, secretKey: _key, aad: _aad);
      return GoogleSession.fromJson(json.decode(utf8.decode(clear)));
    } catch (e) {
      return null;
    }
  }
}
