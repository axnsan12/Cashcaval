import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/external/importPreview.dart';
import 'package:budget/pages/external/statementPreviewPage.dart';
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/files/fileReader.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/external_pages_harness.dart' show pumpExternalApp;
import 'helpers/file_storage.dart';
import 'helpers/statement_harness.dart';
import 'helpers/scan_fixtures.dart' show testDateWords;

// The statement preview (EA-08, EA-09): the totals check, the import and its result line, the
// same-file notice, and the file that the import keeps. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;
  late ExternalSource source;
  late TestFiles files;

  setUpAll(setUpStatementTests);

  setUp(() async => files = await connectTestFiles());

  const String novemberPath = "Statements/Meridian Card/2026-11-05 Meridian Card statement.csv";

  Future<void> seed(WidgetTester tester) async {
    (db, account) = await openStatementDatabase(tester);
    source = await run(
      tester,
      () => db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.statement,
        label: "Statements",
      ),
    );
  }

  Future<StatementUploadFlow> flowFor(
    WidgetTester tester,
    StatementFile file,
  ) async {
    StatementSetup setup = await run(
      tester,
      () => setupStatement(db, source, readStatementTables(file), locale: "en"),
    );
    return StatementUploadFlow(
      words: testDateWords,
      account: account,
      source: source,
      file: file,
      setup: setup,
      preferDayFirst: true,
      locale: "en",
      saveTemplate: !setup.fromSavedTemplate,
    );
  }

  Future<StatementPreviewExit?> openPreview(
    WidgetTester tester,
    StatementFile file, {
    double textScale = 1,
  }) async {
    StatementUploadFlow flow = await flowFor(tester, file);
    StatementPreviewExit? exit;
    await pumpAndOpen(
      tester,
      (context) async =>
          exit = await pushRoute(context, StatementPreviewPage(flow: flow)),
      textScale: textScale,
    );
    return exit;
  }

  String textOf(WidgetTester tester, Finder finder) => [
    for (RichText text in tester.widgetList<RichText>(
      find.descendant(of: finder, matching: find.byType(RichText)),
    ))
      text.text.toPlainText(),
  ].join(" ");

  Future<List<ExternalImport>> imports(WidgetTester tester) =>
      run(tester, () => db.select(db.externalImports).get());

  testWidgets(
    'totals that add up: ✓ lines, Import writes the rows and shows the result line',
    (tester) async {
      phoneScreen(tester);
      await seed(tester);
      await openPreview(tester, novemberStatement());

      expect(find.text("Statement Preview"), findsOneWidget);
      expect(find.text("Nov 3 – Nov 5, 2026"), findsOneWidget);
      expect(
        textOf(tester, find.byKey(const ValueKey("statement-total-closing"))),
        contains("✓"),
      );
      expect(
        find.text("The rows add up to the statement's totals."),
        findsOneWidget,
      );
      expect(find.text("Read with the columns you chose"), findsOneWidget);
      expect(find.text("ZIPRIDE*TRIP"), findsOneWidget);
      expect(
        find.byKey(const ValueKey("statement-preview-same-file")),
        findsNothing,
      );
      expect(find.text("3 rows"), findsOneWidget);
      expectImportCounts(added: 3);
      expect(find.text("New"), findsOneWidget);
      expect(find.textContaining("· New", findRichText: true), findsNWidgets(3));
      expect(find.text("Keep the Statement File"), findsOneWidget);

      await tester.tap(find.text("Import 3 Rows"));
      await settle(tester);

      expect(find.text("Statement Imported"), findsOneWidget);
      expectImportCounts(added: 3);
      expect(
        await run(tester, () => db.select(db.externalTransactions).get()),
        hasLength(3),
      );
      ExternalImport stored = (await imports(tester)).single;
      expect(stored.totalsCheck, ExternalTotalsCheck.passed);
      expect(stored.driveFileId, isNull);
      expect(files.storage.files, {novemberPath: novemberStatement().bytes});
      expect(await run(tester, () => readNamedFile(db, stored.namedFileFk!)), novemberStatement().bytes);
      expect(find.text("Statement file saved to $testServerPlace"), findsOneWidget);
      // The keep choice is stored, and the format too.
      ExternalSource saved = (await run(
        tester,
        () => db.externalAccountsDao.getSource(source.externalSourcePk),
      ))!;
      expect(db.externalAccountsDao.configOf(saved)["keepFiles"], "original");
      expect(
        await run(tester, () => db.externalAccountsDao.tableTemplatesOf(saved)),
        hasLength(1),
      );
      expect(find.text("See Transactions"), findsOneWidget);
      expect(find.text("Done"), findsOneWidget);
    },
  );

  testWidgets(
    'totals that fail: the missing amount, then Import Anyway marks them accepted',
    (tester) async {
      phoneScreen(tester);
      await seed(tester);
      await openPreview(tester, brokenStatement());

      String verdict = textOf(
        tester,
        find.byKey(const ValueKey("statement-preview-verdict")),
      );
      expect(
        verdict,
        startsWith("The rows don't add up to the statement. Closing balance:"),
      );
      expect(verdict, contains("20.50"));
      expect(verdict, endsWith("is missing."));
      expect(
        textOf(tester, find.byKey(const ValueKey("statement-total-closing"))),
        contains("✗"),
      );
      expect(find.text("Review Rows"), findsOneWidget);
      expect(find.text("Cancel"), findsOneWidget);
      expect(find.text("Import 3 Rows"), findsNothing);

      await tester.tap(find.text("Review Rows"));
      await settle(tester);
      await tester.tap(find.text("Import Anyway"));
      await settle(tester);

      ExternalImport stored = (await imports(tester)).single;
      expect(stored.totalsCheck, ExternalTotalsCheck.acceptedByUser);
      expect(stored.rowCount, 3);
      expect(find.text("Statement Imported"), findsOneWidget);
      expectImportCounts(added: 3);
    },
  );

  // Imports a statement without the page.
  Future<void> importNow(WidgetTester tester, StatementFile file) async {
    StatementUploadFlow flow = await flowFor(tester, file);
    await run(tester, () async {
      StatementPreview preview = await previewStatement(
        db,
        account: account,
        source: source,
        file: file,
        setup: flow.setup,
        locale: "en",
      );
      await importStatement(
        db,
        account: account,
        source: source,
        file: file,
        setup: flow.setup,
        preview: preview,
      );
    });
  }

  for (double scale in [1.0, 1.3]) {
    testWidgets('a corrected statement says what it adds, matches, changes and deletes at text scale $scale',
        (tester) async {
      phoneScreen(tester, width: 360, height: 2600);
      await seed(tester);
      await importNow(tester, novemberStatement());
      // The shop's payment is at another amount, the salary is gone and a fee is new. A notification knows the
      // salary, so it stays without its booking.
      await run(tester, () async {
        ExternalSource notifications = await db.externalAccountsDao.sourceOfKind(
          account.externalAccountPk,
          ExternalSourceKind.notification,
          label: "Notifications",
        );
        await ExternalImporter(db).apply(ExternalImportRequest(
          accountPk: account.externalAccountPk,
          sourcePk: notifications.externalSourcePk,
          rows: [
            ParsedRow(
              eventDate: DateTime(2026, 11, 5),
              amount: 5200,
              counterparty: "SALARY ACME",
              status: ExternalRowStatus.pending,
              sourceId: "salary",
            ),
          ],
        ));
      });
      await openPreview(
        tester,
        csvStatement("meridian-nov-2.csv", [
          "Date;Details;Debit;Credit;Balance",
          "03.11.2026;ZIPRIDE*TRIP;23,40;;1.204,50",
          "04.11.2026;CARD FEE;12,50;;1.192,00",
          "05.11.2026;BOOKNOOK;10,00;;1.182,00",
        ]),
        textScale: scale,
      );
      expectImportCounts(added: 2, matched: 1, changed: 1, deleted: 1);
      expect(find.text("Only earlier statements listed them"), findsOneWidget);
      expect(find.text("This statement no longer lists them"), findsOneWidget);
      // Only the matched row is faded.
      double visibility(String name) => tester
          .widgetList<Opacity>(
            find.ancestor(of: find.text(name).first, matching: find.byType(Opacity)),
          )
          .fold(1.0, (all, o) => all * o.opacity);
      expect(visibility("ZIPRIDE*TRIP"), lessThan(0.8));
      expect(visibility("CARD FEE"), 1);
      // The headers stand in line with the checkboxes, and the names with each other.
      Finder boxes = find.byType(Checkbox);
      expect(boxes, findsNWidgets(4));
      for (String header in ["Rows", "Deleted"]) {
        expect(
          tester.getTopLeft(find.text(header).last).dx,
          tester.getCenter(boxes.first).dx - Checkbox.width / 2,
          reason: header,
        );
      }
      expect(
        tester.getTopLeft(find.text("ZIPRIDE*TRIP").first).dx,
        tester.getTopLeft(find.text("CARD FEE").first).dx,
      );
      expect(tester.takeException(), isNull);
      // Looking changed nothing.
      expect((await imports(tester)).where((i) => i.externalSourceFk == source.externalSourcePk), hasLength(1));

      await tester.tap(find.text("Import 3 Rows"));
      await settle(tester);
      expect(find.text("Statement Imported"), findsOneWidget);
      expectImportCounts(added: 2, matched: 1, changed: 1, deleted: 1);
      expect(
        await run(tester, () => db.select(db.externalTransactions).get()),
        hasLength(4),
      );
    });
  }

  testWidgets('rows that are unchecked stay out of the import, and a deletion can be refused', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    await seed(tester);
    await importNow(tester, novemberStatement());
    await openPreview(
      tester,
      csvStatement("meridian-nov-2.csv", [
        "Date;Details;Debit;Credit;Balance",
        "03.11.2026;ZIPRIDE*TRIP;23,40;;1.204,50",
        "04.11.2026;CARD FEE;12,50;;1.192,00",
        "05.11.2026;BOOKNOOK;10,00;;1.182,00",
      ]),
    );
    Map<String, double> before = {
      for (ExternalTransaction t in await run(tester, () => db.select(db.externalTransactions).get()))
        t.counterparty!: t.amount!,
    };
    Finder boxOf(String name) =>
        find.descendant(of: find.widgetWithText(ImportPreviewRow, name).last, matching: find.byType(Checkbox));
    // The matched row has nothing to choose.
    expect(boxOf("ZIPRIDE*TRIP"), findsNothing);
    await tester.tap(boxOf("CARD FEE"));
    await settle(tester);
    expect(find.text("Import 2 Rows"), findsOneWidget);
    expect(find.textContaining("Left out", findRichText: true), findsOneWidget);

    List<ImportPreviewRow> deleted = [
      for (ImportPreviewRow r in tester.widgetList<ImportPreviewRow>(find.byType(ImportPreviewRow)))
        if (r.change?.change == ImportChange.deleted) r,
    ];
    expect(deleted, isNotEmpty);
    for (ImportPreviewRow r in deleted) {
      await tester.tap(find.descendant(of: find.byKey(r.key!), matching: find.byType(Checkbox)));
      await settle(tester);
    }
    await tester.tap(find.text("Import 2 Rows"));
    await settle(tester);
    expect(find.text("Statement Imported"), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    Map<String, double> after = {
      for (ExternalTransaction t in await run(tester, () => db.select(db.externalTransactions).get()))
        t.counterparty!: t.amount!,
    };
    expect(after, {...before, "BOOKNOOK": -10.0});
  });

  testWidgets('a preview that cannot be worked out keeps Import off until it can', (tester) async {
    phoneScreen(tester);
    await seed(tester);
    StatementUploadFlow flow = await flowFor(tester, novemberStatement());
    await run(tester, () => db.delete(db.externalSources).delete(source));
    await pumpAndOpen(
      tester,
      (context) => pushRoute(context, StatementPreviewPage(flow: flow)),
    );
    expect(find.byKey(const ValueKey("import-preview-failed")), findsOneWidget);
    await tester.tap(find.text("Import 3 Rows"));
    await settle(tester);
    expect(await imports(tester), isEmpty);

    await run(tester, () => db.into(db.externalSources).insert(source));
    await tester.tap(find.byKey(const ValueKey("import-preview-try-again")));
    await settle(tester);
    expect(find.byKey(const ValueKey("import-preview-failed")), findsNothing);
    expectImportCounts(added: 3);
  });

  testWidgets('a payment that the statement lacks shows its original amount', (tester) async {
    phoneScreen(tester);
    await seed(tester);
    await run(tester, () async {
      ExternalSource notifications = await db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.notification,
        label: "Notifications",
      );
      await ExternalImporter(db).apply(ExternalImportRequest(
        accountPk: account.externalAccountPk,
        sourcePk: notifications.externalSourcePk,
        rows: [
          ParsedRow(
            eventDate: DateTime(2026, 11, 5),
            originalAmount: -12,
            originalCurrency: "EUR",
            counterparty: "BOOKNOOK LISBOA",
            sourceId: "booknook",
          ),
        ],
      ));
    });
    await openPreview(tester, novemberStatement());
    expect(
      textOf(tester, find.byKey(const ValueKey("statement-preview-awaiting"))),
      contains("(−12.00 EUR)"),
    );
  });

  testWidgets('the same file again says it changes nothing', (tester) async {
    phoneScreen(tester);
    await seed(tester);
    StatementUploadFlow first = await flowFor(tester, novemberStatement());
    await run(tester, () async {
      // The first upload's choice of the copy to keep, as the preview stores it.
      await db.externalAccountsDao.setSourceConfig(
        source.externalSourcePk,
        "keepFiles",
        ExternalKeptCopy.original.name,
      );
      StatementPreview preview = await previewStatement(
        db,
        account: account,
        source: source,
        file: first.file,
        setup: first.setup,
        locale: "en",
      );
      await importStatement(
        db,
        account: account,
        source: source,
        file: first.file,
        setup: first.setup,
        preview: preview,
        saveTemplate: true,
        importer: ExternalImporter(db),
      );
    });

    await openPreview(tester, novemberStatement());
    Finder notice = find.byKey(const ValueKey("statement-preview-same-file"));
    expect(notice, findsOneWidget);
    expect(
      textOf(tester, notice),
      startsWith("You imported this statement on "),
    );
    expect(
      textOf(tester, notice),
      endsWith("Importing it again changes nothing."),
    );
    expect(find.text("Read with your saved format"), findsOneWidget);
    expectImportCounts(matched: 3);
    // The keep choice was made at the first upload.
    expect(find.text("Keep the Statement File"), findsNothing);

    // A payment that isn't stored comes back with the file.
    await tester.pumpWidget(const SizedBox());
    await run(tester, () async {
      ExternalSourceRow ride = (await db.select(db.externalSourceRows).get())
          .firstWhere((r) => (r.counterparty ?? "").contains("ZIPRIDE"));
      await db.externalAccountsDao.deleteRow(ride.externalSourceRowPk);
      await db.externalAccountsDao.deleteEmptyTransactions([ride.externalTransactionFk!]);
    });
    await openPreview(tester, novemberStatement());
    expectImportCounts(added: 1, matched: 2);
    expect(textOf(tester, notice), startsWith("You imported this statement on "));
    expect(textOf(tester, notice), isNot(contains("changes nothing")));
  });

  testWidgets('a storage that is out of reach keeps the file waiting, and the import is done', (tester) async {
    phoneScreen(tester);
    await seed(tester);
    files.storage.failure = const StorageException(StorageProblem.unreachable);
    await openPreview(tester, novemberStatement());
    await tester.tap(find.text("Import 3 Rows"));
    await settle(tester);
    expect(
      find.text("Statement file saved to $testServerPlace · Waiting to upload · Server not reachable"),
      findsOneWidget,
    );
    expect((await imports(tester)).single.namedFileFk, isNotNull);

    files.storage.failure = null;
    await run(tester, () => fileUploads.run());
    await settle(tester);
    expect(find.text("Statement file saved to $testServerPlace"), findsOneWidget);
    expect(files.storage.files.keys, [novemberPath]);
  });

  testWidgets('without a storage, nobody hears about the file that is not kept', (tester) async {
    await run(tester, () => connectTestFiles(connected: false));
    phoneScreen(tester);
    await seed(tester);
    await openPreview(tester, novemberStatement());
    await tester.tap(find.text("Import 3 Rows"));
    await settle(tester);
    expect(find.text("Statement Imported"), findsOneWidget);
    expect(find.text("No storage to keep the file in"), findsNothing);
    // Once there is a storage, the next upload asks.
    ExternalSource stored = (await run(
      tester, () => db.externalAccountsDao.getSource(source.externalSourcePk)))!;
    expect(db.externalAccountsDao.configOf(stored), isNot(contains("keepFiles")));
  });

  testWidgets('without a storage, a user who wants to keep the file is offered to connect one', (tester) async {
    await run(tester, () => connectTestFiles(connected: false));
    phoneScreen(tester);
    await seed(tester);
    await openPreview(tester, novemberStatement());
    await tester.tap(find.text("Original File"));
    await settle(tester);
    await tester.tap(find.text("Import 3 Rows"));
    await settle(tester);
    expect(find.text("No storage to keep the file in"), findsOneWidget);
    expect((await imports(tester)).single.namedFileFk, isNull);
    await tester.tap(find.byKey(const ValueKey("statement-preview-connect-storage")));
    await settle(tester);
    expect(find.text("WebDAV"), findsOneWidget);
    expect(find.text("Google Drive"), findsOneWidget);
  });

  testWidgets('Don\'t Keep stores the choice and uploads nothing', (
    tester,
  ) async {
    phoneScreen(tester);
    await seed(tester);
    await openPreview(tester, novemberStatement());
    await tester.tap(find.text("Don't Keep"));
    await settle(tester);
    await tester.tap(find.text("Import 3 Rows"));
    await settle(tester);
    expect(find.text("Statement Imported"), findsOneWidget);
    expectImportCounts(added: 3);
    expect(files.storage.files, isEmpty);
    expect(files.local.waitingFiles, isEmpty);
    ExternalImport stored = (await imports(tester)).single;
    expect(stored.keptCopy, ExternalKeptCopy.none);
    expect(stored.namedFileFk, isNull);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('the marks of the totals stand in one column at text scale $scale', (tester) async {
      phoneScreen(tester, width: 360);
      await seed(tester);
      const Map<String, double> amounts = {"Opening": -1200, "Out": 4153.5, "In": 0, "Closing": -5353.5};
      await pumpExternalApp(
        tester,
        Material(
          child: Column(
            children: [
              for (MapEntry<String, double> line in amounts.entries)
                StatementTotalRow(
                  label: line.key,
                  value: line.value,
                  rows: null,
                  passed: true,
                  format: (amount) => "lei${amount.toStringAsFixed(2)}",
                ),
            ],
          ),
        ),
        textScale: scale,
      );
      Set<double> amountEnds = {
        for (double amount in amounts.values)
          tester.getTopRight(find.text("lei${amount.toStringAsFixed(2)}")).dx,
      };
      Set<double> markEnds = {
        for (int i = 0; i < amounts.length; i++) tester.getTopRight(find.text("✓").at(i)).dx,
      };
      expect(amountEnds, {360 - 24});
      expect(markEnds, {360});
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('every row of a long statement is listed', (tester) async {
    phoneScreen(tester, width: 360, height: 1600);
    await seed(tester);
    await openPreview(
      tester,
      csvStatement("long.csv", [
        "Date;Details;Debit;Credit;Balance",
        for (int i = 1; i <= 120; i++)
          "${(i ~/ 5 + 1).toString().padLeft(2, "0")}.11.2026;SHOP $i;1,00;;${(1000 - i).toString()},00",
      ]),
    );
    await tester.scrollUntilVisible(
      find.text("SHOP 120"),
      900,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 60,
    );
    expect(find.text("SHOP 120"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('at twice the text size the preview lays out and imports', (
    tester,
  ) async {
    phoneScreen(tester, width: 360, height: 1600);
    await seed(tester);
    await openPreview(tester, brokenStatement(), textScale: 2);
    expect(tester.takeException(), isNull);
    expect(find.text("Import Anyway"), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text("FRESHMART 0423"),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await settle(tester, rounds: 2);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text("Import Anyway"));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(
      (await imports(tester)).single.totalsCheck,
      ExternalTotalsCheck.acceptedByUser,
    );
  });
}
