import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiPrompts.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

// Invented receipts, in the shape Gemini answers with.

Map<String, Object?> line(String text, Object amount,
        {String kind = "item",
        Object? quantity,
        String? unit,
        Object? unitPrice,
        String? category,
        String confidence = "high"}) =>
    {
      "text": text,
      "kind": kind,
      "quantity": quantity,
      "unit": unit,
      "unit_price": unitPrice,
      "amount": amount,
      "category": category,
      "confidence": confidence,
    };

Map<String, Object?> supermarket({List<Map<String, Object?>>? lines, Object? total}) => {
      "is_receipt": true,
      "merchant": "Supermarket",
      "date": "2026-03-03",
      "time": "18:12",
      "currency": "RON",
      "total": total ?? 84.20,
      "lines": lines ??
          [
            line("MILK 1.5% 1L", 6.40, quantity: 2, unitPrice: 3.20, category: "c1"),
            line("CHEESE 250G", 14.90, category: "c1"),
            line("DISCOUNT CHEESE", -2.00, kind: "discount"),
            line("DISH SOAP LEMON", 6.90, category: "c2"),
            line("PAPER TWL 2R", 11.40,
                quantity: 2, unitPrice: 5.70, category: "c2", confidence: "low"),
            line("SHAMPOO 400ML", 13.80, category: "c3"),
            line("BOTTLE DEPOSIT", 3.00, kind: "deposit", quantity: 6, unitPrice: 0.50),
            line("BREAD", 29.80, category: "c1"),
          ],
    };

TransactionCategory category(String pk, String name,
        {String? main, int order = 0, bool income = false}) =>
    TransactionCategory(
      categoryPk: pk,
      name: name,
      dateCreated: DateTime(2026),
      order: order,
      income: income,
      mainCategoryPk: main,
      archived: false,
    );

final List<TransactionCategory> categories = [
  category("0", "Balance Correction"),
  category("food", "Groceries", order: 1),
  category("home", "Household", order: 2),
  category("care", "Personal care", order: 3),
  category("fruit", "Fruit", main: "food"),
  category("salary", "Salary", order: 4, income: true),
];

