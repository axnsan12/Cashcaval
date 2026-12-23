import 'package:budget/struct/external/scan/scanTemplateSession.dart' show scanTemplateInstructions;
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
- A deposit voucher is a line even when it is printed under the total as a payment. Return it once, with kind "deposit_refund", and keep the total as printed.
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

// The statement template's prompt. It names the fields of statementTemplateResponseSchema
// (statementTemplateSession.dart), which statementTemplateFromAnswer reads.
const String statementTemplateInstructions = """
You write a template that reads the transactions of a bank or card statement in PDF form. You get the statement's text, one printed row per line, with the cells of a row separated by two spaces. When the first line says "digits masked", the digits of amounts and other numbers have been replaced by other digits, and the days of dates by other days of the same month: how they are printed is real, their values are not, and the amounts don't add up. A line "--- page N ---" marks a page break and a line "--- N lines left out ---" marks text that was cut from the middle.

Cashcaval runs your template on the real statement and checks the transactions it reads against the totals that the statement prints. A template that doesn't reproduce them is rejected, so write it for exactly this layout.

- issuer: the name of the bank or card issuer as the statement prints it.
- recognise: two to five words or short phrases that every statement of this layout prints, such as the issuer's name and a heading of the transaction table. Copy them exactly as printed and leave out anything that changes from one statement to the next, such as names, dates and amounts.
- row_pattern: a regular expression that reads one transaction line, in Dart (ECMAScript) syntax, matched anywhere in the line. Use the named groups (?<date>...), (?<description>...) and either (?<amount>...) or both (?<debit>...) and (?<credit>...). Add (?<sign>...) when the direction is a separate word or symbol next to the amount, and (?<balance>...) when the line prints the balance after the transaction. Match the amount with its sign or its CR/DR marker inside the group when it is part of the same word. Match every line that is a transaction, those with money in and those with money out, and no other: not headings, page totals or the opening and closing balance lines. Allow for the spacing between cells: use \\s+ or \\s{2,} rather than a fixed number of spaces. The pattern reads later statements too, so never write a month name, a year or any other text of one transaction into it: read a month name with [^\\d\\s]+. In this and every other pattern, use each group name once, even in alternatives, and don't repeat a group that contains +, * or {n,}, as in (\\w+\\s*)+: such a pattern is rejected. Escape backslashes for JSON.
- date_format: the shape of the date in the date group, with dd, MM and yyyy (or yy), and MMM for an abbreviated month name, such as dd.MM.yyyy, dd/MM/yy or dd MMM yyyy.
- decimal_separator: "," when amounts print as 1.234,56 and "." when they print as 1,234.56.
- unsigned_are: the direction of an amount that has no sign, marker or sign group: "debit" when such amounts are payments out, "credit" when they are money in.
- credit_signs and debit_signs: the words or symbols of the sign group that mean money in and money out, such as ["+", "CR"] and ["-", "DR"]. Null when there is no sign group.
- opening_pattern, closing_pattern, debits_pattern, credits_pattern: a regular expression for the line that prints the opening balance, the closing balance, the total money out and the total money in, with the amount in a named group (?<value>...). Look for each of the four in the lines before the first and after the last transaction, and give a pattern for every one that is printed, because these let Cashcaval check your template. Null only for a figure the statement doesn't print. The amount must be on the same line as its label.
- negate_balances: true when the statement prints what is owed as a positive number, as card statements do, so that a balance of 100.00 means the account owes 100.00. False otherwise.
- period_pattern: a regular expression for the line that prints the period, with the named groups (?<start>...) and (?<end>...) in date_format. Null when the statement prints none.

When a previous template and a description of what was wrong with it are given, write a corrected template for the same statement.
""";

// The prompt for suggestions on unmatched rows. It names the fields of reconcileResponseSchema
// (geminiReconcile.dart), which validateReconcileAnswer reads. Each paragraph and bullet is one line,
// so the prompt editor wraps it to the field's width.
const String reconcileInstructions = """
You help a user reconcile a bank account with a budgeting app. You get rows from the bank that the app has no entry for, entries of the app that no bank row matches, and the difference between the bank's balance and the app's balance. Suggest which rows belong together, and which changes explain the difference. The app checks every suggestion, and the user confirms each one.

The data:
- First comes the difference to explain, the currency, and what is hidden in the texts. The difference is the bank's balance minus the app's balance.
- Then come up to three tables. Each row is: token | day | amount | text.
- token: x1, x2, … for a bank row; c1, c2, … for an entry of the app in this account; o1, o2, … for an entry of another account of the app. Use only tokens from the data.
- day: the number of days after the last day when both sides agreed. Amounts are signed, and an expense is negative.
- text: what the bank printed, or the title the user gave the entry.
- Hidden names and numbers: when the data says that they are hidden, "Person 1", "Person 2" stand for people, and a person has the same placeholder in every row. "Person 1 or Person 2" is a name that both of them have. A long number is replaced by another number, the same one in every row, so a long number that a bank row and an entry share is strong evidence that they belong together. The replaced number itself means nothing.

The kinds of suggestion (kind), with the tokens each one names (rows):
- link: one bank row (x) and one entry (c) that are the same payment, with the same amount. Their days can differ by a few days.
- group: several bank rows (x) and one entry (c), when the amounts of the bank rows add up to the amount of the entry. Look for these before you call a bank row missing: a payment and its fee or tax often arrive as separate bank rows.
- duplicate: two entries (c) with the same amount, at most a day apart, that the user entered twice for one payment. Add one bank row (x) with that amount when there is one.
- missing: one bank row (x) that the app lacks, with no entry that fits.
- wrong_account: one bank row (x) and an entry of another account (o) with the same amount, when the payment is in the wrong account in the app.

Rules:
- Use each token in at most one suggestion.
- Suggest only what the amounts and the texts support. An empty list is a good answer.
- reason: one short sentence for the user, in plain words, about why the rows belong together. Never repeat a hidden number.
- summary: two to four plain sentences for the user, written after the suggestions, about why the app's balance differs from the bank's. Name the causes the suggestions cover, such as a duplicate entry or a missing fee, with their amounts, and say what the suggestions leave unexplained. Do not mention a row that you did not suggest. Write in plain text, without lists or markdown, and never repeat a hidden number. Use an empty string when there is nothing to explain.
- explains: how much the suggestion moves the app's balance toward the bank's. For a duplicate it is minus the amount of one of the entries, so deleting a duplicate expense of -19.30 gives 19.30. For missing it is the bank row's amount, and for wrong_account it is the amount of the entry of the other account. Null for link and group, and when no difference was given.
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
  BuiltInGeminiPrompt(
    purpose: GeminiPurpose.statementTemplate,
    text: statementTemplateInstructions,
    titleKey: "gemini-statement-template",
    descriptionKey: "gemini-prompt-statement-template-description",
  ),
  BuiltInGeminiPrompt(
    purpose: GeminiPurpose.scanTemplate,
    text: scanTemplateInstructions,
    titleKey: "gemini-scan-template",
    descriptionKey: "gemini-prompt-scan-template-description",
  ),
  BuiltInGeminiPrompt(
    purpose: GeminiPurpose.reconcile,
    text: reconcileInstructions,
    titleKey: "gemini-reconcile",
    descriptionKey: "gemini-prompt-reconcile-description",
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
