import 'package:budget/functions.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('counts calendar days, ignoring the time of day', () {
    expect(
      calendarDayDifference(
          DateTime(2026, 12, 6, 18, 0), DateTime(2026, 12, 14, 7, 0)),
      8,
    );
    expect(
      calendarDayDifference(
          DateTime(2026, 12, 14, 23, 59), DateTime(2026, 12, 14, 0, 1)),
      0,
    );
  });

  test('is negative for a later date', () {
    expect(
      calendarDayDifference(DateTime(2027, 1, 8), DateTime(2026, 12, 14)),
      -25,
    );
  });

  test('is not shifted by a daylight saving change', () {
    // Europe moves clocks forward on the last Sunday of March.
    expect(calendarDayDifference(DateTime(2027, 3, 27), DateTime(2027, 3, 29)),
        2);
    expect(calendarDayDifference(DateTime(2027, 10, 30), DateTime(2027, 11, 1)),
        2);
  });
}
