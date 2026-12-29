import 'dart:convert';

import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/scanTemplateSession.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/scan_fixtures.dart';

// Invented rows of an invented app: merchant, day and month, amount, then a status.
final List<List<String>> invented = [
  ["Recent activity"],
  ["Starbucks", "12 dec", "-12.40 RON", "Pending"],
  ["Kaufland", "11 dec", "-83.15 RON"],
  ["Azi"],
  ["Salary", "10 dec", "+4,250.00 RON"],
];

Map<String, Object?> templateJson({String amount = r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})"}) => {
      "amount_pattern": amount,
      "original_amount_pattern": null,
      "date_pattern": r"\| (?<date>\d{1,2} \w+)(?: \||$)",
      "merchant_pattern": r"^(?<merchant>[^|]+?) \|",
      "note_pattern": null,
      "status_pattern": r"(?<status>Pending)$",
      "mcc_pattern": null,
      "balance_after_pattern": null,
      "heading_pattern": r"^(?<date>Azi)$",
      "ignore_patterns": [r"^Recent activity$"],
      "decimal_separator": ".",
      "debit_words": <String>[],
      "credit_words": <String>[],
      "pending_words": ["Pending"],
      "void_words": <String>[],
      "unsigned_is_credit": false,
    };

// Answers as Gemini would, from the rows the request carries: what is on the masked rows.
Map<String, Object?> answerFor(List<List<String>> shown, {Map<String, Object?>? template, int? wrongAmountRow}) {
  List<Map<String, Object?>> rows = [];
  for (int i = 0; i < shown.length; i++) {
    List<String> texts = shown[i];
    String joined = texts.join(" | ");
    if (texts.length == 1 && texts.single == "Recent activity") {
      rows.add({"row": i + 1, "kind": "noise"});
    } else if (texts.length == 1) {
      rows.add({"row": i + 1, "kind": "heading", "date_text": texts.single});
    } else {
      RegExpMatch m = RegExp(r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})").firstMatch(joined)!;
      double amount = double.parse(m.namedGroup("amount")!.replaceAll(",", ""));
      if (m.namedGroup("sign") != "+") amount = -amount;
      if (wrongAmountRow == i) amount += 1;
      rows.add({
        "row": i + 1,
        "kind": "transaction",
        "date_text": texts[1],
        "amount": amount,
        "currency": m.namedGroup("currency"),
        "merchant": texts[0],
        "status": joined.endsWith("Pending") ? "pending" : "booked",
      });
    }
  }
  return {"template": template ?? templateJson(), "rows": rows};
}

ScanTemplateSession newSession({bool mask = true}) => ScanTemplateSession(
      samples: invented,
      context: testScanContext(),
      accountCurrency: "ron",
      maskSeed: 42,
      mask: mask,
    );

ScanRow rejectedRow(List<String> texts, ScanRejectReason reason) =>
    ScanRow(texts: texts, kind: ScanRowKind.rejected, reason: reason);

ScanRow noiseRow(List<String> texts) => ScanRow(texts: texts, kind: ScanRowKind.noise);

ScreenReading reading({required List<ScanRow> rows}) =>
    ScreenReading(sequence: 1, verdict: ScanScreenVerdict.mostRowsUnparsed, rows: rows);

