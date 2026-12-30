import 'package:budget/pages/morePageTiles.dart';
import 'package:budget/pages/settingsSearch/settingsSearchView.dart';
import 'package:budget/pages/settingsSections.dart';
import 'package:budget/struct/morePageEntries.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart' hide AppSettings;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/appRestart.dart' show setStartScreenTheme;
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/fonts.dart';
import 'package:budget/struct/navBarIconsData.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/formatSettings.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/restartApp.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/selectColor.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/struct/initializeBiometrics.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/checkWidgetLaunch.dart';
import 'package:budget/widgets/homeScreenWidgetSettings.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:budget/main.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/material_symbols_icons.dart';
import 'package:provider/provider.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/androidAppOnly.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:app_settings/app_settings.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';

//To get SHA1 Key run
// ./gradlew signingReport
//in budget\Android
//Generate new OAuth and put JSON in budget\android\app folder

class MoreActionsPage extends StatefulWidget {
  const MoreActionsPage({
    Key? key,
  }) : super(key: key);

  @override
  State<MoreActionsPage> createState() => MoreActionsPageState();
}

class MoreActionsPageState extends State<MoreActionsPage> {
  GlobalKey<PageFrameworkState> pageState = GlobalKey();
  final GlobalKey<SettingsSearchState> searchState = GlobalKey();
  bool editing = false;

  Future<void> resetPage() async {
    dynamic result = await openPopup(
      context,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.restart_alt_outlined
          : Icons.restart_alt_rounded,
      title: "reset-page-question".tr(),
      description: "reset-page-description".tr(),
      onCancelLabel: "cancel".tr(),
      onCancel: () => popRoute(context, false),
      onSubmitLabel: "reset".tr(),
      onSubmit: () => popRoute(context, true),
    );
    if (result != true) return;
    await updateSettings("morePageOrder", defaultMorePageOrder,
        updateGlobalState: false);
    for (String key in defaultMorePageOrder) {
      if (key == "morePageSettings") continue;
      await updateSettings(
          key, !hiddenByDefaultMorePageEntries.contains(key),
          updateGlobalState: false);
    }
    setState(() {});
  }

  void refreshState() {
    print("refresh settings");
    setState(() {});
  }

  /// Shows the start of the page: scrolls up and leaves the search.
  void scrollToTop() {
    searchState.currentState?.clear();
    pageState.currentState?.scrollToTop();
  }

  @override
  Widget build(BuildContext context) {
    return OrientationBuilder(builder: (context, _) {
      return PageFramework(
        key: pageState,
        title: "more-actions".tr(),
        backButton: false,
        horizontalPaddingConstrained: true,
        actions: [
          CustomPopupMenuButton(
            showButtons: false,
            keepOutFirst: appStateSettings["showFAQAndHelpLink"] == true,
            items: [
              if (appStateSettings["showFAQAndHelpLink"] == true)
                DropdownItemMenu(
                  id: "open-faq",
                  label: "faq".tr(),
                  icon: appStateSettings["outlinedIcons"]
                      ? Icons.live_help_outlined
                      : Icons.live_help_rounded,
                  action: () {
                    openUrl("https://cashcaval.cvjd.me/faq.html");
                  },
                ),
              DropdownItemMenu(
                id: "edit-page",
                label: "edit-page".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.edit_outlined
                    : Icons.edit_rounded,
                action: () {
                  setState(() {
                    editing = !editing;
                  });
                  // Brings the editing panel at the top into view.
                  scrollToTop();
                },
              ),
            ],
          ),
        ],
        listWidgets: [
          if (editing)
            MorePagesEditor(
              onDone: () => setState(() => editing = false),
              onReset: resetPage,
            )
          else
            MorePages(searchKey: searchState)
        ],
      );
    });
  }
}

/// Shows the More page's entries in the user's order, without the hidden ones,
/// under a search of all of them and of the settings.
class MorePages extends StatelessWidget {
  const MorePages({this.searchKey, super.key});
  final GlobalKey<SettingsSearchState>? searchKey;

  @override
  Widget build(BuildContext context) {
    bool hasSideNavigation = getIsFullScreen(context);
    List<String> order = fixMorePageOrder(
        appStateSettings["morePageOrder"] ?? [], defaultMorePageOrder);
    List<String> shown = [
      for (String key in order)
        if (isMorePageEntryAvailable(context, key) &&
            isMorePageEntryShown(appStateSettings, key))
          key
    ];
    return SettingsSearch(
      key: searchKey,
      onMorePage: true,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 4),
        child: Column(
          children: [
            for (List<String> row in layoutMoreEntries(shown))
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (String key in row)
                    Expanded(child: morePageEntryTile(context, key)),
                ],
              ),
            if (hasSideNavigation) SettingsRootCards(),
          ],
        ),
      ),
    );
  }
}

/// Lists every entry of the More page in one reorderable column. A tap shows
/// or hides an entry; a drag changes the order.
class MorePagesEditor extends StatefulWidget {
  const MorePagesEditor({required this.onDone, required this.onReset, super.key});
  final VoidCallback onDone;
  final VoidCallback onReset;

  @override
  State<MorePagesEditor> createState() => _MorePagesEditorState();
}

