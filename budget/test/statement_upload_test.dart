import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/statementPreviewPage.dart';
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/pdfiumText.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:excel_plus/excel_plus.dart' as xl;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes/fake_drive_files.dart';
import 'fakes/fake_pdf_reader.dart';
import 'helpers/pdf_fixture.dart';
import 'helpers/pdf_statement_fixtures.dart';
import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart';

// Returns the bytes of an .xlsx workbook with `sheets`, in order.
Uint8List workbook(Map<String, List<List<xl.CellValue?>>> sheets) {
  xl.Excel excel = xl.Excel.createExcel();
  String template = excel.getDefaultSheet()!;
  for (MapEntry<String, List<List<xl.CellValue?>>> sheet in sheets.entries) {
    for (int row = 0; row < sheet.value.length; row++) {
      for (int column = 0; column < sheet.value[row].length; column++) {
        excel[sheet.key].updateCell(
          xl.CellIndex.indexByColumnRow(columnIndex: column, rowIndex: row),
          sheet.value[row][column],
        );
      }
    }
  }
  if (!sheets.containsKey(template)) excel.delete(template);
  return Uint8List.fromList(excel.save()!);
}

xl.TextCellValue text(String value) => xl.TextCellValue(value);

// Starts like an OLE compound file and names a "Workbook" stream, as an old .xls file does.
Uint8List legacyXls() => Uint8List.fromList([
  0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, //
  ...List.filled(64, 0),
  for (int unit in "Workbook".codeUnits) ...[unit, 0],
  0, 0,
]);

