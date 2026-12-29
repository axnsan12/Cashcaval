import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/categoryQuestion.dart';
import 'package:budget/struct/ai/categorySuggester.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' show BooleanExpressionOperators, OrderingTerm;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The consent for the category suggestions (CS-02). They send requests by themselves, so this sheet says what goes out,
// and when, before the first one. The other AI features show what they send before each request.

// Asks for the consent and turns the suggestions on. Returns whether the user agreed.
Future<bool> askForCategoryConsent(BuildContext context) async {
  AiProvider provider = categorySuggestionProvider;
  dynamic agreed = await openBottomSheet(context, fullSnap: true, CategoryConsentSheet(provider: provider));
  if (agreed != true) return false;
  await setCategorySuggestions(true, provider: provider);
  return true;
}

// Builds the request for the title that the user entered last, as if it was new. Nothing is sent. Returns null
// without a category to pick from.
Future<AiRequest?> exampleCategoryRequest() async {
  Transaction? last = await (database.select(database.transactions)
        ..where((t) => t.name.isNotValue("") & t.categoryFk.isNotValue("0"))
        ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)])
        ..limit(1))
      .getSingleOrNull();
  TransactionWallet? wallet = last == null ? null : await database.getWalletInstanceOrNull(last.walletFk);
  CategoryAsk ask = CategoryAsk(
    title: last?.name ?? "category-consent-example-title".tr(),
    amount: last?.amount ?? 640,
    currency: wallet?.currency,
  );
  CategoryKnowledge known = await CategoryPast(database).about(ask);
  if (known.options.isEmpty) return null;
  String model = currentModelOf(AiModelKind.decision);
  return CategoryQuestions([(ask, known)], model: model, choices: aiModelTakesChoices(model)).request;
}

class CategoryConsentSheet extends StatelessWidget {
  const CategoryConsentSheet({required this.provider, super.key});

  final AiProvider provider;

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    Widget header(String text) => Padding(
          padding: const EdgeInsetsDirectional.only(top: 14, bottom: 4),
          child: TextFont(
            text: text,
            fontSize: 15,
            fontWeight: FontWeight.bold,
            maxLines: 2,
            textColor: Theme.of(context).colorScheme.primary,
          ),
        );
    Widget item(String text, {required bool sent}) => Padding(
          padding: const EdgeInsetsDirectional.symmetric(vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.only(top: 2, end: 9),
                child: Icon(
                  sent
                      ? (outlined ? Icons.check_outlined : Icons.check_rounded)
                      : (outlined ? Icons.close_outlined : Icons.close_rounded),
                  size: 17,
                  color: getColor(context, sent ? "incomeAmount" : "expenseAmount"),
                ),
              ),
              Expanded(child: TextFont(text: text, fontSize: 14, maxLines: 4)),
            ],
          ),
        );
    return PopupFramework(
      title: "ai-feature-category-suggestions".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: "category-consent-intro".tr(args: [provider.label]),
            fontSize: 14,
            maxLines: 5,
          ),
          const SizedBox(height: 4),
          TextFont(
            text: "category-consent-by-itself".tr(),
            fontSize: 14,
            fontWeight: FontWeight.bold,
            maxLines: 4,
          ),
          header("category-consent-sent".tr()),
          item("category-consent-sent-title".tr(), sent: true),
          item("category-consent-sent-categories".tr(), sent: true),
          item("category-consent-sent-past".tr(), sent: true),
          header("category-consent-never".tr()),
          item("category-consent-never-details".tr(), sent: false),
          item("category-consent-never-people".tr(), sent: false),
          const SizedBox(height: 12),
          if (categorySuggestionsMoveSteps)
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 8),
              child: TextFont(
                key: const ValueKey("category-consent-steps"),
                text: "category-consent-steps".tr(),
                fontSize: 14,
                maxLines: 4,
              ),
            ),
          TextFont(
            text: switch (provider) {
              AiProvider.gemini => "gemini-privacy-line",
              AiProvider.openRouter =>
                openRouterTrainingAllowed() ? "openrouter-privacy-line-training" : "openrouter-privacy-line",
            }
                .tr(),
            fontSize: 13,
            maxLines: 6,
            textColor: aiSecondaryText(context),
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Tappable(
              key: const ValueKey("category-consent-example"),
              color: Colors.transparent,
              borderRadius: 8,
              onTap: () async {
                AiRequest? request = await exampleCategoryRequest();
                if (request != null && context.mounted) {
                  await pushRoute(context, PromptPreviewPage(request: request));
                }
              },
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(vertical: 10),
                child: TextFont(
                  text: "category-consent-example".tr(),
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  textColor: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Button(
                  key: const ValueKey("category-consent-later"),
                  label: "not-now".tr(),
                  expandedLayout: true,
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  textColor: Theme.of(context).colorScheme.onTertiaryContainer,
                  onTap: () => popRoute(context, false),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: Button(
                  key: const ValueKey("category-consent-agree"),
                  label: "category-consent-agree".tr(),
                  expandedLayout: true,
                  onTap: () => popRoute(context, true),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
        ],
      ),
    );
  }
}