class _MorePagesEditorState extends State<MorePagesEditor> {
  @override
  Widget build(BuildContext context) {
    List<String> order = fixMorePageOrder(
        appStateSettings["morePageOrder"] ?? [], defaultMorePageOrder);
    List<String> available = [
      for (String key in order)
        if (isMorePageEntryAvailable(context, key)) key
    ];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 13),
          child: Container(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.secondaryContainer,
              borderRadius: BorderRadius.circular(15),
            ),
            padding: const EdgeInsetsDirectional.all(15),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextFont(
                        text: "editing-page".tr(),
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                      TextFont(
                        text: "editing-page-description".tr(),
                        fontSize: 13,
                        maxLines: 3,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: "reset".tr(),
                  icon: Icon(Icons.restart_alt_rounded),
                  onPressed: widget.onReset,
                ),
                IconButton(
                  tooltip: "done".tr(),
                  icon: Icon(Icons.check_rounded),
                  onPressed: widget.onDone,
                ),
              ],
            ),
          ),
        ),
        SizedBox(height: 8),
        ReorderableListView(
          shrinkWrap: true,
          physics: NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          onReorder: (from, to) async {
            if (to > from) to -= 1;
            List<String> moved = [...available];
            String key = moved.removeAt(from);
            moved.insert(to, key);
            // Unavailable entries keep their slots in the full order.
            int next = 0;
            List<String> newOrder = [
              for (String k in order)
                if (available.contains(k)) moved[next++] else k
            ];
            await updateSettings("morePageOrder", newOrder,
                updateGlobalState: false);
            setState(() {});
          },
          children: [
            for (int i = 0; i < available.length; i++)
              Padding(
                key: ValueKey(available[i]),
                padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 13, vertical: 2),
                child: Opacity(
                  opacity: isMorePageEntryShown(appStateSettings, available[i])
                      ? 1
                      : 0.45,
                  child: Tappable(
                    color: getColor(context, "lightDarkAccentHeavyLight"),
                    borderRadius: 12,
                    onTap: available[i] == "morePageSettings"
                        ? null
                        : () async {
                            await updateSettings(
                                available[i],
                                !isMorePageEntryShown(
                                    appStateSettings, available[i]),
                                updateGlobalState: false);
                            setState(() {});
                          },
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(
                          start: 15, top: 4, bottom: 4, end: 4),
                      child: Row(
                        children: [
                          Icon(morePageEntryIcon(available[i]),
                              color: Theme.of(context).colorScheme.primary),
                          SizedBox(width: 15),
                          Expanded(
                            child: TextFont(
                              text: morePageEntryLabel(available[i]),
                              fontSize: 16,
                              maxLines: 2,
                            ),
                          ),
                          if (available[i] != "morePageSettings")
                            Icon(
                              isMorePageEntryShown(
                                      appStateSettings, available[i])
                                  ? Icons.remove_circle_rounded
                                  : Icons.add_circle_rounded,
                              color: isMorePageEntryShown(
                                      appStateSettings, available[i])
                                  ? getColor(context, "expenseAmount")
                                  : getColor(context, "incomeAmount"),
                            ),
                          ReorderableDragStartListener(
                            index: i,
                            child: Padding(
                              padding: const EdgeInsetsDirectional.symmetric(
                                  horizontal: 10, vertical: 10),
                              child: Icon(Icons.drag_handle_rounded),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class EnterName extends StatelessWidget {
  const EnterName({
    Key? key,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "username".tr(),
      icon: Icons.edit,
      onTap: () {
        enterNameBottomSheet(context);
      },
    );
  }
}

Future<void> enterNameBottomSheet(context,
    {bool updatePageWhenSet = true}) async {
  return await openBottomSheet(
    context,
    popupWithKeyboard: true,
    PopupFramework(
      title: "enter-name".tr(),
      child: SelectText(
        buttonLabel: "set-name".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.person_outlined
            : Icons.person_rounded,
        setSelectedText: (_) {},
        nextWithInput: (text) {
          updateSettings("username", text.trim(),
              pagesNeedingRefresh: updatePageWhenSet ? [0] : [],
              updateGlobalState: false);
        },
        selectedText: appStateSettings["username"],
        placeholder: "nickname".tr(),
        autoFocus: true,
      ),
    ),
  );
}

class SettingsPageFramework extends StatefulWidget {
  const SettingsPageFramework({super.key});

  @override
  State<SettingsPageFramework> createState() => SettingsPageFrameworkState();
}

class SettingsPageFrameworkState extends State<SettingsPageFramework> {
  void refreshState() {
    print("refresh settings framework");
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      title: "settings".tr(),
      dragDownToDismiss: true,
      listWidgets: [SettingsPageContent()],
    );
  }
}

/// Shows the settings root under a search of all settings.
class SettingsPageContent extends StatelessWidget {
  const SettingsPageContent({super.key});

  @override
  Widget build(BuildContext context) =>
      SettingsSearch(child: SettingsRootCards());
}

/// Shows the settings sections as one card of rows, then the tools.
class SettingsRootCards extends StatelessWidget {
  const SettingsRootCards({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsCard(children: settingsSectionRows(context)),
        SettingsHeader(title: "tools-and-extras".tr()),
        SettingsCard(children: toolsAndExtrasRows(context)),
      ],
    );
  }
}

class AccentColorSetting extends StatelessWidget {
  const AccentColorSetting({super.key});

  @override
  Widget build(BuildContext context) {
    Color? selectedColor = HexColor(appStateSettings["accentColor"]);
    return SettingsContainer(
      onTap: () {
        openBottomSheet(
          context,
          useParentContextForTheme: false,
          PopupFramework(
            title: "select-color".tr(),
            child: Column(
              children: [
                getPlatform() == PlatformOS.isIOS
                    ? Padding(
                        padding: const EdgeInsetsDirectional.only(bottom: 8.0),
                        child: SettingsContainerSwitch(
                          title: "colorful-interface".tr(),
                          onSwitched: (value) {
                            updateSettings("materialYou", value,
                                updateGlobalState: true);
                          },
                          initialValue: appStateSettings["materialYou"],
                          icon: appStateSettings["outlinedIcons"]
                              ? Icons.brush_outlined
                              : Icons.brush_rounded,
                          enableBorderRadius: true,
                        ),
                      )
                    : SizedBox.shrink(),
                SelectColor(
                  selectableColorsList: selectableAccentColors(context),
                  includeThemeColor: false,
                  selectedColor: selectedColor,
                  setSelectedColor: (color) {
                    selectedColor = color;
                    updateSettings("accentColor", toHexString(color),
                        updateGlobalState: true);
                    updateSettings("accentSystemColor", false,
                        updateGlobalState: true);
                    updateWidgetColorsAndText(context);
                  },
                  useSystemColorPrompt: true,
                ),
              ],
            ),
          ),
        );
      },
      title: "accent-color".tr(),
      description: "accent-color-description".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.color_lens_outlined
          : Icons.color_lens_rounded,
    );
  }
}

/// The Material You switch. iOS offers it inside the accent colour sheet.
class MaterialYouSetting extends StatelessWidget {
  const MaterialYouSetting({super.key});

  static bool isShown() => getPlatform() != PlatformOS.isIOS;

  @override
  Widget build(BuildContext context) {
    if (!isShown()) return SizedBox.shrink();
    return SettingsContainerSwitch(
      title: "material-you".tr(),
      description: "material-you-description".tr(),
      onSwitched: (value) {
        updateSettings("materialYou", value, updateGlobalState: true);
      },
      initialValue: appStateSettings["materialYou"],
      icon: appStateSettings["outlinedIcons"]
          ? Icons.brush_outlined
          : Icons.brush_rounded,
    );
  }
}

class LanguageSetting extends StatelessWidget {
  const LanguageSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "language".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.language_outlined
          : Icons.language_rounded,
      afterWidget: Tappable(
        color: Theme.of(context).colorScheme.secondaryContainer,
        borderRadius: 10,
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 16, vertical: 10),
          child: TextFont(
            text: languageDisplayFilter(appStateSettings["locale"].toString()),
            fontSize: 14,
          ),
        ),
      ),
      onTap: () {
        openLanguagePicker(context);
      },
    );
  }
}

class ThemeSettingsDropdown extends StatefulWidget {
  const ThemeSettingsDropdown({super.key});

  @override
  State<ThemeSettingsDropdown> createState() => _ThemeSettingsDropdownState();
}

class _ThemeSettingsDropdownState extends State<ThemeSettingsDropdown> {
  @override
  Widget build(BuildContext context) {
    return SettingsContainerDropdown(
      key: ValueKey(appStateSettings["materialYou"].toString()),
      title: "theme-mode".tr(),
      icon: Theme.of(context).brightness == Brightness.light
          ? appStateSettings["outlinedIcons"]
              ? Icons.lightbulb_outlined
              : Icons.lightbulb_rounded
          : appStateSettings["outlinedIcons"]
              ? Icons.dark_mode_outlined
              : Icons.dark_mode_rounded,
      initial: appStateSettings["theme"].toString() == "black" &&
              appStateSettings["materialYou"] == false
          ? "dark"
          : appStateSettings["theme"].toString(),
      items: [
        "system",
        "light",
        "dark",
        if (appStateSettings["materialYou"] == true) "black"
      ],
      faintValues: [
        if (appStateSettings["materialYou"] == true &&
            appStateSettings["theme"].toString() == "system")
          appStateSettings["forceFullDarkBackground"] == true ? "dark" : "black"
      ],
      onChanged: (value) async {
        if (value == "black") {
          await updateSettings("forceFullDarkBackground", true,
              updateGlobalState: false);
        } else if (value == "dark") {
          await updateSettings("forceFullDarkBackground", false,
              updateGlobalState: false);
        }
        setState(() {});
        await updateSettings("theme", value, updateGlobalState: true);
        setStartScreenTheme();
        updateWidgetColorsAndText(context);
      },
      getLabel: (item) {
        return item.tr();
      },
    );
  }
}

class WidgetSettings extends StatelessWidget {
  const WidgetSettings({super.key});

  static bool isShown() =>
      getPlatform(ignoreEmulation: true) == PlatformOS.isAndroid;

  @override
  Widget build(BuildContext context) {
    if (!isShown()) return SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        WidgetThemeSetting(),
        BudgetWidgetSetting(),
        NetTotalWidgetSetting(),
        IncomeExpenseWidgetSetting(),
      ],
    );
  }
}

