import 'dart:async';
import 'dart:math';

import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProvider.dart';

// Repeats a request that the provider refused because it was busy (docs/features/ai-providers.md §5.3).

// How a provider's busy models are asked again.
class AiRetryRule {
  const AiRetryRule({required this.waits, required this.refusalsCount});

  // How long to wait before each further try.
  final List<Duration> waits;
  // Whether a refused request counts against the user's quota. The requests that follow from one tap then share their
  // waits: a request after one that was refused starts with the wait that this one had reached.
  final bool refusalsCount;
}

const Map<AiProvider, AiRetryRule> aiRetryRules = {
  AiProvider.gemini: AiRetryRule(
    waits: [Duration(seconds: 10), Duration(seconds: 30), Duration(seconds: 90)],
    refusalsCount: true,
  ),
  AiProvider.openRouter: AiRetryRule(
    waits: [
      Duration(seconds: 4),
      Duration(seconds: 8),
      Duration(seconds: 16),
      Duration(seconds: 30),
      Duration(seconds: 30),
    ],
    refusalsCount: false,
  ),
};

// The longest wait that a provider can ask for. A request that would have to wait longer fails at once.
const Duration aiLongestWait = Duration(minutes: 2);

// Runs `attempt`, a request to `model`, until it answers, fails for a reason that another try can't change, or used up
// its tries. While it waits, `cancellation.waiting` says for what. Throws the error of the last try, or an
// AiCancelledException once `cancellation` is cancelled.
Future<T> withAiRetries<T>(
  Future<T> Function() attempt, {
  required String model,
  AiCancellation? cancellation,
  Random? random,
}) async {
  random ??= Random();
  AiRetryRule rule = aiRetryRules[aiProviderOf(model)]!;
  int first = rule.refusalsCount ? min(cancellation?.waitsUsed[model] ?? 0, rule.waits.length - 1) : 0;
  Duration waited = Duration.zero;
  for (int used = first;; used++) {
    try {
      T answer = await attempt();
      // An answer to the first try brings the shortest wait back.
      cancellation?.waitsUsed[model] = used == first ? 0 : used;
      return answer;
    } on AiException catch (e) {
      if (!e.canRetry || used == rule.waits.length) rethrow;
      // Spreads the tries of many apps, so that they don't all come back at the same moment.
      Duration wait = rule.waits[used] * (0.8 + 0.4 * random.nextDouble());
      Duration? asked = e.retryAfter;
      if (asked != null && asked > aiLongestWait) rethrow;
      if (asked != null && asked > wait) wait = asked;
      waited += wait;
      if (cancellation?.mostWaiting case Duration most when waited > most) rethrow;
      await _wait(
        AiWait(
          length: wait,
          nextTry: used - first + 2,
          tries: rule.waits.length - first + 1,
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
