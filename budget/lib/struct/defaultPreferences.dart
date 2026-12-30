import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/homePage/homePageLineGraph.dart';
import 'package:budget/struct/addTransactionPrompts.dart';
import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/cashewAttachments.dart';
import 'package:budget/struct/cashewSupport.dart';
import 'package:budget/struct/morePageEntries.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/slateHints.dart';
import 'package:budget/struct/fonts.dart';
import 'package:budget/struct/ai/aiPrompts.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/styleSettings.dart';
import 'package:budget/widgets/notificationsSettings.dart';
import 'package:budget/widgets/periodCyclePicker.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// default settings, defaultSettings, initial settings
Future<Map<String, dynamic>> getDefaultPreferences() async {
  return {
    "databaseJustImported": false,
    "backupLimit": 20,
    "backupSync": true,
    "syncEveryChange": kIsWeb,
    "devicesHaveBeenSynced": 1,
    "numBackups": 1,
    "theme": "system", //system, light, dark
    "use24HourFormat": "system", //system, 12-hour, 24-hour
    "numberCountUpAnimation": true,
    "appAnimations": AppAnimations.all.index,
    "showFAQAndHelpLink": true,
    "showExtraInfoText": true,
    "selectedWalletPk": "0",
    "selectedSubscriptionType": 0,
    "accentColor": toHexString(defaultAccentColor),
    "accentSystemColor": await systemColorByDefault(),
    "widgetOpacity": 1,
    "widgetTheme": "system", //system, light, dark
    // Home-screen widgets follow the app's accent unless this is false; then widgetAccentColor.
    "widgetAppColor": true,
    "widgetAccentColor": null,
    // The budget a budget widget shows when it has none of its own.
    "widgetBudgetPk": null,
    // Read only to migrate older settings into transactionEntryLayoutType.
    "nonCompactTransactions": false,
    // Transaction rows (Cashew's key): 0 is compact, 1 adds a note line. Cashcaval's own 2 is compact
    // with a second chip line for tags and people. 7.1.1 and older draw it as 0.
    "transactionEntryLayoutType": 0,
    // 0 marks typed transactions with an action button beside the category
    // icon. 1 expands a row on tap to show its actions.
    "transactionActionType": 0,
    // More page entries (Cashew's keys): the order holds every entry, and
    // each entry's own key shows or hides it.
    "morePageOrder": defaultMorePageOrder,
    for (String key in defaultMorePageOrder)
      if (key != "morePageSettings")
        key: !hiddenByDefaultMorePageEntries.contains(key),
    morePageDefaultsSetting: morePageDefaultsVersion,
    "tabBarLabels": true,
    // Cashew's key. On, the Android navigation bar floats as a card and lists
    // scroll under it.
    "androidFloatingTabBar": false,
    "transactionEntryShowTime": true,
    "transactionEntryShowTagIcon": true,
    // Shows the @people chips of a transaction in lists, in layout 2.
    "transactionEntryShowPeople": true,
    "transactionEntryShowObjectivePercentage": true,
    "useSubcategoryIcon": false,
    "fadeTransactionNameOverflows":
        false, //still in testing, overflow transaction titles use fade instead of "..."
    "circularProgressRotation":
        false, // still in testing, offsets the circular progress to align with pie chart sections
    "forceFullDarkBackground": false,
    // FullScreen is added if the section has its own preference when full screen (double column)
    "futureTransactionDaysHomePage": 4,
    "homePageTransactionsListIncomeAndExpenseOnly": true,
    "showWalletSwitcher": true,
    "showWalletSwitcherFullScreen": true,
    "showExternalAccounts": true,
    "showExternalAccountsFullScreen": true,
    // The review queue takes the place Pinned Transactions had among the
    // default sections. While nothing waits for review it links to the
    // Shadow Accounts list.
    "showReviewQueue": true,
    "showReviewQueueFullScreen": true,
    // The suggestions under the summary of the review queue: 0, 1 or 3.
    "homeReviewQueueCards": 1,
    "homeReviewQueueHideEmpty": false,
    // The order of the cards of the Shadow Accounts: a name of ExternalAccountsOrder.
    "externalAccountsOrder": "issues",
    "showPinnedTransactions": false,
    "showPinnedTransactionsFullScreen": false,
    "showWalletList": false,
    "showWalletListFullScreen": false,
    "showPinnedBudgets": true,
    "showPinnedBudgetsFullScreen": true,
    "showObjectives": false,
    "showObjectivesFullScreen": true,
    "showAllSpendingSummary": false,
    "showAllSpendingSummaryFullScreen": false,
    "showNetWorth": false,
    "showNetWorthFullScreen": false,
    "showOverdueUpcoming": false,
    "showOverdueUpcomingFullScreen": true,
    "showObjectiveLoans": false,
    "showObjectiveLoansFullScreen": true,
    "showCreditDebt": false,
    "showCreditDebtFullScreen": true,
    "showSpendingGraph": true,
    "showSpendingGraphFullScreen": true,
    "showPieChart": true,
    "showPieChartFullScreen": true,
    "showStackedBarGraph": false,
    "showStackedBarGraphFullScreen": false,
    "stackedBarGraphAllWallets": true,
    "stackedBarGraphIncomeAndExpenseOnly": false,
    "showHeatMap": true,
    "showHeatMapFullScreen": true,
    "showTransactionsList": true,
    "showTransactionsListFullScreen": true,
    "showUsernameWelcomeBanner": true,
    "showUsernameWelcomeBannerFullScreen": true,
    "enableGreetingMessage": false,
    // Cashew 6.x name, so the setting carries over from imported backups.
    "showOverdueTransactionsWarning": true,
    // The banner that counts the shadow accounts whose balance is due to be checked.
    "showBalanceChecksBanner": true,
    "homePageOrder": [
      "wallets",
      "externalAccounts",
      "reviewQueue",
      "pinnedTransactions",
      "walletsList",
      "budgets",
      "objectives",
      "allSpendingSummary",
      "netWorth",
      "overdueUpcoming",
      "creditDebts",
      "objectiveLoans",
      "spendingGraph",
      "pieChart",
      "stackedBarGraph",
      "heatMap",
      "transactionsList",
    ],
    "homePageOrderFullScreen": [
      "wallets",
      "externalAccounts",
      "walletsList",
      "budgets",
      "ORDER:LEFT",
      "objectives",
      "allSpendingSummary",
      "netWorth",
      "overdueUpcoming",
      "creditDebts",
      "objectiveLoans",
      "spendingGraph",
      "pieChart",
      "stackedBarGraph",
      "heatMap",
      "ORDER:RIGHT",
      "reviewQueue",
      "pinnedTransactions",
      "transactionsList",
    ],
    // Values for customNavBarShortcuts are the keys of navBarIconsData
    "customNavBarShortcut0": "home",
    "customNavBarShortcut1": "transactions",
    "customNavBarShortcut2": "budgets",
    "showTotalSpentForBudget": false,
    "showTotalSpentForObjective": true,
    // Limit Total Type: category limits show the amount spent (true) or the
    // amount left (false). Cashew's key.
    "showTotalSpentForCategoryLimits": true,
    "showCumulativeSpending": true,
    "removeZeroTransactionEntries": true,
    "ignorePastAmountSpent": false,
    "askForTransactionTitle": true,
    "askForTransactionNoteWithTitle": false,
    // The steps asked for when a transaction is added (Cashew's keys): the
    // order holds every step, and each step's own key turns it on.
    "addTransactionOrder": defaultAddTransactionOrder,
    "askForTransactionCategory": true,
    "askForTransactionAmount": true,
    "askForTransactionDate": false,
    "askForTransactionTime": false,
    "askForTransactionNoteSeparate": false,
    "askForTransactionAccount": false,
    "askForTransactionBudget": false,
    "askForTransactionGoal": false,
    "askForTransactionLoan": false,
    "askForOptionalParams": false,
    "addTransactionAfterPrompts": false,
    "askForDateTimeWithTitle": true,
    // 0 shows one title suggestion, 1 shows up to three (Cashew's key).
    "initialPromptRecommendedTitles": 0,
    "askForDateTimeWithNoteSeparate": true,
    "automaticallyPayUpcoming": true,
    "automaticallyPayRepetitive": true,
    "automaticallyPaySubscriptions": true,
    "markAsPaidOnOriginalDay": false,
    // 0 = never, 1 = when the amount is 0, 2 = always (Cashew's key and values)
    "confirmUpcomingAmount": 1,
    // Pinned transactions, with Cashew's key names. The keys are transactionPks
    // in the order shown. The display type follows PinnedTransactionsDisplay.
    "pinnedTransactionPks": [],
    "pinnedTransactionsDisplayType": 0,
    "pinnedTransactionsEditBeforeAdding": true,
    "pinnedTransactionsShowFrequent": true,
    "batterySaver": false,
    "username": "",
    "hasOnboarded": false,
    "restrictAmountOfInitiallyLoadedTransactions": false,
    "autoAddAssociatedTitles": true,
    "AutoTransactions-canReadEmails": false,
    // Automation Apps (Android): whether the exported UriReceiver accepts links
    // from other apps. A device setting; restores and sync keep this device's.
    "allowAutomationBroadcasts": false,
    // Net Total Style (Cashew's key), a NetTotalStyle index. Older settings
    // get it from netTotalsColorful and accountColorfulAmountsWithArrows.
    "amountTotalsStyle": NetTotalStyle.colorful.index,
    // Progress Bar Style (Cashew's key), a ProgressBarStyle index.
    "linearProgressBarStyle": ProgressBarStyle.simple.index,
    "EmailAutoTransactions-amountOfEmails": 10,
    "autoBackups": true,
    // Cashew's key. Cashcaval backs up once a day and keeps the key for round trips.
    "autoBackupsFrequency": 3, //in days
    // How the last cloud backup went: its error, and whether signing in again would fix it.
    "lastCloudBackupError": "",
    "cloudBackupNeedsSignIn": false,
    // Whether a launch found no Google account or no Drive grant. It stops the silent attempts until
    // the user signs in again. A launch where Google answers with an error only adds to the count,
    // and several of them in a row set it too. The profile is what the account page shows meanwhile.
    "googleSignInNeeded": false,
    "googleSignInFailedLaunches": 0,
    "googleDisplayName": "",
    "googlePhotoUrl": "",
    // Local "Data Recovery" backups, with Cashew 6.x's key names
    "autoBackupsLocalBackup": true,
    "autoBackupsFrequencyLocalBackup": 1, //in days
    "backupLimitLocalBackup": 7,
    "lastAutoLocalBackup": "",
    "lastManualLocalBackup": "",
    "hasSignedIn": false,
    "lastBackup": DateTime.now().subtract(Duration(days: 1)).toString(),
    "lastLoginVersion": "",
    "numLogins": 0,
    "enableGoogleLoginFlyIn": false,
    // The dialogs that ask to support Cashew and thank those who do (struct/cashewSupport.dart)
    cashewSupporterSetting: false,
    cashewThanksShownSetting: false,
    cashewSupportLastShownSetting: "",
    // The offer of access to Cashew's attachments after a Cashew import (struct/cashewAttachments.dart)
    cashewAttachmentsOfferSetting: false,
    "canShowBackupReminderPopup": true,
    "canShowTransactionActionButtonTip": true,
    "forceAutoLogin": false,
    "allSpendingPageTip": true,
    "notifications": true,
    "notificationHour": 20,
    "notificationMinute": 0,
    "notificationsUpcomingTransactions": true,
    // The reminders of the balance checks, and their time of day.
    "notificationsBalanceChecks": true,
    "balanceChecksNotificationHour": 10,
    "balanceChecksNotificationMinute": 0,
    "notificationsReminderType": ReminderNotificationType.IfAppNotOpened.index,
    "appOpenedHour": DateTime.now().hour,
    "appOpenedMinute": DateTime.now().minute,
    "materialYou": supportsSystemColor(),
    "colorTintCategoryIcon": false,
    "sendTransactionsToServerQueue": {},
    "currentUserEmail": "",
    "usersNicknames": {},
    "requireAuth": false,
    // The Biometric Lock mode (Cashew's key), a BiometricLockMode index.
    // requireAuth still decides whether the lock is on.
    "authType": 0,
    "cachedCurrencyExchange": {},
    "customCurrencies": [],
    "lineGraphReferenceBudgetPk": null,
    // Budget shows the budget line graph. Any other value shows all transactions over the LineGraph
    // period and accounts; Cashew stores 0 for that.
    "lineGraphDisplayType": LineGraphDisplay.Default30Days.index,
    // Read only by migrateLineGraphPreferences.
    "lineGraphStartDate": DateTime.now().toString(),
    "lineGraphAllWallets": true,
    "pieChartTotal": "outgoing", // "outgoing", "incoming"
    "pieChartIncomeAndExpenseOnly": true,
    "pieChartAllWallets": true,
    "netWorthAllWallets": true,
    "walletsListCurrencyBreakdown": false,
    "walletsListGroupByColor": false,
    "animatedBudgetBackground": true,
    // The heatmap counts loans while this is false (Cashew's key).
    "heatmapIncomeAndExpenseOnly": false,
    "allSpendingSummaryAllWallets": true,
    "showPastSpendingTrajectory": false,
    "lastSynced": null,
    // Set on sign-in: the next sync restores the settings in the newest file of another device.
    "shouldSyncSettings": false,
    "font": defaultFontSetting,
    "forceSmallHeader": false,
    // Scroll Behavior (Cashew's key): "default", "simple", "stretch" or
    // "bounce".
    "scrollBehavior": "default",
    // Left-Handed Access (Cashew's keys). Either navigation bar key mirrors
    // the bar; the switch writes both.
    "leftHandedFAB": false,
    "leftHandedNavbar": false,
    "leftHandedTabBar": false,
    // Text size factor (Cashew's key).
    "fontScale": 1.0,
    "animationSpeed": 1.0,
    "logging": false,
    "sharedBudgets": false,
    "emailScanning": false,
    "emailScanningPullToRefresh": false,
    "incognitoKeyboard": false,
    // the key is the budgetPk (in String!)
    // Should be of type Map<String, List<String>>
    "watchedCategoriesOnBudget": {},
    "showCompressedViewBudgetGraph": false,
    "showAllSubcategories": true,
    "expandAllCategoriesWithSpendingLimits": false,
    // Should be of type Map<String, double>
    "customCurrencyAmounts": {},
    // Converts flows at the rate of the day they count on, and budgets in their own currency.
    "exchangeRatesByDate": true,
    // Whether the introduction to clean slates was read, and the external accounts whose review queues
    // suggest none any more, by key.
    slateIntroSeenSetting: false,
    slateHintHiddenSetting: [],
    // Set when the one-time card that explains rates by date is dismissed.
    "exchangeRatesByDateExplained": false,
    // Gemini, with the user's own key (kept in the secret store, not here). The IDs of the text model and
    // the decision model, empty for defaultGeminiModel and defaultDecisionModel; consent per kind of use
    // as {purpose: ISO date}; the kinds whose requests skip the Ask AI sheet; the user's own system
    // prompts as {purpose: prompt}, empty for the built-in ones; the AI features that the user turned
    // on or off as {name: on}. Consent, the skipped sheets and the features are device settings.
    geminiModelSetting: "",
    geminiDecisionModelSetting: "",
    geminiConsentSetting: {},
    geminiSheetSkippedSetting: [],
    openRouterAllowTrainingSetting: false,
    geminiPromptsSetting: {},
    aiFeaturesSetting: {},
    // Receipt scan: the review's "Every line" or "By category", discounts merged into the line above,
    // and sharing category names with Gemini each keep the user's last choice. "Attach the photo"
    // starts each scan from receiptScanAttachPhoto, which the AI settings change.
    "receiptScanDetail": "lines",
    "receiptScanMergeDiscounts": true,
    "receiptScanAttachPhoto": true,
    "receiptScanShareCategories": true,
    // How the review places a discount on the whole receipt: "lines" or "categories".
    "receiptScanReceiptDiscounts": "lines",
    // Linked transactions: a refund, cashback or reimbursement counts in budgets and the Summary on
    // its purchase's date and side, as less spending.
    "linkedCountWithOriginal": true,
    // Set once this device created the Deposits category.
    "depositsCategoryCreated": false,
    // External accounts: the account that holds what friends owe the user and what the user owes
    // them. Settle-ups are transfers with it. Null until the review queue first needs it.
    "pendingReimbursementsWalletPk": null,
    "iOSEmulate": false,
    "iOSAnimatedGoo": false,
    "expandedNavigationSidebar": true,
    "locale": "System", // the locale code or "System"
    // The languages that app scans and statements read dates in. Null lets Cashcaval guess them
    // (recognizedLanguages.dart).
    "recognizedLanguages": null,
    "firstDayOfWeek": -1, // -1: Locale/System, 0: Sunday, 1: Monday,
    // Date & Time Picker Style (Cashew's keys): a DatePickerStyle and a
    // TimePickerStyle index.
    "datePickerType": 0,
    "timePickerType": 0,
    // Date Format (Cashew's keys): a DateFormatStyle name and a DateOrder
    // index.
    "dateFormat": "full",
    "dateOrder": 0,
    // The number pad places the decimal point by itself (Cashew's key).
    "autoDecimals": false,
    "disableShadows": false,
    "showBillSplitterShortcut": false,
    "showTransactionPk": false,
    "showMethodAdded": false,
    "showBackupLimit": false,
    "outlinedIcons": false,
    "previewDemo": false,
    "showAccountLabelTagInTransactionEntry": true,
    "showTransactionsMonthlySpendingSummary": true,
    "showTransactionsBalanceTransferTab": true,
    "hideAddAttachmentButton": false,
    // Photo attachments: whether each upload's Compress box starts ticked, the longest the shorter
    // side may be, and "avif" or "jpeg" (struct/attachmentCompression.dart).
    attachmentCompressSetting: true,
    attachmentCompressMaxSideSetting: defaultAttachmentCompressMaxSide,
    attachmentCompressFormatSetting: "avif",
    // Shows both legs of a transfer as one entry (Cashew's key)
    "balanceTransferGroupTransfers": true,
    "balanceTransferAmountColor": "green-or-red", // "green-or-red", "no-color"
    // Shows the items of composite transactions under their header in lists
    "compositeItemsExpanded": false,
    //Show all categories or only income/expense
    "showAllCategoriesWhenSelecting": true,
    // Search filters strings
    "searchTransactionsSetFiltersString": null,
    "allSpendingSetFiltersString": null,
    "transactionsListPageSetFiltersString": null,
    // The Calendar page's filters (Cashew's key)
    "calendarPageSetFiltersString": null,
    // The Calendar's cell amounts, a CalendarDayTotalType index (Cashew's key)
    "calendarDayTotalType": 1,
    // The Calendar's cash flow banner: 2 shows it, 0 hides it (Cashew's key)
    "calendarMonthlySpendingSummary": 2,
    // Shows account chips under the month tabs of the Transactions page (Cashew's key)
    "pinAccountFilters": true,
    // The Transactions page's order, written by TransactionSort.encode
    "transactionsListPageSort": "dateCreated:desc",
    // The orders of "Link Bank Rows" and of "Link to Existing", written by PickerSort.encode
    "bankRowPickerSort": "bestMatch:desc",
    "entryPickerSort": "bestMatch:desc",
    "linkPickerSort": "bestMatch:desc",
    // The budget pages' order, written by TransactionSort.encode
    "budgetTransactionsSort": "dateCreated:desc",
    "increaseTextContrast": false,
    "customNumberFormat": false,
    "numberFormatDelimiter": ",",
    "numberFormatDecimal": ".",
    "numberFormatCurrencyFirst": true,
    // Whether amounts show the code of their currency in place of its symbol
    "numberFormatCurrencyCode": false,
    "shortNumberFormat": null, //null, compact
    "netAllSpendingTotal": false,
    // Shows the Total and Average rows on the Summary page's History tab (Cashew's key)
    "allSpendingAverageHistoryStats": true,
    "netSpendingDayTotal": false,
    "extraZerosButton": null, //will be null, 00 or 000
    "numberPadFormat": NumberPadFormat.format123.index,
    "numberPadHapticFeedback": false,
    "savingHapticFeedback": false,
    "closeNavigationHapticFeedback": false,
    "tabNavigationHapticFeedback": false,
    "percentagePrecision": 0, //number of decimals to round percentages to
    "allSpendingLastPage": 0, //index of the last tab on the all spending page
    "loansLastPage": 0, //index of the last tab on the loans page
    // The Long Term tab's order (Cashew's key), written by LoanSort.encode;
    // null for the default order
    "creditDebtPageSortFiltersString": null,
    // "loansUseDifferenceInsteadOfTotalGoal": false,
    // "loansHideDate": false,
    "longTermLoansDifferenceFeature": false,
    // *********************************************************** //
    // For showing information within a certain cycle for all spending wallet details page
    // cycleSettingsExtension = ""
    "selectedPeriodCycleType": CycleType.allTime.index,
    "cyclePeriodLength": 1,
    "cycleReoccurrence": BudgetReoccurence.monthly.index,
    "cycleStartDate": DateTime.now().firstDayOfMonth().toString(),
    "customPeriodStartDate": DateTime.now().firstDayOfMonth().toString(),
    "customPeriodEndDate": null,
    "customPeriodPastDays": 30,
    // For showing information within a certain cycle for pie chart
    // cycleSettingsExtension = "PieChart"
    "selectedPeriodCycleTypePieChart": CycleType.allTime.index,
    "cyclePeriodLengthPieChart": 1,
    "cycleReoccurrencePieChart": BudgetReoccurence.monthly.index,
    "cycleStartDatePieChart": DateTime.now().firstDayOfMonth().toString(),
    "customPeriodStartDatePieChart":
        DateTime.now().firstDayOfMonth().toString(),
    "customPeriodEndDatePieChart": null,
    "customPeriodPastDaysPieChart": 30,
    // For showing information within a certain cycle for the stacked bar graph
    // cycleSettingsExtension = "StackedBarGraph"
    "selectedPeriodCycleTypeStackedBarGraph": CycleType.allTime.index,
    "cyclePeriodLengthStackedBarGraph": 1,
    "cycleReoccurrenceStackedBarGraph": BudgetReoccurence.monthly.index,
    "cycleStartDateStackedBarGraph": DateTime.now().firstDayOfMonth().toString(),
    "customPeriodStartDateStackedBarGraph":
        DateTime.now().firstDayOfMonth().toString(),
    "customPeriodEndDateStackedBarGraph": null,
    "customPeriodPastDaysStackedBarGraph": 30,
    // For showing information within a certain cycle for net worth
    // cycleSettingsExtension = "NetWorth"
    "selectedPeriodCycleTypeNetWorth": CycleType.allTime.index,
    "cyclePeriodLengthNetWorth": 1,
    "cycleReoccurrenceNetWorth": BudgetReoccurence.monthly.index,
    "cycleStartDateNetWorth": DateTime.now().firstDayOfMonth().toString(),
    "customPeriodStartDateNetWorth":
        DateTime.now().firstDayOfMonth().toString(),
    "customPeriodEndDateNetWorth": null,
    "customPeriodPastDaysNetWorth": 30,
    // For showing information within a certain cycle for income and expenses (allSpendingSummary)
    // cycleSettingsExtension = "AllSpendingSummary"
    "selectedPeriodCycleTypeAllSpendingSummary": CycleType.allTime.index,
    "cyclePeriodLengthAllSpendingSummary": 1,
    "cycleReoccurrenceAllSpendingSummary": BudgetReoccurence.monthly.index,
    "cycleStartDateAllSpendingSummary":
        DateTime.now().firstDayOfMonth().toString(),
    "customPeriodStartDateAllSpendingSummary":
        DateTime.now().firstDayOfMonth().toString(),
    "customPeriodEndDateAllSpendingSummary": null,
    "customPeriodPastDaysAllSpendingSummary": 30,
    // For showing information within a certain cycle for overdue and upcoming (overdueUpcoming)
    // cycleSettingsExtension = "OverdueUpcoming"
    "selectedPeriodCycleTypeOverdueUpcoming": CycleType.allTime.index,
    "cyclePeriodLengthOverdueUpcoming": 1,
    "cycleReoccurrenceOverdueUpcoming": BudgetReoccurence.monthly.index,
    "cycleStartDateOverdueUpcoming":
        DateTime.now().firstDayOfMonth().toString(),
    "customPeriodStartDateOverdueUpcoming":
        DateTime.now().firstDayOfMonth().toString(),
    "customPeriodEndDateOverdueUpcoming": null,
    "customPeriodPastDaysOverdueUpcoming": 30,
    // The pastDays type stands for the next N days here (see futureDaysCycleSettingsExtensions).
    "customPeriodNextDaysOverdueUpcoming": 30,
    // For showing information within a certain cycle for credits and debts (loans) (creditDebts)
    // cycleSettingsExtension = "CreditDebts"
    "selectedPeriodCycleTypeCreditDebts": CycleType.allTime.index,
    "cyclePeriodLengthCreditDebts": 1,
    "cycleReoccurrenceCreditDebts": BudgetReoccurence.monthly.index,
    "cycleStartDateCreditDebts": DateTime.now().firstDayOfMonth().toString(),
    "customPeriodStartDateCreditDebts":
        DateTime.now().firstDayOfMonth().toString(),
    "customPeriodEndDateCreditDebts": null,
    "customPeriodPastDaysCreditDebts": 30,
    // For the period of the home line graph, when it shows all transactions
    // cycleSettingsExtension = "LineGraph"
    "selectedPeriodCycleTypeLineGraph": CycleType.allTime.index,
    "cyclePeriodLengthLineGraph": 1,
    "cycleReoccurrenceLineGraph": BudgetReoccurence.monthly.index,
    "cycleStartDateLineGraph": DateTime.now().firstDayOfMonth().toString(),
    "customPeriodStartDateLineGraph":
        DateTime.now().firstDayOfMonth().toString(),
    "customPeriodEndDateLineGraph": null,
    "customPeriodPastDaysLineGraph": 30,
    // // For showing information within a certain cycle for wallets homepage section
    // // cycleSettingsExtension = "Wallets"
    // "selectedPeriodCycleTypeWallets": CycleType.allTime.index,
    // "cyclePeriodLengthWallets": 1,
    // "cycleReoccurrenceWallets": BudgetReoccurence.monthly.index,
    // "cycleStartDateWallets":
    //     DateTime.now().firstDayOfMonth().toString(),
    // "customPeriodStartDateWallets":
    //     DateTime.now().firstDayOfMonth().toString(),
    // "customPeriodEndDateWallets": null,
    // "customPeriodPastDaysWallets": 30,
    // // For showing information within a certain cycle for walletsList homepage section
    // // cycleSettingsExtension = "WalletsList"
    // "selectedPeriodCycleTypeWalletsList": CycleType.allTime.index,
    // "cyclePeriodLengthWalletsList": 1,
    // "cycleReoccurrenceWalletsList": BudgetReoccurence.monthly.index,
    // "cycleStartDateWalletsList":
    //     DateTime.now().firstDayOfMonth().toString(),
    // "customPeriodStartDateWalletsList":
    //     DateTime.now().firstDayOfMonth().toString(),
    // "customPeriodEndDateWalletsList": null,
    // "customPeriodPastDaysWalletsList": 30,
    // *********************************************************** //
    //
    // Web app asks to login every time on launch setting, on by default - still testing
    // because Safari blocks popups when webpage loads? so there is no point!
    // The last synced button is there though!
    // "webForceLoginPopupOnLaunch": true,
    //

    // This key is used as a migration
    // "migratedSetLongTermLoansAmountTo0": false,
  };
}

