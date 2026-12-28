import 'package:budget/functions.dart';
import 'package:budget/pages/aiSettingsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart' show externalIcon;
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// What the buttons of an AI feature do while the user hasn't turned it on (docs/features/ai-providers.md §5.8).

// Returns whether `feature` is on. When it isn't, explains it first, and offers to open the AI settings, where the user
// can add a key and turn it on, or to hide its buttons.
Future<bool> checkAiFeature(BuildContext context, AiFeature feature) async {
  bool hasKey = (await loadLinkedAiProviders()).isNotEmpty;
  if (isAiFeatureOn(feature)) return true;
  if (!context.mounted) return false;
  dynamic openSettings = await openPopup(
    context,
    icon: externalIcon(Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
    title: feature.titleKey.tr(),
    description: (feature.titleKey + "-explained").tr() + "\n\n" + (hasKey ? "ai-feature-off" : "ai-feature-needs-key").tr(),
    onSubmitLabel: "open-gemini-settings".tr(),
    onSubmit: () => popRoute(context, true),
    onCancelLabel: "do-not-show-again".tr(),
    onCancel: () => popRoute(context, false),
  );
  if (openSettings == false) await setAiFeature(feature, false);
  if (openSettings != true || !context.mounted) return false;
  await pushRoute(context, const AiSettingsPage());
  await loadLinkedAiProviders();
  return isAiFeatureOn(feature);
}

// Builds what holds a button of `feature`, and again when a feature is turned on or off. `shown` is whether the button
// belongs there.
class AiFeatureBuilder extends StatelessWidget {
  const AiFeatureBuilder({required this.feature, required this.builder, super.key});

  final AiFeature feature;
  final Widget Function(BuildContext context, bool shown) builder;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: aiFeaturesChanged,
        builder: (context, _, _) => builder(context, showsAiFeature(feature)),
      );
}
