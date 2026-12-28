import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/homePage/homePage.dart';
import 'package:budget/pages/homePage/homeTransactions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/util/rememberedSpace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/large_data_harness.dart';
import 'helpers/settle_io.dart';

// No section of Home moves under the user's finger while the page loads.

void main() {
  useLargeData();

  setUp(() {
    for (String key in [...appStateSettings.keys]) {
      if (RegExp(r"^show(WalletSwitcher|ExternalAccounts|ReviewQueue|PinnedTransactions|WalletList|PinnedBudgets|"
              r"Objectives|AllSpendingSummary|NetWorth|OverdueUpcoming|ObjectiveLoans|CreditDebt|SpendingGraph|PieChart|"
              r"StackedBarGraph|HeatMap|TransactionsList)$")
          .hasMatch(key)) {
        appStateSettings[key] = true;
      }
    }
  });

  // The tops of all sections in each frame until the page has loaded.
  Future<Map<String, List<double>>> start(WidgetTester tester) async {
    BuildContext context = await pumpLargeApp(tester);
    tester.view.physicalSize = const Size(384, 9000);
    await tester.runAsync(() async {
      pushRoute(context, const HomePage());
    });
    Map<String, List<double>> tops = {};
    for (int quiet = 0; quiet < 30;) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 16));
      if (find.byType(HomePage).evaluate().isEmpty) continue;
      double top = tester.getTopLeft(find.byType(HomePage)).dy;
      bool moved = false;
      void see(String name, Finder finder) {
        if (finder.evaluate().isEmpty) return;
        double at = tester.getTopLeft(finder.first).dy - top;
        List<double> seen = tops[name] ??= [];
        if (seen.isNotEmpty && (seen.last - at).abs() < 0.5) return;
        seen.add(at);
        moved = true;
      }

      for (Element space in find.byType(RememberedSpace).evaluate()) {
        see((space.widget as RememberedSpace).id, find.byWidget(space.widget));
      }
      see("transactions", find.byType(HomeTransactions));
      quiet = moved ? 0 : quiet + 1;
    }
    await tester.pumpWidget(Container());
    await settle(tester, rounds: 5, step: const Duration(seconds: 5));
    return tops;
  }

  testWidgets("every section is at its place from the second start on", (tester) async {
    Map<String, List<double>> first = await start(tester);
    Map<String, List<double>> second = await start(tester);
    expect(first.values.where((tops) => tops.length > 1), isNotEmpty, reason: "Home loads at once in this test");
    expect(second.keys, containsAll(["home-overdue-banner", "home-pieChart", "home-heatMap", "transactions"]));
    expect(second, {
      for (String name in first.keys) name: [closeTo(first[name]!.last, 0.5)],
    });
  });
}