enum AppAnimations { all, minimal, disabled }

Future attemptToMigrateSetLongTermLoansAmountTo0() async {
  try {
    if (appStateSettings["hasOnboarded"] == true &&
        appStateSettings["migratedSetLongTermLoansAmountTo0"] != true) {
      print("Migrating setting long term loans amounts to 0");
      appStateSettings["migratedSetLongTermLoansAmountTo0"] = true;
      List<Objective> objectivesInserting = [];
      List<Objective> allObjectives =
          await database.getAllObjectives(objectiveType: ObjectiveType.loan);
      for (Objective objective in allObjectives) {
        objectivesInserting.add(objective.copyWith(
            amount: 0, dateTimeModified: Value(DateTime.now())));
      }
      await database.updateBatchObjectivesOnly(objectivesInserting);
    }
  } catch (e) {
    print(
        "Error migrating setting long term loans amounts to 0 " + e.toString());
  }
}

attemptToMigrateCustomNumberFormattingSettings() {
  try {
    if (appStateSettings["numberFormatLocale"] != null) {
      if (appStateSettings["numberFormatLocale"] == "en") {
        appStateSettings["numberFormatDelimiter"] = ",";
        appStateSettings["numberFormatDecimal"] = ".";
        appStateSettings["numberFormatCurrencyFirst"] = true;
      } else if (appStateSettings["numberFormatLocale"] == "tr") {
        appStateSettings["numberFormatDelimiter"] = ".";
        appStateSettings["numberFormatDecimal"] = ",";
        appStateSettings["numberFormatCurrencyFirst"] = true;
      } else if (appStateSettings["numberFormatLocale"] == "af") {
        appStateSettings["numberFormatDelimiter"] = " ";
        appStateSettings["numberFormatDecimal"] = ",";
        appStateSettings["numberFormatCurrencyFirst"] = true;
      } else if (appStateSettings["numberFormatLocale"] == "de") {
        appStateSettings["numberFormatDelimiter"] = ".";
        appStateSettings["numberFormatDecimal"] = ",";
        appStateSettings["numberFormatCurrencyFirst"] = false;
      } else if (appStateSettings["numberFormatLocale"] == "fr") {
        appStateSettings["numberFormatDelimiter"] = " ";
        appStateSettings["numberFormatDecimal"] = ",";
        appStateSettings["numberFormatCurrencyFirst"] = false;
      }
      appStateSettings["customNumberFormat"] = true;
      appStateSettings["numberFormatLocale"] = null;
    }
  } catch (e) {
    print(
        "Error migrating setting long term loans amounts to 0 " + e.toString());
  }
}

