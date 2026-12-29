import 'package:budget/struct/textSearch.dart';

// Reads the `#tags` and `@people` of a note, writes them into it, takes them out and renames them
// (docs/features/tags-and-people.md §6.1 to §6.3), and searches lists of names (§6.6). Pure Dart.

const String tagSigil = '#';
const String personSigil = '@';

// The longest name that a new tag or person can have. A longer word in a note makes none.
const int maxNewNameLength = 50;

final RegExp _letterPattern = RegExp(r'^\p{L}$', unicode: true);
final RegExp _markPattern = RegExp(r'^\p{M}$', unicode: true);
final RegExp _digitPattern = RegExp(r'^\p{Nd}$', unicode: true);
final RegExp _linkPattern = RegExp(
  r'(?:https?:\/\/|www\.)\S*',
  caseSensitive: false,
);
final RegExp _possessive = RegExp("['’][sS]\$");

// Characters that may stand right before a sigil. Whitespace and the start of the text count too.
const String _sigilLeaders = '([{"\'“„«,;:';

// Characters that join two word characters into one word: "e-mail", "O'Neil".
const String _wordConnectors = "-'’";

int _codePointAt(String text, int index) {
  int unit = text.codeUnitAt(index);
  if (unit >= 0xD800 && unit < 0xDC00 && index + 1 < text.length) {
    int low = text.codeUnitAt(index + 1);
    if (low >= 0xDC00 && low < 0xE000) {
      return 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00);
    }
  }
  return unit;
}

int _codePointLength(int codePoint) => codePoint > 0xFFFF ? 2 : 1;

// Returns the code point that ends right before `index`, or null at the start of the text.
int? _codePointBefore(String text, int index) {
  if (index <= 0) return null;
  int unit = text.codeUnitAt(index - 1);
  if (unit >= 0xDC00 && unit < 0xE000 && index >= 2) {
    int high = text.codeUnitAt(index - 2);
    if (high >= 0xD800 && high < 0xDC00) {
      return 0x10000 + ((high - 0xD800) << 10) + (unit - 0xDC00);
    }
  }
  return unit;
}

bool _isLetter(int codePoint) {
  if (codePoint < 0x80) {
    return (codePoint >= 0x41 && codePoint <= 0x5A) ||
        (codePoint >= 0x61 && codePoint <= 0x7A);
  }
  return _letterPattern.hasMatch(String.fromCharCode(codePoint));
}

bool _isMark(int codePoint) {
  if (codePoint < 0x300) return false;
  return _markPattern.hasMatch(String.fromCharCode(codePoint));
}

bool _isDigit(int codePoint) {
  if (codePoint < 0x80) return codePoint >= 0x30 && codePoint <= 0x39;
  return _digitPattern.hasMatch(String.fromCharCode(codePoint));
}

bool _isLetterOrDigit(int codePoint) =>
    _isLetter(codePoint) || _isDigit(codePoint);

// A character that can be inside a word: a letter, a mark, a digit or `_`.
bool _isWordCharacter(int codePoint) =>
    codePoint == 0x5F ||
    _isLetter(codePoint) ||
    _isMark(codePoint) ||
    _isDigit(codePoint);

bool _isWhitespace(int codePoint) {
  if (codePoint >= 9 && codePoint <= 13) return true;
  return codePoint == 0x20 ||
      codePoint == 0x85 ||
      codePoint == 0xA0 ||
      (codePoint >= 0x2000 && codePoint <= 0x200A) ||
      codePoint == 0x2028 ||
      codePoint == 0x2029 ||
      codePoint == 0x202F ||
      codePoint == 0x205F ||
      codePoint == 0x3000;
}

// Returns the key of a name: two names are the same when their keys are equal (§6.2). It ignores case and
// accents.
String labelKey(String name) => foldForSearch(name).replaceAll('’', "'");

// Returns the index after the characters of a word that starts at `start`, or `start` when none does.
int _wordEnd(String text, int start) {
  if (start >= text.length || !_isLetterOrDigit(_codePointAt(text, start))) {
    return start;
  }
  int end = start;
  while (end < text.length) {
    int codePoint = _codePointAt(text, end);
    int length = _codePointLength(codePoint);
    if (_isWordCharacter(codePoint)) {
      end += length;
    } else if (_wordConnectors.contains(String.fromCharCode(codePoint)) &&
        end + length < text.length &&
        _isWordCharacter(_codePointAt(text, end + length))) {
      end += length;
    } else {
      break;
    }
  }
  return end;
}