void main() {
  group("masking", () {
    test("changes every digit and day, and keeps the shape of every text", () {
      List<List<String>> masked = maskScanSamples(invented, testDateWords, seed: 7);
      for (int i = 0; i < invented.length; i++) {
        for (int j = 0; j < invented[i].length; j++) {
          String a = invented[i][j];
          String b = masked[i][j];
          expect(b.length, a.length);
          for (int k = 0; k < a.length; k++) {
            bool digit = RegExp(r'\d').hasMatch(a[k]);
            if (digit) {
              expect(b[k], isNot(a[k]));
              expect(RegExp(r'\d').hasMatch(b[k]), true);
            } else {
              expect(b[k], a[k]);
            }
          }
        }
      }
      expect(maskScanSamples(invented, testDateWords, seed: 7), masked);
    });

    test("the request carries the masked rows and none of the real digits", () {
      ScanTemplateSession session = newSession();
      String body = jsonEncode(GeminiClient.encodeBody(session.buildRequest(model: "m")));
      expect(body, isNot(contains("12.40")));
      expect(body, isNot(contains("4,250.00")));
      expect(body, contains("Starbucks"));
      expect(body, contains("RON"));
    });

    test("the request says what the built-in rules read from the masked rows", () {
      ScanTemplateSession session = newSession();
      List<String> lines = session.buildRequest(model: "m").data[1].split("\n");
      expect(lines, hasLength(invented.length + 1));
      expect(lines[1], "[1] noise");
      expect(lines[2], allOf(startsWith("[2] transaction, date "), contains("merchant Starbucks"), endsWith("status pending")));
      expect(lines[2], contains("amount ${session.samples[1][2].split(" ").first}"));
      expect(lines[4], "[4] heading, date Azi");
    });

    test("a date that two texts print stays a real date", () {
      List<List<String>> rows = [
        for (int day in [3, 14, 28]) ["$day", "DEC", "Cafe Luna", "-9,50 RON"],
      ];
      List<List<String>> masked = maskScanSamples(rows, testDateWords, seed: 7);
      for (int i = 0; i < rows.length; i++) {
        expect(masked[i][0], isNot(rows[i][0]));
        expect(masked[i][0].length, rows[i][0].length);
        expect(int.parse(masked[i][0]), inInclusiveRange(1, 28));
        expect(masked[i].sublist(1, 3), ["DEC", "Cafe Luna"]);
        expect(masked[i][3], isNot(rows[i][3]));
      }
    });

    test("turning masking off sends the real rows", () {
      ScanTemplateSession session = newSession(mask: false);
      String body = jsonEncode(GeminiClient.encodeBody(session.buildRequest(model: "m")));
      expect(body, contains("12.40"));
    });
  });

  group("picking samples", () {
    test("takes the screen with the most rejected rows that hold a digit", () {
      ScreenReading good = reading(
        rows: [
          for (int i = 0; i < 3; i++)
            rejectedRow(["Row $i", "no digits here"], ScanRejectReason.templateMismatch),
        ],
      );
      ScreenReading worse = reading(
        rows: [
          noiseRow(["Header"]),
          for (int i = 0; i < 4; i++)
            rejectedRow(["Item $i", "${i + 10} xyz"], ScanRejectReason.noAmount),
        ],
      );
      List<List<String>> picked = pickScanSamples([good, worse]);
      expect(picked.first, ["Header"]);
      expect(picked.length, 5);
    });

    test("passes over a PIN pad with more rejected rows than the list", () {
      ScreenReading pad = reading(
        rows: [for (int i = 0; i < 10; i++) rejectedRow(["$i"], ScanRejectReason.noAmount)],
      );
      ScreenReading list = reading(
        rows: [
          for (int i = 0; i < 3; i++) rejectedRow(["Shop $i", "paid 1$i.50"], ScanRejectReason.noAmount),
        ],
      );
      expect(pickWorstScanScreen([pad, list]), same(list));
      expect(pickScanSamples([pad, list]), hasLength(3));
      expect(pickWorstScanScreen([pad]), isNull);
      expect(pickScanSamples([pad]), isEmpty);
    });

    test("returns nothing when no row was rejected", () {
      expect(pickScanSamples([reading(rows: [noiseRow(["x"])])]), isEmpty);
    });

    test("never returns more rows than the limit", () {
      ScreenReading many = reading(
        rows: [
          for (int i = 0; i < 30; i++) rejectedRow(["Item $i", "$i"], ScanRejectReason.noAmount),
        ],
      );
      expect(pickScanSamples([many]).length, scanSampleLimit);
    });
  });

  group("evaluating an answer", () {
    test("accepts a template that agrees with Gemini's own parse", () {
      ScanTemplateSession session = newSession();
      ScanTemplateAttempt attempt = session.evaluate(answerFor(session.samples));
      expect(attempt.rejection?.toJson(), isNull);
      expect(attempt.accepted, true);
      expect(session.accepted, same(attempt));
      expect(session.canRepair, false);
    });

    test("keeps the latest template that the model wrote, also one that was rejected", () {
      ScanTemplateSession session = newSession();
      expect(session.drafted, isNull);
      // The pattern doesn't compile, and the answer lacks its rows.
      session.evaluate({
        "template": {...templateJson(amount: r"(?<amount>\d+"), "debit_words": "Plata", "decimal_separator": 3},
      });
      expect(session.attempts.single.accepted, isFalse);
      expect(session.drafted!.fields["amount"], r"(?<amount>\d+");
      expect(session.drafted!.debitWords, isEmpty);
      expect(session.drafted!.decimalSeparator, "auto");
      // An answer without a template leaves the one before.
      session.evaluate({"rows": []});
      expect(session.drafted!.fields["amount"], r"(?<amount>\d+");
    });

    test("rejects an answer that does not follow the schema, and asks once more", () {
      ScanTemplateSession session = newSession();
      ScanTemplateAttempt attempt = session.evaluate({"template": {}, "rows": []});
      expect(attempt.rejection!.kind, ScanTemplateRejectionKind.schema);
      expect(session.canRepair, true);
      expect(session.accepted, isNull);
    });

    test("rejects a pattern that does not compile", () {
      ScanTemplateSession session = newSession();
      ScanTemplateAttempt attempt =
          session.evaluate(answerFor(session.samples, template: templateJson(amount: r"(?<amount>[\d")));
      expect(attempt.rejection!.kind, ScanTemplateRejectionKind.format);
    });

    Map<String, Object?> withoutHeadings({String? date}) => templateJson()
      ..["date_pattern"] = date
      ..["heading_pattern"] = null
      ..["ignore_patterns"] = [r"^Recent activity$", r"^Azi$"];

    test("reads the dates of the rows without a date pattern", () {
      ScanTemplateSession session = newSession();
      Map<String, Object?> answer = answerFor(session.samples, template: withoutHeadings());
      for (Map row in answer["rows"] as List) {
        if (row["kind"] == "heading") row["kind"] = "noise";
        row["date_text"] = null;
      }
      ScanTemplateAttempt attempt = session.evaluate(answer);
      expect(attempt.rejection?.toJson(), isNull);
      for (int i in [1, 2, 4]) {
        expect(attempt.template!.readRow(invented[i], testScanContext()).date, isNotNull);
      }
    });

    test("accepts a template with nothing set when the built-in rules read every row right", () {
      ScanTemplateSession session = newSession();
      ScanTemplateAttempt attempt = session.evaluate(answerFor(session.samples, template: {
        for (String key in templateJson().keys)
          key: switch (key) {
            "decimal_separator" => "auto",
            "unsigned_is_credit" => false,
            _ when key.endsWith("_words") || key == "ignore_patterns" => <String>[],
            _ => null,
          },
      }));
      expect(attempt.rejection?.toJson(), isNull);
      expect(attempt.template!.isEmpty, isTrue);
    });

    test("settles the decimal separator, the currency's name and a missing separator by itself", () {
      ScanTemplateSession session = newSession();
      Map<String, Object?> answer =
          answerFor(session.samples, template: templateJson()..["decimal_separator"] = ",");
      for (Map row in answer["rows"] as List) {
        if (row["amount"] is double) row["amount"] = ((row["amount"] as double) * 100).roundToDouble();
        if (row["currency"] != null) row["currency"] = "lei";
      }
      ScanTemplateAttempt attempt = session.evaluate(answer);
      expect(attempt.rejection?.toJson(), isNull);
      expect(attempt.template!.decimalSeparator, ".");
    });

    test("rejects a template that leaves a payment without the date it prints", () {
      ScanTemplateSession sessionOf(List<List<String>> samples) => ScanTemplateSession(
            samples: samples,
            context: testScanContext(),
            accountCurrency: "ron",
            maskSeed: 42,
            mask: false,
          );
      Map<String, Object?> answer({String? date, String? firstKind}) => {
            "template": {
              for (String key in ["ignore_patterns", "debit_words", "credit_words", "pending_words", "void_words"])
                key: <String>[],
              "decimal_separator": ".",
              "unsigned_is_credit": false,
              "date_pattern": date,
            },
            "rows": [
              for (int i = 0; i < 2; i++)
                if (i == 0 && firstKind != null)
                  {"row": 1, "kind": firstKind}
                else
                  {"row": i + 1, "kind": "transaction", "amount": -10.5, "currency": "RON", "merchant": "Shop"},
            ],
          };
      // Neither the rules nor Gemini's own parse see the date.
      ScanTemplateSession session = sessionOf([
        for (int i = 0; i < 2; i++) ["Shop", "posted 1$i dec by card", "-10.50 RON"],
      ]);
      List<ScanDisagreement> missed = session.evaluate(answer()).rejection!.disagreements;
      expect(missed.map((d) => (d.index, d.field, d.expected)), [
        (0, "date", 'the date in "posted 10 dec by card"'),
        (1, "date", 'the date in "posted 11 dec by card"'),
      ]);
      expect(session.evaluate(answer(date: r"posted (?<date>\d{1,2} [^\d\s]+)")).rejection?.toJson(), isNull);
      // Headings give the date, and a row can print none at all.
      expect(
        sessionOf([
          ["Azi"],
          ["Shop", "posted 10 dec by card", "-10.50 RON"],
        ]).evaluate(answer(firstKind: "heading")).rejection?.toJson(),
        isNull,
      );
      expect(
        sessionOf([
          for (int i = 0; i < 2; i++) ["Shop", "Ref TX2026$i", "-10.50 RON"],
        ]).evaluate(answer()).rejection?.toJson(),
        isNull,
      );
    });

    test("rejects a date pattern that names the month, when only the pattern finds the date", () {
      ScanTemplateSession session = ScanTemplateSession(
        samples: [
          for (int i = 0; i < 3; i++) ["Shop $i", "posted 1$i dec by card", "-1$i.50 RON"],
        ],
        context: testScanContext(),
        accountCurrency: "ron",
        maskSeed: 42,
        mask: false,
      );
      Map<String, Object?> answerWith(String pattern) => {
            "template": {
              for (String key in ["ignore_patterns", "debit_words", "credit_words", "pending_words", "void_words"])
                key: <String>[],
              "decimal_separator": ".",
              "unsigned_is_credit": false,
              "date_pattern": pattern,
            },
            "rows": [
              for (int i = 0; i < 3; i++)
                {"row": i + 1, "kind": "transaction", "date_text": "1$i dec", "amount": -10.5 - i, "currency": "RON", "merchant": "Shop $i"},
            ],
          };
      ScanTemplateAttempt named = session.evaluate(answerWith(r"posted (?<date>\d{1,2} dec)"));
      expect(named.rejection?.kind, ScanTemplateRejectionKind.disagrees);
      expect(named.rejection!.disagreements.map((d) => d.field).toSet(), {"date in a later month"});
      expect(named.rejection!.disagreements.first.expected, endsWith(" jan"));
      expect(session.evaluate(answerWith(r"posted (?<date>\d{1,2} [^\d\s]+)")).rejection?.toJson(), isNull);
    });

    test("corrects a pattern without its group and a dot that not every month has", () {
      Map<String, String> corrected = {
        r"(?<date>\d+ [^\d\s]+\. \d{4})": r"(?<date>\d+ [^\d\s]+\.? \d{4})",
        r"(?<date>\d+\s[a-z]{3}\.\s\d+)": r"(?<date>\d+\s[a-z]{3}\.?\s\d+)",
        r"\d+ \w+\. \d+": r"(?<date>\d+ \w+\.? \d+)",
        r"\| (?<date>[A-Za-z]+\.? \d+)": r"\| (?<date>[A-Za-z]+\.? \d+)",
        r"(?<date>\d{2}\s+[^\d\s]+ \d{4})": r"(?<date>\d{1,2}\s+[^\d\s]+ \d{4})",
        r"(?<date>\d\d \w+ \d{4})": r"(?<date>\d{1,2} \w+ \d{4})",
        // The dots and the two digits of a numeric date stay.
        r"(?<date>\d{2}\.\d{2}\.\d{4})": r"(?<date>\d{2}\.\d{2}\.\d{4})",
        r"(?<date>[0-9]{2}\.[0-9]{2}\.\d{4})": r"(?<date>[0-9]{2}\.[0-9]{2}\.\d{4})",
      };
      for (MapEntry<String, String> e in corrected.entries) {
        ScanTemplate t = scanTemplateFromAnswer(
            {"template": templateJson()..["date_pattern"] = e.key..["merchant_pattern"] = r"^[^|]+"});
        expect(t.fields["date"], e.value);
        expect(t.fields["merchant"], r"(?<merchant>^[^|]+)");
        expect(t.problems(), isEmpty);
      }
    });

    test("leaves out a list that isn't on the screen or that is found without it", () {
      ScanSnapshot screen = ScanSnapshot(
        sequence: 1,
        timeMs: 0,
        package: "ro.example.meridian",
        root: ScanNode(children: [
          // A longer list than the transactions.
          ScanNode(cls: "android.view.View", viewId: "menu", scrollable: true, children: [
            for (int i = 0; i < 12; i++) label("Entry $i"),
          ]),
          ScanNode(cls: "android.view.View", viewId: "history", scrollable: true, children: [
            for (List<String> texts in invented) listRow(texts),
          ]),
        ]),
      );
      String? listOf(ScanSnapshot? structure, String viewId) {
        ScanTemplateSession session = ScanTemplateSession(
            samples: invented,
            context: testScanContext(),
            accountCurrency: "ron",
            maskSeed: 42,
            structure: structure);
        ScanTemplateAttempt attempt = session.evaluate(
            answerFor(session.samples, template: templateJson()..["list_view_id"] = viewId));
        expect(attempt.rejection?.toJson(), isNull);
        return attempt.template!.listViewId;
      }

      expect(listOf(screen, "history"), "history");
      expect(listOf(screen, "menu"), isNull);
      expect(listOf(screen, "missing"), isNull);
      expect(listOf(null, "history"), isNull);
    });

    test("reads a date that shares its text with the amount, whatever its pattern misses", () {
      List<List<String>> samples = [
        for (int i = 0; i < 4; i++) ["Shop $i", "-1$i.50 RON, 1$i dec. 2026"],
      ];
      ScanTemplateSession session = ScanTemplateSession(
          samples: samples, context: testScanContext(), accountCurrency: "ron", maskSeed: 42, mask: false);
      Map<String, Object?> answerWith(String? datePattern) => {
            "template": templateJson()
              ..["amount_pattern"] = r"(?<sign>[-+])(?<amount>[\d.,]+) (?<currency>[A-Z]{3})"
              ..["merchant_pattern"] = r"^(?<merchant>[^|]+)"
              ..["heading_pattern"] = null
              ..["status_pattern"] = null
              ..["date_pattern"] = datePattern,
            "rows": [
              for (int i = 0; i < 4; i++)
                {"row": i + 1, "kind": "transaction", "amount": -10.5 - i, "currency": "RON", "merchant": "Shop $i"},
            ],
          };
      for (String? pattern in [
        null,
        r"(?<date>\d+ dec\. \d+)",
        // Not every short name has a dot, and Romanian writes September with four letters.
        r"(?<date>\d+ [^ ]+[.] \d{4})",
        r"(?<date>\d+ [a-z]{3}\.? \d{4})",
        r"(?<date>\d+ [^\d\s]+ \d{4})",
      ]) {
        ScanTemplateAttempt attempt = session.evaluate(answerWith(pattern));
        expect(attempt.rejection?.toJson(), isNull, reason: pattern);
        ScanRow later = attempt.template!.readRow(["Shop 1", "-11.50 RON, 11 sept. 2027"], testScanContext());
        expect((later.date, later.fields!.merchant), (DateTime(2027, 9, 11), "Shop 1"), reason: pattern);
      }
    });

    // An app that lists shared costs: the rows of payments between people have no amount of their own.
    const List<List<String>> shared = [
      ["Dec", "14", "Corner Shop", "you owe", "Ana paid 40,00 RON", "20,00 RON"],
      ["Dec", "12", "Ana paid Dan 209,07 RON"],
      ["Dec", "10", "Book Nook", "you get", "You paid 30,00 RON", "15,00 RON"],
    ];
    Map<String, Object?> sharedAnswer({String second = "noise", List<String> ignore = const []}) => {
          "template": {
            ...templateJson(amount: r"(?<sign>you (?:owe|get)) \| [^|]+ \| (?<amount>\d[\d.,]*) (?<currency>[A-Z]{3})$"),
            "date_pattern": null,
            "merchant_pattern": null,
            "status_pattern": null,
            "heading_pattern": null,
            "ignore_patterns": ignore,
            "decimal_separator": ",",
            "debit_words": ["you owe"],
            "credit_words": ["you get"],
          },
          "rows": [
            {"row": 1, "kind": "transaction", "date_text": "Dec | 14", "amount": -20.0, "currency": "RON"},
            {"row": 2, "kind": second},
            {"row": 3, "kind": "transaction", "date_text": "Dec | 10", "amount": 15.0, "currency": "RON"},
          ],
        };
    ScanTemplateSession sharedSession() => ScanTemplateSession(
          samples: shared,
          context: testScanContext(),
          accountCurrency: "ron",
          maskSeed: 42,
          mask: false,
        );

    test("accepts a template that leaves out as unread what Gemini calls noise", () {
      ScanTemplateAttempt attempt = sharedSession().evaluate(sharedAnswer());
      expect(attempt.rejection?.toJson(), isNull);
      expect(attempt.template!.readRow(shared[1], testScanContext()).kind, ScanRowKind.rejected);
      // The amounts print no sign, so the words of the template give the direction.
      expect([for (int i in [0, 2]) attempt.template!.readRow(shared[i], testScanContext()).fields!.amount], [-20.0, 15.0]);
    });

    test("rejects a template that leaves out what Gemini calls a payment, and says that it was left out", () {
      ScanTemplateSession session = sharedSession();
      ScanDisagreement missed = session.evaluate(sharedAnswer(second: "transaction")).rejection!.disagreements.single;
      expect((missed.index, missed.field), (1, "kind"));
      AiRequest repair = session.buildRequest(model: "gemini-test");
      expect(repair.data.last, contains("Row 2: kind should be transaction, but the row could not be read"));
    });

    test("rejects a template that reads a payment from what Gemini calls noise, and names the pattern to add", () {
      ScanTemplateSession session = sharedSession();
      Map<String, Object?> answer = sharedAnswer();
      ((answer["rows"] as List).first as Map)["kind"] = "noise";
      ScanDisagreement read = session.evaluate(answer).rejection!.disagreements.single;
      expect((read.index, read.actual), (0, "transaction"));
      expect(session.buildRequest(model: "gemini-test").data.last, contains("to ignore_patterns"));
    });

    test("rejects a template whose result differs from Gemini's parse", () {
      ScanTemplateSession session = newSession();
      ScanTemplateAttempt attempt = session.evaluate(answerFor(session.samples, wrongAmountRow: 2));
      expect(attempt.rejection!.kind, ScanTemplateRejectionKind.disagrees);
      expect(attempt.rejection!.disagreements.single.field, "amount");
      expect(attempt.rejection!.disagreements.single.index, 2);
    });
  });

  group("the repair round", () {
    test("carries the previous answer and what was wrong, and the same masked rows", () {
      ScanTemplateSession session = newSession();
      AiRequest first = session.buildRequest(model: "m");
      session.evaluate(answerFor(session.samples, wrongAmountRow: 2));
      expect(session.canRepair, true);
      AiRequest second = session.buildRequest(model: "m");
      expect(second.data.first, first.data.first);
      expect(second.data.length, 4);
      expect(second.data[1], first.data[1]);
      expect(second.data[3], contains("amount"));
      expect(second.dataLabels.length, 4);
    });

    test("an accepted repair ends the session with a template", () {
      ScanTemplateSession session = newSession();
      session.evaluate(answerFor(session.samples, wrongAmountRow: 2));
      session.evaluate(answerFor(session.samples));
      expect(session.attempts.length, 2);
      expect(session.accepted, isNotNull);
      expect(session.canRepair, false);
    });

    test("a second rejection is final", () {
      ScanTemplateSession session = newSession();
      session.evaluate(answerFor(session.samples, wrongAmountRow: 2));
      session.evaluate(answerFor(session.samples, wrongAmountRow: 1));
      expect(session.accepted, isNull);
      expect(session.canRepair, false);
      expect(session.attempts.map((a) => a.number), [1, 2]);
    });
  });

  test("the request's schema and instructions are what the client encodes", () {
    ScanTemplateSession session = newSession();
    AiRequest request = session.buildRequest(model: "m", instructions: "My own words");
    Map<String, Object?> body = GeminiClient.encodeBody(request);
    expect(jsonEncode(body), contains("My own words"));
    expect(jsonEncode(body), contains("amount_pattern"));
    expect(request.purpose, AiPurpose.scanTemplate);
  });

  test("the diagnostics record of the attempts holds no key", () {
    ScanTemplateSession session = newSession();
    session.evaluate(answerFor(session.samples));
    String json = jsonEncode(session.toJson());
    expect(json.toLowerCase(), isNot(contains("apikey")));
    expect(json.toLowerCase(), isNot(contains("password")));
  });
}