/// The `transactionEntryLayoutType` that shows tags and people, on a second chip
/// line.
const int labelLineLayoutType = 2;

/// Returns [settings] with `transactionEntryLayoutType` taken from the older
/// `nonCompactTransactions` switch when the newer key has no value yet.
Map<String, dynamic> migrateTransactionLayout(Map<String, dynamic> settings) {
  if (settings["transactionEntryLayoutType"] == null &&
      settings["nonCompactTransactions"] == true) {
    settings["transactionEntryLayoutType"] = 1;
  }
  return settings;
}

Map<String, dynamic> attemptToMigrateCyclePreferences(
    Map<String, dynamic> currentUserSettings, String key) {
  if (key == "transactionEntryLayoutType")
    currentUserSettings = migrateTransactionLayout(currentUserSettings);
  if (key == "amountTotalsStyle")
    currentUserSettings = migrateAmountTotalsStyle(currentUserSettings);
  try {
    if (
        // This is a setting we need to find a value for
        migrateCyclePreferencesKeys.keys.contains(key) &&
            // The current setting does not have a value
            currentUserSettings[key] == null &&
            // We have a current setting for the previous associated value
            currentUserSettings[migrateCyclePreferencesKeys[key]] != null) {
      print("Migrating cycle setting " +
          key.toString() +
          " to the value of " +
          currentUserSettings[migrateCyclePreferencesKeys[key]].toString() +
          " from key " +
          migrateCyclePreferencesKeys[key].toString());
      currentUserSettings[key] =
          currentUserSettings[migrateCyclePreferencesKeys[key]];
    }
  } catch (e) {
    print("Error migrating cycle preferences " + e.toString());
  }

  return currentUserSettings;
}