// A `#word` or `@word` of a note. `text.substring(start, end)` is the word with its sigil.
class NoteWord {
  const NoteWord({
    required this.start,
    required this.end,
    required this.sigil,
    required this.name,
  });

  final int start;
  final int end;
  final String sigil;
  // The word as it is spelled, without the sigil.
  final String name;

  String get key => labelKey(name);

  bool names(String sigil, String key) => this.sigil == sigil && this.key == key;

  // Whether a new tag or person can be made from the word. It needs a letter, so `#123` and `#2026` make none. A
  // person's first character must be a letter, so `@5pm` makes nobody.
  bool get makesLabel {
    if (name.length > maxNewNameLength) return false;
    if (sigil == personSigil) return _isLetter(_codePointAt(name, 0));
    for (int i = 0; i < name.length;) {
      int codePoint = _codePointAt(name, i);
      if (_isLetter(codePoint)) return true;
      i += _codePointLength(codePoint);
    }
    return false;
  }

  @override
  String toString() => 'NoteWord($start-$end $sigil$name)';
}

bool startsWithLetterOrDigit(String text) => text.isNotEmpty && _isLetterOrDigit(_codePointAt(text, 0));

// Whether a sigil at `index` can start a word, going by the character before it.
bool _followsLeader(String text, int index) {
  int? before = _codePointBefore(text, index);
  return before == null ||
      _isWhitespace(before) ||
      _sigilLeaders.contains(String.fromCharCode(before));
}

bool _isInLink(List<RegExpMatch> links, int index) =>
    links.any((link) => index >= link.start && index < link.end);

// Whether a sigil at `index` can start a word on its own: not inside a link, and not in the middle of another word.
bool canStartNoteWord(String text, int index) =>
    _followsLeader(text, index) && !_isInLink(_linkPattern.allMatches(text).toList(), index);

// Whether a text has a sigil. Without one it has no words, which costs less to find out than reading them.
bool canHaveNoteWords(String text) => text.contains(tagSigil) || text.contains(personSigil);

// Returns the words of `text` that begin with a sigil, in order (§6.1).
List<NoteWord> findNoteWords(String text) {
  List<NoteWord> words = [];
  if (!canHaveNoteWords(text)) return words;
  List<RegExpMatch> links = _linkPattern.allMatches(text).toList();
  // The end of the last word. A sigil that follows directly starts a word too.
  int last = -1;
  for (int i = 0; i < text.length; i++) {
    String sigil = text[i];
    if (sigil != tagSigil && sigil != personSigil) continue;
    if (i != last && !_followsLeader(text, i)) continue;
    if (_isInLink(links, i)) continue;
    int end = _wordEnd(text, i + 1);
    if (end == i + 1) continue;
    String name = text.substring(i + 1, end).replaceFirst(_possessive, '');
    words.add(
      NoteWord(start: i, end: i + 1 + name.length, sigil: sigil, name: name),
    );
    last = end;
    i = end - 1;
  }
  return words;
}

// Whether `name` can be typed after a sigil and is read back whole.
bool isTypableName(String name) {
  List<NoteWord> words = findNoteWords(tagSigil + name);
  return words.length == 1 && words.single.start == 0 && words.single.name == name;
}

// Returns the spelling that a name from old data gets when it can't be typed: a `_` for each run of characters that
// a name can't have. Returns an empty text when nothing of the name is left.
String typableName(String name) {
  if (isTypableName(name)) return name;
  String source = name.trim();
  StringBuffer out = StringBuffer();
  bool gap = false;
  for (int i = 0; i < source.length;) {
    int codePoint = _codePointAt(source, i);
    int length = _codePointLength(codePoint);
    int next = i + length;
    bool joins = _wordConnectors.contains(String.fromCharCode(codePoint)) &&
        i > 0 &&
        _isWordCharacter(_codePointBefore(source, i)!) &&
        next < source.length &&
        _isWordCharacter(_codePointAt(source, next));
    if (out.isEmpty ? _isLetterOrDigit(codePoint) : _isWordCharacter(codePoint) || joins) {
      if (gap && out.isNotEmpty && !out.toString().endsWith('_') && codePoint != 0x5F) out.write('_');
      gap = false;
      out.write(source.substring(i, next));
    } else {
      gap = true;
    }
    i = next;
  }
  String typable = out.toString();
  // A `'s` at the end is no part of a word, so it loses its apostrophe.
  while (_possessive.hasMatch(typable)) {
    typable = typable.replaceRange(typable.length - 2, typable.length - 1, '');
  }
  return typable;
}

