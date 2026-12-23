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
    ScanRow bad = t.readRow(["Something else"], context);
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
    expect(t.readRow(["Lidl", "Kaufland 22", "9.50 RON"], context).fields!.merchant, isNull);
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
    expect(ScanTemplate(fields: {}).problems(), contains("The template has no amount pattern."));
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
      ScanContext masked = ScanContext(today: DateTime(2026, 12, 14), accountCurrency: "ron", maskedSamples: true);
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
