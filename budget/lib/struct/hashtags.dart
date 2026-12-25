import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/textSearch.dart';

// Reads `#tags` and `@people` from a transaction's note, matches them against the user's own tags
// and people, keeps the selection and the dismissals of one transaction in step with the text, and
// searches lists of names (docs/features/tags-and-people.md §6.1 to §6.3 and §6.6). Pure Dart.
//
// Every function takes the sigil (`#` or `@`) as an argument, and the matcher and the draft hold
// the labels of one kind, so tags and people share all of it.

const String tagSigil = '#';
const String personSigil = '@';

// The most distinct tags or people one note can select. Later ones stay plain text.
const int maxHashtagsPerNote = 20;

// A token longer than this many characters is never offered for creation.
const int maxCreatableTokenLength = 50;

// The longest name `isValidLabelName` accepts. It equals NAME_LIMIT in `database/tables.dart`.
const int labelNameLimit = 250;

final RegExp _letterPattern = RegExp(r'^\p{L}$', unicode: true);
final RegExp _markPattern = RegExp(r'^\p{M}$', unicode: true);
final RegExp _digitPattern = RegExp(r'^\p{Nd}$', unicode: true);
final RegExp _linkPattern = RegExp(
  r'(?:https?:\/\/|www\.)\S*',
  caseSensitive: false,
);
final RegExp _whitespaceRun = RegExp(r'\s+');

// Characters that may stand right before a sigil. Whitespace and the start of the text count too.
const String _sigilLeaders = '([{"\'“„«,;:';

// Characters that join two word characters into one word: "e-mail", "don't".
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

// Returns the key of a name or a word (§6.2): lower case, `_` read as a space, runs of white space
// collapsed and trimmed. A key has no sigil. Text that is already composed and text that is decomposed
// differ here, and meet in the matcher's pass without diacritics.
String foldKey(String text) {
  return text
      .toLowerCase()
      .replaceAll('_', ' ')
      .replaceAll(_whitespaceRun, ' ')
      .trim();
}

// Returns the key without diacritics: "café" gives "cafe".
String foldKeyWithoutDiacritics(String text) =>
    foldDiacritics(foldKey(text)).toLowerCase();

// Returns whether `name` can be the name of a tag or a person (§6.1): not empty after trimming, no
// longer than `labelNameLimit`, and starting with a letter or a number of any script.
bool isValidLabelName(String name) {
  String trimmed = name.trim();
  if (trimmed.isEmpty || trimmed.length > labelNameLimit) return false;
  return _isLetterOrDigit(_codePointAt(trimmed, 0));
}

// Returns the name a word of a note gives: `_` read as a space, white space collapsed. The
// spelling of the word is kept.
String nameFromWord(String word) =>
    word.replaceAll('_', ' ').replaceAll(_whitespaceRun, ' ').trim();

// A `#word` or `@word` found in a note. `start` is the index of the sigil and `end` is the index
// after the word, so `text.substring(start, end)` is the whole token.
class HashtagToken {
  const HashtagToken({
    required this.start,
    required this.end,
    required this.sigil,
    required this.word,
  });

  final int start;
  final int end;
  final String sigil;
  final String word;

  String get key => foldKey(word);

  // The name a new tag or person made from this token would get.
  String get name => nameFromWord(word);

  // Whether the token may be offered as a new tag or person (§6.1). It needs a letter, so `#123`
  // and `#2026` give none. A person's first character must be a letter too, so `@5pm` gives none.
  bool get isCandidate {
    if (word.length > maxCreatableTokenLength) return false;
    if (!isValidLabelName(name)) return false;
    bool hasLetter = false;
    for (int i = 0; i < word.length;) {
      int codePoint = _codePointAt(word, i);
      if (_isLetter(codePoint)) {
        hasLetter = true;
        break;
      }
      i += _codePointLength(codePoint);
    }
    if (!hasLetter) return false;
    if (sigil == personSigil && !_isLetter(_codePointAt(word, 0))) return false;
    return true;
  }

  @override
  String toString() => 'HashtagToken($start-$end $sigil$word)';
}

// Returns the tokens of `text` that begin with `sigil`, in order (§6.1).
List<HashtagToken> findHashtags(String text, String sigil) {
  List<HashtagToken> tokens = [];
  if (!text.contains(sigil)) return tokens;
  List<RegExpMatch> links = _linkPattern.allMatches(text).toList();
  int index = text.indexOf(sigil);
  while (index != -1) {
    HashtagToken? token = _tokenAt(text, sigil, index, links);
    if (token != null) {
      tokens.add(token);
      index = text.indexOf(sigil, token.end);
    } else {
      index = text.indexOf(sigil, index + sigil.length);
    }
  }
  return tokens;
}

