import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/morePageEntries.dart';
import 'dart:convert';
import 'package:budget/database/tables.dart';
import 'package:budget/database/transferLinks.dart';
import 'package:budget/functions.dart';
import 'package:budget/main.dart';
import 'package:budget/pages/editHomePage.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:drift/isolate.dart';
import 'package:flutter/scheduler.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/addTransactionPrompts.dart';
import 'package:budget/struct/appRestart.dart' show finishDeletingAppData;
import 'package:budget/struct/cashewAttachments.dart';
import 'package:budget/struct/cashewSupport.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/homeLayoutDefaults.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/exchangeRateUpdates.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settingsTables.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/colors.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:budget/struct/languageMap.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/pages/activityPage.dart';
import 'package:budget/struct/storage/errorForLog.dart';

/// Returns the stored settings with the layouts that new defaults changed: the
/// home page sections and the More page entries. Each part leaves a layout
/// alone when it already has the new default.
Map<String, dynamic> withNewDefaultLayouts(
        Map<String, dynamic> stored, Map<String, dynamic> defaults) =>
    withMorePageActivityLogDefault(withMorePageExternalAccountsDefault(
        withExternalAccountsHomeDefault(
            withReviewQueueHomeDefault(stored, defaults), defaults),
        defaults));

Map<String, dynamic> appStateSettings = {};
bool isDatabaseCorrupted = false;
String databaseCorruptedError = "";
bool isDatabaseImportedOnThisSession = false;
// Cashcaval: whether this isolate runs a background job, which leaves the settings to the app.
bool settingsAreReadOnly = false;
PackageInfo? packageInfoGlobal;

