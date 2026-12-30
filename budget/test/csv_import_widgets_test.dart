import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/csvDateFormat.dart';
import 'package:budget/struct/csvNoteLabels.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/widgets/exportExternalTools.dart';
import 'package:budget/widgets/importCSV.dart';
import 'package:budget/widgets/importCSVDateFormat.dart';
import 'package:budget/widgets/importCSVNoteLabels.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions, Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// Invented rows in the import template's columns.
const List<List<String>> templateRows = [
  ["Date", "Amount", "Category", "Title", "Note", "Account"],
  ["13/12/2026", "-12.50", "Dining", "Sample Cafe", "test row", ""],
  ["14/12/2026", "-3.20", "Transit", "Sample Bus", "bus", ""],
];

Map<String, Map<String, dynamic>> templateColumns() {
  Map<String, dynamic> column(String header, int index) => {
    "setHeaderValue": header,
    "setHeaderIndex": index,
  };
  return {
    "date": column("Date", 0),
    "amount": column("Amount", 1),
    "category": column("Category", 2),
    "name": column("Title", 3),
    "note": column("Note", 4),
    "wallet": column("~Current Wallet~", -1),
  };
}

Color resultBorder(WidgetTester tester) {
  AnimatedContainer box = tester.widget<AnimatedContainer>(
    find.byKey(ValueKey("csv-date-result")),
  );
  return ((box.decoration as BoxDecoration).border as Border).top.color;
}