// Returns `note` with the word at its end, or null when that makes it longer than `limit`. A note that has the word
// already stays as it is.
String? withNoteWord(String note, String sigil, String name, {required int limit}) {
  String key = labelKey(name);
  if (findNoteWords(note).any((word) => word.names(sigil, key))) return note;
  bool separated = note.isEmpty || _isWhitespace(_codePointBefore(note, note.length)!);
  String next = "$note${separated ? "" : " "}$sigil$name";
  return next.length > limit ? null : next;
}

// Returns `note` with `name` in place of every word with the key `key`. Nothing around the words changes.
String withNoteWordRenamed(String note, String sigil, String key, String name) {
  for (NoteWord word in findNoteWords(note).reversed) {
    if (word.names(sigil, key)) note = note.replaceRange(word.start + 1, word.end, name);
  }
  return note;
}

const String _openers = '([{"“„«\'';
const String _closers = ')]}"””»\'';
const String _spacedSeparators = '-–—/|·+&';
final RegExp _content = RegExp(r'[\p{L}\p{N}\p{S}\p{M}#@]', unicode: true);

bool _isBlank(String char) => char == ' ' || char == '\t' || char == '\u00A0';

// Returns `text` without the word from `start` to `end`, and without what only the word held together (§6.3): brackets
// around it, its separator in a list, its line, and the space beside it.
String _withoutSpan(String text, int start, int end) {
  // Outside the text and at the end of a line this gives a newline.
  String at(int i) => i < 0 || i >= text.length ? '\n' : text[i];
  if (_possessive.hasMatch(at(end) + at(end + 1)) &&
      (end + 2 >= text.length || !_isWordCharacter(_codePointAt(text, end + 2)))) {
    end += 2;
  }
  for (int pair = _openers.indexOf(at(start - 1));
      pair >= 0 && at(end) == _closers[pair];
      pair = _openers.indexOf(at(start - 1))) {
    start--;
    end++;
  }
  int left = start;
  int right = end;
  while (_isBlank(at(left - 1))) left--;
  while (_isBlank(at(right))) right++;

  int lineStart = left == 0 ? 0 : text.lastIndexOf('\n', left - 1) + 1;
  int lineEnd = text.indexOf('\n', right);
  if (lineEnd < 0) lineEnd = text.length;
  if (!_content.hasMatch(text.substring(lineStart, start)) &&
      !_content.hasMatch(text.substring(end, lineEnd))) {
    // Nothing but punctuation is left on the line.
    return lineStart > 0
        ? text.replaceRange(lineStart - 1, lineEnd, '')
        : text.replaceRange(0, lineEnd < text.length ? lineEnd + 1 : lineEnd, '');
  }

  String before = at(left - 1);
  String after = at(right);
  // A comma or a semicolon separates. A dash, a slash, a dot or a bar does when it has spaces around it.
  bool separatorBefore = ',;'.contains(before) ||
      left < start && _spacedSeparators.contains(before) && _isBlank(at(left - 2));
  bool separatorAfter = ',;'.contains(after) ||
      right > end && _spacedSeparators.contains(after) && _isBlank(at(right + 1));
  bool isFirst = before == '\n' || before == ':' || _openers.contains(before);
  bool isLast = after == '\n' || '.!?'.contains(after) || _closers.contains(after);
  if ((separatorAfter && (isFirst || separatorBefore)) ||
      (after == ':' && isFirst && before != ':')) {
    int next = right + 1;
    while (_isBlank(at(next))) next++;
    return text.replaceRange(start, next, '');
  }
  if (separatorBefore && isLast) {
    int cut = left - 1;
    while (_isBlank(at(cut - 1))) cut--;
    return text.replaceRange(cut, right, '');
  }
  // The space before the word stays when something else follows directly.
  bool endsThere = _isBlank(at(end)) ||
      at(end) == '\n' ||
      ',;:.!?'.contains(at(end)) ||
      _closers.contains(at(end));
  if (!endsThere) return text.replaceRange(start, end, '');
  // At the start of a line or of a bracket, the space after the word goes.
  if (before == '\n' || _openers.contains(before)) return text.replaceRange(start, right, '');
  return text.replaceRange(left, end, '');
}

String _wordsKey(Iterable<NoteWord> words) =>
    ([for (NoteWord word in words) word.sigil + word.key]..sort()).join(' ');