Future<bool> initializeSettings() async {
  packageInfoGlobal = await PackageInfo.fromPlatform();

  await finishDeletingAppData();
  loadStorageConnection();
  Map<String, dynamic> userSettings = await getUserSettings();
  if (userSettings["databaseJustImported"] == true) {
    isDatabaseImportedOnThisSession = true;
    await sharedPreferences.setBool(askBeforeSyncPreference, true);
    try {
      print("Settings were loaded from backup, trying to restore");
      userSettings = settingsAfterRestore(userSettings,
          json.decode((await database.getSettings()).settingsJSON));
      userSettings = migrateLineGraphPreferences(userSettings);
      await sharedPreferences.setString(
          'userSettings', json.encode(userSettings));
      //we need to load any defaults to migrate if on an older version backup restores
      //Set to defaults if a new setting is added, but no entry saved
      Map<String, dynamic> userPreferencesDefault =
          await getDefaultPreferences();
      userSettings =
          withNewDefaultLayouts(userSettings, userPreferencesDefault);
      userPreferencesDefault.forEach((key, value) {
        userSettings = attemptToMigrateCyclePreferences(userSettings, key);
        if (userSettings[key] == null) {
          userSettings[key] = userPreferencesDefault[key];
        }
      });
      // Always reset the language/locale when restoring a backup
      userSettings["locale"] = "System";
      userSettings["databaseJustImported"] = false;
      print("Settings were restored");
      // A restored backup may hold composites that other code changed one item at a time, and links
      // of transfers and refunds that break the rules.
      try {
        await repairComposites(database);
      } catch (e) {
        print("Error repairing composite transactions " + e.toString());
      }
      try {
        await repairTransferLinks(database);
      } catch (e) {
        print("Error repairing the links of transfers " + e.toString());
      }
      try {
        await repairLinks(database);
      } catch (e) {
        print("Error repairing linked transactions " + e.toString());
      }
      try {
        await repairTransactionCurrencies(database);
      } catch (e) {
        print("Error repairing transactions in another currency " + e.toString());
      }
    } catch (e) {
      print("Error restoring imported settings " + e.toString());
      if (e is DriftRemoteException) {
        if (e.remoteCause
            .toString()
            .toLowerCase()
            .contains("file is not a database")) {
          isDatabaseCorrupted = true;
          databaseCorruptedError = e.toString();
        }
      } else if (e
          .toString()
          .toLowerCase()
          .contains("file is not a database")) {
        isDatabaseCorrupted = true;
        databaseCorruptedError = e.toString();
      }
    }
  }

  // Secrets that older versions kept in the settings move to the secret store.
  Map<String, dynamic> withoutSecrets =
      await moveSecretsOutOfSettings(userSettings, secretStore);
  if (withoutSecrets.length != userSettings.length) {
    userSettings = withoutSecrets;
    await sharedPreferences.setString('userSettings', json.encode(userSettings));
  }

  appStateSettings = userSettings;
  print(
      "App settings loaded: if logging is enabled, logs will now be captured");

  try {
    await loadTableBackedSettings(
        moveFromSettings: isDatabaseImportedOnThisSession ||
            sharedPreferences.getBool(settingsMovedToTablesPreference) != true);
  } catch (e) {
    print("Error loading the settings kept in tables: " + e.toString());
  }
  try {
    await seedCachedRates(database, appStateSettings["cachedCurrencyExchange"],
        retrieved: latestRatesRetrieved(appStateSettings));
    currentDatedRates = await loadDatedRates(database);
  } catch (e) {
    print("Error loading the exchange rates: " + e.toString());
  }
  // Payments from before this version can have only the rate of a statement. A merge and a restored backup convert
  // theirs on their own.
  try {
    if (sharedPreferences.getBool(statementRatesConvertedPreference) != true) {
      await convertStatementRates(database);
      await sharedPreferences.setBool(statementRatesConvertedPreference, true);
    }
  } catch (e) {
    print("Error converting the payments with a statement rate: " + e.toString());
  }
  try {
    currentBudgetHistories = await loadBudgetHistories(database);
  } catch (e) {
    print("Error loading the budget periods: " + e.toString());
  }

  // Do some actions based on loaded settings
  await resolveAccentColorSetting();

  await attemptToMigrateSetLongTermLoansAmountTo0();
  attemptToMigrateCustomNumberFormattingSettings();

  // Disable sync every change is not on web
  // It will still sync when user pulls down to refresh
  // if (!kIsWeb) {
  //   appStateSettings["syncEveryChange"] = false;
  // }
  // Instead we now check for web with the setting appStateSettings["syncEveryChange"]

  // Load iOS font when iOS
  // Disable iOS font for now... the default font looks better
  // if (getPlatform() == PlatformOS.isIOS) {
  //   // appStateSettings["font"] = "SFProText";
  //   appStateSettings["font"] = defaultFontSetting;
  // }

  if (appStateSettings["hasOnboarded"] == true) {
    appStateSettings["numLogins"] = appStateSettings["numLogins"] + 1;
  }

  appStateSettings["appOpenedHour"] = DateTime.now().hour;
  appStateSettings["appOpenedMinute"] = DateTime.now().minute;

  String? retrievedClientID = await sharedPreferences.getString("clientID");
  if (retrievedClientID == null) {
    String systemID = await getDeviceInfo();
    String newClientID = systemID
            .substring(0, (systemID.length > 17 ? 17 : systemID.length))
            .replaceAll("-", "_") +
        "-" +
        DateTime.now().millisecondsSinceEpoch.toString();
    await sharedPreferences.setString("clientID", newClientID);
    clientID = newClientID;
  } else {
    clientID = retrievedClientID;
  }

  timeDilation = double.parse(appStateSettings["animationSpeed"].toString());

  selectedWalletPkController.add(SelectedWalletPk(
      selectedWalletPk: appStateSettings["selectedWalletPk"] ?? "0"));

  Map<String, dynamic> defaultPreferences = await getDefaultPreferences();

  fixHomePageOrder(defaultPreferences, "homePageOrder");
  fixHomePageOrder(defaultPreferences, "homePageOrderFullScreen");
  appStateSettings["morePageOrder"] = fixMorePageOrder(
      appStateSettings["morePageOrder"] ?? [], defaultMorePageOrder);
  appStateSettings["addTransactionOrder"] = fixOrderList(
      appStateSettings["addTransactionOrder"] ?? [],
      defaultAddTransactionOrder);

  // save settings
  await sharedPreferences.setString(
      "userSettings", json.encode(appStateSettings));

  try {
    globalCollapsedFutureID.value = (jsonDecode(
                sharedPreferences.getString("globalCollapsedFutureID") ?? "{}")
            as Map<String, dynamic>)
        .map((key, value) {
      return MapEntry(key, value is bool ? value : false);
    });
  } catch (e) {
    print("There was an error restoring globalCollapsedFutureID preference: " +
        errorForLog(e));
  }

  try {
    loadRecentlyDeletedTransactions();
  } catch (e) {
    print("There was an error loading recently deleted transactions map: " +
        errorForLog(e));
  }

  return true;
}

