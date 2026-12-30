import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiProviders.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/receiptScan.dart' show ReceiptScanResult;

// What a receipt scan sent to the model and what came back, for the diagnostics that the user can send from the review
// (docs/diagnostics.md). The scan hands the record to the review page and keeps nothing itself, so the record is gone
// once that page closes. It is never written to disk.

// One request of a scan, with the model's answer or the failure.
class ReceiptScanTurn {
  const ReceiptScanTurn({
    required this.request,
    required this.at,
    required this.elapsed,
    this.answer,
    this.finishReason,
    this.result,
    this.error,
  });

  final AiRequest request;
  final DateTime at;
  // How long the answer took, with the waits for a busy model.
  final Duration elapsed;
  // The text that the model returned, or null when none arrived.
  final String? answer;
  final String? finishReason;
  // What the app read from the answer.
  final ReceiptScanResult? result;
  // Why the request failed, or why its answer can't be read. Null when it was read.
  final Object? error;
}

class ReceiptScanRecord {
  final List<ReceiptScanTurn> turns = [];

  // Returns the turn whose answer gave the lines of `result`, or null.
  ReceiptScanTurn? turnOf(ReceiptScanResult result) =>
      turns.where((turn) => identical(turn.result?.lines, result.lines)).lastOrNull;

  // Sends `request`, reads the answer with `read` and records both. Throws what sendAi and `read` throw. A request that
  // the user cancels leaves no turn, and one that the app gave up on as too slow does.
  Future<T> ask<T>(
    AiRequest request,
    T Function(AiResponse response) read, {
    AiCancellation? cancellation,
  }) async {
    DateTime at = DateTime.now();
    Stopwatch watch = Stopwatch()..start();
    AiResponse? response;
    void add({Object? value, Object? error}) => turns.add(ReceiptScanTurn(
          request: request,
          at: at,
          elapsed: watch.elapsed,
          answer: response?.text ?? (error is AiException ? error.answer : null),
          finishReason: response?.finishReason,
          result: value is ReceiptScanResult ? value : null,
          error: error,
        ));
    try {
      response = await sendAi(request, cancellation: cancellation);
      T value = read(response);
      add(value: value);
      return value;
    } catch (e) {
      if (cancellation?.wasTooSlow == true) {
        add(error: AiException(AiErrorKind.tooSlow, provider: aiProviderOf(request.model)));
      } else if (cancellation?.isCancelled != true) {
        add(error: e);
      }
      rethrow;
    }
  }
}
