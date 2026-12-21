import 'dart:convert';

import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeSecretStore implements SecretStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null || value.isEmpty) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

void main() {
  test('a Gemini key in the settings moves to the secret store', () async {
    FakeSecretStore store = FakeSecretStore();
    Map<String, dynamic> settings = await moveSecretsOutOfSettings({
      "apiKey": "not-a-real-key",
      "theme": "dark",
    }, store);
    expect(settings, {"theme": "dark"});
    expect(store.values, {geminiApiKeySecret: "not-a-real-key"});
  });

  test(
    'a secret already in the store is kept, and empty keys are only removed',
    () async {
      FakeSecretStore store = FakeSecretStore()
        ..values[geminiApiKeySecret] = "stored";
      expect(
        await moveSecretsOutOfSettings({"apiKey": "older"}, store),
        isEmpty,
      );
      expect(store.values[geminiApiKeySecret], "stored");

      FakeSecretStore empty = FakeSecretStore();
      expect(await moveSecretsOutOfSettings({"apiKey": ""}, empty), isEmpty);
      expect(empty.values, isEmpty);
    },
  );

  test('secrets never reach the settings that backups and sync carry', () {
    Map<String, dynamic> settings = {
      "apiKey": "not-a-real-key",
      "theme": "dark",
    };
    String stored = json.encode(withoutSecretSettings(settings));
    expect(stored, isNot(contains("not-a-real-key")));
    expect(json.decode(stored), {"theme": "dark"});
  });
}
