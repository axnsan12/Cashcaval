import 'package:budget/database/tables.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/util/sliverWhenNear.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  testWidgets("a section comes with the scroll view and keeps its place", (tester) async {
    phoneScreen(tester, height: 800);
    Set<int> built = {};
    ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(MaterialApp(
      home: CustomScrollView(
        controller: scroll,
        slivers: [
          for (int i = 0; i < 40; i++)
            SliverWhenNear(
              extent: 100,
              sliver: SliverToBoxAdapter(
                child: Builder(builder: (context) {
                  built.add(i);
                  return SizedBox(height: 100, child: Text("Section $i"));
                }),
              ),
            ),
        ],
      ),
    ));
    // The screen holds 8, and the scroll view builds 250 ahead.
    expect(built, {for (int i = 0; i < 11; i++) i});
    expect(scroll.position.maxScrollExtent, 40 * 100 - 800);

    scroll.jumpTo(2000);
    await tester.pump();
    expect(tester.getTopLeft(find.text("Section 20")).dy, 0);
    expect(built.contains(35), false);
    // The others come while nothing moves, and nothing changes its place.
    await tester.pump(const Duration(milliseconds: 150));
    int first = built.length;
    expect(built.length, lessThan(40));
    await tester.pump(const Duration(seconds: 1));
    expect(built.length, greaterThan(first));
    expect(built, {for (int i = 0; i < 40; i++) i});
    expect(tester.getTopLeft(find.text("Section 20")).dy, 0);
    expect(scroll.position.maxScrollExtent, 40 * 100 - 800);
  });

  testWidgets("no section comes early while the page scrolls or something moves", (tester) async {
    phoneScreen(tester, height: 800);
    Set<int> built = {};
    Widget sections({required bool moving}) => MaterialApp(
          home: Column(
            children: [
              SizedBox(height: 10, child: moving ? const LinearProgressIndicator() : null),
              Expanded(
                child: CustomScrollView(
                  slivers: [
                    for (int i = 0; i < 80; i++)
                      SliverWhenNear(
                        extent: 100,
                        sliver: SliverToBoxAdapter(
                          child: Builder(builder: (context) {
                            built.add(i);
                            return const SizedBox(height: 100);
                          }),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
    await tester.pumpWidget(sections(moving: true));
    for (int i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    int opened = built.length;
    expect(opened, lessThan(13));

    await tester.pumpWidget(sections(moving: false));
    TestGesture finger = await tester.startGesture(const Offset(200, 600));
    for (int i = 0; i < 30; i++) {
      await finger.moveBy(const Offset(0, -5));
      await tester.pump(const Duration(milliseconds: 100));
    }
    // The finger has gone on by 150, which is less than two sections.
    expect(built.length, lessThan(opened + 3));
    await finger.up();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(built.length, 80);
  });

  Future<void> addRow(FinanceDatabase db, String name, DateTime date) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
            name: name,
            amount: -5,
            note: "",
            categoryFk: "food",
            walletFk: const Value("card"),
            paid: const Value(true),
            dateCreated: Value(date),
          ));

  testWidgets("the rows of a day come one after the other while the list scrolls", (tester) async {
    phoneScreen(tester, height: 800);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (int i = 0; i < 120; i++) {
        await addRow(db, "Row $i", DateTime(2026, 11, 30 - i ~/ 6, 20 - i % 6));
      }
    });
    ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    await pumpExternalApp(
      tester,
      Scaffold(
        body: Column(
          children: [
            // Keeps the days from coming early.
            const LinearProgressIndicator(),
            Expanded(
              child: CustomScrollView(
                controller: scroll,
                slivers: [TransactionEntries(DateTime(2026, 11, 1), DateTime(2026, 12, 1), listID: "rows-test")],
              ),
            ),
          ],
        ),
      ),
    );
    await settle(tester);
    // The page opens with the days near the screen.
    expect(find.byType(TransactionEntry, skipOffstage: false).evaluate().length, lessThan(25));
    Set<Key?> rows() => {
          for (Element e in find.byType(TransactionEntry, skipOffstage: false).evaluate()) e.widget.key,
        };
    int most = 0;
    // A fast fling goes on by about two rows in a frame.
    for (int i = 0; i < 40; i++) {
      Set<Key?> before = rows();
      scroll.jumpTo(scroll.offset + 110);
      await tester.pump(const Duration(milliseconds: 16));
      int added = rows().difference(before).length;
      if (added > most) most = added;
    }
    expect(most, greaterThan(0));
    expect(most, lessThanOrEqualTo(3));
  });

  testWidgets("a list of transactions shows every day on the way down", (tester) async {
    phoneScreen(tester, height: 800);
    FinanceDatabase db = await openTestDatabase(tester);
    DateTime newest = DateTime(2026, 11, 30, 12);
    await dbRun(tester, () async {
      for (int i = 0; i < 60; i++) await addRow(db, "Row $i", newest.subtract(Duration(days: i)));
    });
    await pumpExternalApp(
      tester,
      Scaffold(
        body: CustomScrollView(
          slivers: [TransactionEntries(DateTime(2026, 9, 1), DateTime(2026, 12, 1), listID: "days-test")],
        ),
      ),
    );
    await settle(tester);
    expect(find.text("Row 0"), findsOneWidget);
    // Every day shows on the way down, right below the one before it.
    for (int i = 0; i < 60; i++) {
      Finder row = find.text("Row $i");
      for (int steps = 0; row.hitTestable().evaluate().isEmpty; steps++) {
        expect(steps, lessThan(10), reason: "Row $i never came");
        await tester.dragFrom(const Offset(200, 600), const Offset(0, -150));
        await tester.pump();
      }
    }
  });
}
