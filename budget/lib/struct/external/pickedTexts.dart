import 'package:budget/database/tables.dart' show ExternalMatchDecision;
import 'package:budget/struct/external/merge.dart' show PickedTexts;

// Where the title and the note that the user picked in a merge by hand are stored (docs/features/external-accounts.md
// §7.2.5): in the decision of the external transaction, in the list of what the user said about it.

const String _titlePrefix = "title:";
const String _notePrefix = "note:";

bool _isPickedText(String said) => said.startsWith(_titlePrefix) || said.startsWith(_notePrefix);

// Returns the texts that a decision holds.
PickedTexts pickedTextsOf(ExternalMatchDecision? decision) {
  String? withPrefix(String prefix) => decision?.rejectedEntryRefs
      ?.where((said) => said.startsWith(prefix))
      .firstOrNull
      ?.substring(prefix.length);
  return PickedTexts(counterparty: withPrefix(_titlePrefix), note: withPrefix(_notePrefix));
}

// Returns the list of a decision with `picked` in place of the texts that it holds.
List<String> withPickedTexts(Iterable<String>? said, PickedTexts picked) => [
      for (String s in said ?? const <String>[])
        if (!_isPickedText(s)) s,
      if (picked.counterparty != null) _titlePrefix + picked.counterparty!,
      if (picked.note != null) _notePrefix + picked.note!,
    ];
