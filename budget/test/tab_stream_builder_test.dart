import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

class _CategoryQueries extends QueryInterceptor {
  int count = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) {
    if (statement.contains('"categories"')) count++;
    return executor.runSelect(statement, args);
  }
}

// A navigation tab that isn't on the screen reads nothing from the database until it is shown again.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets("a hidden tab reads the database again only when it is shown", (tester) async {
    await loadTestSettings();
    _CategoryQueries queries = _CategoryQueries();
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory().interceptWith(queries));
    global.database = db;
    Future<void> add(String name) => tester.runAsync(() => db
        .into(db.categories)
        .insert(CategoriesCompanion.insert(categoryPk: Value(name), name: name, order: 0)));
    await add("Food");

    Stream<int> count = (db.select(db.categories)).watch().map((rows) => rows.length);
    Widget app(int index) => MaterialApp(
          home: FadeIndexedStack(
            index: index,
            duration: Duration.zero,
            children: [
              TabStreamBuilder<int>(
                stream: count,
                builder: (context, snapshot) => Text("${snapshot.data ?? "-"} categories"),
              ),
              const Text("other tab"),
            ],
          ),
        );
    Finder shows(int n) => find.text("$n categories", skipOffstage: false);

    await tester.pumpWidget(app(0));
    await settle(tester);
    expect(shows(1), findsOneWidget);

    await add("Rent");
    await settle(tester);
    expect(shows(2), findsOneWidget);

    await tester.pumpWidget(app(1));
    await settle(tester);
    queries.count = 0;
    await add("Books");
    await add("Games");
    await settle(tester);
    expect(queries.count, 0);
    expect(shows(2), findsOneWidget);

    await tester.pumpWidget(app(0));
    await settle(tester);
    expect(shows(4), findsOneWidget);
    expect(queries.count, 1);

    // Nothing changed meanwhile, so the tab comes back with what it has.
    await tester.pumpWidget(app(1));
    await settle(tester);
    await tester.pumpWidget(app(0));
    await settle(tester);
    expect(queries.count, 1);

    await tester.pumpWidget(Container());
    // Drift closes a stream with a timer.
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => db.close());
  });

  testWidgets("a tab under a page reads the database once the page has closed, and one under a dialog at once",
      (tester) async {
    await loadTestSettings();
    _CategoryQueries queries = _CategoryQueries();
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory().interceptWith(queries));
    global.database = db;
    Future<void> add(String name) => tester.runAsync(() => db
        .into(db.categories)
        .insert(CategoriesCompanion.insert(categoryPk: Value(name), name: name, order: 0)));
    await add("Food");
    Stream<int> count = (db.select(db.categories)).watch().map((rows) => rows.length);
    GlobalKey<NavigatorState> navigator = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      navigatorObservers: [pagesOverTabs],
      home: FadeIndexedStack(
        index: 0,
        duration: Duration.zero,
        children: [
          TabStreamBuilder<int>(
            stream: count,
            builder: (context, snapshot) => Text("${snapshot.data ?? "-"} categories"),
          ),
        ],
      ),
    ));
    await settle(tester);
    Finder shows(int n) => find.text("$n categories", skipOffstage: false);
    expect(shows(1), findsOneWidget);

    unawaited(navigator.currentState!.push(MaterialPageRoute<void>(builder: (context) => const Text("page"))));
    await settle(tester);
    queries.count = 0;
    await add("Rent");
    await settle(tester);
    expect([queries.count, pagesOverTabs.cover.value], [0, true]);

    navigator.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(pumpEventQueue);
    expect(find.text("page"), findsOneWidget);
    expect([queries.count, pagesOverTabs.cover.value], [0, true]);
    await settle(tester);
    expect([queries.count, pagesOverTabs.cover.value], [1, false]);
    expect(shows(2), findsOneWidget);

    unawaited(showDialog<void>(
        context: navigator.currentContext!, builder: (context) => const AlertDialog(title: Text("dialog"))));
    await settle(tester);
    expect(find.text("dialog"), findsOneWidget);
    await add("Books");
    await settle(tester);
    expect(shows(3), findsOneWidget);

    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => db.close());
  });

  testWidgets("a new stream of a hidden tab waits too, and one outside a tab doesn't", (tester) async {
    ValueNotifier<bool> shown = ValueNotifier(false);
    Widget app(Stream<int> stream, {bool inTab = true}) {
      Widget child = TabStreamBuilder<int>(
        stream: stream,
        initialData: 0,
        builder: (context, snapshot) => Text("${snapshot.data}"),
      );
      return MaterialApp(home: inTab ? NavigationTab(shown: shown, child: child) : child);
    }

    await tester.pumpWidget(app(Stream.value(1)));
    await settle(tester);
    expect(find.text("0"), findsOneWidget);
    await tester.pumpWidget(app(Stream.value(2)));
    await settle(tester);
    expect(find.text("0"), findsOneWidget);
    shown.value = true;
    await settle(tester);
    expect(find.text("2"), findsOneWidget);

    await tester.pumpWidget(app(Stream.value(3), inTab: false));
    await settle(tester);
    expect(find.text("3"), findsOneWidget);
  });
}
