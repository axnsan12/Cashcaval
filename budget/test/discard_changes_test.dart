import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/keyboardIntents.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete, openPopup;
import 'package:budget/widgets/settingsContainers.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/category_picker.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Leaving a transaction page asks "Discard Changes?" when a change would be lost, and only then. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  // A tap on a chip can also write the label's name in the note. The tests turn that off, so that only the
  // selection changes.
  setUp(() => loadTestSettings(
      {"selectedWalletPk": "card", "appendLabelToNote": false}));

  // Two tags, two people, two budgets, and "Lunch" with the tag "work" and the person "dan", excluded from the
  // budget "Trip".
  Future<FinanceDatabase> seed(WidgetTester tester,
      {bool paid = true, List<String>? excluded = const ["b-Trip"]}) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (var (int order, String name) in ["work", "fuel"].indexed) {
        await db.into(db.tags).insert(TagsCompanion.insert(
            tagPk: Value("t-$name"), name: name, order: order));
      }
      for (var (int order, String name) in ["dan", "maria"].indexed) {
        await db.into(db.people).insert(PeopleCompanion.insert(
            personPk: Value("p-$name"), name: name, order: order));
      }
      for (var (int order, String name) in ["Trip", "Monthly"].indexed) {
        await db.into(db.budgets).insert(BudgetsCompanion.insert(
            budgetPk: Value("b-$name"),
            name: name,
            amount: 100,
            startDate: DateTime(2026),
            endDate: DateTime(2026, 12, 31),
            periodLength: 1,
            order: order));
      }
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value("lunch"),
            name: "Lunch",
            amount: -25,
            note: "",
            categoryFk: "food",
            walletFk: Value("card"),
            dateCreated: Value(DateTime(2026, 3, 1, 12)),
            paid: Value(paid),
            budgetFksExclude: Value(excluded),
          ));
      await db.setTransactionTags("lunch", ["t-work"]);
      await db.setTransactionPeople("lunch", ["p-dan"]);
    });
    return db;
  }

  Future<void> open(WidgetTester tester, Widget page) async {
    phoneScreen(tester, height: 2600);
    await pumpAndOpen(tester, (context) => pushRoute(context, page));
  }

  Future<Transaction> openLunch(WidgetTester tester, FinanceDatabase db) async {
    Transaction lunch =
        await dbRun(tester, () => db.getTransactionFromPk("lunch"));
    await open(
      tester,
      AddTransactionPage(
        transaction: lunch,
        routesToPopAfterDelete: RoutesToPopAfterDelete.One,
      ),
    );
    return lunch;
  }

  Finder labelChip(LabelKind kind, String text) => find
      .descendant(
          of: find.byKey(ValueKey("labels-row-${kind.name}")),
          matching: find.widgetWithText(ChoiceChip, text))
      .last;

  Finder budgetChip(String name) => find
      .descendant(
          of: find.byType(BrowsableChips<Budget>),
          matching: find.widgetWithText(ChoiceChip, name))
      .last;

  Future<void> tapAll(WidgetTester tester, List<Finder> targets) async {
    for (Finder target in targets) {
      await tester.ensureVisible(target);
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(target);
      await settle(tester);
    }
  }

  // Goes back the way the system's back button does, and expects the page to ask first or to close.
  Future<void> expectLeaving(WidgetTester tester, Type page,
      {required bool asks}) async {
    await tester.runAsync(() => tester.binding.handlePopRoute());
    await settle(tester);
    expect(find.text("Discard Changes?"), asks ? findsOneWidget : findsNothing);
    expect(find.byType(page), asks ? findsOneWidget : findsNothing);
    if (asks) {
      await tester.tap(find.text("Discard"));
      await settle(tester);
      expect(find.byType(page), findsNothing);
    }
    expect(tester.takeException(), isNull);
  }

  group('Escape does what Back does', () {
    Future<void> pressEscape(WidgetTester tester) async {
      await tester.runAsync(() async => (keyboardIntents[EscapeIntent]!
              as CallbackAction<EscapeIntent>)
          .invoke(const EscapeIntent()));
      await settle(tester);
    }

    testWidgets('on a page with a change it asks, and in the question it cancels', (tester) async {
      await openLunch(tester, await seed(tester));
      await tapAll(tester, [labelChip(LabelKind.tag, "#fuel")]);
      await pressEscape(tester);
      expect(find.text("Discard Changes?"), findsOneWidget);
      await pressEscape(tester);
      expect(find.text("Discard Changes?"), findsNothing);
      expect(find.byType(AddTransactionPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('on a page without a change it closes the page', (tester) async {
      await openLunch(tester, await seed(tester));
      await pressEscape(tester);
      expect(find.text("Discard Changes?"), findsNothing);
      expect(find.byType(AddTransactionPage), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a question that needs an answer stays open', (tester) async {
      phoneScreen(tester);
      await pumpAndOpen(
        tester,
        (context) => openPopup(
          context,
          title: "Pick one",
          barrierDismissible: false,
          onSubmitLabel: "OK",
        ),
      );
      await pressEscape(tester);
      expect(find.text("Pick one"), findsOneWidget);
    });
  });

  group('editing a transaction', () {
    testWidgets('without a change the page closes', (tester) async {
      await openLunch(tester, await seed(tester));
      await expectLeaving(tester, AddTransactionPage, asks: false);
    });

    for (final (LabelKind kind, String saved, String other) in [
      (LabelKind.tag, "#work", "#fuel"),
      (LabelKind.person, "@dan", "@maria"),
    ]) {
      testWidgets('selecting a ${kind.name} asks', (tester) async {
        await openLunch(tester, await seed(tester));
        await tapAll(tester, [labelChip(kind, other)]);
        await expectLeaving(tester, AddTransactionPage, asks: true);
      });

      testWidgets('unselecting a saved ${kind.name} asks', (tester) async {
        await openLunch(tester, await seed(tester));
        await tapAll(tester, [labelChip(kind, saved)]);
        await expectLeaving(tester, AddTransactionPage, asks: true);
      });

      testWidgets('selecting a ${kind.name} and unselecting it again closes',
          (tester) async {
        await openLunch(tester, await seed(tester));
        await tapAll(tester, [labelChip(kind, other), labelChip(kind, other)]);
        await expectLeaving(tester, AddTransactionPage, asks: false);
      });
    }

    testWidgets('unselecting one of two saved tags and selecting it again closes',
        (tester) async {
      FinanceDatabase db = await seed(tester);
      await dbRun(
          tester, () => db.setTransactionTags("lunch", ["t-work", "t-fuel"]));
      await openLunch(tester, db);
      await tapAll(tester, [
        labelChip(LabelKind.tag, "#work"),
        labelChip(LabelKind.tag, "#work"),
      ]);
      await expectLeaving(tester, AddTransactionPage, asks: false);
    });

    testWidgets('a tag that also goes in the note and out again closes',
        (tester) async {
      await loadTestSettings(
          {"selectedWalletPk": "card", "appendLabelToNote": true});
      await openLunch(tester, await seed(tester));
      await tapAll(tester, [
        labelChip(LabelKind.tag, "#fuel"),
        labelChip(LabelKind.tag, "#fuel"),
      ]);
      await expectLeaving(tester, AddTransactionPage, asks: false);
    });

    testWidgets('excluding it from another budget asks', (tester) async {
      Transaction lunch = await openLunch(tester, await seed(tester));
      await tapAll(tester, [budgetChip("Monthly")]);
      // The transaction that the page was opened with keeps its own list.
      expect(lunch.budgetFksExclude, ["b-Trip"]);
      await expectLeaving(tester, AddTransactionPage, asks: true);
    });

    testWidgets('changing the excluded budgets back closes', (tester) async {
      await openLunch(tester, await seed(tester));
      await tapAll(tester, [
        budgetChip("Monthly"),
        budgetChip("Trip"),
        budgetChip("Trip"),
        budgetChip("Monthly"),
      ]);
      await expectLeaving(tester, AddTransactionPage, asks: false);
    });

    for (final (int taps, bool asks) in [(1, true), (2, false)]) {
      testWidgets(
          'switching Include Amount $taps times ${asks ? "asks" : "closes"}',
          (tester) async {
        await openLunch(
            tester, await seed(tester, paid: false, excluded: null));
        Finder include = find
            .descendant(
                of: find.widgetWithText(
                    SettingsContainerSwitch, "Include Amount"),
                matching: find.byType(Switch))
            .first;
        await tapAll(tester, [for (int i = 0; i < taps; i++) include]);
        await expectLeaving(tester, AddTransactionPage, asks: asks);
      });
    }
  });

  group('adding a transaction', () {
    Widget page({String? notes}) => AddTransactionPage(
          startInitialAddTransactionSequence: false,
          selectedNotes: notes,
          routesToPopAfterDelete: RoutesToPopAfterDelete.None,
        );

    testWidgets('selecting a tag asks', (tester) async {
      await seed(tester);
      await open(tester, page());
      await tapAll(tester, [labelChip(LabelKind.tag, "#fuel")]);
      await expectLeaving(tester, AddTransactionPage, asks: true);
    });

    testWidgets('a tag that the note it opened with names closes',
        (tester) async {
      await seed(tester);
      await open(tester, page(notes: "Station #fuel "));
      expect(tester.widget<ChoiceChip>(labelChip(LabelKind.tag, "#fuel")).selected,
          isTrue);
      await expectLeaving(tester, AddTransactionPage, asks: false);
    });
  });

  group('the composite editor', () {
    CompositeItemDraft item(String name) => CompositeItemDraft(
          name: name,
          amount: -5,
          kind: CompositeItemKind.expense,
          categoryPk: "food",
          tagPks: ["t-work", "t-fuel"],
          personPks: ["p-dan"],
        );

    Future<FinanceDatabase> openEditor(WidgetTester tester,
        {bool withItems = true, String? categoryPk}) async {
      FinanceDatabase db = await seed(tester);
      await dbRun(
          tester,
          () => db.into(db.categories).insert(CategoriesCompanion.insert(
              categoryPk: Value("home"), name: "Home", order: 1)));
      CompositeDraft draft = CompositeDraft(
        name: "Mall ",
        walletPk: "card",
        date: DateTime(2026, 3, 2, 12),
        items: withItems ? [item("Jacket"), item("Snack")] : [],
        categoryPk: categoryPk,
      );
      if (withItems) {
        draft = await dbRun(tester, () async {
          await saveComposite(db, draft);
          return (await loadCompositeDraft(db, draft.compositePk!))!;
        });
      }
      await open(tester, CompositeTransactionPage(draft: draft));
      return db;
    }

    // Picks a category for the whole receipt, in the editor's header.
    Future<void> pickCategory(WidgetTester tester, String categoryPk) async {
      await tester.tap(find.byKey(const ValueKey("composite-category")));
      await settle(tester);
      await tester.tap(categoryInPicker(categoryPk));
      await settle(tester);
    }

    // Deletes the category "home" while the editor is open. The deletion isn't awaited, because the
    // page's own queries need the test's clock to go on.
    Future<void> deleteWhileOpen(WidgetTester tester, FinanceDatabase db) async {
      bool deleted = false;
      db.deleteCategory("home", 1).then((_) => deleted = true);
      for (int i = 0; i < 10 && !deleted; i++) {
        await settle(tester);
      }
      expect(deleted, isTrue);
      await settle(tester);
    }

    for (final (String name, bool withItems) in [
      ("a saved one", true),
      // Its title still ends in a space, which the page takes off.
      ("a new one", false),
    ]) {
      testWidgets('without a change $name closes', (tester) async {
        await openEditor(tester, withItems: withItems);
        await expectLeaving(tester, CompositeTransactionPage, asks: false);
      });
    }

    testWidgets('unselecting a shared tag asks', (tester) async {
      await openEditor(tester);
      await tapAll(tester, [labelChip(LabelKind.tag, "#work")]);
      await expectLeaving(tester, CompositeTransactionPage, asks: true);
    });

    testWidgets('selecting a shared person asks', (tester) async {
      await openEditor(tester);
      await tapAll(tester, [labelChip(LabelKind.person, "@maria")]);
      await expectLeaving(tester, CompositeTransactionPage, asks: true);
    });

    testWidgets('unselecting a shared tag and selecting it again closes',
        (tester) async {
      await openEditor(tester);
      await tapAll(tester, [
        labelChip(LabelKind.tag, "#work"),
        labelChip(LabelKind.tag, "#work"),
      ]);
      await expectLeaving(tester, CompositeTransactionPage, asks: false);
    });

    testWidgets('a tag for the items to come asks', (tester) async {
      await openEditor(tester, withItems: false);
      await tapAll(tester, [labelChip(LabelKind.tag, "#fuel")]);
      await expectLeaving(tester, CompositeTransactionPage, asks: true);
    });

    testWidgets('a category for the receipt asks', (tester) async {
      await openEditor(tester);
      await pickCategory(tester, "home");
      await expectLeaving(tester, CompositeTransactionPage, asks: true);
    });

    testWidgets('picking the category that the receipt has closes', (tester) async {
      await openEditor(tester, categoryPk: "home");
      await pickCategory(tester, "food");
      await pickCategory(tester, "home");
      await expectLeaving(tester, CompositeTransactionPage, asks: false);
    });

    testWidgets('deleting the category of the receipt meanwhile closes', (tester) async {
      FinanceDatabase db = await openEditor(tester, categoryPk: "home");
      // The page takes the deleted category off the receipt by itself.
      await deleteWhileOpen(tester, db);
      await expectLeaving(tester, CompositeTransactionPage, asks: false);
    });

    testWidgets('a change before the category is deleted still asks', (tester) async {
      FinanceDatabase db = await openEditor(tester, categoryPk: "home");
      await tapAll(tester, [labelChip(LabelKind.tag, "#work")]);
      await deleteWhileOpen(tester, db);
      await expectLeaving(tester, CompositeTransactionPage, asks: true);
    });

    testWidgets('another title asks', (tester) async {
      await openEditor(tester);
      await tester.enterText(find.widgetWithText(TextField, "Mall"), "Shops");
      await settle(tester);
      await expectLeaving(tester, CompositeTransactionPage, asks: true);
    });
  });
}