class CustomTrackShape extends RoundedRectSliderTrackShape {
  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final trackHeight = sliderTheme.trackHeight;
    final trackLeft = offset.dx;
    final trackTop =
        offset.dy + (parentBox.size.height - (trackHeight ?? 0)) / 2;
    final trackWidth = parentBox.size.width;
    return Rect.fromLTWH(trackLeft, trackTop, trackWidth, (trackHeight ?? 0));
  }
}

/// Shows the Biometric Lock mode and opens a sheet to change it. Changing the
/// mode on or off asks for the device's authentication first.
class BiometricLockSetting extends StatefulWidget {
  const BiometricLockSetting({super.key});

  static bool isShown() =>
      authAvailable ||
      biometricLockMode(appStateSettings) != BiometricLockMode.disabled;

  @override
  State<BiometricLockSetting> createState() => _BiometricLockSettingState();
}

class _BiometricLockSettingState extends State<BiometricLockSetting> {
  Future<void> showAuthError() async {
    await openPopup(
      context,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.warning_outlined
          : Icons.warning_rounded,
      title: getPlatform() == PlatformOS.isIOS
          ? "biometrics-disabled".tr()
          : "biometrics-error".tr(),
      description: getPlatform() == PlatformOS.isIOS
          ? "biometrics-disabled-description".tr()
          : "biometrics-error-description".tr(),
      onCancelLabel: getPlatform() == PlatformOS.isIOS ? "ok".tr() : null,
      onCancel: () {
        popRoute(context);
      },
      onSubmitLabel:
          getPlatform() == PlatformOS.isIOS ? "open-settings".tr() : "ok".tr(),
      onSubmit: () {
        setBiometricLockMode(BiometricLockMode.disabled);
        setState(() {});
        popRoute(context);
        // On iOS the notification app settings page also has the permission
        // for biometrics.
        if (getPlatform() == PlatformOS.isIOS) {
          AppSettings.openAppSettings(type: AppSettingsType.notification);
        }
      },
    );
  }

