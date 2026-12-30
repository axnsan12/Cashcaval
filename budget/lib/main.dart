import 'package:budget/functions.dart';
import 'package:budget/pages/accountsPage.dart';
import 'package:budget/struct/ai/testKeys.dart';
import 'package:budget/struct/appRestart.dart' show setStartScreenTheme;
import 'package:budget/struct/external/matchRunner.dart' show startExternalMatching;
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/cashewApp.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/exchangeRateUpdates.dart';
import 'package:budget/struct/files/knownFiles.dart';
import 'package:budget/struct/fonts.dart';
import 'package:budget/struct/iconObjects.dart';
import 'package:budget/struct/keyboardIntents.dart';
import 'package:budget/struct/logging.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/struct/languageMap.dart';
import 'package:budget/struct/initializeBiometrics.dart';
import 'package:budget/widgets/util/appLinks.dart';
import 'package:budget/widgets/util/onAppResume.dart';
import 'package:budget/widgets/util/textSizeScope.dart';
import 'package:budget/widgets/util/watchForDayChange.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/tidyLabels.dart' show dropGoneFromStoredFilters, tidyLabelsIfPending;
import 'package:budget/struct/privateMode.dart';
import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/sync/syncTriggers.dart';
import 'package:budget/struct/styleSettings.dart';
import 'package:budget/struct/notificationsGlobal.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/globalLoadingProgress.dart';
import 'package:budget/struct/scrollBehaviorOverride.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/struct/initializeNotifications.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/restartApp.dart';
import 'package:budget/widgets/startProgress.dart';
import 'package:budget/widgets/systemBarStyle.dart';
import 'package:budget/struct/customDelayedCurve.dart';
import 'package:flutter/foundation.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:flutter/material.dart';
import 'package:budget/colors.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:easy_localization/easy_localization.dart';
import 'dart:ui' show DartPluginRegistrant;
import 'package:budget/struct/backgroundJobs.dart';
import 'package:budget/struct/external/enableBanking/ebRuntime.dart';
import 'package:budget/struct/external/notificationRuntime.dart';
import 'package:budget/struct/accessibilityTreePace.dart';
import 'package:budget/struct/scrollCapture.dart';

// Requires hot restart when changed
bool allowDebugFlags = true || kIsWeb;
bool allowDangerousDebugFlags = kDebugMode;

// The entry point of background jobs (lib/struct/backgroundJobs.dart): Android starts it in an engine
// without a UI while Cashcaval is closed.
@pragma('vm:entry-point')
void cashcavalBackgroundMain() {
  captureLogs(() async {
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();
    await runBackgroundJob({
      backgroundTaskNotifications: drainNotificationsInBackground,
      backgroundTaskBank: fetchBanksInBackground,
      backgroundTaskSync: syncInBackground,
    });
  });
}

void main() async {
  // Cashcaval: before Flutter changes the address of the page.
  if (kIsWeb) webStartAddress = Uri.base;
  captureLogs(() async {
    CashcavalBinding.ensureInitialized();
    // Cashcaval: without a screen reader, the accessibility tree needn't follow every frame of a scroll.
    watchScreenReader();
    registerFontLicenses();
    await EasyLocalization.ensureInitialized();
    sharedPreferences = await SharedPreferences.getInstance();
    // Cashcaval: private mode hides amounts from the first frame on.
    loadPrivateMode();
    database = await constructDb('db');
    // Loads Google's sign-in script early on web, so the sign-in popup can open right from a tap.
    if (kIsWeb) {
      initializeGoogleSignIn().catchError((Object error) =>
          print("Google sign-in did not initialize: " + error.toString()));
    }
    notificationPayload = await initializeNotifications();
    entireAppLoaded = false;
    await loadCurrencyJSON();
    await loadLanguageNamesJSON();
    await initializeSettings();
    // Cashcaval: the API keys of a test build.
    if (!kReleaseMode) await saveTestKeys();
    // Cashcaval: after an upgrade, brings the notes and the tags and people together, before the first screen.
    if (!isDatabaseCorrupted) {
      await withStartProgress((onProgress) => tidyLabelsIfPending(database, onProgress: onProgress));
      await dropGoneFromStoredFilters(database);
    }
    // Cashcaval: a first start next to an installed Cashew shows the guide for moving its data.
    showMoveFromCashewGuide =
        await shouldShowMoveFromCashewGuide(appStateSettings);
    // Cashcaval: pairs bank rows with Cashcaval transactions in the background.
    // Cashcaval: then gets the review queues ready for the next screen that shows them.
    startExternalMatching(database, afterRun: ReviewStore.of(database).keepReady);
    // Cashcaval: keeps the exchange rates current in the background, also before onboarding ends.
    if (!isDatabaseCorrupted) exchangeRateUpdates.start();
    // Cashcaval: reads the notifications of bank and wallet apps on Android, without holding up the start.
    startNotificationSource(database);
    // Cashcaval: fetches the bank connections of this phone on start and resume, when due.
    startBankSources(database);
    // Cashcaval: the names of the files that notes link.
    if (!isDatabaseCorrupted) knownFiles.watch(database);
    // Cashcaval: syncs when the user comes back, when the phone joins a Wi-Fi network, and while the app is closed.
    startSyncTriggers();
    // Cashcaval: lets Android's scrolling screenshot scroll the frontmost list.
    startScrollCapture();
    restoreWebGoogleSignIn();
    tz.initializeTimeZones();
    String locationName = "America/New_York";
    try {
      locationName = (await FlutterTimezone.getLocalTimezone()).identifier;
    } catch (e) {
      print("Error getting the local timezone: " + e.toString());
    }
    tz.setLocalLocation(tz.getLocation(locationName));
    iconObjects.sort((a, b) => (a.mostLikelyCategoryName ?? a.icon)
        .compareTo((b.mostLikelyCategoryName ?? b.icon)));
    setHighRefreshRate();
    runApp(
      InitializeLocalizations(
        child: RestartApp(
          child: InitializeApp(key: appStateKey),
        ),
      ),
    );
    // Cashcaval: the next start takes the theme from its first frame on.
    setStartScreenTheme();
  });
}