// Set once the user has deleted all data. The stored settings then stay deleted until the restart.
bool settingsDeleted = false;

// setAppStateSettings
Future<bool> updateSettings(
  String setting,
  value, {
  required bool updateGlobalState,
  List<int> pagesNeedingRefresh = const [],
  bool forceGlobalStateUpdate = false,
  bool setStateAllPageFrameworks = false,
}) async {
  bool isChanged = appStateSettings[setting] != value;

  appStateSettings[setting] = value;
  if (!settingsDeleted) {
    await sharedPreferences.setString(
        'userSettings', json.encode(appStateSettings));
  }

  if (updateGlobalState == true) {
    // Only refresh global state if the value is different
    if (isChanged || forceGlobalStateUpdate) {
      print("Rebuilt Main Request from: " + setting.toString());
      appStateKey.currentState?.refreshAppState();
    }
  } else {
    if (setStateAllPageFrameworks) {
      refreshPageFrameworks();
      // Since the transactions list page does not use PageFramework!
      transactionsListPageStateKey.currentState?.refreshState();
    }
    //Refresh any pages listed
    for (int page in pagesNeedingRefresh) {
      print("Pages Rebuilt and Refreshed: " + pagesNeedingRefresh.toString());
      if (page == 0) {
        homePageStateKey.currentState?.refreshState();
      } else if (page == 1) {
        transactionsListPageStateKey.currentState?.refreshState();
      } else if (page == 2) {
        budgetsListPageStateKey.currentState?.refreshState();
      } else if (page == 3) {
        settingsPageStateKey.currentState?.refreshState();
        settingsPageFrameworkStateKey.currentState?.refreshState();
      }
    }
  }

  return true;
}

Map<String, dynamic> getSettingConstants(Map<String, dynamic> userSettings) {
  Map<String, dynamic> themeSetting = {
    "system": ThemeMode.system,
    "light": ThemeMode.light,
    "dark": ThemeMode.dark,
    "black": ThemeMode.dark,
  };

  Map<String, dynamic> userSettingsNew = {...userSettings};
  userSettingsNew["theme"] = themeSetting[userSettings["theme"]];
  userSettingsNew["accentColor"] =
      HexColor(userSettings["accentColor"]).withOpacity(1);
  return userSettingsNew;
}

Future<Map<String, dynamic>> getUserSettings() async {
  Map<String, dynamic> userPreferencesDefault = await getDefaultPreferences();

  String? userSettings = sharedPreferences.getString('userSettings');
  try {
    if (userSettings == null) {
      throw ("no settings on file");
    }
    print("Found user settings on file");

    Map<String, dynamic> userSettingsJSON = json.decode(userSettings);
    userSettingsJSON = migrateLineGraphPreferences(userSettingsJSON);
    userSettingsJSON =
        withNewDefaultLayouts(userSettingsJSON, userPreferencesDefault);

    //Set to defaults if a new setting is added, but no entry saved
    userPreferencesDefault.forEach((key, value) {
      userSettingsJSON =
          attemptToMigrateCyclePreferences(userSettingsJSON, key);
      if (userSettingsJSON[key] == null) {
        userSettingsJSON[key] = userPreferencesDefault[key];
      }
    });
    return userSettingsJSON;
  } catch (e) {
    print("There was an error, settings corrupted: " + errorForLog(e));
    await sharedPreferences.setString(
        'userSettings', json.encode(userPreferencesDefault));
    return userPreferencesDefault;
  }
}

