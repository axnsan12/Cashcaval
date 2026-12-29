import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiRequest.dart';

// The models of OpenRouter that were tested with Cashcaval (docs/features/ai-providers.md §5.6), so that a
// user doesn't have to choose among hundreds.
class TestedAiModel {
  const TestedAiModel({
    required this.id,
    required this.name,
    required this.kind,
    this.inputPrice = 0,
    this.outputPrice = 0,
    this.needsTraining = false,
    this.oftenBusy = false,
    this.takesChoices = true,
  });

  // OpenRouter's ID, without the prefix of the settings.
  final String id;
  final String name;
  final AiModelKind kind;
  // US dollars for a million tokens. Both are 0 for a free model. OpenRouter's own list has the current
  // prices once it is loaded.
  final double inputPrice;
  final double outputPrice;
  // Whether its provider may train on what is sent, so that it answers only when the user allows that.
  final bool needsTraining;
  final bool oftenBusy;
  // Whether a decision model picks one of several answers. One that doesn't gets a yes/no question for each.
  final bool takesChoices;

  bool get free => inputPrice == 0 && outputPrice == 0;
}

// The first model of each kind is the default for a user who has only an OpenRouter key.
const List<TestedAiModel> testedAiModels = [
  TestedAiModel(
    id: "particle-ai/particle-1:free",
    name: "Particle-1",
    kind: AiModelKind.text,
    needsTraining: true,
    oftenBusy: true,
  ),
  TestedAiModel(
    id: "particle-ai/particle-1",
    name: "Particle-1",
    kind: AiModelKind.text,
    inputPrice: 0.07,
    outputPrice: 0.5,
  ),
  TestedAiModel(
    id: "google/gemini-3.5-flash-lite",
    name: "Gemini 3.5 Flash Lite",
    kind: AiModelKind.text,
    inputPrice: 0.3,
    outputPrice: 2.5,
  ),
  TestedAiModel(
    id: "respan/span-01-lite:free",
    name: "Span-01 Lite",
    kind: AiModelKind.decision,
    takesChoices: false,
  ),
  TestedAiModel(
    id: "google/gemini-decision-2",
    name: "Gemini Decision 2",
    kind: AiModelKind.decision,
    inputPrice: 0.1,
  ),
];

List<TestedAiModel> testedAiModelsOf(AiModelKind kind) =>
    [for (TestedAiModel model in testedAiModels) if (model.kind == kind) model];

// Returns the tested model that `model` of the settings or a request names, or null.
TestedAiModel? testedAiModel(String model) {
  if (aiProviderOf(model) != AiProvider.openRouter) return null;
  String id = aiModelId(model);
  for (TestedAiModel tested in testedAiModels) {
    if (tested.id == id) return tested;
  }
  return null;
}