  Future<void> select(BiometricLockMode mode) async {
    BiometricLockMode current = biometricLockMode(appStateSettings);
    popRoute(context);
    if (mode == current) return;
    bool turnsOnOrOff = (mode == BiometricLockMode.disabled) !=
        (current == BiometricLockMode.disabled);
    if (turnsOnOrOff) {
      AuthResult authResult = await checkBiometrics(checkAlways: true);
      if (authResult == AuthResult.error) {
        await showAuthError();
        return;
      }
      if (authResult != AuthResult.authenticated) return;
    }
    await setBiometricLockMode(mode);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    BiometricLockMode mode = biometricLockMode(appStateSettings);
    if (isWebApp) {
      return AndroidAppOnlySetting(
        title: "biometric-lock".tr(),
        icon: appStateSettings["outlinedIcons"] ? Icons.lock_open_outlined : Icons.lock_open_rounded,
      );
    }
    if (!BiometricLockSetting.isShown()) return SizedBox.shrink();
    return SettingsContainer(
      title: "biometric-lock".tr(),
      icon: mode == BiometricLockMode.disabled
          ? appStateSettings["outlinedIcons"]
              ? Icons.lock_open_outlined
              : Icons.lock_open_rounded
          : appStateSettings["outlinedIcons"]
              ? Icons.lock_outlined
              : Icons.lock_rounded,
      afterWidget: SettingsValueChip(text: biometricLockModeLabel(mode)),
      onTap: () {
        openBottomSheet(
          context,
          PopupFramework(
            title: "biometric-lock".tr(),
            child: RadioItems<BiometricLockMode>(
              items: BiometricLockMode.values,
              initial: mode,
              displayFilter: biometricLockModeLabel,
              getDescription: (BiometricLockMode item) =>
                  lockAfterLeaving(item) == null
                      ? ""
                      : "lock-after-description".tr(),
              onChanged: select,
            ),
          ),
        );
      },
    );
  }
}

String biometricLockModeLabel(BiometricLockMode mode) {
  switch (mode) {
    case BiometricLockMode.disabled:
      return "lock-off".tr();
    case BiometricLockMode.appOpened:
      return "lock-on-open".tr();
    case BiometricLockMode.afterOneMinute:
      return "lock-after-one-minute".tr();
    case BiometricLockMode.afterFiveMinutes:
      return "lock-after-five-minutes".tr();
  }
}

/// The haptic feedback switches, one per kind of interaction. The keys are
/// Cashew's.
const List<String> hapticFeedbackKeys = [
  "numberPadHapticFeedback",
  "savingHapticFeedback",
  "tabNavigationHapticFeedback",
  "closeNavigationHapticFeedback",
];

/// Opens a sheet with a switch per kind of haptic feedback.
class HapticFeedbackSetting extends StatelessWidget {
  const HapticFeedbackSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "haptic-feedback".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.vibration_outlined
          : Icons.vibration_rounded,
      onTap: () {
        openBottomSheet(
          context,
          PopupFramework(
            title: "haptic-feedback".tr(),
            hasPadding: false,
            child: HapticFeedbackSettings(),
          ),
        );
      },
    );
  }
}

class HapticFeedbackSettings extends StatelessWidget {
  const HapticFeedbackSettings({super.key});

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    Map<String, (String, IconData)> rows = {
      "numberPadHapticFeedback": (
        "haptics-number-pad",
        outlined ? Icons.dialpad_outlined : Icons.dialpad_rounded,
      ),
      "savingHapticFeedback": (
        "haptics-saving",
        outlined ? Icons.add_box_outlined : Icons.add_box_rounded,
      ),
      "tabNavigationHapticFeedback": (
        "haptics-changing-tabs",
        outlined ? Icons.view_week_outlined : Icons.view_week_rounded,
      ),
      "closeNavigationHapticFeedback": (
        "haptics-closing-pages",
        outlined ? Icons.chevron_left_outlined : Icons.chevron_left_rounded,
      ),
    };
    return Column(
      children: [
        for (String key in hapticFeedbackKeys)
          SettingsContainerSwitch(
            title: rows[key]!.$1.tr(),
            icon: rows[key]!.$2,
            initialValue: appStateSettings[key] == true,
            onSwitched: (value) async {
              if (value == true) HapticFeedback.heavyImpact();
              await updateSettings(key, value, updateGlobalState: false);
            },
          ),
      ],
    );
  }
}

class HeaderHeightSetting extends StatelessWidget {
  const HeaderHeightSetting({super.key});

  // Indicates if it is enabled by default per device height
  static bool isShown(BuildContext context) =>
      MediaQuery.sizeOf(context).height > MIN_HEIGHT_FOR_HEADER &&
      getPlatform() != PlatformOS.isIOS;

  @override
  Widget build(BuildContext context) {
    return AnimatedExpanded(
      expand: isShown(context),
      child: SettingsContainerDropdown(
        title: "header-height".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.subtitles_outlined
            : Icons.subtitles_rounded,
        initial: appStateSettings["forceSmallHeader"].toString(),
        items: ["true", "false"],
        onChanged: (value) async {
          bool boolValue = false;
          if (value == "true") {
            boolValue = true;
          } else if (value == "false") {
            boolValue = false;
          }
          await updateSettings(
            "forceSmallHeader",
            boolValue,
            updateGlobalState: false,
            setStateAllPageFrameworks: true,
            pagesNeedingRefresh: [0],
          );
        },
        getLabel: (item) {
          if (item == "true") return "short".tr();
          if (item == "false") return "tall".tr();
        },
      ),
    );
  }
}

