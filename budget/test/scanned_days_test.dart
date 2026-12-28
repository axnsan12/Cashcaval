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

  test("holds the day of the latest scan for what was known before it", () {
    DateTime noon = DateTime(2026, 12, 6, 12);
    ScannedDays days = ScannedDays.fromConfig(ScannedDays.none.including([d(4), d(5)], until: noon).toConfig());
    // The moment is kept in UTC, and comes back in the time of the device.
    expect(days.toConfig(), ["2026-12-04/2026-12-05", noon.toUtc().toIso8601String()]);
    expect((days.until, days.until!.isUtc), (noon, false));
    expect(days.contains(d(6)), false);
    expect(days.contains(d(6), knownAt: DateTime(2026, 12, 6, 11, 59)), true);
    expect(days.contains(d(6), knownAt: noon), false);
    expect(days.contains(d(7), knownAt: d(1)), false);
    expect(days.containsAll(d(4), d(6), knownAt: d(1)), true);
    expect(days.containsAll(d(4), d(6)), false);
    // An earlier scan of another device doesn't take it back, and a later one replaces it.
    expect(days.including([], until: d(6)).until, noon);
    expect(days.including([d(6)], until: DateTime(2026, 12, 8, 9)).toConfig(),
        ["2026-12-04/2026-12-06", DateTime(2026, 12, 8, 9).toUtc().toIso8601String()]);
  });

  test("a version that knows ranges only reads the ranges", () {
    // Cashcaval 7.3.0 takes each entry apart at the slash and keeps those with two dates.
    List<String> config = ScannedDays.none.including([d(4)], until: DateTime(2026, 12, 6, 12)).toConfig();
    expect(config.where((e) => e.split("/").length == 2), ["2026-12-04/2026-12-04"]);
  });
}
