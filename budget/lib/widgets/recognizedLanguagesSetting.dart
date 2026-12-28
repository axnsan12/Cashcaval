import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/recognizedLanguages.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Names the languages that app scans and statements read dates in, and opens the sheet to pick them. The
// settings show it, and so do the pages of scans and statements. With `suggested`, it names the languages of dates
// that weren't read instead, and the sheet lists them first.
class RecognizedLanguagesSetting extends StatelessWidget {
  const RecognizedLanguagesSetting({this.suggested = const [], this.onChanged, super.key});

  final List<String> suggested;
  // Gets the new languages after the user changed them here.
  final void Function(List<String> languages)? onChanged;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: recognizedLanguagesChanges,
        builder: (context, _, __) => SettingsContainer(
          title: (suggested.isEmpty ? "recognized-languages" : "dates-in-another-language").tr(),
          description:
              (suggested.isEmpty ? recognizedLanguages(context) : suggested)
                  .map(languageDisplayFilter)
                  .join(", "),
          icon: appStateSettings["outlinedIcons"] == true ? Icons.translate_outlined : Icons.translate_rounded,
          onTap: () async {
            if (await pickRecognizedLanguages(context, suggested: suggested) case List<String> picked) onChanged?.call(picked);
          },
        ),
      );
}

// Opens the sheet with every language of the app and stores what is ticked when it closes. The languages that
// are on come first, then the `suggested` ones. Returns the languages when they changed, or null.
Future<List<String>?> pickRecognizedLanguages(BuildContext context, {List<String> suggested = const []}) async {
  List<String> before = recognizedLanguages(context);
  List<String> picked = [...before];
  await openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(
      title: "recognized-languages".tr(),
      subtitle: "recognized-languages-description".tr(),
      child: CheckItems<String>(
        key: const ValueKey("recognized-languages"),
        // The list changes what it gets.
        initial: [...before],
        items: {...before, ...suggested, ...dateWordLists.keys}.toList(),
        triggerInitialOnChanged: false,
        displayFilter: (language, _) => languageDisplayFilter(language),
        onChanged: (languages) => picked = [...languages],
      ),
    ),
  );
  if (picked.join(",") == before.join(",") || !context.mounted) return null;
  await saveRecognizedLanguages(context, picked);
  if (!context.mounted) return null;
  List<String> after = recognizedLanguages(context);
  return after.join(",") == before.join(",") ? null : after;
}
