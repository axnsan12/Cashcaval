import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/struct/external/newRowAsks.dart' show NewRowNotifier;
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:drift/drift.dart' show QueryInterceptor;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'matching_fixture.dart';
import 'settle_io.dart';
import 'widget_harness.dart';

// Shared setup of the review queue screen tests: the accounts of MatchingFixture, dates counted
// back from today, and an app with Cashcaval's English strings and a snackbar host. Data is invented.

// Stands in for the system notifications of new bank rows, which tests have no plugin for.
class SilentNewRowNotifier implements NewRowNotifier {
  @override
  Future<void> post(
    ExternalAccount account,
    ExternalTransaction row, {
    required bool candidate,
  }) async {}
  @override
  Future<void> withdraw(String externalTransactionPk) async {}
}

TransactionWallet _wallet(String pk, String name, int order, String currency) =>
    TransactionWallet(
      walletPk: pk,
      name: name,
      colour: "#ff0000",
      dateCreated: DateTime(2026),
      order: order,
      currency: currency,
      decimals: 2,
      archived: false,
    );

final List<TransactionWallet> _wallets = [
  _wallet("card", "Card", 0, "ron"),
  _wallet("cash", "Cash", 1, "ron"),
  _wallet("pending", "Pending reimbursements", 2, "ron"),
  _wallet("savings", "Savings", 3, "ron"),
  _wallet("euro", "Euro", 4, "eur"),
];

// The fixture's accounts, as the app's providers hold them.
final AllWallets reviewWallets = AllWallets(
  list: _wallets,
  indexedByPk: {for (TransactionWallet w in _wallets) w.walletPk: w},
);

final DateTime _today = DateTime.now();

// Returns the day `days` before today, at midnight.
DateTime daysAgo(int days) =>
    DateTime(_today.year, _today.month, _today.day).subtract(Duration(days: days));

// Runs database work outside the fake clock and returns its result.
Future<T> dbWork<T>(WidgetTester tester, Future<T> Function() work) async =>
    (await tester.runAsync(work)) as T;

// The same while a page with streams is open. After the first write, the page reads the database on the fake clock, and a
// second write of `work` would wait for that read forever. This lets frames go on until `work` is through.
Future<T> dbWorkBehind<T>(WidgetTester tester, Future<T> Function() work) async {
  late T result;
  bool done = false;
  work().then((value) {
    result = value;
    done = true;
  });
  await settleIo(tester, until: () async => done);
  return result;
}

// Pumps frames until database work and the engine's runs settle.
Future<void> settleLong(WidgetTester tester, {int rounds = 14}) =>
    settle(tester, rounds: rounds);

// Sets up the fixture in the test's database, with Match from 60 days back, and closes it after the
// test.
Future<MatchingFixture> openReviewFixture(
  WidgetTester tester, {
  QueryInterceptor? interceptor,
}) async {
  MatchingFixture f = MatchingFixture();
  await tester.runAsync(
      () => f.setUp(matchFrom: daysAgo(60), interceptor: interceptor));
  addTearDown(() async {
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => f.db.close());
  });
  return f;
}

// Shows a page with an "open" button that runs `open`, and taps it. The app has Cashcaval's strings in `locale`,
// the fixture's accounts or `wallets`, and a snackbar host, at `textScale`. `observers` watch its navigator.
Future<void> pumpAndRun(
  WidgetTester tester,
  Future<void> Function(BuildContext context) open, {
  double textScale = 1,
  Size size = const Size(400, 2000),
  List<NavigatorObserver> observers = const [],
  AllWallets? wallets,
  Locale locale = const Locale("en"),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    EasyLocalization(
      supportedLocales: {const Locale("en"), locale}.toList(),
      startLocale: locale,
      fallbackLocale: const Locale("en"),
      saveLocale: false,
      path: "unused",
      assetLoader: const AppTranslations(),
      child: Builder(
        builder: (context) => MultiProvider(
          providers: [
            Provider<AllWallets>.value(value: wallets ?? reviewWallets),
            Provider<AllTags>.value(value: AllTags(list: [], byTransactionPk: {})),
            Provider<AllPeople>.value(
              value: AllPeople(list: [], byTransactionPk: {}),
            ),
          ],
          child: MaterialApp(
            navigatorKey: navigatorKey,
            navigatorObservers: observers,
            theme: getLightTheme(),
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: Stack(children: [child!, GlobalSnackbar(key: snackbarKey)]),
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => open(context),
                  child: const Text("open"),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await settleLong(tester, rounds: 4);
  await tester.tap(find.text("open"));
  await settleLong(tester);
}

// Pushes `page` through pumpAndRun.
Future<void> pumpAndPush(
  WidgetTester tester,
  Widget page, {
  double textScale = 1,
  Size size = const Size(400, 2000),
  Locale locale = const Locale("en"),
}) =>
    pumpAndRun(
      tester,
      (context) async {
        await pushRoute(context, page);
      },
      textScale: textScale,
      size: size,
      locale: locale,
    );

// Taps the first widget with `key` after scrolling it into view, and lets the result settle.
Future<void> tapKey(WidgetTester tester, String key) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)).first);
  await settleLong(tester, rounds: 2);
  await tester.tap(find.byKey(ValueKey(key)).first);
  await settleLong(tester);
}
