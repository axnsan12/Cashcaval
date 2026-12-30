import 'package:budget/pages/settingsPage.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/morePageEntries.dart';
import 'package:budget/struct/navBarIconsData.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/bottomNavBar.dart';
import 'package:flutter/material.dart';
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

  test('Tags and People leave a stored order, because Edit Data has them', () {
    List<String> fixed = fixMorePageOrder(
        ["morePagePeople", "morePageGoals", "morePageTags", "morePageSettings"],
        defaultMorePageOrder);
    expect(fixed, isNot(contains("morePageTags")));
    expect(fixed, isNot(contains("morePagePeople")));
    expect(fixed.indexOf("morePageGoals") < fixed.indexOf("morePageSettings"), isTrue);
  });

  test('a Cashew order gets Cashcaval entries after their predecessors', () {
    List<String> cashew = defaultMorePageOrder
        .where((k) => k != "morePageNotifications")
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
        "morePageGoals",
      ]),
      [
        ["morePageSettings"],
        ["morePageAboutApp", "morePageFeedback"],
        ["morePageFAQ"],
        ["morePageEditDeleteAndReorderData"],
        ["morePageGoals"],
      ],
    );
  });

  group('External accounts takes Bill splitter\'s place', () {
    // The order that version 7.0.1 stored. It is written out, so the entries of later versions stay out of it.
    const List<String> order701 = [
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

    // The settings that 7.0.1 stored for an untouched More page: every entry shown except Transactions, and
    // no key for the entries that came later.
    Future<Map<String, dynamic>> previousLayout() async {
      Map<String, dynamic> previous = {...await getDefaultPreferences()}
        ..removeWhere((key, _) => key.startsWith("morePage"));
      return {
        ...previous,
        "morePageOrder": [...order701],
        for (String key in order701)
          if (key != "morePageSettings") key: key != "morePageTransactions",
      };
    }

    test('the defaults show External accounts and hide Bill splitter', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      expect(defaults["morePageExternalAccounts"], isTrue);
      expect(defaults["morePageBillSplitter"], isFalse);
      expect(isMorePageEntryShown(defaults, "morePageExternalAccounts"), isTrue);
      expect(isMorePageEntryShown(defaults, "morePageBillSplitter"), isFalse);
      // Bill splitter stays in the order, so the editor can show it again.
      expect(defaultMorePageOrder.indexOf("morePageExternalAccounts"),
          defaultMorePageOrder.indexOf("morePageBillSplitter") - 1);
      expect(
          isMorePageEntryShown(
              {...defaults, "morePageBillSplitter": true}, "morePageBillSplitter"),
          isTrue);
    });

    test('settings without a stored choice use the defaults', () {
      expect(isMorePageEntryShown({}, "morePageExternalAccounts"), isTrue);
      expect(isMorePageEntryShown({}, "morePageBillSplitter"), isFalse);
    });

    test('a layout on the old defaults takes the new ones', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> migrated =
          withMorePageExternalAccountsDefault(await previousLayout(), defaults);
      expect(migrated["morePageExternalAccounts"], isTrue);
      expect(migrated["morePageBillSplitter"], isFalse);
      expect(migrated["morePageOrder"], defaultMorePageOrder);
      List<String> shown = [
        for (String key in List<String>.from(migrated["morePageOrder"]))
          if (isMorePageEntryShown(migrated, key)) key,
      ];
      expect(shown, contains("morePageExternalAccounts"));
      expect(shown, isNot(contains("morePageBillSplitter")));
    });

    test('a restored 7.0.1 backup takes the new defaults, whatever the device had', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> device = {...defaults, "morePageBillSplitter": true};
      Map<String, dynamic> migrated = withNewDefaultLayouts(
          settingsAfterRestore(device, await previousLayout()), defaults);
      expect(migrated["morePageExternalAccounts"], isTrue);
      expect(migrated["morePageBillSplitter"], isFalse);
      expect(migrated["morePageOrder"], defaultMorePageOrder);
    });

    test('settings that never stored an entry count as the old defaults',
        () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> migrated =
          withMorePageExternalAccountsDefault({"username": "Ana"}, defaults);
      expect(migrated["morePageExternalAccounts"], isTrue);
      expect(migrated["morePageBillSplitter"], isFalse);
    });

    test('a layout that hid another entry keeps what it shows', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> stored = await previousLayout();
      stored["morePageGoals"] = false;
      Map<String, dynamic> migrated =
          withMorePageExternalAccountsDefault(stored, defaults);
      expect(migrated["morePageExternalAccounts"], isFalse);
      expect(migrated["morePageBillSplitter"], isTrue);
      expect(migrated["morePageGoals"], isFalse);
      expect(migrated["morePageOrder"], stored["morePageOrder"]);
    });

    test('a layout that hid Bill splitter keeps it hidden and gets no new entry',
        () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> stored = await previousLayout();
      stored["morePageBillSplitter"] = false;
      Map<String, dynamic> migrated =
          withMorePageExternalAccountsDefault(stored, defaults);
      expect(migrated["morePageExternalAccounts"], isFalse);
      expect(migrated["morePageBillSplitter"], isFalse);
    });

    test('a reordered layout keeps its order and gets the entry in its slot',
        () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> stored = await previousLayout();
      List<String> order = List<String>.from(stored["morePageOrder"]);
      order.add(order.removeAt(1));
      stored["morePageOrder"] = order;
      Map<String, dynamic> migrated =
          withMorePageExternalAccountsDefault(stored, defaults);
      expect(migrated["morePageExternalAccounts"], isFalse);
      expect(migrated["morePageOrder"], order);
      // The order fix then puts the hidden entry after its predecessor.
      List<String> fixed =
          fixMorePageOrder(migrated["morePageOrder"], defaultMorePageOrder);
      expect(fixed.indexOf("morePageExternalAccounts"),
          fixed.indexOf("morePageTransactionSearch") + 1);
      expect(isMorePageEntryShown(migrated, "morePageExternalAccounts"), isFalse);
    });

    testWidgets('the More page shows External accounts and no Bill splitter',
        (tester) async {
      await loadTestSettings({});
      tester.view.physicalSize = const Size(400, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(cashcavalTestApp(const MorePages()));
      await tester.pump();
      expect(find.text("external-accounts"), findsOneWidget);
      expect(find.text("bill-splitter"), findsNothing);
      await loadTestSettings({"morePageBillSplitter": true});
      await tester.pumpWidget(cashcavalTestApp(const MorePages()));
      await tester.pump();
      expect(find.text("bill-splitter"), findsOneWidget);
    });

    test('settings that have the entry are not touched again', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> stored = await previousLayout();
      stored["morePageExternalAccounts"] = false;
      expect(withMorePageExternalAccountsDefault(stored, defaults), stored);
    });
  });

  group('Activity Log starts hidden', () {
    // The settings that version 7.4.0 stored for an untouched More page.
    Map<String, dynamic> layout740(Map<String, dynamic> defaults) => {
          ...defaults,
          "morePageActivityLog": true,
        }..remove(morePageDefaultsSetting);

    test('in the defaults, and the editor can show it', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      expect(isMorePageEntryShown(defaults, "morePageActivityLog"), isFalse);
      expect(isMorePageEntryShown({}, "morePageActivityLog"), isFalse);
      expect(defaultMorePageOrder, contains("morePageActivityLog"));
      Map<String, dynamic> shown = {...defaults, "morePageActivityLog": true};
      expect(withNewDefaultLayouts(shown, defaults), shown);
    });

    test('in an untouched layout, once', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> migrated =
          withNewDefaultLayouts(layout740(defaults), defaults);
      expect(migrated, defaults);
      migrated["morePageActivityLog"] = true;
      expect(withNewDefaultLayouts(migrated, defaults), migrated);
    });

    test('in an untouched layout of 7.0.1', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> stored = {
        for (String key in defaults.keys)
          if (!key.startsWith("morePage")) key: defaults[key],
        "morePageActivityLog": true,
        "morePageBillSplitter": true,
      };
      Map<String, dynamic> migrated = withNewDefaultLayouts(stored, defaults);
      expect(isMorePageEntryShown(migrated, "morePageActivityLog"), isFalse);
      expect(isMorePageEntryShown(migrated, "morePageBillSplitter"), isFalse);
    });

    test('in an order that misses the entries of later versions', () async {
      Map<String, dynamic> stored = layout740(await getDefaultPreferences());
      stored["morePageOrder"] = [...defaultMorePageOrder]
        ..remove("morePageExternalAccounts");
      stored.remove("morePageExternalAccounts");
      expect(withMorePageActivityLogDefault(stored)["morePageActivityLog"],
          isFalse);
    });

    test('in an order that still has the tiles of Tags and People', () async {
      Map<String, dynamic> stored = layout740(await getDefaultPreferences());
      stored["morePageOrder"] = [...defaultMorePageOrder, "morePageTags", "morePagePeople"];
      expect(withMorePageActivityLogDefault(stored)["morePageActivityLog"], isFalse);
    });

    test('but stays in a customized layout', () async {
      Map<String, dynamic> untouched = layout740(await getDefaultPreferences());
      Map<String, dynamic> hidden = {...untouched, "morePageGoals": false};
      Map<String, dynamic> moved = {
        ...untouched,
        "morePageOrder": [...defaultMorePageOrder.reversed],
      };
      for (Map<String, dynamic> stored in [hidden, moved]) {
        Map<String, dynamic> migrated = withMorePageActivityLogDefault(stored);
        expect(migrated["morePageActivityLog"], isTrue);
        expect({...migrated}..remove(morePageDefaultsSetting), stored);
      }
    });
  });

  test('tab labels use the short label when there is one', () async {
    await loadTestSettings({});
    // Untranslated keys come back as the key itself.
    expect(navBarTabLabel(navBarIconsData["allSpending"]!), "summary");
    expect(navBarTabLabel(navBarIconsData["home"]!), "home");
  });
}
