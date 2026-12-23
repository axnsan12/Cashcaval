// How the review queue and the external accounts became default home sections,
// for settings stored before the sections existed.

/// The default section orders of version 7.0.1, the last one without the review
/// queue. They are lists of their own, so a section added to the defaults
/// doesn't change what counts as a 7.0.1 layout.
const Map<String, List<String>> _homeOrders701 = {
  "homePageOrder": [
    "wallets",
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
    "pinnedTransactions",
    "transactionsList",
  ],
};

/// The sections that version 7.0.1 showed and hid by default, by setting. The
/// `FullScreen` settings are those of the double column layout.
const Map<String, bool> _homeSections701 = {
  "showWalletSwitcher": true,
  "showWalletSwitcherFullScreen": true,
  "showPinnedTransactions": true,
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
  "showCreditDebt": false,
  "showCreditDebtFullScreen": true,
  "showObjectiveLoans": false,
  "showObjectiveLoansFullScreen": true,
  "showSpendingGraph": true,
  "showSpendingGraphFullScreen": true,
  "showPieChart": false,
  "showPieChartFullScreen": false,
  "showStackedBarGraph": false,
  "showStackedBarGraphFullScreen": false,
  "showHeatMap": false,
  "showHeatMapFullScreen": true,
  "showTransactionsList": true,
  "showTransactionsListFullScreen": true,
};

/// Returns the stored settings with the home layout of a version that has the
/// review queue section. Settings that already have the section stay as they are.
///
/// A layout that still equals the defaults of 7.0.1 (Pinned transactions on, no
/// review queue) takes the new defaults: the review queue on, Pinned
/// transactions off. Any other layout is a customized one. It keeps what it
/// shows exactly, so the review queue starts switched off in it. [defaults] are
/// the current defaults.
Map<String, dynamic> withReviewQueueHomeDefault(
    Map<String, dynamic> stored, Map<String, dynamic> defaults) {
  if (stored["showReviewQueue"] != null) return stored;
  Map<String, dynamic> migrated = {...stored};
  if (_isUntouchedHomeLayout(stored)) {
    for (String key in _homeOrders701.keys) {
      migrated[key] = defaults[key];
    }
    for (String key in [
      "showReviewQueue",
      "showReviewQueueFullScreen",
      "showPinnedTransactions",
      "showPinnedTransactionsFullScreen",
    ]) {
      migrated[key] = defaults[key];
    }
  } else {
    migrated["showReviewQueue"] = false;
    migrated["showReviewQueueFullScreen"] = false;
  }
  return migrated;
}

/// Whether the stored layout still equals the defaults of 7.0.1. A setting that
/// was never stored counts as its default.
bool _isUntouchedHomeLayout(Map<String, dynamic> stored) {
  for (MapEntry<String, List<String>> before in _homeOrders701.entries) {
    dynamic current = stored[before.key];
    if (current == null) continue;
    List<String> order = [for (dynamic section in current) section.toString()];
    if (order.length != before.value.length) return false;
    for (int i = 0; i < order.length; i++) {
      if (order[i] != before.value[i]) return false;
    }
  }
  return _homeSections701.entries.every((before) =>
      stored[before.key] == null || stored[before.key] == before.value);
}

/// Returns the stored settings with the External accounts section in the home
/// layouts. Settings that already have the section stay as they are.
///
/// Each of the two layouts that shows the accounts, as cards or as a list, gets
/// the section directly under them. It gets the review queue too when it doesn't
/// show it yet: under the external accounts on the phone, and in its own place
/// in the double column layout, where it starts in the right column. A review
/// queue that is shown stays where it is. A layout without accounts doesn't
/// change, so the section starts switched off in it. [defaults] are the current
/// defaults.
Map<String, dynamic> withExternalAccountsHomeDefault(
    Map<String, dynamic> stored, Map<String, dynamic> defaults) {
  if (stored["showExternalAccounts"] != null) return stored;
  Map<String, dynamic> migrated = {...stored};
  for (String layout in ["", "FullScreen"]) {
    dynamic settingOf(String key) => stored[key + layout] ?? defaults[key + layout];
    String? accounts = settingOf("showWalletSwitcher") == true
        ? "wallets"
        : settingOf("showWalletList") == true
            ? "walletsList"
            : null;
    migrated["showExternalAccounts" + layout] = accounts != null;
    if (accounts == null) continue;
    bool showsQueue = settingOf("showReviewQueue") == true;
    migrated["showReviewQueue" + layout] = true;
    migrated["homePageOrder" + layout] = _withSectionsAfter(
      [for (dynamic section in settingOf("homePageOrder")) section.toString()],
      accounts,
      ["externalAccounts", if (!showsQueue && layout == "") "reviewQueue"],
    );
  }
  return migrated;
}

/// Returns `order` with `sections` moved or added right after `before`. Without
/// `before` in it, the order stays as it is.
List<String> _withSectionsAfter(
    List<String> order, String before, List<String> sections) {
  if (!order.contains(before)) return order;
  List<String> moved = [
    for (String section in order)
      if (!sections.contains(section)) section,
  ];
  return moved..insertAll(moved.indexOf(before) + 1, sections);
}
