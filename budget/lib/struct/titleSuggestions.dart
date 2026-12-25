import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/textSearch.dart';

// Suggestions for the name of a merchant rename rule as the user types it
// (docs/features/merchant-rename-rules.md §4.3, "Name suggestions"). Pure Dart. The index is built
// once from the titles the editor already holds, and each keystroke only filters it.

// Where a suggested name comes from, best first.
enum TitleSuggestionSource {
  // The name a merchant text would show without a rule, offered while the field is empty.
  merchant,
  // The name of an existing rule.
  rule,
  // The title of a Cashcaval transaction.
  transaction,
  // An associated title, which the add-transaction page also suggests.
  associated,
}

// The category a name goes with: the primary key of the main category, and of its subcategory when
// there is one.
typedef TitleCategory = ({String main, String? sub});

// One name to suggest.
class TitleSuggestion {
  const TitleSuggestion({
    required this.title,
    required this.source,
    this.category,
    this.matchStart,
    this.matchLength = 0,
  });

  final String title;
  final TitleSuggestionSource source;
  // The category the name goes with, which the editor fills in when the name is picked. Null when
  // the name has none.
  final TitleCategory? category;
  // Where the typed text occurs in `title`, to show it in bold. Null when it is not shown.
  final int? matchStart;
  final int matchLength;
}

// The folded form two titles are compared in: diacritics removed, lower case, one space between
// words.
String foldTitle(String text) =>
    foldForSearch(text).split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');

class _Entry {
  _Entry(this.folded);

  final String folded;
  // How often each spelling of the title is used by transactions, rules or associated titles.
  final Map<String, int> spellings = {};
  int uses = 0;
  DateTime? lastUsed;
  bool inRule = false;
  bool associated = false;
  TitleCategory? ruleCategory;
  TitleCategory? associatedCategory;
  // How often transactions with this title use each category.
  final Map<TitleCategory, int> transactionCategories = {};

  TitleSuggestionSource get source => inRule
      ? TitleSuggestionSource.rule
      : uses > 0
      ? TitleSuggestionSource.transaction
      : TitleSuggestionSource.associated;

  // The category of the name: the one its rule sets, else the one its transactions use most (the
  // first of equals wins), else the one of its associated title.
  TitleCategory? get category {
    TitleCategory? fromRule = ruleCategory;
    if (fromRule != null) return fromRule;
    TitleCategory? best;
    int bestCount = 0;
    for (MapEntry<TitleCategory, int> entry in transactionCategories.entries) {
      if (entry.value > bestCount) {
        best = entry.key;
        bestCount = entry.value;
      }
    }
    return best ?? associatedCategory;
  }

  // The spelling shown: the one transactions use most, else the first one added.
  String get spelling {
    String best = spellings.keys.first;
    for (MapEntry<String, int> entry in spellings.entries) {
      if (entry.value > spellings[best]!) best = entry.key;
    }
    return best;
  }
}

// Titles that came from merchant text are not names the user chose, so they are never suggested.
bool _looksRaw(String title) => title.contains('*') || containsWebAddress(title);

