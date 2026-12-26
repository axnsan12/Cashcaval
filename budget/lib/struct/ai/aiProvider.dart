// The companies that answer requests, and how a model's setting names the one it belongs to.
enum AiProvider {
  gemini("Gemini"),
  openRouter("OpenRouter");

  const AiProvider(this.label);

  // The provider's own name, which no language translates.
  final String label;
}

// Starts the models of OpenRouter in the settings and in a request. A model without a prefix is Gemini's,
// as in the settings of earlier versions.
const String _openRouterPrefix = "openrouter:";

AiProvider aiProviderOf(String model) => model.trim().startsWith(_openRouterPrefix)
    ? AiProvider.openRouter
    : AiProvider.gemini;

// Returns the ID that the provider itself uses for `model`.
String aiModelId(String model) {
  String trimmed = model.trim();
  return trimmed.startsWith(_openRouterPrefix)
      ? trimmed.substring(_openRouterPrefix.length).trim()
      : trimmed;
}

// Returns the name of OpenRouter's model `id` in the settings and in a request.
String openRouterModel(String id) => _openRouterPrefix + id.trim();
