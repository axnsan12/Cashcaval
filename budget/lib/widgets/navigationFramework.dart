import 'package:budget/pages/correctBalancePage.dart';
import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/initializeDefaultDatabase.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/main.dart';
import 'package:budget/pages/aboutPage.dart';
import 'package:budget/pages/accountsPage.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/addCategoryPage.dart';
import 'package:budget/pages/addObjectivePage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/widgets/receiptScanFlow.dart' show openReceiptScanEditor;
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/pages/budgetsListPage.dart';
import 'package:budget/pages/editAssociatedTitlesPage.dart';
import 'package:budget/pages/editBudgetPage.dart';
import 'package:budget/pages/editObjectivesPage.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/homePage/homePage.dart';
import 'package:budget/pages/notificationsPage.dart';
import 'package:budget/pages/objectivesListPage.dart';
import 'package:budget/pages/moveFromCashewPage.dart';
import 'package:budget/pages/pinnedTransactionsPage.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/pages/subscriptionsPage.dart';
import 'package:budget/pages/transactionsListPage.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/pages/walletDetailsPage.dart';
import 'package:budget/pages/creditDebtTransactionsPage.dart';
import 'package:budget/struct/exchangeRateUpdates.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/pages/storage/copyToStorage.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/pages/tagsFromNotesPage.dart'
    show offerNotesAfterUpgrade;
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/navBarIconsData.dart';
import 'package:budget/struct/pinnedTransactions.dart';
import 'package:budget/pages/external/newRowPrompt.dart';
import 'package:budget/struct/quickActions.dart';
import 'package:budget/struct/localBackups.dart';
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature, showsAiFeature;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/styleSettings.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/bottomNavBar.dart';
import 'package:budget/widgets/cashewSupportDialogs.dart';
import 'package:budget/widgets/cashewAttachmentsAccess.dart';
import 'package:budget/widgets/fab.dart';
import 'package:budget/widgets/iconButtonScaled.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/notificationsSettings.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/pinnedTransactionsList.dart';
import 'package:budget/widgets/ratingPopup.dart';
import 'package:budget/pages/sharedFiles/sharedFilesFlow.dart' show sharedFilesInbox;
import 'package:budget/widgets/receiptScanFlow.dart' show offerLostReceiptPhotos;
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/showChangelog.dart';
import 'package:budget/struct/initializeNotifications.dart';
import 'package:budget/widgets/globalLoadingProgress.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/restartNotice.dart';
import 'package:budget/pages/editCategoriesPage.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/util/checkWidgetLaunch.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lazy_indexed_stack/flutter_lazy_indexed_stack.dart';
import 'package:googleapis/drive/v3.dart';
import 'package:provider/provider.dart';
import 'package:budget/struct/scrollCapture.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
// import 'package:feature_discovery/feature_discovery.dart';

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

// Returns the navigator's context once the app has built it, or null after 10 seconds. Popups that
// start before the first frame wait for it.
Future<BuildContext?> waitForNavigatorContext() async {
  for (int attempt = 0; attempt < 40; attempt++) {
    BuildContext? context = navigatorKey.currentContext;
    if (context != null) return context;
    await Future.delayed(Duration(milliseconds: 250));
  }
  return null;
}

// Returns context while it is mounted, otherwise the navigator's context. Sync and backups can outlive
// the page that started them.
BuildContext liveContext(BuildContext context) =>
    context.mounted ? context : navigatorKey.currentContext ?? context;

// Returns once the page of `context` has been in front for a second, with no dialog, sheet or page
// over it and no question about a new bank row on its way, or false when the page is gone.
Future<bool> untilInFront(BuildContext context) async {
  const Duration step = Duration(milliseconds: 250);
  int inFront = 0;
  while (inFront < 4) {
    await Future.delayed(step);
    if (!context.mounted) return false;
    bool covered =
        ModalRoute.of(context)?.isCurrent == false || newRowPrompts.busy;
    inFront = covered ? 0 : inFront + 1;
  }
  return true;
}

// Handles onboarding too!
class InitialPageRouteNavigator extends StatelessWidget {
  const InitialPageRouteNavigator({super.key});

  @override
  Widget build(BuildContext context) {
    return Navigator(
      key: navigatorKey,
      observers: [NewRowPromptObserver(), pagesOverTabs],
      onGenerateRoute: (settings) => PageRouteBuilder(
        pageBuilder: (context, animation, secondaryAnimation) =>
            AnimatedSwitcher(
          duration: Duration(milliseconds: 1200),
          switchInCurve: Curves.easeInOutCubic,
          switchOutCurve: Curves.easeInOutCubic,
          transitionBuilder: (Widget child, Animation<double> animation) {
            final inAnimation =
                Tween<Offset>(begin: Offset(-1.0, 0.0), end: Offset(0.0, 0.0))
                    .animate(animation);
            final outAnimation =
                Tween<Offset>(begin: Offset(1.0, 0.0), end: Offset(0.0, 0.0))
                    .animate(animation);

            if (child.key == ValueKey("Onboarding")) {
              return ClipRect(
                child: SlideTransition(
                  position: inAnimation,
                  child: child,
                ),
              );
            } else {
              return ClipRect(
                child: SlideTransition(position: outAnimation, child: child),
              );
            }
          },
          child: appStateSettings["hasOnboarded"] != true ||
                  firstStartImportAwaitsRestart
              ? FirstStartPage(key: ValueKey("Onboarding"))
              : PageNavigationFrameworkSafeArea(
                  child: PageNavigationFramework(
                    key: pageNavigationFrameworkKey,
                    widthSideNavigationBar: getWidthNavigationSidebar(context),
                  ),
                ),
        ),
      ),
    );
  }
}

