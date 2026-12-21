// How the review queue became a default home section in place of Pinned
// transactions, for settings stored before the section existed.

/// The settings that switch a home section on, for the phone layout. Each has a
/// `FullScreen` twin for the double column layout.
const List<String> homeSectionSettingKeys = [
  "showWalletSwitcher",
  "showReviewQueue",
  "showPinnedTransactions",
  "showWalletList",
  "showPinnedBudgets",
  "showObjectives",
  "showAllSpendingSummary",
  "showNetWorth",
  "showOverdueUpcoming",
  "showCreditDebt",
  "showObjectiveLoans",
  "showSpendingGraph",
  "showPieChart",
  "showStackedBarGraph",
  "showHeatMap",
  "showTransactionsList",
];

const List<String> _homeOrderKeys = ["homePageOrder", "homePageOrderFullScreen"];

/// Returns the stored settings with the home layout of a version that has the
/// review queue section. Settings that already have the section stay as they are.
///
/// A layout that still equals the defaults of the version before (Pinned
/// transactions on, no review queue, every other section as the defaults have
/// it) takes the new defaults: the review queue on, Pinned transactions off.
/// Any other layout is a customized one. It keeps what it shows exactly, so the
/// review queue starts switched off in it. [defaults] are the current defaults.
Map<String, dynamic> withReviewQueueHomeDefault(
    Map<String, dynamic> stored, Map<String, dynamic> defaults) {
  if (stored["showReviewQueue"] != null) return stored;
  Map<String, dynamic> migrated = {...stored};
  if (_isUntouchedHomeLayout(stored, defaults)) {
    for (String key in _homeOrderKeys) {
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

bool _isUntouchedHomeLayout(
    Map<String, dynamic> stored, Map<String, dynamic> defaults) {
  for (String key in _homeOrderKeys) {
    List<String> before = [
      for (dynamic section in defaults[key])
        if (section != "reviewQueue") section.toString(),
    ];
    dynamic current = stored[key];
    if (current == null) continue;
    List<String> order = [for (dynamic section in current) section.toString()];
    if (order.length != before.length) return false;
    for (int i = 0; i < order.length; i++) {
      if (order[i] != before[i]) return false;
    }
  }
  for (String base in homeSectionSettingKeys) {
    if (base == "showReviewQueue") continue;
    for (String key in [base, base + "FullScreen"]) {
      dynamic current = stored[key];
      if (current == null) continue;
      // Pinned transactions was on by default on the phone.
      dynamic before = key == "showPinnedTransactions" ? true : defaults[key];
      if (current != before) return false;
    }
  }
  return true;
}
