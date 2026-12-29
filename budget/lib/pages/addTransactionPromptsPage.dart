import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/editAssociatedTitlesPage.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/pages/transactionsListPage.dart';
import 'package:budget/struct/addTransactionPrompts.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingHighlight.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// Opens the steps page as a settings row.
class AddTransactionStepsSetting extends StatelessWidget {
  const AddTransactionStepsSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerOpenPage(
      openPage: AddTransactionPromptsPage(),
      title: "add-transaction-steps".tr(),
      description: "add-transaction-steps-description".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.edit_note_outlined
          : Icons.edit_note_rounded,
    );
  }
}

/// Chooses which fields are asked for when a transaction is added, and in
/// which order.
class AddTransactionPromptsPage extends StatefulWidget {
  const AddTransactionPromptsPage({super.key});

  @override
  State<AddTransactionPromptsPage> createState() =>
      _AddTransactionPromptsPageState();
}

class _AddTransactionPromptsPageState extends State<AddTransactionPromptsPage> {
  Future<void> setEnabled(String key, bool enabled) async {
    List<String> order = orderAfterToggle(appStateSettings, key, enabled);
    await updateSettings("addTransactionOrder", order,
        updateGlobalState: false);
    await updateSettings(key, enabled, updateGlobalState: false);
    setState(() {});
  }

  Future<void> move(int from, int to) async {
    // ReorderableListView reports the target before the moved row leaves.
    if (to > from) to -= 1;
    List<String> order = orderAfterMove(appStateSettings, from, to);
    await updateSettings("addTransactionOrder", order,
        updateGlobalState: false);
    setState(() {});
  }

  void openOptions(String key) {
    Widget? options;
    switch (key) {
      case promptTitle:
        options = Column(
          children: [
            SettingsContainerDropdown(
              title: "suggested-titles".tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.recommend_outlined
                  : Icons.recommend_rounded,
              initial:
                  (appStateSettings["initialPromptRecommendedTitles"] ?? 0)
                      .toString(),
              items: ["0", "1"],
              getLabel: (value) => value == "1"
                  ? "suggested-titles-up-to-three".tr()
                  : "suggested-titles-one".tr(),
              onChanged: (value) {
                updateSettings(
                    "initialPromptRecommendedTitles", int.parse(value),
                    updateGlobalState: false);
              },
            ),
            AskForNotesToggle(),
            SettingsContainerSwitch(
              title: "date-time-button".tr(),
              description: "date-time-button-description".tr(),
              initialValue: appStateSettings["askForDateTimeWithTitle"] != false,
              onSwitched: (value) {
                updateSettings("askForDateTimeWithTitle", value,
                    updateGlobalState: false);
              },
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.calendar_month_outlined
                  : Icons.calendar_month_rounded,
            ),
          ],
        );
        break;
      case promptCategory:
        options = SettingsContainer(
          title: "reorder-categories".tr(),
          description: "reorder-categories-description".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.flip_to_front_outlined
              : Icons.flip_to_front_rounded,
          onTap: () {
            popRoute(context);
            openBottomSheet(context, ReorderCategoriesPopup(), fullSnap: true);
          },
        );
        break;
      case promptAmount:
        openBottomSheet(context, NumberPadFormatSettingPopup());
        return;
      case promptNote:
        options = AttachmentButtonSetting();
        break;
    }
    if (options == null) return;
    openBottomSheet(
      context,
      PopupFramework(
        title: promptInfo(key).labelKey.tr().capitalizeFirst,
        hasPadding: false,
        child: options,
      ),
    );
  }

