import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/statementFiles.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/external/statementTotals.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_drive_files.dart';
import 'fakes/fake_pdf_reader.dart';
import 'helpers/pdf_fixture.dart';
import 'helpers/pdf_statement_fixtures.dart';
import 'helpers/widget_harness.dart';

// PDF statements through the upload flow without its screens (EA4): the preview against the totals
// the statement prints, the import with its issuer's parser, consecutive statements that chain,
// and the copy kept in Drive. Data is invented.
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
      matchFrom: DateTime(2026, 9, 1),
    );
    source = await db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk, ExternalSourceKind.statement,
        label: "Statements");
  });
  tearDown(() => db.close());

  StatementFile pdfFile(String name) =>
      StatementFile(name: name, bytes: Uint8List.fromList(utf8.encode("%PDF-1.4 $name")));

  Future<(StatementSetup, StatementPreview)> preview(
    List<List<PdfFixtureText>> pages,
    StatementFile file,
  ) async {
    StatementSetup setup = StatementSetup.pdf(readPdfStatement(fragmentsOf(pages)));
    return (
      setup,
      await previewStatement(db, account: account, source: source, file: file, setup: setup),
    );
  }

  Future<ExternalImportResult> import(List<List<PdfFixtureText>> pages, StatementFile file) async {
    (StatementSetup, StatementPreview) read = await preview(pages, file);
    return importStatement(db,
        account: account,
        source: source,
        file: file,
        setup: read.$1,
        preview: read.$2,
        importer: ExternalImporter(db));
  }

  List<List<PdfFixtureText>> october() => btDirectStatement(
        issued: "05.10.2026",
        due: "30.10.2026",
        previous: "0.00",
        used: "398.40",
        repaid: "0.00",
        total: "398.40",
        pages: const [
          [
            BtLine("10.09.2026", "FRESHMART 0423", "-120.40"),
            BtLine("20.09.2026", "BOOKNOOK SRL", "-78.00"),
            BtLine("01.10.2026", "ZIPRIDE* TRIP", "-200.00"),
          ],
        ],
      );

  test('a PDF statement previews against its printed totals and imports with its parser',
      () async {
    StatementFile file = pdfFile("meridian-nov.pdf");
    (StatementSetup, StatementPreview) read = await preview(btNovember(), file);
    StatementPreview first = read.$2;
    expect(first.hasRows, isTrue);
    expect(first.parse.rows, hasLength(13));
    expect(first.totals.check, ExternalTotalsCheck.passed);
    expect(first.totals.lines.map((l) => l.kind), [
      StatementTotalKind.opening,
      StatementTotalKind.debits,
      StatementTotalKind.credits,
      StatementTotalKind.closing,
    ]);
    // Without an earlier statement the period starts at the first row.
    expect(first.periodStart, DateTime(2026, 10, 7));
    expect(first.periodEnd, DateTime(2026, 11, 5));
    expect(first.chain, isNull);
    expect(first.pdfIssues, isEmpty);

    ExternalImportResult result = await import(btNovember(), file);
    expect(result.inserted, 13);
    ExternalImport stored = (await db.select(db.externalImports).get()).single;
    expect(stored.parserId, "btDirect@1");
    expect(stored.totalsCheck, ExternalTotalsCheck.passed);
    expect(stored.openingBalance, -398.40);
    expect(stored.closingBalance, -1260.70);
    expect(stored.totalDebits, 1262.30);
    expect(stored.totalCredits, 400.00);
    // A PDF statement has no column mapping to save.
    expect(await db.externalAccountsDao.tableTemplatesOf(source), isEmpty);
  });

  test('consecutive statements chain, and a card cycle starts after the previous statement',
      () async {
    await import(october(), pdfFile("meridian-oct.pdf"));

    StatementPreview november = (await preview(btNovember(), pdfFile("meridian-nov.pdf"))).$2;
    expect(november.periodStart, DateTime(2026, 10, 6));
    expect(november.periodEnd, DateTime(2026, 11, 5));
    expect(november.chain, isNotNull);
    expect(november.chain!.chained, isTrue);
    expect(november.chain!.previousClosing, -398.40);
    expect(november.previousClosing, isNull);
    await import(btNovember(), pdfFile("meridian-nov.pdf"));

    // December says 1,250.00 was owed before, but November closed at 1,260.70.
    List<List<PdfFixtureText>> december = btDirectStatement(
      issued: "05.12.2026",
      due: "30.12.2026",
      previous: "1250.00",
      used: "50.00",
      repaid: "0.00",
      total: "1300.00",
      pages: const [
        [BtLine("01.12.2026", "CAFE LUNA", "-50.00")],
      ],
    );
    StatementPreview broken = (await preview(december, pdfFile("meridian-dec.pdf"))).$2;
    expect(broken.totals.check, ExternalTotalsCheck.passed);
    expect(broken.periodStart, DateTime(2026, 11, 6));
    expect(broken.chain!.chained, isFalse);
    expect(broken.previousClosing, -1260.70);
    expect(statementChains(-1260.70, -1260.70), isTrue);
    expect(statementChains(-1260.70, -1250.00), isFalse);
  });

  // The statement after October's, whose first payment was made before October's closed and posted later.
  List<List<PdfFixtureText>> latePayment() => btDirectStatement(
        issued: "05.11.2026",
        due: "30.11.2026",
        previous: "398.40",
        used: "91.50",
        repaid: "0.00",
        total: "489.90",
        pages: const [
          [
            BtLine("04.10.2026", "CAFE LUNA", "-12.00"),
            BtLine("18.10.2026", "FRESHMART 0423", "-79.50"),
          ],
        ],
      );

  test('an older statement imported after a newer one deletes none of its payments', () async {
    await import(latePayment(), pdfFile("meridian-nov.pdf"));

    // November started at its first row, so the two periods share October 4 and 5.
    StatementPreview older = (await preview(october(), pdfFile("meridian-oct.pdf"))).$2;
    expect(older.periodEnd, DateTime(2026, 10, 5));
    ImportEffect effect =
        (await tryStatement(db, account: account, source: source, preview: older)).effect;
    expect(effect.others, isEmpty);
    expect(effect.rows.map((r) => r.change), everyElement(ImportChange.added));

    ExternalImportResult result = await import(october(), pdfFile("meridian-oct.pdf"));
    expect([result.inserted, result.deleted], [3, 0]);
    List<ExternalTransaction> stored = await db.select(db.externalTransactions).get();
    expect(stored.map((t) => t.amount), unorderedEquals([-120.40, -78.0, -200.0, -12.0, -79.50]));

    // Either file again changes nothing.
    for ((List<List<PdfFixtureText>>, String) again in [
      (latePayment(), "meridian-nov.pdf"),
      (october(), "meridian-oct.pdf"),
    ]) {
      expect((await import(again.$1, pdfFile(again.$2))).importPk, isNull);
    }
    expect(await db.select(db.externalTransactions).get(), hasLength(5));
  });

  for (bool newestFirst in [false, true]) {
    test("a payment that posted after a statement closed counts on the next one"
        "${newestFirst ? ", also when that one was imported first" : ""}", () async {
      List<(List<List<PdfFixtureText>>, String)> files = [
        (october(), "meridian-oct.pdf"),
        (latePayment(), "meridian-nov.pdf"),
      ];
      for ((List<List<PdfFixtureText>>, String) file in newestFirst ? files.reversed : files) {
        await import(file.$1, pdfFile(file.$2));
      }

      // The lines after the day from which the account is matched.
      Future<List<BalanceLine>> balanceLines() async => (await loadBalanceCheck(
            db,
            account,
            now: DateTime(2026, 11, 20),
          )).reconciler.lines.lines.skip(1).toList();
      List<BalanceLine> lines = await balanceLines();
      expect(lines.map((line) => line.balance), [-398.40, -489.90]);
      // October has none before it to compare with. The payment of Oct 4 is on November's statement.
      expect(lines.map((line) => line.status), [BalanceLineStatus.unchecked, BalanceLineStatus.matches]);
      expect(lines.last.rows.map((row) => row.amount), [-12.0, -79.50]);

      // Without November's statement, October's payments all count in its balance.
      ExternalImport november = (await db.select(db.externalImports).get())
          .firstWhere((i) => i.fileName == "meridian-nov.pdf");
      await ExternalImporter(db).removeImport(november.externalImportPk);
      lines = await balanceLines();
      expect(lines.single.balance, -398.40);
      expect(lines.single.rows, hasLength(3));
    });
  }

  test('a statement source keeps the original by default; a protected PDF can keep a decrypted copy',
      () async {
    expect(keptCopyOf({}), ExternalKeptCopy.original);
    FakePdfReader reader = FakePdfReader(fragmentsOf(btNovember(), protected: true), password: "nov-2026");
    StatementFile file = pdfFile("meridian-nov.pdf")
      ..password = "nov-2026"
      ..protected = true;
    ExternalImportResult result = await import(btNovember(), file);
    FakeDriveFiles drive = FakeDriveFiles();

    Future<List<int>> uploaded(String id) async =>
        [for (List<int> chunk in await drive.media[id]!.stream.toList()) ...chunk];

    StatementUpload? original = await keepStatementFile(db, drive,
        account: account,
        source: source,
        importPk: result.importPk!,
        file: file,
        periodEnd: DateTime(2026, 11, 5),
        pdfReader: reader);
    expect(original!.fileName, "2026-11-05 Meridian Card statement.pdf");
    expect(await uploaded(original.fileId), file.bytes);
    expect(reader.decryptedCopies, 0);
    expect((await db.select(db.externalImports).get()).single.keptCopy, ExternalKeptCopy.original);

    await db.externalAccountsDao
        .setSourceConfig(source.externalSourcePk, "keepFiles", ExternalKeptCopy.decrypted.name);
    StatementUpload? decrypted = await keepStatementFile(db, drive,
        account: account,
        source: source,
        importPk: result.importPk!,
        file: file,
        periodEnd: DateTime(2026, 11, 5),
        pdfReader: reader);
    expect(await uploaded(decrypted!.fileId), FakePdfReader.decryptedBytes);
    expect(reader.decryptedCopies, 1);
    expect(reader.tried.last, "nov-2026");
    expect((await db.select(db.externalImports).get()).single.keptCopy, ExternalKeptCopy.decrypted);
    expect(drive.media[decrypted.fileId]!.contentType, "application/pdf");

    // A PDF without a password has nothing to remove: the original goes up as the decrypted copy.
    StatementFile open = pdfFile("meridian-open.pdf");
    StatementUpload? same = await keepStatementFile(db, drive,
        account: account,
        source: source,
        importPk: result.importPk!,
        file: open,
        periodEnd: DateTime(2026, 11, 5),
        pdfReader: reader);
    expect(await uploaded(same!.fileId), open.bytes);
    expect(reader.decryptedCopies, 1);
    expect(
      drive.files.values.where((f) => f.$1.mimeType == "application/vnd.google-apps.folder"),
      hasLength(3),
    );
  });

  test('a PDF file is recognised by its extension or its header', () {
    expect(pdfFile("statement.pdf").isPdf, isTrue);
    expect(
      StatementFile(name: "download", bytes: Uint8List.fromList(utf8.encode("\n%PDF-1.7 rest"))).isPdf,
      isTrue,
    );
    expect(StatementFile(name: "nov.csv", bytes: Uint8List.fromList(utf8.encode("a;b"))).isPdf,
        isFalse);
  });
}