// Gives settings without the LineGraph period keys the period of their line graph type. Default
// (30 days) becomes Past Days 30, and Custom Start Date becomes a Date Range from
// lineGraphStartDate. All Time and Budget become All Time. Settings that hold the keys, such as
// Cashew 6.x backups, come back unchanged. Callers run it before the defaults fill in the keys.
Map<String, dynamic> migrateLineGraphPreferences(
    Map<String, dynamic> settings) {
  if (settings["selectedPeriodCycleTypeLineGraph"] != null) return settings;
  int displayType =
      settings["lineGraphDisplayType"] ?? LineGraphDisplay.Default30Days.index;
  if (displayType == LineGraphDisplay.Default30Days.index) {
    settings["selectedPeriodCycleTypeLineGraph"] = CycleType.pastDays.index;
    settings["customPeriodPastDaysLineGraph"] = 30;
  } else if (displayType == LineGraphDisplay.CustomStartDate.index &&
      settings["lineGraphStartDate"] != null) {
    settings["selectedPeriodCycleTypeLineGraph"] = CycleType.dateRange.index;
    settings["customPeriodStartDateLineGraph"] = settings["lineGraphStartDate"];
    settings["customPeriodEndDateLineGraph"] = null;
  } else {
    settings["selectedPeriodCycleTypeLineGraph"] = CycleType.allTime.index;
  }
  return settings;
}