  Widget promptRow(String key, {required bool enabled, int? index}) {
    PromptInfo prompt = promptInfo(key);
    return Padding(
      key: ValueKey(key),
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 2),
      child: SettingHighlightTarget(
        title: prompt.labelKey.tr(),
        child: promptRowContent(prompt, enabled: enabled, index: index),
      ),
    );
  }

  Widget promptRowContent(PromptInfo prompt,
      {required bool enabled, int? index}) {
    String key = prompt.key;
    return Container(
      decoration: BoxDecoration(
        color: getColor(context, "lightDarkAccentHeavyLight"),
        borderRadius: BorderRadius.circular(12),
      ),
      padding:
          const EdgeInsetsDirectional.only(start: 15, end: 4, top: 4, bottom: 4),
      child: Row(
        children: [
          Icon(prompt.icon, color: Theme.of(context).colorScheme.primary),
          SizedBox(width: 15),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(
                  text: prompt.labelKey.tr().capitalizeFirst,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
                if (prompt.descriptionKey != null)
                  TextFont(
                    text: prompt.descriptionKey!.tr(),
                    fontSize: 12,
                    maxLines: 2,
                    textColor: getColor(context, "textLight"),
                  ),
              ],
            ),
          ),
          if (prompt.hasOptions)
            IconButton(
              tooltip: "more-options".tr(),
              icon: Icon(appStateSettings["outlinedIcons"]
                  ? Icons.more_vert_outlined
                  : Icons.more_vert_rounded),
              onPressed: () => openOptions(key),
            ),
          IconButton(
            tooltip: enabled ? "remove".tr() : "add".tr(),
            icon: Icon(
              enabled
                  ? Icons.remove_circle_rounded
                  : Icons.add_circle_rounded,
              color: enabled
                  ? getColor(context, "expenseAmount")
                  : getColor(context, "incomeAmount"),
            ),
            onPressed: () => setEnabled(key, !enabled),
          ),
          if (enabled && index != null)
            ReorderableDragStartListener(
              index: index,
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 8, vertical: 10),
                child: Icon(Icons.drag_handle_rounded),
              ),
            )
          else
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: 8, vertical: 10),
              child: Icon(Icons.drag_handle_rounded,
                  color: getColor(context, "textInactive").withOpacity(0.3)),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    List<String> enabled = enabledPrompts(appStateSettings);
    List<String> disabled = disabledPrompts(appStateSettings);
    String sequence = enabled.isEmpty
        ? "no-add-transaction-steps".tr()
        : [
            for (int i = 0; i < enabled.length; i++)
              "${i + 1}) " + promptInfo(enabled[i]).labelKey.tr().capitalizeFirst
          ].join("  ›  ");
    return PageFramework(
      title: "add-steps-title".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 13),
          child: Container(
            decoration: BoxDecoration(
              color: getColor(context, "lightDarkAccentHeavyLight"),
              borderRadius: BorderRadius.circular(15),
            ),
            padding: const EdgeInsetsDirectional.all(15),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(
                  text: "add-transaction-steps-info".tr(),
                  fontSize: 14,
                  maxLines: 6,
                ),
                SizedBox(height: 12),
                TextFont(
                  text: "add-transaction-steps-sequence".tr(),
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  maxLines: 2,
                ),
                SizedBox(height: 3),
                TextFont(
                  text: sequence,
                  fontSize: 13,
                  maxLines: 4,
                  textColor: getColor(context, "textLight"),
                ),
              ],
            ),
          ),
        ),
        SizedBox(height: 5),
        SettingsContainerSwitch(
          title: "save-after-last-step".tr(),
          description: "save-after-last-step-description".tr(),
          initialValue: appStateSettings["addTransactionAfterPrompts"] != false,
          onSwitched: (value) {
            updateSettings("addTransactionAfterPrompts", value,
                updateGlobalState: false);
          },
          icon: appStateSettings["outlinedIcons"]
              ? Icons.playlist_add_check_outlined
              : Icons.playlist_add_check_rounded,
        ),
        SizedBox(height: 10),
        ReorderableListView(
          shrinkWrap: true,
          physics: NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          onReorder: move,
          children: [
            for (int i = 0; i < enabled.length; i++)
              promptRow(enabled[i], enabled: true, index: i),
          ],
        ),
        SizedBox(height: 15),
        for (String key in disabled) promptRow(key, enabled: false),
        SizedBox(height: 40),
      ],
    );
  }
}