// The statement upload (EA-08 to EA-11): picking, the refusals, the columns page with its Sheet
// field, and the saved format that skips the columns page. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;
  late List<StatementFile> picks;

  setUpAll(() async {
    await setUpStatementTests();
    // The app's fonts, so the popups' buttons measure their labels as on a phone.
    await loadAppFonts();
  });

  setUp(() {
    picks = [];
    pickStatementFile = () async => picks.isEmpty ? null : picks.removeAt(0);
    FakeDriveFiles drive = FakeDriveFiles();
    statementDriveFiles = () async => drive;
  });

  Future<void> upload(WidgetTester tester) =>
      pumpAndOpen(tester, (context) => openStatementUpload(context, account));

  // Opens the column picker of `field` and picks the column named `header`.
  Future<void> chooseColumn(
    WidgetTester tester,
    String field,
    String header,
  ) async {
    await scrollAndTap(tester, find.byKey(ValueKey("statement-column-$field")));
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey("statement-column-choices")),
        matching: find.text(header),
      ),
    );
    await settle(tester);
  }

  Future<List<ExternalImport>> imports(WidgetTester tester) =>
      run(tester, () => db.select(db.externalImports).get());

  testWidgets(
    'a CSV without a saved format opens the columns page, and the chosen columns import',
    (tester) async {
      phoneScreen(tester);
      (db, account) = await openStatementDatabase(tester);
      picks = [
        csvStatement("odd-bank.csv", [
          "When;Shop;Spent;Got",
          "13.11.2026;ZIPRIDE*TRIP;23,40;",
          "14.11.2026;FRESHMART 0423;84,00;",
          "15.11.2026;SALARY ACME;;5.200,00",
        ]),
      ];
      await upload(tester);

      expect(find.text("Statement Columns"), findsOneWidget);
      expect(
        find.text("Still missing: Date, Amount, Description"),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey("statement-columns-sheet")),
        findsNothing,
      );
      // Continue does nothing while the mapping is incomplete.
      await tester.tap(find.text("Continue"));
      await settle(tester);
      expect(find.text("Statement Preview"), findsNothing);

      await chooseColumn(tester, "date", "When");
      expect(find.byKey(const ValueKey("csv-date-sample")), findsOneWidget);
      await tester.tap(find.text("Debit and Credit"));
      await settle(tester);
      await chooseColumn(tester, "debit", "Spent");
      await chooseColumn(tester, "credit", "Got");
      await chooseColumn(tester, "description", "Shop");
      expect(
        find.byKey(const ValueKey("statement-columns-missing")),
        findsNothing,
      );

      await tester.tap(find.text("Continue"));
      await settle(tester);
      expect(find.text("Statement Preview"), findsOneWidget);
      expect(find.text("Read with the columns you chose"), findsOneWidget);
      expect(find.text("Nov 13 – Nov 15, 2026"), findsOneWidget);
      await tester.tap(find.text("Import 3 Rows"));
      await settle(tester);
      expect(find.text("Statement Imported"), findsOneWidget);
      expectImportCounts(added: 3);

      List<ExternalTransaction> rows = await run(
        tester,
        () => db.select(db.externalTransactions).get(),
      );
      expect(rows.map((t) => t.amount).toList()..sort(), [-84, -23.4, 5200]);
      ExternalSource source = (await run(
        tester,
        () => db.externalAccountsDao.getSources(account.externalAccountPk),
      )).single;
      expect(
        await run(
          tester,
          () => db.externalAccountsDao.tableTemplatesOf(source),
        ),
        hasLength(1),
      );

      // Done ends the upload: the columns page closes too.
      await tester.tap(find.text("Done"));
      await settle(tester);
      expect(find.text("Statement Columns"), findsNothing);
      expect(find.text("open"), findsOneWidget);
    },
  );

  testWidgets('a workbook with two sheets shows the Sheet field', (
    tester,
  ) async {
    phoneScreen(tester);
    (db, account) = await openStatementDatabase(tester);
    picks = [
      StatementFile(
        name: "meridian-nov.xlsx",
        bytes: workbook({
          "Summary": [
            [text("Meridian card statement")],
            [text("Card"), text("•• 4821")],
          ],
          "Transactions": [
            [
              text("Booking date"),
              text("Description"),
              text("Amount"),
              text("Balance"),
            ],
            [
              xl.DateCellValue(year: 2026, month: 11, day: 3),
              text("ZIPRIDE*TRIP"),
              xl.DoubleCellValue(-23.4),
              xl.DoubleCellValue(1204.5),
            ],
            [
              xl.DateCellValue(year: 2026, month: 11, day: 4),
              text("FRESHMART 0423"),
              xl.DoubleCellValue(-84),
              xl.DoubleCellValue(1120.5),
            ],
          ],
        }),
      ),
    ];
    await upload(tester);

    expect(find.text("Statement Columns"), findsOneWidget);
    Finder sheet = find.byKey(const ValueKey("statement-columns-sheet"));
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.text("Transactions")),
      findsOneWidget,
    );
    expect(
      find.text("Date cells need no format. First date: Nov 3, 2026"),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey("csv-date-sample")), findsNothing);

    // The other sheet holds no statement, so the mapping goes incomplete; back to Transactions.
    await scrollAndTap(tester, sheet);
    await tester.tap(find.text("Summary").last);
    await settle(tester);
    expect(
      find.descendant(of: sheet, matching: find.text("Summary")),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey("statement-columns-missing")),
      findsOneWidget,
    );
    await scrollAndTap(tester, sheet);
    await tester.tap(find.text("Transactions").last);
    await settle(tester);

    await tester.tap(find.text("Continue"));
    await settle(tester);
    expect(find.text("Statement Preview"), findsOneWidget);
    expect(find.text("Import 2 Rows"), findsOneWidget);
    expect(find.text("ZIPRIDE*TRIP"), findsOneWidget);
  });

  testWidgets('PDF and .xls files are refused with their messages', (
    tester,
  ) async {
    phoneScreen(tester);
    (db, account) = await openStatementDatabase(tester);
    // A PDF in a layout no built-in parser reads.
    statementPdfReader = FakePdfReader(
      fragmentsOf([
        [const PdfFixtureText(40, 60, "Lumen Bank monthly statement")],
      ]),
    );
    addTearDown(() => statementPdfReader = const PdfiumStatementReader());
    picks = [
      StatementFile(
        name: "meridian-nov.pdf",
        bytes: Uint8List.fromList("%PDF-1.7".codeUnits),
      ),
      StatementFile(name: "meridian-oct.xls", bytes: legacyXls()),
    ];
    await upload(tester);

    // An unknown PDF layout offers Gemini and the developers, and nothing else happens.
    expect(find.text("Cashcaval Can't Read This Statement Yet"), findsOneWidget);
    expect(find.text("Ask Gemini"), findsOneWidget);
    expect(find.text("Send to the Developers"), findsOneWidget);
    await tester.tap(find.text("Pick Another File"));
    await settle(tester);
    expect(
      find.text(
        "Cashcaval reads .xlsx files. Save this one as .xlsx or CSV first.",
      ),
      findsOneWidget,
    );
    await tester.tap(find.text("Cancel"));
    await settle(tester);

    expect(find.text("Can't Use This File"), findsNothing);
    expect(find.text("Statement Columns"), findsNothing);
    expect(
      await run(
        tester,
        () => db.externalAccountsDao.getSources(account.externalAccountPk),
      ),
      isEmpty,
    );
  });

  testWidgets(
    'a second upload in the saved format goes straight to the preview',
    (tester) async {
      phoneScreen(tester);
      (db, account) = await openStatementDatabase(tester);
      await run(tester, () async {
        ExternalSource source = await db.externalAccountsDao.sourceOfKind(
          account.externalAccountPk,
          ExternalSourceKind.statement,
          label: "Statements",
        );
        StatementFile file = novemberStatement();
        StatementSetup setup = await setupStatement(
          db,
          source,
          readStatementTables(file),
        );
        StatementPreview preview = await previewStatement(
          db,
          account: account,
          source: source,
          file: file,
          setup: setup,
        );
        await importStatement(
          db,
          account: account,
          source: source,
          file: file,
          setup: setup,
          preview: preview,
          saveTemplate: true,
          importer: ExternalImporter(db),
        );
      });
      picks = [
        csvStatement("meridian-dec.csv", [
          "Meridian Bank statement",
          "Date;Details;Debit;Credit;Balance",
          "03.12.2026;PETRO+ 112;210,00;;6.110,50",
          "04.12.2026;BOOKNOOK;61,18;;6.049,32",
        ]),
      ];
      await upload(tester);

      expect(find.text("Statement Columns"), findsNothing);
      expect(find.text("Statement Preview"), findsOneWidget);
      expect(find.text("Read with your saved format"), findsOneWidget);
      expect(find.text("Import 2 Rows"), findsOneWidget);
      await tester.tap(find.text("Import 2 Rows"));
      await settle(tester);
      expect(find.text("Statement Imported"), findsOneWidget);
      expectImportCounts(added: 2);
      expect(await imports(tester), hasLength(2));

      // See Transactions closes the upload and opens the account's external transactions.
      await tester.tap(find.text("See Transactions"));
      await settle(tester);
      expect(find.text("Statement Preview"), findsNothing);
      expect(find.text("Meridian Card"), findsOneWidget);
      expect(find.text("PETRO+ 112"), findsOneWidget);
    },
  );

  testWidgets(
    'the preview\'s Change Columns opens the columns page with the saved mapping',
    (tester) async {
      phoneScreen(tester);
      (db, account) = await openStatementDatabase(tester);
      await run(tester, () async {
        ExternalSource source = await db.externalAccountsDao.sourceOfKind(
          account.externalAccountPk,
          ExternalSourceKind.statement,
          label: "Statements",
        );
        StatementFile file = novemberStatement();
        StatementSetup setup = await setupStatement(
          db,
          source,
          readStatementTables(file),
        );
        await db.externalAccountsDao.saveTableTemplate(
          source.externalSourcePk,
          name: account.name,
          definition: setup.template.toJson(),
        );
      });
      picks = [novemberStatement()];
      await upload(tester);
      expect(find.text("Read with your saved format"), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey("statement-preview-parser")));
      await settle(tester);
      expect(find.text("Statement Columns"), findsOneWidget);
      await tester.tap(find.text("Continue"));
      await settle(tester);
      expect(find.text("Read with the columns you chose"), findsOneWidget);
      expect(find.byType(StatementPreviewPage), findsOneWidget);
    },
  );

  testWidgets('the columns page lays out at twice the text size', (
    tester,
  ) async {
    phoneScreen(tester, width: 360, height: 1600);
    (db, account) = await openStatementDatabase(tester);
    picks = [
      csvStatement("odd-bank.csv", [
        "When;Shop;Spent;Got",
        "13.11.2026;ZIPRIDE*TRIP;23,40;",
        "14.11.2026;FRESHMART 0423;84,00;",
      ]),
    ];
    await pumpAndOpen(
      tester,
      (context) => openStatementUpload(context, account),
      textScale: 2,
    );
    expect(find.text("Statement Columns"), findsOneWidget);
    expect(tester.takeException(), isNull);
    await chooseColumn(tester, "date", "When");
    await scrollAndTap(tester, find.text("Debit and Credit"));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey("statement-columns-save")),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await settle(tester, rounds: 2);
    expect(tester.takeException(), isNull);
  });
}