class PageNavigationFrameworkSafeArea extends StatelessWidget {
  const PageNavigationFrameworkSafeArea({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    double rightPaddingSafeArea = MediaQuery.paddingOf(context).right;
    bool hasRightSafeArea = rightPaddingSafeArea > 0;
    double leftPaddingSafeArea = MediaQuery.paddingOf(context).left;
    bool hasLeftSafeArea =
        leftPaddingSafeArea > 0 && getIsFullScreen(context) == false;

    // Only enable left safe area if no navigation sidebar
    return Stack(
      children: [
        hasRightSafeArea || hasLeftSafeArea
            ? Container(
                color: Theme.of(context).colorScheme.background,
              )
            : SizedBox.shrink(),
        hasRightSafeArea || hasLeftSafeArea
            ? Padding(
                padding: EdgeInsets.only(
                  right: hasRightSafeArea ? rightPaddingSafeArea : 0,
                  left: hasLeftSafeArea ? leftPaddingSafeArea : 0,
                ),
                child: ClipRRect(
                    borderRadius: BorderRadius.horizontal(
                      right: hasRightSafeArea
                          ? Radius.circular(
                              getPlatform() == PlatformOS.isIOS ? 10 : 20)
                          : Radius.circular(0),
                      left: hasLeftSafeArea
                          ? Radius.circular(
                              getPlatform() == PlatformOS.isIOS ? 10 : 20)
                          : Radius.circular(0),
                    ),
                    child: child),
              )
            : child,
        hasRightSafeArea
            ? Align(
                alignment: Alignment.centerRight,
                child: Container(
                  width: rightPaddingSafeArea,
                  color: Theme.of(context).colorScheme.background,
                ),
              )
            : SizedBox.shrink(),
        hasLeftSafeArea
            ? Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  width: leftPaddingSafeArea,
                  color: Theme.of(context).colorScheme.background,
                ),
              )
            : SizedBox.shrink(),
        // Gradient fade to right overflow, disabled for now
        // because many pages have full screen elements/banners etc
        // hasRightSafeArea
        //     ? Padding(
        //         padding: EdgeInsets.only(
        //             right: rightPaddingSafeArea),
        //         child: Align(
        //           alignment: Alignment.centerRight,
        //           child: Container(
        //             width: 12,
        //             foregroundDecoration: BoxDecoration(
        //               gradient: LinearGradient(
        //                 colors: [
        //                   Theme.of(context)
        //                       .colorScheme.background
        //                       .withOpacity(0.0),
        //                   Theme.of(context).colorScheme.background,
        //                 ],
        //                 begin: Alignment.centerLeft,
        //                 end: Alignment.centerRight,
        //                 stops: [0.1, 1],
        //               ),
        //             ),
        //           ),
        //         ),
        //       )
        //     : SizedBox.shrink(),
      ],
    );
  }
}

// The main page in front, as PageNavigationFramework numbers them. Home is 0.
final ValueNotifier<int> currentMainPage = ValueNotifier(0);

// Returns the main page that the app starts on: the first page of the navigation bar, which the user
// can change, or Home beside the navigation sidebar.
int startMainPage({required double sidebarWidth}) => sidebarWidth > 0
    ? 0
    : navBarIconsData[appStateSettings["customNavBarShortcut0"]]?.navigationIndexedStackIndex ?? 0;

// Handles Back for the pages under it: the page or sheet in front of the main pages takes it first,
// then a selection of transactions, then a main page other than the one the app starts on, which gives
// way to that one. Android only passes Back to the app while the route in front can't pop, so
// `canPop` always tells whether one of them is left. When none is, Android leaves the app.
class HandleWillPopScope extends StatefulWidget {
  const HandleWillPopScope({required this.child, super.key});
  final Widget child;

  @override
  State<HandleWillPopScope> createState() => _HandleWillPopScopeState();
}

class _HandleWillPopScopeState extends State<HandleWillPopScope> {
  // Whether a route under this widget takes Back.
  bool _routeHandlesBack = false;

  bool get _hasSelection =>
      globalSelectedID.value.values.any((pks) => pks.isNotEmpty);

  Future<void> _onBack() async {
    if (await maybePopRoute(navigatorKey.currentContext)) return;
    if (_hasSelection) {
      globalSelectedID.value = {
        for (String key in globalSelectedID.value.keys) key: [],
      };
    } else if (mounted && currentMainPage.value != _startPage) {
      pageNavigationFrameworkKey.currentState?.changePage(_startPage);
    } else {
      // The route in front only said that it might take Back.
      await SystemNavigator.pop();
    }
  }

