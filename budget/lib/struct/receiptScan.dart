import 'package:budget/database/tables.dart';
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/datedRates.dart' show DatedRates;
import 'package:budget/struct/depositWords.dart';
import 'package:budget/struct/itemRenameRules.dart';
import 'package:budget/struct/labelNotes.dart' show machineWordsOf;
import 'package:budget/struct/ai/aiPrompts.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/receiptDate.dart';
import 'package:budget/struct/transactionCurrency.dart';

// Receipt scan: the request Cashcaval sends Gemini with receipt photos, how its answer is read, and how
// the receipt's lines become the items of a composite. Nothing here touches the database or the
// network, so every step runs in tests on recorded answers.

// What a printed line is. Amounts are as printed: a positive amount adds to what was paid.
enum ReceiptLineKind { item, discount, deposit, depositRefund, fee, rounding }

const Map<String, ReceiptLineKind> receiptLineKindNames = {
  "item": ReceiptLineKind.item,
  "discount": ReceiptLineKind.discount,
  "deposit": ReceiptLineKind.deposit,
  "deposit_refund": ReceiptLineKind.depositRefund,
  "fee": ReceiptLineKind.fee,
  "rounding": ReceiptLineKind.rounding,
};

// The kind of a line that cancels an earlier one. The parser removes the line it cancels, so no
// ReceiptLine keeps this kind.
const String receiptCorrectionKind = "correction";

// How the review shows the lines: one item per printed line, or one item per category.
enum ReceiptDetail { lines, categories }

ReceiptDetail receiptDetailFromSetting(Object? value) =>
    value == "categories" ? ReceiptDetail.categories : ReceiptDetail.lines;

// Units a quantity can have. A count of pieces is stored as no unit.
const List<String> receiptQuantityUnits = ["kg", "g", "l", "ml"];

// Where a discount applies: to the line above it, as that line's share of a discount on the whole
// receipt, or to the whole receipt.
enum ReceiptDiscountScope { line, receiptShare, receipt }

const Map<String, ReceiptDiscountScope> receiptDiscountScopeNames = {
  "line": ReceiptDiscountScope.line,
  "receipt_share": ReceiptDiscountScope.receiptShare,
  "receipt": ReceiptDiscountScope.receipt,
};

// How the review places a discount on the whole receipt: spread over the lines, or one discount item
// per category with the lines at their printed prices.
enum ReceiptDiscountMode { spread, perCategory }

ReceiptDiscountMode receiptDiscountModeFromSetting(Object? value) =>
    value == "categories" ? ReceiptDiscountMode.perCategory : ReceiptDiscountMode.spread;

// Returns the answer's shape, sent as Gemini's responseSchema. With `categoryKeys`, a line's category
// must be one of them.
Map<String, Object?> receiptResponseSchema({Iterable<String>? categoryKeys}) => {
      "type": "OBJECT",
      "properties": {
        "is_receipt": {"type": "BOOLEAN"},
        "merchant": {"type": "STRING", "nullable": true},
        "date_printed": {"type": "STRING", "nullable": true},
        "date": {"type": "STRING", "nullable": true},
        "time": {"type": "STRING", "nullable": true},
        "currency": {"type": "STRING", "nullable": true},
        "total": {"type": "NUMBER", "nullable": true},
        "lines": {
          "type": "ARRAY",
          "items": {
            "type": "OBJECT",
            "properties": {
              "text": {"type": "STRING"},
              "kind": {
                "type": "STRING",
                "enum": [...receiptLineKindNames.keys, receiptCorrectionKind],
              },
              "discount_scope": {
                "type": "STRING",
                "enum": receiptDiscountScopeNames.keys.toList(),
                "nullable": true,
              },
              "quantity": {"type": "NUMBER", "nullable": true},
              "unit": {
                "type": "STRING",
                "enum": ["pcs", ...receiptQuantityUnits],
                "nullable": true,
              },
              "unit_price": {"type": "NUMBER", "nullable": true},
              "amount": {"type": "NUMBER"},
              "category": {
                "type": "STRING",
                if (categoryKeys != null && categoryKeys.isNotEmpty)
                  "enum": categoryKeys.toList(),
                "nullable": true,
              },
              "confidence": {
                "type": "STRING",
                "enum": ["high", "low"],
              },
            },
            "required": ["text", "kind", "amount", "confidence"],
            "propertyOrdering": [
              "text",
              "kind",
              "discount_scope",
              "quantity",
              "unit",
              "unit_price",
              "amount",
              "category",
              "confidence"
            ],
          },
        },
      },
      "required": ["is_receipt", "lines"],
      "propertyOrdering": [
        "is_receipt",
        "merchant",
        "date_printed",
        "date",
        "time",
        "currency",
        "total",
        "lines"
      ],
    };

// A category a line can go to: a main category, and a subcategory of it or none.
class ReceiptCategoryChoice {
  const ReceiptCategoryChoice(this.categoryPk, [this.subCategoryPk]);

  final String categoryPk;
  final String? subCategoryPk;

  @override
  bool operator ==(Object other) =>
      other is ReceiptCategoryChoice &&
      other.categoryPk == categoryPk &&
      other.subCategoryPk == subCategoryPk;

  @override
  int get hashCode => Object.hash(categoryPk, subCategoryPk);
}

// The user's categories under short keys, for the data part that shares their names. Main categories
// get "c1", "c2"… in their order; a subcategory gets its main category's key and its own number,
// "c1.1". The keys keep the request short and let the answer name a category without spelling it.
class ReceiptCategoryKeys {
  ReceiptCategoryKeys._(this.byKey, this.listing);

