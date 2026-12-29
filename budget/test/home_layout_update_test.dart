import 'dart:convert';

import 'package:budget/pages/editHomePage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/home_layouts.dart';
import 'helpers/widget_harness.dart';

// What the home layouts stored by released versions become with the External Accounts section (EA-58):
// on an update, from a backup and from another device's settings. A layout that shows the accounts gets
// the section directly under them, and the review queue when it doesn't show it yet.

// The current default orders, written out.
const List<String> currentOrder = [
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
];
const List<String> currentOrderFullScreen = [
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
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Loads the settings as a start of the app does: the stored ones with new defaults filled in, then
  // both orders with the sections that this version adds.
  Future<Map<String, dynamic>> start(Map<String, dynamic> stored) async {
    SharedPreferences.setMockInitialValues({"userSettings": json.encode(stored)});
    global.sharedPreferences = await SharedPreferences.getInstance();
    appStateSettings = await getUserSettings();
    Map<String, dynamic> defaults = await getDefaultPreferences();
    fixHomePageOrder(defaults, "homePageOrder");
    fixHomePageOrder(defaults, "homePageOrderFullScreen");
    return appStateSettings;
  }

  // Expects every section switch of `stored` in `settings`, except those named in `changed`.
  void expectSameSwitches(Map<String, dynamic> settings, Map<String, dynamic> stored,
      {Set<String> changed = const {}}) {
    for (MapEntry<String, dynamic> e in stored.entries) {
      if (!e.key.startsWith("show") || changed.contains(e.key)) continue;
      expect(settings[e.key], e.value, reason: e.key);
    }
  }

  void expectShows(Map<String, dynamic> settings, Map<String, bool> sections) {
    for (MapEntry<String, bool> e in sections.entries) {
      expect(settings[e.key], e.value, reason: e.key);
    }
  }

  // Returns `order` without `section`.
  List<String> without(dynamic order, String section) =>
      List<String>.from(order)..remove(section);

  test('a new install has the section under the accounts, above the review queue', () async {
    Map<String, dynamic> defaults = await getDefaultPreferences();
    expectShows(defaults, {
      "showExternalAccounts": true,
      "showExternalAccountsFullScreen": true,
      "showReviewQueue": true,
      "showReviewQueueFullScreen": true,
    });
    expect(defaults["homePageOrder"], currentOrder);
    expect(defaults["homePageOrderFullScreen"], currentOrderFullScreen);
  });

  test('a new install shows the pie chart and the heatmap in both layouts', () async {
    expectShows(await getDefaultPreferences(), {
      "showPieChart": true,
      "showPieChartFullScreen": true,
      "showHeatMap": true,
      "showHeatMapFullScreen": true,
    });
  });

  test('an update from 7.3.0 keeps the pie chart and the heatmap off', () async {
    Map<String, dynamic> stored = {
      ...homeLayout711(),
      "showExternalAccounts": true,
      "showExternalAccountsFullScreen": true,
      "homePageOrder": currentOrder,
      "homePageOrderFullScreen": currentOrderFullScreen,
    };
    Map<String, dynamic> settings = await start(stored);
    expectSameSwitches(settings, stored);
    expectShows(settings, {
      "showPieChart": false,
      "showPieChartFullScreen": false,
      "showHeatMap": false,
    });
    expect(settings["homePageOrder"], currentOrder);
    expect(settings["homePageOrderFullScreen"], currentOrderFullScreen);
  });

  group('an update from 7.1.0 or 7.1.1', () {
    test('adds the section to the default layout', () async {
      Map<String, dynamic> settings = await start(homeLayout711());
      expectSameSwitches(settings, homeLayout711());
      expectShows(settings,
          {"showExternalAccounts": true, "showExternalAccountsFullScreen": true});
      expect(settings["homePageOrder"], currentOrder);
      expect(settings["homePageOrderFullScreen"], currentOrderFullScreen);
    });

    test('leaves a review queue that is on the home page where it is', () async {
      Map<String, dynamic> stored = homeLayout711();
      stored["homePageOrder"] = without(stored["homePageOrder"], "reviewQueue")
        ..insert(0, "reviewQueue");
      Map<String, dynamic> settings = await start(stored);
      expectSameSwitches(settings, stored);
      List<String> order = List<String>.from(settings["homePageOrder"]);
      expect(order.sublist(0, 4),
          ["reviewQueue", "wallets", "externalAccounts", "pinnedTransactions"]);
      expect(without(order, "externalAccounts"), stored["homePageOrder"]);
    });

    test('adds a review queue that is off under the external accounts', () async {
      Map<String, dynamic> stored = {
        ...homeLayout711(),
        "showReviewQueue": false,
        "showHeatMap": true,
        "homePageOrder": [
          "transactionsList",
          "budgets",
          "wallets",
          "walletsList",
          "pinnedTransactions",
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
          "reviewQueue",
        ],
      };
      Map<String, dynamic> settings = await start(stored);
      expectSameSwitches(settings, stored, changed: {"showReviewQueue"});
      expectShows(settings, {"showReviewQueue": true, "showExternalAccounts": true});
      List<String> order = List<String>.from(settings["homePageOrder"]);
      expect(order.sublist(0, 6), [
        "transactionsList",
        "budgets",
        "wallets",
        "externalAccounts",
        "reviewQueue",
        "walletsList",
      ]);
      expect(order, hasLength(17));
      // The double column layout had the review queue on, so it stays where it was.
      expect(settings["homePageOrderFullScreen"], currentOrderFullScreen);
    });

    test('goes under the accounts list when only the list is shown', () async {
      Map<String, dynamic> stored = {
        ...homeLayout711(),
        "showWalletSwitcher": false,
        "showWalletList": true,
      };
      Map<String, dynamic> settings = await start(stored);
      expectSameSwitches(settings, stored);
      expect(settings["showExternalAccounts"], isTrue);
      List<String> order = List<String>.from(settings["homePageOrder"]);
      expect(order.sublist(0, 5),
          ["wallets", "reviewQueue", "pinnedTransactions", "walletsList", "externalAccounts"]);
    });

    test('leaves a layout without accounts alone', () async {
      Map<String, dynamic> stored = {
        ...homeLayout711(),
        "showWalletSwitcher": false,
        "showReviewQueue": false,
      };
      Map<String, dynamic> settings = await start(stored);
      expectSameSwitches(settings, stored);
      expect(settings["showExternalAccounts"], isFalse);
      expect(without(settings["homePageOrder"], "externalAccounts"), stored["homePageOrder"]);
      // Each layout goes by its own switches.
      expect(settings["showExternalAccountsFullScreen"], isTrue);
    });

    test('follows the accounts into a column of the double column layout', () async {
      Map<String, dynamic> stored = homeLayout711();
      stored["showReviewQueueFullScreen"] = false;
      stored["homePageOrderFullScreen"] =
          without(stored["homePageOrderFullScreen"], "wallets");
      stored["homePageOrderFullScreen"]
          .insert(stored["homePageOrderFullScreen"].indexOf("ORDER:LEFT") + 1, "wallets");
      Map<String, dynamic> settings = await start(stored);
      List<String> order = List<String>.from(settings["homePageOrderFullScreen"]);
      expect(order.sublist(0, 5),
          ["walletsList", "budgets", "ORDER:LEFT", "wallets", "externalAccounts"]);
      // The review queue comes back in its own place, the right column.
      expect(settings["showReviewQueueFullScreen"], isTrue);
      expect(without(order, "externalAccounts"), stored["homePageOrderFullScreen"]);
    });

    test('happens once: a section that is hidden later stays hidden', () async {
      Map<String, dynamic> first = await start(homeLayout711());
      Map<String, dynamic> hidden = {
        ...first,
        "showExternalAccounts": false,
        "showReviewQueue": false,
      };
      Map<String, dynamic> second = await start(hidden);
      expectShows(second, {"showExternalAccounts": false, "showReviewQueue": false});
      expect(second["homePageOrder"], first["homePageOrder"]);
    });
  });

  group('an update from 7.0.1', () {
    test('moves the default layout to the new defaults', () async {
      Map<String, dynamic> settings = await start(homeLayout701());
      expectSameSwitches(settings, homeLayout701(), changed: {"showPinnedTransactions"});
      expectShows(settings, {
        "showReviewQueue": true,
        "showReviewQueueFullScreen": true,
        "showPinnedTransactions": false,
        "showExternalAccounts": true,
        "showExternalAccountsFullScreen": true,
      });
      expect(settings["homePageOrder"], currentOrder);
      expect(settings["homePageOrderFullScreen"], currentOrderFullScreen);
    });

    test('adds both sections to a customized layout and keeps the rest', () async {
      Map<String, dynamic> stored = {...homeLayout701(), "showNetWorth": true};
      Map<String, dynamic> settings = await start(stored);
      expectSameSwitches(settings, stored);
      expectShows(settings, {
        "showReviewQueue": true,
        "showReviewQueueFullScreen": true,
        "showExternalAccounts": true,
        "showExternalAccountsFullScreen": true,
      });
      expect(settings["homePageOrder"], currentOrder);
      expect(settings["homePageOrderFullScreen"], currentOrderFullScreen);
    });
  });

  group('settings from another device', () {
    // Takes over `other`, as the first sync after signing in does.
    Future<Map<String, dynamic>> firstSync(Map<String, dynamic> other) async {
      await loadTestSettings({"showExternalAccounts": false});
      SharedPreferences.setMockInitialValues({});
      global.sharedPreferences = await SharedPreferences.getInstance();
      await restoreSyncedSettings(json.encode(other));
      return appStateSettings;
    }

    test('a layout of 7.1.1 gets the section without a restart', () async {
      Map<String, dynamic> settings = await firstSync(homeLayout711());
      expectSameSwitches(settings, homeLayout711());
      expect(settings["showExternalAccounts"], isTrue);
      expect(settings["homePageOrder"], currentOrder);
      expect(settings["homePageOrderFullScreen"], currentOrderFullScreen);
      // The next start reads the same orders.
      Map<String, dynamic> saved =
          json.decode(global.sharedPreferences.getString("userSettings")!);
      expect(saved["homePageOrder"], currentOrder);
    });

    test('a layout of 7.0.1 gets the new defaults', () async {
      Map<String, dynamic> settings = await firstSync(homeLayout701());
      expect(settings["showReviewQueue"], isTrue);
      expect(settings["showExternalAccounts"], isTrue);
      expect(settings["homePageOrder"], currentOrder);
    });

    test('a section that this version does not know leaves the order', () async {
      Map<String, dynamic> newer = {
        ...homeLayout711(),
        "showExternalAccounts": true,
        "showExternalAccountsFullScreen": true,
        "showSomethingNew": true,
        "homePageOrder": [...currentOrder]..insert(2, "somethingNew"),
      };
      Map<String, dynamic> settings = await firstSync(newer);
      expect(settings["homePageOrder"], currentOrder);
    });
  });
}