// Returns `note` without the words that have the key `key`, except the ones that `keep` returns true for. The other
// words of the note stay the same words. A word that can't go without changing another one stays.
String withoutNoteWord(
  String note,
  String sigil,
  String key, {
  bool Function(NoteWord word)? keep,
}) {
  List<NoteWord> words = findNoteWords(note);
  // From the end, so that the positions of the words before stay right.
  for (NoteWord word in words.reversed.toList()) {
    if (!word.names(sigil, key) || keep?.call(word) == true) continue;
    String wanted = _wordsKey([for (NoteWord other in words) if (other != word) other]);
    String? next = [
      _withoutSpan(note, word.start, word.end),
      // Tidying up can bring two texts together that then read as another word. The word goes alone in that case.
      note.replaceRange(word.start, word.end, ''),
      note.replaceRange(word.start, word.end, ' '),
      // The word begins a link, as in "#www.shop.example". The link stays whole.
      note.replaceRange(word.start, word.start + 1, ''),
      note.replaceRange(word.start, word.start + 1, ' '),
    ].where((text) => _wordsKey(findNoteWords(text)) == wanted).firstOrNull;
    if (next == null) continue;
    words.remove(word);
    note = next;
  }
  return note;
}

// One result of `searchItems`: the item, its score, and the span of the item's text to highlight.
class SearchHit<T> {
  const SearchHit(this.item, this.score, this.matchStart, this.matchEnd);

  final T item;
  final int score;

  // Indexes into the item's own search text. Both are -1 when the query is empty.
  final int matchStart;
  final int matchEnd;
}

// Text folded for searching, with the index in the original text of every folded character.
class _FoldedText {
  _FoldedText(this.text, this.starts, this.ends);

  final String text;
  final List<int> starts;
  final List<int> ends;
}

_FoldedText _foldForSearch(String original) {
  StringBuffer out = StringBuffer();
  List<int> starts = [];
  List<int> ends = [];
  for (int i = 0; i < original.length;) {
    int codePoint = _codePointAt(original, i);
    int length = _codePointLength(codePoint);
    String character = original.substring(i, i + length);
    i += length;
    if (_isMark(codePoint)) continue;
    String folded = foldForSearch(character);
    if (folded == '_') folded = ' ';
    for (int j = 0; j < folded.length; j++) {
      out.write(folded[j]);
      starts.add(i - length);
      ends.add(i);
    }
  }
  return _FoldedText(out.toString(), starts, ends);
}

// Returns the items that match `query`, best first (§6.6). Case, diacritics and a leading sigil
// are ignored. A key equal to the query scores 3, a key or word that starts with it 2, any other
// substring 1. Items with equal scores keep the order they came in. An empty query returns all items.
List<SearchHit<T>> searchItems<T>(
  List<T> items,
  String query,
  String Function(T item) getSearchText,
) {
  String trimmed = query.trim();
  int skip = 0;
  while (skip < trimmed.length &&
      (trimmed[skip] == tagSigil || trimmed[skip] == personSigil)) {
    skip++;
  }
  String q = _foldForSearch(trimmed.substring(skip)).text.trim();
  if (q.isEmpty) {
    return [for (T item in items) SearchHit<T>(item, 0, -1, -1)];
  }
  List<SearchHit<T>> hits = [];
  for (T item in items) {
    _FoldedText folded = _foldForSearch(getSearchText(item));
    String text = folded.text;
    int offset = text.length - text.trimLeft().length;
    String key = text.trim();
    int score = 0;
    int at = -1;
    if (key == q) {
      score = 3;
      at = offset;
    } else if (key.startsWith(q)) {
      score = 2;
      at = offset;
    } else {
      int found = text.indexOf(q);
      while (found != -1) {
        bool wordStart =
            found == 0 || !_isLetterOrDigit(text.codeUnitAt(found - 1));
        if (wordStart) {
          score = 2;
          at = found;
          break;
        }
        found = text.indexOf(q, found + 1);
      }
      if (score == 0) {
        found = text.indexOf(q);
        if (found != -1) {
          score = 1;
          at = found;
        }
      }
    }
    if (score == 0) continue;
    hits.add(
      SearchHit<T>(
        item,
        score,
        folded.starts[at],
        folded.ends[at + q.length - 1],
      ),
    );
  }
  // Dart's sort is not stable, so the index breaks ties.
  List<int> order = List<int>.generate(hits.length, (i) => i);
  order.sort((a, b) {
    int byScore = hits[b].score.compareTo(hits[a].score);
    return byScore != 0 ? byScore : a.compareTo(b);
  });
  return [for (int i in order) hits[i]];
}
