import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addButton.dart';
import 'package:budget/pages/objectivePage.dart';
import 'package:budget/pages/objectivesListPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

TransactionWallet wallet(String pk) {
  return TransactionWallet(
    walletPk: pk,
    name: "Account " + pk,
    colour: "#ff0000",
    dateCreated: DateTime(2026),
    order: 0,
    currency: "usd",
    decimals: 2,
    archived: false,
  );
}

Future<void> pumpFrames(WidgetTester tester) async {
  for (int i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  group('exampleGoals', () {
    test('a savings goal and a loan payment goal in the primary account',
        () async {
      await loadTestSettings({"selectedWalletPk": "main"});
      DateTime now = DateTime(2026, 12, 14, 9);
      List<ExampleGoal> examples = exampleGoals(now: now);
      expect(examples.map((e) => e.objective.name),
          ["example-goal-savings", "example-goal-loan"]);
      for (ExampleGoal example in examples) {
        expect(example.objective.type, ObjectiveType.goal);
        expect(example.objective.walletFk, "main");
        expect(example.objective.endDate, isNull);
        // Each card shows a partly filled bar.
        expect(example.totalAmount, greaterThan(0));
        expect(example.totalAmount, lessThan(example.objective.amount));
        expect(example.numberTransactions, greaterThan(0));
        expect(example.objective.dateCreated.isBefore(now), isTrue);
      }
      expect(examples[0].objective.income, isTrue);
      expect(examples[1].objective.income, isFalse);
      // Fixed values, so the page looks the same on every visit.
      expect(exampleGoals(now: now).map((e) => e.totalAmount),
          examples.map((e) => e.totalAmount));
    });
  });

  group('Goals page', () {
    late FinanceDatabase db;

    Future<void> pumpGoals(WidgetTester tester,
        {Future<void> Function(FinanceDatabase db)? seed}) async {
      await loadTestSettings({"selectedWalletPk": "0"});
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      if (seed != null) {
        await tester.runAsync(() async {
          await seed(db);
        });
      }
      // Wide enough for the test font to leave room for the transaction
      // count, narrow enough for one column.
      tester.view.physicalSize = const Size(700, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<AllWallets>.value(
              value: AllWallets(
                  list: [wallet("0")], indexedByPk: {"0": wallet("0")})),
          Provider<AllTags>.value(
              value: AllTags(list: [], byTransactionPk: {})),
          Provider<AllPeople>.value(
            value: AllPeople(list: [], byTransactionPk: {}),
          ),
        ],
        child: MaterialApp(
          theme: getLightTheme(),
          home: ObjectivesListPage(backButton: true),
        ),
      ));
      await pumpFrames(tester);
    }

    Future<void> closePage(WidgetTester tester) async {
      // Unmounts the streams and closes the database inside the fake clock,
      // so drift's cleanup timers run before the test ends.
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
      db.close();
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('with no goals: the add card, then two greyed examples',
        (tester) async {
      await pumpGoals(tester);
      expect(find.byType(AddButton), findsOneWidget);
      expect(find.text("example-goals"), findsOneWidget);
      expect(find.text("example-goal-savings"), findsOneWidget);
      expect(find.text("example-goal-loan"), findsOneWidget);
      expect(find.text("24 transactions"), findsOneWidget);
      expect(find.text("8 transactions"), findsOneWidget);
      expect(find.textContaining("3,000"), findsOneWidget);
      expect(find.textContaining("6,000"), findsOneWidget);
      double top(Finder finder) => tester.getTopLeft(finder).dy;
      expect(top(find.byType(AddButton)),
          lessThan(top(find.text("example-goals"))));
      expect(top(find.text("example-goals")),
          lessThan(top(find.text("example-goal-savings"))));
      expect(top(find.text("example-goal-savings")),
          lessThan(top(find.text("example-goal-loan"))));
      for (String name in ["example-goal-savings", "example-goal-loan"]) {
        Finder card = find.ancestor(
            of: find.text(name), matching: find.byType(ObjectiveContainer));
        expect(tester.widget<ObjectiveContainer>(card).demoObjective, isTrue);
        expect(
            find.descendant(
                of: card,
                matching: find.byWidgetPredicate(
                    (w) => w is Opacity && w.opacity == 0.25)),
            findsOneWidget);
        expect(
            find.descendant(
                of: card,
                matching: find.byWidgetPredicate(
                    (w) => w is IgnorePointer && w.ignoring)),
            findsWidgets);
      }
      expect(tester.takeException(), isNull);
      await closePage(tester);
    });

    testWidgets('a tap on an example does nothing', (tester) async {
      await pumpGoals(tester);
      await tester.tap(find.text("example-goal-savings"), warnIfMissed: false);
      await pumpFrames(tester);
      expect(find.byType(ObjectivePage), findsNothing);
      expect(find.text("example-goal-savings"), findsOneWidget);
      await closePage(tester);
    });

    testWidgets('a real goal replaces the examples', (tester) async {
      await pumpGoals(tester, seed: (db) async {
        await db.into(db.objectives).insert(ObjectivesCompanion.insert(
              objectivePk: Value("g"),
              name: "Bicycle",
              amount: 500,
              order: 0,
              walletFk: Value("0"),
            ));
      });
      expect(find.text("Bicycle"), findsOneWidget);
      expect(find.text("example-goals"), findsNothing);
      expect(find.text("example-goal-savings"), findsNothing);
      expect(find.byType(AddButton), findsOneWidget);
      await closePage(tester);
    });
  });
}