  int get _startPage =>
      startMainPage(sidebarWidth: getWidthNavigationSidebar(context));

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([globalSelectedID, currentMainPage]),
      builder: (context, child) => PopScope(
        canPop: !_routeHandlesBack &&
            !_hasSelection &&
            currentMainPage.value == _startPage,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _onBack();
        },
        child: child!,
      ),
      child: NotificationListener<NavigationNotification>(
        onNotification: (notification) {
          if (_routeHandlesBack != notification.canHandlePop)
            setState(() => _routeHandlesBack = notification.canHandlePop);
          return false;
        },
        child: widget.child,
      ),
    );
  }
}

class PageNavigationFramework extends StatefulWidget {
  const PageNavigationFramework(
      {Key? key, required this.widthSideNavigationBar})
      : super(key: key);
  final double widthSideNavigationBar;

  //PageNavigationFramework.changePage(context, 0);
  static void changePage(BuildContext context, page,
      {bool switchNavbar = false}) {
    context
        .findAncestorStateOfType<PageNavigationFrameworkState>()!
        .changePage(page, switchNavbar: switchNavbar);
  }

  @override
  State<PageNavigationFramework> createState() =>
      PageNavigationFrameworkState();
}

//can also do GlobalKey<dynamic> for private state classes, but bad practice and no autocomplete
GlobalKey<HomePageState> homePageStateKey = GlobalKey();
GlobalKey<TransactionsListPageState> transactionsListPageStateKey = GlobalKey();
GlobalKey<BudgetsListPageState> budgetsListPageStateKey = GlobalKey();
GlobalKey<MoreActionsPageState> settingsPageStateKey = GlobalKey();
GlobalKey<SettingsPageFrameworkState> settingsPageFrameworkStateKey =
    GlobalKey();
GlobalKey<SubscriptionsPageState> subscriptionsPageStateKey = GlobalKey();
GlobalKey<WalletDetailsPageState> walletDetailsAllSpendingPageStateKey =
    GlobalKey();
GlobalKey<ObjectivesListPageState> objectivesListPageStateKey = GlobalKey();
GlobalKey<UpcomingOverdueTransactionsState>
    upcomingOverdueTransactionsStateKey = GlobalKey();
GlobalKey<CreditDebtTransactionsState> creditDebtTransactionsKey = GlobalKey();
GlobalKey<AccountsPageState> accountsPageStateKey = GlobalKey();
GlobalKey<GoogleAccountLoginButtonState> settingsGoogleAccountLoginButtonKey =
    GlobalKey();
GlobalKey<NavigationSidebarState> sidebarStateKey = GlobalKey();
GlobalKey<GlobalLoadingProgressState> loadingProgressKey = GlobalKey();
GlobalKey<GlobalLoadingIndeterminateState> loadingIndeterminateKey =
    GlobalKey();
GlobalKey<GlobalSnackbarState> snackbarKey = GlobalKey();
GlobalKey<RenderHomePageWidgetsState> renderHomePageWidgetsKey = GlobalKey();

late bool entireAppLoaded;
bool runningCloudFunctions = false;
bool errorSigningInDuringCloud = false;
// Whether this launch already renewed Google's credentials after they were refused.
bool _renewedGoogleCredentials = false;

// Asks Google for new credentials after it refused the current ones, the first time in a launch only,
// so refused credentials cannot make the cloud functions run in a loop. Returns whether the new
// credentials are ready.
Future<bool> renewGoogleCredentialsOncePerLaunch() async {
  if (_renewedGoogleCredentials) return false;
  _renewedGoogleCredentials = true;
  return await refreshGoogleSignIn();
}

Future<bool> runAllCloudFunctions(BuildContext context,
    {bool forceSignIn = false, bool atStart = false}) async {
  print("Running All Cloud Functions");
  runningCloudFunctions = true;
  errorSigningInDuringCloud = false;
  storageRefused = false;
  try {
    loadingIndeterminateKey.currentState?.setVisibility(true);
    await runForceSignIn(liveContext(context));
    if (await confirmSyncAfterRestore(liveContext(context), atStart: atStart)) {
      await syncData(liveContext(context), quiet: atStart);
    }
    loadingIndeterminateKey.currentState?.setVisibility(true);
    await createBackupInBackground(liveContext(context));
    // Cashcaval: a sync that the user starts takes the waiting files along. Google Drive can need a sign-in for them,
    // which their row on Data Backup offers.
    if (!atStart) fileUploads.run(interactive: !isGoogleDriveStorage);
    loadingIndeterminateKey.currentState?.setVisibility(true);
    exchangeRateUpdates.refresh();
  } catch (e, stackTrace) {
    print("Error running sync functions on load: " + e.toString());
    print(stackTrace);
    exchangeRateUpdates.refresh();
    loadingIndeterminateKey.currentState?.setVisibility(false);
    runningCloudFunctions = false;
    canSyncData = true;
    if (e is DetailedApiRequestError &&
            e.status == 401 &&
            forceSignIn == true ||
        e is PlatformException) {
      // Request had invalid authentication credentials. Ask Google for new ones once per launch,
      // without any UI. When the grant is missing, the Home banner asks the user to sign in.
      if (await renewGoogleCredentialsOncePerLaunch()) {
        runAllCloudFunctions(liveContext(context));
      }
    } else {
      if (kIsWeb &&
          isGoogleDriveStorage &&
          appStateSettings["webForceLoginPopupOnLaunch"] == true) {
        signOutGoogle();
      }
    }
    return false;
  }
  loadingIndeterminateKey.currentState?.setVisibility(false);
  Future.delayed(Duration(milliseconds: 2000), () {
    runningCloudFunctions = false;
  });
  errorSigningInDuringCloud = false;
  return true;
}

