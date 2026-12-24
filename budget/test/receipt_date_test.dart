import 'package:budget/struct/receiptDate.dart';
import 'package:flutter_test/flutter_test.dart';

// The purchase date of a scanned receipt, on Thursday, 24 December 2026.
void main() {
  DateTime now = DateTime(2026, 12, 24, 22, 41);

  DateTime likely(DateTime read, String? printed, {bool dayFirst = true}) =>
      likelyReceiptDate(read, printed: printed, dayFirst: dayFirst, now: now);

  test("lists the readings of a printed date, the user's order first", () {
    expect(receiptDateReadings("DATA: 11/12/26", dayFirst: true),
        [DateTime(2026, 12, 11), DateTime(2026, 11, 12), DateTime(2011, 12, 26)]);
    expect(receiptDateReadings("11/12/26", dayFirst: false),
        [DateTime(2026, 11, 12), DateTime(2026, 12, 11), DateTime(2011, 12, 26)]);
    expect(receiptDateReadings("26.12.19.", dayFirst: true), [DateTime(2019, 12, 26), DateTime(2026, 12, 19)]);
    // Four digits can only be the year.
    expect(receiptDateReadings("26.12.2023", dayFirst: true), [DateTime(2023, 12, 26)]);
    expect(receiptDateReadings("2023-12-26", dayFirst: true), [DateTime(2023, 12, 26)]);
    expect(receiptDateReadings("31. 12. 2026", dayFirst: true), [DateTime(2026, 12, 31)]);
    // The time isn't a part of the date, and a month's name leaves no digits to swap.
    expect(receiptDateReadings("23.12 14:02", dayFirst: true), isEmpty);
    expect(receiptDateReadings("23 12 14:02", dayFirst: true), isEmpty);
    expect(receiptDateReadings("23 Dec 2023", dayFirst: true), isEmpty);
  });

  test("a date that can't be right gives way to a recent reading of the same digits", () {
    // Year first, read as day first, and the other way around.
    expect(likely(DateTime(2019, 12, 26), "26.12.19."), DateTime(2026, 12, 19));
    expect(likely(DateTime(2023, 12, 26), "23/12/26"), DateTime(2026, 12, 23));
    // A day and a year that are one apart move the date by a year, less a day.
    expect(
        likelyReceiptDate(DateTime(2025, 12, 26),
            printed: "26.12.25", dayFirst: true, now: DateTime(2026, 12, 25, 9)),
        DateTime(2026, 12, 25));
    // A date in the future: the shop writes the month first.
    expect(
        likelyReceiptDate(DateTime(2026, 12, 11),
            printed: "11/12/26", dayFirst: true, now: DateTime(2026, 11, 20)),
        DateTime(2026, 11, 12));
    // Of two recent readings, the one in the user's order wins.
    DateTime misread = DateTime(2011, 12, 26);
    expect(
        likelyReceiptDate(misread, printed: "11/12/26", dayFirst: true, now: DateTime(2026, 12, 12)),
        DateTime(2026, 12, 11));
    expect(
        likelyReceiptDate(misread, printed: "11/12/26", dayFirst: false, now: DateTime(2026, 12, 12)),
        DateTime(2026, 11, 12));
  });

  test("without the printed text, the digits of the date are read again", () {
    expect(likely(DateTime(2019, 12, 26), null), DateTime(2026, 12, 19));
    expect(likely(DateTime(2023, 12, 26), null, dayFirst: false), DateTime(2026, 12, 23));
    expect(likely(DateTime(2020, 12, 8), null), DateTime(2020, 12, 8));
  });

  test("an old receipt and a likely date stay as they are", () {
    // The year is printed in full.
    expect(likely(DateTime(2023, 12, 26), "26.12.2023"), DateTime(2023, 12, 26));
    expect(likely(DateTime(2023, 12, 26), "26 decembrie 2023"), DateTime(2023, 12, 26));
    // No reading is recent.
    expect(likely(DateTime(2019, 3, 14), "14/03/19"), DateTime(2019, 3, 14));
    expect(likely(DateTime(2022, 11, 3), "03.11.22"), DateTime(2022, 11, 3));
    // Months ago is old, but not wrong.
    expect(likely(DateTime(2026, 3, 12), "12/03/26"), DateTime(2026, 3, 12));
    expect(likely(DateTime(2026, 12, 11), "11/12/26"), DateTime(2026, 12, 11));
    expect(likely(DateTime(2026, 12, 24), "24.12.26"), DateTime(2026, 12, 24));
    // A future date without a better reading.
    expect(likely(DateTime(2027, 1, 5), "05.01.2027"), DateTime(2027, 1, 5));
  });
}
