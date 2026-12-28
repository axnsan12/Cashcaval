import 'dart:typed_data';

import 'package:budget/struct/merchantNames.dart' show foldDiacritics;

// How every search in the app compares a text with what the user typed: without case and diacritics, and
// character by character. "operational" finds "Operațional", and "operațional" finds "Operational". Pure
// Dart, shared by the searches in memory and the SQL functions of `database/searchFunctions.dart`.

// Lower-case letters that `foldDiacritics` leaves alone, listed under the letter each folds to. `foldDiacritics`
// also builds the merchant keys that are stored, so letters that only searches fold belong here. The lists hold
// the letters that Unicode writes as a base letter with combining marks: the rest of the Latin ones, which
// covers Vietnamese, and the modern Greek and Cyrillic ones. The final sigma counts as a sigma.
const Map<String, String> _lettersOfBase = {
  'a': 'ǎǟǡǻȁȃȧḁạảấầẩẫậắằẳẵặ',
  'æ': 'ǣǽ',
  'b': 'ḃḅḇ',
  'c': 'ḉ',
  'd': 'ḋḍḏḑḓ',
  'e': 'ȅȇȩḕḗḙḛḝẹẻẽếềểễệ',
  'f': 'ḟ',
  'g': 'ǧǵḡ',
  'h': 'ȟḣḥḧḩḫẖ',
  'i': 'ǐȉȋḭḯỉị',
  'j': 'ǰ',
  'k': 'ǩḱḳḵ',
  'l': 'ḷḹḻḽ',
  'm': 'ḿṁṃ',
  'n': 'ǹṅṇṉṋ',
  'o': 'ơǒǫǭȍȏȫȭȯȱṍṏṑṓọỏốồổỗộớờởỡợ',
  'ø': 'ǿ',
  'p': 'ṕṗ',
  'r': 'ȑȓṙṛṝṟ',
  's': 'ṡṣṥṧṩẛ',
  't': 'ṫṭṯṱẗ',
  'u': 'ưǔǖǘǚǜȕȗṳṵṷṹṻụủứừửữự',
  'v': 'ṽṿ',
  'w': 'ẁẃẅẇẉẘ',
  'x': 'ẋẍ',
  'y': 'ȳẏẙỳỵỷỹ',
  'z': 'ẑẓẕ',
  'ʒ': 'ǯ',
  'α': 'ά',
  'ε': 'έ',
  'η': 'ή',
  'ι': 'ΐίϊ',
  'ο': 'ό',
  'σ': 'ς',
  'υ': 'ΰϋύ',
  'ω': 'ώ',
  'а': 'ӑӓ',
  'г': 'ѓ',
  'е': 'ѐёӗ',
  'ж': 'ӂӝ',
  'з': 'ӟ',
  'и': 'йѝӣӥ',
  'і': 'ї',
  'к': 'ќ',
  'о': 'ӧ',
  'у': 'ўӯӱӳ',
  'ч': 'ӵ',
  'ы': 'ӹ',
  'э': 'ӭ',
  'ә': 'ӛ',
  'ө': 'ӫ',
};

// The first code unit that `_baseLetters` holds, "ơ".
const int _firstListed = 0x1A1;

final Map<int, int> _baseLetters = {
  for (MapEntry<String, String> entry in _lettersOfBase.entries)
    for (int letter in entry.value.codeUnits) letter: entry.key.codeUnitAt(0),
};

// Returns the text without diacritics and in lower case: "Ședință" gives "sedinta" and "Phở" gives "pho".
String foldForSearch(String text) {
  String lower = text.toLowerCase();
  if (lower.codeUnits.any((unit) => unit >= _firstListed))
    lower = String.fromCharCodes([for (int unit in lower.codeUnits) _baseLetters[unit] ?? unit]);
  return foldDiacritics(lower);
}

// Stands in `_folds` for a code unit that doesn't fold to a single one by itself.
const int _notSingle = 0xFFFF;

// The folded form of each code unit, and 0 for those that `_fold` hasn't been asked for yet.
final Uint16List _folds = Uint16List(0x10000);

// Returns the code unit that a code unit folds to, or `_notSingle`.
int _fold(int unit) {
  int known = _folds[unit];
  if (known != 0) return known;
  // The first half of a character beyond U+FFFF that can be a capital letter. Those of the emoji come after.
  if (unit >= 0xD800 && unit < 0xD83C) return _folds[unit] = _notSingle;
  String folded = foldForSearch(String.fromCharCode(unit));
  return _folds[unit] = folded.length == 1 ? folded.codeUnitAt(0) : _notSingle;
}

bool _isCombiningMark(int unit) => unit >= 0x300 && unit <= 0x36F;

// What the user typed into a search field, ready to be compared with many texts. Spaces around it don't
// count.
class SearchQuery {
  SearchQuery(String typed) : folded = foldForSearch(typed).trim();

  final String folded;

  bool get isEmpty => folded.isEmpty;

  // Returns whether the text holds what the user typed. An empty query matches every text.
  //
  // Folds the text on the way instead of building a folded copy, because a search compares every note of
  // every transaction. A text with a character that this can't fold by itself, such as "ß", which folds to two
  // letters, is folded as a whole.
  bool matches(String? text) {
    if (folded.isEmpty) return true;
    if (text == null) return false;
    final int first = folded.codeUnitAt(0);
    for (int start = 0; start < text.length; start++) {
      int unit = text.codeUnitAt(start);
      if (_isCombiningMark(unit)) continue;
      unit = _fold(unit);
      if (unit == _notSingle) return foldForSearch(text).contains(folded);
      if (unit == first && _matchesRest(text, start + 1)) return true;
    }
    return false;
  }

  // Returns whether the query goes on in the text at `position`, after its first character.
  bool _matchesRest(String text, int position) {
    int matched = 1;
    while (matched < folded.length) {
      if (position >= text.length) return false;
      int unit = text.codeUnitAt(position++);
      if (_isCombiningMark(unit)) continue;
      if (_fold(unit) != folded.codeUnitAt(matched)) return false;
      matched++;
    }
    return true;
  }

  // Returns whether one of the texts holds what the user typed.
  bool matchesAny(Iterable<String?> texts) => isEmpty || texts.any(matches);
}

// Turns a typed amount into the digits of `toStringAsFixed`: "1.204,50" and "1,204.50" both give
// "1204.50". Returns null when the text holds no digits.
String? _searchedAmount(String query) {
  String text = query.replaceAll(RegExp(r'[^0-9.,]'), "");
  if (!text.contains(RegExp(r'[0-9]'))) return null;
  int dot = text.lastIndexOf(".");
  int comma = text.lastIndexOf(",");
  if (dot >= 0 && comma >= 0) {
    String grouping = dot < comma ? "." : ",";
    text = text.replaceAll(grouping, "");
  }
  return text.replaceAll(",", ".");
}

// Returns whether one of `amounts` starts with the number that the user typed.
bool amountMatchesSearch(Iterable<double?> amounts, String query) {
  String? digits = _searchedAmount(query);
  return digits != null &&
      amounts.any((amount) => amount != null && amount.abs().toStringAsFixed(2).startsWith(digits));
}
