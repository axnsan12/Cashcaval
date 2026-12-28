import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:flutter/foundation.dart';

// The API keys that a debug or profile build gets from --dart-define-from-file (AGENTS.md §5). They are
// readable in such a build. A release build leaves them out, also when it gets the file.
const Map<AiProvider, String> _keysOfThisBuild = kReleaseMode
    ? {}
    : {
        AiProvider.gemini: String.fromEnvironment("GEMINI_TEST_KEY"),
        AiProvider.openRouter: String.fromEnvironment("OPENROUTER_TEST_KEY"),
      };

// Saves the test keys of this build in the secret store, so that nobody enters them on each test device.
// Keeps the key that a provider already has.
Future<void> saveTestKeys([Map<AiProvider, String> keys = _keysOfThisBuild]) async {
  for (MapEntry<AiProvider, String> entry in keys.entries) {
    if (entry.value.trim().isEmpty) continue;
    if (await readAiKey(entry.key) != null) continue;
    await saveAiKey(entry.key, entry.value);
  }
}