Map<String, String> migrateCyclePreferencesKeys = {
  "selectedPeriodCycleTypePieChart": "selectedPeriodCycleType",
  "cyclePeriodLengthPieChart": "cyclePeriodLength",
  "cycleReoccurrencePieChart": "cycleReoccurrence",
  "cycleStartDatePieChart": "customPeriodStartDate",
  "customPeriodStartDatePieChart": "customPeriodStartDate",
  "customPeriodPastDaysPieChart": "customPeriodPastDays",
  //
  "selectedPeriodCycleTypeNetWorth": "selectedPeriodCycleType",
  "cyclePeriodLengthNetWorth": "cyclePeriodLength",
  "cycleReoccurrenceNetWorth": "cycleReoccurrence",
  "cycleStartDateNetWorth": "customPeriodStartDate",
  "customPeriodStartDateNetWorth": "customPeriodStartDate",
  "customPeriodPastDaysNetWorth": "customPeriodPastDays",
  //
  "selectedPeriodCycleTypeAllSpendingSummary": "selectedPeriodCycleType",
  "cyclePeriodLengthAllSpendingSummary": "cyclePeriodLength",
  "cycleReoccurrenceAllSpendingSummary": "cycleReoccurrence",
  "cycleStartDateAllSpendingSummary": "customPeriodStartDate",
  "customPeriodStartDateAllSpendingSummary": "customPeriodStartDate",
  "customPeriodPastDaysAllSpendingSummary": "customPeriodPastDays",
};
