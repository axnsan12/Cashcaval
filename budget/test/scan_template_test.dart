import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/scan_fixtures.dart';

// An invented app that prints "Merchant | 12 dec | -12.40 RON | Pending" in one text per field, and
// a template for it.
ScanTemplate meridianTemplate() => ScanTemplate(
      fields: {
        "merchant": r"^(?<merchant>[^|]+?) \|",
        "amount": r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})",
        "date": r"\| (?<date>\d{1,2} \w+)(?: \||$)",
        "status": r"(?<status>Pending|Declined)$",
      },
      headingPattern: r"^(?<date>(?:Azi|Ieri|\d{1,2} \w+))$",
      ignorePatterns: [r"^Recent activity$"],
      decimalSeparator: ".",
      pendingWords: ["Pending"],
      voidWords: ["Declined"],
      creditWords: ["Refund"],
    );

void main() {
  ScanContext context = testScanContext();

  test("reads rows, headings and noise by the template", () {
    ScanTemplate t = meridianTemplate();
    expect(t.problems(), isEmpty);
    ScanRow row = t.readRow(["Starbucks", "12 dec", "-12.40 RON", "Pending"], context);
    expect(row.kind, ScanRowKind.transaction);
    expect(row.fields!.merchant, "Starbucks");
    expect(row.fields!.amount, -12.4);
    expect(row.fields!.currency, "ron");
    expect(row.fields!.date, DateTime(2026, 12, 12));
    expect(row.fields!.status, ExternalRowStatus.pending);

    expect(t.readRow(["Azi"], context).kind, ScanRowKind.heading);
    expect(t.readRow(["Azi"], context).headingDate, DateTime(2026, 12, 14));
    expect(t.readRow(["Recent activity"], context).kind, ScanRowKind.noise);
    expect(t.readRow(["Something else"], context).kind, ScanRowKind.noise);
    ScanRow bad = t.readRow(["Something else", "12"], context);
    expect(bad.kind, ScanRowKind.rejected);
    expect(bad.reason, ScanRejectReason.templateMismatch);
  });

  test("reads Python's named groups and references to them", () {
    ScanTemplate t = ScanTemplate(fields: {
      "amount": r"(?P<amount>[\d.]+) (?P<currency>[A-Z]{3})",
      "merchant": r"^(?P<merchant>\w+) \| (?P=merchant) ",
    }, decimalSeparator: ".");
    expect(t.problems(), isEmpty);
    expect(t.readRow(["Lidl", "Lidl 22", "9.50 RON"], context).fields!.merchant, "Lidl");
    expect(t.readRow(["Shop 5", "Shop 5 Kaufland", "9.50 RON"], context).fields!.merchant, "Shop 5");
  });

  test("reads a sign that the pattern leaves out", () {
    ScanTemplate t = ScanTemplate(fields: {
      "amount": r"(?<sign>-)?(?<amount>\d[\d.,]*) (?<currency>[A-Z]{3})",
      "merchant": r"^(?<merchant>[^|]+)",
    }, decimalSeparator: ".");
    double? amountOf(String text) => t.readRow(["Corner Shop", text], context).fields!.amount;
    expect(amountOf("+152.10 RON, 13 dec. 2026"), 152.1);
    expect(amountOf("-12.40 RON, 13 dec. 2026"), -12.4);
    expect(amountOf("\u221212.40 RON, 13 dec. 2026"), -12.4);
    expect(amountOf("12.40 RON, 13 dec. 2026"), -12.4);
    expect(t.readRow(["Corner Shop", "+152.10 RON"], context).fields!.signAssumed, isFalse);
  });

  test("tells the amount from a number in the merchant's name", () {
    ScanTemplate t = ScanTemplate(fields: {
      "amount": r"(?<sign>[+-])?(?<amount>\d[\d.,]*)\s*(?<currency>[A-Z]{3})",
      "merchant": r"^(?<merchant>[^|]+)",
    }, decimalSeparator: ".");
    for (String merchant in ["Shop 0031 NORTH C7", "Deals 12 EUR", "Shop 0031"]) {
      ScanFields f = t.readRow([merchant, "-113.41 RON, 13 dec. 2026"], context).fields!;
      expect(f.merchant, merchant);
      expect(f.amount, -113.41);
      expect(f.currency, "ron");
    }
    // Without a merchant pattern, a known currency decides.
    ScanTemplate amountOnly = ScanTemplate(fields: {"amount": t.fields["amount"]!}, decimalSeparator: ".");
    expect(amountOnly.readRow(["Shop 0031 NORTH", "+9.50 RON"], context).fields!.amount, 9.5);
    ScanRow unknown = amountOnly.readRow(["Shop", "9.50 XQZ"], context);
    expect(unknown.reason, ScanRejectReason.unknownCurrency);
  });

  test("reads classes of Unicode characters", () {
    ScanTemplate t = ScanTemplate(fields: {
      "amount": r"(?<sign>[\-+])(?<amount>[\d.]+) (?<currency>\p{Lu}{3})",
      "merchant": r"^(?<merchant>[\p{L} ]+)",
      // An escape that a Unicode pattern refuses.
      "note": r"\, (?<note>\w+)$",
    }, decimalSeparator: ".");
    expect(t.problems(), isEmpty);
    ScanFields f = t.readRow(["Brutăria Șase 12", "-9.50 RON, bread"], context).fields!;
    expect(f.merchant, "Brutăria Șase");
    expect(f.amount, -9.5);
    expect(f.note, "bread");
  });

  test("leaves the merchant category code out of the merchant, whatever the patterns say", () {
    ScanTemplate t = ScanTemplate(fields: {
      "amount": r"(?<sign>[-+])(?<amount>[\d.]+) (?<currency>[A-Z]{3})",
      "date": r"(?<date>\d+ [^\d\s]+ \d{4})$",
      "merchant": r"^(?<merchant>[^|]+)",
    }, decimalSeparator: ".");
    List<String> texts = ["Corner Shop (MCC=5411 Grocery Stores)", "-9.50 RON, 13 dec. 2026"];
    ScanFields f = t.readRow(texts, context).fields!;
    expect(f.merchant, "Corner Shop");
    expect(f.mcc, 5411);
    for (String merchant in ["Corner Shop", texts.first]) {
      expect(
        checkScanTemplate(
          t,
          [texts],
          [ExpectedScanRow(index: 0, kind: "transaction", amount: -9.5, currency: "RON", merchant: merchant)],
          context,
        ),
        isEmpty,
      );
    }
  });

  test("reads signs, sign words, void statuses and the decimal separator", () {
    ScanTemplate t = meridianTemplate();
    expect(t.readRow(["Shop", "12 dec", "+1,234.50 RON"], context).fields!.amount, 1234.5);
    ScanRow unsigned = t.readRow(["Shop", "12 dec", "9.50 RON"], context);
    expect(unsigned.fields!.amount, -9.5);
    expect(unsigned.fields!.signAssumed, true);
    expect(t.readRow(["Refund Shop", "12 dec", "9.50 RON"], context).fields!.amount, 9.5);
    expect(t.readRow(["Shop", "12 dec", "-9.50 RON", "Declined"], context).fields!.status,
        ExternalRowStatus.voided);
    ScanTemplate comma = ScanTemplate(
      fields: {"amount": r"(?<amount>[\d.,]+) (?<currency>[A-Z]{3})"},
      decimalSeparator: ",",
    );
    expect(comma.readRow(["1.234,50 RON"], context).fields!.amount, -1234.5);
  });

  test("an unknown currency or a missing one rejects the row", () {
    ScanTemplate t = meridianTemplate();
    expect(t.readRow(["Shop", "12 dec", "-9.50 ZZZ"], context).reason, ScanRejectReason.unknownCurrency);
    ScanTemplate noCurrency = ScanTemplate(fields: {"amount": r"(?<amount>[\d.]+)"});
    expect(noCurrency.readRow(["9.50"], context).fields!.currency, "ron");
    expect(noCurrency.readRow(["9.50"], testScanContext(accountCurrency: null)).reason,
        ScanRejectReason.noCurrency);
  });

  test("rejects templates that cannot be used", () {
    expect(ScanTemplate(fields: {"amount": r"(?<amount>[\d"}).problems(), isNotEmpty);
    expect(ScanTemplate(fields: {"amount": r"\d+"}).problems().single,
        "The amount pattern has no group named amount.");
    expect(ScanTemplate(fields: {"price": r"(?<price>\d+)"}).problems(), contains("Unknown field price."));
    expect(
        ScanTemplate(fields: {"amount": r"(?<amount>\d+)"}, decimalSeparator: ";").problems(), isNotEmpty);
    expect(ScanTemplate(fields: {"amount": r"(?<amount>\d+)"}, headingPattern: r"^\w+$").problems(),
        isNotEmpty);
  });

  test("rejects a repeat inside a repeated group in every kind of pattern", () {
    const Map<String, String> amount = {"amount": r"(?<amount>[\d.]+)"};
    List<ScanTemplate> slow = [
      ScanTemplate(fields: {"amount": r"(?<amount>(\d+\s*)+)$"}),
      ScanTemplate(fields: {...amount, "merchant": r"^(?P<merchant>(\w+ ?)+) \|"}),
      ScanTemplate(fields: amount, headingPattern: r"^(?<date>(\w+\s*)+)$"),
      ScanTemplate(fields: amount, ignorePatterns: [r"^Total", r"^(\w+\s*)*$"]),
    ];
    for (ScanTemplate t in slow) {
      expect(t.problems().single, contains("another unbounded repeat"));
    }
    expect(slow.last.problems().single, startsWith("Ignore pattern 2"));
    expect(ScanTemplate(fields: amount, ignorePatterns: [r"^(?:\w+\s)?Total"]).problems(), isEmpty);
  });

  test("accepts Python-style named groups", () {
    ScanTemplate t = ScanTemplate(fields: {"amount": r"(?P<amount>[\d.]+) (?P<currency>[A-Z]{3})"});
    expect(t.problems(), isEmpty);
    expect(t.readRow(["12.50 RON"], context).fields!.amount, -12.5);
  });

  test("round-trips through JSON", () {
    ScanTemplate t = meridianTemplate();
    ScanTemplate back = ScanTemplate.fromJson(t.toJson())!;
    expect(back.toJson(), t.toJson());
    expect(ScanTemplate.fromJson("nope"), isNull);
    expect(ScanTemplate.fromJson({"fields": 3}), isNull);
  });

  test("runs inside a scan session in place of the generic rules", () {
    ScanSession s = ScanSession(context: context, reader: meridianTemplate());
    s.add(listScreen(1, [
      ["Recent activity"],
      ["Azi"],
      ["Starbucks", "12 dec", "-12.40 RON"],
      ["Kaufland", "11 dec", "-140.00 RON"],
      ["Azi"],
    ]));
    ScanOutcome o = s.outcome;
    expect(o.transactions.length, 2);
    expect(o.transactions.first.fields!.merchant, "Starbucks");
  });

  group("fields without a pattern", () {
    ScanFields read(ScanTemplate t, List<String> texts) {
      expect(t.problems(), isEmpty);
      ScanRow row = t.readRow(texts, context);
      expect(row.kind, ScanRowKind.transaction, reason: "$texts: ${row.reason}");
      expect(row.texts, texts);
      return row.fields!;
    }

    test("are read by the built-in rules, and a template with nothing set reads like them", () {
      ScanTemplate nothing = ScanTemplate(fields: {});
      expect(nothing.isEmpty, isTrue);
      expect(nothing.problems(), isEmpty);
      expect(ScanTemplate(fields: {}, voidWords: ["Declined"]).isEmpty, isFalse);
      for (List<String> texts in [
        ["Azi"],
        ["Recent activity"],
        ["S", "Starbucks", "12 dec", "-12.40 RON", "Pending"],
        ["Hotel Alpen", "-10,00 EUR", "-50,00 RON", "MCC=7011"],
        ["Hotel Alpen", "-10,00 RON", "-50,00 RON"],
        ["Corner Shop", "-12.34 RON, 13 dec. 2026"],
        ["28", "DEC", "Category: Transport", "CITY TRANSPORT", "\u22123,00 RON"],
        ["DECEMBRIE 2026", "\u22122.310,40 RON"],
        ["Salary", "12 dec", "4.250,00", "RON"],
        ["Offer", "Save 10%"],
        ["Shop", "9.50 XQZ"],
      ]) {
        ScanRow a = nothing.readRow(texts, context), b = const GenericScanRowReader().readRow(texts, context);
        expect((a.kind, a.reason, a.headingDate, a.fields?.toJson().toString()),
            (b.kind, b.reason, b.headingDate, b.fields?.toJson().toString()), reason: "$texts");
      }
    });

    test("are read from the texts that the patterns leave", () {
      ScanTemplate merchant = ScanTemplate(fields: {"merchant": r"Card payment \| (?<merchant>[^|]+)"});
      ScanFields f = read(merchant, ["Card payment", "CITY TRANSPORT", "12 dec", "-3,00 RON", "Pending"]);
      expect((f.merchant, f.note, f.amount, f.date, f.status),
          ("CITY TRANSPORT", "Card payment", -3, DateTime(2026, 12, 12), ExternalRowStatus.pending));
      // A pattern that doesn't match leaves its field to the rules.
      expect(read(merchant, ["Bakery", "12 dec", "-3,00 RON"]).merchant, "Bakery");

      ScanTemplate date = ScanTemplate(fields: {"date": r"posted (?<date>\d{1,2} [^\d\s]+)"});
      f = read(date, ["Cafe Luna", "posted 12 dec by card", "-9,50 RON"]);
      expect((f.merchant, f.dateText, f.date, f.amount), ("Cafe Luna", "12 dec", DateTime(2026, 12, 12), -9.5));

      ScanTemplate note = ScanTemplate(fields: {"note": r"^(?<note>[^|]+)"});
      f = read(note, ["Order 4417", "Cafe Luna", "12 dec", "-9,50 RON"]);
      expect((f.merchant, f.note), ("Cafe Luna", "Order 4417"));
    });

    test("leave a row out when the amount pattern doesn't match it", () {
      ScanTemplate t = ScanTemplate(fields: {"amount": r"paid (?<amount>[\d.,]+ RON)"});
      expect(read(t, ["Cafe Luna", "12 dec", "paid 9,50 RON"]).amount, -9.5);
      expect(t.readRow(["Cafe Luna", "12 dec", "-9,50 RON"], context).reason, ScanRejectReason.templateMismatch);
    });

    test("an amount pattern reads a row that the rules take for a balance, but no balance and no month", () {
      ScanTemplate t = ScanTemplate(fields: {
        "merchant": r"^(?<merchant>[^|]+?) \|",
        "amount": r"(?:Sold )?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})",
      });
      const List<String> sold = ["Corner Shop", "Sold 45.00 RON", "12 dec"];
      expect(const GenericScanRowReader().readRow(sold, context).kind, ScanRowKind.noise);
      ScanRow row = t.readRow(sold, context);
      expect(row.kind, ScanRowKind.transaction);
      expect((row.fields!.merchant, row.fields!.amount, row.fields!.date), ("Corner Shop", -45, DateTime(2026, 12, 12)));
      for (List<String> other in const [
        ["Sold disponibil 2.145,30 RON"],
        ["12 dec", "Sold 2.145,30 RON"],
        ["DECEMBRIE 2026", "-2.310,40 RON"],
      ]) {
        expect(const GenericScanRowReader().readRow(other, context).kind, ScanRowKind.noise, reason: other.join(" | "));
        expect(t.readRow(other, context).kind, ScanRowKind.noise, reason: other.join(" | "));
      }
    });

    test("a pattern takes its own text, not an equal one before it", () {
      ScanTemplate t = ScanTemplate(fields: {"amount": r"^\d+ \| \w+ \| .+ \| (?<amount>(?:[\d.,]|')+) RON$"});
      ScanRow day = t.readRow(["9", "DEC", "Cafe Luna", "9 RON"], context);
      expect((day.fields!.date, day.fields!.merchant, day.fields!.amount), (DateTime(2026, 12, 9), "Cafe Luna", -9));
      ScanRow shop = t.readRow(["9", "DEC", "Fuel Station 14", "14 RON"], context);
      expect((shop.fields!.merchant, shop.fields!.amount), ("Fuel Station 14", -14));
    });

    test("an amount's group can hold the whole amount, in either order", () {
      ScanTemplate t = ScanTemplate(fields: {"amount": r"(?<amount>[^|]*RON[^|]*)"});
      for (MapEntry<String, double> e in {
        "-12,00 RON": -12.0,
        "RON -12,00": -12.0,
        "\u2212RON 1.012,00": -1012.0,
        "+12,00 RON": 12.0,
        "RON 12,00": -12.0,
      }.entries) {
        ScanFields f = read(t, ["Cafe Luna", "12 dec", e.key]);
        expect((f.amount, f.currency, f.merchant, f.note), (e.value, "ron", "Cafe Luna", null), reason: e.key);
      }
      // A pattern for the digits alone finds the sign and the currency next to them.
      ScanTemplate digits = ScanTemplate(fields: {"amount": r"(?<amount>\d+,\d\d)"});
      for (String text in ["-12,00 EUR", "EUR -12,00", "-EUR 12,00"]) {
        ScanFields f = read(digits, ["Cafe Luna", "12 dec", text]);
        expect((f.amount, f.currency, f.merchant, f.note), (-12, "eur", "Cafe Luna", null), reason: text);
      }
      expect(read(digits, ["Cafe Luna", "12 dec", "12,00", "EUR"]).currency, "eur");
    });

    test("two amounts are told apart by the account's currency and by the patterns", () {
      ScanTemplate both = ScanTemplate(fields: {"amount": r"(?<amount>-[\d.,]+) (?<currency>[A-Z]{3})"});
      for (List<String> texts in [
        ["Hotel Alpen", "-10,00 EUR", "-50,00 RON", "12 dec"],
        ["Hotel Alpen", "-50,00 RON", "-10,00 EUR", "12 dec"],
      ]) {
        ScanFields f = read(both, texts);
        expect((f.amount, f.currency, f.originalAmount, f.originalCurrency, f.merchant, f.note),
            (-50, "ron", -10, "eur", "Hotel Alpen", null));
      }
      // The currency next to the number counts also when the pattern leaves it out.
      ScanTemplate digits = ScanTemplate(fields: {"amount": r"(?<amount>-?\d+,\d\d)"});
      ScanFields own = read(digits, ["Rate 05,80 plan", "-10,00 EUR", "-50,00 RON", "12 dec"]);
      expect((own.amount, own.currency, own.merchant), (-50, "ron", "Rate 05,80 plan"));
      // Two amounts of one currency need a pattern: for the amount, or for what the other one is.
      List<String> balance = ["Cafe Luna", "12 dec", "-9,50 RON", "100,00 RON"];
      expect(const GenericScanRowReader().readRow(balance, context).reason, ScanRejectReason.twoAmounts);
      ScanFields f = read(ScanTemplate(fields: {"balanceAfter": r"(?<amount>[\d.,]+ RON)$"}), balance);
      expect((f.amount, f.balanceAfter, f.note), (-9.5, 100, null));
      f = read(ScanTemplate(fields: {"amount": r"dec \| (?<amount>[^|]+)"}), balance);
      expect((f.amount, f.balanceAfter, f.note), (-9.5, null, null));
      // An original amount in the account's currency is none.
      f = read(ScanTemplate(fields: {"originalAmount": r"(?<amount>[\d.,]+) (?<currency>[A-Z]{3})"}),
          ["Cafe Luna", "12 dec", "-9,50 RON"]);
      expect((f.amount, f.originalAmount), (-9.5, null));
    });

    test("a payment in one text is read whole, whichever part a pattern takes", () {
      const String amount = "-12.34 RON", date = "13 dec. 2026", name = "Corner Shop";
      Map<String, Map<String, String>> patterns = {
        "none": {},
        "date": {"date": r"(?<date>\d+ [^\d\s]+ \d{4})"},
        "amount": {"amount": r"(?<amount>-[\d.]+ RON)"},
        "merchant": {"merchant": r"(?<merchant>Corner [^,|]+)"},
      };
      for (List<String> parts in [
        [name, amount, date],
        [date, name, amount],
        [amount, date, name],
        [name, date, amount],
      ]) {
        for (MapEntry<String, Map<String, String>> p in patterns.entries) {
          ScanFields f = read(ScanTemplate(fields: p.value), [parts.join(", ")]);
          expect((f.merchant, f.amount, f.currency, f.date, f.note), (name, -12.34, "ron", DateTime(2026, 12, 13), null),
              reason: "$parts, pattern for ${p.key}");
        }
      }
    });

    test("a date pattern takes only what reads as a date", () {
      ScanTemplate loose = ScanTemplate(fields: {"date": r"(?<date>\d{1,2}\s+[A-Za-z]{3})"});
      ScanFields f = read(loose, ["Cafe Luna", "-500,00 RON", "12 dec"]);
      expect((f.date, f.amount, f.merchant, f.note), (DateTime(2026, 12, 12), -500, "Cafe Luna", null));
      f = read(loose, ["28", "DEC", "Cafe Luna", "-500,00 RON"]);
      expect((f.date, f.amount, f.merchant), (DateTime(2025, 12, 28), -500, "Cafe Luna"));
      ScanTemplate first = ScanTemplate(fields: {"merchant": r"^(?<merchant>[^|]+ \| [^|]+)"});
      f = read(first, ["28", "DEC", "Cafe Luna", "-500,00 RON"]);
      expect((f.date, f.merchant), (DateTime(2025, 12, 28), "Cafe Luna"));
    });

    test("a date can span several texts, and the total of a month is no payment", () {
      ScanTemplate t = ScanTemplate(fields: {
        "date": r"^(?<date>\d{1,2} \| [^\d\s|]+)",
        "merchant": r"Payment \| (?<merchant>[^|]+)",
        "amount": r"(?<amount>[^|]+)$",
      });
      ScanFields f = read(t, ["28", "DEC", "Payment", "CAFE LUNA", "\u22129,50 RON"]);
      expect((f.date, f.dateText, f.merchant, f.amount), (DateTime(2025, 12, 28), "28 DEC", "CAFE LUNA", -9.5));
      expect(t.readRow(["DECEMBRIE 2026", "\u22122.310,40 RON"], context).kind, ScanRowKind.noise);
      expect(t.readRow(["12 December"], context).kind, ScanRowKind.heading);
    });

    test("follow the words that the template gives", () {
      ScanTemplate t = ScanTemplate(fields: {}, creditWords: ["Top-up"], debitWords: ["Refund fee"], pendingWords: ["Blocked"], voidWords: ["Undone"]);
      expect(read(t, ["Top-up", "12 dec", "9,50 RON"]).amount, 9.5);
      expect(read(t, ["Refund fee", "12 dec", "9,50 RON"]).amount, -9.5);
      ScanFields f = read(t, ["Cafe Luna", "12 dec", "-9,50 RON", "Blocked"]);
      expect((f.status, f.note), (ExternalRowStatus.pending, null));
      expect(read(t, ["Cafe Luna", "12 dec", "-9,50 RON", "Undone"]).status, ExternalRowStatus.voided);
      ScanTemplate unsigned = ScanTemplate(fields: {}, unsignedIsCredit: true);
      f = read(unsigned, ["Cafe Luna", "12 dec", "9,50 RON"]);
      expect((f.amount, f.signAssumed), (9.5, true));
      expect(read(unsigned, ["Cafe Luna", "12 dec", "-9,50 RON"]).amount, -9.5);
    });
  });

  group("self-check against Gemini's parse", () {
    List<List<String>> samples = [
      ["Azi"],
      ["Starbucks", "12 dec", "-12.40 RON", "Pending"],
      ["Kaufland", "11 dec", "+140.00 RON"],
    ];
    List<ExpectedScanRow> expected = [
      const ExpectedScanRow(index: 0, kind: "heading", dateText: "Azi"),
      const ExpectedScanRow(
        index: 1,
        kind: "transaction",
        dateText: "12 dec",
        amount: -12.4,
        currency: "ron",
        merchant: "Starbucks",
        status: "pending",
      ),
      const ExpectedScanRow(
        index: 2,
        kind: "transaction",
        dateText: "11 dec",
        amount: 140,
        currency: "RON",
        merchant: "KAUFLAND",
        status: "booked",
      ),
    ];

    test("passes when every field agrees", () {
      expect(checkScanTemplate(meridianTemplate(), samples, expected, context), isEmpty);
    });

    test("lists every disagreeing field", () {
      List<ExpectedScanRow> wrong = [
        expected[0],
        const ExpectedScanRow(
          index: 1,
          kind: "transaction",
          dateText: "13 dec",
          amount: 12.4,
          merchant: "Starbucks",
          status: "booked",
        ),
        const ExpectedScanRow(index: 2, kind: "noise"),
      ];
      List<ScanDisagreement> d = checkScanTemplate(meridianTemplate(), samples, wrong, context);
      expect(d.map((e) => "${e.index}:${e.field}").toList(), ["1:date", "1:amount", "1:status", "2:kind"]);
      expect(d.first.toString(), contains("Row 2"));
    });

    test("checks masked samples whose dates are impossible", () {
      ScanContext masked = ScanContext(today: DateTime(2026, 12, 14), words: testDateWords, accountCurrency: "ron", maskedSamples: true);
      List<List<String>> maskedSamples = [
        ["37 dec"],
        ["Starbucks", "58 dec", "-73.40 RON"],
      ];
      ScanTemplate t = ScanTemplate(
        fields: {
          "merchant": r"^(?<merchant>[^|]+?) \|",
          "amount": r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})",
          "date": r"\| (?<date>\d{1,2} \w+) \|",
        },
        headingPattern: r"^(?<date>\d{1,2} \w+)$",
        decimalSeparator: ".",
      );
      List<ExpectedScanRow> want = const [
        ExpectedScanRow(index: 0, kind: "heading", dateText: "37 dec"),
        ExpectedScanRow(
            index: 1, kind: "transaction", dateText: "58 dec", amount: -73.4, currency: "RON", merchant: "Starbucks"),
      ];
      expect(checkScanTemplate(t, maskedSamples, want, masked), isEmpty);
      expect(checkScanTemplate(t, maskedSamples, want, context), isNotEmpty);
    });

    test("reports a sample that Gemini did not parse", () {
      List<ScanDisagreement> d =
          checkScanTemplate(meridianTemplate(), samples, expected.sublist(0, 2), context);
      expect(d.single.index, 2);
    });
  });
}