class PageNavigationFrameworkState extends State<PageNavigationFramework>
    with WidgetsBindingObserver {
  final List<Widget> pages = [
    HomePage(key: homePageStateKey), // 0
    TransactionsListPage(key: transactionsListPageStateKey), //1
    BudgetsListPage(key: budgetsListPageStateKey, enableBackButton: false), //2
    MoreActionsPage(key: settingsPageStateKey), //3
  ];
  final List<Widget> pagesExtended = [
    MoreActionsPage(), //4
    SubscriptionsPage(key: subscriptionsPageStateKey), //5
    NotificationsPage(), //6
    WalletDetailsPage(
        key: walletDetailsAllSpendingPageStateKey, wallet: null), //7
    AccountsPage(key: accountsPageStateKey), // 8
    EditWalletsPage(), //9
    EditBudgetPage(), //10
    EditCategoriesPage(), //11
    EditAssociatedTitlesPage(), //12
    AboutPage(), //13
    ObjectivesListPage(key: objectivesListPageStateKey, backButton: false), //14
    EditObjectivesPage(objectiveType: ObjectiveType.goal), //15
    UpcomingOverdueTransactions(
        key: upcomingOverdueTransactionsStateKey,
        overdueTransactions: null), //16
    CreditDebtTransactions(key: creditDebtTransactionsKey, isCredit: null), //17
  ];

  late int currentPage =
      startMainPage(sidebarWidth: widget.widthSideNavigationBar);
  int previousPage = 0;

  void changePage(int page, {bool switchNavbar = true}) {
    if (switchNavbar) {
      sidebarStateKey.currentState?.setSelectedIndex(page);
    }
    setState(() {
      previousPage = currentPage;
      currentPage = page;
    });
    currentMainPage.value = page;
    if (appStateSettings["tabNavigationHapticFeedback"] == true) {
      HapticFeedback.mediumImpact();
    }
  }

  // Backs up when the app comes back after a day without a cloud backup.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        entireAppLoaded &&
        runningCloudFunctions == false) {
      createBackupInBackground(context).catchError((Object error) {
        print("Error backing up on resume: " + error.toString());
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    // Functions to run after entire UI loaded
    Future.delayed(Duration.zero, () async {
      sidebarStateKey.currentState?.setSelectedIndex(currentPage);
      currentMainPage.value = currentPage;

      SystemChrome.setSystemUIOverlayStyle(getSystemUiOverlayStyle(
          Theme.of(context).extension<AppColors>(),
          Theme.of(context).brightness));

      bool isDatabaseCorruptedPopupShown = openDatabaseCorruptedPopup(context);
      if (isDatabaseCorruptedPopupShown) return;
      await showRestartNotice(context);

      await initializeNotificationsPlatform();

      // The first startup after a Cashew import offers access to Cashew's attachments and leaves the
      // changelog and the other dialogs for the next startup.
      bool isCashewAttachmentsOfferShown =
          await openCashewAttachmentsOfferCheck(context);
      // Cashcaval: a start that brought shared files opens them, and leaves the dialogs below for the next
      // start.
      bool isStartedByShare = await sharedFilesInbox.startedApp();
      bool isChangelogShown = false;
      if (isCashewAttachmentsOfferShown == false && isStartedByShare == false) {
        isChangelogShown = showChangelog(context);
      }
      bool isRatingPopupShown = false;
      if (isChangelogShown == false &&
          isCashewAttachmentsOfferShown == false &&
          isStartedByShare == false) {
        isRatingPopupShown = openRatingPopupCheck(context);
      }
      // A startup that showed the changelog or the rating popup leaves the Cashew dialogs for the next.
      bool isCashewSupportShown = false;
      if (isChangelogShown == false &&
          isRatingPopupShown == false &&
          isStartedByShare == false &&
          isCashewAttachmentsOfferShown == false) {
        isCashewSupportShown = openCashewSupportPromptCheck(context);
      }

      await setDailyNotifications(context);
      await initializeDefaultDatabase();
      runNotificationPayLoads(context);
      runQuickActionsPayLoads(context);
      // Cashcaval: offers a receipt photo that came in after Android had ended the app.
      offerLostReceiptPhotos();
      // Cashcaval: deletes old scan recordings, and the files of a save that was cut short.
      cleanUpScanRecordings();
      // Cashcaval: opens the files that another app shared.
      sharedFilesInbox.homeIsReady();
      // Cashcaval: asks about new bank rows once the startup dialogs above had their turn.
      newRowPrompts.homeIsReady();
      initializeLocalizedMonthNames();

      if (entireAppLoaded == false) {
        createLocalBackupIfDue();
        await runAllCloudFunctions(context, atStart: true);
      }

      // Do this after cloud functions attempt (i.e. if user is not signed in we can show it)
      if (isRatingPopupShown == false &&
          isChangelogShown == false &&
          isStartedByShare == false &&
          isCashewSupportShown == false &&
          isCashewAttachmentsOfferShown == false) {
        // Cashcaval: comes after the questions about new bank rows, not on top of them.
        untilInFront(context).then((inFront) {
          if (inFront) openBackupReminderPopupCheck(context);
        });
      }

      // Cashcaval: a user of another storage can have files in Google Drive from before.
      offerFilesInDrive(context);

      // Cashcaval: after the upgrade that adds people, tells the user about the people read from the
      // notes and offers the tags, once the dialogs above are closed.
      offerNotesAfterUpgrade(context);

      // Mark subscriptions as paid AFTER syncing with cloud
      // Maybe another device already marked them as paid
      await markSubscriptionsAsPaid(context);
      await markUpcomingAsPaid();

      // Should do this after syncing and after the subscriptions/upcoming transactions auto paid for
      // The upcoming transactions may have been modified after a sync
      await setUpcomingNotifications(context);

      await database.releaseLeftoverItems();
      await database.deleteWanderingTransactions();
      await database.deleteWanderingTitles();
      await database.fixDuplicateAssociatedTitles();

      entireAppLoaded = true;
      fileUploads.run();

      print("Entire app loaded");

      database.watchAllForAutoSync().listen((event) {
        // Must be logged in to perform an automatic sync - isStorageReady
        // If we remove this, it will ask the user to login though - but it can be annoying
        // Users can visually see the last time of sync, especially on web where sign-in is not automatic,
        // so it shouldn't be an issue
        if (runningCloudFunctions == false && isStorageReady) {
          syncAfterChange();
        }
      });

      if (kIsWeb) {
        // On web, disable the browser's context menu since this example uses a custom
        // Flutter-rendered context menu.
        // Refer here: https://api.flutter.dev/flutter/material/TextField/contextMenuBuilder.html
        BrowserContextMenu.disableContextMenu();
      }
    });

    // SchedulerBinding.instance.addPostFrameCallback((Duration duration) {
    //   FeatureDiscovery.discoverFeatures(
    //     context,
    //     const <String>{
    //       'add_transaction_button',
    //     },
    //   );
    // });
  }

  @override
  Widget build(BuildContext context) {
    return Stack(children: [
      NavigationBarScaffold(
        body: FadeIndexedStack(
          children: [...pages, ...pagesExtended],
          index: currentPage,
          duration: !kIsWeb
              ? Duration.zero
              : appStateSettings["batterySaver"]
                  ? Duration.zero
                  : Duration(milliseconds: 300),
        ),
        bottomNavigationBar: BottomNavBar(
          currentNavigationStackedIndex: currentPage,
          onChanged: (index) {
            changePage(index);
          },
        ),
      ),
      Align(
        alignment: leftHandedActionButton(appStateSettings)
            ? AlignmentDirectional.bottomStart
            : AlignmentDirectional.bottomEnd,
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            bottom: getHeightNavigationSidebar(context) + 15,
            end: 15,
            start: 15,
          ),
          child: HiddenDuringScrollCapture(
            child: AnimateFAB(
              key: ValueKey(1),
              fab: AddFAB(
                tooltip: "add-transaction".tr(),
                openPage: AddTransactionPage(
                  routesToPopAfterDelete: RoutesToPopAfterDelete.None,
                ),
              ),
              condition: [0, 1, 2, 14].contains(currentPage),
            ),
          ),
        ),
      ),
    ]);
  }
}

