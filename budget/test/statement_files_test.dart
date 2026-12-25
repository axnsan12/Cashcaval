import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/statementFiles.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_drive_files.dart';
import 'helpers/widget_harness.dart';

// The statement upload flow without its screens (EA3): reading, the saved format, the import, the
// file kept in Drive, and removing an import. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;
  late ExternalSource source;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "0"});
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    await db.into(db.wallets).insert(WalletsCompanion.insert(
        walletPk: Value("0"), name: "Card", order: 0, currency: Value("ron")));
    account = await db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Meridian Card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
    source = await db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk, ExternalSourceKind.statement,
        label: "Statements");
  });
  tearDown(() => db.close());

  StatementFile csv(String name, List<String> lines) => StatementFile(
        name: name,
        bytes: Uint8List.fromList(utf8.encode(lines.join("\n"))),
      );

  StatementFile november() => csv("meridian-nov.csv", [
        "Meridian Bank statement",
        "Date;Details;Debit;Credit;Balance",
        "03.11.2026;ZIPRIDE*TRIP;23,40;;1.204,50",
        "04.11.2026;FRESHMART 0423;84,00;;1.120,50",
        "05.11.2026;SALARY ACME;;5.200,00;6.320,50",
      ]);

  Future<(StatementSetup, StatementPreview)> read(StatementFile file) async {
    StatementSetup setup = await setupStatement(db, source, readStatementTables(file));
    StatementPreview preview = await previewStatement(db,
        account: account, source: source, file: file, setup: setup);
    return (setup, preview);
  }

  Future<ExternalImportResult> importFile(StatementFile file, {bool save = true}) async {
    (StatementSetup, StatementPreview) read_ = await read(file);
    return importStatement(db,
        account: account,
        source: source,
        file: file,
        setup: read_.$1,
        preview: read_.$2,
        saveTemplate: save,
        importer: ExternalImporter(db));
  }

  test('a CSV statement reads, imports, and its format is saved for the next one', () async {
    (StatementSetup, StatementPreview) first = await read(november());
    expect(first.$1.fromSavedTemplate, isFalse);
    expect(first.$2.parse.rows.map((r) => r.amount), [-23.4, -84, 5200]);
    expect(first.$2.periodStart, DateTime(2026, 11, 3));
    expect(first.$2.periodEnd, DateTime(2026, 11, 5));
    expect(first.$2.totals.check, ExternalTotalsCheck.passed);
    List<ImportChange> changes(StatementEffect e) => [for (ImportedTransaction t in e.effect.rows) t.change];
    Future<StatementEffect> trial(StatementPreview preview) =>
        tryStatement(db, account: account, source: source, preview: preview);
    expect(changes(await trial(first.$2)), List.filled(3, ImportChange.added));
    expect(await db.select(db.externalTransactions).get(), isEmpty);
    expect(first.$2.sameFile, isNull);

    ExternalImportResult result = await importFile(november());
    expect(result.inserted, 3);
    expect(await db.select(db.externalTransactions).get(), hasLength(3));

    // The same file again: the preview names the earlier import, and importing changes nothing.
    (StatementSetup, StatementPreview) again = await read(november());
    expect(again.$1.fromSavedTemplate, isTrue);
    expect(again.$2.sameFile?.externalImportPk, result.importPk);
    expect(changes(await trial(again.$2)), List.filled(3, ImportChange.matched));
    expect((await importFile(november())).changedNothing, isTrue);
  });

  test('PDF, .xls and unreadable files are refused with their reason', () {
    Matcher refused(StatementFileProblem problem) =>
        throwsA(isA<StatementFileException>().having((e) => e.problem, "problem", problem));
    expect(
        () => readStatementTables(StatementFile(
            name: "nov.pdf", bytes: Uint8List.fromList(utf8.encode("%PDF-1.7")))),
        refused(StatementFileProblem.pdfNotSupported));
    expect(
        () => readStatementTables(StatementFile(
            name: "nov.xlsx", bytes: Uint8List.fromList([0x50, 0x4B, 0x03, 0x04, 1, 2, 3]))),
        refused(StatementFileProblem.unreadable));
    expect(() => readStatementTables(csv("empty.csv", ["", " "])),
        refused(StatementFileProblem.unreadable));
  });

  test('statement files go to Cashcaval › Statements › account, named by period end', () async {
    FakeDriveFiles fake = FakeDriveFiles();
    ExternalImportResult result = await importFile(november());
    StatementUpload? upload = await keepStatementFile(db, fake,
        account: account,
        source: source,
        importPk: result.importPk!,
        file: november(),
        periodEnd: DateTime(2026, 11, 5));
    expect(upload!.fileName, "2026-11-05 Meridian Card statement.csv");
    ExternalImport stored = (await db.select(db.externalImports).get()).single;
    expect(stored.driveFileId, upload.fileId);
    expect(stored.keptCopy, ExternalKeptCopy.original);
    expect(fake.media[upload.fileId]!.length, november().bytes.length);
    expect(fake.media[upload.fileId]!.contentType, "text/csv");

    List<String> folders = [
      for (var entry in fake.files.values)
        if (entry.$1.mimeType == "application/vnd.google-apps.folder") entry.$1.name!,
    ];
    expect(folders, ["Cashcaval", "Statements", "Meridian Card"]);

    // A second copy of the period: the folders are reused and the name gets " (2)".
    StatementUpload? second = await keepStatementFile(db, fake,
        account: account,
        source: source,
        importPk: result.importPk!,
        file: november(),
        periodEnd: DateTime(2026, 11, 5));
    expect(second!.fileName, "2026-11-05 Meridian Card statement (2).csv");
    expect(second.folderId, upload.folderId);
    expect(fake.creates, 5);
  });

  test('a failed upload leaves the import in place, and Try again saves the file', () async {
    FakeDriveFiles fake = FakeDriveFiles()..failingCreates = 1;
    ExternalImportResult result = await importFile(november());
    Future<StatementUpload?> keep() => keepStatementFile(db, fake,
        account: account,
        source: source,
        importPk: result.importPk!,
        file: november(),
        periodEnd: DateTime(2026, 11, 5));
    await expectLater(keep(), throwsA(anything));
    ExternalImport stored = (await db.select(db.externalImports).get()).single;
    expect(stored.driveFileId, isNull);
    expect(await db.select(db.externalSourceRows).get(), hasLength(3));

    StatementUpload? retried = await keep();
    expect((await db.select(db.externalImports).get()).single.driveFileId, retried!.fileId);
  });

  test('a source that keeps no files uploads nothing', () async {
    FakeDriveFiles fake = FakeDriveFiles();
    await db.externalAccountsDao
        .setSourceConfig(source.externalSourcePk, "keepFiles", ExternalKeptCopy.none.name);
    ExternalImportResult result = await importFile(november());
    expect(
        await keepStatementFile(db, fake,
            account: account,
            source: source,
            importPk: result.importPk!,
            file: november(),
            periodEnd: DateTime(2026, 11, 5)),
        isNull);
    expect(fake.files, isEmpty);
    expect((await db.select(db.externalImports).get()).single.keptCopy, ExternalKeptCopy.none);
  });

  test('removing an import deletes its rows and the external transactions only it saw',
      () async {
    ExternalImportResult result = await importFile(november());
    ExternalSource notifications = await db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk, ExternalSourceKind.notification,
        label: "Notifications");
    // A notification saw the FreshMart purchase too, so its external transaction stays.
    await db.into(db.externalSourceRows).insert(ExternalSourceRowsCompanion.insert(
          externalSourceFk: notifications.externalSourcePk,
          externalAccountFk: account.externalAccountPk,
          sourceRef: "n:1",
          status: ExternalRowStatus.booked,
          eventDate: DateTime(2026, 11, 4, 12, 5),
          amount: Value(-84),
          externalTransactionFk: Value((await db.select(db.externalTransactions).get())
              .firstWhere((t) => t.amount == -84)
              .externalTransactionPk),
        ));
    int removed = await ExternalImporter(db).removeImport(result.importPk!);
    expect(removed, 3);
    expect(await db.select(db.externalImports).get(), isEmpty);
    List<ExternalTransaction> left = await db.select(db.externalTransactions).get();
    expect(left.map((t) => t.amount), [-84]);
    expect(left.single.sourceKinds, 1 << ExternalSourceKind.notification.index);
    expect(
        (await db.select(db.deleteLogs).get()).map((l) => l.type).toSet(),
        {DeleteLogType.ExternalSourceRow, DeleteLogType.ExternalImport,
            DeleteLogType.ExternalTransaction});
  });

  test('statement file names', () {
    expect(fileExtensionOf("Statement.Nov.XLSX"), ".xlsx");
    expect(fileExtensionOf("statement"), "");
    expect(
        statementFileName(
            periodEnd: DateTime(2026, 11, 5),
            accountName: " Meridian Card ",
            extension: ".pdf",
            taken: {"2026-11-05 Meridian Card statement.pdf",
                "2026-11-05 Meridian Card statement (2).pdf"}),
        "2026-11-05 Meridian Card statement (3).pdf");
    expect(keptCopyOf({}), ExternalKeptCopy.original);
    expect(keptCopyOf({"keepFiles": "decrypted"}), ExternalKeptCopy.decrypted);
    expect(drive.File().name, isNull);
  });
}
