import 'dart:async';

import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProviders.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:budget/struct/receiptScan.dart';

// The check of a scanned receipt's lines against its printed total. When they don't add up, the app first drops
// discounts and deposits that the receipt prints a second time under its total, and then asks the model once more in
// the same conversation (docs/features/composite-transactions.md, "The sum check").

// The first answer has to come within this time for a second request to follow, and the second answer too. The user
// waits for both, and a slow model would take minutes more.
const Duration receiptCheckTime = Duration(seconds: 30);

// Returns by how much the lines come to more than the printed total: negative when they come to less, 0 when they add
// up, and null without a printed total. A total can count the deposit vouchers or leave them to the payments under it
// (receiptAmountPaid), so the smaller of the two gaps counts.
double? receiptGap(ReceiptScanResult result) => _gap(result)?.gap;

({double gap, bool withoutVouchers})? _gap(ReceiptScanResult result) {
  double? total = result.total;
  if (total == null) return null;
  double gapTo(double sum) {
    double gap = roundToDecimals(sum - total, 6);
    return gap.abs() < 0.005 ? 0 : gap;
  }

  double vouchers = result.lines
      .where((line) => line.kind == ReceiptLineKind.depositRefund)
      .fold(0.0, (sum, line) => sum + line.amount);
  double gap = gapTo(result.linesSum);
  double others = gapTo(result.linesSum - vouchers);
  return total + vouchers > 0 && others.abs() < gap.abs()
      ? (gap: others, withoutVouchers: true)
      : (gap: gap, withoutVouchers: false);
}

// Returns `result` without the discounts and deposits at its end that repeat earlier ones, when the lines add up
// without them, and otherwise `result` as it is. Shops name a coupon or the deposits again under the total, and the
// answer can hold them as lines of their own.
ReceiptScanResult withoutRepeatedLines(ReceiptScanResult result) {
  double gap = receiptGap(result) ?? 0;
  if (gap == 0) return result;
  List<ReceiptLine> lines = [...result.lines];
  List<ReceiptLine> repeated = [];
  for (int i = lines.length - 1; i > 0; i--) {
    ReceiptLine line = lines[i];
    // A voucher and a rounding line are printed under the total too, among the repeats.
    if (line.kind == ReceiptLineKind.depositRefund || line.kind == ReceiptLineKind.rounding) continue;
    if (line.kind != ReceiptLineKind.discount && line.kind != ReceiptLineKind.deposit) break;
    if (line.amount.sign != gap.sign || !_repeatsEarlierLines(lines, i)) break;
    repeated.insert(0, lines.removeAt(i));
    ReceiptScanResult rest = result.copyWith(lines: lines, repeated: repeated);
    if (receiptGap(rest) == 0) return rest;
  }
  return result;
}

// Whether the line at `index` has the amount of an earlier line of its kind, or of all of them together.
bool _repeatsEarlierLines(List<ReceiptLine> lines, int index) {
  ReceiptLine line = lines[index];
  List<double> earlier = [
    for (ReceiptLine other in lines.take(index))
      if (other.kind == line.kind) other.amount,
  ];
  bool isAmount(double amount) => (amount - line.amount).abs() < 0.005;
  return earlier.any(isAmount) || (earlier.length > 1 && isAmount(earlier.fold(0.0, (a, b) => a + b)));
}

String _amount(double amount) {
  String cents = amount.toStringAsFixed(2);
  return (double.parse(cents) - amount).abs() < 0.000001 ? cents : amount.toString();
}

// Returns `request` with the answer it got and a message that states the difference and asks for a corrected answer.
// The message names a line whose amount is the difference, because that line often repeats others. It says twice that
// lines can't be changed to fit, so that a photo of a part of a receipt keeps its difference.
AiRequest receiptCheckRequest(AiRequest request, {required String answer, required ReceiptScanResult result}) {
  var (:gap, :withoutVouchers) = _gap(result)!;
  String? suspect = result.lines
      .where((line) => line.text.isNotEmpty && (line.amount - gap).abs() < 0.005)
      .lastOrNull
      ?.text;
  return request.copyWith(followUps: [
    ...request.followUps,
    AiFollowUp(
      answer: answer,
      message: "The lines of your answer${withoutVouchers ? ", without the deposit vouchers," : ""} add up to "
          "${_amount(roundToDecimals(result.total! + gap, 6))}, but the total is "
          "${_amount(result.total!)}. That is ${_amount(gap.abs())} too ${gap > 0 ? "much" : "little"}. "
          "Compare every line with the photos again, and the total too. Likely causes: a line was missed, read twice "
          "or misread, or a discount was counted twice because the receipt names it under the products and again at "
          "the bottom. "
          "${suspect == null ? "" : "The amount of the line \"$suspect\" is exactly this difference: check whether it "
              "repeats what other lines already say. "}"
          "Then return the whole answer again, corrected. Change only what the photos show to be wrong. Never add, "
          "remove or change a line only to make the sum fit: when the photos don't explain the difference, for "
          "example because they show only a part of the receipt, return the same lines as before.",
    ),
  ]);
}

// Sends a request, and returns what `read` makes of the answer.
typedef AskModel = Future<T> Function<T>(AiRequest request, T Function(AiResponse response) read,
    {AiCancellation? cancellation});

Future<T> _askModel<T>(AiRequest request, T Function(AiResponse response) read,
        {AiCancellation? cancellation}) async =>
    read(await sendAi(request, cancellation: cancellation));

// Sends a receipt scan's `request` through `ask` and reads the answer with `read`. When the lines don't add up, a
// second request asks for a correction, and `onCheck` runs before it. Its answer counts only when it adds up. When it
// doesn't, fails or takes too long, the first answer stays with its difference, which the review shows. Throws what the
// first request throws, and an AiCancelledException once the user cancels either.
Future<ReceiptScanResult> scanReceipt(
  AiRequest request, {
  required ReceiptScanResult Function(AiResponse response) read,
  required AiCancellation cancellation,
  AskModel ask = _askModel,
  void Function()? onCheck,
  Duration checkTime = receiptCheckTime,
}) async {
  Stopwatch watch = Stopwatch()..start();
  late String answer;
  ReceiptScanResult first = await ask(request, (response) {
    answer = response.text;
    return withoutRepeatedLines(read(response));
  }, cancellation: cancellation);
  double? gap = receiptGap(first);
  if (gap == null || gap == 0 || watch.elapsed > checkTime) return first;

  onCheck?.call();
  // Half of the time is left for the answer. The first answer can stand, so a model that stays busy ends the check.
  AiCancellation check = AiCancellation(earlier: cancellation, mostWaiting: checkTime * 0.5);
  unawaited(cancellation.whenCancelled.then((_) => check.cancel()));
  Timer limit = Timer(checkTime, () => check.cancel(tooSlow: true));
  try {
    ReceiptScanResult second = await ask(
      receiptCheckRequest(request, answer: answer, result: first),
      (response) => withoutRepeatedLines(read(response)),
      cancellation: check,
    );
    return receiptGap(second) == 0 ? second : first;
  } on AiCancelledException {
    if (cancellation.isCancelled) rethrow;
    return first;
  } on AiException {
    return first;
  } on ReceiptParseException {
    return first;
  } finally {
    limit.cancel();
  }
}
