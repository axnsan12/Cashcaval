import 'package:budget/struct/external/reconcileFits.dart';
import 'package:budget/struct/external/reconcileLookup.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/reconcile_case.dart';

// What the device works out about the numbers of unlinked rows before Gemini sees them (docs/features/
// external-accounts.md §7.8), and the search that Gemini fetches rows with. Data is invented.

void main() {
  late CaseBuilder c;
  setUp(() => c = CaseBuilder());

  // Each fit as "reason bank ids | entry ids".
  List<String> fits() => [
        for (ReconcileFit fit in reconcileFits(c.rows, c.openBanks, c.openEntries, decimals: 2))
          "${fit.reason.name} ${fit.banks.map((r) => r.id).join("+")} | ${fit.entries.map((r) => r.id).join("+")}",
      ];

  group('pairs', () {
    test('an equal amount fits however far apart the days are', () {
      c.bank(40, -247.71, "BOOKNOOK SRL");
      c.entry(10, -247.71, "Books");
      expect(fits(), ["sameAmount b1 | a1"]);
    });

    test('an opposite sign and swapped digits fit within five days', () {
      c.bank(10, -98.76, "PETROMAX");
      c.entry(11, 98.76, "Fuel");
      c.bank(20, -45.30, "FRESHMART");
      c.entry(20, -43.50, "Groceries");
      expect(fits(), ["sameDigits b2 | a2", "oppositeSign b1 | a1"]);
      c.entry(30, 98.76, "Fuel again");
      expect(fits(), hasLength(2));
    });

    test('a close amount fits within three days, and money in never fits money out', () {
      c.bank(10, -132.00, "RESTAURANT");
      c.entry(10, -120.00, "Dinner out");
      c.entry(14, -121.00, "Another dinner");
      c.entry(10, 125.00, "Paid back");
      c.entry(10, -60.00, "Lunch");
      List<ReconcileFit> found = reconcileFits(c.rows, c.openBanks, c.openEntries, decimals: 2);
      expect(found.single.reason, FitReason.closeAmount);
      expect(found.single.entries.single.id, "a1");
      expect(found.single.percentApart, 9);
      expect(found.single.worthAsking, isFalse);
    });

    test('at a shop where the user pays often, only a slip makes two close amounts one payment', () {
      // Returns whether a payment and a title with the same name fit, `apart` days apart. `again` adds another payment
      // there.
      bool fit(double paid, double typed,
          {String title = "ZipRide", bool foreign = false, int apart = 1, int? again = 4}) {
        c = CaseBuilder();
        c.bank(10, -paid, "ZIPRIDE 0042 · Trip", foreign: foreign);
        c.entry(10 + apart, -typed, title);
        if (again != null) c.link(c.bank(10 - again, -12.00, "ZIPRIDE 0042"), c.entry(10 - again, -12.00, "Way home"));
        return fits().isNotEmpty;
      }

      expect(fit(44.10, 41.37), isFalse);
      for (var (double paid, double typed, String slip) in [
        (44.10, 44.00, "rounded to a whole amount"),
        (44.10, 45.00, "rounded up to a five"),
        (96.40, 100.00, "rounded up to a hundred"),
        (44.10, 41.10, "one digit"),
        (132.00, 120.00, "a tip of 10%"),
        (130.00, 117.40, "a tip up to a round sum"),
      ]) {
        expect(fit(paid, typed), isTrue, reason: slip);
      }
      expect(fit(50.00, 45.00), isTrue, reason: "a round sum can be the bill with a tip");
      expect(fit(45.00, 50.00), isTrue, reason: "50 is a rounder amount than 45");
      expect(fit(44.10, 41.37, title: "Taxi"), isTrue, reason: "the models judge a title that names something else");
      expect(fit(44.10, 41.37, foreign: true), isTrue, reason: "it can be typed at another rate");
      expect(fit(44.10, 41.37, apart: 0), isTrue, reason: "most payments are typed with their own day");
      expect(fit(44.10, 41.37, again: null), isTrue, reason: "the user paid there once");
      expect(fit(44.10, 41.37, again: 20), isTrue, reason: "the other payment is long ago");
    });

    test('a slip is rounding, a tip, or a digit that is wrong, missing or too many', () {
      bool slip(int paid, int typed, {int whole = 100}) => isSlip(paid, typed, whole: whole);
      expect([slip(4530, 453), slip(4530, 45300), slip(4530, 4350), slip(4530, 4580)], everyElement(isTrue));
      expect([slip(4530, 4871), slip(4530, 4207), slip(4317, 4400)], [false, false, true]);
      expect([slip(11740, 12000), slip(11740, 13000)], [true, false], reason: "130 is not 117.40 rounded");
      expect([slip(13000, 11740), slip(13000, 10450)], [true, false], reason: "a tip is 20% at most");
      expect([slip(4300, 4100), slip(5230, 4300)], [true, false]);
      // Without decimals, every amount is whole.
      expect([slip(1482, 1500, whole: 1), slip(1482, 1391, whole: 1)], [true, false]);
    });

    test('amounts compare in minor units', () {
      c.bank(10, -(0.1 + 0.2), "KIOSK");
      c.entry(10, -0.3, "Gum");
      expect(fits(), ["sameAmount b1 | a1"]);
    });
  });

  group('sums', () {
    test('a bank row that was entered in parts', () {
      c.bank(20, -180.22, "CAFE LUNA");
      c.entry(20, -22.58, "Gift wrap");
      c.entry(20, -74.99, "Cleaning");
      c.entry(21, -82.65, "Coffee");
      c.entry(26, -30.00, "Too late");
      expect(fits(), ["sum b1 | a1+a2+a3"]);
    });

    test('many rows with one text fit one entry, many with different texts do not', () {
      List<double> rides = [44.53, 29.63, 19.24, 17.74, 38.26];
      for (var (int i, double ride) in rides.indexed) {
        c.bank(10 + i, -ride, "ZIPRIDE");
      }
      c.entry(17, -149.40, "Taxis on the trip");
      expect(fits(), ["sum b1+b2+b3+b4+b5 | a1"]);

      c = CaseBuilder();
      for (var (int i, double ride) in rides.indexed) {
        c.bank(10 + i, -ride, "SHOP $i");
      }
      c.entry(17, -149.40, "Something");
      expect(fits(), isEmpty);
    });

    test('rows that can stand in for each other are one sum, of the closest ones', () {
      for (int day = 0; day < 20; day++) {
        c.bank(10 + day, -3.00, "METRO");
      }
      c.entry(29, -24.00, "Bus tickets");
      expect(fits(), ["sum b13+b14+b15+b16+b17+b18+b19+b20 | a1"]);
      // Any 8 of the 20 add up to it, which would be 125,970 sets.
      var search = searchSums(c.banks, 2400, (row) => (row.amount * 100).round(), near: c.entries.single, low: 4, high: 8);
      expect(search.sets, hasLength(1));
      expect(search.steps, 8);
    });

    test('a search for a sum ends after a number of steps, and of sets', () {
      int units(LookupRow row) => (row.amount * 100).round();
      for (int i = 0; i < 20; i++) {
        c.bank(10, -10.00 - 2 * i / 100, "ZIPRIDE");
      }
      LookupRow odd = c.entry(10, -80.01, "Taxis");
      expect(searchSums(c.banks, 8001, units, near: odd, low: 4, high: 8).steps, sumStepLimit);
      for (int i = 0; i < 30; i++) {
        c.bank(10, -3.00, "SHOP $i");
      }
      expect(searchSums(c.banks, 900, units, near: odd, low: 2, high: 3).sets, hasLength(sumSetLimit));
    });

    test('a receipt is no part of another one', () {
      c.bank(20, -50.00, "FRESHMART");
      c.receipt(20, "Groceries", {"Bread": -10.00, "Milk": -20.00});
      c.entry(20, -20.00, "Soap");
      expect(fits(), isEmpty);
    });

    test('at most three sums are listed for a row', () {
      for (int i = 0; i < 6; i++) {
        c.bank(10, -10.00, "KIOSK $i");
      }
      c.entry(10, -20.00, "Snacks");
      expect(fits(), hasLength(3));
    });
  });

  group('refunds', () {
    test('money back for one item and for two items of an old receipt', () {
      LookupRow order = c.receipt(-200, "Autumn order", {"Jacket": -219.20, "Sneakers": -173.06, "Shirts": -55.23});
      c.link(c.bank(-200, order.amount, "PAYLINE*MODASTORE"), order);
      c.bank(20, 173.06, "PAYLINE REFUND");
      c.bank(25, 274.43, "PAYLINE REFUND");
      expect(fits(), ["refund b2 | i2", "refund b3 | i1+i3"]);
    });

    test('a whole purchase counts once, and one that came later or brought money in does not', () {
      LookupRow order = c.receipt(5, "Order", {"Pan": -96.47, "Towels": -55.23});
      c.link(c.bank(5, order.amount, "HOUSE DEPOT"), order);
      c.bank(20, 151.70, "HOUSE DEPOT RETUR");
      c.link(c.bank(30, -151.70, "LATER"), c.entry(30, -151.70, "Later"));
      c.link(c.bank(6, 151.70, "SALARY"), c.entry(6, 151.70, "Salary"));
      expect(fits(), ["refund b2 | a1"]);
    });
  });

  group('typed twice and other accounts', () {
    test('an unlinked entry next to a linked one of the same amount', () {
      c.link(c.bank(10, -257.05, "HOUSE DEPOT"), c.entry(10, -257.05, "Lamp"));
      c.entry(11, -257.05, "House");
      c.entry(30, -257.05, "Lamp for the office");
      expect(fits(), ["typedTwice  | a1+a2"]);
    });

    test('two unlinked entries count only when the bank has fewer rows', () {
      c.entry(10, -19.30, "Parking");
      c.entry(10, -19.30, "City parking");
      expect(fits(), ["typedTwice  | a1+a2"]);
      c.bank(10, -19.30, "CITY PARKING");
      expect(fits(), contains("typedTwice  | a1+a2"));
      c.bank(10, -19.30, "CITY PARKING");
      expect(fits(), isNot(contains("typedTwice  | a1+a2")));
    });

    test('a transaction of another account within twelve days', () {
      c.bank(10, -139.69, "E-GAZ");
      c.other(12, -139.69, "Factura gaz");
      c.other(40, -139.69, "Factura gaz");
      expect(fits(), ["otherAccount b1 | o1"]);
    });
  });

  group('fetching', () {
    LookupAnswer find(Map<String, Object?> arguments) =>
        c.rows.find(LookupFilter.fromArguments(arguments)!, textOf: (row) => row.text);
    List<String> ids(Map<String, Object?> arguments) => [for (LookupRow row in find(arguments).rows) row.id];

    test('filters by days, amount without its sign, and text', () {
      c.entry(1, -10.00, "Bread");
      c.entry(2, -20.00, "Milk and bread");
      c.entry(3, 20.00, "Paid back");
      expect(ids({"source": "app"}), ["a1", "a2", "a3"]);
      expect(ids({"source": "app", "from_date": "2026-10-03", "to_date": "2026-10-03"}), ["a2"]);
      expect(ids({"source": "app", "min_amount": -20, "max_amount": -15}), ["a2", "a3"]);
      expect(ids({"source": "app", "min_amount": 20}), ["a2", "a3"]);
      expect(ids({"source": "app", "text": "BREAD"}), ["a1", "a2"]);
      expect(ids({"source": "bank"}), isEmpty);
    });

    test('a receipt is found by the amount or the text of an item', () {
      c.receipt(1, "Autumn order", {"Jacket": -219.20, "Sneakers": -173.06});
      c.entry(1, -5.00, "Coffee");
      expect(ids({"source": "app", "min_amount": 173, "max_amount": 174}), ["a1"]);
      expect(ids({"source": "app", "text": "sneak"}), ["a1"]);
    });

    test('an unknown source is refused, and an answer has a limit', () {
      expect(LookupFilter.fromArguments({"source": "savings"}), isNull);
      expect(LookupFilter.fromArguments(const {}), isNull);
      for (int i = 0; i < reconcileLookupLimit + 5; i++) {
        c.bank(1, -1.00 - i, "KIOSK");
      }
      LookupAnswer answer = find({"source": "bank"});
      expect(answer.rows, hasLength(reconcileLookupLimit));
      expect(answer.count, reconcileLookupLimit + 5);
    });
  });
}
