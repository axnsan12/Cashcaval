import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/promptPreviewPage.dart' show aiSecondaryText;
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiTestedModels.dart';
import 'package:budget/struct/ai/openRouterModels.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Every model of OpenRouter that can answer requests of one kind, with a search field (AP-05). Pops the model
// that the user picked, as the settings name it.
class OpenRouterModelsPage extends StatefulWidget {
  const OpenRouterModelsPage({required this.kind, required this.current, super.key});

  final AiModelKind kind;
  // The model that is ticked, as the settings name it.
  final String current;

  @override
  State<OpenRouterModelsPage> createState() => _OpenRouterModelsPageState();
}

class _OpenRouterModelsPageState extends State<OpenRouterModelsPage> {
  OpenRouterModelList? list = savedOpenRouterModels();
  bool loading = false;
  String? loadError;
  String typed = "";
  final TextEditingController otherId = TextEditingController();

  @override
  void initState() {
    super.initState();
    // The user asked for the list by opening the page.
    if (list == null) load();
  }

  @override
  void dispose() {
    otherId.dispose();
    super.dispose();
  }

  Future<void> load() async {
    if (loading) return;
    setState(() {
      loading = true;
      loadError = null;
    });
    OpenRouterModelList? loaded;
    String? error;
    try {
      loaded = await loadOpenRouterModels();
    } on AiException catch (e) {
      error = e.message();
    }
    if (!mounted) return;
    setState(() {
      loading = false;
      loadError = error;
      list = loaded ?? list;
    });
  }

  void pick(String id) {
    if (aiModelId(id).isNotEmpty) popRoute(context, openRouterModel(aiModelId(id)));
  }

  @override
  Widget build(BuildContext context) {
    SearchQuery query = SearchQuery(typed);
    List<OpenRouterModel> models = [
      for (OpenRouterModel model in list?.of(widget.kind) ?? const [])
        if (query.matchesAny([model.name, model.id])) model,
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return PageFramework(
      title: "openrouter-models-title".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      slivers: [
        SliverPadding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          sliver: SliverList.list(
            children: [
              TextInput(
                key: const ValueKey("openrouter-search"),
                labelText: "ai-search-models".tr(),
                icon: Icons.search_rounded,
                autocorrect: false,
                padding: EdgeInsetsDirectional.zero,
                onChanged: (value) => setState(() => typed = value),
              ),
              SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextFont(
                      text: loading
                          ? "gemini-loading-models".tr()
                          : list == null
                              ? ""
                              : "gemini-models-loaded-on".tr(args: [
                                  getWordedDateShort(list!.loadedAt,
                                      includeYear: true, showTodayTomorrow: false),
                                ]),
                      fontSize: 13,
                      maxLines: 3,
                      textColor: aiSecondaryText(context),
                    ),
                  ),
                  SizedBox(width: 10),
                  Button(
                    key: const ValueKey("openrouter-refresh"),
                    label: "gemini-refresh-models".tr(),
                    fontSize: 13,
                    padding: const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 8),
                    disabled: loading,
                    onTap: load,
                  ),
                ],
              ),
              if (loadError != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(top: 8),
                  child: TextFont(
                    key: const ValueKey("openrouter-models-error"),
                    text: loadError!,
                    fontSize: 14,
                    maxLines: 5,
                    textColor: getColor(context, "warningOrange"),
                  ),
                ),
              SizedBox(height: 12),
              TextInput(
                key: const ValueKey("openrouter-model-input"),
                labelText: "gemini-other-model".tr(),
                controller: otherId,
                autocorrect: false,
                padding: EdgeInsetsDirectional.zero,
                onSubmitted: pick,
                onChanged: (_) => setState(() {}),
              ),
              if (otherId.text.trim().isNotEmpty) ...[
                SizedBox(height: 8),
                Button(label: "gemini-use-model".tr(), onTap: () => pick(otherId.text)),
              ],
              SizedBox(height: 14),
              if (models.isNotEmpty)
                Padding(
                  padding: const EdgeInsetsDirectional.only(bottom: 8),
                  child: TextFont(
                    text: "ai-prices-note".tr(),
                    fontSize: 12,
                    maxLines: 2,
                    textColor: aiSecondaryText(context),
                  ),
                )
              else if (list != null)
                TextFont(
                  text: "ai-no-models-found".tr(),
                  fontSize: 14,
                  maxLines: 3,
                  textColor: aiSecondaryText(context),
                ),
            ],
          ),
        ),
        SliverPadding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          sliver: SliverList.builder(
            itemCount: models.length,
            itemBuilder: (context, index) {
              OpenRouterModel model = models[index];
              return OpenRouterModelRow(
                id: model.id,
                name: model.name,
                inputPrice: model.inputPrice,
                outputPrice: model.outputPrice,
                tested: testedAiModel(openRouterModel(model.id)) != null,
                selected: openRouterModel(model.id) == widget.current,
                onTap: () => pick(model.id),
              );
            },
          ),
        ),
        SliverToBoxAdapter(child: SizedBox(height: 40)),
      ],
    );
  }
}

// A model of OpenRouter: its name and ID, and "Free" or its prices at the end.
class OpenRouterModelRow extends StatelessWidget {
  const OpenRouterModelRow({
    required this.id,
    this.name,
    this.inputPrice,
    this.outputPrice,
    this.note = "",
    this.tested = false,
    this.selected = false,
    required this.onTap,
    super.key,
  });

  final String id;
  final String? name;
  // US dollars for a million tokens, or null when they aren't known.
  final double? inputPrice;
  final double? outputPrice;
  // What to know before picking the model, in the warning colour.
  final String note;
  final bool tested;
  final bool selected;
  final VoidCallback onTap;

  static String _price(double price) =>
      "\$" + (price == 0 || price >= 0.01 ? price.toStringAsFixed(2) : price.toStringAsFixed(3));

  @override
  Widget build(BuildContext context) {
    bool free = inputPrice == 0 && outputPrice == 0;
    Color secondary = aiSecondaryText(context);
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 6),
      child: Tappable(
        key: ValueKey("openrouter-model-" + id),
        onTap: onTap,
        borderRadius: 12,
        color: selected
            ? Theme.of(context).colorScheme.secondaryContainer
            : getColor(context, "lightDarkAccentHeavyLight"),
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(text: name ?? id, fontSize: 15, maxLines: 2),
                    if (name != null)
                      TextFont(text: id, fontSize: 12, maxLines: 2, textColor: secondary),
                    if (tested)
                      TextFont(
                        text: "ai-tested".tr(),
                        fontSize: 12,
                        textColor: Theme.of(context).colorScheme.primary,
                      ),
                    if (note.isNotEmpty)
                      TextFont(
                        text: note,
                        fontSize: 12,
                        maxLines: 3,
                        textColor: getColor(context, "warningOrange"),
                      ),
                  ],
                ),
              ),
              if (inputPrice != null && outputPrice != null) ...[
                SizedBox(width: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: free
                      ? [
                          TextFont(
                            text: "ai-free".tr(),
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            textColor: getColor(context, "incomeAmount"),
                          ),
                        ]
                      : [
                          TextFont(
                            text: "ai-price-in".tr(args: [_price(inputPrice!)]),
                            fontSize: 12,
                            textColor: secondary,
                          ),
                          if (outputPrice != 0)
                            TextFont(
                              text: "ai-price-out".tr(args: [_price(outputPrice!)]),
                              fontSize: 12,
                              textColor: secondary,
                            ),
                        ],
                ),
              ],
              if (selected) ...[
                SizedBox(width: 8),
                Icon(Icons.check_rounded, color: Theme.of(context).colorScheme.primary),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
