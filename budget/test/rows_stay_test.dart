import 'dart:async';

import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// After a write, a list of transactions builds only the rows again whose data changed.

final DateTime _day = DateTime(2026, 11, 3, 12);

Future<void> _add(FinanceDatabase db, String pk, {double amount = -5, String? compositePk, int minutes = 0}) =>
    db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value(pk),
          name: "Row $pk",
          amount: amount,
          note: "",
          categoryFk: "food",
          walletFk: const Value("card"),
          paid: const Value(true),
          dateCreated: Value(_day.subtract(Duration(minutes: minutes))),
          compositeFk: Value(compositePk),
          compositeOrder: Value(compositePk == null ? null : 0),
        ));

Future<void> _setAmount(FinanceDatabase db, String pk, double amount) =>
    (db.update(db.transactions)..where((t) => t.transactionPk.equals(pk)))
        .write(TransactionsCompanion(amount: Value(amount)));

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  // Runs `action` and returns the transactions whose rows were built meanwhile.
  Future<Set<String>> builtDuring(Future<void> Function() action) async {
    Set<String> built = {};
    RebuildDirtyWidgetCallback? previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      Widget widget = element.widget;
      if (widget is TransactionEntry) built.add(widget.transaction.transactionPk);
    };
    try {
      await action();
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    return built;
  }

  Future<(FinanceDatabase, StateSetter)> openList(
    WidgetTester tester, {
    TransactionEntriesRenderType type = TransactionEntriesRenderType.implicitlyAnimatedSlivers,
  }) async {
    phoneScreen(tester, height: 1600);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (int i = 0; i < 8; i++) await _add(db, "t$i", minutes: i);
      await db.into(db.compositeTransactions).insert(CompositeTransactionsCompanion.insert(
          compositePk: const Value("receipt"), name: "Market"));
      await _add(db, "bread", compositePk: "receipt", minutes: 100);
      await _add(db, "milk", compositePk: "receipt", minutes: 100);
    });
    bool slivers = type == TransactionEntriesRenderType.implicitlyAnimatedSlivers;
    late StateSetter rebuildPage;
    await pumpExternalApp(
      tester,
      WatchAllComposites(
        child: WatchAllLinks(
          child: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                rebuildPage = setState;
                Widget list = TransactionEntries(_day.subtract(const Duration(days: 1)),
                    _day.add(const Duration(days: 1)),
                    listID: "rows-stay-test", renderType: type);
                return slivers ? CustomScrollView(slivers: [list]) : SingleChildScrollView(child: list);
              },
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(find.text("Row t0"), findsOneWidget);
    expect(find.text("Row t7"), findsOneWidget);
    return (db, rebuildPage);
  }

  for (TransactionEntriesRenderType type in [
    TransactionEntriesRenderType.implicitlyAnimatedSlivers,
    TransactionEntriesRenderType.implicitlyAnimatedNonSlivers,
  ]) {
    testWidgets("a write builds only the changed row and its neighbours again (${type.name})", (tester) async {
      var (FinanceDatabase db, _) = await openList(tester, type: type);
      Set<String> built = await builtDuring(() async {
        await dbRun(tester, () => _setAmount(db, "t3", -77));
        await settle(tester);
      });
      expect(find.textContaining("77"), findsWidgets);
      // The neighbours know the transaction next to them, for the shape of a selection.
      expect(built, {"t2", "t3", "t4"});
    });
  }

  testWidgets("a new row and a deleted one leave the others alone", (tester) async {
    var (FinanceDatabase db, _) = await openList(tester);
    Set<String> built = await builtDuring(() async {
      await dbRun(tester, () => _add(db, "new", minutes: -1));
      await settle(tester);
    });
    expect(find.text("Row new"), findsOneWidget);
    expect(built, {"new", "t0"});

    built = await builtDuring(() async {
      await dbRun(tester, () => (db.delete(db.transactions)..where((t) => t.transactionPk.equals("t5"))).go());
      await settle(tester);
    });
    expect(find.text("Row t5"), findsNothing);
    expect(built.difference({"t4", "t5", "t6"}), isEmpty);
  });

  testWidgets("a changed setting reaches every row", (tester) async {
    var (_, StateSetter rebuildPage) = await openList(tester);
    Set<String> built = await builtDuring(() async {
      appStateSettings["outlinedIcons"] = true;
      rebuildPage(() {});
      await settle(tester);
    });
    expect(built, containsAll([for (int i = 0; i < 8; i++) "t$i"]));
  });

  test("a write that changes no composite, link, tag or person emits none of them again", () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    addTearDown(db.close);
    await db.into(db.wallets).insert(
        WalletsCompanion.insert(walletPk: const Value("card"), name: "Card", order: 0, currency: const Value("ron")));
    await db.into(db.categories).insert(
        CategoriesCompanion.insert(categoryPk: const Value("food"), name: "Food", order: 0));
    await db.into(db.compositeTransactions).insert(
        CompositeTransactionsCompanion.insert(compositePk: const Value("receipt"), name: "Market"));
    await _add(db, "bread", compositePk: "receipt");
    await _add(db, "shoes", amount: -80);
    await _add(db, "refund", amount: 30);
    await (db.update(db.transactions)..where((t) => t.transactionPk.equals("refund"))).write(
        const TransactionsCompanion(
            linkedTransactionFk: Value("shoes"), linkType: Value(TransactionLinkType.refund)));
    await db.into(db.tags).insert(TagsCompanion.insert(tagPk: const Value("trip"), name: "trip", order: 0));
    await db.into(db.people).insert(PeopleCompanion.insert(personPk: const Value("ana"), name: "Ana", order: 0));
    await db.into(db.transactionToTagLinks).insert(TransactionToTagLinksCompanion.insert(
        transactionPk: const Value("shoes"), tagPk: const Value("trip")));
    await db.into(db.transactionToPersonLinks).insert(TransactionToPersonLinksCompanion.insert(
        transactionPk: const Value("shoes"), personPk: const Value("ana")));

    Map<String, List<Object>> seen = {"composites": [], "links": [], "tags": [], "people": []};
    List<StreamSubscription<Object>> subscriptions = [
      watchAllCompositesIndexed(db).listen(seen["composites"]!.add),
      watchAllLinks(db).listen(seen["links"]!.add),
      db.watchAllTagsIndexed().listen(seen["tags"]!.add),
      db.watchAllPeopleIndexed().listen(seen["people"]!.add),
    ];
    addTearDown(() => Future.wait([for (StreamSubscription<Object> s in subscriptions) s.cancel()]));
    Map<String, int> counts() => {for (var e in seen.entries) e.key: e.value.length};
    await pumpEventQueue();
    expect(counts(), {"composites": 1, "links": 1, "tags": 1, "people": 1});

    await _add(db, "taxi");
    // Saving a page writes the labels of its transaction again.
    await db.customUpdate("UPDATE transaction_to_tag_links SET tag_pk = tag_pk", updates: {db.transactionToTagLinks});
    await db.customUpdate("UPDATE people SET name = name", updates: {db.people});
    await pumpEventQueue();
    expect(counts(), {"composites": 1, "links": 1, "tags": 1, "people": 1});

    await _setAmount(db, "bread", -6);
    await _setAmount(db, "refund", 35);
    await (db.update(db.tags)..where((t) => t.tagPk.equals("trip")))
        .write(const TagsCompanion(name: Value("journey")));
    await (db.delete(db.transactionToPersonLinks)).go();
    await pumpEventQueue();
    for (List<Object> values in seen.values) expect(values.length, greaterThan(1));
    expect((seen["composites"]!.last as AllComposites).totals["receipt"], -6);
    expect((seen["links"]!.last as AllLinks).backByTarget["shoes"]!.amount, closeTo(35, 0.001));
    expect((seen["tags"]!.last as AllTags).forTransaction("shoes").single.name, "journey");
    expect((seen["people"]!.last as AllPeople).forTransaction("shoes"), isEmpty);
  });
}
