import 'package:budget/struct/csvDateFormat.dart';
import 'package:budget/widgets/importCSVDateFormat.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  setUpAll(() async {
    await initializeDateFormatting("en");
    await initializeDateFormatting("ro");
  });

  group('parseCsvDateWithPattern', () {
    test('reads the day first when the pattern says so', () {
      expect(
        parseCsvDateWithPattern("dd/MM/yyyy", "13/12/2026"),
        DateTime(2026, 12, 13),
      );
    });

    test('rejects month 13 instead of rolling over to the next year', () {
      expect(parseCsvDateWithPattern("MM/dd/yyyy", "13/12/2026"), isNull);
      expect(parseCsvDateWithPattern("dd.MM.yyyy", "31.02.2026"), isNull);
    });

    test('rejects patterns that do not describe the value', () {
      expect(parseCsvDateWithPattern("gdd/MM/yyyy", "13/12/2026"), isNull);
      expect(parseCsvDateWithPattern("xx", "13/12/2026"), isNull);
      expect(parseCsvDateWithPattern("", "13/12/2026"), isNull);
      expect(parseCsvDateWithPattern("dd/MM/yyyy", ""), isNull);
      // A date-only pattern does not swallow a time.
      expect(parseCsvDateWithPattern("dd/MM/yyyy", "13/12/2026 09:05"), isNull);
    });

    test('reads times in 24-hour and 12-hour forms', () {
      expect(
        parseCsvDateWithPattern("dd/MM/yyyy HH:mm", "13/12/2026 9:05"),
        DateTime(2026, 12, 13, 9, 5),
      );
      expect(
        parseCsvDateWithPattern("dd/MM/yyyy HH:mm:ss", "13/12/2026 23:59:59"),
        DateTime(2026, 12, 13, 23, 59, 59),
      );
      expect(
        parseCsvDateWithPattern("dd/MM/yyyy h:mm a", "13/12/2026 9:05 pm"),
        DateTime(2026, 12, 13, 21, 5),
      );
    });

    test('reads one-digit fields, two-digit years and extra spaces', () {
      expect(
        parseCsvDateWithPattern("dd/MM/yyyy", " 3/2/2026 "),
        DateTime(2026, 2, 3),
      );
      expect(
        parseCsvDateWithPattern("dd/MM/yy", "13/12/26"),
        DateTime(2026, 12, 13),
      );
      expect(
        parseCsvDateWithPattern("dd/MM/yyyy HH:mm", "13/12/2026   10:00"),
        DateTime(2026, 12, 13, 10),
      );
    });

    test('reads English month names when the app is in another language', () {
      expect(
        parseCsvDateWithPattern("d MMM yyyy", "13 Dec 2026", locale: "ro"),
        DateTime(2026, 12, 13),
      );
    });
  });

  group('guessCsvDateFormat', () {
    test('a day over 12 in any row makes the day come first', () {
      CsvDateFormatGuess? guess = guessCsvDateFormat([
        "01/02/2026",
        "05/03/2026",
        "13/12/2026",
      ]);
      expect(guess?.pattern, "dd/MM/yyyy");
      expect(guess?.ambiguous, isFalse);
    });

    test('a second field over 12 makes the month come first', () {
      CsvDateFormatGuess? guess = guessCsvDateFormat([
        "12/13/2026",
        "01/02/2026",
      ], preferDayFirst: true);
      expect(guess?.pattern, "MM/dd/yyyy");
      expect(guess?.ambiguous, isFalse);
    });

    test('without a deciding value, the preferred order wins', () {
      List<String> values = ["01/02/2026", "03/04/2026"];
      CsvDateFormatGuess? dayFirst = guessCsvDateFormat(
        values,
        preferDayFirst: true,
      );
      CsvDateFormatGuess? monthFirst = guessCsvDateFormat(values);
      expect(dayFirst?.pattern, "dd/MM/yyyy");
      expect(dayFirst?.ambiguous, isTrue);
      expect(monthFirst?.pattern, "MM/dd/yyyy");
      expect(monthFirst?.ambiguous, isTrue);
    });

    test('ISO 8601 needs no pattern', () {
      CsvDateFormatGuess? guess = guessCsvDateFormat([
        "2026-12-13",
        "2026-12-14 10:00:00",
        "2026-12-15T08:30:00Z",
      ]);
      expect(guess, isNotNull);
      expect(guess!.isIso, isTrue);
      expect(guess.ambiguous, isFalse);
    });

    test('finds the separator, the time part and the year length', () {
      expect(
        guessCsvDateFormat(["13.12.2026", "01.01.2026"])?.pattern,
        "dd.MM.yyyy",
      );
      expect(guessCsvDateFormat(["12-13-2026"])?.pattern, "MM-dd-yyyy");
      expect(
        guessCsvDateFormat(["13/12/2026 14:05", "01/01/2026 9:00"])?.pattern,
        "dd/MM/yyyy HH:mm",
      );
      expect(
        guessCsvDateFormat(["13/12/2026 14:05:30"])?.pattern,
        "dd/MM/yyyy HH:mm:ss",
      );
      expect(
        guessCsvDateFormat(["12/13/2026 9:05 PM"])?.pattern,
        "MM/dd/yyyy h:mm a",
      );
      expect(guessCsvDateFormat(["13/12/26"])?.pattern, "dd/MM/yy");
      expect(guessCsvDateFormat(["2026/12/13"])?.pattern, "yyyy/MM/dd");
    });

    test('reads month names', () {
      expect(
        guessCsvDateFormat(["13 Dec 2026", "2 Jan 2027"])?.pattern,
        "d MMM yyyy",
      );
      expect(guessCsvDateFormat(["Dec 13, 2026"])?.pattern, "MMM d, yyyy");
    });

    test('skips blank values and gives up on values that are not dates', () {
      expect(
        guessCsvDateFormat(["", " ", "13/12/2026"])?.pattern,
        "dd/MM/yyyy",
      );
      expect(guessCsvDateFormat(["hello", "world"]), isNull);
      expect(guessCsvDateFormat([]), isNull);
      expect(guessCsvDateFormat(["", ""]), isNull);
    });

    test('with conflicting rows, keeps the pattern that reads the most', () {
      CsvDateFormatGuess? guess = guessCsvDateFormat([
        "13/01/2026",
        "14/01/2026",
        "01/13/2026",
      ]);
      expect(guess?.pattern, "dd/MM/yyyy");
    });
  });

  group('parseCsvDate', () {
    CsvDateFormatGuess dayFirst = CsvDateFormatGuess(pattern: "dd/MM/yyyy");

    test("the user's pattern wins over the guess", () {
      expect(
        parseCsvDate("13/12/2026", userPattern: "MM/dd/yyyy", guess: dayFirst),
        isNull,
      );
      expect(
        parseCsvDate("05/12/2026", userPattern: "MM/dd/yyyy", guess: dayFirst),
        DateTime(2026, 5, 12),
      );
      // An invalid pattern reads nothing, even ISO dates.
      expect(parseCsvDate("2026-12-13", userPattern: "xx"), isNull);
    });

    test('without a pattern, reads ISO, then the guess', () {
      expect(
        parseCsvDate("2026-12-13 10:30:00"),
        DateTime(2026, 12, 13, 10, 30),
      );
      expect(
        parseCsvDate("05/12/2026", guess: dayFirst),
        DateTime(2026, 12, 5),
      );
    });

    test("rows without the guessed time keep the guess's date order", () {
      CsvDateFormatGuess withTime = CsvDateFormatGuess(
        pattern: "dd/MM/yyyy HH:mm",
      );
      expect(
        parseCsvDate("05/12/2026", guess: withTime),
        DateTime(2026, 12, 5),
      );
    });

    test('the common formats never roll a date over', () {
      expect(parseCsvDate("13/12/2026"), DateTime(2026, 12, 13));
      expect(parseCsvDate("31/02/2026"), isNull);
    });
  });

  group('csvDateFormatState', () {
    test(
      'a worked-out pattern is guessed, ISO and a working pattern valid',
      () {
        CsvDateFormatGuess? guess = guessCsvDateFormat(["13/12/2026"]);
        expect(
          csvDateFormatState(
            firstValue: "13/12/2026",
            userPattern: "",
            guess: guess,
          ),
          CsvDateFormatState.guessed,
        );
        expect(
          csvDateFormatState(
            firstValue: "2026-12-13",
            userPattern: "",
            guess: CsvDateFormatGuess(pattern: null),
          ),
          CsvDateFormatState.valid,
        );
        expect(
          csvDateFormatState(
            firstValue: "13/12/2026",
            userPattern: "dd/MM/yyyy",
            guess: guess,
          ),
          CsvDateFormatState.valid,
        );
      },
    );

    test('a pattern that reads nothing, or no pattern at all, is invalid', () {
      expect(
        csvDateFormatState(
          firstValue: "13/12/2026",
          userPattern: "gdd/MM/yyyy",
          guess: guessCsvDateFormat(["13/12/2026"]),
        ),
        CsvDateFormatState.invalid,
      );
      expect(
        csvDateFormatState(firstValue: "soon", userPattern: "", guess: null),
        CsvDateFormatState.invalid,
      );
    });
  });

  test('dotted dates read the day first even where slashes read the month first', () {
    CsvDateFormatGuess? dotted = guessCsvDateFormat(["03.11.2026", "04.11.2026"]);
    expect(dotted?.pattern, "dd.MM.yyyy");
    expect(dotted?.ambiguous, isTrue);
    expect(guessCsvDateFormat(["03/11/2026"])?.pattern, "MM/dd/yyyy");
    expect(
      guessCsvDateFormat(["03/11/2026"], preferDayFirst: true)?.pattern,
      "dd/MM/yyyy",
    );
  });

  group('csvPreferDayFirst', () {
    test('follows the Date Format field order', () {
      expect(csvPreferDayFirst({"dateOrder": 2}, "en"), isTrue);
      expect(csvPreferDayFirst({"dateOrder": 1}, "ro"), isFalse);
    });

    test("otherwise follows the language's numeric dates", () {
      expect(csvPreferDayFirst({"dateOrder": 0}, "en"), isFalse);
      expect(csvPreferDayFirst({"dateOrder": 0}, "ro"), isTrue);
    });
  });

  group('CsvDateFormatController', () {
    test('works the pattern out again when the column changes', () {
      CsvDateFormatController controller = CsvDateFormatController(
        values: ["12/13/2026"],
      );
      expect(controller.guess?.pattern, "MM/dd/yyyy");
      int notified = 0;
      controller.addListener(() => notified++);
      controller.setValues(["", "13/12/2026", "14/12/2026"]);
      expect(controller.guess?.pattern, "dd/MM/yyyy");
      expect(controller.firstValue, "13/12/2026");
      expect(controller.parsedFirstValue, DateTime(2026, 12, 13));
      expect(controller.state, CsvDateFormatState.guessed);
      controller.setUserPattern("MM/dd/yyyy");
      expect(controller.state, CsvDateFormatState.invalid);
      expect(controller.unreadableCount, 2);
      expect(notified, 2);
    });
  });
}
