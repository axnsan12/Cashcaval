import 'package:budget/struct/external/printedDates.dart';
import 'package:budget/struct/ai/digitMask.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/scan_fixtures.dart' show testDateWords;

// The dates of a text as banks print them: the order of day and month, the masked dates that go to
// Gemini, and the dates of a later document. Every text is invented.
void main() {
  group("the order of a numeric date", () {
    String? certain(List<String> texts) => PrintedDateOrder.of(texts).certainFormat(texts.first);
    String? likely(List<String> texts) => PrintedDateOrder.of(texts).likelyFormat(texts.first);

    test("is certain when a number above 12 leaves one format", () {
      expect(certain(["05.11.2026  SHOP", "28.11.2026  SHOP"]), "dd.MM.yyyy");
      expect(certain(["07/05/2026  SHOP", "07/14/2026  SHOP"]), "MM/dd/yyyy");
      expect(certain(["9/5/2026  SHOP", "9/15/2026  SHOP"]), "MM/dd/yyyy");
    });

    test("is likely when one format puts the dates close together", () {
      List<String> american = ["09/02/26  A", "09/04/26  B", "09/12/26  C"];
      expect(certain(american), isNull);
      expect(likely(american), "MM/dd/yy");
      List<String> european = ["02/09/26  A", "04/09/26  B", "12/09/26  C"];
      expect(likely(european), "dd/MM/yy");
    });

    test("stays open for one date, and for dates that contradict each other", () {
      expect(likely(["05/06/2026  SHOP"]), isNull);
      expect(likely(["28.11.2026", "11.28.2026"]), isNull);
      expect(likely(["14 Jul 2026  SHOP"]), isNull);
    });

    test("is read for each separator and length of year on its own", () {
      PrintedDateOrder order = PrintedDateOrder.of(["Period 01.11.2026 - 30.11.2026", "05/11/26 SHOP", "28/11/26 SHOP"]);
      expect(order.certainFormat("05/11/26"), "dd/MM/yy");
      expect(order.certainFormat("02.11.2026"), "dd.MM.yyyy");
      expect(order.certainFormat("02-11-2026"), isNull);
    });
  });

  group("masked dates", () {
    String mask(String text, {List<String> others = const [], int seed = 3}) =>
        DigitMask(words: testDateWords, seed: seed, texts: [text, ...others]).apply(text);

    test("are other real days of the same month, in the same format", () {
      for (int seed = 0; seed < 40; seed++) {
        for (var (String text, RegExp shape, int day) in [
          ("13.12.2026", RegExp(r"^(\d\d)\.12\.2026$"), 13),
          ("2026-12-05", RegExp(r"^2026-12-(\d\d)$"), 5),
          ("31 decembrie 2026", RegExp(r"^(\d\d) decembrie 2026$"), 31),
          ("5 Dec", RegExp(r"^(\d) Dec$"), 5),
          ("Dec 31, 2026", RegExp(r"^Dec (\d\d), 2026$"), 31),
          ("12 août 2026", RegExp(r"^(\d\d) août 2026$"), 12),
        ]) {
          String masked = mask(text, seed: seed);
          RegExpMatch? m = shape.firstMatch(masked);
          expect(m, isNotNull, reason: "$text became $masked");
          expect(int.parse(m![1]!), allOf(isNot(day), inInclusiveRange(1, 28)), reason: "$text became $masked");
        }
      }
    });

    test("keep a day above 12, which shows the order of day and month", () {
      for (int seed = 0; seed < 40; seed++) {
        String masked = mask("07/14/2026", seed: seed);
        expect(masked, startsWith("07/"));
        expect(int.parse(masked.substring(3, 5)), greaterThan(12));
      }
    });

    test("have the same replacement in every text of a request", () {
      DigitMask digits = DigitMask(words: testDateWords, seed: 9, texts: ["05.11.2026", "28.11.2026"]);
      expect(digits.apply("05.11.2026  SHOP", salt: 1).substring(0, 10), digits.apply("from 05.11.2026", salt: 2).substring(5));
    });

    test("stay open when the real ones are", () {
      for (int seed = 0; seed < 40; seed++) {
        List<int> parts = mask("05/06/2026", seed: seed).split("/").map(int.parse).toList();
        expect(parts[0], allOf(isNot(5), inInclusiveRange(1, 12)));
        expect(parts[1], allOf(isNot(6), inInclusiveRange(1, 12)));
        expect(parts[2], 2026);
      }
    });

    test("have real times next to them", () {
      for (int seed = 0; seed < 40; seed++) {
        String masked = mask("13.12.2026 18:09", seed: seed);
        List<int> time = masked.substring(11).split(":").map(int.parse).toList();
        expect(time[0], allOf(isNot(18), inInclusiveRange(10, 23)));
        expect(time[1], allOf(isNot(9), inInclusiveRange(0, 59)));
      }
    });

    test("leave amounts, card numbers and versions to the digit mask", () {
      for (String text in ["1.204,50", "12.50", "4417 1234 5678 9012", "31/2026", "1.14.2.3", "45.13.2026"]) {
        String masked = mask(text);
        for (int i = 0; i < text.length; i++) {
          bool digit = RegExp(r"\d").hasMatch(text[i]);
          expect(masked[i], digit ? isNot(text[i]) : text[i], reason: "$text became $masked");
        }
      }
    });
  });

  test("later dates are a month and a year on", () {
    PrintedDateOrder order = PrintedDateOrder.of(["28.11.2026", "05/06/2026"]);
    expect(withLaterDates("28.11.2026  SHOP 24  -1.204,50", order, testDateWords), "28.12.2027  SHOP 24  -1.204,50");
    expect(withLaterDates("31 decembrie 2026", order, testDateWords), "28 ianuarie 2027");
    expect(withLaterDates("5 Dec", order, testDateWords), "5 Jan");
    expect(withLaterDates("2026-12-05", order, testDateWords), "2027-01-05");
    expect(withLaterDates("no date 12.50", order, testDateWords), "no date 12.50");
    Set<String> later = inLaterMonths("-9.50 RON, 13 dec. 2026", order, testDateWords).toSet();
    expect(later, containsAll(["-9.50 RON, 13 jan. 2027", "-9.50 RON, 13 ian. 2027", "-9.50 RON, 13 may 2027"]));
    expect(later, containsAll(["-9.50 RON, 13 mai 2027", "-9.50 RON, 13 sept. 2027", "-9.50 RON, 13 dec. 2027"]));
    expect(inLaterMonths("05.12.2026", order, testDateWords).toSet(), hasLength(12));
  });

  test("a year or a date changes from one document to the next", () {
    for (String text in ["Statement 2026", "31.10.2026", "13 dec", "Period 1 June 2026"]) {
      expect(holdsPrintedDate(text, testDateWords), isTrue, reason: text);
    }
    for (String text in ["Bank365", "Banca Delta 24", "Total credit", "Amount (USD)"]) {
      expect(holdsPrintedDate(text, testDateWords), isFalse, reason: text);
    }
  });
}
