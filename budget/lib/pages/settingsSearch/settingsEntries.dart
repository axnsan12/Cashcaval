import 'package:budget/database/tables.dart';
import 'package:budget/colors.dart' show supportsSystemColor;
import 'package:budget/functions.dart';
import 'package:budget/pages/aboutPage.dart';
import 'package:budget/pages/accountsPage.dart';
import 'package:budget/pages/activityPage.dart';
import 'package:budget/pages/addTransactionPromptsPage.dart';
import 'package:budget/pages/billSplitter.dart';
import 'package:budget/pages/calendarPage.dart';
import 'package:budget/pages/editAssociatedTitlesPage.dart';
import 'package:budget/pages/editBudgetPage.dart';
import 'package:budget/pages/editCategoriesPage.dart';
import 'package:budget/pages/editHomePage.dart';
import 'package:budget/pages/editObjectivesPage.dart';
import 'package:budget/pages/editPeoplePage.dart';
import 'package:budget/pages/editTagsPage.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/external/balanceChecksPage.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show institutionOf;
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalAccountsPage.dart';
import 'package:budget/pages/external/notificationTemplatesPage.dart';
import 'package:budget/pages/exchangeRatesPage.dart';
import 'package:budget/pages/aiPromptsPage.dart';
import 'package:budget/pages/aiErrorsPage.dart';
import 'package:budget/pages/categoryRequestsPage.dart';
import 'package:budget/pages/aiProviderPage.dart';
import 'package:budget/pages/aiSettingsPage.dart';
import 'package:budget/pages/homePage/homePageWalletSwitcher.dart';
import 'package:budget/pages/morePageTiles.dart';
import 'package:budget/pages/notificationsPage.dart';
import 'package:budget/pages/pinnedTransactionsPage.dart';
import 'package:budget/pages/renameRules/itemRenameRulesPage.dart';
import 'package:budget/pages/renameRules/renameRulesPage.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/pages/settingsSections.dart';
import 'package:budget/pages/transactionsListPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/addTransactionPrompts.dart';
import 'package:budget/struct/automationReceiver.dart';
import 'package:budget/struct/cashewAttachments.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/ai/aiPrompts.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature;
import 'package:budget/struct/external/balanceDue.dart' show lastBalanceDues;
import 'package:budget/struct/languageMap.dart';
import 'package:budget/struct/morePageEntries.dart' show defaultMorePageOrder;
import 'package:budget/struct/navBarIconsData.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/syncClient.dart' show isStorageReady;
import 'package:budget/widgets/notificationsSettings.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// A setting that the settings search can find: a row of a page or of a pop-up.
///
/// `settings_index_test.dart` opens every page and pop-up below and compares
/// its rows with these entries. It fails when a row has no entry, and when an
/// entry has no row in the same state of the app.
class SettingsEntry {
  const SettingsEntry(
    this.titleKey, {
    this.name,
    this.otherName,
    this.titleArgs,
    this.description,
    this.words,
    this.headerKey,
    this.isShown,
    this.settings = const [],
    this.isRepeat = false,
    this.isMorePageTile = false,
  });

  /// A setting that also has an entry on another page. The search finds only
  /// that one.
  const SettingsEntry.repeat(String titleKey, {SettingCondition? isShown})
      : this(titleKey, isShown: isShown, isRepeat: true);

  /// The translation key of the title that the row shows.
  final String titleKey;

  /// The user's own name of the entry, which has no translation key.
  final String? name;

  /// Another name that the search finds it by, such as the bank of an account.
  final String? otherName;
  final Map<String, String>? titleArgs;

  /// The translation key of the description.
  final String? description;

  /// The translation key of other words for the setting, separated by commas.
  final String? words;

  /// The translation key of the header above the row, for a title that doesn't
  /// say enough without it.
  final String? headerKey;

  /// Whether the row exists on this device and in this state. Null for a row
  /// that always does.
  final SettingCondition? isShown;

  /// The settings of the pop-up that the row opens.
  final List<SettingsEntry> settings;
  final bool isRepeat;

  /// Whether [morePageTiles] has an entry that opens the same. The search on the
  /// More page finds only that one.
  final bool isMorePageTile;

  String get title => name ?? titleKey.tr(namedArgs: titleArgs);

  String? get header => headerKey?.tr();

  /// Returns the title from [english], the English translations.
  String? englishTitle(Map<String, dynamic> english) {
    dynamic title = name == null ? english[titleKey] : null;
    if (title is! String) return null;
    titleArgs?.forEach((key, value) {
      title = title.replaceAll("{" + key + "}", value);
    });
    return title;
  }