// Returns the name of the language given a key, if key is System will return system translated label
String languageDisplayFilter(String languageKey) {
  if (languageNamesJSON[languageKey] != null) {
    return languageNamesJSON[languageKey].toString().capitalizeFirstofEach;
  }
  // if (supportedLanguagesSet.contains(item))
  //   return supportedLanguagesSet[item];
  if (languageKey == "System") return "system".tr();
  return languageKey;
}

void openLanguagePicker(BuildContext context) {
  print(appStateSettings["locale"]);
  openBottomSheet(
    context,
    PopupFramework(
      title: "language".tr(),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(bottom: 10),
            child: TranslationsHelp(),
          ),
          RadioItems(
            items: [
              "System",
              for (String localeKey in supportedLocales.keys) localeKey,
            ],
            initial: appStateSettings["locale"].toString(),
            displayFilter: languageDisplayFilter,
            onChanged: (value) async {
              // Need to update this value first because our RootBundleAssetLoaderCustomLocaleLoader
              // makes use of this value for some languages
              appStateSettings["locale"] = value;
              if (value == "System") {
                context.resetLocale();
              } else {
                if (supportedLocales[value] != null)
                  context.setLocale(supportedLocales[value]!);
              }
              updateSettings(
                "locale",
                value,
                pagesNeedingRefresh: [3],
                updateGlobalState: false,
              );
              await Future.delayed(Duration(milliseconds: 50));
              initializeLocalizedMonthNames();
              popRoute(context);
            },
          ),
        ],
      ),
    ),
  );
}

// Forgets the chosen language, for a restore. The screen keeps it until the restart, because a new
// language rebuilds the app and the database is closed by then.
Future<void> resetLanguageToSystem(BuildContext context) async {
  if (appStateSettings["locale"].toString() == "System") return;
  await context.deleteSaveLocale();
  await updateSettings(
    "locale",
    "System",
    pagesNeedingRefresh: [],
    updateGlobalState: false,
  );
}

// Settings keys that hold secrets. Cashew 6.x stores the Gemini API key in its settings, so the key
// reaches its backups and sync files. Cashcaval keeps secrets in the secret store (secureSecrets.dart),
// drops these keys from restored settings and never writes them to the database.
final List<String> secretSettingsKeys = secretSettingsKeyTargets.keys.toList();

Map<String, dynamic> withoutSecretSettings(Map<String, dynamic> settings) {
  return Map<String, dynamic>.from(settings)
    ..removeWhere((key, value) => secretSettingsKeys.contains(key));
}

// Settings a restored backup does not overwrite: whether this device has onboarded, its sign-in
// state, the Automation Apps switch, which lets other apps on this device add transactions, the Gemini
// consent and the AI features of this device, and when this device last asked to support Cashew.
const List<String> restoreKeepsDeviceKeys = [
  "hasOnboarded",
  "hasSignedIn",
  "currentUserEmail",
  "googleSignInNeeded",
  "googleSignInFailedLaunches",
  "googleDisplayName",
  "googlePhotoUrl",
  "allowAutomationBroadcasts",
  geminiConsentSetting,
  geminiSheetSkippedSetting,
  openRouterAllowTrainingSetting,
  aiFeaturesSetting,
  cashewSupportLastShownSetting,
  cashewAttachmentsOfferSetting,
];

// Settings that stay true once this device has set them. A restored backup or another device's sync file
// can turn them on but never off, so a user who supports Cashew is not asked again.
const List<String> keepTrueSettingsKeys = [
  cashewSupporterSetting,
  cashewThanksShownSetting,
];

