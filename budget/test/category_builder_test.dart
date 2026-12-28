import 'package:budget/database/tables.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

class _Selects extends QueryInterceptor {
  int count = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) {
    count++;
    return executor.runSelect(statement, args);
  }
}

// An icon shows its category from the ones in memory, so that a list of categories runs no query for each row.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUp(() => loadTestSettings());

  Future<(FinanceDatabase, _Selects)> open(WidgetTester tester) async {
    _Selects selects = _Selects();
    FinanceDatabase db = await openTestDatabase(tester, interceptor: selects);
    await dbRun(tester, () => db.into(db.categories).insert(
        CategoriesCompanion.insert(categoryPk: const Value("books"), name: "Books", order: 1)));
    return (db, selects);
  }

  Widget icons() => Row(
        children: [
          for (String pk in ["food", "books"]) CategoryIcon(categoryPk: pk, size: 20, label: true),
        ],
      );

  Future<void> rename(WidgetTester tester, FinanceDatabase db, String pk, String name) async {
    await dbRun(tester, () => (db.update(db.categories)..where((c) => c.categoryPk.equals(pk)))
        .write(CategoriesCompanion(name: Value(name))));
    await settle(tester);
  }

  testWidgets("takes the category from memory and follows its changes", (tester) async {
    var (FinanceDatabase db, _Selects selects) = await open(tester);
    ValueNotifier<bool> shown = ValueNotifier(false);
    await pumpExternalApp(
      tester,
      WatchAllCategories(
        child: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: shown,
            builder: (context, value, _) => value ? icons() : const SizedBox(),
          ),
        ),
      ),
    );
    selects.count = 0;
    shown.value = true;
    await settle(tester);
    expect(find.text("Food"), findsOneWidget);
    expect(find.text("Books"), findsOneWidget);
    expect(selects.count, 0);

    await rename(tester, db, "books", "Novels");
    expect(find.text("Novels"), findsOneWidget);
    expect(find.text("Food"), findsOneWidget);
    // The one query for all categories.
    expect(selects.count, 1);
  });

  testWidgets("asks the database where nothing keeps the categories", (tester) async {
    var (FinanceDatabase db, _) = await open(tester);
    await pumpExternalApp(tester, Scaffold(body: icons()));
    expect(find.text("Books"), findsOneWidget);
    await rename(tester, db, "books", "Novels");
    expect(find.text("Novels"), findsOneWidget);
  });
}
