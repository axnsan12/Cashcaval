import 'dart:convert';

import 'package:budget/struct/databaseGlobal.dart';

// What the rename rule prompts remember on this device only (docs/features/merchant-rename-rules.md
// §4.2, §4.5, §5): the merchant keys answered "Just this one", with the date, and whether the review
// queue has shown its card of suggestions from history. Both live in SharedPreferences under keys of
// their own, never in the synced settings or the database.

const String renamePromptSnoozedKey = "renameRulePromptSnoozed";
const String historySuggestionsCardShownKey = "renameHistoryCardShown";

// How long Cashcaval waits after "Just this one" before it offers a rule for the same key again.
const Duration renamePromptSnooze = Duration(days: 30);

// Returns the stored keys with the time each was answered "Just this one".
Map<String, DateTime> _snoozedKeys() {
  String? stored = sharedPreferences.getString(renamePromptSnoozedKey);
  if (stored == null) return {};
  try {
    Map<String, dynamic> decoded = jsonDecode(stored);
    return {
      for (MapEntry<String, dynamic> entry in decoded.entries)
        if (entry.value is int)
          entry.key: DateTime.fromMillisecondsSinceEpoch(entry.value),
    };
  } catch (e) {
    print("Error reading the rename prompt answers: " + e.toString());
    return {};
  }
}

// Returns whether the merchant key was answered "Just this one" less than 30 days before `now`.
bool renamePromptSnoozed(String merchantKey, {DateTime? now}) {
  DateTime? answered = _snoozedKeys()[merchantKey];
  if (answered == null) return false;
  return (now ?? DateTime.now()).difference(answered) < renamePromptSnooze;
}

// Records "Just this one" for a merchant key at `now`. Answers older than 30 days are dropped.
Future<void> snoozeRenamePrompt(String merchantKey, {DateTime? now}) async {
  DateTime at = now ?? DateTime.now();
  Map<String, DateTime> keys = _snoozedKeys()
    ..removeWhere((_, answered) => at.difference(answered) >= renamePromptSnooze)
    ..[merchantKey] = at;
  await sharedPreferences.setString(
    renamePromptSnoozedKey,
    jsonEncode({
      for (MapEntry<String, DateTime> entry in keys.entries)
        entry.key: entry.value.millisecondsSinceEpoch,
    }),
  );
}

// Returns whether the review queue has shown the card of suggestions from history on this device.
bool historySuggestionsCardShown() =>
    sharedPreferences.getBool(historySuggestionsCardShownKey) ?? false;

Future<void> markHistorySuggestionsCardShown() =>
    sharedPreferences.setBool(historySuggestionsCardShownKey, true);
