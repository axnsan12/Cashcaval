import 'dart:io';

import 'package:budget/database/tables.dart' hide ExternalSourceRow;
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/settingsSearch/settingsEntries.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/external/balanceDue.dart' show watchBalanceDues;
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/notificationsSettings.dart';
import 'package:budget/widgets/settingHighlight.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_secret_store.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Keeps the settings search complete. Opens every page and pop-up of the index in several states of
// the app and compares the rows on it with the index, both ways. A failure means one of these:
// - A page shows a setting that settingsEntries.dart doesn't have. Add an entry for it.
// - The index has a setting that the page doesn't show in this state. Give the entry the condition
//   that hides the row.

/// Rows that are no settings, by the title key of their page or pop-up.
const Map<String, Set<String>> rowsThatAreNoSettings = {
  // The bank's transactions.
  "external-account": {"external-account-transactions"},
  // The accounts with their own check reminder.
  "notifications": {"Meridian Card"},
  // Asks for access to Drive again.
  "backups": {"cloud-backups-need-access"},
};

/// Rows whose tap opens no pop-up with rows of settings. The test doesn't tap them.
const Set<String> rowsWithoutPopup = {
  // Sliders, the time picker and a text field.
  "font-scale",
  "widget-background-opacity",
  "alert-time",
  "balance-checks-time",
  "username",
  // An explanation.
  "how-refunds-count",
  // Swaps the two positions.
  "symbol",
  // Replaces the pop-up it is in.
  "reorder-categories",
  // They run something, such as an export or a sign-in.
  "export-csv",
  "import-csv",
  "import-google-sheet",
  "export-data-file",
  "export-to-cashew",
  "import-data-file",
  "cashew-attachments",
  "google-drive",
  "sync-and-backup",
  // Its switches choose the lists of a single export.
  "export-for-external-tools",
  "exchange-rates-api",
  "balance-correction-transactions",
  "app-is-open-source",
  "guide-and-faq",
  "feedback",
  "changelog",
  "view-app-intro",
  "privacy-policy",
  "view-licenses-and-legalese",
  "debug-logging",
  // They open the account's own pages and sheets, which hold no settings.
  "clean-slate",
  "balance-shown-row",
  "balance-history",
  "rename-rules-row-title",
  "external-account-unlink",
  "home-review-queue-open",
  "pinned-transactions",
  // Asks for the order of the cards.
  "external-accounts",
  // Lists the uses the user agreed to, and is no row that opens anything.
  "gemini-consent",
};

/// Pages that hold the user's data or a tool, not settings.
const Set<String> pagesWithoutSettings = {
  "bill-splitter",
  "transaction-activity-log",
  "rename-rules-title",
  "item-rename-rules-title",
  "tags",
  "people",
  "accounts",
  "categories",
  "titles",
  "budgets",
  "goals",
  "loans",
  "gemini-receipt-scan",
  "gemini-statement-template",
  "gemini-scan-template",
};

/// A state of the app that shows its own set of rows.
class AppState {
  const AppState(
    this.name, {
    this.platform,
    this.settings = const {},
    this.width = 400,
    this.signedIn = false,
    this.wallets = const ["ron", "ron"],
  });

  final String name;
  final PlatformOS? platform;
  final Map<String, dynamic> settings;
  final double width;
  final bool signedIn;

  /// The currency of each account.
  final List<String> wallets;
}

const List<AppState> states = [
  AppState("a new phone", wallets: ["ron"]),
  AppState(
    "Android with everything on",
    platform: PlatformOS.isAndroid,
    signedIn: true,
    wallets: ["ron", "ron", "eur"],
    settings: {
      "requireAuth": true,
      "notifications": true,
      "autoBackupsLocalBackup": true,
      "transactionEntryLayoutType": labelLineLayoutType,
    },
  ),
  AppState(
    "iOS with side navigation",
    width: 1300,
    settings: {
      "iOSEmulate": true,
      "notifications": true,
      "notificationsReminderType": 1,
    },
  ),
];

AllWallets walletsOf(AppState state) {
  List<TransactionWallet> list = [
    for (int i = 0; i < state.wallets.length; i++)
      testWallet(i == 0 ? "card" : "cash$i", "Account $i", i)
          .copyWith(currency: Value(state.wallets[i])),
  ];
  return AllWallets(
    list: list,
    indexedByPk: {for (TransactionWallet w in list) w.walletPk: w},
  );
}