  factory ReceiptCategoryKeys.of(List<TransactionCategory> categories) {
    bool usable(TransactionCategory c) =>
        !c.archived && c.categoryPk != balanceCorrectionCategoryPk;
    List<TransactionCategory> mains = categories
        .where((c) => c.mainCategoryPk == null && usable(c))
        .toList()
      ..sort((a, b) => a.order.compareTo(b.order));
    Map<String, ReceiptCategoryChoice> byKey = {};
    List<String> lines = [];
    for (int i = 0; i < mains.length; i++) {
      TransactionCategory main = mains[i];
      String key = "c${i + 1}";
      byKey[key] = ReceiptCategoryChoice(main.categoryPk);
      lines.add("$key: ${main.name}${main.income ? " (income)" : ""}");
      List<TransactionCategory> subs = categories
          .where((c) => c.mainCategoryPk == main.categoryPk && usable(c))
          .toList()
        ..sort((a, b) => a.order.compareTo(b.order));
      for (int j = 0; j < subs.length; j++) {
        String subKey = "$key.${j + 1}";
        byKey[subKey] =
            ReceiptCategoryChoice(main.categoryPk, subs[j].categoryPk);
        lines.add("$subKey: ${main.name} › ${subs[j].name}");
      }
    }
    return ReceiptCategoryKeys._(byKey, lines.join("\n"));
  }

  final Map<String, ReceiptCategoryChoice> byKey;
  // One line per category, "c1: Groceries", as the data part sends it.
  final String listing;

  bool get isEmpty => byKey.isEmpty;
}

// The data part that shares category names. Its first line, which the Ask AI sheet shows, says
// how many there are.
String receiptCategoriesDataPart(ReceiptCategoryKeys keys) =>
    "${keys.byKey.length}$_categoriesHeading\n" + keys.listing;

const String _categoriesHeading = " categories, as key: name";

// Whether `request` shares the names of the user's categories.
bool sharesReceiptCategories(AiRequest request) =>
    request.data.any((part) => part.split("\n").first.endsWith(_categoriesHeading));

const List<String> _weekdays = [
  "Monday",
  "Tuesday",
  "Wednesday",
  "Thursday",
  "Friday",
  "Saturday",
  "Sunday",
];

// The data part with today's date and the order in which the user writes dates. Gemini doesn't know the
// date, and it needs it to complete a printed day that has no year, such as "Monday, 28 December". The
// order is the likely one for a date in digits that can be read in more than one way.
String receiptTodayDataPart(DateTime today, {required bool dayFirst}) =>
    "Today is ${_weekdays[today.weekday - 1]}, "
    "${today.toIso8601String().substring(0, 10)}.\n"
    "The user writes dates as ${dayFirst ? "dd/mm/yyyy" : "mm/dd/yyyy"}. "
    "A receipt can print them in another order.";

// Returns the request for `photos`, with the receipt prompt that aiPrompt returns. The data starts
// with today's date, and with whether the user writes the day or the month first. With `categories`, the
// request shares the category names.
AiRequest buildReceiptRequest(
  List<AiAttachment> photos, {
  ReceiptCategoryKeys? categories,
  required String model,
  required bool dayFirst,
  String todayLabel = "Today's date",
  String categoriesLabel = "Category names",
  DateTime? today,
}) {
  bool share = categories != null && !categories.isEmpty;
  return AiRequest(
    purpose: AiPurpose.receipt,
    instructions: aiPrompt(AiPurpose.receipt),
    data: [
      receiptTodayDataPart(today ?? DateTime.now(), dayFirst: dayFirst),
      if (share) receiptCategoriesDataPart(categories),
    ],
    dataLabels: [todayLabel, if (share) categoriesLabel],
    attachments: photos,
    responseSchema: receiptResponseSchema(
        categoryKeys: share ? categories.byKey.keys : null),
    model: model,
  );
}

// One printed line, as Gemini read it.
class ReceiptLine {
  const ReceiptLine({
    required this.text,
    required this.kind,
    required this.amount,
    this.quantity,
    this.unit,
    this.unitPrice,
    this.categoryKey,
    this.lowConfidence = false,
    this.discountScope = ReceiptDiscountScope.line,
  });

  final String text;
  final ReceiptLineKind kind;
  // For a discount: what it applies to.
  final ReceiptDiscountScope discountScope;
  // As printed: positive when the line adds to what was paid.
  final double amount;
  final double? quantity;
  // kg, g, l or ml; null for pieces.
  final String? unit;
  final double? unitPrice;
  final String? categoryKey;
  final bool lowConfidence;

  bool get isReceiptDiscount =>
      kind == ReceiptLineKind.discount &&
      discountScope != ReceiptDiscountScope.line;

  // Whether the printed amount differs from quantity × unit price by more than one cent.
  bool get quantityDisagrees =>
      quantity != null &&
      unitPrice != null &&
      ((quantity! * unitPrice!).abs() - amount.abs()).abs() > 0.011;
}

// A receipt as Gemini read it.
class ReceiptScanResult {
  const ReceiptScanResult({
    this.merchant,
    this.date,
    this.hour,
    this.minute,
    this.currency,
    this.total,
    required this.lines,
    this.repeated = const [],
  });

  final String? merchant;
  // The purchase day, without a time.
  final DateTime? date;
  final int? hour;
  final int? minute;
  // An upper-case ISO 4217 code.
  final String? currency;
  // As printed, positive. receiptAmountPaid takes the deposit vouchers used as payment off it.
  final double? total;
  final List<ReceiptLine> lines;
  // The lines of the answer that withoutRepeatedLines left out of `lines`.
  final List<ReceiptLine> repeated;

  bool get hasTime => hour != null && minute != null;

  ReceiptScanResult copyWith(
          {String? merchant, List<ReceiptLine>? lines, List<ReceiptLine>? repeated}) =>
      ReceiptScanResult(
        merchant: merchant ?? this.merchant,
        date: date,
        hour: hour,
        minute: minute,
        currency: currency,
        total: total,
        lines: lines ?? this.lines,
        repeated: repeated ?? this.repeated,
      );

  double get linesSum =>
      roundToDecimals(lines.fold(0.0, (sum, line) => sum + line.amount), 9);

  // The purchase moment: the receipt's date and time, or `fallback`'s parts where the receipt has
  // none.
  DateTime dateTime(DateTime fallback) {
    DateTime day = date ?? fallback;
    return DateTime(
      day.year,
      day.month,
      day.day,
      hasTime ? hour! : fallback.hour,
      hasTime ? minute! : fallback.minute,
    );
  }
}