// Changing this setting needs to update the UI, that's not something that happens when setting global state
class OutlinedIconsSetting extends StatelessWidget {
  const OutlinedIconsSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerDropdown(
      items: ["rounded", "outlined"],
      onChanged: (value) async {
        if (value == "rounded") {
          await updateSettings("outlinedIcons", false,
              updateGlobalState: false);
        } else {
          await updateSettings(
            "outlinedIcons",
            true,
            updateGlobalState: false,
          );
        }
        navBarIconsData = getNavBarIconsData();
        RestartApp.restartApp(context);
      },
      getLabel: (value) {
        return value.tr();
      },
      initial:
          appStateSettings["outlinedIcons"] == true ? "outlined" : "rounded",
      title: "icon-style".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.star_outline
          : Icons.star_rounded,
    );
  }
}

class CountingNumberAnimationSetting extends StatelessWidget {
  const CountingNumberAnimationSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerDropdown(
      title: "number-animation".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.pin_outlined
          : Icons.pin_rounded,
      initial: appStateSettings["numberCountUpAnimation"] == true
          ? "count-up"
          : "disabled",
      items: ["count-up", "disabled"],
      onChanged: (value) async {
        await updateSettings(
          "numberCountUpAnimation",
          value == "count-up" ? true : false,
          updateGlobalState: false,
        );
      },
      getLabel: (item) {
        return item.tr();
      },
    );
  }
}

class AppAnimationSetting extends StatelessWidget {
  const AppAnimationSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerDropdown(
      title: "app-animations".tr(),
      description: "app-animations-description".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.animation_outlined
          : Icons.animation_rounded,
      initial: appStateSettings["appAnimations"] == AppAnimations.all.index
          ? "all"
          : appStateSettings["appAnimations"] == AppAnimations.minimal.index
              ? "minimal"
              : appStateSettings["appAnimations"] ==
                      AppAnimations.disabled.index
                  ? "disabled"
                  : "all",
      items: ["all", "minimal"], // "disabled" is not yet supported
      onChanged: (value) async {
        await updateSettings(
          "appAnimations",
          value == "all"
              ? AppAnimations.all.index
              : value == "minimal"
                  ? AppAnimations.minimal.index
                  : value == "disabled"
                      ? AppAnimations.disabled.index
                      : "all",
          updateGlobalState: false,
          setStateAllPageFrameworks: true,
        );
        appStateKey.currentState?.refreshAppState();
      },
      getLabel: (item) {
        return item.tr();
      },
    );
  }
}

class IncreaseTextContrastSetting extends StatelessWidget {
  const IncreaseTextContrastSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerSwitch(
      title: "increase-text-contrast".tr(),
      description: "increase-text-contrast-description".tr(),
      onSwitched: (value) async {
        await updateSettings("increaseTextContrast", value,
            updateGlobalState: true);
      },
      initialValue: appStateSettings["increaseTextContrast"],
      icon: appStateSettings["outlinedIcons"]
          ? Icons.exposure_outlined
          : Icons.exposure_rounded,
      descriptionColor: getColor(context, "textLight"),
    );
  }
}

class FontPickerSetting extends StatelessWidget {
  const FontPickerSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "font".tr().capitalizeFirst,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.font_download_outlined
          : Icons.font_download_rounded,
      afterWidget: Tappable(
        color: Theme.of(context).colorScheme.secondaryContainer,
        borderRadius: 10,
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 16, vertical: 10),
          child: Builder(builder: (context) {
            String displayFontName =
                fontNameDisplayFilter(appStateSettings["font"].toString());
            return TextFont(
              text: displayFontName,
              fontSize: 14,
            );
          }),
        ),
      ),
      onTap: () {
        openFontPicker(context);
      },
    );
  }
}

void openFontPicker(BuildContext context) {
  openBottomSheet(
    context,
    PopupFramework(
      title: "font".tr(),
      child: RadioItems(
        itemsAreFonts: true,
        items: [
          // The default font's setting value, then the pubspec font families
          defaultFontSetting,
          "DMSans",
          "Figtree",
          "Metropolis",
          "Mulish",
          // SF Pro removed - users on iOS can just select Platform font
          // Inter is the font family fallback
          "RobotoCondensed",
          "Inconsolata",
          "(Platform)",
        ],
        initial: appStateSettings["font"].toString(),
        displayFilter: fontNameDisplayFilter,
        getEndInfo: (font) => font == defaultFontSetting
            ? "default".tr().capitalizeFirst
            : "",
        onChanged: (value) async {
          updateSettings("font", value, updateGlobalState: true);
          await Future.delayed(Duration(milliseconds: 50));
          popRoute(context);
        },
      ),
    ),
  );
}

String fontNameDisplayFilter(String value) {
  if (value == defaultFontSetting) {
    return "Nunito Sans";
  } else if (value == "(Platform)") {
    return "platform".tr().capitalizeFirst;
  } else if (value == "DMSans") {
    return "DM Sans";
  } else if (value == "RobotoCondensed") {
    return "Roboto Condensed";
  } else if (value == "Inconsolata") {
    return "Inconsolata Monospace";
  }
  return value.toString();
}

class NumberFormattingSetting extends StatelessWidget {
  const NumberFormattingSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "number-format".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.one_x_mobiledata_outlined
          : Icons.one_x_mobiledata_rounded,
      afterWidget: IgnorePointer(
        child: Tappable(
          color: Theme.of(context).colorScheme.secondaryContainer,
          borderRadius: 10,
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 16, vertical: 10),
            child: TextFont(
              text: convertToMoney(
                Provider.of<AllWallets>(context, listen: true).unhidden,
                1234.56,
              ),
              fontSize: 14,
            ),
          ),
        ),
      ),
      onTap: () async {
        String originalSetting =
            appStateSettings["customNumberFormat"].toString() +
                appStateSettings["numberFormatDelimiter"].toString() +
                appStateSettings["numberFormatDecimal"].toString() +
                appStateSettings["numberFormatCurrencyFirst"].toString() +
                appStateSettings["numberFormatCurrencyCode"].toString();
        await openBottomSheet(
          context,
          fullSnap: true,
          SetNumberFormatPopup(),
        );
        String newSetting = appStateSettings["customNumberFormat"].toString() +
            appStateSettings["numberFormatDelimiter"].toString() +
            appStateSettings["numberFormatDecimal"].toString() +
            appStateSettings["numberFormatCurrencyFirst"].toString() +
            appStateSettings["numberFormatCurrencyCode"].toString();
        await updateSettings(
          "customNumberFormat",
          appStateSettings["customNumberFormat"],
          updateGlobalState: true,
          forceGlobalStateUpdate: originalSetting != newSetting,
        );
      },
    );
  }
}

