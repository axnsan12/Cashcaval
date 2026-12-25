import 'package:budget/struct/settingsSearch.dart';
import 'package:flutter_test/flutter_test.dart';

// The matching of the settings search, on invented settings.

const SettingTexts headerHeight = SettingTexts(
  titles: ["Înălțimea antetului", "Header Height"],
  words: ["bara de titlu, compact", "title bar, compact"],
  descriptions: ["Cât de înalt este antetul paginilor"],
  places: ["Temă și stil"],
);

int? rank(String query, [SettingTexts texts = headerHeight]) =>
    rankSetting(query, texts);

void main() {
  test('case and diacritics make no difference, on either side', () {
    expect(rank("inaltimea antetului"), 0);
    expect(rank("ÎNĂLȚIMEA ANTETULUI"), 0);
    // The cedilla letters of older keyboards.
    expect(rank("înălţimea"), 1);
    expect(
      rank("ăntet", const SettingTexts(titles: ["Antet scurt"])),
      1,
    );
  });

  test('diacritics make no difference in the other alphabets', () {
    for ((String, String) language in [
      ("Ngôn ngữ & Định dạng", "ngon ngu dinh dang"),
      ("Γλώσσα", "γλωσσα"),
      ("Валюта счёта", "валюта счета"),
    ]) {
      SettingTexts texts = SettingTexts(titles: [language.$1]);
      expect(rank(language.$2, texts), 0, reason: language.$1);
      expect(
        rank(language.$1, SettingTexts(titles: [language.$2])),
        0,
        reason: language.$1,
      );
    }
  });

  test('words match in any order, and all of them have to', () {
    expect(rank("antet inalt"), 2);
    expect(rank("height header"), 2);
    expect(rank("height footer"), isNull);
  });

  test('the title in the other language matches', () {
    expect(rank("header height"), 0);
    expect(rank("header antetului"), 4);
  });

  test('a title matches inside its words, the other texts at their start', () {
    expect(rank("eight"), 3);
    expect(rank("compact"), 4);
    expect(rank("ompact"), isNull);
    expect(rank("pagin"), 5);
    expect(rank("aginilor"), isNull);
  });

  test('synonyms match, also together with words of the title', () {
    expect(rank("title bar"), 4);
    expect(rank("titlu inaltime"), 4);
  });

  test('a place helps other words, but finds nothing alone', () {
    expect(rank("stil"), isNull);
    expect(rank("stil antet"), 5);
  });

  test('better matches come first', () {
    int of(String title, {String words = ""}) => rankSetting(
      "bar",
      SettingTexts(titles: [title], words: [words]),
    )!;
    List<int> ranks = [
      of("Bar"),
      of("Bar Labels"),
      of("Navigation Bar"),
      of("Toolbar"),
      of("Tabs", words: "bar"),
    ];
    expect(ranks, [0, 1, 2, 3, 4]);
  });

  test('punctuation separates words and an empty search finds nothing', () {
    expect(rank("header-height"), 0);
    expect(rank("  header   height!"), 0);
    expect(rank(""), isNull);
    expect(rank(" - "), isNull);
  });

  test('letters without an ASCII form match too', () {
    const SettingTexts greek = SettingTexts(titles: ["Γλώσσα"]);
    expect(rank("γλώ", greek), 1);
    expect(rank("言語", const SettingTexts(titles: ["言語と形式"])), 1);
  });
}
