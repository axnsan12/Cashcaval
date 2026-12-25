import 'package:budget/struct/external/scannedDays.dart';
import 'package:flutter_test/flutter_test.dart';

// The days that the scans of a source read in full (docs/features/external-accounts.md §7.2.1).
void main() {
  DateTime d(int day) => DateTime(2026, 12, day);

  test("days that touch or overlap make one range", () {
    ScannedDays days = ScannedDays.none.including([d(3), d(4), d(5)]);
    expect(days.toConfig(), ["2026-12-03/2026-12-05"]);
    days = days.including([d(9), d(8)]);
    expect(days.toConfig(), ["2026-12-03/2026-12-05", "2026-12-08/2026-12-09"]);
    days = days.including([d(6), d(7), d(8)]);
    expect(days.toConfig(), ["2026-12-03/2026-12-09"]);
    expect(days.including([d(4)]).toConfig(), days.toConfig());
  });

  test("holds a day whatever its time, and a stretch only when it has every day", () {
    ScannedDays days = ScannedDays.none.including([d(3), d(4), d(6)]);
    expect(days.contains(DateTime(2026, 12, 4, 23, 59)), true);
    expect(days.contains(d(5)), false);
    expect(days.containsAll(d(3), DateTime(2026, 12, 4, 18)), true);
    expect(days.containsAll(d(3), d(6)), false);
    expect(ScannedDays.none.contains(d(3)), false);
  });

  test("comes back from the config, across a month and a change of the clock", () {
    Set<DateTime> march = {for (int i = 25; i < 40; i++) DateTime(2026, 3, i)};
    ScannedDays days = ScannedDays.fromConfig(ScannedDays.none.including(march).toConfig());
    expect(days.toConfig(), ["2026-03-25/2026-04-08"]);
    expect(march.every(days.contains), true);
  });

  test("leaves out what is no range, and the oldest of too many", () {
    expect(ScannedDays.fromConfig(null).isEmpty, true);
    expect(ScannedDays.fromConfig("2026-12-03/2026-12-05").isEmpty, true);
    expect(ScannedDays.fromConfig(["x", 3, "2026-12-03", "2026-12-03/2026-12-05"]).toConfig(), ["2026-12-03/2026-12-05"]);
    ScannedDays many = ScannedDays.none.including([for (int i = 0; i < 80; i++) DateTime(2026, 1, 1 + 2 * i)]);
    expect(many.toConfig(), hasLength(60));
    expect(many.contains(DateTime(2026, 1, 1 + 2 * 79)), true);
    expect(many.contains(DateTime(2026, 1, 1)), false);
  });
}