HashtagToken? _tokenAt(
  String text,
  String sigil,
  int index,
  List<RegExpMatch> links,
) {
  int? before = _codePointBefore(text, index);
  if (before != null &&
      !_isWhitespace(before) &&
      !_sigilLeaders.contains(String.fromCharCode(before))) {
    return null;
  }
  for (RegExpMatch link in links) {
    if (index >= link.start && index < link.end) return null;
  }
  int wordStart = index + sigil.length;
  if (wordStart >= text.length) return null;
  if (!_isLetterOrDigit(_codePointAt(text, wordStart))) return null;
  int end = wordStart;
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
  return HashtagToken(
    start: index,
    end: end,
    sigil: sigil,
    word: text.substring(wordStart, end),
  );
}

// A tag or a person as the matcher and the draft see it. `id` is the key of the row in the
// database.
class HashtagLabel {
  const HashtagLabel({
    required this.id,
    required this.name,
    this.archived = false,
    this.order = 0,
  });

  final String id;
  final String name;
  final bool archived;
  final int order;

  String get key => foldKey(name);

  @override
  String toString() => 'HashtagLabel($id, $name)';
}

// A token that names an existing label. `start` and `end` span the whole match in the text, sigil
// included, which is longer than the token when the name has spaces. `key` is the folded text of
// the span without the sigil, and it is what dismissals store.
class HashtagMatch {
  const HashtagMatch({
    required this.label,
    required this.start,
    required this.end,
    required this.key,
  });

  final HashtagLabel label;
  final int start;
  final int end;
  final String key;
}

int _byOrderThenId(HashtagLabel a, HashtagLabel b) {
  int byOrder = a.order.compareTo(b.order);
  if (byOrder != 0) return byOrder;
  return a.id.compareTo(b.id);
}

// Returns the leading run of letters, marks and digits of `text` from `index`.
String _firstRun(String text, int index) {
  int end = index;
  while (end < text.length) {
    int codePoint = _codePointAt(text, end);
    if (!(_isLetter(codePoint) || _isMark(codePoint) || _isDigit(codePoint))) {
      break;
    }
    end += _codePointLength(codePoint);
  }
  return text.substring(index, end);
}

// Matches tokens against the labels of one kind (§6.2). Build one per change of the label list.
class HashtagMatcher {
  HashtagMatcher(Iterable<HashtagLabel> labels) {
    for (HashtagLabel label in labels) {
      String key = label.key;
      if (key.isEmpty) continue;
      _byKey.putIfAbsent(key, () => []).add(label);
      _byStrippedKey
          .putIfAbsent(foldKeyWithoutDiacritics(label.name), () => [])
          .add(label);
      int firstCodePoint = _codePointAt(key, 0);
      if (_isLetterOrDigit(firstCodePoint)) {
        _byFirstRun.putIfAbsent(_firstRun(key, 0), () => []).add(label);
      }
    }
    for (List<HashtagLabel> group in _byKey.values) {
      group.sort(_byOrderThenId);
    }
    for (List<HashtagLabel> group in _byFirstRun.values) {
      group.sort((a, b) {
        int byLength = b.key.length.compareTo(a.key.length);
        if (byLength != 0) return byLength;
        return _byOrderThenId(a, b);
      });
    }
  }

  final Map<String, List<HashtagLabel>> _byKey = {};
  final Map<String, List<HashtagLabel>> _byStrippedKey = {};
  final Map<String, List<HashtagLabel>> _byFirstRun = {};

  bool get isEmpty => _byKey.isEmpty;

  // Returns the label that `token` names in `text`, or null.
  HashtagMatch? match(String text, HashtagToken token) {
    int after = token.start + token.sigil.length;

    // 1. Names with spaces: the longest key that the text spells, followed by the end of a word.
    List<HashtagLabel>? bucket = _byFirstRun[foldKey(_firstRun(text, after))];
    if (bucket != null) {
      for (HashtagLabel label in bucket) {
        int? end = _spellEnd(text, after, label.key);
        if (end != null && !_continuesWord(text, end)) {
          return HashtagMatch(
            label: label,
            start: token.start,
            end: end,
            key: foldKey(text.substring(after, end)),
          );
        }
      }
    }

    // 2. The single word.
    List<HashtagLabel>? exact = _byKey[token.key];
    if (exact != null) {
      return HashtagMatch(
        label: exact.first,
        start: token.start,
        end: token.end,
        key: token.key,
      );
    }

    // 3. The word without diacritics, only when one label fits.
    List<HashtagLabel>? stripped =
        _byStrippedKey[foldKeyWithoutDiacritics(token.word)];
    if (stripped != null && stripped.length == 1) {
      return HashtagMatch(
        label: stripped.first,
        start: token.start,
        end: token.end,
        key: token.key,
      );
    }
    return null;
  }

