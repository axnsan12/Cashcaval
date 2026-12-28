import 'package:budget/struct/csvDateFormat.dart';
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/printedDates.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanFields.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/statementTextTemplate.dart';
import 'package:budget/struct/languageMap.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';

// The words for dates in every language of the app (dateWords.dart), and the readers that take the languages
// of one scan or one statement.
void main() {
  setUpAll(() => initializeDateFormatting());
  DateTime today = DateTime(2026, 12, 14);
  DateTime? read(String text, List<String> languages, {bool wholeText = true}) =>
      readScanDate(text, today, DateWords.of(languages), wholeText: wholeText)?.date;

  test("every language of the settings has its words", () {
    expect(dateWordLists.keys.toSet(), supportedLocales.keys.toSet());
    for (MapEntry<String, DateWordList> e in dateWordLists.entries) {
      expect((e.value.months.length, e.value.weekdays.length), (12, 7), reason: e.key);
    }
  });

  // The app writes dates with intl, so a date in the usual forms of each language has to be read back.
  test("reads each day as its language writes it, in full and short", () {
    const Map<String, String> locales = {"zh_Hant": "zh_TW", "zh": "zh"};
    // Their dates are in other digits.
    const Set<String> otherDigits = {"ar", "bn", "fa", "mr"};
    List<String> missed = [];
    for (String language in dateWordLists.keys) {
      String locale = locales[language] ?? language;
      for (int month = 1; month <= 12; month++) {
        DateTime day = DateTime(2025, month, 21);
        for (DateFormat format in [
          DateFormat.yMMMMd(locale),
          DateFormat.MMMMd(locale),
          if (!otherDigits.contains(language)) DateFormat("d MMM y", locale),
          DateFormat("d MMM", locale),
        ]) {
          format.useNativeDigits = false;
          String text = format.format(day);
          DateTime? found = read(text, [language, "en"]);
          if (found?.month != month || found?.day != 21) missed.add("$language: $text -> $found");
        }
      }
    }
    expect(missed, isEmpty);
  });

  test("reads the forms that banks print", () {
    for (var (String text, String language, DateTime day) in [
      ("21 IAN", "ro", DateTime(2026, 1, 21)),
      ("21 Dez.", "de", DateTime(2025, 12, 21)),
      ("Mi., 3. Dez. 2025", "de", DateTime(2025, 12, 3)),
      ("21. Jänner 2026", "de", DateTime(2026, 1, 21)),
      ("1er janvier 2026", "fr", DateTime(2026, 1, 1)),
      ("21 AOUT", "fr", DateTime(2026, 8, 21)),
      ("21 de diciembre de 2025", "es", DateTime(2025, 12, 21)),
      ("12 mar", "es", DateTime(2026, 3, 12)),
      ("mar 12 ene", "es", DateTime(2026, 1, 12)),
      ("21-dic-2025", "it", DateTime(2025, 12, 21)),
      ("21 KASIM 2025", "tr", DateTime(2025, 11, 21)),
      ("21 grudnia 2025", "pl", DateTime(2025, 12, 21)),
      ("21 ΔΕΚ 2025", "el", DateTime(2025, 12, 21)),
      ("21 ΙΑΝΟΥΑΡΙΟΥ", "el", DateTime(2026, 1, 21)),
      ("21 декабря 2025 г.", "ru", DateTime(2025, 12, 21)),
      ("2025. dec. 21.", "hu", DateTime(2025, 12, 21)),
      ("2025年12月21日", "ja", DateTime(2025, 12, 21)),
      ("12월 21일", "ko", DateTime(2025, 12, 21)),
      ("21 בדצמבר 2025", "he", DateTime(2025, 12, 21)),
      ("21 thg 12, 2025", "vi", DateTime(2025, 12, 21)),
      ("21. decembar 2025", "sr", DateTime(2025, 12, 21)),
      ("Heute", "de", today),
      ("Ayer", "es", DateTime(2026, 12, 13)),
      ("Vorgestern", "de", DateTime(2026, 12, 12)),
      ("Donnerstag", "de", DateTime(2026, 12, 10)),
    ]) {
      expect(read(text, [language]), day, reason: "$text ($language)");
    }
  });

  test("reads only the languages that were picked", () {
    expect(read("21 Dez", ["ro", "en"]), isNull);
    expect(read("21 Ian", ["de", "en"]), isNull);
    expect(read("21 Dez", ["ro", "de"]), DateTime(2025, 12, 21));
    expect(read("Heute", ["en"]), isNull);
    expect(read("21 Dec", const []), isNull);
    // One or two letters are no weekday, such as the first letter of a shop.
    expect(read("P", ["hu"]), isNull);
    expect(read("So", ["de"]), isNull);
    // A date next to a word of any script is no whole date.
    expect(read("21 дек Магазин", ["ru"]), isNull);
    expect(read("21 дек Магазин", ["ru"], wholeText: false), DateTime(2025, 12, 21));
  });

  test("a scan reads a date in two texts in its languages, with a month that is also a weekday", () {
    ScanRow row(List<String> texts, List<String> languages) => const GenericScanRowReader()
        .readRow(texts, ScanContext(today: today, words: DateWords.of(languages), accountCurrency: "eur"));
    ScanRow german = row(["21", "DEZ", "Bäckerei Luna", "-3,00 EUR"], ["de", "en"]);
    expect((german.date, german.fields!.merchant), (DateTime(2025, 12, 21), "Bäckerei Luna"));
    ScanRow spanish = row(["12", "MAR", "Bar Sol", "-3,00 EUR"], ["es", "en"]);
    expect((spanish.date, spanish.fields!.merchant), (DateTime(2026, 3, 12), "Bar Sol"));
    expect(row(["21", "DEZ", "Bäckerei Luna", "-3,00 EUR"], ["en"]).date, isNull);
    expect(row(["DEZEMBER 2025", "-120,00 EUR"], ["de"]).kind, ScanRowKind.noise);
  });

  test("the app's language and English are always in the default", () {
    expect(defaultDateLanguages("ro"), ["ro", "en"]);
    expect(defaultDateLanguages("en"), ["en"]);
    expect(defaultDateLanguages("de_AT"), ["de", "en"]);
    expect(defaultDateLanguages("pt_PT"), ["pt_PT", "en"]);
    expect(defaultDateLanguages("pt_BR"), ["pt", "en"]);
    expect(defaultDateLanguages("zh_Hant"), ["zh_Hant", "en"]);
    expect(defaultDateLanguages("zh_Hans"), ["zh", "en"]);
    expect(defaultDateLanguages("nb"), ["no", "en"]);
    expect(defaultDateLanguages("xx"), ["en"]);
    expect(defaultDateLanguages(null), ["en"]);
  });

  test("the default also has the languages of the phone and of its country", () {
    expect(defaultDateLanguages("en", phoneLocales: ["en_RO"]), ["en", "ro"]);
    expect(defaultDateLanguages("ro", phoneLocales: ["ro_RO", "en_US"]), ["ro", "en"]);
    expect(defaultDateLanguages("en", phoneLocales: ["en_US", "pl_PL"]), ["en", "pl"]);
    expect(defaultDateLanguages("en", phoneLocales: ["de_CH"]), ["en", "de", "fr", "it"]);
    expect(defaultDateLanguages("en", phoneLocales: ["zh_Hant_TW"]), ["en", "zh_Hant"]);
    expect(defaultDateLanguages("en", phoneLocales: ["en_GB", "xx_XX", "en"]), ["en"]);
  });

  test("the default also has the languages of the countries of the accounts' currencies", () {
    expect(defaultDateLanguages("en", phoneLocales: ["en_GB"], currencies: ["ron", "eur", "usd"]), ["en", "ro"]);
    expect(defaultDateLanguages("en", currencies: ["chf", "pln", "gbp"]), ["en", "fr", "de", "it", "pl"]);
    expect(defaultDateLanguages("en", currencies: ["usdt", "x", ""]), ["en"]);
  });

  test("names the language of days that aren't read", () {
    DateWords english = DateWords.of(const ["en"]);
    expect(languagesOfUnreadDays(["28 NOI  Book Corner", "27 noi. Bakery", "1 DEC Cafe Luna"], english), ["ro"]);
    // Portuguese has "Dez" too, but not "Mrz".
    expect(languagesOfUnreadDays(["3. Dez. 2026", "2. Dez. 2026", "28. Mrz 2026"], english), ["de"]);
    expect(languagesOfUnreadDays(["3 Dez"], english), containsAll(["de", "pt", "pt_PT"]));
    expect(languagesOfUnreadDays(["Kontoauszug Dezember 2026", "3 Dez"], english), ["de"]);
    expect(languagesOfUnreadDays(["28 NOI Book Corner"], DateWords.of(const ["en", "ro"])), isEmpty);
    // A street named after a day, on a statement whose dates were read.
    expect(languagesOfUnreadDays(["05.12.2026 Bakery", "Str. 1 Mai 23, Cluj"], english), isEmpty);
    expect(languagesOfUnreadDays(["Total 140,25 RON", "Sold final 12", "IBAN RO49 AAAA"], english), isEmpty);
  });

  test("a table's dates are read in the picked languages, however the month is written", () {
    DateWords german = DateWords.of(const ["de"]);
    List<String> values = ["3. Dez. 2025", "14 Dezember 2025", "21-Mrz-2025", "Mo, 1. Sept. 2025"];
    for (String value in values) {
      expect(guessCsvDateFormat([value], locale: "ro"), isNull, reason: value);
      CsvDateFormatGuess? guess = guessCsvDateFormat([value], locale: "ro", words: german);
      expect(guess, isNotNull, reason: value);
      expect(parseCsvDate(value, guess: guess, locale: "ro", words: german)?.year, 2025, reason: value);
    }
    expect(parseCsvDateWithPattern("dd MMM yyyy", "21 Mrz 2025", words: german), DateTime(2025, 3, 21));
    expect(parseCsvDateWithPattern("dd MMM yyyy", "21 Mrz 2025"), isNull);
    expect(parseCsvDateWithPattern("dd/MM/yyyy", "21/03/2025", words: german), DateTime(2025, 3, 21));
  });

  test("a PDF template reads the months of its languages and keeps them", () {
    DateWords polish = DateWords.of(const ["pl", "en"]);
    expect(parseTemplateDate("21 grudnia 2025", "dd MMM yyyy", polish), DateTime(2025, 12, 21));
    expect(parseTemplateDate("21 paź 2025", "dd MMM yyyy", polish), DateTime(2025, 10, 21));
    expect(parseTemplateDate("21 grudnia 2025", "dd MMM yyyy", DateWords.of(const ["en"])), isNull);
    StatementTextTemplate template = StatementTextTemplate(
      issuer: "Meridian",
      recognise: const ["Meridian"],
      rowPattern: r"^(?<date>\d+ \S+ \d{4}) (?<description>.+) (?<amount>-?[\d.,]+)$",
      dateFormat: "dd MMM yyyy",
      languages: const ["pl"],
    );
    expect(StatementTextTemplate.fromJson(template.toJson()).languages, ["pl"]);
    expect(template.copyWith(decimalSeparator: ",").languages, ["pl"]);
  });

  test("masked and later dates keep the language of the text", () {
    DateWords words = DateWords.of(const ["de", "en"]);
    PrintedDateOrder order = PrintedDateOrder.of(const []);
    expect(withLaterDates("21 Dez Bäckerei", order, words), "21 Jan Bäckerei");
    expect(withLaterDates("21 MÄRZ 2025", order, words), "21 APRIL 2026");
    expect(inLaterMonths("21 Dez", order, words).toSet(), containsAll(["21 Jan", "21 Mai", "21 Okt"]));
    expect(holdsPrintedDate("Stand 21. Dezember", words), isTrue);
    expect(holdsPrintedDate("Stand 21 Dez", DateWords.of(const ["en"])), isFalse);
  });
}
