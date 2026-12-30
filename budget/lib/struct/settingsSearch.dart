import 'package:budget/struct/textSearch.dart';

// Matching of the settings search. Pure Dart: the texts of a setting come from the caller.

/// The texts that a search compares for one setting.
class SettingTexts {
  const SettingTexts({
    required this.titles,
    this.words = const [],
    this.descriptions = const [],
    this.places = const [],
  });

  /// The title as the app shows it, then the English one.
  final List<String> titles;

  /// Other words for the setting.
  final List<String> words;
  final List<String> descriptions;

  /// The titles of the pages and pop-ups that lead to the setting.
  final List<String> places;
}

final RegExp _separators = RegExp(r"[^\p{L}\p{M}\p{N}]+", unicode: true);

/// Returns [text] without case and diacritics, with one space between words.
String settingsSearchText(String text) =>
    foldForSearch(text).replaceAll(_separators, " ").trim();

// The settings' own texts as [settingsSearchText] returns them. Every letter of
// a search compares all of them again.
final Map<String, String> _knownTexts = {};

String _knownText(String text) => _knownTexts[text] ??= settingsSearchText(text);

/// Returns how well a setting matches [query], 0 being the best, or null when
/// it doesn't match.
///
/// Every word of the query has to match, in any order. A title matches
/// anywhere in its words, the other texts only at the start of a word. The
/// places alone don't match, or the name of a page would find all of its
/// settings.
int? rankSetting(String query, SettingTexts texts) {
  String needle = settingsSearchText(query);
  if (needle.isEmpty) return null;
  List<String> needles = needle.split(" ");
  List<String> titles = [for (String t in texts.titles) _knownText(t)];
  String starts(List<String> parts) =>
      [for (String part in parts) " " + _knownText(part)].join();
  String words = starts(texts.words);
  String descriptions = starts(texts.descriptions);
  String places = starts(texts.places);

  bool inTitles(String word) => titles.any((title) => title.contains(word));
  bool inWords(String word) => words.contains(" " + word);
  bool inDescriptions(String word) => descriptions.contains(" " + word);

  if (titles.contains(needle)) return 0;
  if (titles.any((title) => title.startsWith(needle))) return 1;
  if (titles.any((title) => needles.every((" " + title).contains))) {
    return titles.any(
          (title) => needles.every((word) => (" " + title).contains(" " + word)),
        )
        ? 2
        : 3;
  }
  if (needles.every((word) => inTitles(word) || inWords(word))) return 4;
  bool inOwnTexts(String word) =>
      inTitles(word) || inWords(word) || inDescriptions(word);
  if (needles.any(inOwnTexts) &&
      needles.every(
        (word) => inOwnTexts(word) || places.contains(" " + word),
      )) {
    return 5;
  }
  return null;
}