  // Returns the index after the text that spells `key` from `index`, or null when it does not. Words
  // of the key are separated by a run of spaces or tabs, or by one `_`, in the text.
  int? _spellEnd(String text, int index, String key) {
    int position = index;
    List<String> words = key.split(' ');
    for (int w = 0; w < words.length; w++) {
      if (w > 0) {
        if (position >= text.length) return null;
        int separator = _codePointAt(text, position);
        if (separator == 0x5F) {
          position += 1;
        } else if (separator == 0x20 ||
            separator == 0x09 ||
            separator == 0xA0) {
          while (position < text.length) {
            int next = _codePointAt(text, position);
            if (next != 0x20 && next != 0x09 && next != 0xA0) break;
            position += 1;
          }
        } else {
          return null;
        }
      }
      String word = words[w];
      StringBuffer folded = StringBuffer();
      while (folded.length < word.length && position < text.length) {
        int codePoint = _codePointAt(text, position);
        folded.write(String.fromCharCode(codePoint).toLowerCase());
        position += _codePointLength(codePoint);
        if (!word.startsWith(folded.toString())) return null;
      }
      if (folded.toString() != word) return null;
    }
    return position;
  }

  // Whether the character at `index` goes on with the word that ends there.
  bool _continuesWord(String text, int index) {
    if (index >= text.length) return false;
    int codePoint = _codePointAt(text, index);
    if (_isWordCharacter(codePoint)) return true;
    if (_wordConnectors.contains(String.fromCharCode(codePoint))) {
      int next = index + _codePointLength(codePoint);
      return next < text.length && _isWordCharacter(_codePointAt(text, next));
    }
    return false;
  }
}

enum HashtagSource { manual, text }

// What a token in the note means right now.
enum HashtagState {
  // It names a label that is selected.
  selected,
  // It names a label that the user unselected on this transaction, and the text stays.
  dismissed,
  // It names an archived label. Nothing is selected until the user taps its chip.
  archived,
  // It names nothing, and a new label can be made from it.
  create,
  // Plain text: a number, a dismissed or over-the-cap word, or a word that cannot be a name.
  plain,
}

// One token of the note with what the draft made of it.
class HashtagHit {
  const HashtagHit({
    required this.token,
    required this.state,
    required this.start,
    required this.end,
    required this.key,
    this.label,
  });

  final HashtagToken token;
  final HashtagState state;

  // The span to draw: the matched span when a label matched, else the token.
  final int start;
  final int end;
  final String key;
  final HashtagLabel? label;
}

// The state of the note after `HashtagDraft.reconcile`.
class HashtagReadout {
  const HashtagReadout(this.hits);

  final List<HashtagHit> hits;

  // The hits that the note offers as chips under it, one per key.
  List<HashtagHit> get createChips => _distinct(HashtagState.create);
  List<HashtagHit> get archivedChips => _distinct(HashtagState.archived);
  List<HashtagHit> get dismissedChips => _distinct(HashtagState.dismissed);

  List<HashtagHit> _distinct(HashtagState state) {
    Set<String> seen = {};
    List<HashtagHit> out = [];
    for (HashtagHit hit in hits) {
      if (hit.state == state && seen.add(hit.key)) out.add(hit);
    }
    return out;
  }
}

// The selection of one kind on one transaction, kept in step with the note (§6.3).
class HashtagDraft {
  HashtagDraft({
    required this.sigil,
    required HashtagMatcher matcher,
    Iterable<String> selectedIds = const [],
    Iterable<String> dismissedKeys = const [],
  }) : _matcher = matcher,
       _dismissed = {...dismissedKeys} {
    for (String id in selectedIds) {
      _selected.add(id);
      _source[id] = HashtagSource.manual;
    }
  }

  final String sigil;
  HashtagMatcher _matcher;
  final List<String> _selected = [];
  final Map<String, HashtagSource> _source = {};
  final Set<String> _dismissed;
  HashtagReadout _readout = const HashtagReadout([]);

  // The selected ids in the order they were selected.
  List<String> get selectedIds => List.unmodifiable(_selected);

  // The folded token keys the user dismissed on this transaction.
  Set<String> get dismissedKeys => Set.unmodifiable(_dismissed);

  HashtagReadout get readout => _readout;

  HashtagSource? sourceOf(String id) => _source[id];

  bool isSelected(String id) => _selected.contains(id);

  // Replaces the matcher after the list of labels changed.
  void updateMatcher(HashtagMatcher matcher) {
    _matcher = matcher;
  }