Color appColor(WidgetTester tester, String name) {
  return getColor(tester.element(find.byType(Scaffold).first), name);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await initializeDateFormatting("en");
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings();
  });

  group('importing', () {
    late FinanceDatabase db;
    setUp(() {
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
    });
    tearDown(() => db.close());

    Future<int?> runImport(
      WidgetTester tester, {
      required String userPattern,
      List<List<String>> rows = templateRows,
      Map<String, Map<String, dynamic>>? columns,
      AllWallets? wallets,
      bool readsNotes = true,
    }) async {
      int? errors;
      CsvDateFormatGuess? guess = guessCsvDateFormat([
        for (List<String> row in rows.skip(1)) row[0],
      ]);
      await tester.pumpWidget(
        Provider<AllWallets>.value(
          value: wallets ?? AllWallets(list: [], indexedByPk: {}),
          child: cashcavalTestApp(
            ImportingEntriesPopup(
              assignedColumns: columns ?? templateColumns(),
              dateFormat: userPattern,
              dateGuess: guess,
              dateLocale: "en",
              fileContents: rows,
              readsNotes: readsNotes,
              next: (numberOfErrors) => errors = numberOfErrors,
            ),
          ),
        ),
      );
      for (int i = 0; i < 20 && errors == null; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        // Skipped rows are reported in a popup first.
        if (find.text("ok").evaluate().isNotEmpty) {
          await tester.tap(find.text("ok"));
        }
      }
      return errors;
    }

    testWidgets('reads 13/12/2026 as 13 December, not 12 January', (
      tester,
    ) async {
      expect(await runImport(tester, userPattern: ""), 0);
      List<Transaction> imported = (await tester.runAsync(
        () => db.select(db.transactions).get(),
      ))!;
      imported.sort((a, b) => a.dateCreated.compareTo(b.dateCreated));
      expect(
        [for (Transaction t in imported) t.dateCreated],
        [DateTime(2026, 12, 13), DateTime(2026, 12, 14)],
      );
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
    });

    for (bool reads in [true, false]) {
      testWidgets('the words of the notes ${reads ? "make tags and people" : "stay text with the switch off"}', (
        tester,
      ) async {
        await db.into(db.tags).insert(TagsCompanion.insert(tagPk: Value("g1"), name: "work", order: 0));
        expect(
          await runImport(
            tester,
            userPattern: "dd/MM/yyyy",
            readsNotes: reads,
            rows: [
              templateRows.first,
              ["13/12/2026", "-12.50", "Dining", "Sample Cafe", "with @dan for #work", ""],
              ["14/12/2026", "-3.20", "Transit", "Sample Bus", "#spring, see https://a.example/#top", ""],
              ["15/12/2026", "-3.20", "Transit", "Sample Bus", "stop #4", ""],
            ],
          ),
          0,
        );
        List<Transaction> rows = await db.select(db.transactions).get();
        String pkOf(String start) => rows.firstWhere((t) => t.note.startsWith(start)).transactionPk;
        Map<String, String> tags = {for (Tag tag in await db.select(db.tags).get()) tag.tagPk: tag.name};
        List<Person> people = await db.select(db.people).get();
        expect(tags.values, reads ? ["work", "spring"] : ["work"]);
        expect(people.map((p) => p.name), reads ? ["dan"] : isEmpty);
        expect(await db.getTagPksOfTransaction(pkOf("with")), reads ? ["g1"] : isEmpty);
        expect((await db.getTagPksOfTransaction(pkOf("#spring"))).map((pk) => tags[pk]), reads ? ["spring"] : isEmpty);
        expect(await db.getTagPksOfTransaction(pkOf("stop")), isEmpty);
        // Off, no later edit of the note makes a tag of its words.
        expect(await offWordsOfRow(db, pkOf("with")), reads ? isEmpty : {"#work", "@dan"});
      });
    }

    testWidgets('links the two sides of a transfer, and no other corrections', (
      tester,
    ) async {
      await tester.runAsync(() async {
        for (String wallet in ["Card", "Cash"]) {
          await db.into(db.wallets).insert(WalletsCompanion.insert(
              walletPk: Value(wallet), name: wallet, order: 0, currency: Value("ron")));
        }
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value("0"), name: "Balance Correction", order: 0));
        // A correction that was there before the import, in the same minute.
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value("before"),
            name: "Before",
            amount: -500,
            note: "",
            categoryFk: "0",
            walletFk: Value("Card"),
            dateCreated: Value(DateTime(2026, 12, 14, 10, 0, 30))));
      });
      List<String> row(String date, String amount, String account) =>
          [date, amount, "Balance Correction", "$account $amount", "", account];
      int? errors = await runImport(
        tester,
        userPattern: "",
        rows: [
          templateRows.first,
          row("2026-12-13 09:00:30.000", "-250.0", "Card"),
          row("2026-12-13 09:00:31.000", "250.0", "Cash"),
          row("2026-12-13 09:00:31.000", "12.5", "Cash"),
          row("2026-12-14 10:00:31.000", "500.0", "Cash"),
        ],
        columns: {
          ...templateColumns(),
          "wallet": {"setHeaderValue": "Account", "setHeaderIndex": 5},
        },
      );
      expect(errors, 0);
      List<Transaction> all =
          (await tester.runAsync(() => db.select(db.transactions).get()))!;
      Map<String, String> nameOf = {for (Transaction t in all) t.transactionPk: t.name};
      expect({
        for (Transaction t in all)
          if (t.pairedTransactionFk != null) t.name: nameOf[t.pairedTransactionFk!],
      }, {"Card -250.0": "Cash 250.0"});
    });

    testWidgets("skips the rows the user's pattern cannot read", (
      tester,
    ) async {
      expect(await runImport(tester, userPattern: "MM/dd/yyyy"), 2);
      List<Transaction> imported = (await tester.runAsync(
        () => db.select(db.transactions).get(),
      ))!;
      expect(imported, isEmpty);
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('back up before importing', () {
    Future<List<CsvImportBackupChoice>> pumpPopup(
      WidgetTester tester, {
      required bool offerBackUp,
    }) async {
      List<CsvImportBackupChoice> answers = [];
      await tester.pumpWidget(
        cashcavalTestApp(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async => answers.add(
                await askBackupBeforeCsvImport(
                  context,
                  offerBackUp: offerBackUp,
                ),
              ),
              child: Text("open"),
            ),
          ),
        ),
      );
      await tester.tap(find.text("open"));
      await tester.pumpAndSettle();
      return answers;
    }

    testWidgets('offers Cancel, Continue and a backup shortcut', (
      tester,
    ) async {
      List<CsvImportBackupChoice> answers = await pumpPopup(
        tester,
        offerBackUp: true,
      );
      expect(find.text("backup-before-import"), findsOneWidget);
      expect(find.text("backup-before-import-description"), findsOneWidget);
      expect(find.text("cancel"), findsOneWidget);
      expect(find.text("continue"), findsOneWidget);
      expect(find.text("back-up-and-continue"), findsOneWidget);
      expect(
        tester.getTopLeft(find.text("cancel")).dx,
        lessThan(tester.getTopLeft(find.text("continue")).dx),
      );

      await tester.tap(find.text("continue"));
      await tester.pumpAndSettle();
      expect(answers, [CsvImportBackupChoice.proceed]);
      expect(find.text("backup-before-import"), findsNothing);

      await tester.tap(find.text("open"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("back-up-and-continue"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("open"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("cancel"));
      await tester.pumpAndSettle();
      expect(answers, [
        CsvImportBackupChoice.proceed,
        CsvImportBackupChoice.backUpFirst,
        CsvImportBackupChoice.cancel,
      ]);
    });

    testWidgets('without Data Recovery there is no backup shortcut', (
      tester,
    ) async {
      List<CsvImportBackupChoice> answers = await pumpPopup(
        tester,
        offerBackUp: false,
      );
      expect(find.text("back-up-and-continue"), findsNothing);
      // Dismissing the popup counts as Cancel.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(answers, [CsvImportBackupChoice.cancel]);
    });
  });

  group('Date Format card', () {
    testWidgets('is yellow for a guess, green for a working pattern and red '
        'for a broken one', (tester) async {
      CsvDateFormatController controller = CsvDateFormatController(
        values: ["13/12/2026", "14/12/2026"],
        locale: "en",
      );
      await tester.pumpWidget(
        cashcavalTestApp(
          CsvDateFormatCard(controller: controller, color: Colors.white),
        ),
      );
      expect(find.text("date-format"), findsOneWidget);
      expect(find.text("13/12/2026"), findsOneWidget);
      // The guess reads the 13 as the day.
      expect(find.textContaining("Dec 13, 2026"), findsOneWidget);
      expect(resultBorder(tester), appColor(tester, "starYellow"));

      controller.setUserPattern("dd/MM/yyyy");
      await tester.pump();
      expect(find.textContaining("Dec 13, 2026"), findsOneWidget);
      expect(resultBorder(tester), appColor(tester, "incomeAmount"));

      controller.setUserPattern("gdd/MM/yyyy");
      await tester.pump();
      expect(find.text("???"), findsOneWidget);
      expect(resultBorder(tester), appColor(tester, "expenseAmount"));
    });

    testWidgets('is green for ISO dates and red when nothing reads them', (
      tester,
    ) async {
      CsvDateFormatController controller = CsvDateFormatController(
        values: ["2026-12-13 10:30:00"],
      );
      await tester.pumpWidget(
        cashcavalTestApp(
          CsvDateFormatCard(controller: controller, color: Colors.white),
        ),
      );
      expect(resultBorder(tester), appColor(tester, "incomeAmount"));

      controller.setValues(["next week"]);
      await tester.pump();
      expect(find.text("???"), findsOneWidget);
      expect(resultBorder(tester), appColor(tester, "expenseAmount"));
    });
  });

  group('Date Format sheet', () {
    testWidgets('asks to check a guess and drops the warning for a pattern', (
      tester,
    ) async {
      CsvDateFormatController controller = CsvDateFormatController(
        values: ["13/12/2026", "14/12/2026"],
        locale: "en",
      );
      await tester.pumpWidget(
        cashcavalTestApp(CsvDateFormatSheet(controller: controller)),
      );
      expect(find.text("csv-date-format-description"), findsOneWidget);
      expect(find.textContaining("dd/MM/yyyy HH:mm"), findsOneWidget);
      expect(find.text("learn-more"), findsOneWidget);
      expect(find.text("verify-date-format"), findsOneWidget);
      // Every row tells the day apart, so the order is not in doubt.
      expect(find.textContaining("csv-date-format-ambiguous"), findsNothing);
      expect(find.text("csv-dates-not-matching"), findsNothing);

      await tester.enterText(find.byType(TextField), "MM/dd/yyyy");
      await tester.pump();
      expect(controller.userPattern, "MM/dd/yyyy");
      expect(find.text("???"), findsOneWidget);
      expect(find.text("verify-date-format"), findsNothing);
      expect(find.text("csv-dates-not-matching"), findsOneWidget);

      await tester.enterText(find.byType(TextField), "dd/MM/yyyy");
      await tester.pump();
      expect(find.textContaining("Dec 13, 2026"), findsOneWidget);
      expect(find.text("verify-date-format"), findsNothing);
      expect(find.text("csv-dates-not-matching"), findsNothing);
    });

    testWidgets('says when day and month could be swapped', (tester) async {
      CsvDateFormatController controller = CsvDateFormatController(
        values: ["01/02/2026", "03/04/2026"],
        preferDayFirst: true,
        locale: "en",
      );
      await tester.pumpWidget(
        cashcavalTestApp(CsvDateFormatSheet(controller: controller)),
      );
      expect(find.text("verify-date-format"), findsOneWidget);
      expect(find.textContaining("csv-date-format-ambiguous"), findsOneWidget);
      expect(find.textContaining("Feb 1, 2026"), findsOneWidget);
    });
  });

  group('Export for external tools sheet', () {
    ExternalToolsData data = ExternalToolsData(
      accounts: [
        ExternalToolsAccount(name: "Cash", currency: "EUR"),
        ExternalToolsAccount(name: "Bank", currency: "RON"),
      ],
      categories: [
        ExternalToolsCategory(
          name: "Food",
          income: false,
          subcategories: ["Groceries", "Dining"],
        ),
        ExternalToolsCategory(name: "Salary", income: true),
      ],
      budgets: [],
      loans: ["Car"],
    );

    Future<List<ExternalToolsExportOptions>> pumpSheet(
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(420, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      List<ExternalToolsExportOptions> exported = [];
      await tester.pumpWidget(
        cashcavalTestApp(
          ExportExternalToolsSheet(
            data: data,
            onExport: (_, options, __) async {
              exported.add(options);
              return false;
            },
          ),
        ),
      );
      return exported;
    }

    testWidgets('previews each list of names', (tester) async {
      await pumpSheet(tester);
      expect(find.text("Export-configuration"), findsOneWidget);
      expect(find.text("export-for-external-tools-about"), findsOneWidget);
      expect(find.text("account-names"), findsOneWidget);
      expect(find.text("Cash, Bank"), findsOneWidget);
      expect(find.text("category-names"), findsOneWidget);
      expect(find.text("Food: [Groceries, Dining], Salary"), findsOneWidget);
      expect(find.text("budget-names"), findsOneWidget);
      expect(find.text("none"), findsOneWidget);
      expect(find.text("loan-names"), findsOneWidget);
      expect(find.text("Car"), findsOneWidget);
      double top(String text) => tester.getTopLeft(find.text(text)).dy;
      expect(top("account-names") < top("category-names"), isTrue);
      expect(top("category-names") < top("budget-names"), isTrue);
      expect(top("budget-names") < top("loan-names"), isTrue);
    });

    testWidgets('exports only the lists switched on', (tester) async {
      List<ExternalToolsExportOptions> exported = await pumpSheet(tester);
      // Nothing is switched on at first, so Export does nothing.
      await tester.tap(find.text("export"));
      await tester.pump();
      expect(exported, isEmpty);

      await tester.tap(find.text("account-names"));
      await tester.pump();
      await tester.tap(find.byType(Switch).at(3));
      await tester.pump();
      await tester.tap(find.text("export"));
      await tester.pump();
      expect(exported, hasLength(1));
      expect(exported.single.accounts, isTrue);
      expect(exported.single.categories, isFalse);
      expect(exported.single.budgets, isFalse);
      expect(exported.single.loans, isTrue);
      // The Export button shrinks back after a tap.
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('explains which budgets are listed', (tester) async {
      await pumpSheet(tester);
      await tester.tap(find.byKey(ValueKey("budget-names-info")));
      await tester.pumpAndSettle();
      expect(find.text("budget-names-info"), findsOneWidget);
      await tester.tap(find.text("ok"));
      await tester.pumpAndSettle();
      expect(find.text("budget-names-info"), findsNothing);
    });
  });

  group('the switch for tags and people from notes (TP-31)', () {
    const List<String> notes = [
      "lunch with @Dan at #WORK",
      "#spring #Spring trip",
      "order #4821",
      "#spring again",
      "rent",
      "@maria's birthday",
      "#home",
    ];
    LabelNames names() => LabelNames({
          LabelKind.tag: [tagStore.draft("work", pk: "g1")],
          LabelKind.person: [personStore.draft("dan", pk: "p1")],
        });

    test('counts the rows, and the tags and people that are new', () {
      CsvNotePlan plan = planCsvNotes(notes, names());
      expect((plan.rowCount, plan.tags, plan.newTags, plan.people, plan.newPeople), (5, 3, 2, 2, 1));
      expect(plan.rows.map((row) => row.words), [
        ["@dan", "#work"],
        ["#spring"],
        ["#spring"],
      ]);
      expect(planCsvNotes(["rent", "order #12"], names()).isEmpty, isTrue);
    });

    for (double scale in [1.0, 1.5]) {
      testWidgets('shows only when a note has a word, and starts on (scale $scale)', (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        CsvNoteLabelsController controller = CsvNoteLabelsController(names: names(), notes: ["rent"]);
        await tester.pumpWidget(cashcavalTestApp(MediaQuery(
          data: MediaQueryData(size: const Size(360, 800), textScaler: TextScaler.linear(scale)),
          child: SingleChildScrollView(child: CsvNoteLabelsCard(controller: controller, color: Colors.white)),
        )));
        Finder card = find.byKey(const ValueKey("csv-note-labels"));
        expect(card, findsNothing);
        controller.setNotes(notes);
        await tester.pumpAndSettle();
        expect(card, findsOneWidget);
        expect(find.byType(CsvNotePreviewRow), findsNWidgets(csvNotePreviewRows));
        expect(find.text("→ @dan, #work"), findsOneWidget);
        expect(controller.on, isTrue);
        await tester.tap(find.byType(Switch));
        await tester.pumpAndSettle();
        expect(controller.on, isFalse);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