GlobalKey<_InitializeAppState> appStateKey = GlobalKey();
GlobalKey<PageNavigationFrameworkState> pageNavigationFrameworkKey =
    GlobalKey();

class InitializeApp extends StatefulWidget {
  InitializeApp({Key? key}) : super(key: key);

  @override
  State<InitializeApp> createState() => _InitializeAppState();
}

class _InitializeAppState extends State<InitializeApp> {
  void refreshAppState() {
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return App(key: ValueKey("Main App"));
  }
}

class App extends StatelessWidget {
  const App({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    print("Rebuilt Material App");
    return MaterialApp(
      // The showcase recordings use a profile build without the overlay (showcase/README.md).
      showPerformanceOverlay: kProfileMode &&
          !const bool.fromEnvironment("HIDE_PERFORMANCE_OVERLAY"),
      localizationsDelegates: context.localizationDelegates,
      supportedLocales: context.supportedLocales,
      locale: context.locale,
      shortcuts: shortcuts,
      actions: keyboardIntents,
      themeAnimationDuration: Duration(milliseconds: 400),
      themeAnimationCurve: CustomDelayedCurve(),
      key: ValueKey('CashewAppMain'),
      title: 'Cashcaval',
      theme: getLightTheme(),
      darkTheme: getDarkTheme(),
      scrollBehavior: ScrollBehaviorOverride(),
      themeMode: getSettingConstants(appStateSettings)["theme"],
      home: HandleWillPopScope(
        child: Stack(
          children: [
            Row(
              children: [
                NavigationSidebar(key: sidebarStateKey),
                Expanded(
                    child: Stack(
                  children: [
                    InitialPageRouteNavigator(),
                    GlobalSnackbar(key: snackbarKey),
                  ],
                )),
              ],
            ),
            EnableSignInWithGoogleFlyIn(),
            GlobalLoadingIndeterminate(key: loadingIndeterminateKey),
            GlobalLoadingProgress(key: loadingProgressKey),
          ],
        ),
      ),
      builder: (context, child) {
        if (kReleaseMode) {
          ErrorWidget.builder = (FlutterErrorDetails errorDetails) {
            return Container(color: Colors.transparent);
          };
        }

        Widget mainWidget = OnAppResume(
          updateGlobalAppLifecycleState: true,
          onAppResume: () async {
            await setHighRefreshRate();
          },
          child: InitializeBiometrics(
            child: InitializeAppLinks(
                child: WatchForDayChange(
                  child: WatchSelectedWalletPk(
                    child: WatchAllWallets(
                      child: WatchAllCategories(child: WatchAllTags(
                        child: WatchAllPeople(
                          child: WatchDatedRates(
                            child: WatchBudgetHistories(
                              child: WatchAllComposites(
                                child: WatchAllLinks(
                                  child: WatchLinkedEntries(
                                    child: RebuildOnPrivateMode(
                                      child: child ?? SizedBox.shrink(),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      )),
                    ),
                  ),
                ),
              ),
            ),
        );

        // This builder must not read the MediaQuery itself: it would then run on
        // every frame of the keyboard's animation, and each run gives the
        // watchers above new streams.
        mainWidget = TextSizeScope(
          factor: fontScaleOf(appStateSettings),
          child: mainWidget,
        );

        if (kIsWeb) {
          return FadeIn(
              duration: Duration(milliseconds: 1000), child: mainWidget);
        } else {
          return AppSystemBarStyle(child: mainWidget);
        }
      },
      // ),
    );
  }
}
