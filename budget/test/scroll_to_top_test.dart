import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/transactionsListPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// A tap on the open tab scrolls its page to the very top, also on pages whose header and list are scroll
// views of their own (NestedScrollView). Data is invented.

// Returns the scroll position of every vertical list on the screen.
List<double> offsets(WidgetTester tester) => [
      for (ScrollableState scrollable
          in tester.stateList<ScrollableState>(find.byType(Scrollable)))
        if (scrollable.position.axis == Axis.vertical)
          scrollable.position.pixels,
    ];

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  // Rows that grow after they have left the screen, as when their transactions change.
  for (bool nested in [false, true]) {
    for (int frame in [16, 60]) {
      testWidgets(
          "a ${nested ? "nested " : ""}list whose rows grew scrolls to its first row with frames of $frame ms",
          (tester) async {
        phoneScreen(tester, width: 360, height: 731);
        ValueNotifier<double> height = ValueNotifier(50);
        GlobalKey<PageFrameworkState> page = GlobalKey();
        Widget rows() => SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, i) => ValueListenableBuilder(
                  valueListenable: height,
                  builder: (context, height, _) =>
                      SizedBox(height: height, child: Text("Row $i")),
                ),
                childCount: 200,
              ),
            );
        await tester.pumpWidget(MaterialApp(
          theme: getLightTheme(),
          home: PageFramework(
            key: page,
            title: "Page",
            slivers: nested ? const [] : [rows()],
            customScrollViewBuilder: nested == false
                ? null
                : (controller, physics, appBar) => NestedScrollView(
                      controller: controller,
                      headerSliverBuilder: (_, __) => [appBar],
                      body: CustomScrollView(slivers: [rows()]),
                    ),
          ),
        ));
        for (int i = 0; i < 5; i++) {
          await tester.dragFrom(const Offset(180, 650), const Offset(0, -600));
          await tester.pumpAndSettle();
        }
        height.value = 73;
        await tester.pumpAndSettle();

        page.currentState!.scrollToTop();
        for (int i = 0; i < 2000 ~/ frame; i++) {
          await tester.pump(Duration(milliseconds: frame));
        }
        expect(offsets(tester), everyElement(0));
        expect(find.text("Row 0"), findsOneWidget);
      });
    }
  }

  testWidgets("a finger on the list keeps it where it is", (tester) async {
    phoneScreen(tester, width: 360, height: 731);
    GlobalKey<PageFrameworkState> page = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      theme: getLightTheme(),
      home: PageFramework(
        key: page,
        title: "Page",
        listWidgets: [
          for (int i = 0; i < 100; i++) SizedBox(height: 50, child: Text("$i")),
        ],
      ),
    ));
    await tester.dragFrom(const Offset(180, 650), const Offset(0, -600));
    await tester.pumpAndSettle();
    page.currentState!.scrollToTop();
    await tester.pump(const Duration(milliseconds: 16));
    TestGesture finger = await tester.startGesture(const Offset(180, 400));
    for (int i = 0; i < 5; i++) {
      await finger.moveBy(const Offset(0, -30));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(offsets(tester).single, greaterThan(100));
    await finger.up();
    await tester.pumpAndSettle();
  });

  testWidgets("Transactions scrolls to the top", (tester) async {
    phoneScreen(tester, width: 384, height: 853);
    FinanceDatabase db = await openTestDatabase(tester);
    DateTime now = DateTime.now();
    await dbRun(tester, () async {
      for (int i = 0; i < 60; i++) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              name: "Row $i",
              amount: -10.0 - i,
              note: "",
              categoryFk: "food",
              walletFk: const Value("card"),
              paid: const Value(true),
              // Up to today, because later rows start collapsed.
              dateCreated: Value(DateTime(now.year, now.month, 1 + i % now.day, 12)),
            ));
      }
    });
    GlobalKey<TransactionsListPageState> page = GlobalKey();
    await pumpExternalApp(tester, TransactionsListPage(key: page));
    await settle(tester);
    for (int i = 0; i < 4; i++) {
      await tester.dragFrom(const Offset(180, 700), const Offset(0, -500));
      await settle(tester);
    }
    expect(offsets(tester), everyElement(greaterThan(0)));
    page.currentState!.scrollToTop();
    await settle(tester);
    expect(offsets(tester), everyElement(0));
  });
}
