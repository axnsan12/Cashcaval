/// The keys of the More page's entries, in Cashew's default order, with
/// Cashcaval's own entries (notifications, tags, external accounts) added. Each key except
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
  "morePageExternalAccounts",
  "morePageBillSplitter",
  "morePageEditDeleteAndReorderData",
  "morePageTags",
  "morePagePeople",
];

/// The default order of version 7.0.1, the last one without the External
/// accounts entry. It is a list of its own, so an entry added to
/// [defaultMorePageOrder] doesn't change what counts as a 7.0.1 layout. By
/// default 7.0.1 shows every entry except Transactions.
const List<String> _morePageOrder701 = [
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
const Set<String> hiddenByDefaultMorePageEntries = {
  "morePageTransactions",
  // The settings have it under Tools & Extras.
  "morePageActivityLog",
  "morePageBillSplitter",
};

/// Returns the stored settings with the More page layout of a version that has
/// the External accounts entry. Settings that already have the entry stay as
/// they are.
///
/// A layout that still equals the defaults of 7.0.1 (every entry in the default
/// order, shown or hidden as the defaults have it, with Bill splitter shown)
/// takes the new defaults: External accounts shown in Bill
/// splitter's place and Bill splitter hidden. Any other layout is a customized
/// one. It keeps its order and what it shows, so External accounts starts
/// hidden in it, next to the entry that preceded it in the defaults.
/// [defaults] are the current defaults.
Map<String, dynamic> withMorePageExternalAccountsDefault(
    Map<String, dynamic> stored, Map<String, dynamic> defaults) {
  if (stored["morePageExternalAccounts"] != null) return stored;
  Map<String, dynamic> migrated = {...stored};
  if (_isUntouchedMorePageLayout(stored)) {
    migrated["morePageOrder"] = defaultMorePageOrder;
    migrated["morePageExternalAccounts"] = true;
    migrated["morePageBillSplitter"] = false;
  } else {
    migrated["morePageExternalAccounts"] = false;
  }
  return migrated;
}

bool _isUntouchedMorePageLayout(Map<String, dynamic> stored) {
  dynamic order = stored["morePageOrder"];
  if (order != null) {
    List<String> current = [for (dynamic key in order) key.toString()];
    if (current.length != _morePageOrder701.length) return false;
    for (int i = 0; i < current.length; i++) {
      if (current[i] != _morePageOrder701[i]) return false;
    }
  }
  for (String key in _morePageOrder701) {
    if (key == "morePageSettings" || stored[key] == null) continue;
    if (stored[key] != (key != "morePageTransactions")) return false;
  }
  return true;
}

/// The setting that tells which defaults of the More page the stored layout has
/// taken. Version 1 hides Activity Log.
const String morePageDefaultsSetting = "morePageDefaultsVersion";
const int morePageDefaultsVersion = 1;

/// Returns the stored settings with Activity Log hidden on the More page, when
/// the rest of the page is as the defaults have it. A customized layout keeps
/// what it shows, and so does a layout that took these defaults before.
Map<String, dynamic> withMorePageActivityLogDefault(
    Map<String, dynamic> stored) {
  if (stored[morePageDefaultsSetting] != null) return stored;
  List<String> order =
      fixMorePageOrder(stored["morePageOrder"] ?? [], defaultMorePageOrder);
  bool isUntouched = order.join(",") == defaultMorePageOrder.join(",") &&
      defaultMorePageOrder.every((key) =>
          key == "morePageActivityLog" ||
          isMorePageEntryShown(stored, key) == isMorePageEntryShown({}, key));
  return {
    ...stored,
    morePageDefaultsSetting: morePageDefaultsVersion,
    if (isUntouched) "morePageActivityLog": false,
  };
}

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
