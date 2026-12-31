import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/linkExternalAccountSheet.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/statementImport.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:excel_plus/excel_plus.dart' as xl;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/file_storage.dart';
import 'helpers/settle_io.dart' show appears, disappears, settleIo;
import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart';

// Linking an account and uploading its first statement, end to end (EA-03, EA-11, EA-08, EA-22):
// the link sheet, the statement upload, the columns page, the preview, the import and the list of
// external transactions. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  setUp(() async {
    await connectTestFiles();
  });

  // Opens an in-memory database with the Card account and no external account.
  Future<void> openDatabase(WidgetTester tester) async {
    await loadTestSettings({"selectedWalletPk": "card"});
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    await run(tester, () async {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value("card"),
            name: "Card",
            order: 0,
            currency: Value("ron"),
          ));
    });
    addTearDown(() async {
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(() => db.close());
    });
  }

  Uint8List workbook() {
    xl.Excel excel = xl.Excel.createExcel();
    String sheet = excel.getDefaultSheet()!;
    List<List<xl.CellValue?>> rows = [
      [xl.TextCellValue("Meridian Bank statement")],
      [
        xl.TextCellValue("Date"),
        xl.TextCellValue("Details"),
        xl.TextCellValue("Amount"),
        xl.TextCellValue("Balance"),
      ],
      [
        xl.DateCellValue(year: 2026, month: 11, day: 13),
        xl.TextCellValue("ZIPRIDE*TRIP"),
        xl.DoubleCellValue(-23.4),
        xl.DoubleCellValue(1204.5),
      ],
      [
        xl.DateCellValue(year: 2026, month: 11, day: 14),
        xl.TextCellValue("FRESHMART 0423"),
        xl.DoubleCellValue(-84),
        xl.DoubleCellValue(1120.5),
      ],
    ];
    for (int row = 0; row < rows.length; row++) {
      for (int column = 0; column < rows[row].length; column++) {
        excel[sheet].updateCell(
          xl.CellIndex.indexByColumnRow(columnIndex: column, rowIndex: row),
          rows[row][column],
        );
      }
    }
    return Uint8List.fromList(excel.save()!);
  }

  Future<void> linkAndUpload(WidgetTester tester, StatementFile file) async {
    pickStatementFile = () async => file;
    await pumpAndOpen(
      tester,
      (context) => openLinkExternalAccountSheet(context, cardWallet),
    );
    expect(find.text("Add Shadow Account"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("external-source-option-statement")));
    await settle(tester);
  }

  Future<void> importAndOpenList(WidgetTester tester, int rows) async {
    expect(find.text("Statement Columns"), findsOneWidget);
    await tester.tap(find.text("Continue"));
    await settle(tester);
    expect(find.text("Statement Preview"), findsOneWidget);
    await tester.tap(find.text("Import $rows Rows"));
    await settle(tester);
    expect(find.text("Statement Imported"), findsOneWidget);
    expectImportCounts(added: rows);
    await tester.tap(find.text("See Transactions"));
    await settle(tester);
  }

  testWidgets('linking a card and uploading a CSV statement lists its rows', (tester) async {
    phoneScreen(tester);
    await openDatabase(tester);
    await linkAndUpload(
      tester,
      csvStatement("meridian-nov.csv", [
        "Meridian Bank statement",
        "Date;Details;Debit;Credit;Balance",
        "13.11.2026;ZIPRIDE*TRIP;23,40;;1.204,50",
        "14.11.2026;FRESHMART 0423;84,00;;1.120,50",
        "15.11.2026;SALARY ACME;;5.200,00;6.320,50",
      ]),
    );
    await importAndOpenList(tester, 3);

    expect(find.text("ZIPRIDE*TRIP"), findsOneWidget);
    expect(find.text("FRESHMART 0423"), findsOneWidget);
    await run(tester, () async {
      ExternalAccount account = (await db.externalAccountsDao.getAccounts()).single;
      expect(account.walletFk, "card");
      ExternalImport imported = (await db.select(db.externalImports).get()).single;
      expect(imported.periodStart, DateTime(2026, 11, 13));
      expect(imported.periodEnd, DateTime(2026, 11, 15));
      expect(imported.totalsCheck, ExternalTotalsCheck.passed);
      expect(imported.namedFileFk, isNotNull);
      expect(await db.select(db.externalTransactions).get(), hasLength(3));
    });
  });

  testWidgets('linking a card and uploading an XLSX statement lists its rows', (tester) async {
    phoneScreen(tester);
    await openDatabase(tester);
    await linkAndUpload(
      tester,
      StatementFile(name: "meridian-nov.xlsx", bytes: workbook()),
    );
    await importAndOpenList(tester, 2);

    expect(find.text("ZIPRIDE*TRIP"), findsOneWidget);
    expect(find.text("XLSX"), findsWidgets);
    await run(tester, () async {
      List<ExternalTransaction> rows = await db.select(db.externalTransactions).get();
      expect(rows.map((t) => t.amount).toList()..sort(), [-84, -23.4]);
      expect(rows.map((t) => t.eventDate).toSet(),
          {DateTime(2026, 11, 13), DateTime(2026, 11, 14)});
    });
  });

  testWidgets('filling an account by hand creates it without a source and opens its page', (tester) async {
    phoneScreen(tester);
    await openDatabase(tester);
    ExternalAccount? linked;
    await pumpAndOpen(
      tester,
      (context) async => linked = await openLinkExternalAccountSheet(context, cardWallet),
    );
    await tester.tap(find.byKey(const ValueKey("external-source-option-manual")));
    await settleIo(tester, until: appears(find.byType(RecordBalanceSheet)));
    expect(find.byType(ExternalAccountPage), findsOneWidget);
    Navigator.of(tester.element(find.byType(RecordBalanceSheet))).pop();
    await settleIo(tester, until: disappears(find.byType(RecordBalanceSheet)));
    expect(find.byKey(const ValueKey("external-account-add-source-row")), findsOneWidget);
    await run(tester, () async {
      ExternalAccount account = (await db.externalAccountsDao.getAccounts()).single;
      expect(account.walletFk, "card");
      expect(await db.externalAccountsDao.getSources(account.externalAccountPk), isEmpty);
    });
    Navigator.of(tester.element(find.byType(ExternalAccountPage))).pop();
    await settle(tester);
    expect(linked?.storedName, "Card");
  });
}