/// Returns the lower-case titles of the rows under [scope] that a user sees.
List<String> shownRows(WidgetTester tester, Finder scope) => [
  for (Element element
      in find
          .descendant(
            of: scope,
            matching: find.byType(SettingHighlightTarget),
            skipOffstage: false,
          )
          .evaluate())
    if (!isHidden(element))
      // The Symbol tile has its value on a second line.
      (element.widget as SettingHighlightTarget).title
          .split("\n")
          .first
          .toLowerCase(),
];

bool isHidden(Element element) {
  bool hidden = false;
  element.visitAncestorElements((ancestor) {
    Widget widget = ancestor.widget;
    hidden =
        (widget is AnimatedExpanded && !widget.expand) ||
        // The bank's sources of an external account.
        widget is ExternalSourceRow;
    return !hidden;
  });
  return hidden;
}

Finder rowTitled(Finder scope, String title) => find.descendant(
  of: scope,
  matching: find.byWidgetPredicate(
    (widget) =>
        widget is SettingHighlightTarget &&
        widget.title.split("\n").first.toLowerCase() == title.toLowerCase(),
  ),
);

/// Whether the row holds its own control or opens a page, so a tap opens no
/// pop-up with more settings.
bool isPlainRow(WidgetTester tester, Finder row) {
  bool plain = true;
  tester.element(row).visitAncestorElements((ancestor) {
    Widget widget = ancestor.widget;
    if (widget is SettingsContainerSwitch ||
        widget is SettingsContainerDropdown ||
        widget is SettingsContainerOpenPage) {
      plain = false;
    }
    return plain && widget is! Column;
  });
  return plain;
}

/// The entries that are available in the state on the screen.
Set<SettingsEntry> availableEntries = {};

void findAvailable(BuildContext context, SettingsEntry entry) {
  if (!entry.isAvailable(context)) return;
  availableEntries.add(entry);
  for (SettingsEntry child in entry.settings) findAvailable(context, child);
}

/// Compares the rows under [scope] with [entry]'s settings, and then the
/// pop-ups that the rows open.
Future<void> checkRows(
  WidgetTester tester,
  SettingsEntry entry,
  Finder scope,
  String place,
) async {
  List<SettingsEntry> available = [
    for (SettingsEntry e in entry.settings)
      if (availableEntries.contains(e) && e is! SettingsActionEntry) e,
  ];
  for (SettingsEntry action in entry.settings.whereType<SettingsActionEntry>()) {
    expect(
      find.descendant(of: scope, matching: find.text(action.title)),
      findsOneWidget,
      reason: "$place has no button ${action.title}",
    );
  }
  Set<String> ignored = {
    for (String key in rowsThatAreNoSettings[entry.titleKey] ?? const {})
      key.tr().toLowerCase(),
  };
  List<String> rows = [
    for (String title in shownRows(tester, scope))
      if (!ignored.contains(title)) title,
  ]..sort();
  // Also catches two rows with one title, which a tap on a result can't tell apart.
  expect(
    rows,
    [for (SettingsEntry e in available) e.title.toLowerCase()]..sort(),
    reason: "The rows of $place differ from settingsEntries.dart",
  );
  for (SettingsEntry child in available) {
    if (child is SettingsPageEntry) continue;
    Finder row = rowTitled(scope, child.title);
    String rowPlace = "$place › ${child.title}";
    if (child.settings.isEmpty &&
        (child.isRepeat ||
            rowsWithoutPopup.contains(child.titleKey) ||
            !isPlainRow(tester, row))) {
      continue;
    }
    Finder options = find.descendant(
      of: row,
      matching: find.byTooltip("More Options"),
    );
    // A step of the Adding Steps page without ⋮ has no options.
    if (options.evaluate().isEmpty &&
        find
            .descendant(of: row, matching: find.byIcon(Icons.drag_handle_rounded))
            .evaluate()
            .isNotEmpty &&
        child.settings.isEmpty) {
      continue;
    }
    int sheets = find.byType(PopupFramework).evaluate().length;
    await tester.tap(options.evaluate().isEmpty ? row : options.first);
    await settle(tester);
    expect(
      find.byType(PopupFramework).evaluate().length,
      sheets + 1,
      reason: "$rowPlace opened no pop-up",
    );
    await checkRows(
      tester,
      child,
      find.byType(PopupFramework).last,
      rowPlace,
    );
    navigatorKey.currentState!.pop();
    await settle(tester);
  }
}

