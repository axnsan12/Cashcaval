import 'dart:async';

import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiErrorLog.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiRetry.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/ai/openRouterClient.dart';
import 'package:budget/struct/ai/openRouterModels.dart';

// The app's way to a model: it finds the client of the model's provider and tries again while the
// provider is busy.

// The client the app uses for OpenRouter. Tests replace it with one on a fake HTTP client.
OpenRouterClient openRouterClient = OpenRouterClient(
  allowTraining: openRouterTrainingAllowed,
  takesTemperature: openRouterModelTakesTemperature,
);

AiClient aiClientFor(String model) => switch (aiProviderOf(model)) {
      AiProvider.gemini => geminiClient,
      AiProvider.openRouter => openRouterClient,
    };

// Runs `attempt` with the retries of the model's provider. Notes the error that a request ends with for the AI settings.
Future<T> _withLog<T>(AiRequest request, AiCancellation? cancellation, Future<T> Function() attempt) async {
  int tries = 0;
  try {
    return await withAiRetries(() {
      tries++;
      return attempt();
    }, model: request.model, cancellation: cancellation);
  } on AiException catch (e) {
    unawaited(aiErrorLog.add(request, e, tries: tries));
    rethrow;
  } on AiCancelledException {
    if (cancellation?.wasTooSlow == true) unawaited(aiErrorLog.addTooSlow(request, tries: tries));
    rethrow;
  }
}

// Sends `request` to its text model. Throws as AiClient.send does.
Future<AiResponse> sendAi(AiRequest request, {AiCancellation? cancellation}) => _withLog(
      request,
      cancellation,
      () => aiClientFor(request.model).send(request, cancellation: cancellation),
    );

// Sends the next request of a conversation to its model. Throws as AiClient.converse does.
Future<AiTurn> converseAi(
  AiRequest request,
  List<(AiTurn, AiFunctionResults)> turns, {
  String? only,
  AiCancellation? cancellation,
}) =>
    _withLog(
      request,
      cancellation,
      () => aiClientFor(request.model).converse(request, turns, only: only, cancellation: cancellation),
    );

// Asks the decision model of `request` its questions, through `client` when a test gives one. Throws as
// AiClient.decide does.
Future<AiDecisions> decideAi(AiRequest request, {AiClient? client, AiCancellation? cancellation}) => _withLog(
      request,
      cancellation,
      () => (client ?? aiClientFor(request.model)).decide(request, cancellation: cancellation),
    );
