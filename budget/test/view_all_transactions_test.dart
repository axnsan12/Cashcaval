import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/pages/walletDetailsPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/periodCyclePicker.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// "View All Transactions" at the end of an account's page and of Summary. Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  // Summary shows the current month.
  setUp(() => loadTestSettings({
        "selectedWalletPk": "card",
        "selectedPeriodCycleType": CycleType.cycle.index,
      }));

  // Opens `page` and taps the button at its end. Returns the filters that the search opens with.
  Future<SearchFilters> viewAll(WidgetTester tester, Widget page) async {
    phoneScreen(tester, width: 400, height: 1400);
    await openTestDatabase(tester);
    await pumpAndOpen(tester, (context) async => pushRoute(context, page));
    await settle(tester);
    await tester.drag(
        find.byType(CustomScrollView).last, const Offset(0, -3000));
    await settle(tester);
    await tester.tap(find.byType(ViewAllTransactionsButton));
    await settle(tester);
    return tester
        .widget<TransactionsSearchPage>(find.byType(TransactionsSearchPage))
        .initialFilters!;
  }

  testWidgets("on an account's page opens the search over all time",
      (tester) async {
    SearchFilters filters = await viewAll(
        tester, WalletDetailsPage(wallet: testAllWallets.list.first));
    expect(filters.dateTimeRange, isNull);
    expect(filters.walletPks, ["card"]);
  });

  testWidgets("on Summary opens the search over the period of Summary",
      (tester) async {
    SearchFilters filters =
        await viewAll(tester, WalletDetailsPage(wallet: null));
    DateTime now = DateTime.now();
    expect(filters.dateTimeRange!.start, DateTime(now.year, now.month));
    expect(filters.walletPks, isEmpty);
  });
}