Future<void> checkPage(
  WidgetTester tester,
  AppState state,
  SettingsPageEntry page,
  String place,
) async {
  if (pagesWithoutSettings.contains(page.titleKey)) {
    expect(page.settings, isEmpty, reason: place);
    return;
  }
  Key key = UniqueKey();
  await pumpExternalApp(
    tester,
    Builder(
      key: key,
      builder: (context) {
        availableEntries = {};
        findAvailable(context, page);
        return page is SettingsSheetEntry
            ? Scaffold(body: SingleChildScrollView(child: page.page()))
            : page.page();
      },
    ),
    allWallets: walletsOf(state),
  );
  // The page itself is not on this device, such as Notifications on the web.
  if (!availableEntries.contains(page)) return;
  List<SettingsPageEntry> pages = [
    for (SettingsEntry child in page.settings)
      if (child is SettingsPageEntry && child is! SettingsActionEntry && availableEntries.contains(child)) child,
  ];
  await checkRows(tester, page, find.byKey(key), place);
  // Rows that open a page have to open an indexed one.
  Map<String, SettingsEntry> byTitle = {
    for (SettingsEntry e in page.settings) e.title.toLowerCase(): e,
  };
  for (SettingsContainerOpenPage row
      in tester.widgetList<SettingsContainerOpenPage>(
        find.byType(SettingsContainerOpenPage),
      )) {
    SettingsEntry? entry = byTitle[row.title.toLowerCase()];
    if (entry is SettingsPageEntry) {
      expect(
        entry.page().runtimeType,
        row.openPage.runtimeType,
        reason: "$place › ${row.title}",
      );
    } else {
      expect(
        ["primary-currency", "google-drive"],
        contains(entry?.titleKey),
        reason: "$place › ${row.title} opens a page that the index doesn't have",
      );
    }
  }
  for (SettingsPageEntry child in pages) {
    await checkPage(tester, state, child, "$place › ${child.title}");
  }
}

void main() {
  late Directory folder = Directory.systemTemp.createTempSync("settings_index");

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
    // The folder of the local backups. It holds none.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => folder.path,
        );
  });

  tearDownAll(() => folder.deleteSync(recursive: true));

  setUp(() => secretStore = MemorySecretStore());

  tearDown(() {
    debugPlatform = null;
    googleUser = null;
    notificationsGlobalEnabled = true;
  });

  for (AppState state in states) {
    group(state.name, () {
      Future<List<SettingsPageEntry>> start(WidgetTester tester) async {
        await loadTestSettings({
          // The preview of pins as full tiles. Its chips don't lay out in a test.
          "pinnedTransactionsDisplayType": 2,
          "cachedCurrencyExchange": {"usd": 1, "ron": 4.4, "eur": 0.9},
          "selectedWalletPk": "card",
          "hasSignedIn": state.signedIn,
          ...state.settings,
        });
        debugPlatform = state.platform;
        if (state.signedIn) {
          googleUser = GoogleUser(email: "someone@example.com");
        }
        // Tall enough to build every row of a lazy list.
        phoneScreen(tester, width: state.width, height: 5000);
        FinanceDatabase db = await openTestDatabase(tester);
        ExternalAccount account = await dbRun(
          tester,
          () async {
            ExternalAccount account = (await seedCardAccount(db)).$1;
            // Home has them before a search can start.
            await watchBalanceDues(db).first;
            return account;
          },
        );
        Set<String> withSource = await dbRun(
          tester,
          () async => (await db.externalAccountsDao.watchAccountsWithSources().first).$2,
        );
        return [
          ...settingsSections(),
          ...settingsTools(externalAccounts: [account], withSource: withSource),
          ...settingsOfOtherPages(),
        ];
      }

      for (String titleKey in [
        for (SettingsPageEntry page in [
          ...settingsSections(),
          ...settingsTools(),
          ...settingsOfOtherPages(),
        ])
          if (!pagesWithoutSettings.contains(page.titleKey)) page.titleKey,
      ]) {
        testWidgets('$titleKey: the index has the rows of the pages', (
          tester,
        ) async {
          SettingsPageEntry page = (await start(tester)).singleWhere(
            (page) => page.titleKey == titleKey,
          );
          if (titleKey == "external-accounts") {
            // The page lists the accounts on cards, not as rows of settings.
            for (SettingsEntry account in page.settings.where((e) => e is! SettingsActionEntry)) {
              await checkPage(
                tester,
                state,
                account as SettingsPageEntry,
                account.name!,
              );
            }
            return;
          }
          await checkPage(tester, state, page, page.title);
          await dismissSnackbars(tester);
        }, timeout: const Timeout(Duration(minutes: 3)));
      }
    });
  }
}
