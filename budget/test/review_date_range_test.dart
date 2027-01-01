import 'package:budget/widgets/externalMatchCard.dart' show reviewDateRange;
import 'package:flutter_test/flutter_test.dart';

// The days in the corner of a review card. The expected texts follow the year that the test runs in.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final int year = DateTime.now().year;

  test("days of this year have no year", () {
    expect(reviewDateRange([DateTime(year, 2, 3), DateTime(year, 1, 20, 18)]), "Jan 20 – Feb 3");
    expect(reviewDateRange([DateTime(year, 2, 3, 9), DateTime(year, 2, 3, 18)]), "Feb 3");
  });

  test("an earlier year is named once", () {
    expect(reviewDateRange([DateTime(year - 1, 11, 20), DateTime(year - 1, 12, 25)]), "Nov 20 – Dec 25, ${year - 1}");
    expect(reviewDateRange([DateTime(year - 1, 12, 25), DateTime(year, 1, 1)]), "Dec 25, ${year - 1} – Jan 1");
    expect(reviewDateRange([DateTime(year - 2, 12, 25), DateTime(year - 1, 1, 3)]), "Dec 25 – Jan 3, ${year - 1}");
  });

  test("a later year is named once as well", () {
    expect(reviewDateRange([DateTime(year, 12, 25), DateTime(year + 1, 1, 3)]), "Dec 25 – Jan 3, ${year + 1}");
    expect(reviewDateRange([DateTime(year + 1, 11, 20), DateTime(year + 1, 12, 25)]), "Nov 20 – Dec 25, ${year + 1}");
    expect(reviewDateRange([DateTime(year, 1, 10), DateTime(year + 1, 2, 12)]),
        "Jan 10, $year – Feb 12, ${year + 1}");
  });

  test("days 12 months apart or more have both years", () {
    expect(reviewDateRange([DateTime(year - 2, 11, 20), DateTime(year - 1, 11, 20)]),
        "Nov 20, ${year - 2} – Nov 20, ${year - 1}");
    expect(reviewDateRange([DateTime(year - 2, 11, 20), DateTime(year - 1, 11, 19)]), "Nov 20 – Nov 19, ${year - 1}");
    // Also when the later one is of this year, which goes without saying otherwise.
    expect(reviewDateRange([DateTime(year - 1, 1, 10), DateTime(year, 2, 12)]), "Jan 10, ${year - 1} – Feb 12, $year");
    expect(reviewDateRange([DateTime(year - 1, 3, 10), DateTime(year, 2, 12)]), "Mar 10, ${year - 1} – Feb 12");
  });
}
