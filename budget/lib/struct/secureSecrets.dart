import 'package:flutter_secure_storage/flutter_secure_storage.dart';

// Secrets that stay on this device. They never enter the settings JSON, the database, backups,
// exports or sync. Android keeps them in Keystore-backed storage; the web build in browser storage
// encrypted with WebCrypto.
abstract class SecretStore {
  Future<String?> read(String key);
  // Removes the secret when value is null or empty.
  Future<void> write(String key, String? value);
}

class PlatformSecretStore implements SecretStore {
  const PlatformSecretStore();
  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String? value) async {
    if (value == null || value.isEmpty) {
      await _storage.delete(key: key);
    } else {
      await _storage.write(key: key, value: value);
    }
  }
}

SecretStore secretStore = const PlatformSecretStore();

const String geminiApiKeySecret = "gemini.apiKey";
const String openRouterApiKeySecret = "openRouter.apiKey";

// Settings keys that older versions used for secrets, with the secret each one moves to.
const Map<String, String> secretSettingsKeyTargets = {
  "apiKey": geminiApiKeySecret,
};

// Moves the secrets found in `settings` into `store` and returns the settings without them. A secret
// already in the store is kept.
Future<Map<String, dynamic>> moveSecretsOutOfSettings(
  Map<String, dynamic> settings,
  SecretStore store,
) async {
  Map<String, dynamic> cleaned = Map<String, dynamic>.from(settings);
  for (MapEntry<String, String> target in secretSettingsKeyTargets.entries) {
    Object? value = cleaned.remove(target.key);
    if (value is! String || value.isEmpty) continue;
    String? stored = await store.read(target.value);
    if (stored == null || stored.isEmpty)
      await store.write(target.value, value);
  }
  return cleaned;
}
