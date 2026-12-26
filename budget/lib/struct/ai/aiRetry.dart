import 'dart:async';
import 'dart:math';

import 'package:budget/struct/ai/aiClient.dart';

// Repeats a request that the provider refused because it was busy (docs/features/ai-providers.md §5.3).

// How long to wait before each further try.
const List<Duration> aiRetryWaits = [
  Duration(seconds: 4),
  Duration(seconds: 8),
  Duration(seconds: 16),
  Duration(seconds: 30),
  Duration(seconds: 30),
];

// The longest wait that a provider can ask for. A request that would have to wait longer fails at once.
const Duration aiLongestWait = Duration(seconds: 60);

// Runs `attempt` until it answers, fails for a reason that another try can't change, or used up its
// tries. While it waits, `cancellation.waiting` says for what. Throws the error of the last try, or an
// AiCancelledException once `cancellation` is cancelled.
Future<T> withAiRetries<T>(
  Future<T> Function() attempt, {
  AiCancellation? cancellation,
  Random? random,
}) async {
  random ??= Random();
  for (int failed = 0;; failed++) {
    try {
      return await attempt();
    } on AiException catch (e) {
      if (!e.canRetry || failed == aiRetryWaits.length) rethrow;
      // Spreads the tries of many apps, so that they don't all come back at the same moment.
      Duration wait = aiRetryWaits[failed] * (0.8 + 0.4 * random.nextDouble());
      Duration? asked = e.retryAfter;
      if (asked != null && asked > aiLongestWait) rethrow;
      if (asked != null && asked > wait) wait = asked;
      await _wait(
        AiWait(
          length: wait,
          nextTry: failed + 2,
          tries: aiRetryWaits.length + 1,
        ),
        cancellation,
      );
    }
  }
}

Future<void> _wait(AiWait wait, AiCancellation? cancellation) async {
  if (cancellation?.isCancelled == true) throw const AiCancelledException();
  Completer<void> over = Completer();
  Timer timer = Timer(wait.length, over.complete);
  cancellation?.waiting.value = wait;
  try {
    await Future.any([over.future, if (cancellation != null) cancellation.whenCancelled]);
  } finally {
    timer.cancel();
    cancellation?.waiting.value = null;
  }
  if (cancellation?.isCancelled == true) throw const AiCancelledException();
}
