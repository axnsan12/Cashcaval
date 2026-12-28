import 'dart:convert';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanFields.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/scan_fixtures.dart';

void main() {
  DateTime today = DateTime(2026, 12, 14);

  group("amounts", () {
    test("read sign, currency and separators", () {
      ScanAmount a = readScanAmount("-1.234,50 RON")!;
      expect(a.signed, -1234.5);
      expect(a.currency, "ron");
      expect(readScanAmount("+€12.40")!.signed, 12.4);
      expect(readScanAmount("£ 3,20")!.currency, "gbp");
      expect(readScanAmount("(49,90) lei")!.signed, -49.9);
      expect(readScanAmount("49,90")!.currency, isNull);
      expect(readScanAmount("49,90 XYZ")!.currencyText, "XYZ");
      expect(readScanAmount("49,90 XYZ")!.currency, isNull);
    });

    test("do not read dates, months or words as amounts", () {
      expect(readScanAmount("12 dec"), isNull);
      expect(readScanAmount("12.12.2026"), isNull);
      expect(readScanAmount("Starbucks"), isNull);
      expect(readScanAmount("18:42"), isNull);
    });
  });

  group("dates", () {
    test("read numeric, Romanian, English and relative forms", () {
      expect(readScanDate("12.12.2026", today, testDateWords)!.date, DateTime(2026, 12, 12));
      expect(readScanDate("2026-11-30", today, testDateWords)!.date, DateTime(2026, 11, 30));
      expect(readScanDate("12 decembrie", today, testDateWords)!.date, DateTime(2026, 12, 12));
      expect(readScanDate("Luni, 8 dec.", today, testDateWords)!.date, DateTime(2026, 12, 8));
      expect(readScanDate("December 12", today, testDateWords)!.date, DateTime(2026, 12, 12));
      expect(readScanDate("Dec 30, 2025", today, testDateWords)!.date, DateTime(2025, 12, 30));
      expect(readScanDate("Azi", today, testDateWords)!.date, DateTime(2026, 12, 14));
      expect(readScanDate("Ieri", today, testDateWords)!.date, DateTime(2026, 12, 13));
      expect(readScanDate("Yesterday, 18:42", today, testDateWords)!.timeKnown, true);
      expect(readScanDate("Vineri", today, testDateWords)!.date, DateTime(2026, 12, 11));
    });

    test("a date without a year is the latest such day not after today", () {
      expect(readScanDate("20 decembrie", today, testDateWords)!.date, DateTime(2025, 12, 20));
      expect(readScanDate("3 mar", today, testDateWords)!.date, DateTime(2026, 3, 3));
    });

    test("whole-text mode refuses a merchant that holds a date", () {
      expect(readScanDate("Starbucks 12.12.2026", today, testDateWords, wholeText: true), isNull);
      expect(readScanDate("12.12.2026 18:42", today, testDateWords, wholeText: true), isNotNull);
    });

    test("read month-first numeric dates when the second number is above 12", () {
      expect(readScanDate("12/25/2026", today, testDateWords)!.date, DateTime(2026, 12, 25));
    });
  });

  group("a payment in one text", () {
    test("is split into its words, its amount and its date", () {
      expect(splitScanPayment("-12.34 RON, 13 dec. 2026", today, testDateWords), ["-12.34 RON", "13 dec. 2026"]);
      expect(splitScanPayment("Corner Shop, 12,34 RON, 13 dec. 2026", today, testDateWords),
          ["Corner Shop", "12,34 RON", "13 dec. 2026"]);
      // Commas of the merchant and of the date stay where they are.
      expect(splitScanPayment("Example SRL, Cluj, Sun, Dec 13, 2026, 18:42, -5.00 EUR, Pending", today, testDateWords),
          ["Example SRL, Cluj", "Sun, Dec 13, 2026, 18:42", "-5.00 EUR", "Pending"]);
      expect(splitScanPayment("13.12.2026 · 45 lei", today, testDateWords), ["13.12.2026", "45 lei"]);
    });

    test("needs both an amount with a currency and a date", () {
      expect(splitScanPayment("Corner Shop, 12.34 RON", today, testDateWords), isNull);
      expect(splitScanPayment("Invoice, 13 dec. 2026", today, testDateWords), isNull);
      expect(splitScanPayment("Table 4, 12.34, 13 dec. 2026", today, testDateWords), isNull);
      expect(splitScanPayment("Win 100 RON, until 31 dec. 2026", today, testDateWords), isNull);
      expect(splitScanPayment("-12.34 RON", today, testDateWords), isNull);
    });
  });

  test("a text loses its merchant category code and keeps the merchant", () {
    expect(withoutScanMcc("Corner Shop (MCC=5411 Grocery Stores)"), "Corner Shop");
    expect(withoutScanMcc("Corner Shop (MCC=4812 Phones (mobile)) Cluj"), "Corner Shop Cluj");
    expect(withoutScanMcc("Corner Shop (MCC=5814 Fast Food"), "Corner Shop");
    expect(withoutScanMcc("Corner Shop · MCC 5411"), "Corner Shop");
    expect(withoutScanMcc("MCC=5411 Grocery Stores"), "");
  });

  group("classifier", () {
    ScanClassifier classifier() => ScanClassifier(context: testScanContext());

    test("reads rows by structure with a sticky heading", () {
      ScreenReading r = classifier().classify(listScreen(1, [
        ["Azi"],
        ["Starbucks Unirii", "-12,40 RON", "Card •• 1234"],
        ["Mega Image", "-87,35 RON", "În procesare"],
        ["Ieri"],
        ["Salariu", "+4.500,00 RON"],
      ]));
      expect(r.verdict, ScanScreenVerdict.transactionList);
      List<ScanRow> tx = r.transactions.toList();
      expect(tx.length, 3);
      expect(tx[0].fields!.merchant, "Starbucks Unirii");
      expect(tx[0].fields!.amount, -12.4);
      expect(tx[0].date, DateTime(2026, 12, 14));
      expect(tx[1].fields!.status, ExternalRowStatus.pending);
      expect(tx[2].fields!.amount, 4500);
      expect(tx[2].date, DateTime(2026, 12, 13));
    });

    test("skips the first letter of a merchant that the app draws before it", () {
      ScreenReading r = classifier().classify(listScreen(1, [
        ["Azi"],
        ["R", "Rye & Shine", "-12,40 RON", "Card •• 1234"],
        ["M", "Mega Image", "-87,35 RON"],
        ["X", "-5,00 RON"],
      ]));
      List<ScanFields> read = [for (ScanRow row in r.transactions) row.fields!];
      expect([for (ScanFields f in read) f.merchant], ["Rye & Shine", "Mega Image", "X"]);
      expect(read[1].note, isNull);
    });

    test("reads own dates, mcc tags and merchants in rows with several texts", () {
      ScreenReading r = classifier().classify(listScreen(1, [
        ["Bolt Ride", "12.12.2026 18:42", "-23,10 RON", "MCC=4121"],
        ["Kaufland", "11.12.2026", "-140,00 RON", "MCC=5411"],
        ["Spotify", "10.12.2026", "-29,99 RON"],
      ]));
      expect(r.verdict, ScanScreenVerdict.transactionList);
      ScanFields f = r.transactions.first.fields!;
      expect(f.mcc, 4121);
      expect(f.timeKnown, true);
      expect(f.date, DateTime(2026, 12, 12, 18, 42));
      expect(f.merchant, "Bolt Ride");
    });

    test("joins a number and its currency in two texts", () {
      ScreenReading r = classifier().classify(listScreen(1, [
        ["Azi"],
        ["Cafe Luna", "-9,50", "RON"],
        ["Sushi Bar", "-61,00", "RON"],
      ]));
      expect(r.transactions.length, 2);
      expect(r.transactions.first.fields!.currency, "ron");
    });

    test("keeps a foreign amount as the original amount", () {
      ScreenReading r = classifier().classify(listScreen(1, [
        ["Azi"],
        ["Hotel Alpen", "-59,80 RON", "-12,00 EUR"],
        ["Cafe Luna", "-9,50 RON"],
      ]));
      ScanFields f = r.transactions.first.fields!;
      expect(f.amount, -59.8);
      expect(f.originalAmount, -12);
      expect(f.originalCurrency, "eur");
    });

    test("an unsigned amount is an expense unless a credit word says otherwise", () {
      ScreenReading r = classifier().classify(listScreen(1, [
        ["Azi"],
        ["Cafe Luna", "9,50 RON"],
        ["Transfer primit", "100,00 RON"],
      ]));
      List<ScanRow> tx = r.transactions.toList();
      expect(tx[0].fields!.amount, -9.5);
      expect(tx[0].fields!.signAssumed, true);
      expect(tx[1].fields!.amount, 100);
    });

    test("rejects rows with the reason", () {
      ScreenReading r = classifier().classify(listScreen(1, [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
        ["Kaufland", "-14,00 RON"],
        ["Bolt", "-23,10 RON"],
        ["Penny", "-18,00 RON"],
        ["Lidl", "-40,00 RON"],
        ["Mega Image", "-3,00 RON", "-4,00 RON"],
        ["Pe card 12345 ABC"],
        ["Shop", "-5,00 ZZZ"],
        ["Shop", "-5,00"],
      ]));
      expect(r.verdict, ScanScreenVerdict.transactionList);
      expect(r.rejected.map((e) => e.reason).toList(), [
        ScanRejectReason.twoAmounts,
        ScanRejectReason.noAmount,
        ScanRejectReason.unknownCurrency,
        ScanRejectReason.noCurrency,
      ]);
    });

    test("a label row is noise, not a failed row", () {
      ScreenReading r = classifier().classify(listScreen(1, [
        ["Tranzacții recente"],
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
      ]));
      expect(r.rows.first.kind, ScanRowKind.noise);
      expect(r.rejected, isEmpty);
    });

    test("a watchlist, a price list and a settings screen yield no rows", () {
      ScreenReading watch = classifier().classify(listScreen(1, [
        ["AAPL", "189,20 USD"],
        ["MSFT", "401,10 USD"],
        ["TSLA", "250,00 USD"],
      ]));
      expect(watch.verdict, ScanScreenVerdict.noDates);
      expect(watch.isTransactionList, false);

      ScreenReading prices = classifier().classify(listScreen(1, [
        ["Premium", "9,99 XQZ"],
        ["Plus", "4,99 XQZ"],
      ]));
      expect(prices.isTransactionList, false);

      ScreenReading settings = classifier().classify(listScreen(1, [
        ["Notificări"],
        ["Securitate"],
        ["Limbă", "Română"],
      ]));
      expect(settings.isTransactionList, false);
      expect(settings.transactions, isEmpty);
    });

    test("a screen with no list gives no rows but still gives the balance", () {
      ScanSnapshot overview = ScanSnapshot(
        sequence: 1,
        timeMs: 0,
        package: "ro.example.meridian",
        root: ScanNode(children: [
          label("Cont curent"),
          label("RO49AAAA1B31007593840000"),
          label("Sold disponibil"),
          label("1.481,10 RON"),
        ]),
      );
      ScreenReading r = classifier().classify(overview);
      expect(r.verdict, ScanScreenVerdict.noList);
      expect(r.balance!.amount, 1481.1);
      expect(r.balance!.currency, "ron");
      expect(r.iban, "RO49AAAA1B31007593840000");
    });

    test("reads a card's available credit as a balance of its own kind", () {
      ScreenReading r = classifier().classify(listScreen(
        1,
        [
          ["Azi"],
          ["Cafe Luna", "-9,50 RON"],
          ["Sushi Bar", "-61,00 RON"],
        ],
        header: ["Available credit 1,481.10 RON"],
      ));
      expect(r.balance!.availableCredit, true);
      expect(r.balance!.amount, 1481.1);
    });

    test("reports rows that the app hides", () {
      ScanSnapshot s = ScanSnapshot(
        sequence: 1,
        timeMs: 0,
        package: "ro.example.meridian",
        root: ScanNode(children: [
          ScanNode(scrollable: true, children: [
            ScanNode(cls: "android.view.ViewGroup"),
            ScanNode(cls: "android.view.ViewGroup"),
            ScanNode(cls: "android.view.ViewGroup"),
          ]),
        ]),
      );
      expect(classifier().classify(s).verdict, ScanScreenVerdict.hidden);
    });

    test("falls back to a container with many rows when nothing is scrollable", () {
      ScreenReading r = classifier().classify(listScreen(
        1,
        [
          ["Azi"],
          ["Cafe Luna", "-9,50 RON"],
          ["Sushi Bar", "-61,00 RON"],
          ["Mega Image", "-3,00 RON"],
        ],
        scrollable: false,
      ));
      expect(r.transactions.length, 3);
    });

    test("splits a merged content description into its parts", () {
      ScanSnapshot s = ScanSnapshot(
        sequence: 1,
        timeMs: 0,
        package: "ro.example.meridian",
        root: ScanNode(children: [
          ScanNode(scrollable: true, children: [
            ScanNode(description: "Azi"),
            ScanNode(description: "Cafe Luna, -9,50 RON, Card •• 1234"),
            ScanNode(description: "Sushi Bar, -61,00 RON, Card •• 1234"),
          ]),
        ]),
      );
      ScreenReading r = classifier().classify(s);
      expect(r.transactions.length, 2);
      expect(r.transactions.first.fields!.merchant, "Cafe Luna");
    });

    test("reads rows that join the amount and the date, and the merchant next to its MCC", () {
      ScreenReading r = classifier().classify(describedScreen(1, [
        "Corner Shop (MCC=5411 Grocery Stores), -12.34 RON, 13 dec. 2026",
        "Burger Place 12 (MCC=5814 Fast Food, Restaurants), -45.00 RON, 13 dec. 2026",
        "Books & Co, +99.90 RON, 12 dec. 2026",
        "Taxi   *Trip (MCC=4121 Taxicabs/Limousines), -1,023.50 RON, 2 noi. 2026",
      ]));
      expect(r.verdict, ScanScreenVerdict.transactionList);
      expect(r.rejected, isEmpty);
      List<ScanFields> f = [for (ScanRow row in r.transactions) row.fields!];
      expect(f.map((e) => e.merchant), ["Corner Shop", "Burger Place 12", "Books & Co", "Taxi   *Trip"]);
      expect(f.map((e) => e.amount), [-12.34, -45, 99.9, -1023.5]);
      expect(f.map((e) => e.date), [
        DateTime(2026, 12, 13),
        DateTime(2026, 12, 13),
        DateTime(2026, 12, 12),
        DateTime(2026, 11, 2),
      ]);
      expect(f.map((e) => e.mcc), [5411, 5814, null, 4121]);
      expect(f.map((e) => e.note), everyElement(isNull));
      // The row keeps the texts of the app.
      expect(r.transactions.first.texts,
          ["Corner Shop (MCC=5411 Grocery Stores)", "-12.34 RON, 13 dec. 2026"]);
    });

    test("tells a row that may be a payment from the keys of a PIN pad", () {
      ScreenReading pad = classifier().classify(pinPadScreen(1));
      expect(pad.isTransactionList, false);
      expect(pad.rejected, isNotEmpty);
      expect(pad.unreadPayments, isEmpty);
      ScreenReading list = classifier().classify(describedScreen(1, [
        "Corner Shop paid 12.34 on 13 dec. 2026",
        "Books & Co paid 99.90 on 12 dec. 2026",
      ]));
      expect(list.unreadPayments.length, 2);
    });

    test("a list whose heading scrolled away stays a transaction list", () {
      ScanClassifier c = classifier();
      c.classify(listScreen(1, [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
      ]));
      ScreenReading r = c.classify(listScreen(2, [
        ["Sushi Bar", "-61,00 RON"],
        ["Mega Image", "-3,00 RON"],
        ["Kaufland", "-7,00 RON"],
      ]));
      expect(r.verdict, ScanScreenVerdict.transactionList);
      expect(r.transactions.length, 3);
    });
  });

  group("session", () {
    test("resolves headings across snapshots, in both scroll directions", () {
      ScanSession s = ScanSession(context: testScanContext());
      s.add(listScreen(1, [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
      ]));
      // The heading has scrolled out: these rows take their day from the rows above.
      s.add(listScreen(2, [
        ["Sushi Bar", "-61,00 RON"],
        ["Mega Image", "-3,00 RON"],
        ["Ieri"],
        ["Kaufland", "-7,00 RON"],
      ]));
      ScanOutcome o = s.outcome;
      expect(o.transactions.map((r) => r.fields!.merchant), ["Cafe Luna", "Sushi Bar", "Mega Image", "Kaufland"]);
      expect(o.transactions.map((r) => r.fields!.date!.day), [14, 14, 14, 13]);
      expect(o.firstDay, DateTime(2026, 12, 13));
      expect(o.lastDay, DateTime(2026, 12, 14));
      expect(o.gaps, 0);
    });

    test("keeps the count of identical rows when the list is scrolled down and back", () {
      ScanSession s = ScanSession(context: testScanContext());
      List<String> coffee = ["Cafe Luna", "-9,50 RON"];
      s.add(listScreen(1, [["Azi"], coffee, coffee, ["Sushi Bar", "-61,00 RON"]]));
      s.add(listScreen(2, [coffee, ["Sushi Bar", "-61,00 RON"], ["Mega Image", "-3,00 RON"]]));
      s.add(listScreen(3, [["Azi"], coffee, coffee]));
      s.add(listScreen(4, [coffee, coffee, ["Sushi Bar", "-61,00 RON"]]));
      expect(s.outcome.transactions.length, 4);
      expect(s.outcome.transactions.where((r) => r.fields!.merchant == "Cafe Luna").length, 2);
    });

    group("the same payment on several days", () {
      const List<String> bus = ["Bus", "-5,00 RON"];
      List<List<String>> day(String heading, [int tickets = 1]) => [
            [heading],
            for (int i = 0; i < tickets; i++) bus,
          ];
      ScanOutcome read(List<List<List<String>>> screens) {
        ScanSession s = ScanSession(context: testScanContext());
        for (int i = 0; i < screens.length; i++) {
          s.add(listScreen(i + 1, screens[i]));
        }
        return s.outcome;
      }

      List<int> days(ScanOutcome o) => [for (ScanRow r in o.transactions) r.fields!.date!.day];

      test("counts once per day when the overlapping screens hold equal rows", () {
        ScanOutcome o = read([
          [...day("10 decembrie"), ...day("9 decembrie"), ...day("8 decembrie")],
          [...day("9 decembrie"), ...day("8 decembrie"), ...day("7 decembrie"), ["Lidl", "-70,00 RON"]],
        ]);
        expect(days(o), [10, 9, 8, 7, 7]);
        expect(o.transactions.last.fields!.merchant, "Lidl");
        expect(o.gaps, 0);
      });

      test("keeps its count in a list of nothing else, down and back up", () {
        List<String> headings = ["Azi", "Ieri", for (int d = 12; d >= 5; d--) "$d decembrie"];
        List<List<List<String>>> down = [
          for (int first = 0; first + 3 <= headings.length; first++)
            [for (String h in headings.sublist(first, first + 3)) ...day(h)],
        ];
        ScanOutcome o = read([...down, ...down.reversed]);
        expect(days(o), [for (int d = 14; d >= 5; d--) d]);
        expect(o.gaps, 0);
      });

      test("one shared ticket with a known day joins two screens", () {
        ScanOutcome o = read([
          [...day("Azi"), ...day("Ieri"), ...day("12 decembrie")],
          [...day("12 decembrie"), ...day("11 decembrie"), ...day("10 decembrie")],
        ]);
        expect(days(o), [14, 13, 12, 11, 10]);
        expect(o.gaps, 0);
      });

      test("two on one day keep their count", () {
        ScanOutcome o = read([
          [...day("Azi", 2), ...day("Ieri")],
          [...day("Azi", 2), ...day("Ieri"), ...day("12 decembrie", 2)],
        ]);
        expect(days(o), [14, 14, 13, 12, 12]);
      });

      test("a row above the first heading merges with its known copy", () {
        ScanOutcome o = read([
          [...day("Azi"), ...day("Ieri"), ...day("12 decembrie")],
          // Yesterday's heading has scrolled out above its ticket.
          [bus, ...day("12 decembrie"), ...day("11 decembrie")],
        ]);
        expect(days(o), [14, 13, 12, 11]);
        expect(o.gaps, 0);
      });

      test("screens that share no day leave a gap", () {
        ScanOutcome o = read([
          [...day("Azi"), ...day("Ieri")],
          [...day("11 decembrie"), ...day("10 decembrie")],
        ]);
        expect(days(o), [14, 13, 11, 10]);
        expect(o.gaps, 1);
      });
    });

    test("ignores other screens and counts them", () {
      ScanSession s = ScanSession(context: testScanContext());
      s.add(listScreen(1, [["Notificări"], ["Securitate"], ["Limbă", "Română"]]));
      s.add(listScreen(2, [["Azi"], ["Cafe Luna", "-9,50 RON"], ["Sushi Bar", "-61,00 RON"]]));
      ScanOutcome o = s.outcome;
      expect(o.otherScreens, 1);
      expect(o.transactionScreens, 1);
      expect(o.transactions.length, 2);
    });

    test("rows with no date anywhere are reported as rejected", () {
      ScanSession s = ScanSession(context: testScanContext());
      s.add(listScreen(1, [
        ["Cafe Luna", "12.12.2026", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
        ["Mega Image", "11.12.2026", "-3,00 RON"],
      ]));
      ScanOutcome o = s.outcome;
      expect(o.transactions.length, 3);
      ScanSession t = ScanSession(context: testScanContext());
      t.add(listScreen(1, [
        ["Sushi Bar", "-61,00 RON"],
        ["Cafe Luna", "12.12.2026", "-9,50 RON"],
        ["Mega Image", "11.12.2026", "-3,00 RON"],
      ]));
      expect(t.outcome.rejected.single.reason, ScanRejectReason.noDate);
    });

    test("turns accepted rows into parsed rows in the account's currency", () {
      ScanSession s = ScanSession(context: testScanContext());
      s.add(listScreen(1, [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON", "MCC=5812"],
        ["Hotel Alpen", "-12,00 EUR"],
      ]));
      s.add(listScreen(2, [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON", "MCC=5812"],
        ["Hotel Alpen", "-12,00 EUR"],
      ]));
      var rows = scanParsedRows(s.outcome, accountCurrency: "RON");
      expect(rows.length, 2);
      expect(rows[0].amount, -9.5);
      expect(rows[0].mcc, 5812);
      expect(rows[1].amount, isNull);
      expect(rows[1].originalAmount, -12);
      expect(rows[1].originalCurrency, "EUR");
    });
  });

  group("a date in a language that the scan doesn't read", () {
    ScanOutcome read(List<List<List<String>>> screens, {List<String> languages = const ["en"], ScanRowReader? reader}) {
      ScanSession s = ScanSession(
        context: testScanContext().reading(DateWords.of(languages)),
        reader: reader ?? const GenericScanRowReader(),
      );
      for (int i = 0; i < screens.length; i++) {
        s.add(listScreen(i + 1, screens[i]));
      }
      return s.outcome;
    }

    List<(int, int)> days(ScanOutcome o) => [for (ScanRow r in o.transactions) (r.fields!.date!.month, r.fields!.date!.day)];
    List<ScanRejectReason?> reasons(ScanOutcome o) => [for (ScanRow r in o.rejected) r.reason];
    const ScanRejectReason other = ScanRejectReason.dateLanguage;

    // December reads the same in English and in Romanian, and November doesn't.
    List<List<String>> months = [
      ["DECEMBRIE 2026", "-300,00 RON"],
      ["1", "DEC", "CAFE LUNA", "-9,50 RON"],
      ["1", "DEC", "GREEN MARKET", "-140,25 RON"],
      ["1", "DEC", "CITY TRANSPORT", "-3,00 RON"],
      ["1", "DEC", "BAKERY", "-12,40 RON"],
      ["NOIEMBRIE 2026", "-2.310,40 RON"],
      ["28", "NOI", "BOOK CORNER", "-54,90 RON"],
      ["PHARMACY NOVA", "-27,80 RON"],
    ];

    test("leaves the row out instead of giving it the date above, and names the language", () {
      ScanOutcome o = read([months]);
      expect(days(o), [(12, 1), (12, 1), (12, 1), (12, 1)]);
      expect(reasons(o), [other, other, other, ScanRejectReason.noDate]);
      expect(o.dateLanguages, ["ro"]);
      ScanOutcome both = read([months], languages: ["en", "ro"]);
      expect(days(both), [(12, 1), (12, 1), (12, 1), (12, 1), (11, 28), (11, 28)]);
      expect(both.dateLanguages, isEmpty);
    });

    test("a heading that wasn't read ends the day above it, also once it has scrolled out", () {
      List<List<String>> rows = [
        ["1 dec"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
        ["30 noi"],
        ["Book Corner", "-54,90 RON"],
        ["Bakery", "-12,40 RON"],
        ["Pharmacy Nova", "-27,80 RON"],
      ];
      ScanOutcome o = read([rows.sublist(0, 5), rows.sublist(1, 6), rows.sublist(4)]);
      expect(days(o), [(12, 1), (12, 1)]);
      expect(reasons(o), [other, ScanRejectReason.noDate, ScanRejectReason.noDate, ScanRejectReason.noDate]);
      expect(o.dateLanguages, ["ro"]);
    });

    test("a list with one payment under each unread heading is still a list of payments", () {
      for (var (List<String> headings, String language) in const [
        (["28 noiembrie", "27 noiembrie", "26 noiembrie", "25 noiembrie", "24 noiembrie"], "ro"),
        (["Heute", "Gestern", "12 Dez", "11 Dez", "28 Mrz"], "de"),
      ]) {
        for (int each in [1, 2]) {
          List<List<String>> rows = [
            for (int i = 0; i < headings.length; i++) ...[
              [headings[i]],
              for (int n = 0; n < each; n++) ["Shop $i$n", "-$i$n,50 RON"],
            ],
          ];
          ScanOutcome o = read([rows]);
          String reason = "$language, $each per heading";
          expect(o.transactions, isEmpty, reason: reason);
          expect(reasons(o).toSet(), {other, ScanRejectReason.noDate}, reason: reason);
          expect(o.rejected, hasLength(rows.length), reason: reason);
          expect(o.dateLanguages, contains(language), reason: reason);
          expect(read([rows], languages: ["en", language]).transactions, hasLength(5 * each), reason: reason);
        }
      }
    });

    test("a list with every date in another language is still a list of payments", () {
      ScanOutcome o = read([
        [
          ["3 Dez", "Cafe Luna", "-9,50 EUR"],
          ["2 Dez", "Bakery", "-12,40 EUR"],
          ["28 Mrz", "Book Corner", "-54,90 EUR"],
        ],
      ]);
      expect(o.transactions, isEmpty);
      expect(o.transactionScreens, 1);
      expect(reasons(o), [other, other, other]);
      // Portuguese has "Dez" too, but not "Mrz".
      expect(o.dateLanguages, ["de"]);
    });

    test("a template's pattern finds such a date too", () {
      ScanOutcome o = read([
        [
          ["Cafe Luna", "posted 3 dec", "-9,50 RON"],
          ["Bakery", "posted 2 dec", "-12,40 RON"],
          ["Book Corner", "posted 28 noi", "-54,90 RON"],
        ],
      ], reader: ScanTemplate(fields: {"date": r"posted (?<date>\d+ \p{L}+)"}));
      expect(days(o), [(12, 3), (12, 2)]);
      expect(reasons(o), [other]);
      expect(o.dateLanguages, ["ro"]);
    });

    test("the total of a month that was read names no other language with the same word", () {
      ScanOutcome o = read([
        [
          ["December 2026", "-300,00 RON"],
          ["1", "DEC", "Cafe Luna", "-9,50 RON"],
          ["1", "DEC", "Bakery", "-12,40 RON"],
        ],
      ]);
      expect(o.transactions, hasLength(2));
      expect(o.rejected, isEmpty);
      expect(o.dateLanguages, isEmpty);
    });

    test("a shop named like a weekday or a word for a month keeps the date of its heading", () {
      ScanOutcome o = read([
        [
          ["Today"],
          ["Pet", "-9,50 RON"],
          ["Mai", "-12,40 RON"],
          ["Restaurant 1 Mai Bucuresti", "-54,90 RON"],
          ["Lidl 23", "-3,00 RON"],
        ],
      ]);
      expect(o.transactions, hasLength(4));
      expect(o.rejected, isEmpty);
      expect(o.dateLanguages, isEmpty);
    });

    test("a payee named like a word for today or yesterday keeps the date of its heading", () {
      // Each is such a word in one of the languages, and common first names are among them.
      for (String name in ["Leo", "Jana", "Ma", "Hier", "Dun", "Hoy", "Dnes", "Kemarin"]) {
        for (List<String> payment in [
          [name, "-12,40 RON"],
          [name, "Transfer", "-12,40 RON"],
        ]) {
          ScanOutcome o = read([
            [
              ["12 dec"],
              ["Bakery", "-9,50 RON"],
              payment,
              ["Book Corner", "-54,90 RON"],
            ],
          ], languages: const ["en", "ro"]);
          expect(days(o), [(12, 12), (12, 12), (12, 12)], reason: payment.join(" | "));
          expect(o.transactions[1].fields!.merchant, name);
          expect(o.dateLanguages, isEmpty, reason: name);
        }
      }
    });

    test("a word for today with a time is a date in another language", () {
      ScanOutcome o = read([
        [
          ["Cafe Luna", "Heute, 14:05", "-9,50 RON"],
          ["Bakery", "Gestern, 09:12", "-12,40 RON"],
        ],
      ]);
      expect(reasons(o), [other, other]);
      expect(o.dateLanguages, contains("de"));
    });

    test("a label on another screen names no language", () {
      ScanOutcome o = read([
        [["Azi"], ["Limbă", "Română"], ["Securitate", "PIN"]],
        [["Today"], ["Cafe Luna", "-9,50 RON"], ["Bakery", "-12,40 RON"]],
      ]);
      expect(o.transactions, hasLength(2));
      expect(o.dateLanguages, isEmpty);
    });

    test("a recorded row keeps its languages", () {
      ScanRow row = read([months]).rejected[1];
      ScanRow again = ScanRow.fromJson(jsonDecode(jsonEncode(row.toJson())) as Map);
      expect(again.reason, other);
      expect(again.dateLanguages, ["ro"]);
    });
  });

  group("a date in two texts", () {
    ScanRow read(List<String> texts) => const GenericScanRowReader().readRow(texts, testScanContext());

    test("is read with the day or the month first, and with a year", () {
      for (MapEntry<List<String>, DateTime> e in {
        ["28", "DEC"]: DateTime(2025, 12, 28),
        ["3", "Dec."]: DateTime(2026, 12, 3),
        ["Ian", "21"]: DateTime(2026, 1, 21),
        ["21", "Ian", "2025"]: DateTime(2025, 1, 21),
      }.entries) {
        ScanRow row = read([...e.key, "CITY TRANSPORT", "\u22123,00 RON"]);
        expect(row.kind, ScanRowKind.transaction, reason: "${e.key}");
        expect((row.date, row.fields!.merchant, row.fields!.note, row.fields!.amount),
            (e.value, "CITY TRANSPORT", null, -3));
        expect(row.texts, [...e.key, "CITY TRANSPORT", "\u22123,00 RON"]);
      }
    });

    test("isn't made up from a number and a name when the row prints its date", () {
      ScanRow row = read(["2", "Mai", "12 dec", "-3,00 RON"]);
      expect((row.date, row.fields!.merchant), (DateTime(2026, 12, 12), "Mai"));
      expect(read(["45", "DEC", "Shop", "-3,00 RON"]).date, isNull);
    });
  });

  test("a category's label is a note when another text can be the merchant", () {
    ScanRow read(List<String> texts) => const GenericScanRowReader().readRow(texts, testScanContext());
    ScanFields f = read(["12 dec", "Categoria transferuri interne", "INSTANT", "+500,00 RON"]).fields!;
    expect((f.merchant, f.note, f.amount), ("INSTANT", "Categoria transferuri interne", 500));
    expect(read(["12 dec", "Categorie: Transport", "-3,00 RON"]).fields!.merchant, "Categorie: Transport");
    expect(read(["12 dec", "Categorical Books", "Card", "-3,00 RON"]).fields!.merchant, "Categorical Books");
  });

  test("a list with split dates and month totals is read whole, without the totals", () {
    ScanSession s = ScanSession(context: testScanContext());
    s.add(listScreen(1, [
      ["DECEMBRIE 2026", "\u22122.310,40 RON"],
      ["12", "DEC", "Categoria cumparaturi", "CAFE LUNA", "\u22129,50 RON"],
      ["10", "DEC", "Categoria venit", "TRANSFER SALARIU", "+4.250,00 RON"],
      ["NOIEMBRIE 2026", "\u22121.000,00 RON"],
      ["28", "NOI", "Categoria transport", "CITY TRANSPORT", "\u22123,00 RON"],
    ]));
    ScanOutcome o = s.outcome;
    expect(o.rejected, isEmpty);
    expect([for (ScanRow r in o.transactions) (r.date, r.fields!.merchant, r.fields!.amount)], [
      (DateTime(2026, 12, 12), "CAFE LUNA", -9.5),
      (DateTime(2026, 12, 10), "TRANSFER SALARIU", 4250),
      (DateTime(2026, 11, 28), "CITY TRANSPORT", -3),
    ]);
  });

  // A text that is hidden for good has no place on the screen, so it says nothing about the edges of the list.
  test("a hidden text without a size doesn't make its row a cut one", () {
    ScanNode row(String name, String amount, int top) => ScanNode(
          cls: "android.view.ViewGroup",
          bounds: [0, top, 1080, top + 160],
          children: [
            label(name, top: top),
            label("13 decembrie", top: top + 40),
            label(amount, top: top + 80),
            ScanNode(cls: "android.widget.TextView", text: "Selected", visible: false),
          ],
        );
    ScreenReading reading = ScanClassifier(context: testScanContext()).classify(ScanSnapshot(
      sequence: 1,
      timeMs: 0,
      package: "ro.example.meridian",
      root: ScanNode(children: [
        ScanNode(
          cls: "androidx.recyclerview.widget.RecyclerView",
          scrollable: true,
          bounds: [0, 400, 1080, 2400],
          children: [
            row("Bakery", "-4,00 RON", 400),
            row("Cafe Luna", "-9,50 RON", 560),
            row("Corner Shop", "-8,00 RON", 720),
          ],
        ),
      ]),
    ));
    expect(reading.transactions, hasLength(3));
  });
}