// Sets the keepTrueSettingsKeys that are true in deviceSettings to true in restored.
void keepTrueSettings(
    Map<String, dynamic> restored, Map<String, dynamic> deviceSettings) {
  for (String key in keepTrueSettingsKeys) {
    if (deviceSettings[key] == true) restored[key] = true;
  }
}

// Keeps the Gemini models picked on this device. They go with this device's key, which stays too. A
// device where no model of a kind was picked takes the one in the restored settings.
void keepGeminiModel(
    Map<String, dynamic> restored, Map<String, dynamic> deviceSettings) {
  for (String key in [geminiModelSetting, geminiDecisionModelSetting]) {
    Object? model = deviceSettings[key];
    if (model is String && model.trim().isNotEmpty) restored[key] = model;
  }
}

// Returns the settings of a restored backup without its secrets. The backup may come from a device
// that was signed in, so this device keeps its own sign-in state and its own secrets.
Map<String, dynamic> settingsAfterRestore(
    Map<String, dynamic> deviceSettings, Map<String, dynamic> backupSettings) {
  Map<String, dynamic> restored = withoutSecretSettings(backupSettings);
  for (String key in [...restoreKeepsDeviceKeys, ...secretSettingsKeys]) {
    if (deviceSettings.containsKey(key)) {
      restored[key] = deviceSettings[key];
    } else {
      restored.remove(key);
    }
  }
  keepTrueSettings(restored, deviceSettings);
  keepGeminiModel(restored, deviceSettings);
  return restored;
}

// Settings that describe this device rather than the user's data. Settings restored from the shared
// sync database keep this device's values for these keys.
const List<String> deviceSettingsKeys = [
  "hasOnboarded",
  "hasSignedIn",
  "currentUserEmail",
  "backupSync",
  "syncEveryChange",
  "shouldSyncSettings",
  "lastSynced",
  "theme",
  "locale",
  "databaseJustImported",
  "numLogins",
  "appOpenedHour",
  "appOpenedMinute",
  "lastAutoLocalBackup",
  "lastManualLocalBackup",
  "allowAutomationBroadcasts",
  "lastBackup",
  "lastCloudBackupError",
  "cloudBackupNeedsSignIn",
  "googleSignInNeeded",
  "googleSignInFailedLaunches",
  "googleDisplayName",
  "googlePhotoUrl",
  geminiConsentSetting,
  geminiSheetSkippedSetting,
  openRouterAllowTrainingSetting,
  aiFeaturesSetting,
  cashewSupportLastShownSetting,
  cashewAttachmentsOfferSetting,
];

// Replaces the settings with the ones another device stored in its sync file, keeping this
// device's secrets and device settings.
Future<void> restoreSyncedSettings(String settingsJSON) async {
  Map<String, dynamic> restored = migrateLineGraphPreferences(
      withoutSecretSettings(json.decode(settingsJSON)));
  Map<String, dynamic> userPreferencesDefault = await getDefaultPreferences();
  restored = withNewDefaultLayouts(restored, userPreferencesDefault);
  userPreferencesDefault.forEach((key, value) {
    restored = attemptToMigrateCyclePreferences(restored, key);
    if (restored[key] == null) restored[key] = value;
  });
  for (String key in [...deviceSettingsKeys, ...secretSettingsKeys]) {
    if (appStateSettings.containsKey(key)) {
      restored[key] = appStateSettings[key];
    } else {
      restored.remove(key);
    }
  }
  keepTrueSettings(restored, appStateSettings);
  keepGeminiModel(restored, appStateSettings);
  appStateSettings = restored;
  // The other device's version can lack a home section, or have one that this version doesn't know.
  fixHomePageOrder(userPreferencesDefault, "homePageOrder");
  fixHomePageOrder(userPreferencesDefault, "homePageOrderFullScreen");
  await resolveAccentColorSetting();
  await sharedPreferences.setString(
      'userSettings', json.encode(appStateSettings));
  selectedWalletPkController.add(SelectedWalletPk(
      selectedWalletPk: appStateSettings["selectedWalletPk"] ?? "0"));
  appStateKey.currentState?.refreshAppState();
  print("Restored the settings of another device");
}

