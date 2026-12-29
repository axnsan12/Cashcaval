import 'package:budget/struct/hashtags.dart';

// How versions up to 7.3.0 read the names in a note. Names could have spaces and any other character then, and a `_`
// in a note stood for a space. `struct/tidyLabels.dart` needs it to read notes and turned-off words of that time
// (docs/features/tags-and-people.md §6.4).

final RegExp _whitespaceRun = RegExp(r'\s+');

// The key that those versions gave a name, and the form in which they stored a word that is turned off.
String oldLabelKey(String text) =>
    text.toLowerCase().replaceAll('_', ' ').replaceAll(_whitespaceRun, ' ').trim();

// Finds the names that are spelled in a way that `findNoteWords` doesn't read as one word, and writes the new
// spelling in their place.
class OldNoteNames {
  // `names` holds each name as it is stored and the one that it gets.
  OldNoteNames(this.sigil, Iterable<(String name, String newName)> names) {
    for (var (String name, String newName) in names) {
      String key = oldLabelKey(name);
      if (key.isEmpty || !startsWithLetterOrDigit(key)) continue;
      if (key.contains(' ') || !isTypableName(name)) _newNames.putIfAbsent(key, () => newName);
    }
    if (_newNames.isEmpty) return;
    // The longest name first, so that "#road trip" isn't "road".
    List<String> keys = _newNames.keys.toList()..sort((a, b) => b.length.compareTo(a.length));
    String spelled(String key) =>
        key.split(' ').map(RegExp.escape).join(r'(?:_|[ \t\u00A0]+)');
    _pattern = RegExp(
      '${RegExp.escape(sigil)}(${keys.map(spelled).join("|")})'
      r"(?![\p{L}\p{M}\p{Nd}_]|[-'’][\p{L}\p{M}\p{Nd}_])",
      caseSensitive: false,
      unicode: true,
    );
  }

  final String sigil;
  final Map<String, String> _newNames = {};
  RegExp? _pattern;

  bool get isEmpty => _pattern == null;

  // Returns the note with the new spellings. The words that were turned off, as `off` stores them, stay turned off
  // under their new key.
  String respell(String note, Set<String> off) {
    if (_pattern == null || !note.contains(sigil)) return note;
    return note.replaceAllMapped(_pattern!, (match) {
      String? newName = _newNames[oldLabelKey(match[1]!)];
      if (newName == null || !canStartNoteWord(note, match.start)) return match[0]!;
      if (off.contains(sigil + oldLabelKey(match[1]!))) off.add(sigil + labelKey(newName));
      return sigil + newName;
    });
  }
}
