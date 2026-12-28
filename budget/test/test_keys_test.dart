import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/testKeys.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_secret_store.dart';

// The keys that a debug or profile build saves at the start (AGENTS.md §5). All of them are invented.
void main() {
  late MemorySecretStore secrets;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sharedPreferences = await SharedPreferences.getInstance();
    SecretStore before = secretStore;
    secrets = MemorySecretStore();
    secretStore = secrets;
    linkedAiProviders = {};
    addTearDown(() {
      secretStore = before;
      linkedAiProviders = {};
    });
  });

  test('each provider without a key gets the test key', () async {
    await saveTestKeys({
      AiProvider.gemini: "invented-gemini\n",
      AiProvider.openRouter: "invented-openrouter",
    });
    expect(secrets.values, {
      geminiApiKeySecret: "invented-gemini",
      openRouterApiKeySecret: "invented-openrouter",
    });
    expect(linkedAiProviders, {AiProvider.gemini, AiProvider.openRouter});
  });

  test('a key that was already saved stays', () async {
    secrets.values[geminiApiKeySecret] = "entered-by-hand";
    await saveTestKeys({
      AiProvider.gemini: "invented-gemini",
      AiProvider.openRouter: "invented-openrouter",
    });
    expect(secrets.values, {
      geminiApiKeySecret: "entered-by-hand",
      openRouterApiKeySecret: "invented-openrouter",
    });
  });

  test('a provider without a test key gets none', () async {
    await saveTestKeys({AiProvider.gemini: "", AiProvider.openRouter: "invented-openrouter"});
    expect(secrets.values, {openRouterApiKeySecret: "invented-openrouter"});
  });

  test('a build without the file saves nothing', () async {
    await saveTestKeys();
    expect(secrets.values, isEmpty);
  });
}