class Time24HourFormatSetting extends StatelessWidget {
  const Time24HourFormatSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerDropdown(
      title: "clock-format".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.history_toggle_off_outlined
          : Icons.history_toggle_off_rounded,
      initial: appStateSettings["use24HourFormat"].toString(),
      items: ["system", "12-hour", "24-hour"],
      onChanged: (value) async {
        await updateSettings("use24HourFormat", value, updateGlobalState: true);
      },
      getLabel: (item) {
        return item.tr();
      },
    );
  }
}

class SetNumberFormatPopup extends StatefulWidget {
  const SetNumberFormatPopup({super.key});

  @override
  State<SetNumberFormatPopup> createState() => _SetNumberFormatPopupState();
}

class _SetNumberFormatPopupState extends State<SetNumberFormatPopup> {
  bool customNumberFormat = appStateSettings["customNumberFormat"] == true;

  @override
  Widget build(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    return PopupFramework(
      title: "number-format".tr(),
      hasPadding: false,
      child: Column(
        children: [
          SettingsContainerSwitch(
            title: "short-number-format".tr(),
            onSwitched: (value) {
              updateSettings(
                "shortNumberFormat",
                value ? "compact" : null,
                updateGlobalState: true,
              );
            },
            initialValue: appStateSettings["shortNumberFormat"] == "compact",
            icon: appStateSettings["outlinedIcons"]
                ? Icons.one_k_outlined
                : Icons.one_k_rounded,
          ),
          SettingsContainerDropdown(
            title: "currency-label".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.local_atm_outlined
                : Icons.local_atm_rounded,
            belowTitleAtLargeText: true,
            initial: showsCurrencyCodes() ? "currency-code" : "symbol",
            items: ["symbol", "currency-code"],
            getLabel: (item) => item.tr(),
            onChanged: (value) {
              updateSettings(
                "numberFormatCurrencyCode",
                value == "currency-code",
                updateGlobalState: false,
              );
              setState(() {});
            },
          ),
          PopupPadding(
            child: Column(
              children: [
                HorizontalBreak(),
                SizedBox(height: 10),
                AnimatedOpacity(
                  duration: Duration(milliseconds: 500),
                  opacity: customNumberFormat == false ? 1 : 0.5,
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButtonStacked(
                          filled: customNumberFormat == false,
                          alignStart: true,
                          alignBeside: true,
                          padding: EdgeInsetsDirectional.symmetric(
                              horizontal: 20, vertical: 20),
                          text: "default".tr(),
                          afterWidget: Padding(
                            padding:
                                const EdgeInsetsDirectional.symmetric(vertical: 8),
                            child: Center(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: TextFont(
                                  textAlign: TextAlign.center,
                                  fontSize: 28,
                                  fontWeight: FontWeight.bold,
                                  text: convertToMoney(
                                    allWallets.unhidden,
                                    -1234.56,
                                    forceNonCustomNumberFormat: true,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          iconData: appStateSettings["outlinedIcons"]
                              ? Icons.check_circle_outlined
                              : Icons.check_circle_rounded,
                          onTap: () {
                            updateSettings("customNumberFormat", false,
                                updateGlobalState: false);
                            setState(() {
                              customNumberFormat = false;
                            });
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: 13),
                AnimatedOpacity(
                  duration: Duration(milliseconds: 500),
                  opacity: customNumberFormat == true ? 1 : 0.5,
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButtonStacked(
                          filled: customNumberFormat == true,
                          alignStart: true,
                          alignBeside: true,
                          padding: EdgeInsetsDirectional.symmetric(
                              horizontal: 20, vertical: 20),
                          text: "custom".tr(),
                          afterWidget: CustomNumberFormatPopup(onChangeAnyOption: () {
                            updateSettings("customNumberFormat", true,
                                updateGlobalState: false);
                            setState(() {
                              customNumberFormat = true;
                            });
                          }),
                          iconData: appStateSettings["outlinedIcons"]
                              ? Icons.tune_outlined
                              : Icons.tune_rounded,
                          onTap: () {
                            updateSettings("customNumberFormat", true,
                                updateGlobalState: false);
                            setState(() {
                              customNumberFormat = true;
                            });
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: 5),
                Tappable(
                  borderRadius: 10,
                  color: Colors.transparent,
                  onTap: () {
                    popRoute(context);
                    pushRoute(context, EditWalletsPage());
                  },
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(
                        start: 8, end: 8, top: 5, bottom: 5),
                    child: TextFont(
                      text: "decimal-precision-edit-account-info".tr(),
                      fontSize: 14,
                      maxLines: 10,
                      textColor: getColor(context, "textLight"),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class CustomNumberFormatPopup extends StatefulWidget {
  const CustomNumberFormatPopup({super.key, this.onChangeAnyOption});
  final VoidCallback? onChangeAnyOption;

  @override
  State<CustomNumberFormatPopup> createState() =>
      _CustomNumberFormatPopupState();
}

class _CustomNumberFormatPopupState extends State<CustomNumberFormatPopup> {
  String customDelimiter = appStateSettings["numberFormatDelimiter"];
  String customDecimal = appStateSettings["numberFormatDecimal"];
  bool numberFormatCurrencyFirst =
      appStateSettings["numberFormatCurrencyFirst"];
  @override
  Widget build(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    String formattedNumber = convertToMoney(
      allWallets.unhidden,
      -1234.56,
      forceCustomNumberFormat: true,
      customSymbol:
          showsCurrencyCodes() == false && getCurrencyString(allWallets) == ""
              ? "⬚"
              : null,
    );
    return Column(
      children: [
        SizedBox(height: 20),
        AnimatedSizeSwitcher(
          child: FittedBox(
            key: ValueKey(formattedNumber),
            fit: BoxFit.scaleDown,
            child: TextFont(
              textAlign: TextAlign.center,
              fontSize: 28,
              fontWeight: FontWeight.bold,
              text: formattedNumber,
            ),
          ),
        ),
        SizedBox(height: 30),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: SettingsContainer(
                isOutlined: true,
                isOutlinedColumn: true,
                title: "delimiter".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Symbols.decimal_decrease_sharp
                    : Symbols.decimal_decrease_rounded,
                onTap: () {
                  if (widget.onChangeAnyOption != null)
                    widget.onChangeAnyOption!();
                  openBottomSheet(
                    context,
                    popupWithKeyboard: true,
                    PopupFramework(
                      title: "set-delimiter".tr(),
                      child: SelectText(
                        maxLength: 5,
                        buttonLabel: "set-delimiter".tr(),
                        popContext: false,
                        setSelectedText: (_) {},
                        placeholder: "delimiter-symbol".tr(),
                        icon: appStateSettings["outlinedIcons"]
                            ? Symbols.decimal_decrease_sharp
                            : Symbols.decimal_decrease_rounded,
                        selectedText: customDelimiter,
                        nextWithInput: (text) async {
                          setState(() {
                            customDelimiter = text;
                          });
                          updateSettings("numberFormatDelimiter", text,
                              updateGlobalState: false);
                          popRoute(context);
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
            SizedBox(width: 8),
            Expanded(
              child: SettingsContainer(
                isOutlined: true,
                isOutlinedColumn: true,
                title: "symbol".tr() +
                    "\n" +
                    (numberFormatCurrencyFirst
                        ? "before".tr().capitalizeFirst
                        : "after".tr().capitalizeFirst),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.monetization_on_outlined
                    : Icons.monetization_on_rounded,
                onTap: () {
                  if (widget.onChangeAnyOption != null)
                    widget.onChangeAnyOption!();
                  setState(() {
                    numberFormatCurrencyFirst = !numberFormatCurrencyFirst;
                  });
                  updateSettings(
                      "numberFormatCurrencyFirst", numberFormatCurrencyFirst,
                      updateGlobalState: false);
                },
              ),
            ),
            SizedBox(width: 8),
            Expanded(
              child: SettingsContainer(
                isOutlined: true,
                isOutlinedColumn: true,
                title: "decimal".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Symbols.decimal_increase_sharp
                    : Symbols.decimal_increase_rounded,
                onTap: () {
                  if (widget.onChangeAnyOption != null)
                    widget.onChangeAnyOption!();
                  openBottomSheet(
                    context,
                    popupWithKeyboard: true,
                    PopupFramework(
                      title: "set-decimal".tr(),
                      child: SelectText(
                        maxLength: 5,
                        buttonLabel: "set-decimal".tr(),
                        popContext: false,
                        setSelectedText: (_) {},
                        placeholder: "decimal-symbol".tr(),
                        icon: appStateSettings["outlinedIcons"]
                            ? Symbols.decimal_increase_sharp
                            : Symbols.decimal_increase_rounded,
                        selectedText: customDecimal,
                        nextWithInput: (text) async {
                          setState(() {
                            customDecimal = text;
                          });
                          updateSettings("numberFormatDecimal", text,
                              updateGlobalState: false);
                          popRoute(context);
                        },
                      ),
                    ),
                  );
                },
              ),
            )
          ],
        ),
      ],
    );
  }
}

class NumberPadFormatSetting extends StatelessWidget {
  const NumberPadFormatSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "number-pad-format".tr(),
      onTap: () {
        openBottomSheet(
          context,
          NumberPadFormatSettingPopup(),
        );
      },
      icon: appStateSettings["outlinedIcons"]
          ? Icons.dialpad_sharp
          : Icons.dialpad_rounded,
    );
  }
}

class NumberPadFormatSettingPopup extends StatefulWidget {
  const NumberPadFormatSettingPopup({super.key});

  @override
  State<NumberPadFormatSettingPopup> createState() =>
      _NumberPadFormatSettingPopupState();
}

class _NumberPadFormatSettingPopupState
    extends State<NumberPadFormatSettingPopup> {
  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "number-pad-format".tr(),
      hasPadding: false,
      child: Column(
        children: [
          NumberPadHapticFeedbackSetting(),
          AutomaticDecimalSetting(),
          ExtraZerosButtonSetting(
            onChange: () {
              setState(() {});
            },
          ),
          PopupPadding(child: HorizontalBreak()),
          SizedBox(height: 10),
          PopupPadding(child: NumberPadFormatPicker()),
        ],
      ),
    );
  }
}

class NumberPadFormatPicker extends StatefulWidget {
  const NumberPadFormatPicker({super.key});

  @override
  State<NumberPadFormatPicker> createState() => _NumberPadFormatPickerState();
}

class _NumberPadFormatPickerState extends State<NumberPadFormatPicker> {
  NumberPadFormat selectedNumberPadFormat = getNumberPadFormat();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: AnimatedOpacity(
                duration: Duration(milliseconds: 500),
                opacity: selectedNumberPadFormat == NumberPadFormat.format123
                    ? 1
                    : 0.5,
                child: OutlinedButtonStacked(
                  filled: selectedNumberPadFormat == NumberPadFormat.format123,
                  alignStart: true,
                  alignBeside: true,
                  text: null,
                  afterWidget: IgnorePointer(
                    child: NumberPadAmount(
                      extraWidgetAboveNumbers: null,
                      addToAmount: (_) {},
                      enableDecimal: true,
                      removeToAmount: () {},
                      removeAll: () {},
                      canChange: () => true,
                      enableCalculator: true,
                      padding: EdgeInsetsDirectional.zero,
                      setState: () {},
                      format: NumberPadFormat.format123,
                    ),
                  ),
                  padding: EdgeInsetsDirectional.only(
                      start: 20, end: 15, top: 10, bottom: 15),
                  iconData: null,
                  onTap: () {
                    setState(() {
                      selectedNumberPadFormat = NumberPadFormat.format123;
                    });
                    updateSettings(
                        "numberPadFormat", NumberPadFormat.format123.index,
                        updateGlobalState: false);
                  },
                ),
              ),
            ),
          ],
        ),
        SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: AnimatedOpacity(
                duration: Duration(milliseconds: 500),
                opacity: selectedNumberPadFormat == NumberPadFormat.format789
                    ? 1
                    : 0.5,
                child: OutlinedButtonStacked(
                  filled: selectedNumberPadFormat == NumberPadFormat.format789,
                  alignStart: true,
                  alignBeside: true,
                  text: null,
                  afterWidget: IgnorePointer(
                    child: NumberPadAmount(
                      extraWidgetAboveNumbers: null,
                      addToAmount: (_) {},
                      enableDecimal: true,
                      removeToAmount: () {},
                      removeAll: () {},
                      canChange: () => true,
                      enableCalculator: true,
                      padding: EdgeInsetsDirectional.zero,
                      setState: () {},
                      format: NumberPadFormat.format789,
                    ),
                  ),
                  padding: EdgeInsetsDirectional.only(
                      start: 20, end: 15, top: 10, bottom: 15),
                  iconData: null,
                  onTap: () {
                    setState(() {
                      selectedNumberPadFormat = NumberPadFormat.format789;
                    });
                    updateSettings(
                        "numberPadFormat", NumberPadFormat.format789.index,
                        updateGlobalState: false);
                  },
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class ExtraZerosButtonSetting extends StatelessWidget {
  const ExtraZerosButtonSetting({this.onChange, super.key});
  final VoidCallback? onChange;
  @override
  Widget build(BuildContext context) {
    return SettingsContainerDropdown(
      title: "extra-zeros-button".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Symbols.counter_0_sharp
          : Symbols.counter_0_rounded,
      initial: appStateSettings["extraZerosButton"].toString(),
      items: ["", "00", "000"],
      onChanged: (value) async {
        await updateSettings(
          "extraZerosButton",
          value == "" ? null : value,
          updateGlobalState: false,
        );
        if (onChange != null) onChange!();
      },
      getLabel: (item) {
        if (item == "") return "none".tr().capitalizeFirst;
        return item;
      },
    );
  }
}

class NumberPadHapticFeedbackSetting extends StatelessWidget {
  const NumberPadHapticFeedbackSetting({super.key});
  @override
  Widget build(BuildContext context) {
    return SettingsContainerSwitch(
      title: "haptic-feedback".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.vibration_outlined
          : Symbols.vibration_rounded,
      initialValue: appStateSettings["numberPadHapticFeedback"] == true,
      onSwitched: (value) async {
        if (value == true) HapticFeedback.heavyImpact();
        await updateSettings(
          "numberPadHapticFeedback",
          value,
          updateGlobalState: false,
        );
      },
    );
  }
}

class PercentagePrecisionSetting extends StatelessWidget {
  const PercentagePrecisionSetting({super.key});
  @override
  Widget build(BuildContext context) {
    return SettingsContainerDropdown(
      title: "percentage-precision".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.percent_outlined
          : Icons.percent_rounded,
      initial: appStateSettings["percentagePrecision"] == 2
          ? "2-decimals"
          : appStateSettings["percentagePrecision"] == 1
              ? "1-decimal"
              : "0-decimals",
      items: ["0-decimals", "1-decimal", "2-decimals"],
      onChanged: (value) async {
        updateSettings(
          "percentagePrecision",
          value == "2-decimals"
              ? 2
              : value == "1-decimal"
                  ? 1
                  : 0,
          updateGlobalState: true,
        );
      },
      getLabel: (item) {
        return item.tr();
      },
    );
  }
}

void savingHapticFeedback() {
  if (appStateSettings["savingHapticFeedback"] == true) {
    HapticFeedback.lightImpact();
  }
}

class FirstDayOfWeekSetting extends StatelessWidget {
  const FirstDayOfWeekSetting({required this.updateHomePage, super.key});
  final bool updateHomePage;
  @override
  Widget build(BuildContext context) {
    return SettingsContainerDropdown(
      title: "first-weekday".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.calendar_month_outlined
          : Icons.calendar_month_rounded,
      initial: appStateSettings["firstDayOfWeek"].toString(),
      items: ["-1", "0", "1"],
      onChanged: (value) async {
        int intValue = int.tryParse(value) ?? -1;
        await updateSettings(
          "firstDayOfWeek",
          intValue,
          updateGlobalState: false,
          pagesNeedingRefresh: updateHomePage ? [0] : [],
        );
      },
      getLabel: (item) {
        List<String> weekDayNames = getWeekdayNames();
        if (item == "-1") return "default".tr();
        if (item == "0") return weekDayNames[0];
        if (item == "1") return weekDayNames[1];
      },
    );
  }
}

List<String> getWeekdayNames() {
  List<String> localizedWeekdayNames = [];
  final String? locale = navigatorKey.currentContext?.locale.toString();

  // Use a fixed date that is not affected by daylight saving time.
  // December 31st, 2023, is a Sunday
  final DateTime baseDate = DateTime.utc(2023, 12, 31, 12, 0, 0);

  for (int i = 0; i < 7; i++) {
    final DateTime date = baseDate.add(Duration(days: i));
    final String weekdayName = DateFormat.EEEE(locale).format(date);
    localizedWeekdayNames.add(weekdayName);
  }

  return localizedWeekdayNames;
}