// The settings as the database stores them: without secrets, and without the keys whose values live
// in tables.
Map<String, dynamic> settingsForDatabase(Map<String, dynamic> settings) {
  return withoutSecretSettings(settings)
    ..removeWhere((key, value) => tableBackedSettingsKeys.contains(key));
}

// SharedPreferences flag, outside the settings: the data comes from a restored backup, and the user
// hasn't said yet whether to sync it (confirmSyncAfterRestore). Stays until the answer, also over
// several starts.
const String askBeforeSyncPreference = "askBeforeSyncAfterRestore";

// SharedPreferences flag, outside the settings: this device has moved the table-backed settings
// keys into their tables.
const String settingsMovedToTablesPreference = "settingsMovedToTables";

// Loads custom currencies, custom rates and pins from their tables into appStateSettings and
// refreshes the given pages. With moveFromSettings, first copies the values the settings still hold
// into the tables: on this version's first start, and after a restored backup.
Future<void> loadTableBackedSettings(
    {bool moveFromSettings = false, List<int> pagesNeedingRefresh = const []}) async {
  if (moveFromSettings) {
    await moveSettingsIntoTables(database, appStateSettings);
    await sharedPreferences.setBool(settingsMovedToTablesPreference, true);
  }
  appStateSettings.addAll(await readTableBackedSettings(database));
  await updateSettings(
    pinnedTransactionPksKey,
    appStateSettings[pinnedTransactionPksKey],
    updateGlobalState: false,
    pagesNeedingRefresh: pagesNeedingRefresh,
  );
}

// Backup user settings by creating an entry in the db
Future backupSettings() async {
  String userSettings = sharedPreferences.getString('userSettings') ?? "";
  if (userSettings == "") throw ("No settings stored");
  await database.createOrUpdateSettings(
    AppSetting(
      settingsPk: 0,
      settingsJSON: json.encode(settingsForDatabase(json.decode(userSettings))),
      dateUpdated: DateTime.now(),
    ),
  );
  print("Created settings entry in DB");
}

class TranslationsHelp extends StatelessWidget {
  const TranslationsHelp({
    super.key,
    this.showIcon = true,
    this.backgroundColor,
  });

  final bool showIcon;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      onTap: () {
        openUrl("https://github.com/axnsan12/Cashcaval/issues");
      },
      color: backgroundColor ??
          Theme.of(context).colorScheme.secondaryContainer.withOpacity(0.7),
      borderRadius: getPlatform() == PlatformOS.isIOS ? 10 : 15,
      child: Padding(
        padding:
            const EdgeInsetsDirectional.symmetric(horizontal: 15, vertical: 12),
        child: Row(
          children: [
            if (showIcon)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 12),
                child: Icon(
                  appStateSettings["outlinedIcons"]
                      ? Icons.connect_without_contact_outlined
                      : Icons.connect_without_contact_rounded,
                  color: Theme.of(context).colorScheme.secondary,
                  size: 31,
                ),
              ),
            Expanded(
              child: TextFont(
                text: "",
                textColor: getColor(context, "black"),
                textAlign:
                    showIcon == true ? TextAlign.start : TextAlign.center,
                richTextSpan: [
                  TextSpan(
                    text: "translations-help".tr() + " ",
                    style: TextStyle(
                      color: getColor(context, "black"),
                      fontFamily: textFontFamily(),
                      fontFamilyFallback: ['Inter'],
                    ),
                  ),
                  TextSpan(
                    text: 'github.com/axnsan12/Cashcaval/issues',
                    style: TextStyle(
                      decoration: TextDecoration.underline,
                      decorationStyle: TextDecorationStyle.solid,
                      decorationColor:
                          getColor(context, "unPaidOverdue").withOpacity(0.8),
                      color:
                          getColor(context, "unPaidOverdue").withOpacity(0.8),
                      fontFamily: textFontFamily(),
                      fontFamilyFallback: ['Inter'],
                    ),
                  ),
                ],
                maxLines: 5,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
