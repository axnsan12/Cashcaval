import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/enableBanking/jwt.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

// The user's own Enable Banking application on this phone (docs/features/external-accounts.md
// §5.4 "Bank connection", §6.6): its ID, and the key that signs its requests. The key is either
// made in the Android Keystore, where it can't leave the phone, or imported as a PEM file that the
// user already has; an imported key stays in the secret store and signs in software.

const String ebRedirectUrl = "https://cashcaval.cvjd.me/eb/callback";
const String ebIpEchoUrl = "https://cashcaval.cvjd.me/eb/ip";
const String ebKeyAlias = "cashcaval.enablebanking";
const String ebAppSecret = "eb.app";
const String ebPemSecret = "eb.key.pem";

enum EbKeyKind { keystore, pem }

class EbApp {
  const EbApp({required this.appId, required this.key});

  final String appId;
  final EbKeyKind key;

  Map<String, Object?> toJson() => {"appId": appId, "key": key.name};

  static EbApp? fromJson(Object? json) {
    if (json is! Map) return null;
    String? appId = json["appId"]?.toString();
    if (appId == null || appId.trim().isEmpty) return null;
    EbKeyKind key = EbKeyKind.values.firstWhere(
      (k) => k.name == json["key"],
      orElse: () => EbKeyKind.keystore,
    );
    return EbApp(appId: appId.trim(), key: key);
  }
}

Future<EbApp?> loadEbApp() async {
  String? stored = await secretStore.read(ebAppSecret);
  if (stored == null) return null;
  try {
    return EbApp.fromJson(jsonDecode(stored));
  } catch (_) {
    return null;
  }
}

Future<void> saveEbApp(EbApp app) => secretStore.write(ebAppSecret, jsonEncode(app.toJson()));

// Saves an imported key. A key made in the Keystore leaves no PEM behind.
Future<void> saveEbPem(String? pem) => secretStore.write(ebPemSecret, pem);

// Forgets the application on this phone: its ID, an imported key, and the Keystore key.
Future<void> forgetEbApp() async {
  await secretStore.write(ebAppSecret, null);
  await secretStore.write(ebPemSecret, null);
  try {
    await ebKeys.deleteKey(ebKeyAlias);
  } on EbKeyException {
    // No Keystore on this platform.
  }
}

class EbKeyException implements Exception {
  const EbKeyException(this.code, [this.message]);

  // noKey, badKey, encryptedKey, keystore, or unavailable on platforms without the channel.
  final String code;
  final String? message;

  @override
  String toString() => "EbKeyException($code${message == null ? "" : ": $message"})";
}

class EbGeneratedKey {
  const EbGeneratedKey({required this.certificatePem, required this.strongBox, required this.bits});
  final String certificatePem;
  final bool strongBox;
  final int bits;
}

// The phone's key operations: the Android Keystore for a key made on the phone, and software
// signing for an imported PEM. Tests replace `ebKeys` with a fake.
abstract class EbKeys {
  bool get available;
  Future<EbGeneratedKey> generateKey(String alias, {int bits = 2048, bool preferStrongBox = true});
  Future<String?> certificate(String alias);
  Future<bool> hasKey(String alias);
  Future<void> deleteKey(String alias);
  Future<Uint8List> sign(String alias, Uint8List data);
  Future<Uint8List> signWithPem(String pem, Uint8List data);
  // Returns the key's size in bits. Throws EbKeyException for a key it can't use.
  Future<int> checkPem(String pem);
}

class PlatformEbKeys implements EbKeys {
  const PlatformEbKeys();
  static const MethodChannel _channel = MethodChannel("me.cvjd.cashcaval/keystore");

  @override
  bool get available => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<T> _call<T>(String method, Map<String, Object?> arguments) async {
    if (!available) throw const EbKeyException("unavailable");
    try {
      return await _channel.invokeMethod<T>(method, arguments) as T;
    } on PlatformException catch (e) {
      throw EbKeyException(e.code, e.message);
    } on MissingPluginException {
      throw const EbKeyException("unavailable");
    }
  }

  @override
  Future<EbGeneratedKey> generateKey(
    String alias, {
    int bits = 2048,
    bool preferStrongBox = true,
  }) async {
    Map<Object?, Object?> result = await _call<Map<Object?, Object?>>("generateKey", {
      "alias": alias,
      "bits": bits,
      "preferStrongBox": preferStrongBox,
    });
    return EbGeneratedKey(
      certificatePem: result["certificatePem"] as String,
      strongBox: result["strongBox"] == true,
      bits: (result["bits"] as num?)?.toInt() ?? bits,
    );
  }

  @override
  Future<String?> certificate(String alias) => _call<String?>("certificate", {"alias": alias});

  @override
  Future<bool> hasKey(String alias) async =>
      await _call<bool?>("hasKey", {"alias": alias}) ?? false;

  @override
  Future<void> deleteKey(String alias) => _call<void>("deleteKey", {"alias": alias});

  @override
  Future<Uint8List> sign(String alias, Uint8List data) =>
      _call<Uint8List>("sign", {"alias": alias, "data": data});

  @override
  Future<Uint8List> signWithPem(String pem, Uint8List data) =>
      _call<Uint8List>("signWithPem", {"pem": pem, "data": data});

  @override
  Future<int> checkPem(String pem) async {
    Map<Object?, Object?> result = await _call<Map<Object?, Object?>>("checkPem", {"pem": pem});
    return (result["bits"] as num).toInt();
  }
}

EbKeys ebKeys = const PlatformEbKeys();

// Signs with the key made in the Keystore under `alias`.
class KeystoreEbSigner implements EbSigner {
  const KeystoreEbSigner([this.alias = ebKeyAlias]);
  final String alias;

  @override
  Future<Uint8List> sign(Uint8List data) => ebKeys.sign(alias, data);
}

// Signs with an imported PEM key.
class PemEbSigner implements EbSigner {
  const PemEbSigner(this.pem);
  final String pem;

  @override
  Future<Uint8List> sign(Uint8List data) => ebKeys.signWithPem(pem, data);
}

// Returns the signer of `app`, or null when its imported key is missing.
Future<EbSigner?> ebSignerOf(EbApp app) async {
  if (app.key == EbKeyKind.keystore) return const KeystoreEbSigner();
  String? pem = await secretStore.read(ebPemSecret);
  return pem == null || pem.trim().isEmpty ? null : PemEbSigner(pem);
}

// Returns a client for the application on this phone, or null when it isn't set up here. Tests
// replace it.
Future<EnableBankingClient?> Function({http.Client? httpClient}) enableBankingClient =
    defaultEnableBankingClient;

Future<EnableBankingClient?> defaultEnableBankingClient({http.Client? httpClient}) async {
  EbApp? app = await loadEbApp();
  if (app == null) return null;
  EbSigner? signer = await ebSignerOf(app);
  if (signer == null) return null;
  return EnableBankingClient(appId: app.appId, signer: signer, httpClient: httpClient);
}
