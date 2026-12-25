import 'package:budget/database/tables.dart' show ExternalTransaction;
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/settings.dart';

// When the app explains or suggests a clean slate by itself (docs/features/external-accounts.md §5.11).

// Whether the user went on from the introduction to set a clean slate.
const String slateIntroSeenSetting = "cleanSlateIntroSeen";

// The external accounts whose review queues suggest no clean slate any more, by key.
const String slateHintHiddenSetting = "cleanSlateHintHidden";

// A review queue suggests a clean slate from this many rows on, when the oldest is at least this old.
const int slateHintRows = 30;
const Duration slateHintAge = Duration(days: 30);

// Returns the day of the oldest row of a queue that is long enough to suggest a clean slate, or null.
DateTime? slateHintSince(ReviewQueue queue, {DateTime? now}) {
  if (queue.stretch != null || queue.badgeCount < slateHintRows) return null;
  DateTime oldest = [
    for (SuggestionCard card in queue.suggested)
      for (ReviewRow row in card.rows) row.x,
    for (ReviewRow row in queue.unmatched) row.x,
    for (ConflictCard card in queue.conflicts) card.row.x,
  ].map((ExternalTransaction x) => x.eventDate).reduce((a, b) => b.isBefore(a) ? b : a);
  return (now ?? DateTime.now()).difference(oldest) < slateHintAge ? null : oldest;
}

List<String> get _hidden =>
    [for (Object? pk in appStateSettings[slateHintHiddenSetting] as List? ?? const []) "$pk"];

bool slateHintHidden(String externalAccountPk) => _hidden.contains(externalAccountPk);

Future<void> hideSlateHint(String externalAccountPk) => updateSettings(
      slateHintHiddenSetting,
      [..._hidden, externalAccountPk],
      updateGlobalState: false,
    );