class AddMoreThingsPopup extends StatelessWidget {
  const AddMoreThingsPopup({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SizedBox(height: 5),
        AddThing(
          iconData: navBarIconsData["accountDetails"]!.iconData,
          title: "account".tr(),
          openPage: AddWalletPage(
            routesToPopAfterDelete: RoutesToPopAfterDelete.None,
          ),
          editPage: EditWalletsPage(),
          widgetAfter: SelectChips(
            padding: EdgeInsetsDirectional.symmetric(horizontal: 13),
            items: [
              if (Provider.of<AllWallets>(context).list.length > 1)
                "transfer-balance",
              "correct-total-balance"
            ],
            getSelected: (_) {
              return false;
            },
            onSelected: (String selection) async {
              if (selection == "transfer-balance") {
                popRoute(context);
                openTransferBalancePage(context);
              } else if (selection == "correct-total-balance") {
                TransactionWallet? wallet =
                    Provider.of<AllWallets>(context, listen: false)
                        .indexedByPk[appStateSettings["selectedWalletPk"]];
                if (Provider.of<AllWallets>(context, listen: false)
                        .list
                        .length >
                    1) {
                  wallet = await selectWalletPopup(
                    context,
                    allowEditWallet: true,
                  );
                }
                if (wallet != null) {
                  popRoute(context);
                  openCorrectBalancePage(context, wallet);
                }
              }
            },
            getLabel: (String selection) {
              return selection.tr();
            },
            getAvatar: (String selection) {
              return LayoutBuilder(builder: (context2, constraints) {
                return Icon(
                  selection == "transfer-balance"
                      ? appStateSettings["outlinedIcons"]
                          ? Icons.compare_arrows_outlined
                          : Icons.compare_arrows_rounded
                      : appStateSettings["outlinedIcons"]
                          ? Icons.library_add_outlined
                          : Icons.library_add_rounded,
                  color: Theme.of(context).colorScheme.primary,
                  size: constraints.maxWidth,
                );
              });
            },
          ),
        ),
        PinnedAndFrequentBuilder(
          builder: (context, entries, categoriesIndexed, loaded) {
            return AddThing(
              iconData: navBarIconsData["transactions"]!.iconData,
              title: "transaction".tr(),
              openPage: AddTransactionPage(
                  routesToPopAfterDelete: RoutesToPopAfterDelete.None),
              editPage: TransactionsSearchPage(),
              extraButton: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (showsAiFeature(AiFeature.receiptScan))
                    AddThingHeaderButton(
                      key: const ValueKey("add-sheet-scan-receipt"),
                      iconData: appStateSettings["outlinedIcons"]
                          ? Icons.document_scanner_outlined
                          : Icons.document_scanner_rounded,
                      tooltip: "scan-receipt".tr(),
                      onTap: () {
                        popRoute(context);
                        openReceiptScanEditor();
                      },
                    ),
                  AddThingHeaderButton(
                    iconData: pinIcon(),
                    tooltip: "pinned-transactions".tr(),
                    onTap: () {
                      popRoute(context);
                      pushRoute(context, PinnedTransactionsPage());
                    },
                  ),
                ],
              ),
              widgetAfter: entries.isEmpty
                  ? null
                  : PinnedTransactionsList(
                      entries: entries,
                      categoriesIndexed: categoriesIndexed,
                      display: pinnedTransactionsDisplay(),
                      onTap: (Transaction transaction) {
                        popRoute(context);
                        addFromPin(
                          null,
                          transaction,
                          editFirst: appStateSettings[
                                  "pinnedTransactionsEditBeforeAdding"] !=
                              false,
                        );
                      },
                      onLongPress: (Transaction transaction) {
                        popRoute(context);
                        addFromPin(null, transaction, editFirst: false);
                      },
                    ),
            );
          },
        ),
        AddThing(
          iconData: navBarIconsData["loans"]!.iconData,
          title: navBarIconsData["loans"]!.label.tr(),
          openPage: AddObjectivePage(
            routesToPopAfterDelete: RoutesToPopAfterDelete.None,
            objectiveType: ObjectiveType.loan,
          ),
          editPage: EditObjectivesPage(objectiveType: ObjectiveType.loan),
          widgetAfter: SelectChips(
            padding: EdgeInsetsDirectional.symmetric(horizontal: 13),
            items: ["long-term", "one-time"],
            getSelected: (_) {
              return false;
            },
            // extraWidget: SelectChipsAddButtonExtraWidget(
            //   openPage: AddObjectivePage(
            //     routesToPopAfterDelete: RoutesToPopAfterDelete.None,
            //   ),
            //   shouldPushRoute: true,
            //   popCurrentRoute: true,
            // ),
            // extraWidgetAtBeginning: true,
            onSelected: (String selection) async {
              popRoute(context);
              if (selection == "long-term") {
                pushRoute(
                  context,
                  AddObjectivePage(
                    routesToPopAfterDelete: RoutesToPopAfterDelete.None,
                    objectiveType: ObjectiveType.loan,
                  ),
                );
              } else {
                pushRoute(
                  context,
                  AddTransactionPage(
                    routesToPopAfterDelete: RoutesToPopAfterDelete.None,
                    selectedType: TransactionSpecialType.credit,
                  ),
                );
              }
            },
            getLabel: (String selection) {
              return selection.tr();
            },
            getAvatar: (String selection) {
              return LayoutBuilder(builder: (context2, constraints) {
                return Icon(
                  selection == "long-term"
                      ? appStateSettings["outlinedIcons"]
                          ? Icons.av_timer_outlined
                          : Icons.av_timer_rounded
                      : appStateSettings["outlinedIcons"]
                          ? Icons.event_available_outlined
                          : Icons.event_available_rounded,
                  color: Theme.of(context).colorScheme.primary,
                  size: constraints.maxWidth,
                );
              });
            },
          ),
        ),
        AddThing(
          iconData: navBarIconsData["goals"]!.iconData,
          title: "goal".tr(),
          openPage: AddObjectivePage(
            routesToPopAfterDelete: RoutesToPopAfterDelete.None,
          ),
          editPage: EditObjectivesPage(objectiveType: ObjectiveType.goal),
          widgetAfter: SelectChips(
            padding: EdgeInsetsDirectional.symmetric(horizontal: 13),
            items: ["installment"],
            getSelected: (_) {
              return false;
            },
            // extraWidget: SelectChipsAddButtonExtraWidget(
            //   openPage: AddObjectivePage(
            //     routesToPopAfterDelete: RoutesToPopAfterDelete.None,
            //   ),
            //   shouldPushRoute: true,
            //   popCurrentRoute: true,
            // ),
            // extraWidgetAtBeginning: true,
            onSelected: (String selection) async {
              if (navigatorKey.currentContext == null) {
                startCreatingInstallment(context: context);
              } else {
                popRoute(context);
                startCreatingInstallment(context: navigatorKey.currentContext!);
              }
            },
            getLabel: (String selection) {
              return selection.tr();
            },
            getAvatar: (String selection) {
              return LayoutBuilder(builder: (context2, constraints) {
                return Icon(
                  appStateSettings["outlinedIcons"]
                      ? Icons.punch_clock_outlined
                      : Icons.punch_clock_rounded,
                  color: Theme.of(context).colorScheme.primary,
                  size: constraints.maxWidth,
                );
              });
            },
          ),
        ),
        AddThing(
          iconData: navBarIconsData["budgets"]!.iconData,
          title: "budget".tr(),
          openPage: AddBudgetPage(
            routesToPopAfterDelete: RoutesToPopAfterDelete.None,
          ),
          editPage: EditBudgetPage(),
          iconScale: navBarIconsData["budgets"]!.iconScale,
        ),
        AddThing(
          iconData: navBarIconsData["categoriesDetails"]!.iconData,
          title: "category".tr(),
          openPage: AddCategoryPage(
            routesToPopAfterDelete: RoutesToPopAfterDelete.None,
          ),
          editPage: EditCategoriesPage(),
        ),
      ],
    );
  }
}

