import 'package:budget/struct/ai/aiClient.dart';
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

// Sends `request` to its text model. Throws as AiClient.send does.
Future<AiResponse> sendAi(AiRequest request, {AiCancellation? cancellation}) => withAiRetries(
      () => aiClientFor(request.model).send(request, cancellation: cancellation),
      model: request.model,
      cancellation: cancellation,
    );

// Sends the next request of a conversation to its model. Throws as AiClient.converse does.
Future<AiTurn> converseAi(
  AiRequest request,
  List<(AiTurn, AiFunctionResults)> turns, {
  String? only,
  AiCancellation? cancellation,
}) =>
    withAiRetries(
      () => aiClientFor(request.model).converse(request, turns, only: only, cancellation: cancellation),
      model: request.model,
      cancellation: cancellation,
    );

// Asks the decision model of `request` its questions, through `client` when a test gives one. Throws as
// AiClient.decide does.
Future<AiDecisions> decideAi(AiRequest request, {AiClient? client, AiCancellation? cancellation}) =>
    withAiRetries(
      () => (client ?? aiClientFor(request.model)).decide(request, cancellation: cancellation),
      model: request.model,
      cancellation: cancellation,
    );