  bool isAvailable(BuildContext context) => isShown?.call(context) ?? true;
}

typedef SettingCondition = bool Function(BuildContext context);

/// A page of settings. A result for the page itself opens the page.
class SettingsPageEntry extends SettingsEntry {
  const SettingsPageEntry(
    super.titleKey, {
    required this.page,
    this.icon,
    super.name,
    super.otherName,
    super.titleArgs,
    super.description,
    super.words,
    super.isShown,
    super.settings,
    super.isMorePageTile,
    this.isOneAccount = false,
    this.onOpen,
    this.onClosed,
  });

  final Widget Function() page;

  /// The icon of a page that the settings root lists.
  final IconData Function()? icon;

  /// Whether the page belongs to one of the user's accounts. The search lists its
  /// settings after those of the app, unless the query names the account.
  final bool isOneAccount;

  /// What the page's row runs when the page opens and closes.
  final VoidCallback? onOpen;
  final VoidCallback? onClosed;
}

/// The settings in the ⋮ menu of a page outside the settings. The search opens
/// them in a sheet of their own.
class SettingsSheetEntry extends SettingsPageEntry {
  const SettingsSheetEntry(
    super.titleKey, {
    required super.page,
    required super.icon,
    required super.settings,
  });
}

/// A button of a page. A result for it opens [page], which presses the button by
/// itself.
class SettingsActionEntry extends SettingsPageEntry {
  const SettingsActionEntry(
    super.titleKey, {
    required super.page,
    required super.icon,
    super.words,
    super.isShown,
  });
}

/// A result that opens a sheet or a website instead of a page, such as a tile of
/// the More page.
class SettingsTapEntry extends SettingsEntry {
  const SettingsTapEntry(
    super.titleKey, {
    required this.icon,
    required this.onTap,
    super.description,
    super.words,
  });

  final IconData Function() icon;
  final void Function(BuildContext context) onTap;
}

IconData _icon(IconData outlined, IconData rounded) =>
    appStateSettings["outlinedIcons"] == true ? outlined : rounded;

