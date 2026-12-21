import 'package:budget/struct/morePageEntries.dart';
import 'package:budget/struct/navBarIconsData.dart';
import 'package:budget/widgets/bottomNavBar.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

void main() {
  test('fixMorePageOrder keeps the user order and adds new entries', () {
    List<String> fixed = fixMorePageOrder(
        ["morePageGoals", "x", "morePageSettings"], defaultMorePageOrder);
    expect(fixed.toSet(), defaultMorePageOrder.toSet());
    expect(fixed.indexOf("morePageGoals") < fixed.indexOf("morePageSettings"),
        isTrue);
    expect(fixed.contains("x"), isFalse);
  });

  test('a Cashew order gets Cashcaval entries after their predecessors', () {
    List<String> cashew = defaultMorePageOrder
        .where((k) => k != "morePageNotifications" && k != "morePageTags")
        .toList();
    List<String> fixed = fixMorePageOrder(cashew, defaultMorePageOrder);
    expect(fixed, defaultMorePageOrder);
  });

  test('settings always shows; transactions starts hidden', () {
    expect(isMorePageEntryShown({"morePageSettings": false}, "morePageSettings"),
        isTrue);
    expect(isMorePageEntryShown({}, "morePageTransactions"), isFalse);
    expect(isMorePageEntryShown({}, "morePageGoals"), isTrue);
    expect(isMorePageEntryShown({"morePageGoals": false}, "morePageGoals"),
        isFalse);
  });

  test('layoutMoreEntries pairs half entries around wide ones', () {
    expect(
      layoutMoreEntries([
        "morePageSettings",
        "morePageAboutApp",
        "morePageFeedback",
        "morePageFAQ",
        "morePageEditDeleteAndReorderData",
        "morePageTags",
      ]),
      [
        ["morePageSettings"],
        ["morePageAboutApp", "morePageFeedback"],
        ["morePageFAQ"],
        ["morePageEditDeleteAndReorderData"],
        ["morePageTags"],
      ],
    );
  });

  test('tab labels use the short label when there is one', () async {
    await loadTestSettings({});
    // Untranslated keys come back as the key itself.
    expect(navBarTabLabel(navBarIconsData["allSpending"]!), "summary");
    expect(navBarTabLabel(navBarIconsData["home"]!), "home");
  });
}