class TitleSuggestionIndex {
  // Builds the index. `ruleNames` are the names of the existing rules, `titles` the titles of the
  // user's transactions with their dates, and `associatedTitles` the titles the add-transaction page
  // suggests. Titles that differ only in case, diacritics or spacing are one entry. The category
  // inputs say which category a name goes with: `ruleCategories` by rule name, `titleCategories`
  // with one pair for each transaction that has a category, and `associatedCategories` by
  // associated title.
  TitleSuggestionIndex({
    Iterable<String> ruleNames = const [],
    Iterable<(String, DateTime?)> titles = const [],
    Iterable<String> associatedTitles = const [],
    Map<String, TitleCategory> ruleCategories = const {},
    Iterable<(String, TitleCategory)> titleCategories = const [],
    Map<String, TitleCategory> associatedCategories = const {},
  }) {
    _Entry? entryOf(String raw) {
      String title = raw.trim();
      if (title.isEmpty || _looksRaw(title)) return null;
      String folded = foldTitle(title);
      return _entries.putIfAbsent(folded, () => _Entry(folded));
    }

    for (String name in ruleNames) {
      _Entry? entry = entryOf(name);
      if (entry == null) continue;
      entry.inRule = true;
      entry.ruleCategory ??= ruleCategories[name];
      entry.spellings.putIfAbsent(name.trim(), () => 0);
    }
    for ((String, DateTime?) title in titles) {
      _Entry? entry = entryOf(title.$1);
      if (entry == null) continue;
      entry.uses++;
      entry.spellings.update(title.$1.trim(), (n) => n + 1, ifAbsent: () => 1);
      DateTime? date = title.$2;
      if (date != null && (entry.lastUsed == null || date.isAfter(entry.lastUsed!))) {
        entry.lastUsed = date;
      }
    }
    for (String title in associatedTitles) {
      _Entry? entry = entryOf(title);
      if (entry == null) continue;
      entry.associated = true;
      entry.associatedCategory ??= associatedCategories[title];
      entry.spellings.putIfAbsent(title.trim(), () => 0);
    }
    for ((String, TitleCategory) title in titleCategories) {
      _Entry? entry = _entryOf(title.$1);
      entry?.transactionCategories.update(title.$2, (n) => n + 1, ifAbsent: () => 1);
    }
  }

  // Returns the entry of a title that was added, or null.
  _Entry? _entryOf(String raw) {
    String title = raw.trim();
    return title.isEmpty ? null : _entries[foldTitle(title)];
  }

  final Map<String, _Entry> _entries = {};

  int get length => _entries.length;

  // Returns up to `limit` names for what the user typed. A name matches when it holds the typed
  // text, ignoring case and diacritics. Names that start with it come before names that only
  // contain it. Within each, the names of rules come first, then the titles of transactions (most
  // used, then most recent), then associated titles, and then alphabetical order. A name equal to
  // the typed text is left out. With nothing typed, the suggestions are `merchantNames`.
  List<TitleSuggestion> suggest(
    String typed, {
    int limit = 6,
    Iterable<String> merchantNames = const [],
  }) {
    String query = foldTitle(typed);
    if (query.isEmpty) {
      Set<String> seen = {};
      return [
        for (String name in merchantNames)
          if (name.trim().isNotEmpty && seen.add(foldTitle(name)))
            TitleSuggestion(title: name.trim(), source: TitleSuggestionSource.merchant),
      ].take(limit).toList();
    }
    String exact = typed.trim();
    List<(int, _Entry)> matches = [];
    for (_Entry entry in _entries.values) {
      int at = entry.folded.indexOf(query);
      if (at < 0) continue;
      if (entry.spelling == exact) continue;
      matches.add((at == 0 ? 0 : 1, entry));
    }
    matches.sort((a, b) {
      if (a.$1 != b.$1) return a.$1.compareTo(b.$1);
      _Entry x = a.$2;
      _Entry y = b.$2;
      int c = x.source.index.compareTo(y.source.index);
      if (c != 0) return c;
      c = y.uses.compareTo(x.uses);
      if (c != 0) return c;
      DateTime? xd = x.lastUsed;
      DateTime? yd = y.lastUsed;
      if (xd != null && yd != null && xd != yd) return yd.compareTo(xd);
      if ((xd == null) != (yd == null)) return xd == null ? 1 : -1;
      return x.folded.compareTo(y.folded);
    });
    return [for ((int, _Entry) match in matches.take(limit)) _suggestion(match.$2, typed)];
  }

  // Builds the suggestion of an entry, with the span to show in bold when the folded text lines up
  // with the shown one.
  TitleSuggestion _suggestion(_Entry entry, String typed) {
    String title = entry.spelling;
    String folded = foldForSearch(title);
    String query = foldForSearch(typed.trim());
    int at = folded.length == title.length ? folded.indexOf(query) : -1;
    return TitleSuggestion(
      title: title,
      source: entry.source,
      category: entry.category,
      matchStart: at < 0 ? null : at,
      matchLength: at < 0 ? 0 : query.length,
    );
  }
}
