import 'dart:typed_data';

import 'package:budget/struct/diagnostics/diagnosticsKey.dart';
import 'package:cryptography/cryptography.dart';

// The encrypted file a diagnostics bundle is sent in (docs/diagnostics.md). Only the holder of the
// private key can open it, even when the file leaks through the user's mail.
//
// Layout, version 1:
//
//   offset  size  field
//   0       4     magic "CCDG"
//   4       1     version, 1
//   5       4     key ID: the first four bytes of the SHA-256 of the recipient's public key
//   9       32    the sender's ephemeral X25519 public key
//   41      12    AES-GCM nonce
//   53      n+16  ciphertext, then the 16-byte GCM tag
//
// The AES-256 key is HKDF-SHA256 of the X25519 shared secret. The salt is the ephemeral public key
// followed by the recipient's, and the info is "cashcaval-diagnostics-v1". The sender makes a fresh
// ephemeral key pair for every file, so every file has its own AES key. The header (bytes 0 to 52)
// is the GCM associated data, so changing any byte of the file fails the decryption.

const List<int> diagnosticsEnvelopeMagic = [0x43, 0x43, 0x44, 0x47];
const int diagnosticsEnvelopeVersion = 1;
const String diagnosticsHkdfInfo = "cashcaval-diagnostics-v1";

const int _keyIdLength = 4;
const int _publicKeyLength = 32;
const int _nonceLength = 12;
const int _tagLength = 16;
const int _headerLength =
    4 + 1 + _keyIdLength + _publicKeyLength + _nonceLength;

// Why an envelope can't be opened.
enum DiagnosticsEnvelopeProblem {
  // The file is not an envelope, or is cut short.
  notAnEnvelope,
  // A version this code doesn't know.
  unknownVersion,
  // The file is encrypted to another key.
  wrongKey,
  // The decryption failed: the file was changed, or the key is wrong.
  corrupted,
}

class DiagnosticsEnvelopeException implements Exception {
  const DiagnosticsEnvelopeException(this.problem);
  final DiagnosticsEnvelopeProblem problem;

  @override
  String toString() => "DiagnosticsEnvelopeException(${problem.name})";
}

final X25519 _x25519 = X25519();
final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
final AesGcm _aes = AesGcm.with256bits();

Uint8List _keyId(List<int> publicKey) => Uint8List.fromList(
  hexToBytes(publicKeyFingerprint(publicKey)).sublist(0, _keyIdLength),
);

Future<SecretKey> _deriveKey(
  SecretKey sharedSecret,
  List<int> ephemeralPublic,
  List<int> recipientPublic,
) {
  return _hkdf.deriveKey(
    secretKey: sharedSecret,
    nonce: [...ephemeralPublic, ...recipientPublic],
    info: diagnosticsHkdfInfo.codeUnits,
  );
}

// Encrypts `plain` to `recipientPublicKey` (32 bytes; the production key by default) and returns the
// envelope.
Future<Uint8List> encryptDiagnostics(
  List<int> plain, {
  List<int>? recipientPublicKey,
}) async {
  List<int> recipient = recipientPublicKey ?? diagnosticsPublicKey();
  if (recipient.length != _publicKeyLength) {
    throw ArgumentError("An X25519 public key has 32 bytes");
  }
  SimpleKeyPair ephemeral = await _x25519.newKeyPair();
  List<int> ephemeralPublic = (await ephemeral.extractPublicKey()).bytes;
  SecretKey shared = await _x25519.sharedSecretKey(
    keyPair: ephemeral,
    remotePublicKey: SimplePublicKey(recipient, type: KeyPairType.x25519),
  );
  SecretKey key = await _deriveKey(shared, ephemeralPublic, recipient);
  List<int> nonce = _aes.newNonce();
  Uint8List header = Uint8List.fromList([
    ...diagnosticsEnvelopeMagic,
    diagnosticsEnvelopeVersion,
    ..._keyId(recipient),
    ...ephemeralPublic,
    ...nonce,
  ]);
  SecretBox box = await _aes.encrypt(
    plain,
    secretKey: key,
    nonce: nonce,
    aad: header,
  );
  return Uint8List.fromList([...header, ...box.cipherText, ...box.mac.bytes]);
}

// Opens `envelope` with the recipient's private key (32 bytes). The app never holds the private key;
// this is for tests and for tools that check the format. Throws DiagnosticsEnvelopeException.
Future<Uint8List> decryptDiagnostics(
  List<int> envelope, {
  required List<int> privateKey,
}) async {
  if (envelope.length < _headerLength + _tagLength ||
      !_startsWith(envelope, diagnosticsEnvelopeMagic)) {
    throw const DiagnosticsEnvelopeException(
      DiagnosticsEnvelopeProblem.notAnEnvelope,
    );
  }
  if (envelope[4] != diagnosticsEnvelopeVersion) {
    throw const DiagnosticsEnvelopeException(
      DiagnosticsEnvelopeProblem.unknownVersion,
    );
  }
  SimpleKeyPair pair = await _x25519.newKeyPairFromSeed(privateKey);
  List<int> recipient = (await pair.extractPublicKey()).bytes;
  List<int> keyId = envelope.sublist(5, 5 + _keyIdLength);
  if (!_sameBytes(keyId, _keyId(recipient))) {
    throw const DiagnosticsEnvelopeException(
      DiagnosticsEnvelopeProblem.wrongKey,
    );
  }
  List<int> ephemeralPublic = envelope.sublist(9, 9 + _publicKeyLength);
  List<int> nonce = envelope.sublist(9 + _publicKeyLength, _headerLength);
  List<int> header = envelope.sublist(0, _headerLength);
  List<int> cipherText = envelope.sublist(
    _headerLength,
    envelope.length - _tagLength,
  );
  List<int> tag = envelope.sublist(envelope.length - _tagLength);
  try {
    SecretKey shared = await _x25519.sharedSecretKey(
      keyPair: pair,
      remotePublicKey: SimplePublicKey(
        ephemeralPublic,
        type: KeyPairType.x25519,
      ),
    );
    SecretKey key = await _deriveKey(shared, ephemeralPublic, recipient);
    List<int> plain = await _aes.decrypt(
      SecretBox(cipherText, nonce: nonce, mac: Mac(tag)),
      secretKey: key,
      aad: header,
    );
    return Uint8List.fromList(plain);
  } on SecretBoxAuthenticationError {
    throw const DiagnosticsEnvelopeException(
      DiagnosticsEnvelopeProblem.corrupted,
    );
  }
}

bool _startsWith(List<int> bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (int i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
