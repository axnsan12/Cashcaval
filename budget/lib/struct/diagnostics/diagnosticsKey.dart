import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

// The developers' public key and address for diagnostics (docs/diagnostics.md). Only the public
// half is in the app: a private key inside the app would let anyone decrypt what users send. The
// private half is kept by the developers and is never in this repository.

// The mailbox that receives diagnostics.
const String diagnosticsEmail = "cashcaval@cvjd.me";

// The developers' X25519 public key, 32 bytes as hexadecimal.
const String diagnosticsPublicKeyHex =
    "cc7ae39d39c805aeb3695e506ca12d8b74fe4e6ec18d4fc6ef555a267f57cf24";

// The SHA-256 of the public key's 32 bytes, as hexadecimal. The sheet shows it, so a user or a
// developer can check which key a file is encrypted to.
const String diagnosticsPublicKeyFingerprint =
    "7cf15296d8cf41eac6fca938e1e104bb547f13af757229a1e55eb50612e91147";

Uint8List hexToBytes(String hex) {
  if (hex.length.isOdd) throw FormatException("Odd-length hexadecimal");
  return Uint8List.fromList([
    for (int i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ]);
}

String bytesToHex(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, "0")).join();

// Returns the SHA-256 of `publicKey` as hexadecimal.
String publicKeyFingerprint(List<int> publicKey) =>
    crypto.sha256.convert(publicKey).toString();

// Returns the production public key's 32 bytes.
Uint8List diagnosticsPublicKey() => hexToBytes(diagnosticsPublicKeyHex);

// Returns the fingerprint in groups of four characters, such as "7cf1 5296 d8cf 41ea", for the first
// 16 characters. The sheet shows it in a short form.
String shortFingerprint(String fingerprint, {int groups = 4}) => [
  for (int i = 0; i < groups && (i + 1) * 4 <= fingerprint.length; i++)
    fingerprint.substring(i * 4, i * 4 + 4),
].join(" ");
