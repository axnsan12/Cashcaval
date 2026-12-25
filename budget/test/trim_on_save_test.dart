import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show cleanupNoteStringWithURLs, pushRoute;
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/addCategoryPage.dart';
import 'package:budget/pages/addObjectivePage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/pages/billSplitter.dart';
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settingsTables.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/selectedTransactionsAppBar.dart' show editSelectedTransactionsNote;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Text that the user typed is stored without the whitespace around it. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  const String page = "https://example.com/menu";
  const String file = "https://drive.google.com/file/d/abcdefghij12/view?usp=drivesdk";

  Future<Transaction> insert(WidgetTester tester, FinanceDatabase db,
      {String name = "Lunch", String note = ""}) =>
      dbRun(tester, () async {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: const Value("lunch"),
              name: name,
              amount: -25,
              note: note,
              categoryFk: "food",
              walletFk: const Value("card"),
              dateCreated: Value(DateTime(2026, 3, 1, 12)),
            ));
        return db.getTransactionFromPk("lunch");
      });

  Future<Transaction> stored(WidgetTester tester, FinanceDatabase db) =>
      dbRun(tester, () => db.getTransactionFromPk("lunch"));

  group("what the database stores", () {
    testWidgets("a saved transaction", (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      Transaction lunch = await insert(tester, db);
      await dbRun(
          tester,
          () async => db.createOrUpdateTransaction(lunch.copyWith(
              name: "\n Lunch  out \t", note: "\n  With Ana,\n\n and Dan \n ")));
      Transaction saved = await stored(tester, db);
      expect(saved.name, "Lunch  out");
      expect(saved.note, "With Ana,\n\n and Dan");
    });

    testWidgets("the title and the note of several transactions", (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      Transaction lunch = await insert(tester, db);
      await dbRun(tester, () => db.changeTransactionsTitle([lunch], " Dinner "));
      expect((await stored(tester, db)).name, "Dinner");
      await dbRun(tester, () => db.changeTransactionsNote([lunch], "Paid by card\n"));
      expect((await stored(tester, db)).note, "Paid by card");
    });

    testWidgets("a receipt and its items", (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      CompositeItemDraft item(String name, String note) => CompositeItemDraft(
          name: name, note: note, amount: -5, kind: CompositeItemKind.expense, categoryPk: "food");
      String pk = (await dbRun(
          tester,
          () => saveComposite(
              db,
              CompositeDraft(
                name: " Market ",
                note: "Paid by card \n",
                walletPk: "card",
                date: DateTime(2026, 3, 1),
                items: [item(" Bread", "\nRye "), item("Milk ", "2 bottles")],
              ))))!;
      CompositeTransaction header =
          await dbRun(tester, () => db.select(db.compositeTransactions).getSingle());
      expect((header.name, header.note), ("Market", "Paid by card"));
      List<Transaction> items = await dbRun(tester, () => itemsOf(db, pk));
      expect([for (Transaction t in items) (t.name, t.note)], [("Bread", "Rye"), ("Milk", "2 bottles")]);
    });

    testWidgets("an import keeps the text of the file", (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      Transaction lunch = await insert(tester, db);
      await dbRun(tester, () => db.createBatchTransactionsOnly([
            lunch.copyWith(transactionPk: "imported", name: "Lunch ", note: " From a file\n").toCompanion(false)
          ]));
      Transaction imported = await dbRun(tester, () => db.getTransactionFromPk("imported"));
      expect((imported.name, imported.note), ("Lunch ", " From a file\n"));
    });

    testWidgets("a custom currency", (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await dbRun(tester, () => addCustomCurrency(db, " gold "));
      expect((await dbRun(tester, () => db.select(db.customCurrencies).getSingle())).currencyCode, "gold");
    });
  });

  test("the note in a list names the site of a link at its end", () {
    expect(cleanupNoteStringWithURLs("Lunch\n$page"), "Lunch\nexample.com");
    expect(cleanupNoteStringWithURLs("$page and $file"), "example.com and drive.google.com");
  });

  group("the page of a transaction", () {
    Future<void> open(WidgetTester tester, Transaction transaction) async {
      phoneScreen(tester, height: 2600);
      await pumpAndOpen(
        tester,
        (context) => pushRoute(
          context,
          AddTransactionPage(
            transaction: transaction,
            routesToPopAfterDelete: RoutesToPopAfterDelete.One,
          ),
        ),
      );
    }

    Finder noteField() => find.descendant(
        of: find.byType(TransactionNotesTextInput), matching: find.byType(EditableText));

    String shownNote(WidgetTester tester) => tester.widget<EditableText>(noteField()).controller.text;

    Future<void> expectClosesOnBack(WidgetTester tester) async {
      await tester.runAsync(() => tester.binding.handlePopRoute());
      await settle(tester);
      expect(find.text("Discard Changes?"), findsNothing);
      expect(find.byType(AddTransactionPage), findsNothing);
      expect(tester.takeException(), isNull);
    }

    Future<void> save(WidgetTester tester) async {
      await tester.tap(find.text("Save Changes").last);
      await settle(tester);
      await dismissSnackbars(tester);
    }

    testWidgets("doesn't take stored whitespace for a change", (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await open(tester, await insert(tester, db, name: " Lunch ", note: "With Ana \n"));
      await expectClosesOnBack(tester);
    });

    testWidgets("keeps a space at the end while the note is typed, and saves without it", (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await open(tester, await insert(tester, db, note: "With"));
      await tester.enterText(noteField(), "With ");
      await settle(tester);
      expect(shownNote(tester), "With ");
      expect(tester.widget<EditableText>(noteField()).controller.selection.end, 5);
      await tester.enterText(noteField(), "With Ana \n");
      await settle(tester);
      expect(shownNote(tester), "With Ana \n");
      await save(tester);
      expect((await stored(tester, db)).note, "With Ana");
    });

    testWidgets("doesn't ask about a space typed at the end", (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await open(tester, await insert(tester, db, note: "With Ana"));
      await tester.enterText(noteField(), "With Ana ");
      await settle(tester);
      await expectClosesOnBack(tester);
    });

    for (String link in [page, file]) {
      testWidgets("a note that ends in $link keeps the link", (tester) async {
        FinanceDatabase db = await openTestDatabase(tester);
        await open(tester, await insert(tester, db, note: "Lunch\n$link "));
        expect(find.byType(LinkInNotes), findsNWidgets(2), reason: "Add attachment and the link");
        await tester.enterText(noteField(), "Lunch out\n$link ");
        await settle(tester);
        await save(tester);
        Transaction saved = await stored(tester, db);
        expect(saved.note, "Lunch out\n$link");

        // Opened again, the link still counts, and the page has nothing to discard.
        await open(tester, saved);
        expect(find.byType(LinkInNotes), findsNWidgets(2), reason: "Add attachment and the link");
        await expectClosesOnBack(tester);
      });
    }

    for (String link in [page, file]) {
      testWidgets("text typed after the saved $link doesn't join it", (tester) async {
        FinanceDatabase db = await openTestDatabase(tester);
        await open(tester, await insert(tester, db, note: link));
        await tester.enterText(noteField(), shownNote(tester) + "Lunch");
        await settle(tester);
        await save(tester);
        expect((await stored(tester, db)).note, "$link Lunch");
      });
    }
  });

  for (String link in [page, file]) {
    testWidgets("Set Note keeps the text typed after $link apart from it", (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await insert(tester, db, note: link);
      phoneScreen(tester);
      await pumpAndOpen(tester, (context) => editSelectedTransactionsNote(context, "page", ["lunch"]));
      Finder field = find.byType(EditableText);
      String shown = tester.widget<EditableText>(field).controller.text;
      await tester.enterText(field, shown + "Paid by Ana");
      await tester.tap(find.text("Set Note").last);
      await settle(tester);
      await dismissSnackbars(tester);
      expect((await stored(tester, db)).note, "$link Paid by Ana");
    });
  }

  testWidgets("budgets and goals, saved with a name that ends in a space", (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      await db.into(db.budgets).insert(BudgetsCompanion.insert(
          budgetPk: const Value("b"),
          name: "Trip",
          amount: 100,
          startDate: DateTime(2026),
          endDate: DateTime(2026, 12, 31),
          periodLength: 1,
          order: 0));
      await db.into(db.objectives).insert(ObjectivesCompanion.insert(
          objectivePk: const Value("g"), name: "Bike", amount: 100, order: 0));
      await db.createOrUpdateBudget((await db.getBudgetInstance("b")).copyWith(name: " Trip "));
      await db.createOrUpdateObjective((await db.getObjectiveInstance("g")).copyWith(name: "Bike\n"));
      expect((await db.getBudgetInstance("b")).name, "Trip");
      expect((await db.getObjectiveInstance("g")).name, "Bike");
    });
  });

  testWidgets("whitespace around the texts of a receipt is no change", (tester) async {
    CompositeDraft draft(String name, String note) => CompositeDraft(
          name: name,
          note: note,
          walletPk: "card",
          date: DateTime(2026, 3, 1),
          items: [
            CompositeItemDraft(
                name: name, note: note, amount: -5, kind: CompositeItemKind.expense, categoryPk: "food"),
          ],
        );
    expect(draftSignature(draft("Market ", "Rye\n")), draftSignature(draft("Market", "Rye")));
    expect(draftSignature(draft("Market", "Rye bread")), isNot(draftSignature(draft("Market", "Rye"))));
  });

  group("the page of a", () {
    Map<String, (Widget Function(), Future<List<String>> Function(FinanceDatabase))> pages = {
      "account": (
        () => AddWalletPage(routesToPopAfterDelete: RoutesToPopAfterDelete.One),
        (db) async => [for (TransactionWallet w in await db.getAllWallets()) w.name],
      ),
      "category": (
        () => AddCategoryPage(routesToPopAfterDelete: RoutesToPopAfterDelete.One),
        (db) async => [for (TransactionCategory c in await db.getAllCategories()) c.name],
      ),
      "budget": (
        () => AddBudgetPage(routesToPopAfterDelete: RoutesToPopAfterDelete.One),
        (_) async => [],
      ),
      "goal": (
        () => AddObjectivePage(routesToPopAfterDelete: RoutesToPopAfterDelete.One),
        (_) async => [],
      ),
    };
    for (var entry in pages.entries) {
      testWidgets("${entry.key} takes a blank name for no name", (tester) async {
        FinanceDatabase db = await openTestDatabase(tester);
        phoneScreen(tester, height: 2600);
        await pumpAndOpen(tester, (context) => pushRoute(context, entry.value.$1()));
        // The amount sheet that a new budget opens with.
        if (entry.key == "budget") {
          await tester.runAsync(() => tester.binding.handlePopRoute());
          await settle(tester);
        }
        Finder name = find.byType(EditableText).first;
        expect(find.text("Set Name"), findsOneWidget);
        await tester.enterText(name, "   ");
        await settle(tester);
        expect(find.text("Set Name"), findsOneWidget);

        await tester.enterText(name, " Trip ");
        await settle(tester);
        expect(find.text("Set Name"), findsNothing);
        expect(find.text(" Trip "), findsOneWidget, reason: "the field keeps what is typed");
        // A budget and a goal need an amount before they can be saved.
        if (entry.key == "budget" || entry.key == "goal") return;
        await tester.tap(find.textContaining("Add ").last);
        await settle(tester);
        await dismissSnackbars(tester);
        expect(await dbRun(tester, () => entry.value.$2(db)), contains("Trip"));
      });
    }
  });

  testWidgets("a stored name with a space at its end is no change", (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    TransactionCategory category = await dbRun(tester, () async {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: const Value("trip"), name: "Trip ", order: 1));
      return db.getCategoryInstance("trip");
    });
    Objective goal = await dbRun(tester, () async {
      await db.into(db.objectives).insert(ObjectivesCompanion.insert(
          objectivePk: const Value("bike"),
          name: "Bike ",
          amount: 100,
          order: 0,
          type: const Value(ObjectiveType.goal),
          walletFk: const Value("card")));
      return db.getObjectiveInstance("bike");
    });
    phoneScreen(tester, height: 2600);
    for (Widget page in [
      AddCategoryPage(category: category, routesToPopAfterDelete: RoutesToPopAfterDelete.One),
      AddObjectivePage(objective: goal, routesToPopAfterDelete: RoutesToPopAfterDelete.One),
    ]) {
      await pumpAndOpen(tester, (context) => pushRoute(context, page));
      await tester.runAsync(() => tester.binding.handlePopRoute());
      await settle(tester);
      expect(find.text("Discard Changes?"), findsNothing, reason: page.runtimeType.toString());
      expect(find.byType(page.runtimeType), findsNothing);
    }
  });

  testWidgets("a name in the bill splitter", (tester) async {
    List<String> added = [];
    phoneScreen(tester);
    await pumpAndOpen(
      tester,
      (context) async => openAddPersonPopup(
        context: context,
        setState: (_) {},
        addPerson: (person) {
          added.add(person.name);
          return false;
        },
      ),
    );
    await tester.enterText(find.byType(EditableText), " Ana ");
    await tester.tap(find.text("Add Name").last);
    await settle(tester);
    expect(added, ["Ana"]);
  });
}
