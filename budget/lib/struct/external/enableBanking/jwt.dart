import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

// The JWTs that authorise every Enable Banking request: RS256, the application ID as `kid`, and
// claims for enablebanking.com. The private key never reaches Dart: an EbSigner signs the header
// and claims, on Android through the Keystore channel.

// Signs data with the application's RSA key (SHA256withRSA, PKCS#1 v1.5).
abstract class EbSigner {
  Future<Uint8List> sign(Uint8List data);
}

// Enable Banking accepts tokens valid for at most 24 hours.
const Duration ebMaximumJwtLifetime = Duration(hours: 24);

String _base64Url(List<int> bytes) => base64Url.encode(bytes).replaceAll("=", "");

String _segment(Map<String, Object?> json) => _base64Url(utf8.encode(jsonEncode(json)));

int _seconds(DateTime time) => time.millisecondsSinceEpoch ~/ 1000;

// Returns a signed JWT for `appId`, issued at `now` and valid for `lifetime`: the base64url header,
// claims and signature joined by dots, without padding.
Future<String> enableBankingJwt({
  required String appId,
  required EbSigner signer,
  required DateTime now,
  Duration lifetime = const Duration(hours: 1),
}) async {
  if (lifetime <= Duration.zero || lifetime > ebMaximumJwtLifetime) {
    throw ArgumentError.value(lifetime, "lifetime", "must be positive and at most 24 hours");
  }
  int issuedAt = _seconds(now);
  String signingInput = _segment({"typ": "JWT", "alg": "RS256", "kid": appId}) +
      "." +
      _segment({
        "iss": "enablebanking.com",
        "aud": "api.enablebanking.com",
        "iat": issuedAt,
        "exp": issuedAt + lifetime.inSeconds,
      });
  Uint8List signature = await signer.sign(Uint8List.fromList(utf8.encode(signingInput)));
  return signingInput + "." + _base64Url(signature);
}

// Keeps one JWT and reuses it until 60 seconds before it expires. Calls that arrive while a token
// is being signed wait for that signature instead of asking the signer again.
class EbJwtCache {
  EbJwtCache({
    required this.appId,
    required this.signer,
    DateTime Function()? clock,
    this.lifetime = const Duration(hours: 1),
  }) : _clock = clock ?? DateTime.now;

  final String appId;
  final EbSigner signer;
  final Duration lifetime;
  final DateTime Function() _clock;

  static const Duration renewBefore = Duration(seconds: 60);

  String? _token;
  DateTime? _expires;
  Future<String>? _signing;

  // Returns the cached token, or signs a new one when none is left or it expires within a minute.
  Future<String> token() {
    DateTime now = _clock();
    String? token = _token;
    DateTime? expires = _expires;
    if (token != null && expires != null && now.isBefore(expires.subtract(renewBefore))) {
      return Future.value(token);
    }
    return _signing ??= _sign(now);
  }

  Future<String> _sign(DateTime now) async {
    try {
      String token = await enableBankingJwt(
        appId: appId,
        signer: signer,
        now: now,
        lifetime: lifetime,
      );
      _token = token;
      _expires = DateTime.fromMillisecondsSinceEpoch(
        (_seconds(now) + lifetime.inSeconds) * 1000,
      );
      return token;
    } finally {
      _signing = null;
    }
  }

  // Drops the cached token, so the next request signs a new one. The client calls it when Enable
  // Banking rejects a token.
  void clear() {
    _token = null;
    _expires = null;
  }
}