  // Reads `text`, selects and unselects labels from the tokens, and returns what each token means.
  // The token under `caret` is not applied, so `#k` on the way to `#kfc` selects nothing. With
  // `applyText` false it only reads, which opening a saved transaction uses.
  HashtagReadout reconcile(String text, {int? caret, bool applyText = true}) {
    List<_Resolved> resolved = [];
    for (HashtagToken token in findHashtags(text, sigil)) {
      HashtagMatch? match = _matcher.match(text, token);
      int start = match?.start ?? token.start;
      int end = match?.end ?? token.end;
      bool underCaret = caret != null && caret >= start && caret <= end;
      resolved.add(
        _Resolved(token, match, match?.key ?? token.key, underCaret),
      );
    }

    // A dismissal ends with the text it belongs to.
    _dismissed.retainAll(resolved.map((r) => r.key).toSet());

    Set<String> applied = {};
    Set<String> present = {};
    List<HashtagHit> hits = [];
    for (_Resolved r in resolved) {
      HashtagLabel? label = r.match?.label;
      int start = r.match?.start ?? r.token.start;
      int end = r.match?.end ?? r.token.end;
      HashtagState state;
      if (label != null) {
        present.add(label.id);
        if (_dismissed.contains(r.key)) {
          state = label.archived ? HashtagState.plain : HashtagState.dismissed;
        } else if (_selected.contains(label.id)) {
          state = HashtagState.selected;
          if (!r.underCaret) applied.add(label.id);
        } else if (r.underCaret) {
          state = HashtagState.plain;
        } else if (label.archived) {
          state = HashtagState.archived;
        } else if (applyText && applied.length < maxHashtagsPerNote) {
          _selected.add(label.id);
          _source[label.id] = HashtagSource.text;
          applied.add(label.id);
          state = HashtagState.selected;
        } else {
          state = HashtagState.plain;
        }
      } else if (!r.underCaret &&
          r.token.isCandidate &&
          !_dismissed.contains(r.key)) {
        state = HashtagState.create;
      } else {
        state = HashtagState.plain;
      }
      hits.add(
        HashtagHit(
          token: r.token,
          state: state,
          start: start,
          end: end,
          key: r.key,
          label: label,
        ),
      );
    }

    // A label that the text selected leaves when its words are gone.
    if (applyText) {
      for (String id in List<String>.of(_selected)) {
        if (_source[id] == HashtagSource.text && !present.contains(id)) {
          _selected.remove(id);
          _source.remove(id);
        }
      }
    }
    _readout = HashtagReadout(hits);
    return _readout;
  }

  // Selects `id` by a tap. It overrides a dismissal of the words that name it.
  void select(String id) {
    if (!_selected.contains(id)) _selected.add(id);
    _source[id] = HashtagSource.manual;
    for (HashtagHit hit in _readout.hits) {
      if (hit.label?.id == id) _dismissed.remove(hit.key);
    }
  }

  // Unselects `id` by a tap. When the note has words that name it, they are dismissed so the
  // text does not select it again.
  void unselect(String id) {
    for (HashtagHit hit in _readout.hits) {
      if (hit.label?.id == id && !hit.label!.archived) _dismissed.add(hit.key);
    }
    _selected.remove(id);
    _source.remove(id);
  }

  // Unselects everything, dismissing the words of the note that named a label.
  void clear() {
    for (String id in List<String>.of(_selected)) {
      unselect(id);
    }
  }

  // Selects the label made from the words of a create chip. It leaves the selection with them.
  void selectFromText(String id) {
    select(id);
    _source[id] = HashtagSource.text;
  }

  // Takes `id` out of the selection without dismissing the words that name it.
  void drop(String id) {
    _selected.remove(id);
    _source.remove(id);
  }

  // Dismisses the words of `text` that name the deleted labels `ids`, so they neither offer to create the
  // label again nor select one with a shorter name, as "#road trip" would select "road". `matcher` is
  // the one without those labels, and replaces the old one.
  void dismissDeleted(Set<String> ids, HashtagMatcher matcher, String text) {
    Set<int> starts = {
      for (HashtagHit hit in reconcile(text, applyText: false).hits)
        if (ids.contains(hit.label?.id)) hit.start,
    };
    _matcher = matcher;
    for (HashtagHit hit in reconcile(text, applyText: false).hits) {
      bool offers = hit.label == null
          ? hit.token.isCandidate
          : !_selected.contains(hit.label!.id);
      if (starts.contains(hit.start) && offers) _dismissed.add(hit.key);
    }
  }

  // Dismisses a create chip: the words stay and no label is offered for them.
  void dismissKey(String key) {
    _dismissed.add(key);
  }
}

class _Resolved {
  const _Resolved(this.token, this.match, this.key, this.underCaret);

  final HashtagToken token;
  final HashtagMatch? match;
  final String key;
  final bool underCaret;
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