void main() {
  ReceiptCategoryKeys keys = ReceiptCategoryKeys.of(categories);

  ResolvedReceiptCategory byKey(ReceiptLine line) =>
      resolveReceiptCategory(line, keys: keys);

  group('category keys and the request', () {
    test('lists main categories in order with their subcategories, and leaves out transfers', () {
      expect(keys.listing.split("\n"), [
        "c1: Groceries",
        "c1.1: Groceries › Fruit",
        "c2: Household",
        "c3: Personal care",
        "c4: Salary (income)",
      ]);
      expect(keys.byKey["c1.1"], const ReceiptCategoryChoice("food", "fruit"));
    });

    test('shares category names only when asked, and sends what the preview shows', () {
      GeminiAttachment photo = GeminiAttachment(
          name: "receipt-1.jpg",
          mimeType: "image/jpeg",
          bytes: Uint8List.fromList([1, 2, 3]));
      GeminiRequest without =
          buildReceiptRequest([photo], model: "gemini-flash-latest", dayFirst: true);
      expect(without.purpose, GeminiPurpose.receipt);
      expect(without.dataLabels, ["Today's date"]);
      expect(without.data, [receiptTodayDataPart(DateTime.now(), dayFirst: true)]);
      expect(without.responseSchema, receiptResponseSchema());
      Map lineProps(GeminiRequest r) =>
          ((r.responseSchema!["properties"] as Map)["lines"] as Map)["items"]["properties"];
      expect((lineProps(without)["category"] as Map).containsKey("enum"), isFalse);

      GeminiRequest shared = buildReceiptRequest([photo],
          categories: keys,
          model: "gemini-flash-latest",
          dayFirst: true,
          categoriesLabel: "Category names");
      expect(shared.dataLabels, ["Today's date", "Category names"]);
      Map<String, Object?> body = GeminiClient.encodeBody(shared);
      List parts = (body["contents"] as List).first["parts"] as List;
      expect((body["systemInstruction"] as Map)["parts"][0]["text"], receiptInstructions);
      expect(parts, hasLength(3));
      expect(parts[0]["text"], shared.data[0]);
      expect(parts[1]["text"], shared.data[1]);
      expect(parts[1]["text"], contains("c2: Household"));
      expect(parts.last["inlineData"]["mimeType"], "image/jpeg");
      expect((body["generationConfig"] as Map)["responseSchema"], shared.responseSchema);
      // With names shared, the answer can only name a listed key.
      expect(lineProps(shared)["category"]["enum"], ["c1", "c1.1", "c2", "c3", "c4"]);
    });

    test("names today's weekday and date, and the order in which the user writes dates", () {
      expect(receiptTodayDataPart(DateTime(2026, 12, 24, 23, 59), dayFirst: true),
          "Today is Thursday, 2026-12-24.\n"
          "The user writes dates as dd/mm/yyyy. A receipt can print them in another order.");
      expect(
          buildReceiptRequest([], model: "m", dayFirst: false, today: DateTime(2027, 1, 3)).data,
          [
            "Today is Sunday, 2027-01-03.\n"
                "The user writes dates as mm/dd/yyyy. A receipt can print them in another order.",
          ]);
    });
  });

  group('parseReceipt', () {
    test('reads a clean receipt', () {
      ReceiptScanResult r = parseReceipt(supermarket());
      expect(r.merchant, "Supermarket");
      expect(r.date, DateTime(2026, 3, 3));
      expect(r.dateTime(DateTime(2026, 1, 1, 9, 0)), DateTime(2026, 3, 3, 18, 12));
      expect(r.currency, "RON");
      expect(r.total, 84.20);
      expect(r.lines, hasLength(8));
      expect(r.linesSum, closeTo(84.20, 1e-9));
      expect(r.lines[2].kind, ReceiptLineKind.discount);
      expect(r.lines[6].kind, ReceiptLineKind.deposit);
      expect(r.lines[4].lowConfidence, isTrue);
    });

    test('reads amounts written as text with decimal commas, and stores one piece or one unit as no quantity', () {
      ReceiptScanResult r = parseReceipt({
        "is_receipt": true,
        "total": "1.234,50",
        "time": "7:05",
        "lines": [
          line("TV", "1.234,50", quantity: 1, unit: "pcs", unitPrice: "1.234,50"),
          line("COUPON", "2,00", kind: "discount"),
          line("APPLES", "3,98", quantity: "1,99", unit: "KG", unitPrice: "2,00"),
          line("BRANDY 0.5L", 16.99, quantity: 1, unit: "l", unitPrice: 16.99),
        ],
      });
      expect(r.total, 1234.50);
      expect(r.hour, 7);
      expect(r.minute, 5);
      expect(r.date, isNull);
      expect(r.lines[0].amount, 1234.50);
      expect(r.lines[0].quantity, isNull);
      expect(r.lines[0].unitPrice, isNull);
      // A discount lowers the bill, whatever sign the answer gave it.
      expect(r.lines[1].amount, -2.0);
      expect(r.lines[2].quantity, 1.99);
      expect(r.lines[2].unit, "kg");
      // One unit at the line's own price says nothing the amount doesn't.
      expect(r.lines[3].quantity, isNull);
      expect(r.lines[3].unit, isNull);
    });

    test("reads a printed date again when the answer's date can't be right", () {
      DateTime? dateOf(String date, String? printed, {bool dayFirst = true}) => parseReceipt(
            {...supermarket(), "date": date, "date_printed": printed},
            dayFirst: dayFirst,
            now: DateTime(2026, 12, 24, 22, 41),
          ).date;
      expect(dateOf("2019-12-26", "26.12.19."), DateTime(2026, 12, 19));
      expect(dateOf("2023-12-26", null), DateTime(2026, 12, 23));
      expect(dateOf("2023-12-26", "26.12.2023"), DateTime(2023, 12, 26));
      expect(dateOf("2026-11-12", "11/12/26", dayFirst: false), DateTime(2026, 11, 12));
    });

    test('tells a photo without a receipt from a broken answer', () {
      expect(
          () => parseReceipt({"is_receipt": false, "lines": []}),
          throwsA(isA<ReceiptParseException>()
              .having((e) => e.notAReceipt, "notAReceipt", isTrue)));
      expect(() => parseReceipt("text"),
          throwsA(isA<ReceiptParseException>()
              .having((e) => e.notAReceipt, "notAReceipt", isFalse)));
      expect(() => parseReceipt({"is_receipt": true, "lines": [{"text": "X"}]}),
          throwsA(isA<ReceiptParseException>()));
    });

    test('keeps the key of a category the answer wrote with its name, and fills a missing unit price', () {
      ReceiptScanResult r = parseReceipt(supermarket(lines: [
        line("STINGATOR", 45.44, category: "c2: Household"),
        line("WINE BY THE GLASS", 26.00, quantity: 2, category: "c1.1"),
        line("SODA", 3.00, category: "Groceries"),
      ]));
      expect(r.lines.map((l) => l.categoryKey), ["c2", "c1.1", null]);
      expect(r.lines[1].quantity, 2);
      expect(r.lines[1].unitPrice, 13.00);
      expect(r.lines[1].quantityDisagrees, isFalse);
    });

    test('a correction cancels one earlier copy of its line', () {
      ReceiptScanResult r = parseReceipt(supermarket(total: 11.35, lines: [
        line("CHEESE", 8.50, category: "c1"),
        line("VINEGAR", 2.85, category: "c1"),
        line("CHEESE", 8.50, category: "c1"),
        line("CHEESE", -8.50, kind: "correction"),
      ]));
      expect(r.lines.map((l) => [l.text, l.amount]), [
        ["CHEESE", 8.50],
        ["VINEGAR", 2.85],
      ]);
      expect(r.linesSum, 11.35);
    });

    test('a correction lowers a line with more pieces, and one that matches nothing lowers the bill', () {
      ReceiptScanResult r = parseReceipt(supermarket(total: 9.50, lines: [
        line("YOGURT", 7.50, quantity: 3, unitPrice: 2.50, category: "c1"),
        line("YOGURT", -2.50, kind: "correction"),
        line("BREAD", 5.00, category: "c1"),
        line("MILK", -0.50, kind: "correction"),
      ]));
      expect(r.lines[0].amount, 5.00);
      expect(r.lines[0].quantity, 2);
      expect(r.lines[0].unitPrice, 2.50);
      expect(r.lines.last.kind, ReceiptLineKind.discount);
      expect(r.lines.last.discountScope, ReceiptDiscountScope.receipt);
      expect(r.linesSum, 9.50);
    });

    test('reads where a discount applies', () {
      ReceiptScanResult r = parseReceipt(supermarket(lines: [
        {...line("BREAD", 5.00), "discount_scope": null},
        {...line("BONUS", -0.25, kind: "discount"), "discount_scope": "receipt_share"},
        {...line("VOUCHER", -1.00, kind: "discount"), "discount_scope": "receipt"},
        {...line("COUPON", -0.50, kind: "discount"), "discount_scope": "line"},
        line("OFFER", -0.10, kind: "discount"),
      ]));
      expect(r.lines.map((l) => l.discountScope), [
        ReceiptDiscountScope.line,
        ReceiptDiscountScope.receiptShare,
        ReceiptDiscountScope.receipt,
        ReceiptDiscountScope.line,
        ReceiptDiscountScope.line,
      ]);
      expect(r.lines.map((l) => l.isReceiptDiscount), [false, true, true, false, false]);
    });

    test('a discount text repeated under three lines counts as shares of one receipt discount', () {
      ReceiptScanResult r = parseReceipt(supermarket(lines: [
        line("MILK", 10.00),
        {...line("UTIL.BONUS", -0.45, kind: "discount"), "discount_scope": "line"},
        line("SOAP", 20.00),
        {...line("UTIL.BONUS", -0.90, kind: "discount"), "discount_scope": "line"},
        line("BREAD", 4.50),
        line("util.bonus", -0.20, kind: "discount"),
        line("CHEESE", 9.00),
        line("PROMO 20%", -1.80, kind: "discount"),
        line("HAM", 6.00),
        line("PROMO 20%", -1.20, kind: "discount"),
      ]));
      expect(
          r.lines
              .where((l) => l.kind == ReceiptLineKind.discount)
              .map((l) => l.discountScope),
          [
            ReceiptDiscountScope.receiptShare,
            ReceiptDiscountScope.receiptShare,
            ReceiptDiscountScope.receiptShare,
            ReceiptDiscountScope.line,
            ReceiptDiscountScope.line,
          ]);
    });

    test('flags a quantity that disagrees with its amount by more than a cent', () {
      ReceiptScanResult r = parseReceipt(supermarket(lines: [
        line("EGGS", 7.20, quantity: 2, unitPrice: 3.60),
        line("PEARS", 7.30, quantity: 2, unitPrice: 3.60),
      ]));
      expect(r.lines[0].quantityDisagrees, isFalse);
      expect(r.lines[1].quantityDisagrees, isTrue);
      List<ReceiptItemLine> rows = receiptItemLines(r, categoryFor: byKey);
      // The printed amount wins.
      expect(rows[1].item.amount, -7.30);
      expect(rows[1].flagged, isTrue);
      expect(rows[0].flagged, isTrue, reason: "no category key, so the category is a guess");
    });
  });

  group('categories', () {
    List<ReceiptTitleRule> rules = const [
      ReceiptTitleRule("DISH SOAP LEMON", ReceiptCategoryChoice("care")),
      ReceiptTitleRule("soap", ReceiptCategoryChoice("home")),
      ReceiptTitleRule("lemon", ReceiptCategoryChoice("fruit")),
      ReceiptTitleRule("ab", ReceiptCategoryChoice("salary")),
    ];

    test("the user's exact title wins over Gemini's key, which wins over a title inside the text", () {
      ReceiptLine soap = const ReceiptLine(
          text: "dish soap lemon", kind: ReceiptLineKind.item, amount: 1, categoryKey: "c2");
      expect(resolveReceiptCategory(soap, keys: keys, rules: rules).choice,
          const ReceiptCategoryChoice("care"));

      ReceiptLine bar = const ReceiptLine(
          text: "SOAP BAR", kind: ReceiptLineKind.item, amount: 1, categoryKey: "c3");
      expect(resolveReceiptCategory(bar, keys: keys, rules: rules).choice,
          const ReceiptCategoryChoice("care"));
      ResolvedReceiptCategory unshared = resolveReceiptCategory(bar, rules: rules);
      expect(unshared.choice, const ReceiptCategoryChoice("home"));
      expect(unshared.guessed, isFalse);
    });

    test('the longest title inside the text wins, and short titles are ignored', () {
      expect(categoryFromTitles("LEMON SOAP XL", rules, partial: true),
          const ReceiptCategoryChoice("fruit"));
      expect(categoryFromTitles("CAB", rules, partial: true), isNull);
    });

    test('a line nothing places takes the fallback as a guess', () {
      ReceiptLine odd = const ReceiptLine(
          text: "ITEM 3321", kind: ReceiptLineKind.item, amount: 1, categoryKey: "c99");
      ResolvedReceiptCategory r = resolveReceiptCategory(odd,
          keys: keys, rules: rules, fallback: const ReceiptCategoryChoice("food"));
      expect(r.choice, const ReceiptCategoryChoice("food"));
      expect(r.guessed, isTrue);
    });
  });

  group('receiptItemLines', () {
    test('merges a discount into the line above, or keeps it as an income in that category', () {
      ReceiptScanResult r = parseReceipt(supermarket());
      List<ReceiptItemLine> merged = receiptItemLines(r, categoryFor: byKey);
      expect(merged, hasLength(7));
      ReceiptItemLine cheese = merged[1];
      expect(cheese.item.name, "CHEESE 250G");
      expect(cheese.item.amount, -12.90);
      expect(cheese.grossAmount, 14.90);
      expect(cheese.discount, -2.00);
      expect(cheese.item.note, "14.90, discount −2.00");
      expect(merged[0].item.note, isEmpty);
      expect(sumOf(merged.map((row) => row.item.amount)), closeTo(-84.20, 1e-9));

      List<ReceiptItemLine> separate =
          receiptItemLines(r, categoryFor: byKey, mergeDiscounts: false);
      expect(separate, hasLength(8));
      CompositeItemDraft discount = separate[2].item;
      expect(discount.kind, CompositeItemKind.income);
      expect(discount.amount, 2.00);
      expect(discount.categoryPk, "food");
      expect(sumOf(separate.map((row) => row.item.amount)), closeTo(-84.20, 1e-9));
    });

    test('keeps quantities and unit prices, and resets the unit price after a merged discount', () {
      ReceiptScanResult r = parseReceipt(supermarket(lines: [
        line("MILK", 6.40, quantity: 2, unitPrice: 3.20, category: "c1"),
        line("MILK -10%", -0.64, kind: "discount"),
      ]));
      CompositeItemDraft milk = receiptItemLines(r, categoryFor: byKey).single.item;
      expect(milk.quantity, 2);
      expect(milk.amount, -5.76);
      expect(milk.unitPrice, closeTo(2.88, 1e-9));
    });

    test('puts deposits and deposit refunds in Deposits when there is one', () {
      ReceiptScanResult r = parseReceipt(supermarket(lines: [
        line("WATER 6X2L", 12.00, category: "c1"),
        line("BOTTLE DEPOSIT", 3.00, kind: "deposit", category: "c1"),
        line("DEPOSIT VOUCHER", -1.50, kind: "deposit_refund", category: "c1"),
      ]));
      List<ReceiptItemLine> rows = receiptItemLines(r,
          categoryFor: byKey, deposits: const ReceiptCategoryChoice("deposits"));
      expect(rows.map((row) => row.item.categoryPk), ["food", "deposits", "deposits"]);
      expect(rows[1].item.kind, CompositeItemKind.expense);
      expect(rows[2].item.kind, CompositeItemKind.income);
      expect(rows[2].item.amount, 1.50);

      List<ReceiptItemLine> without = receiptItemLines(r, categoryFor: byKey);
      expect(without.map((row) => row.item.categoryPk), ["food", "food", "food"]);
    });

    // A loyalty bonus that the receipt spreads over every line, as some hypermarkets print it.
    ReceiptScanResult bonusReceipt() => parseReceipt(supermarket(total: 32.70, lines: [
          line("MILK", 10.00, category: "c1"),
          {...line("BONUS CARD", -0.45, kind: "discount"), "discount_scope": "receipt_share"},
          line("SOAP", 20.00, category: "c2"),
          {...line("BONUS CARD", -0.90, kind: "discount"), "discount_scope": "receipt_share"},
          line("BREAD", 4.50, category: "c1"),
          {...line("BONUS CARD", -0.20, kind: "discount"), "discount_scope": "receipt_share"},
          {...line("VOUCHER", -0.25, kind: "discount"), "discount_scope": "receipt"},
        ]));

    test('a receipt discount becomes one item per category, and the lines keep their prices', () {
      List<ReceiptItemLine> rows = receiptItemLines(bonusReceipt(),
          categoryFor: byKey, receiptDiscounts: ReceiptDiscountMode.perCategory);
      expect(rows.map((r) => r.item.name),
          ["MILK", "SOAP", "BREAD", "BONUS CARD", "BONUS CARD"]);
      expect(rows.take(3).map((r) => r.item.amount), [-10.00, -20.00, -4.50]);
      expect(rows.take(3).map((r) => r.item.note), ["", "", ""]);
      // Groceries: shares 0.45 + 0.20, and 0.11 of the voucher (14.50 of 34.50). Household: 0.90, and
      // the voucher's other 0.14.
      expect(rows[3].item.categoryPk, "food");
      expect(rows[3].item.amount, 0.76);
      expect(rows[3].item.kind, CompositeItemKind.income);
      expect(rows[4].item.categoryPk, "home");
      expect(rows[4].item.amount, 1.04);
      expect(rows.map((r) => r.sourceIndex).toSet().length, rows.length);
      expect(sumOf(rows.map((r) => r.item.amount)), closeTo(-32.70, 1e-9));
    });

    test('spread over the lines, each share comes off its line and a discount printed once is split', () {
      List<ReceiptItemLine> rows = receiptItemLines(bonusReceipt(),
          categoryFor: byKey, receiptDiscounts: ReceiptDiscountMode.spread);
      expect(rows.map((r) => r.item.name), ["MILK", "SOAP", "BREAD"]);
      // The 0.25 voucher splits 10 : 20 : 4.50 into 0.07, 0.15 and 0.03.
      expect(rows.map((r) => r.item.amount), [-9.48, -18.95, -4.27]);
      expect(rows[1].grossAmount, 20.00);
      expect(rows[1].discount, -1.05);
      expect(rows[1].item.note, "20.00, discount −1.05");
      expect(sumOf(rows.map((r) => r.item.amount)), closeTo(-32.70, 1e-9));
    });

    test('real discounts on three lines that read as shares still come off their own lines', () {
      ReceiptScanResult r = parseReceipt(supermarket(total: 25.00, lines: [
        line("COFFEE", 12.00, category: "c1"),
        line("REDUCERE", -2.00, kind: "discount"),
        line("JAM", 8.00, category: "c1"),
        line("REDUCERE", -1.00, kind: "discount"),
        line("SPONGE", 3.00, category: "c2"),
        line("REDUCERE", -0.50, kind: "discount"),
        line("SALT", 5.50, category: "c1"),
      ]));
      expect(r.lines[1].discountScope, ReceiptDiscountScope.receiptShare);
      List<ReceiptItemLine> rows = receiptItemLines(r, categoryFor: byKey);
      expect(rows.map((r) => [r.item.name, r.item.amount]), [
        ["COFFEE", -10.00],
        ["JAM", -7.00],
        ["SPONGE", -2.50],
        ["SALT", -5.50],
      ]);
    });

    test('a discount with no line above it counts on the whole receipt', () {
      ReceiptScanResult r = parseReceipt(supermarket(total: 9.00, lines: [
        line("COUPON", -1.00, kind: "discount"),
        line("TEA", 10.00, category: "c1"),
      ]));
      List<ReceiptItemLine> rows = receiptItemLines(r,
          categoryFor: byKey, receiptDiscounts: ReceiptDiscountMode.perCategory);
      expect(rows.map((r) => [r.item.name, r.item.amount, r.item.categoryPk]), [
        ["TEA", -10.00, "food"],
        ["COUPON", 1.00, "food"],
      ]);
      List<ReceiptItemLine> separate =
          receiptItemLines(r, categoryFor: byKey, mergeDiscounts: false);
      expect(separate, hasLength(2));
    });

    test("the user's corrections and deletions are kept by line", () {
      ReceiptScanResult r = parseReceipt(supermarket());
      List<ReceiptItemLine> rows = receiptItemLines(r,
          categoryFor: byKey,
          categoryOverrides: {3: const ReceiptCategoryChoice("care")},
          removed: {7});
      expect(rows.map((row) => row.sourceIndex), [0, 1, 3, 4, 5, 6]);
      expect(rows[2].item.categoryPk, "care");
      expect(rows[2].flagged, isFalse);
    });
  });

  group('folding and scaling', () {
    test('By category makes one item per category, named after it, with the line texts in the note', () {
      ReceiptScanResult r = parseReceipt(supermarket());
      List<ReceiptItemLine> rows = receiptItemLines(r, categoryFor: byKey,
          deposits: const ReceiptCategoryChoice("deposits"));
      Map<String, String> names = {
        "food": "Groceries",
        "home": "Household",
        "care": "Personal care",
        "deposits": "Deposits",
      };
      List<ReceiptItemLine> folded =
          foldReceiptLines(rows, categoryName: (c) => names[c.categoryPk]!);
      expect(folded.map((row) => row.item.name),
          ["Groceries", "Household", "Personal care", "Deposits"]);
      expect(folded.map((row) => row.item.amount), [-49.10, -18.30, -13.80, -3.00]);
      expect(folded[0].item.note,
          "MILK 1.5% 1L\nCHEESE 250G (14.90, discount −2.00)\nBREAD");
      expect(folded[0].item.quantity, isNull);
      expect(folded[1].flagged, isTrue, reason: "the paper towels were hard to read");
      expect(foldedLineCounts(rows)[const ReceiptCategoryChoice("food")], 3);
      // Named items are never the rest, so a difference shows as Not itemized.
      expect(folded.every((row) => !row.item.canBeRest), isTrue);
    });

    test('scaling to the charge multiplies each line and keeps unit prices in the note', () {
      ReceiptScanResult r = parseReceipt({
        "is_receipt": true,
        "currency": "EUR",
        "total": 20.00,
        "lines": [
          line("PASTA", 4.00, quantity: 2, unitPrice: 2.00, category: "c1"),
          line("WINE", 16.00, category: "c1"),
        ],
      });
      List<CompositeItemDraft> items = [
        for (ReceiptItemLine row in receiptItemLines(r, categoryFor: byKey)) row.item
      ];
      // 20.00 EUR charged as 99.53 RON.
      List<CompositeItemDraft> scaled =
          scaleReceiptItems(items, 99.53 / 20.00, currency: "EUR");
      expect(scaled.map((i) => i.amount), [-19.91, -79.62]);
      expect(scaled[0].unitPrice, isNull);
      expect(scaled[0].quantity, 2);
      expect(scaled[0].note, "2 × 2.00 EUR");
      expect(scaled[1].note, "16.00 EUR");
      expect(items[0].amount, -4.00, reason: "the review's own rows stay as read");
    });
  });

  group('receiptAmountPaid', () {
    // Lines worth 52.30, and vouchers.
    ReceiptScanResult receipt(double total,
            {double water = 49.30, List<double> vouchers = const [2.50]}) =>
        parseReceipt(supermarket(total: total, lines: [
          line("WATER 6X2L", water, category: "c1"),
          line("BOTTLE DEPOSIT", 3.00, kind: "deposit"),
          for (double voucher in vouchers)
            line("DEPOSIT VOUCHER", voucher, kind: "deposit_refund"),
        ]));

    // What was paid once the user deleted the rows in `removed` and set the amounts in `edited`.
    double? paid(ReceiptScanResult r,
        {Set<int> removed = const {}, Map<int, double> edited = const {}}) {
      List<ReceiptItemLine> rows =
          receiptItemLines(r, categoryFor: byKey, removed: removed);
      for (ReceiptItemLine row in rows) {
        row.item.amount = edited[row.sourceIndex] ?? row.item.amount;
      }
      return receiptAmountPaid(r, rows);
    }

    test('takes vouchers used as payment off the printed total', () {
      ReceiptScanResult r = receipt(52.30);
      expect(r.total, 52.30);
      expect(paid(r), 49.80);
      expect(paid(receipt(52.30, vouchers: [2.50, 1.00])), 48.80);
    });

    test('keeps a total that counts the vouchers already', () {
      ReceiptScanResult r = receipt(49.80);
      expect(paid(r), 49.80);
      // The remaining 49.80 only happens to equal the total.
      expect(paid(r, edited: {0: -46.80}), 49.80);
    });

    test('keeps the printed total when the lines leave another gap', () {
      expect(paid(receipt(110.00)), 110.00);
      // One voucher is counted in the total and the other is not.
      expect(paid(receipt(49.80, vouchers: [2.50, 1.00])), 49.80);
    });

    test('keeps the printed total when the vouchers cover all of it', () {
      expect(paid(receipt(52.30, vouchers: [52.30])), 52.30);
    });

    test('is null without a printed total', () {
      ReceiptScanResult r = parseReceipt({
        ...supermarket(lines: [
          line("WATER", 3.00),
          line("DEPOSIT VOUCHER", -1.00, kind: "deposit_refund"),
        ]),
        "total": null,
      });
      expect(paid(r), isNull);
    });

    test('follows the user\'s changes to the rows', () {
      ReceiptScanResult r = receipt(52.30);
      expect(paid(r, removed: {2}), 52.30, reason: "the voucher is gone");
      expect(paid(r, edited: {2: 2.00}), 50.30, reason: "it was misread");
      expect(paid(r, edited: {2: -2.50}), 52.30, reason: "it was a deposit");
      expect(paid(r, removed: {0}), 49.80, reason: "the voucher still paid its part");
      // A misread line hides the voucher's part until the user corrects it.
      ReceiptScanResult misread = receipt(52.30, water: 43.90);
      expect(paid(misread), 52.30);
      expect(paid(misread, edited: {0: -49.30}), 49.80);
    });

    test('leaves out a discount voucher, which can repeat discounts already counted', () {
      ReceiptScanResult r = parseReceipt(supermarket(total: 52.30, lines: [
        line("WATER 6X2L", 52.30, category: "c1"),
        line("DISCOUNT VOUCHER", -10.00, kind: "discount"),
      ]));
      expect(paid(r), 52.30);
    });
  });

  group('applyReceiptToDraft', () {
    ReceiptScanResult r = parseReceipt(supermarket(total: 84.70));
    List<CompositeItemDraft> items() => [
          for (ReceiptItemLine row in receiptItemLines(r,
              categoryFor: (line) => resolveReceiptCategory(line,
                  keys: keys, fallback: const ReceiptCategoryChoice("food"))))
            row.item
        ];

    test('a new composite takes the merchant, the date and the receipt total', () {
      CompositeDraft draft = CompositeDraft(
          walletPk: "card", date: DateTime(2026, 3, 4, 9), newItemTagPks: ["shared"]);
      applyReceiptToDraft(draft, items(),
          result: r,
          date: r.dateTime(draft.date),
          fallback: const ReceiptCategoryChoice("household"));
      expect(draft.name, "Supermarket");
      expect(draft.date, DateTime(2026, 3, 3, 18, 12));
      expect(draft.source, CompositeSource.receiptScan);
      expect(draft.total, -84.70);
      expect(draft.notItemized, closeTo(-0.50, 1e-9));
      // The receipt takes the category that holds the most, and the difference follows it.
      expect(draft.categoryPk, "food");
      expect(draft.restCategoryPk, isNull);
      expect(draft.restCategory?.categoryPk, "food");
      expect(draft.items.every((i) => i.tagPks.contains("shared")), isTrue);
      expect(saveBlocker(draft), isNull);
    });

    test('the items get the shared tags and people, next to their own', () {
      CompositeDraft draft = CompositeDraft(
        walletPk: "card",
        date: DateTime(2026, 3, 4, 9),
        newItemTagPks: ["trip"],
        newItemPersonPks: ["dan"],
      );
      List<CompositeItemDraft> read = items();
      read.first.personPks = ["maria", "dan"];
      applyReceiptToDraft(draft, read, result: r);
      expect(draft.items.first.personPks, ["maria", "dan"]);
      expect(draft.items.skip(1).map((i) => i.personPks), everyElement(["dan"]));
      expect(draft.items.map((i) => i.tagPks), everyElement(["trip"]));

      // A second scan finds them on the items that it replaces.
      draft
        ..newItemTagPks = []
        ..newItemPersonPks = [];
      applyReceiptToDraft(draft, items(), result: r);
      expect(draft.items.map((i) => i.personPks), everyElement(["dan"]));
      expect(draft.items.map((i) => i.tagPks), everyElement(["trip"]));
    });

    group('an amount that the user typed', () {
      CompositeDraft typed(double amount) => CompositeDraft(
          walletPk: "card",
          date: DateTime(2026, 3, 4, 9),
          total: amount,
          ownTotal: amount);

      test('stays the total, and the rest follows the receipt', () {
        CompositeDraft draft = typed(-100);
        applyReceiptToDraft(draft, items(),
            result: r, paid: 82.20, date: r.dateTime(draft.date));
        expect(draft.total, -100);
        expect(draft.notItemized, closeTo(-15.80, 1e-9));
        expect(draft.name, "Supermarket");
        expect(draft.date, DateTime(2026, 3, 3, 18, 12));
        expect(draft.source, CompositeSource.receiptScan);
        expect(draft.categoryPk, "food");
        expect(draft.restCategoryPk, isNull);
      });

      test('stays through a second scan', () {
        CompositeDraft draft = typed(-100);
        applyReceiptToDraft(draft, items(), result: r);
        applyReceiptToDraft(draft, items(), result: r);
        expect(draft.total, -100);
      });

      test('keeps its sign, and blocks saving when the items come to more', () {
        CompositeDraft income = typed(100);
        applyReceiptToDraft(income, items(), result: r);
        expect(income.total, 100);
        CompositeDraft less = typed(-50);
        applyReceiptToDraft(less, items(), result: r);
        expect(less.total, -50);
        expect(less.itemsExceedTotal, isTrue);
      });

      test('counts as none when it is zero, or no longer the total', () {
        CompositeDraft zero = typed(0);
        applyReceiptToDraft(zero, items(), result: r);
        expect(zero.total, -84.70);
        CompositeDraft off = typed(-100)..total = null;
        applyReceiptToDraft(off, items(), result: r);
        expect(off.total, -84.70);
      });
    });

    test('the total of a first scan gives way to that of the second', () {
      CompositeDraft draft = CompositeDraft(walletPk: "card", date: DateTime(2026, 3, 4, 9));
      applyReceiptToDraft(draft, items(), result: r);
      expect(draft.total, -84.70);
      ReceiptScanResult other = parseReceipt(supermarket(total: 99));
      applyReceiptToDraft(draft, items(), result: other);
      expect(draft.total, -99);
    });

    test('a transaction being split keeps its charge as the total and its date', () {
      Transaction t = Transaction(
        transactionPk: "shop",
        name: "CARD PAYMENT 0412",
        amount: -85.00,
        note: "",
        categoryFk: "food",
        walletFk: "card",
        dateCreated: DateTime(2026, 3, 4, 9, 30),
        income: false,
        paid: true,
        skipPaid: false,
      );
      CompositeDraft draft = draftFromTransaction(t);
      applyReceiptToDraft(draft, items(), result: r, date: DateTime(2026, 3, 3));
      expect(draft.name, "CARD PAYMENT 0412");
      expect(draft.date, DateTime(2026, 3, 4, 9, 30));
      expect(draft.total, -85.00);
      expect(draft.source, CompositeSource.split);
      expect(draft.notItemized, closeTo(-0.80, 1e-9));
      expect(draft.restCategoryPk, "food");
      expect(draft.adoptPk, "shop");
    });

    CompositeItemDraft line(double amount, String? category, {String? sub}) =>
        CompositeItemDraft(
            amount: amount,
            kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
            categoryPk: category,
            subCategoryPk: sub);

    Transaction charge(double amount, String category) => Transaction(
          transactionPk: "shop",
          name: "Shop",
          amount: amount,
          note: "",
          categoryFk: category,
          walletFk: "card",
          dateCreated: DateTime(2026, 3, 4),
          income: false,
          paid: true,
          skipPaid: false,
        );

    test('the receipt takes the category that holds most of the value', () {
      CompositeDraft draft = CompositeDraft(walletPk: "card", date: DateTime(2026, 3, 4));
      applyReceiptToDraft(draft, [line(-30, "food", sub: "dairy"), line(-55, "household")],
          result: r);
      expect(draft.rootCategory, (categoryPk: "household", subCategoryPk: null));
      // A tie goes to the first line, a discount lowers its category.
      applyReceiptToDraft(draft, [line(-30, "food", sub: "dairy"), line(-30, "household")],
          result: r);
      expect(draft.rootCategory, (categoryPk: "food", subCategoryPk: "dairy"));
      applyReceiptToDraft(
          draft, [line(-30, "food"), line(-25, "household"), line(10, "food")],
          result: r);
      expect(draft.rootCategory, (categoryPk: "household", subCategoryPk: null));
    });

    test('a refund receipt takes the category that gives the most back', () {
      CompositeDraft draft = CompositeDraft(walletPk: "card", date: DateTime(2026, 3, 4));
      applyReceiptToDraft(draft, [line(5, "food"), line(12, "household")], result: r);
      expect(draft.rootCategory, (categoryPk: "household", subCategoryPk: null));
    });

    test('a category picked in the review wins, and the fallback stands in for none', () {
      CompositeDraft draft = CompositeDraft(walletPk: "card", date: DateTime(2026, 3, 4));
      applyReceiptToDraft(draft, [line(-30, "food")],
          result: r, category: (categoryPk: "travel", subCategoryPk: "flights"));
      expect(draft.rootCategory, (categoryPk: "travel", subCategoryPk: "flights"));
      expect(draft.items.single.categoryPk, "food");
      CompositeDraft unread = CompositeDraft(walletPk: "card", date: DateTime(2026, 3, 4));
      applyReceiptToDraft(unread, [line(-30, null)],
          result: r, fallback: const ReceiptCategoryChoice("household"));
      expect(unread.rootCategory?.categoryPk, "household");
    });

    test('a new composite keeps the amount paid in the review, an existing one its charge', () {
      CompositeDraft draft = CompositeDraft(walletPk: "card", date: DateTime(2026, 3, 4));
      applyReceiptToDraft(draft, items(), result: r, paid: 84.20);
      expect(draft.total, -84.20);
      expect(draft.notItemized, 0);
      CompositeDraft split = draftFromTransaction(charge(-85, "food"));
      applyReceiptToDraft(split, items(), result: r, paid: 84.20);
      expect(split.total, -85);
    });

    test('a scan of a split transaction leaves the money it did not read where it was', () {
      // Most of the charge is read as household, so the receipt becomes household. The part that no
      // line covers stays in food.
      CompositeDraft draft = draftFromTransaction(charge(-85, "food"));
      applyReceiptToDraft(draft, [line(-60, "household")], result: r);
      expect(draft.rootCategory?.categoryPk, "household");
      expect(draft.notItemized, closeTo(-25, 1e-9));
      expect(draft.restCategory?.categoryPk, "food");
      // A scan that read a small part does not take the transaction's category away.
      CompositeDraft partly = draftFromTransaction(charge(-85, "food"));
      applyReceiptToDraft(partly, [line(-20, "household")], result: r);
      expect(partly.rootCategory?.categoryPk, "food");
    });

    test('replacing the items of a saved composite drops their rows', () {
      CompositeDraft draft = CompositeDraft(
        compositePk: "receipt",
        walletPk: "card",
        date: DateTime(2026, 3, 3),
        items: [
          CompositeItemDraft(
              transactionPk: "old",
              amount: -84.70,
              kind: CompositeItemKind.expense,
              categoryPk: "food"),
        ],
      );
      applyReceiptToDraft(draft, items(), result: r);
      expect(draft.total, -84.70, reason: "the total that the items made up stays");
      expect(draft.items.any((i) => i.transactionPk != null), isFalse);
    });
  });

  group('prepareReceiptImage', () {
    test('turns a photo upright, scales it to 1600 px and drops its EXIF data', () {
      img.Image photo = img.Image(width: 3000, height: 2000);
      img.fill(photo, color: img.ColorRgb8(240, 240, 240));
      photo.exif.imageIfd.orientation = 6;
      photo.exif.imageIfd["Make"] = img.IfdValueAscii("PhoneMaker");
      photo.exif.gpsIfd["GPSLatitudeRef"] = img.IfdValueAscii("N");
      Uint8List original = img.encodeJpg(photo);
      expect(String.fromCharCodes(original).contains("PhoneMaker"), isTrue);

      GeminiAttachment prepared = prepareReceiptImage(original, name: "receipt-1.jpg");
      expect(prepared.mimeType, "image/jpeg");
      // Orientation 6 means the camera was turned, so the upright photo is taller than wide.
      expect(prepared.width, inInclusiveRange(1066, 1067));
      expect(prepared.height, 1600);
      img.Image sent = img.decodeJpg(prepared.bytes)!;
      expect(sent.exif.isEmpty, isTrue);
      expect(String.fromCharCodes(prepared.bytes).contains("PhoneMaker"), isFalse);
      expect(prepared.size, lessThan(original.length));
    });

    test('keeps a small photo at its size, refuses bytes that are not an image, and sends a PDF as it is', () async {
      img.Image photo = img.Image(width: 800, height: 1200);
      GeminiAttachment small =
          prepareReceiptImage(img.encodePng(photo), name: "receipt-1.jpg");
      expect([small.width, small.height], [800, 1200]);
      expect(() => prepareReceiptImage(Uint8List.fromList([1, 2, 3]), name: "x"),
          throwsA(isA<ReceiptPhotoException>()));

      Uint8List pdf = Uint8List.fromList("%PDF-1.7 receipt".codeUnits);
      List<GeminiAttachment> files = await prepareReceiptFiles(
          [PickedReceiptFile(name: "e-receipt.PDF", bytes: pdf)]);
      expect(files.single.name, "receipt-1.pdf");
      expect(files.single.mimeType, "application/pdf");
      expect(files.single.bytes, pdf);
    });
  });
}
