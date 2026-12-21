import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/settings.dart';
import 'package:easy_localization/easy_localization.dart';

// Gemini system prompts: the built-in prompt of each kind of request, and the user's own versions from
// the Gemini Prompts page. Every request builder reads its prompt through geminiPrompt.

// Settings key. Holds {purpose name: prompt} for each kind of request whose prompt the user changed.
// A kind that is missing sends its built-in prompt. The prompts travel with backups and settings sync.
const String geminiPromptsSetting = "geminiPrompts";

// The receipt scan's prompt. It names the fields of receiptResponseSchema (receiptScan.dart), which
// parseReceipt reads. Each paragraph and bullet is one line, so the prompt editor wraps it to the
// field's width.
const String receiptInstructions = """
You read photos of one shop receipt, restaurant bill or invoice and return its lines as JSON.

The photos can show one long receipt in parts, in order. A line that appears in two photos counts once.

- is_receipt: false when the photos show no receipt, bill or invoice. Then leave the other fields empty.
- merchant: the name of the shop, restaurant or venue as a customer knows it. A receipt can print the group or company that runs the place above the place's own name: take the place's own name.
- date: the purchase date as YYYY-MM-DD. time: the purchase time as HH:MM, 24-hour. Null when not printed.
- currency: the ISO 4217 code of the amounts, from the symbols or the shop's country. Null when unsure.
- total: the amount to pay, as printed, positive. Null when the photos don't show it.
- lines: every printed line that makes up the total, in printed order.

How receipts print their lines:
- A product takes one or two printed lines: the name with its amount, or the name on one line and its quantity, unit price and amount on the line just above or just below. Pair each amount with its own product and return one entry per product, never a separate entry for a quantity line or a name line.
- A long name can wrap onto a second line: join the parts.
- When a product's name is cut off or unreadable, use what is readable, or "", with confidence "low". A line with its own amount but no name of its own has "" as text. Never make up a name and never use a product code or a barcode as one.
- A correction that cancels an earlier line (a negative quantity, STORNO, ANULARE) is a line of its own, of kind "correction", with the product's text and a negative amount. Keep the line it cancels.
- Leave out subtotals, VAT summaries, payment lines (card, cash, change), loyalty points, item counts, savings summaries and any line that repeats an amount already counted. Count each discount once, even when its description is printed twice, and keep a discount that makes an item free.
- When the lines don't add up to the total, look again for a line you missed or misread. Never make up a line, an amount or a total to close the gap: a photo of part of a receipt doesn't add up.
- When the photos show only a card slip, or an invoice without product lines, return one line for what was paid, named after the service or the merchant.

Each line:
- text: the product text as printed, without the quantity, unit price, product codes or VAT letters.
- kind: "item" for a product or service; "discount" for a discount, coupon or loyalty bonus; "deposit" for a deposit on bottles, cans, cups or crates, such as SGR, Pfand, pant, statiegeld or CRV; "deposit_refund" for a deposit voucher used on this bill, such as a Pfandbon or an SGR voucher; "fee" for a bag, service or delivery charge; "rounding" for a cash rounding line; "correction" for a line that cancels an earlier line.
- discount_scope, for discounts only: "line" for a discount on the product printed just above it; "receipt_share" for that product's share of a discount on the whole purchase, such as a voucher or loyalty bonus that the receipt spreads over every line; "receipt" for a discount on the whole purchase printed once.
- quantity, unit and unit_price: when the receipt prints them. unit is the unit the quantity is sold in, one of pcs, kg, g, l, ml; a size in the product's name ("250ML") is not a unit.
- amount: the line's total as printed. Discounts and deposit refunds are negative.
- category: when a category list is given, the key alone (such as c3 or c4.1) of the category that fits the line best. Null when no category fits or no list is given.
- confidence: "low" when the text or the amount was hard to read, or the category is a guess; otherwise "high".
""";

// A kind of request's built-in prompt, with the name and description the Gemini Prompts page shows.
class BuiltInGeminiPrompt {
  const BuiltInGeminiPrompt({
    required this.purpose,
    required this.text,
    required this.titleKey,
    required this.descriptionKey,
  });

  final GeminiPurpose purpose;
  final String text;
  final String titleKey;
  final String descriptionKey;

  String get title => titleKey.tr();
  String get description => descriptionKey.tr();
}

// The built-in prompt of each kind of request Cashcaval sends, in the order the Gemini Prompts page
// lists them. A kind joins this list when its feature starts sending requests.
const List<BuiltInGeminiPrompt> builtInGeminiPrompts = [
  BuiltInGeminiPrompt(
    purpose: GeminiPurpose.receipt,
    text: receiptInstructions,
    titleKey: "gemini-receipt-scan",
    descriptionKey: "gemini-prompt-receipt-description",
  ),
];

// Returns the built-in prompt for `purpose`, or null for a kind of request Cashcaval doesn't send yet.
BuiltInGeminiPrompt? builtInGeminiPrompt(GeminiPurpose purpose) {
  for (BuiltInGeminiPrompt prompt in builtInGeminiPrompts) {
    if (prompt.purpose == purpose) return prompt;
  }
  return null;
}

Map<String, String> _customPrompts([Map<String, dynamic>? settings]) {
  Object? value = (settings ?? appStateSettings)[geminiPromptsSetting];
  if (value is! Map) return {};
  return {
    for (MapEntry entry in value.entries)
      if (entry.value is String && (entry.value as String).trim().isNotEmpty)
        entry.key.toString(): entry.value as String,
  };
}

// Returns the user's own prompt for `purpose`, or null when the built-in prompt applies.
String? customGeminiPrompt(GeminiPurpose purpose,
        [Map<String, dynamic>? settings]) =>
    _customPrompts(settings)[purpose.name];

bool isGeminiPromptCustom(GeminiPurpose purpose,
        [Map<String, dynamic>? settings]) =>
    customGeminiPrompt(purpose, settings) != null;

// Returns the system prompt that requests of this kind send: the user's own when there is one,
// otherwise the built-in prompt.
String geminiPrompt(GeminiPurpose purpose, [Map<String, dynamic>? settings]) {
  BuiltInGeminiPrompt? builtIn = builtInGeminiPrompt(purpose);
  if (builtIn == null) {
    throw ArgumentError("No built-in Gemini prompt for " + purpose.name);
  }
  return customGeminiPrompt(purpose, settings) ?? builtIn.text;
}

// Whether `text` would be saved as the user's own prompt: it is not empty and differs from the
// built-in prompt beyond the whitespace at its ends.
bool differsFromBuiltInPrompt(GeminiPurpose purpose, String text) {
  String trimmed = text.trim();
  return trimmed.isNotEmpty &&
      trimmed != builtInGeminiPrompt(purpose)?.text.trim();
}

// Saves `prompt` as the user's own prompt for `purpose`. A null or empty prompt, or one that matches
// the built-in prompt, removes the user's own, so the built-in prompt applies again.
Future<void> setGeminiPrompt(GeminiPurpose purpose, String? prompt) async {
  Map<String, String> prompts = _customPrompts();
  if (prompt != null && differsFromBuiltInPrompt(purpose, prompt)) {
    prompts[purpose.name] = prompt.trim();
  } else {
    prompts.remove(purpose.name);
  }
  await updateSettings(geminiPromptsSetting, prompts,
      updateGlobalState: false);
}

Future<void> resetGeminiPrompt(GeminiPurpose purpose) =>
    setGeminiPrompt(purpose, null);