/// Returns the pages of the settings root's first card, in their order.
List<SettingsPageEntry> settingsSections() => [
      SettingsPageEntry(
        "general",
        description: "general-settings-description",
        icon: () => _icon(Icons.settings_outlined, Icons.settings_rounded),
        page: () => GeneralSettingsPage(),
        settings: _general(),
      ),
      SettingsPageEntry(
        "theme-and-style",
        description: "theme-and-style-description",
        icon: () => _icon(Icons.palette_outlined, Icons.palette_rounded),
        page: () => ThemeSettingsPage(),
        settings: _themeAndStyle(),
      ),
      SettingsPageEntry(
        "transactions",
        description: "transactions-settings-description",
        icon: () =>
            _icon(Icons.receipt_long_outlined, Icons.receipt_long_rounded),
        page: () => TransactionsSettingsPage(),
        settings: _transactions(),
      ),
      SettingsPageEntry(
        "language-and-formats",
        description: "language-and-formats-description",
        icon: () => _icon(Icons.language_outlined, Icons.language_rounded),
        page: () => LocalizationSettingsPage(),
        settings: _languageAndFormats(),
      ),
      SettingsPageEntry(
        "notifications",
        description: "notifications-settings-description",
        icon: () => navBarIconsData["notifications"]!.iconData,
        page: () => NotificationsPage(),
        isShown: (_) => notificationsGlobalEnabled,
        settings: _notifications(),
      ),
      SettingsPageEntry(
        "import-and-export",
        description: "import-and-export-description",
        icon: () => _icon(Icons.save_outlined, Icons.save_rounded),
        page: () => ImportExportSettingsPage(),
        settings: _importAndExport(),
      ),
      SettingsPageEntry(
        "gemini",
        description: "gemini-settings-description",
        words: "search-words-gemini",
        icon: () =>
            _icon(Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
        page: () => AiSettingsPage(),
        settings: _gemini(),
      ),
      SettingsPageEntry(
        "about-app",
        titleArgs: {"app": globalAppName},
        icon: () => navBarIconsData["about"]!.iconData,
        page: () => AboutPage(),
        settings: _about(),
      ),
    ];

/// Returns the pages under Tools & Extras, in their order. The Shadow Accounts
/// page has the settings of each of [externalAccounts], and the buttons that add a
/// source to one of them or another account. With several accounts, Add Source
/// asks for the account. [withSource] has the keys of the accounts that have a
/// source. The page of any other one leaves some settings out. The accounts have the
/// names of [wallets].
List<SettingsPageEntry> settingsTools({
  List<ExternalAccount> externalAccounts = const [],
  Set<String> withSource = const {},
  Map<String, TransactionWallet> wallets = const {},
}) =>
    [
      SettingsPageEntry(
        "bill-splitter",
        words: "search-words-bill-splitter",
        icon: () => _icon(Icons.summarize_outlined, Icons.summarize_rounded),
        page: () => BillSplitter(),
      ),
      SettingsPageEntry(
        "transaction-activity-log",
        words: "search-words-activity-log",
        icon: () => _icon(Icons.ballot_outlined, Icons.ballot_rounded),
        page: () => ActivityPage(),
      ),
      SettingsPageEntry(
        "external-accounts",
        description: "external-account-settings-description",
        words: "search-words-external-accounts",
        icon: () => _icon(
          Icons.account_balance_outlined,
          Icons.account_balance_rounded,
        ),
        page: () => ExternalAccountsPage(),
        settings: [
          for (ExternalAccount account in externalAccounts)
            SettingsPageEntry(
              "external-account",
              name: account.nameIn(wallets),
              otherName: institutionOf(account),
              isOneAccount: true,
              page: () => ExternalAccountPage(
                externalAccountPk: account.externalAccountPk,
              ),
              settings: [
                ..._externalAccount(
                    hasSource: withSource.contains(account.externalAccountPk)),
                if (externalAccounts.length == 1)
                  SettingsActionEntry(
                    "external-account-add-source",
                    words: "search-words-external-sources",
                    icon: () => _icon(Icons.add_outlined, Icons.add_rounded),
                    page: () => ExternalAccountPage(
                      externalAccountPk: account.externalAccountPk,
                      initialAccount: account,
                      addSource: true,
                    ),
                  ),
              ],
            ),
          if (externalAccounts.length > 1)
            SettingsTapEntry(
              "external-account-add-source",
              words: "search-words-external-sources",
              icon: () => _icon(Icons.add_outlined, Icons.add_rounded),
              onTap: (context) =>
                  addSourceToPickedAccount(context, externalAccounts),
            ),
          SettingsActionEntry(
            "balance-checks",
            words: "search-words-check-reminder",
            icon: () => _icon(
              Icons.account_balance_outlined,
              Icons.account_balance_rounded,
            ),
            page: () => const BalanceChecksPage(),
            isShown: (_) => externalAccounts.isNotEmpty,
          ),
          SettingsActionEntry(
            "external-account-link-action",
            words: "search-words-external-sources",
            icon: () => _icon(Icons.add_outlined, Icons.add_rounded),
            page: () => ExternalAccountsPage(addAccount: true),
            // Each Cashcaval account has at most one.
            isShown: (context) {
              Set<String> linked = {
                for (ExternalAccount account in externalAccounts)
                  account.walletFk,
              };
              return Provider.of<AllWallets>(context, listen: false)
                  .list
                  .any((wallet) => !linked.contains(wallet.walletPk));
            },
          ),
        ],
      ),
      SettingsPageEntry(
        "notification-templates",
        description: "notification-templates-description",
        words: "search-words-notification-templates",
        icon: () => _icon(
          Icons.notifications_active_outlined,
          Icons.notifications_active_rounded,
        ),
        page: () => const NotificationTemplatesPage(),
      ),
    ];

/// The tiles of the More page that open a page of the settings below. The search
/// finds them there, with the settings that they hold.
const Set<String> _tilesInSettings = {
  "morePageAboutApp",
  "morePageGoogleAccountLogin",
  "morePageNotifications",
  "morePageActivityLog",
  "morePageExternalAccounts",
  "morePageBillSplitter",
};

/// Other words for the tiles of the More page.
const Map<String, String> _tileWords = {
  "morePageAllSpending": "search-words-all-spending",
  "morePageFeedback": "search-words-feedback",
  "morePageFAQ": "search-words-faq",
  "morePageSubscriptions": "search-words-subscriptions",
  "morePageScheduledTransactions": "search-words-scheduled",
  "morePageGoals": "search-words-goals",
  "morePageLoans": "search-words-loans",
  "morePageAccountDetails": "search-words-accounts",
  "morePageTransactionSearch": "search-words-transaction-search",
};

/// Returns the More page's tiles that are not settings, in their default order.
/// The tiles that the user hid are among them, and the ones that the sidebar
/// takes the place of.
List<SettingsEntry> morePageTiles() => [
      for (String key in defaultMorePageOrder)
        // Transactions has no tile.
        if (key != "morePageTransactions" && !_tilesInSettings.contains(key))
          if (morePageEntryPage(key) == null)
            SettingsTapEntry(
              morePageEntryTitleKey(key),
              description: key == "morePageEditDeleteAndReorderData"
                  ? "edit-data-description"
                  : null,
              words: _tileWords[key],
              icon: () => morePageEntryIcon(key),
              onTap: (context) => openMorePageEntry(context, key),
            )
          else
            SettingsPageEntry(
              morePageEntryTitleKey(key),
              words: _tileWords[key],
              icon: () => morePageEntryIcon(key),
              page: () => morePageEntryPage(key)!,
              // With side navigation, the settings are on the More page.
              isShown: key == "morePageSettings"
                  ? (context) => getIsFullScreen(context) == false
                  : null,
            ),
    ];

/// Returns the settings that only the ⋮ menus of other pages have.
List<SettingsPageEntry> settingsOfOtherPages() => [
      SettingsSheetEntry(
        "transactions-page",
        icon: () => navBarIconsData["transactions"]!.iconData,
        page: () => TransactionsPageSettingsSheet(),
        settings: const [
          SettingsEntry.repeat("list-layout"),
          SettingsEntry.repeat("monthly-spending-summary"),
          SettingsEntry(
            "account-chips",
            description: "account-chips-description",
          ),
        ],
      ),
      SettingsSheetEntry(
        "calendar",
        icon: () =>
            _icon(Icons.calendar_month_outlined, Icons.calendar_month_rounded),
        page: () => CalendarSettingsSheet(),
        settings: const [
          SettingsEntry.repeat("first-weekday"),
          SettingsEntry("calendar-day-amount"),
          SettingsEntry(
            "monthly-totals",
            description: "calendar-monthly-totals-description",
          ),
        ],
      ),
    ];

List<SettingsEntry> _general() => [
      SettingsEntry(
        "biometric-lock",
        words: "search-words-lock",
        isShown: (_) => BiometricLockSetting.isShown(),
      ),
      SettingsEntry("private-mode", words: "search-words-private-mode"),
      SettingsEntry(
        "haptic-feedback",
        words: "search-words-haptics",
        settings: const [
          SettingsEntry("haptics-number-pad"),
          SettingsEntry("haptics-saving"),
          SettingsEntry("haptics-changing-tabs"),
          SettingsEntry("haptics-closing-pages"),
        ],
      ),
      SettingsPageEntry(
        "edit-home-page",
        words: "search-words-home-page",
        page: () => EditHomePage(),
        settings: _homePage(),
      ),
      SettingsEntry(
        "navigation-bar",
        words: "search-words-navigation-bar",
        isShown: (context) => getIsFullScreen(context) == false,
        settings: [
          SettingsEntry(
            "floating-navigation-bar",
            description: "floating-navigation-bar-description",
            isShown: (_) => getPlatform() != PlatformOS.isIOS,
          ),
          SettingsEntry(
            "navigation-bar-labels",
            description: "navigation-bar-labels-description",
            isShown: (_) => getPlatform() != PlatformOS.isIOS,
          ),
        ],
      ),
      SettingsEntry(
        "widget-theme",
        words: "search-words-widgets",
        headerKey: "widgets",
        isShown: (_) => WidgetSettings.isShown(),
        settings: const [
          SettingsEntry("theme", words: "search-words-widgets"),
          SettingsEntry("accent-color", words: "search-words-widgets"),
          SettingsEntry(
            "widget-background-opacity",
            words: "search-words-widgets",
          ),
        ],
      ),
      SettingsEntry(
        "budget-widget",
        words: "search-words-widgets",
        headerKey: "widgets",
        isShown: (_) => WidgetSettings.isShown(),
      ),
      SettingsEntry(
        "net-worth",
        description: "select-accounts-and-time-period",
        words: "search-words-widgets",
        headerKey: "widgets",
        isShown: (_) => WidgetSettings.isShown(),
      ),
      SettingsEntry(
        "income-expense-widget",
        description: "select-accounts-and-time-period",
        words: "search-words-widgets",
        headerKey: "widgets",
        isShown: (_) => WidgetSettings.isShown(),
      ),
      SettingsPageEntry(
        "accounts",
        words: "search-words-accounts",
        page: () => EditWalletsPage(),
        isMorePageTile: true,
      ),
      SettingsPageEntry("categories", page: () => EditCategoriesPage()),
      SettingsPageEntry(
        "titles",
        words: "search-words-titles",
        page: () => EditAssociatedTitlesPage(),
      ),
      SettingsPageEntry(
        "budgets",
        page: () => EditBudgetPage(),
        // The tile can open the list of budgets instead.
        isMorePageTile:
            morePageEntryPage("morePageBudgetDetails") is EditBudgetPage,
      ),
      SettingsPageEntry(
        "goals",
        page: () => EditObjectivesPage(objectiveType: ObjectiveType.goal),
      ),
      SettingsPageEntry(
        "loans",
        page: () => EditObjectivesPage(objectiveType: ObjectiveType.loan),
      ),
      SettingsPageEntry(
        "rename-rules-title",
        description: "rename-rules-settings-description",
        words: "search-words-rename-rules",
        page: () => RenameRulesPage(),
      ),
      SettingsPageEntry(
        "item-rename-rules-title",
        description: "item-rename-rules-settings-description",
        words: "search-words-item-rename-rules",
        page: () => ItemRenameRulesPage(),
      ),
      SettingsPageEntry(
        "tags",
        words: "search-words-tags",
        page: () => EditTagsPage(),
      ),
      SettingsPageEntry("people", page: () => EditPeoplePage()),
    ];

List<SettingsEntry> _homePage() => [
      const SettingsEntry(
        "homepage-banner",
        settings: [
          SettingsEntry(
            "overdue-banner-setting",
            description: "overdue-banner-setting-description",
          ),
          SettingsEntry(
            "balance-checks-banner-setting",
            description: "balance-checks-banner-setting-description",
          ),
          SettingsEntry(
            "extra-top-space",
            description: "extra-top-space-description",
          ),
          SettingsEntry("greeting-message"),
          SettingsEntry("username"),
        ],
      ),
      const SettingsEntry("accounts"),
      const SettingsEntry(
        "review-queue",
        settings: [
          SettingsEntry("home-review-queue-cards"),
          SettingsEntry("home-review-queue-hide-empty"),
          SettingsEntry("home-review-queue-open"),
        ],
      ),
      const SettingsEntry("pinned-transactions"),
      SettingsEntry(
        "accounts-list",
        settings: [
          SettingsEntry(
            "currency-total",
            description: "currency-total-description",
            isShown: EditHomePagePinnedWalletsPopup.showsCurrencyTotal,
          ),
          const SettingsEntry(
            "group-by-color",
            description: "group-by-color-description",
          ),
        ],
      ),
      const SettingsEntry("external-accounts"),
      const SettingsEntry(
        "budgets",
        settings: [
          SettingsEntry.repeat("animated-budget-background"),
          SettingsEntry.repeat("budget-total-type"),
        ],
      ),
      const SettingsEntry(
        "goals",
        settings: [SettingsEntry.repeat("goal-total-type")],
      ),
      const SettingsEntry("overdue-and-upcoming"),
      const SettingsEntry("loans"),
      const SettingsEntry(
        "long-term-loans",
        settings: [SettingsEntry.repeat("goal-total-type")],
      ),
      const SettingsEntry("income-and-expenses"),
      const SettingsEntry("net-worth"),
      const SettingsEntry("spending-graph"),
      const SettingsEntry("pie-chart"),
      const SettingsEntry("stacked-bar-graph"),
      const SettingsEntry(
        "heat-map",
        settings: [SettingsEntry.repeat("first-weekday")],
      ),
      const SettingsEntry(
        "transactions-list",
        settings: [
          SettingsEntry(
            "future-transaction-days",
            description: "future-transaction-days-description",
          ),
        ],
      ),
    ];

List<SettingsEntry> _themeAndStyle() => [
      SettingsEntry(
        "accent-color",
        description: "accent-color-description",
        words: "search-words-accent-color",
        settings: [
          SettingsEntry(
            "colorful-interface",
            words: "search-words-material-you",
            isShown: (_) => !MaterialYouSetting.isShown(),
          ),
          SettingsEntry(
            "use-system-color",
            words: "search-words-material-you",
            isShown: (_) => supportsSystemColor(),
          ),
        ],
      ),
      SettingsEntry(
        "material-you",
        description: "material-you-description",
        words: "search-words-material-you",
        isShown: (_) => MaterialYouSetting.isShown(),
      ),
      const SettingsEntry("theme-mode", words: "search-words-theme-mode"),
      const SettingsEntry("icon-style", words: "search-words-icon-style"),
      const SettingsEntry.repeat("list-layout"),
      const SettingsEntry(
        "net-total-style",
        description: "net-total-style-description",
      ),
      const SettingsEntry("progress-bar-style"),
      const SettingsEntry(
        "app-animations",
        description: "app-animations-description",
        words: "search-words-animations",
      ),
      const SettingsEntry("number-animation"),
      const SettingsEntry(
        "animated-budget-background",
        description: "animated-budget-background-description",
      ),
      SettingsEntry(
        "header-height",
        words: "search-words-header-height",
        isShown: HeaderHeightSetting.isShown,
      ),
      const SettingsEntry(
        "scroll-behavior",
        words: "search-words-scroll-behavior",
      ),
      const SettingsEntry(
        "left-handed-access",
        description: "left-handed-access-description",
        words: "search-words-left-handed",
        settings: [
          SettingsEntry(
            "main-action-button",
            description: "main-action-button-description",
          ),
          SettingsEntry(
            "flip-navigation-bar",
            description: "flip-navigation-bar-description",
          ),
        ],
      ),
      const SettingsEntry("font", words: "search-words-font"),
      const SettingsEntry(
        "increase-text-contrast",
        description: "increase-text-contrast-description",
        words: "search-words-text-contrast",
      ),
      const SettingsEntry("font-scale", words: "search-words-font-scale"),
    ];

List<SettingsEntry> _transactions() => [
      SettingsPageEntry(
        "add-transaction-steps",
        description: "add-transaction-steps-info",
        page: () => AddTransactionPromptsPage(),
        settings: [
          const SettingsEntry(
            "save-after-last-step",
            description: "save-after-last-step-description",
          ),
          for (PromptInfo prompt in transactionPrompts)
            SettingsEntry(
              prompt.labelKey,
              description: prompt.descriptionKey,
              settings: _promptOptions[prompt.key] ?? const [],
            ),
        ],
      ),
      SettingsEntry(
        "show-balance-transfer-tab",
        description: "show-balance-transfer-tab-description",
        isShown: ShowTransactionsBalanceTransferTabSettingToggle.isShown,
      ),
      const SettingsEntry(
        "attachment-button",
        description: "attachment-button-description",
      ),
      const SettingsEntry(
        "photo-compression",
        words: "search-words-photo-compression",
        settings: [
          SettingsEntry(
            "compress-by-default",
            description: "compress-by-default-description",
          ),
          SettingsEntry("photo-size", description: "photo-size-description"),
          SettingsEntry(
            "photo-format",
            description: "photo-format-description",
          ),
        ],
      ),
      const SettingsEntry("auto-add-titles"),
      SettingsEntry(
        "automation-apps",
        description: "automation-apps-description",
        words: "search-words-automation",
        isShown: (_) => automationReceiverSupported,
      ),
      const SettingsEntry(
        "auto-mark-transactions",
        description: "auto-mark-transactions-description",
        words: "search-words-auto-pay",
        settings: [
          SettingsEntry("pay-upcoming", description: "pay-upcoming-description"),
          SettingsEntry(
            "pay-repetitive",
            description: "pay-repetitive-description",
          ),
          SettingsEntry(
            "pay-subscriptions",
            description: "pay-subscriptions-description",
          ),
        ],
      ),
      const SettingsEntry("paid-date"),
      const SettingsEntry("check-paid-amount"),
      SettingsPageEntry(
        "manage-pins",
        page: () => PinnedTransactionsPage(),
        settings: const [
          SettingsEntry("pin-display"),
          SettingsEntry(
            "review-before-adding",
            description: "review-before-adding-description",
          ),
          SettingsEntry(
            "show-frequent-transactions",
            description: "show-frequent-transactions-description",
          ),
        ],
      ),
      SettingsEntry(
        "list-layout",
        description: "list-layout-description",
        words: "search-words-list-layout",
        settings: [
          const SettingsEntry("transaction-actions"),
          const SettingsEntry("date-banner-total"),
          const SettingsEntry(
            "account-label",
            description: "account-label-description",
          ),
          const SettingsEntry("tag-icons", description: "tag-icons-description"),
          SettingsEntry(
            "show-people",
            description: "show-people-description",
            isShown: (_) =>
                appStateSettings["transactionEntryLayoutType"] ==
                labelLineLayoutType,
          ),
          const SettingsEntry(
            "goal-progress",
            description: "goal-progress-description",
          ),
          const SettingsEntry(
            "subcategory-icon",
            description: "subcategory-icon-description",
          ),
          const SettingsEntry(
            "transaction-time",
            description: "transaction-time-description",
          ),
          const SettingsEntry(
            "expand-receipt-items",
            description: "expand-receipt-items-description",
          ),
          const SettingsEntry("balance-correction-transactions"),
          const SettingsEntry.repeat("number-format"),
        ],
      ),
      const SettingsEntry(
        "monthly-spending-summary",
        description: "monthly-spending-summary-description",
      ),
      const SettingsEntry(
        "count-with-purchase",
        description: "count-with-purchase-description",
        words: "search-words-refunds",
      ),
      const SettingsEntry("how-refunds-count", words: "search-words-refunds"),
      const SettingsEntry("budget-total-type"),
      const SettingsEntry("goal-total-type"),
    ];

/// The settings behind the ⋮ of a step on the Adding Steps page.
const Map<String, List<SettingsEntry>> _promptOptions = {
  promptTitle: [
    SettingsEntry("suggested-titles"),
    SettingsEntry(
      "ask-for-notes-with-title",
      description: "ask-for-notes-with-title-description",
    ),
    SettingsEntry(
      "date-time-button",
      description: "date-time-button-description",
    ),
  ],
  promptCategory: [
    SettingsEntry(
      "reorder-categories",
      description: "reorder-categories-description",
    ),
  ],
  promptAmount: [
    SettingsEntry.repeat("haptic-feedback"),
    SettingsEntry.repeat("automatic-decimal"),
    SettingsEntry.repeat("extra-zeros-button"),
  ],
  promptNote: [SettingsEntry.repeat("attachment-button")],
};

List<SettingsEntry> _languageAndFormats() => [
      const SettingsEntry("language", words: "search-words-language"),
      const SettingsEntry(
        "recognized-languages",
        words: "search-words-recognized-languages",
      ),
      SettingsPageEntry(
        "exchange-rates",
        words: "search-words-exchange-rates",
        page: () => ExchangeRatesPage(),
        onOpen: checkIfExchangeRateChangeBefore,
        onClosed: checkIfExchangeRateChangeAfter,
        settings: const [
          SettingsEntry("rates-by-date", description: "rates-by-date-switch"),
          SettingsEntry("add-custom-currency"),
          SettingsEntry("exchange-rates-api"),
        ],
      ),
      const SettingsEntry(
        "primary-currency",
        words: "search-words-primary-currency",
      ),
      const SettingsEntry("date-time-picker-style"),
      const SettingsEntry("clock-format", words: "search-words-clock-format"),
      const SettingsEntry("date-format"),
      const SettingsEntry("first-weekday", words: "search-words-first-weekday"),
      const SettingsEntry(
        "number-pad-format",
        words: "search-words-number-pad",
        settings: [
          SettingsEntry.repeat("haptic-feedback"),
          SettingsEntry(
            "automatic-decimal",
            description: "automatic-decimal-description",
          ),
          SettingsEntry("extra-zeros-button"),
        ],
      ),
      const SettingsEntry(
        "number-format",
        words: "search-words-number-format",
        settings: [
          SettingsEntry("short-number-format"),
          SettingsEntry("currency-label"),
          SettingsEntry("delimiter"),
          SettingsEntry("symbol"),
          SettingsEntry("decimal"),
        ],
      ),
      const SettingsEntry(
        "account-decimal-precision",
        description: "account-decimal-precision-description",
        words: "search-words-decimals",
      ),
      const SettingsEntry(
        "percentage-precision",
        words: "search-words-percentage",
      ),
    ];

List<SettingsEntry> _notifications() => [
      const SettingsEntry(
        "notifications-reminder",
        words: "search-words-reminder",
      ),
      SettingsEntry(
        "notifications-reminder-type",
        isShown: (_) => appStateSettings["notifications"] == true,
      ),
      SettingsEntry(
        "alert-time",
        isShown: (_) =>
            appStateSettings["notifications"] == true &&
            appStateSettings["notificationsReminderType"] !=
                ReminderNotificationType.DayFromOpen.index,
      ),
      const SettingsEntry(
        "upcoming-transactions",
        words: "search-words-upcoming",
      ),
      SettingsEntry(
        "balance-checks",
        words: "search-words-check-reminder",
        // The block needs a shadow account.
        isShown: (_) => lastBalanceDues(database)?.isNotEmpty ?? false,
      ),
      SettingsEntry(
        "balance-checks-time",
        isShown: (_) =>
            appStateSettings["notificationsBalanceChecks"] == true &&
            (lastBalanceDues(database)?.isNotEmpty ?? false),
      ),
    ];

List<SettingsEntry> _importAndExport() => [
      const SettingsEntry("export-csv", words: "search-words-csv"),
      const SettingsEntry("import-csv", words: "search-words-csv"),
      const SettingsEntry("import-google-sheet", words: "search-words-csv"),
      const SettingsEntry("export-data-file", words: "search-words-data-file"),
      const SettingsEntry(
        "export-to-cashew",
        description: "export-to-cashew-subtitle",
      ),
      const SettingsEntry(
        "import-data-file",
        description: "import-data-file-description",
        words: "search-words-data-file",
      ),
      SettingsEntry(
        "cashew-attachments",
        description: "cashew-attachments-description",
        isShown: (_) => canPickDriveFiles,
      ),
      SettingsEntry(
        "data-recovery",
        description: "data-recovery-description",
        words: "search-words-data-recovery",
        isShown: (_) => !kIsWeb,
        settings: [
          const SettingsEntry("automatic-local-backups"),
          SettingsEntry(
            "backup-frequency",
            description: "number-of-days",
            isShown: (_) => appStateSettings["autoBackupsLocalBackup"] == true,
          ),
          const SettingsEntry("backup-limit"),
        ],
      ),
      // Without a storage, or signed out of Google Drive, the page lists the storages to pick from.
      if (!isStorageReady)
        SettingsPageEntry(
          "sync-and-backup",
          words: "search-words-google-drive",
          page: () => AccountsPage(),
        )
      else
        SettingsPageEntry(
          "google-drive",
          name: storageConnection!.label,
          words: "search-words-google-drive",
          page: () => AccountsPage(),
          settings: [
          SettingsEntry(
            getPlatform() == PlatformOS.isIOS ? "devices" : "sync",
            settings: const [
              SettingsEntry("sync-data", description: "sync-data-description"),
              SettingsEntry("sync-every-change"),
            ],
          ),
          const SettingsEntry(
            "backups",
            settings: [
              SettingsEntry(
                "auto-backups",
                description: "auto-backups-tiers-description",
              ),
            ],
          ),
        ],
      ),
      const SettingsEntry("export-for-external-tools"),
    ];

List<SettingsEntry> _gemini() => [
      for (AiFeature feature in AiFeature.values)
        SettingsEntry(feature.titleKey, description: feature.descriptionKey),
      SettingsPageEntry(
        "category-requests",
        description: "category-requests-description",
        page: () => const CategoryRequestsPage(),
      ),
      SettingsPageEntry(
        "errors",
        words: "search-words-ai-errors",
        page: () => const AiErrorsPage(),
      ),
      for (AiProvider provider in AiProvider.values)
        SettingsPageEntry(
          "ai-provider",
          name: provider.label,
          words: "search-words-ai-provider",
          page: () => AiProviderPage(provider: provider),
          settings: [
            const SettingsEntry("gemini-api-key"),
            if (provider == AiProvider.openRouter)
              const SettingsEntry("ai-allow-training", description: "ai-allow-training-description"),
          ],
        ),
      const SettingsEntry("ai-text-model"),
      const SettingsEntry(
        "gemini-decision-model",
        description: "gemini-decision-model-subtitle",
      ),
      SettingsPageEntry(
        "gemini-prompts",
        description: "gemini-prompts-description",
        page: () => AiPromptsPage(),
        settings: [
          for (BuiltInAiPrompt prompt in builtInAiPrompts)
            SettingsPageEntry(
              prompt.titleKey,
              description: prompt.descriptionKey,
              page: () => AiPromptPage(purpose: prompt.purpose),
            ),
        ],
      ),
      const SettingsEntry("attach-receipt-photos"),
      const SettingsEntry("gemini-consent", words: "search-words-consent"),
    ];

List<SettingsEntry> _about() => [
      SettingsEntry("app-is-open-source", titleArgs: {"app": globalAppName}),
      const SettingsEntry("guide-and-faq", isMorePageTile: true),
      const SettingsEntry(
        "feedback",
        words: "search-words-feedback",
        isMorePageTile: true,
      ),
      const SettingsEntry("changelog", words: "search-words-changelog"),
      const SettingsEntry("view-app-intro"),
      const SettingsEntry("privacy-policy"),
      const SettingsEntry("view-licenses-and-legalese"),
      const SettingsEntry("debug-logging", words: "search-words-logging"),
    ];

List<SettingsEntry> _externalAccount({required bool hasSource}) => [
      const SettingsEntry("external-account-institution"),
      const SettingsEntry("clean-slate"),
      const SettingsEntry("check-reminder", words: "search-words-check-reminder"),
      if (hasSource)
        const SettingsEntry(
          "external-account-posting-delay",
          words: "search-words-posting-delay",
        ),
      const SettingsEntry("balance-shown-row"),
      if (hasSource)
        const SettingsEntry(
          "balance-history",
          description: "balance-history-description",
        ),
      if (hasSource) const SettingsEntry("rename-rules-row-title"),
      // The button that adds a source is an entry of its own.
      if (!hasSource) const SettingsEntry.repeat("external-account-add-source"),
      const SettingsEntry(
        "external-account-unlink",
        description: "external-account-unlink-description",
      ),
    ];
