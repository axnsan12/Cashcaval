/// The keys of the More page's entries, in Cashew's default order, with
/// Cashcaval's own entries (notifications, tags) added. Each key except
/// `morePageSettings` is also the setting that shows or hides the entry.
const List<String> defaultMorePageOrder = [
  "morePageSettings",
  "morePageAllSpending",
  "morePageAboutApp",
  "morePageFeedback",
  "morePageFAQ",
  "morePageGoogleAccountLogin",
  "morePageNotifications",
  "morePageCalendar",
  "morePageActivityLog",
  "morePageSubscriptions",
  "morePageScheduledTransactions",
  "morePageGoals",
  "morePageLoans",
  "morePageAccountDetails",
  "morePageBudgetDetails",
  "morePageTransactions",
  "morePageTransactionSearch",
  "morePageBillSplitter",
  "morePageEditDeleteAndReorderData",
  "morePageTags",
];

/// Entries that take a whole row.
const Set<String> wideMorePageEntries = {
  "morePageSettings",
  "morePageAllSpending",
  "morePageEditDeleteAndReorderData",
};

/// Entries hidden until the user shows them.
const Set<String> hiddenByDefaultMorePageEntries = {"morePageTransactions"};

/// Returns [stored] without unknown or repeated keys and with each missing key
/// of [defaults] inserted after the key that precedes it there.
List<String> fixMorePageOrder(List stored, List<String> defaults) {
  List<String> out = [];
  for (dynamic key in stored) {
    if (key is String && defaults.contains(key) && !out.contains(key)) {
      out.add(key);
    }
  }
  for (int i = 0; i < defaults.length; i++) {
    if (out.contains(defaults[i])) continue;
    int insertAt = 0;
    for (int j = i - 1; j >= 0; j--) {
      int index = out.indexOf(defaults[j]);
      if (index != -1) {
        insertAt = index + 1;
        break;
      }
    }
    out.insert(insertAt, defaults[i]);
  }
  return out;
}

/// Returns whether the entry [key] shows, given the user's settings.
bool isMorePageEntryShown(Map<String, dynamic> settings, String key) {
  if (key == "morePageSettings") return true;
  bool fallback = !hiddenByDefaultMorePageEntries.contains(key);
  return (settings[key] ?? fallback) == true;
}

/// Splits the shown entries into rows: a wide entry fills a row, half entries
/// pair up in order, and a half entry without a partner before a wide entry or
/// at the end takes a row of its own.
List<List<String>> layoutMoreEntries(List<String> entries,
    {Set<String> wide = wideMorePageEntries}) {
  List<List<String>> rows = [];
  List<String> pending = [];
  for (String key in entries) {
    if (wide.contains(key)) {
      if (pending.isNotEmpty) rows.add([...pending]);
      pending.clear();
      rows.add([key]);
    } else {
      pending.add(key);
      if (pending.length == 2) {
        rows.add([...pending]);
        pending.clear();
      }
    }
  }
  if (pending.isNotEmpty) rows.add(pending);
  return rows;
}