class ReceiptParseException implements Exception {
  const ReceiptParseException({this.notAReceipt = false, this.detail});

  // The photos show no receipt.
  final bool notAReceipt;
  final String? detail;

  @override
  String toString() =>
      "ReceiptParseException(" +
      (notAReceipt ? "not a receipt" : detail ?? "") +
      ")";
}

double? _number(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) {
    String cleaned = value.trim().replaceAll(RegExp(r"[^0-9,.\-−]"), "");
    cleaned = cleaned.replaceAll("−", "-");
    // A comma is the decimal separator when no dot follows it: "3,20" and "1.234,50".
    if (cleaned.contains(",")) {
      cleaned = cleaned.lastIndexOf(",") > cleaned.lastIndexOf(".")
          ? cleaned.replaceAll(".", "").replaceAll(",", ".")
          : cleaned.replaceAll(",", "");
    }
    return double.tryParse(cleaned);
  }
  return null;
}

String? _text(Object? value) {
  if (value is! String) return null;
  String trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

String? _unit(Object? value) {
  String? unit = _text(value)?.toLowerCase();
  return receiptQuantityUnits.contains(unit) ? unit : null;
}

// Returns the category key at the start of `value`. Answers sometimes add the name after the key,
// as in "c9: Home".
String? _categoryKey(Object? value) =>
    RegExp(r"^c\d+(\.\d+)?").firstMatch(_text(value) ?? "")?.group(0);

// Removes from `lines` the item that a correction of `amount` cancels: the latest item with that
// amount, one with the same text first. Without one, it lowers the latest item with the same text
// and a larger amount. A correction that matches nothing becomes a discount on the whole receipt.
void _cancelEarlierLine(List<ReceiptLine> lines, String text, double amount) {
  String name = text.toUpperCase();
  int? sameAmount;
  int? sameText;
  for (int i = lines.length - 1; i >= 0; i--) {
    ReceiptLine line = lines[i];
    if (line.kind != ReceiptLineKind.item) continue;
    bool named = name.isNotEmpty && line.text.toUpperCase() == name;
    if ((line.amount - amount).abs() < 0.005) {
      if (named) {
        sameAmount = i;
        break;
      }
      sameAmount ??= i;
    } else if (named && line.amount > amount) {
      sameText ??= i;
    }
  }
  if (sameAmount != null) {
    lines.removeAt(sameAmount);
  } else if (sameText != null) {
    ReceiptLine line = lines[sameText];
    double? quantity = line.quantity != null && line.unitPrice != null && line.unitPrice! > 0
        ? line.quantity! - amount / line.unitPrice!
        : null;
    bool keepQuantity = quantity != null && quantity > 0.0005 && (quantity - 1).abs() > 0.0005;
    lines[sameText] = ReceiptLine(
      text: line.text,
      kind: line.kind,
      amount: roundToDecimals(line.amount - amount, 6),
      quantity: keepQuantity ? quantity : null,
      unit: keepQuantity ? line.unit : null,
      unitPrice: keepQuantity ? line.unitPrice : null,
      categoryKey: line.categoryKey,
      lowConfidence: line.lowConfidence,
    );
  } else {
    lines.add(ReceiptLine(
      text: text,
      kind: ReceiptLineKind.discount,
      amount: -amount,
      discountScope: ReceiptDiscountScope.receipt,
    ));
  }
}

// Some receipts print a discount on the whole purchase, such as a loyalty bonus, as a share under
// every line, and the answer can mark each share as a discount on its line. Returns `lines` with the
// discounts whose text repeats under three or more lines marked as receipt shares.
List<ReceiptLine> _sharesOfRepeatedDiscounts(List<ReceiptLine> lines) {
  Map<String, int> counts = {};
  for (ReceiptLine line in lines) {
    if (line.kind != ReceiptLineKind.discount || line.text.isEmpty) continue;
    String key = line.text.toUpperCase();
    counts[key] = (counts[key] ?? 0) + 1;
  }
  return [
    for (ReceiptLine line in lines)
      line.kind == ReceiptLineKind.discount &&
              line.discountScope == ReceiptDiscountScope.line &&
              (counts[line.text.toUpperCase()] ?? 0) >= 3
          ? ReceiptLine(
              text: line.text,
              kind: line.kind,
              amount: line.amount,
              quantity: line.quantity,
              unit: line.unit,
              unitPrice: line.unitPrice,
              categoryKey: line.categoryKey,
              lowConfidence: line.lowConfidence,
              discountScope: ReceiptDiscountScope.receiptShare,
            )
          : line,
  ];
}

// Reads Gemini's decoded answer. `dayFirst` says whether the user writes the day before the month, and
// `now` is the moment of the scan: likelyReceiptDate uses both to check the date. Throws a
// ReceiptParseException when the photos show no receipt or the answer has no line with an amount.
ReceiptScanResult parseReceipt(Object? json, {bool dayFirst = true, DateTime? now}) {
  if (json is! Map) {
    throw const ReceiptParseException(detail: "not an object");
  }
  if (json["is_receipt"] == false) {
    throw const ReceiptParseException(notAReceipt: true);
  }
  List<ReceiptLine> lines = [];
  for (Object? entry in json["lines"] is List ? json["lines"] as List : []) {
    if (entry is! Map) continue;
    double? amount = _number(entry["amount"]);
    String? text = _text(entry["text"]);
    if (amount == null || (text == null && amount == 0)) continue;
    // Free shipping, which some models return as a charge of 0.
    if (amount == 0 && entry["kind"] == "fee") continue;
    if (_text(entry["kind"]) == receiptCorrectionKind) {
      _cancelEarlierLine(lines, text ?? "", amount.abs());
      continue;
    }
    ReceiptLineKind kind =
        receiptLineKindNames[_text(entry["kind"])] ?? ReceiptLineKind.item;
    // A product line named with a deposit word is a deposit, or a deposit voucher when it lowers the
    // bill.
    if (kind == ReceiptLineKind.item && mentionsDeposit(text ?? "")) {
      kind = amount < 0 ? ReceiptLineKind.depositRefund : ReceiptLineKind.deposit;
    }
    // Discounts and deposit refunds lower the bill, whatever sign the answer gave them.
    if (kind == ReceiptLineKind.discount ||
        kind == ReceiptLineKind.depositRefund) {
      amount = -amount.abs();
    }
    double? quantity = _number(entry["quantity"]);
    String? unit = _unit(entry["unit"]);
    double? unitPrice = _number(entry["unit_price"])?.abs();
    if (quantity != null && quantity <= 0) quantity = null;
    // One piece, or one unit at the line's own price, is stored as no quantity.
    if (quantity == 1 &&
        (unit == null ||
            unitPrice == null ||
            (unitPrice - amount.abs()).abs() < 0.005)) {
      quantity = null;
      unitPrice = null;
    }
    if (quantity == null) unitPrice = null;
    // A receipt that prints the quantity and the line's amount alone gives the unit price.
    if (quantity != null && unitPrice == null) {
      unitPrice = amount.abs() / quantity;
    }
    lines.add(ReceiptLine(
      text: text ?? "",
      kind: kind,
      amount: amount,
      quantity: quantity,
      unit: quantity == null ? null : unit,
      unitPrice: unitPrice,
      categoryKey: _categoryKey(entry["category"]),
      lowConfidence: _text(entry["confidence"]) == "low",
      discountScope: receiptDiscountScopeNames[_text(entry["discount_scope"])] ??
          ReceiptDiscountScope.line,
    ));
  }
  if (lines.isEmpty) {
    throw ReceiptParseException(
        notAReceipt: json["is_receipt"] != true, detail: "no lines");
  }
  lines = _sharesOfRepeatedDiscounts(lines);
  DateTime? date;
  String? dateText = _text(json["date"]);
  if (dateText != null) {
    DateTime? parsed = DateTime.tryParse(dateText);
    if (parsed != null) {
      date = likelyReceiptDate(
        DateTime(parsed.year, parsed.month, parsed.day),
        printed: _text(json["date_printed"]),
        dayFirst: dayFirst,
        now: now ?? DateTime.now(),
      );
    }
  }
  int? hour;
  int? minute;
  RegExpMatch? time =
      RegExp(r"^(\d{1,2}):(\d{2})").firstMatch(_text(json["time"]) ?? "");
  if (time != null) {
    int h = int.parse(time.group(1)!);
    int m = int.parse(time.group(2)!);
    if (h < 24 && m < 60) {
      hour = h;
      minute = m;
    }
  }
  String? currency = _text(json["currency"])?.toUpperCase();
  if (currency != null && !RegExp(r"^[A-Z]{3}$").hasMatch(currency)) {
    currency = null;
  }
  return ReceiptScanResult(
    merchant: _text(json["merchant"]),
    date: date,
    hour: hour,
    minute: minute,
    currency: currency,
    total: _number(json["total"])?.abs(),
    lines: lines,
  );
}

// An associated title, reduced to what the receipt scan matches on.
class ReceiptTitleRule {
  const ReceiptTitleRule(this.title, this.category);

  final String title;
  final ReceiptCategoryChoice category;
}

// Returns the category of the rule whose title equals `text`, ignoring case. With `partial`, a rule
// whose title of three or more characters appears in `text` also counts; the longest such title wins.
ReceiptCategoryChoice? categoryFromTitles(
    String text, List<ReceiptTitleRule> rules,
    {bool partial = false}) {
  String line = text.trim().toLowerCase();
  if (line.isEmpty) return null;
  for (ReceiptTitleRule rule in rules) {
    if (rule.title.trim().toLowerCase() == line) return rule.category;
  }
  if (!partial) return null;
  ReceiptTitleRule? best;
  for (ReceiptTitleRule rule in rules) {
    String title = rule.title.trim().toLowerCase();
    if (title.length < 3 || !line.contains(title)) continue;
    if (best == null || title.length > best.title.trim().length) best = rule;
  }
  return best?.category;
}

// Where a line's category comes from.
enum ReceiptCategorySource {
  // An associated title that equals the printed text.
  title,
  // The key that the model chose.
  model,
  // An associated title found inside the printed text.
  titleInText,
  // The category suggestions.
  suggestion,
  // The transaction's own category or the last used one, when nothing else places the line.
  fallback,
  // The Deposits category, for a deposit or a deposit refund.
  deposits,
  // The lines that a discount belongs to.
  discountedLine,
  // The user's correction in the review.
  user,
  // An item rename rule for the printed text.
  itemRule,
}

// A line's category, where it comes from, and whether it is only a guess, which the review marks.
class ResolvedReceiptCategory {
  const ResolvedReceiptCategory(this.choice, {required this.source, this.guessed = false});

  final ReceiptCategoryChoice? choice;
  final ReceiptCategorySource source;
  final bool guessed;
}

// Returns the category for `line`: the user's own title rule for the exact text first, or for `ownName`, the name that an
// item rename rule gives the line. Then comes the key Gemini chose, then a title rule found inside the text, then
// `fallback` as a guess.
ResolvedReceiptCategory resolveReceiptCategory(
  ReceiptLine line, {
  String? ownName,
  ReceiptCategoryKeys? keys,
  List<ReceiptTitleRule> rules = const [],
  ReceiptCategoryChoice? fallback,
}) {
  ReceiptCategoryChoice? exact =
      categoryFromTitles(line.text, rules) ?? (ownName == null ? null : categoryFromTitles(ownName, rules));
  if (exact != null) {
    return ResolvedReceiptCategory(exact, source: ReceiptCategorySource.title);
  }
  ReceiptCategoryChoice? chosen =
      line.categoryKey == null ? null : keys?.byKey[line.categoryKey];
  if (chosen != null) {
    return ResolvedReceiptCategory(chosen, source: ReceiptCategorySource.model);
  }
  ReceiptCategoryChoice? partial =
      categoryFromTitles(line.text, rules, partial: true);
  if (partial != null) {
    return ResolvedReceiptCategory(partial, source: ReceiptCategorySource.titleInText);
  }
  return ResolvedReceiptCategory(fallback, source: ReceiptCategorySource.fallback, guessed: true);
}

// One row of the review: the item a printed line becomes, with what the review shows about it.
class ReceiptItemLine {
  ReceiptItemLine({
    required this.item,
    required this.sourceIndex,
    required this.sourceText,
    this.discount,
    this.grossAmount,
    this.flagged = false,
    this.categorySource,
    this.namedByRule = false,
  });

  final CompositeItemDraft item;
  // The printed line this row came from, which category corrections are keyed by.
  final int sourceIndex;
  final String sourceText;
  // A discount merged into this line, as printed (negative), and the line's amount before it.
  final double? discount;
  final double? grossAmount;
  // A weak category guess, a hard-to-read amount, or a quantity that disagrees with the amount.
  final bool flagged;
  // Where the item's category comes from. Null for the item of a folded category.
  final ReceiptCategorySource? categorySource;
  // Whether an item rename rule gave the item its name.
  final bool namedByRule;
}

// Returns what was paid for the receipt that `rows` hold, positive, or null without a printed total.
//
// A shop can take a deposit voucher as a payment, under a total that doesn't count it: 52.30, of
// which 2.50 by voucher and 49.80 by card. The rows hold the voucher as money back, so they add up to
// the 49.80. The vouchers come off the printed total when the other lines alone make it up, either as
// they were read or as the user corrected them. The amount follows the user's changes to the
// vouchers. Any other difference stays for the review to show.
//
// When the total counts the vouchers already and the scan missed a line worth exactly as much, the
// vouchers come off twice, because the lines look the same in both cases.
double? receiptAmountPaid(ReceiptScanResult result, List<ReceiptItemLine> rows) {
  double? total = result.total;
  if (total == null) return null;
  bool isTotal(double sum) => (sum - total).abs() < 0.005;
  // The total counts the vouchers already.
  if (isTotal(result.linesSum)) return total;
  // A voucher that the user turned into an expense is a voucher no more.
  bool isVoucher(ReceiptItemLine row) =>
      row.item.amount > 0 &&
      row.sourceIndex >= 0 &&
      result.lines[row.sourceIndex].kind == ReceiptLineKind.depositRefund;
  double vouchers = sumOf(rows.where(isVoucher).map((row) => row.item.amount));
  double others =
      -sumOf(rows.where((row) => !isVoucher(row)).map((row) => row.item.amount));
  double othersAsRead = sumOf(result.lines
      .where((line) => line.kind != ReceiptLineKind.depositRefund)
      .map((line) => line.amount));
  if (!isTotal(othersAsRead) && !isTotal(others)) return total;
  double paid = roundToDecimals(total - vouchers, 9);
  return paid > 0 ? paid : total;
}

// Returns `row` with `discount` (as printed, negative) taken off its amount. The unit price follows
// the net amount.
ReceiptItemLine _withDiscount(ReceiptItemLine row, double discount, int decimals,
    {bool lowConfidence = false}) {
  double gross = row.grossAmount ?? row.item.amount.abs();
  double total = roundToDecimals((row.discount ?? 0) + discount, decimals);
  double net = roundToDecimals(gross + total, decimals);
  CompositeItemDraft item = row.item.copy()..amount = -net;
  if (item.quantity != null && item.quantity! > 0) {
    item.unitPrice = net / item.quantity!;
  }
  return ReceiptItemLine(
    item: item,
    sourceIndex: row.sourceIndex,
    sourceText: row.sourceText,
    discount: total,
    grossAmount: gross,
    flagged: row.flagged || lowConfidence,
    categorySource: row.categorySource,
    namedByRule: row.namedByRule,
  );
}

// Splits `amount` over `weights` in proportion, rounded to `decimals`. The largest weight takes the
// rounding difference, so the parts add up to `amount`.
List<double> _proportional(double amount, List<double> weights, int decimals) {
  double sum = weights.fold(0.0, (a, b) => a + b);
  if (weights.isEmpty || sum == 0) return [for (double _ in weights) 0];
  List<double> parts = [
    for (double w in weights) roundToDecimals(amount * w / sum, decimals)
  ];
  int largest = 0;
  for (int i = 1; i < weights.length; i++) {
    if (weights[i] > weights[largest]) largest = i;
  }
  double rest = roundToDecimals(amount - parts.fold(0.0, (a, b) => a + b), decimals);
  parts[largest] = roundToDecimals(parts[largest] + rest, decimals);
  return parts;
}

// A discount on the whole receipt, waiting to be placed: as printed (negative), and the row it was
// printed under when it is that row's share.
class _ReceiptDiscount {
  _ReceiptDiscount(this.index, this.line, this.rowIndex);

  final int index;
  final ReceiptLine line;
  final int? rowIndex;
}

// Returns the review rows for `result`. Each line's amount becomes a signed item amount: what adds to
// the bill is an expense.
//
// With `mergeDiscounts`, a discount on one line merges into the line above it, and discounts on the
// whole receipt follow `receiptDiscounts`: one income item per category, named after the discount,
// with the lines at their printed prices; or spread over the lines, where a share printed under a
// line comes off that line and a discount printed once is split in proportion to the lines' amounts.
// Without `mergeDiscounts`, every discount stays a line of its own, in the category of the line above.
//
// `deposits` takes deposit and deposit refund lines when the user has a Deposits category; without
// it they take their own category. `categoryOverrides` holds the user's corrections by line index,
// and `removed` the lines the user deleted. `discountName` names a receipt discount whose printed
// texts differ. A line that takes a discount keeps its printed amount and the discount in its note,
// written by `discountNote`. A line that one of `itemRules` names takes its name, and its category unless the user
// corrected it. A discount takes only the name, because shops print the same text for discounts on any item.
List<ReceiptItemLine> receiptItemLines(
  ReceiptScanResult result, {
  required ResolvedReceiptCategory Function(ReceiptLine line) categoryFor,
  bool mergeDiscounts = true,
  ReceiptDiscountMode receiptDiscounts = ReceiptDiscountMode.spread,
  int decimals = 2,
  ReceiptCategoryChoice? deposits,
  Map<int, ReceiptCategoryChoice> categoryOverrides = const {},
  Set<int> removed = const {},
  ItemRenameRules itemRules = const ItemRenameRules.none(),
  String discountName = "Discount",
  String Function(double gross, double discount)? discountNote,
}) {
  List<ReceiptItemLine> rows = [];
  List<_ReceiptDiscount> pending = [];
  for (int index = 0; index < result.lines.length; index++) {
    if (removed.contains(index)) continue;
    ReceiptLine line = result.lines[index];
    ReceiptItemLine? above = rows.isEmpty ? null : rows.last;
    bool aboveTakes = above != null &&
        above.item.amount < 0 &&
        above.item.amount.abs() + line.amount > 0;
    if (line.kind == ReceiptLineKind.discount && mergeDiscounts) {
      if (line.isReceiptDiscount) {
        bool share = line.discountScope == ReceiptDiscountScope.receiptShare;
        pending.add(_ReceiptDiscount(
            index, line, share && aboveTakes ? rows.length - 1 : null));
        continue;
      }
      if (aboveTakes) {
        rows[rows.length - 1] = _withDiscount(above, line.amount, decimals,
            lowConfidence: line.lowConfidence);
        continue;
      }
      // A line discount with no line above it to take it counts as one on the whole receipt.
      pending.add(_ReceiptDiscount(index, line, null));
      continue;
    }
    bool isDeposit = line.kind == ReceiptLineKind.deposit ||
        line.kind == ReceiptLineKind.depositRefund;
    ReceiptCategoryChoice? override = categoryOverrides[index];
    ItemRenameRule? rule = itemRules.of(line.text);
    ResolvedReceiptCategory resolved;
    if (override != null) {
      resolved = ResolvedReceiptCategory(override, source: ReceiptCategorySource.user);
    } else if (rule?.categoryPk case String categoryPk when line.kind != ReceiptLineKind.discount) {
      resolved = ResolvedReceiptCategory(ReceiptCategoryChoice(categoryPk, rule!.subCategoryPk),
          source: ReceiptCategorySource.itemRule);
    } else if (isDeposit && deposits != null) {
      resolved = ResolvedReceiptCategory(deposits, source: ReceiptCategorySource.deposits);
    } else if (line.kind == ReceiptLineKind.discount &&
        above != null &&
        above.item.categoryPk != null) {
      // A separate discount line counts in the category of the line it belongs to.
      resolved = ResolvedReceiptCategory(
          ReceiptCategoryChoice(above.item.categoryPk!, above.item.subCategoryPk),
          source: ReceiptCategorySource.discountedLine);
    } else {
      resolved = categoryFor(line);
    }
    double amount = roundToDecimals(-line.amount, decimals);
    CompositeItemDraft item = CompositeItemDraft(
      name: rule?.name ?? line.text,
      amount: amount,
      kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
      categoryPk: resolved.choice?.categoryPk,
      subCategoryPk: resolved.choice?.subCategoryPk,
      quantity: line.quantity,
      quantityUnit: line.unit,
      unitPrice: line.unitPrice,
    );
    rows.add(ReceiptItemLine(
      item: item,
      sourceIndex: index,
      sourceText: line.text,
      flagged: line.lowConfidence || resolved.guessed || line.quantityDisagrees,
      categorySource: resolved.source,
      namedByRule: rule != null,
    ));
  }
  if (pending.isEmpty) return _withDiscountNotes(rows, decimals, discountNote);

  // The expense lines a discount printed once is split over.
  List<int> targets = [
    for (int i = 0; i < rows.length; i++)
      if (rows[i].item.amount < 0 &&
          rows[i].item.kind == CompositeItemKind.expense)
        i
  ];
  double unattached = roundToDecimals(
      pending
          .where((d) => d.rowIndex == null)
          .fold(0.0, (sum, d) => sum + d.line.amount),
      decimals);

  if (receiptDiscounts == ReceiptDiscountMode.spread && targets.isNotEmpty) {
    for (_ReceiptDiscount d in pending.where((d) => d.rowIndex != null)) {
      rows[d.rowIndex!] = _withDiscount(rows[d.rowIndex!], d.line.amount, decimals,
          lowConfidence: d.line.lowConfidence);
    }
    if (unattached != 0) {
      List<double> parts = _proportional(unattached,
          [for (int i in targets) rows[i].item.amount.abs()], decimals);
      for (int k = 0; k < targets.length; k++) {
        if (parts[k] == 0) continue;
        rows[targets[k]] = _withDiscount(rows[targets[k]], parts[k], decimals);
      }
    }
    return _withDiscountNotes(rows, decimals, discountNote);
  }

  // One discount item per category, in the order the categories first appear. Shares count in the
  // category of their line; a discount printed once is split by the categories' amounts.
  Map<String?, double> byCategory = {};
  for (_ReceiptDiscount d in pending.where((d) => d.rowIndex != null)) {
    String? category = rows[d.rowIndex!].item.categoryPk;
    byCategory[category] = (byCategory[category] ?? 0) + d.line.amount;
  }
  if (unattached != 0) {
    Map<String?, double> weights = {};
    for (int i in targets) {
      String? category = rows[i].item.categoryPk;
      weights[category] = (weights[category] ?? 0) + rows[i].item.amount.abs();
    }
    if (weights.isEmpty) weights[null] = 1;
    List<String?> keys = weights.keys.toList();
    List<double> parts =
        _proportional(unattached, [for (String? k in keys) weights[k]!], decimals);
    for (int k = 0; k < keys.length; k++) {
      byCategory[keys[k]] = (byCategory[keys[k]] ?? 0) + parts[k];
    }
  }
  Map<String, int> textCounts = {};
  for (_ReceiptDiscount d in pending) {
    if (d.line.text.isEmpty) continue;
    textCounts[d.line.text] = (textCounts[d.line.text] ?? 0) + 1;
  }
  String name = textCounts.length == 1
      ? textCounts.keys.single
      : textCounts.isEmpty
          ? discountName
          : (textCounts.entries.toList()
                ..sort((a, b) => b.value.compareTo(a.value)))
              .first
              .key;
  List<String?> order = [
    for (ReceiptItemLine row in rows) row.item.categoryPk,
    null,
  ];
  int n = 0;
  for (String? category in order.toSet()) {
    double share = roundToDecimals(byCategory[category] ?? 0, decimals);
    if (share == 0) continue;
    n++;
    rows.add(ReceiptItemLine(
      item: CompositeItemDraft(
        name: name,
        amount: -share,
        kind: share < 0 ? CompositeItemKind.income : CompositeItemKind.expense,
        categoryPk: category,
      ),
      // Discount rows have no printed line of their own; negative indices keep them apart.
      sourceIndex: -n,
      sourceText: name,
      flagged: category == null,
      categorySource: ReceiptCategorySource.discountedLine,
    ));
  }
  return _withDiscountNotes(rows, decimals, discountNote);
}

// Writes the printed amount and the discount of each row that took a discount into its item's note,
// with `discountNote` or else as "9.40, discount −0.42".
List<ReceiptItemLine> _withDiscountNotes(List<ReceiptItemLine> rows, int decimals,
    String Function(double gross, double discount)? discountNote) {
  for (ReceiptItemLine row in rows) {
    if (row.discount == null || row.discount == 0 || row.grossAmount == null) continue;
    String text = discountNote?.call(row.grossAmount!, row.discount!) ??
        "${row.grossAmount!.toStringAsFixed(decimals)}, discount "
            "−${row.discount!.abs().toStringAsFixed(decimals)}";
    row.item.note = row.item.note.isEmpty ? text : row.item.note + "\n" + text;
  }
  for (ReceiptItemLine row in rows) {
    row.item.offWords = machineWordsOf(row.item.note);
  }
  return rows;
}

// Folds expense and income rows into one item per category, named `categoryName` of it, in the order
// each category first appears. The item's note lists the names of the folded lines, each with its own note
// (a discount) in brackets, and names the tags and people that the user gave the lines. Rows without a category stay as
// they are.
List<ReceiptItemLine> foldReceiptLines(
  List<ReceiptItemLine> rows, {
  required String Function(ReceiptCategoryChoice category) categoryName,
  int decimals = 2,
}) {
  Map<ReceiptCategoryChoice, int> byCategory = {};
  Map<ReceiptCategoryChoice, List<String>> texts = {};
  Map<ReceiptCategoryChoice, List<ReceiptItemLine>> lines = {};
  List<ReceiptItemLine> folded = [];
  for (ReceiptItemLine row in rows) {
    String? categoryPk = row.item.categoryPk;
    if (categoryPk == null) {
      folded.add(row);
      continue;
    }
    ReceiptCategoryChoice key =
        ReceiptCategoryChoice(categoryPk, row.item.subCategoryPk);
    lines.putIfAbsent(key, () => []).add(row);
    int? at = byCategory[key];
    if (at == null) {
      byCategory[key] = folded.length;
      texts[key] = [_foldedText(row)];
      folded.add(ReceiptItemLine(
        item: CompositeItemDraft(
          name: categoryName(key),
          amount: row.item.amount,
          kind: row.item.kind,
          categoryPk: key.categoryPk,
          subCategoryPk: key.subCategoryPk,
        ),
        sourceIndex: row.sourceIndex,
        sourceText: row.sourceText,
        flagged: row.flagged,
      ));
    } else {
      texts[key]!.add(_foldedText(row));
      ReceiptItemLine existing = folded[at];
      double amount =
          roundToDecimals(existing.item.amount + row.item.amount, decimals);
      folded[at] = ReceiptItemLine(
        item: existing.item
          ..amount = amount
          ..kind = amount > 0
              ? CompositeItemKind.income
              : CompositeItemKind.expense,
        sourceIndex: existing.sourceIndex,
        sourceText: existing.sourceText,
        flagged: existing.flagged || row.flagged,
      );
    }
  }
  for (MapEntry<ReceiptCategoryChoice, int> entry in byCategory.entries) {
    CompositeItemDraft item = folded[entry.value].item
      ..note = texts[entry.key]!.where((t) => t.isNotEmpty).join("\n")
      ..tagPks = {for (ReceiptItemLine line in lines[entry.key]!) ...line.item.tagPks}.toList()
      ..personPks = {for (ReceiptItemLine line in lines[entry.key]!) ...line.item.personPks}.toList();
    // Only the words that count in a line's own note count here.
    item.offWords = machineWordsOf(item.note).difference({
      for (ReceiptItemLine line in lines[entry.key]!)
        ...machineWordsOf(line.item.note).difference(line.item.offWords),
    });
  }
  return folded;
}

String _foldedText(ReceiptItemLine row) {
  String name = row.item.name.trim().isEmpty ? row.sourceText : row.item.name.trim();
  return row.item.note.isEmpty || name.isEmpty ? name : "$name (${row.item.note.replaceAll("\n", "; ")})";
}

// Returns how many printed lines each folded row stands for, by the row's category.
Map<ReceiptCategoryChoice, int> foldedLineCounts(List<ReceiptItemLine> rows) {
  Map<ReceiptCategoryChoice, int> counts = {};
  for (ReceiptItemLine row in rows) {
    if (row.item.categoryPk == null) continue;
    ReceiptCategoryChoice key =
        ReceiptCategoryChoice(row.item.categoryPk!, row.item.subCategoryPk);
    counts[key] = (counts[key] ?? 0) + 1;
  }
  return counts;
}

// Whether a scan fills a composite that is saved already or a transaction that is being split.
bool _scansIntoExisting(CompositeDraft draft) =>
    draft.compositePk != null || draft.adoptPk != null;

// The category that an entry's money has before a scan: the one picked for its Not itemized line, or
// else the one chosen for the whole entry.
CategoryChoice? _categoryBeforeScan(CompositeDraft draft) {
  if (draft.restCategoryPk != null) return draft.restCategory;
  return draft.categoryPk == null ? null : draft.rootCategory;
}

// Returns the category that a receipt gets from its scanned items: the one that holds most of their
// value. In an entry that exists, the part of its total that the items leave out counts in the
// category it has, so a scan that reads a third of a payment doesn't move the whole of it. `total` replaces the
// draft's for a receipt in another currency than the draft's amounts.
CategoryChoice? receiptCategory(
    CompositeDraft draft, List<CompositeItemDraft> items, {double? total}) {
  CategoryChoice? before =
      _scansIntoExisting(draft) ? _categoryBeforeScan(draft) : null;
  double whole = total ?? (draft.keepTotal ? draft.total! : draft.itemsSum);
  return largestCategory([
    ...categoryParts(items),
    if (before != null)
      (before, whole - sumOf(items.map((item) => item.amount))),
  ]);
}

// Whether a receipt names another currency than the one of the draft's amounts, for a draft in `account`.
bool receiptCurrencyDiffers(ReceiptScanResult result, CompositeDraft draft, TransactionWallet? account) {
  String? own = draft.currencyIn(account);
  return result.currency != null && own != null && result.currency!.toLowerCase() != own;
}

// Returns what the account was charged for a draft whose receipt is in another currency, signed: the amount that the
// user typed, or that of the transaction or bank row that the draft was made from. Null when none is known, and an
// estimate says nothing about it.
double? accountCharge(CompositeDraft draft) {
  if (draft.payment case TransactionCurrency payment) {
    return payment.isEstimate ? null : payment.accountAmount;
  }
  if (!_scansIntoExisting(draft) && !draft.hasOwnTotal) return null;
  double total = draft.keepTotal ? draft.total! : draft.itemsSum;
  return total == 0 ? null : total;
}

// Fills `draft` with the review's items. A new composite takes the receipt's merchant, its date and
// time, and as the kept total the amount `paid` in the review, or else the receipt's printed total, so
// a mismatch shows as Not itemized. An amount that the user typed, or the charge of a bank row, stays the
// total instead. A composite that exists, or a transaction being split, keeps its date and its total: the
// bank's charge is the total the items must make up. The composite gets the `category` the user picked in
// the review, or else receiptCategory, or else `fallback`. The Not itemized difference follows it, except
// that money of an existing entry stays in the category it had. Every item gets the goal and budgets that the
// draft's items share, and the ones that wait for its first item. The tags and people of the draft stay.
//
// A receipt in another currency than the draft's amounts gives the composite its currency and its total. What the
// account was charged stays, and otherwise the account pays an estimate at the rate of the day.
void applyReceiptToDraft(
  CompositeDraft draft,
  List<CompositeItemDraft> items, {
  required ReceiptScanResult result,
  double? paid,
  DateTime? date,
  CategoryChoice? category,
  ReceiptCategoryChoice? fallback,
  TransactionWallet? account,
  DatedRates? rates,
}) {
  bool existing = _scansIntoExisting(draft);
  bool differs = receiptCurrencyDiffers(result, draft, account);
  AccountAmountSource? sourceBefore = draft.currency?.source;
  double? charge = differs ? accountCharge(draft) : null;
  CategoryChoice? before = existing ? _categoryBeforeScan(draft) : null;
  double itemsSum = sumOf(items.map((item) => item.amount));
  // The receipt's own total, signed like its items.
  double? receiptTotal = (paid ?? result.total)?.abs();
  if (receiptTotal != null && itemsSum <= 0) receiptTotal = -receiptTotal;
  CategoryChoice? chosen = category ??
      receiptCategory(draft, items, total: differs ? receiptTotal ?? itemsSum : null);
  if (chosen == null && fallback != null) {
    chosen = (
      categoryPk: fallback.categoryPk,
      subCategoryPk: fallback.subCategoryPk
    );
  }
  double previousTotal = draft.keepTotal ? draft.total! : draft.itemsSum;
  draft.newItemGoalAndBudgets = goalAndBudgetsOfNewItem(draft);
  draft.items = [
    for (CompositeItemDraft item in items)
      item.copy()
        ..transactionPk = null
        ..takeGoalAndBudgets(draft.newItemGoalAndBudgets!),
  ];
  if (draft.name.trim().isEmpty && result.merchant != null) {
    draft.name = result.merchant!;
  }
  if (!existing) {
    draft.source = CompositeSource.receiptScan;
    if (date != null) draft.date = date;
  }
  if (differs) {
    _takeReceiptCurrency(draft, result.currency!.toLowerCase(),
        account: account!,
        total: receiptTotal ?? (existing ? draft.itemsSum : null),
        charge: charge,
        source: sourceBefore ?? AccountAmountSource.userAmount,
        rates: rates);
  } else if (existing) {
    draft.total = previousTotal;
  } else if (!draft.hasOwnTotal) {
    draft.total = receiptTotal;
  }
  if (before != null) {
    draft.restCategoryPk = before.categoryPk;
    draft.restSubCategoryPk = before.subCategoryPk;
  }
  if (chosen != null) draft.setRootCategory(chosen);
}

// Takes the draft's items and its `total` as amounts in the currency of a receipt, with what the account was charged.
void _takeReceiptCurrency(
  CompositeDraft draft,
  String currency, {
  required TransactionWallet account,
  required double? total,
  required double? charge,
  required AccountAmountSource source,
  DatedRates? rates,
}) {
  draft.total = total;
  draft.ownTotal = null;
  draft.exchangeRate = null;
  draft.exchangeRateCurrency = null;
  draft.exchangeRateOrigin = null;
  if (currency == account.currency) {
    draft.currency = null;
    if (charge != null) draft.total = charge;
    return;
  }
  double original = total ?? draft.itemsSum;
  draft.currency = charge != null
      ? TransactionCurrency.withAmounts(
          originalAmount: original,
          originalCurrency: currency,
          accountAmount: charge,
          source: source,
          decimals: account.decimals,
        )
      : TransactionCurrency.atRate(
          originalAmount: original,
          originalCurrency: currency,
          rate: accountRateOn(draft.date,
                  currency: currency, accountCurrency: account.currency ?? "", rates: rates) ??
              0,
          decimals: account.decimals,
        );
}