class AddThing extends StatelessWidget {
  const AddThing({
    required this.iconData,
    required this.title,
    required this.openPage,
    this.onTap,
    this.widgetAfter,
    this.editPage,
    this.extraButton,
    this.iconScale = 1,
    super.key,
  });

  final IconData iconData;
  final String title;
  final Widget openPage;
  final VoidCallback? onTap;
  final Widget? widgetAfter;
  // The list page behind the header's pencil. The pencil and the + show only
  // when it is set.
  final Widget? editPage;
  // A header button drawn before the pencil.
  final Widget? extraButton;
  final double iconScale;

  // Opens the add page, from a header tap or from the +.
  void openAddPage(BuildContext context) {
    if (onTap != null) {
      onTap!();
    } else {
      popRoute(context);
      pushRoute(context, openPage);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(
        bottom: 5,
        top: 5,
      ),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButtonStacked(
              filled: false,
              alignStart: true,
              alignBeside: true,
              padding: widgetAfter != null
                  ? EdgeInsetsDirectional.only(
                      start: 20, end: 12, top: 14, bottom: 5)
                  : EdgeInsetsDirectional.only(
                      start: 20, end: 12, top: 14, bottom: 14),
              text: title.capitalizeFirst,
              iconData: iconData,
              iconScale: iconScale,
              onTap: () => openAddPage(context),
              afterWidget: widgetAfter,
              afterWidgetPadding: widgetAfter != null
                  ? EdgeInsetsDirectional.only(bottom: 8)
                  : EdgeInsetsDirectional.zero,
              infoButton: editPage == null && extraButton == null
                  ? null
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (extraButton != null) extraButton!,
                        if (editPage != null)
                          AddThingHeaderButton(
                            iconData: appStateSettings["outlinedIcons"]
                                ? Icons.edit_outlined
                                : Icons.edit_rounded,
                            tooltip: "edit".tr(),
                            onTap: () {
                              popRoute(context);
                              pushRoute(context, editPage!);
                            },
                          ),
                        if (editPage != null)
                          AddThingHeaderButton(
                            iconData: appStateSettings["outlinedIcons"]
                                ? Icons.add_outlined
                                : Icons.add_rounded,
                            tooltip: "add".tr(),
                            onTap: () => openAddPage(context),
                          ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class AddThingHeaderButton extends StatelessWidget {
  const AddThingHeaderButton({
    required this.iconData,
    required this.tooltip,
    required this.onTap,
    super.key,
  });

  final IconData iconData;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return IconButtonScaled(
      tooltip: tooltip,
      iconData: iconData,
      iconSize: 22,
      scale: 1,
      padding: EdgeInsetsDirectional.all(8),
      onTap: onTap,
    );
  }
}

class AnimateFAB extends StatelessWidget {
  const AnimateFAB({required this.condition, required this.fab, super.key});

  final bool condition;
  final Widget fab;

  @override
  Widget build(BuildContext context) {
    if (appStateSettings["appAnimations"] != AppAnimations.all.index)
      return condition ? fab : SizedBox.shrink();
    // return AnimatedOpacity(
    //   duration: Duration(milliseconds: 400),
    //   opacity: condition ? 1 : 0,
    //   child: AnimatedScale(
    //     duration: Duration(milliseconds: 1100),
    //     scale: condition ? 1 : 0,
    //     curve: Curves.easeInOutCubicEmphasized,
    //     child: fab,
    //     alignment: Alignment(0.7, 0.7),
    //   ),
    // );
    return AnimatedSwitcher(
      duration: Duration(milliseconds: 500),
      switchInCurve: Curves.easeInOutCubicEmphasized,
      switchOutCurve: Curves.ease,
      transitionBuilder: (Widget child, Animation<double> animation) {
        return FadeScaleTransitionButton(
          animation: animation,
          child: child,
          alignment: Alignment(0.7, 0.7),
        );
      },
      child: condition
          ? fab
          : Container(
              key: ValueKey(1),
              width: 50,
              height: 50,
            ),
    );
  }
}

class FadeScaleTransitionButton extends StatelessWidget {
  const FadeScaleTransitionButton({
    Key? key,
    required this.animation,
    required this.alignment,
    this.child,
  }) : super(key: key);

  final Animation<double> animation;
  final Widget? child;
  final Alignment alignment;

  static final Animatable<double> _fadeInTransition = CurveTween(
    curve: const Interval(0.0, 0.7),
  );
  static final Animatable<double> _scaleInTransition = Tween<double>(
    begin: 0.30,
    end: 1.00,
  );
  static final Animatable<double> _fadeOutTransition = Tween<double>(
    begin: 1.0,
    end: 0,
  );
  static final Animatable<double> _scaleOutTransition = Tween<double>(
    begin: 1.0,
    end: 0.1,
  );

  @override
  Widget build(BuildContext context) {
    return DualTransitionBuilder(
      animation: animation,
      forwardBuilder: (
        BuildContext context,
        Animation<double> animation,
        Widget? child,
      ) {
        return FadeTransition(
          opacity: _fadeInTransition.animate(animation),
          child: ScaleTransition(
            scale: _scaleInTransition.animate(animation),
            child: child,
            alignment: alignment,
          ),
        );
      },
      reverseBuilder: (
        BuildContext context,
        Animation<double> animation,
        Widget? child,
      ) {
        return FadeTransition(
          opacity: _fadeOutTransition.animate(animation),
          child: ScaleTransition(
            scale: _scaleOutTransition.animate(animation),
            child: child,
            alignment: alignment,
          ),
        );
      },
      child: child,
    );
  }
}

class FadeIndexedStack extends StatefulWidget {
  final int index;
  final List<Widget> children;
  final Duration duration;
  final AlignmentGeometry alignment;
  final TextDirection? textDirection;
  final StackFit sizing;

  const FadeIndexedStack({
    super.key,
    required this.index,
    required this.children,
    this.duration = const Duration(
      milliseconds: 250,
    ),
    this.alignment = AlignmentDirectional.topStart,
    this.textDirection,
    this.sizing = StackFit.loose,
  });

  @override
  FadeIndexedStackState createState() => FadeIndexedStackState();
}

class FadeIndexedStackState extends State<FadeIndexedStack>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(vsync: this, duration: widget.duration);

  // Whether each page is on the screen (TabStreamBuilder).
  late final List<ValueNotifier<bool>> _shown = [
    for (int i = 0; i < widget.children.length; i++) ValueNotifier(_isShown(i)),
  ];

  bool _isShown(int i) => i == widget.index && !pagesOverTabs.cover.value;

  void _updateShown() {
    if (!mounted) return;
    for (int i = 0; i < _shown.length; i++) {
      _shown[i].value = _isShown(i);
    }
  }

  @override
  void didUpdateWidget(FadeIndexedStack oldWidget) {
    if (widget.index != oldWidget.index) {
      _controller.forward(from: 0.0);
      // The page comes up with the data it has. Its streams go on after that frame.
      WidgetsBinding.instance.addPostFrameCallback((_) => _updateShown());
    }
    super.didUpdateWidget(oldWidget);
  }

  @override
  void initState() {
    _controller.forward();
    pagesOverTabs.cover.addListener(_updateShown);
    super.initState();
  }

  @override
  void dispose() {
    _controller.dispose();
    pagesOverTabs.cover.removeListener(_updateShown);
    for (ValueNotifier<bool> shown in _shown) {
      shown.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _controller,
      child: LazyIndexedStack(
        index: (widget.index >= 0 && widget.index < widget.children.length)
            ? widget.index
            : 0,
        alignment: widget.alignment,
        textDirection: widget.textDirection,
        sizing: widget.sizing,
        // Each page keeps a list of its own tickers. A widget that leaves a page searches that list, so the
        // tickers of the hidden pages would slow down scrolling the one on the screen.
        children: [
          for (int i = 0; i < widget.children.length; i++)
            NavigationTab(
              shown: _shown[i],
              child: TickerMode(enabled: true, child: widget.children[i]),
            ),
        ],
      ),
    );
  }
}
