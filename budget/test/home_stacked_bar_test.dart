import 'package:budget/pages/editHomePage.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/settings.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

void main() {
  test('the stacked bar section follows the pie chart in both home orders',
      () async {
    Map<String, dynamic> defaults = await getDefaultPreferences();
    for (String key in ["homePageOrder", "homePageOrderFullScreen"]) {
      List order = defaults[key];
      expect(order.indexOf("stackedBarGraph"), order.indexOf("pieChart") + 1);
    }
    expect(defaults["showStackedBarGraph"], isFalse);
    expect(defaults["stackedBarGraphAllWallets"], isTrue);
  });

  test('an order saved before the section existed gains it after the pie',
      () async {
    await loadTestSettings({
      "homePageOrder": ["wallets", "pieChart", "heatMap", "transactionsList"],
    });
    fixHomePageOrder(await getDefaultPreferences(), "homePageOrder");
    List<String> order = List<String>.from(appStateSettings["homePageOrder"]);
    expect(order.indexOf("stackedBarGraph"), order.indexOf("pieChart") + 1);
  });
}
