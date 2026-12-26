import 'dart:convert';

import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/iban.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/external/statementPasswords.dart';
import 'package:budget/struct/external/statementTableParser.dart';
import 'package:budget/struct/sharedFiles/shareRouting.dart';
import 'package:budget/struct/sharedFiles/sharedFile.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes/fake_pdf_reader.dart';
import 'fakes/memory_secret_store.dart';
import 'helpers/pdf_fixture.dart';
import 'helpers/pdf_statement_fixtures.dart';
import 'helpers/widget_harness.dart';

// What a shared file is, where a share goes and which account a statement belongs to
// (docs/features/share-target.md §3). Data is invented.

Uint8List bytesOf(String text) => Uint8List.fromList(utf8.encode(text));
final Uint8List jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, ...List.filled(20, 1)]);
final Uint8List png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, ...List.filled(20, 1)]);
final Uint8List heic = Uint8List.fromList([0, 0, 0, 24, ...ascii.encode("ftypheic"), ...List.filled(20, 0)]);
final Uint8List zip = Uint8List.fromList([0x50, 0x4B, 0x03, 0x04, ...List.filled(20, 0)]);
final Uint8List pdf = bytesOf("%PDF-1.4 invented");

PdfStatementText page(List<String> lines) => fragmentsOf([
  [for (int i = 0; i < lines.length; i++) PdfFixtureText(40, 40.0 + i * 20, lines[i])],
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('what a file is', () {
    SharedFileKind kind(String? name, String? type, Uint8List bytes) =>
        SharedFile(name: name, type: type, bytes: bytes).kind;

    test('the content decides before the name and the declared type', () {
      expect(kind("photo.csv", "text/csv", jpeg), SharedFileKind.image);
      expect(kind("scan.jpg", "image/jpeg", pdf), SharedFileKind.pdf);
      expect(kind("IMG_1", "application/octet-stream", heic), SharedFileKind.image);
      expect(kind(null, null, png), SharedFileKind.image);
    });

    test('the name decides before the declared type', () {
      expect(kind("export.csv", "application/vnd.ms-excel", bytesOf("a;b")), SharedFileKind.table);
      expect(kind("export.csv", "image/*", bytesOf("a;b")), SharedFileKind.table);
      expect(kind("export.xlsx", "*/*", zip), SharedFileKind.table);
    });

    test('a file without an extension goes by its declared type', () {
      expect(kind("export", "text/comma-separated-values", bytesOf("a;b")), SharedFileKind.table);
      expect(kind("notes", "text/plain", bytesOf("a;b")), SharedFileKind.other);
      expect(kind("letter.docx", "*/*", zip), SharedFileKind.other);
    });

    test('a name loses its folders and control characters, and gets the extension it lacks', () {
      String name(String? given, String? type, Uint8List bytes) =>
          SharedFile(name: given, type: type, bytes: bytes).name;
      expect(name("../../files/nov.pdf", null, pdf), "nov.pdf");
      expect(name("a\\b\u0000c.pdf", null, pdf), "bc.pdf");
      expect(name("statement", "application/pdf", pdf), "statement.pdf");
      expect(name("export", "text/csv", bytesOf("a;b")), "export.csv");
      expect(
        name("export", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", zip),
        "export.xlsx",
      );
      expect(name(null, null, jpeg), "shared.jpg");
      expect(name("${"n" * 300}.pdf", null, pdf), "${"n" * 120}.pdf");
    });
  });

  group('where a share goes', () {
    SharedFile photo() => SharedFile(name: "a.jpg", bytes: jpeg);
    SharedFile table() => SharedFile(name: "a.csv", bytes: bytesOf("a;b"));
    SharedFile document() => SharedFile(name: "a.pdf", bytes: pdf);

    test('tables, known formats and locked PDFs are statements', () {
      SharedFile one = document();
      SharedFile two = document();
      expect(routeOfShare([table(), table()], {}), ShareRoute.statements);
      expect(routeOfShare([one], {one: const ExaminedPdf(locked: true)}), ShareRoute.statements);
      expect(
        routeOfShare([one], {one: const ExaminedPdf(openedBy: {"a"})}),
        ShareRoute.statements,
      );
      // One statement among several PDFs makes the share a batch of statements.
      expect(
        routeOfShare([one, two], {one: const ExaminedPdf(), two: const ExaminedPdf(locked: true)}),
        ShareRoute.statements,
      );
    });

    test('photos and PDFs in no known format ask', () {
      SharedFile file = document();
      expect(routeOfShare([photo()], {}), ShareRoute.ask);
      expect(routeOfShare([file], {file: const ExaminedPdf()}), ShareRoute.ask);
      expect(routeOfShare([photo(), file], {file: const ExaminedPdf()}), ShareRoute.ask);
    });

    test('photos together with statements are refused', () {
      SharedFile file = document();
      expect(routeOfShare([photo(), table()], {}), ShareRoute.mixed);
      expect(
        routeOfShare([photo(), file], {file: const ExaminedPdf(locked: true)}),
        ShareRoute.mixed,
      );
    });
  });

  group('with a database', () {
    late FinanceDatabase db;
    late ExternalAccount card;
    late ExternalAccount gold;
    late StatementPasswords passwords;

    Future<ExternalAccount> link(String walletPk, String name) async {
      await db.into(db.wallets).insert(
        WalletsCompanion.insert(
          walletPk: Value(walletPk),
          name: name,
          order: 0,
          currency: const Value("ron"),
        ),
      );
      return db.externalAccountsDao.createAccount(
        walletPk: walletPk,
        currency: "ron",
        name: name,
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10),
      );
    }

    Future<ExternalSource> sourceOf(ExternalAccount account) => db.externalAccountsDao.sourceOfKind(
      account.externalAccountPk,
      ExternalSourceKind.statement,
      label: "Statements",
    );

    Future<void> addImport(ExternalAccount account, {String? parser, String? sha256}) async {
      ExternalSource source = await sourceOf(account);
      await db.into(db.externalImports).insert(
        ExternalImportsCompanion.insert(
          externalSourceFk: source.externalSourcePk,
          externalAccountFk: account.externalAccountPk,
          periodStart: DateTime(2026, 10),
          periodEnd: DateTime(2026, 10, 31),
          complete: true,
          status: ExternalImportStatus.applied,
          totalsCheck: ExternalTotalsCheck.passed,
          rowCount: 1,
          parserId: Value(parser),
          fileSha256: Value(sha256),
        ),
      );
    }

    setUp(() async {
      await loadTestSettings();
      db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
      global.database = db;
      card = await link("card", "Meridian Card");
      gold = await link("gold", "Meridian Gold");
      passwords = StatementPasswords(store: MemorySecretStore(), web: false);
    });
    tearDown(() => db.close());

    Future<ExaminedPdf> examine(FakePdfReader reader) =>
        examinePdf(db, pdf, reader: reader, passwords: passwords);

    test('a built-in format recognises a statement, and a receipt has no format', () async {
      ExaminedPdf statement = await examine(FakePdfReader(fragmentsOf(uniNovember())));
      expect(statement.parser?.id, "uniCredit");
      expect(statement.isStatement, isTrue);
      ExaminedPdf receipt = await examine(FakePdfReader(page(["FRESHMART", "MILK 6.40"])));
      expect(receipt.isStatement, isFalse);
      expect(receipt.text!.pages, hasLength(1));
    });

    test('a protected PDF tries each saved password once and names the accounts it opened for', () async {
      FakePdfReader reader = FakePdfReader(page(["Statement"]), password: "4821");
      expect((await examine(reader)).locked, isTrue);

      await passwords.save(card.externalAccountPk, "1111");
      expect((await examine(reader)).locked, isTrue);

      await passwords.save(gold.externalAccountPk, "4821");
      ExaminedPdf opened = await examine(reader);
      expect(opened.locked, isFalse);
      expect(opened.openedBy, {gold.externalAccountPk});
      expect(opened.isStatement, isTrue);

      await passwords.save(card.externalAccountPk, "4821");
      reader.tried.clear();
      expect((await examine(reader)).openedBy, {card.externalAccountPk, gold.externalAccountPk});
      expect(reader.tried, [null, "4821"]);
    });

    test('a file that PDFium cannot open is unreadable', () async {
      ExaminedPdf examined = await examine(FakePdfReader(page(["x"]), unreadable: true));
      expect(examined.unreadable, isTrue);
      expect(examined.isStatement, isFalse);
    });

    Future<StatementAccountGuess> guess({
      List<StatementTable>? tables,
      ExaminedPdf? examined,
      StatementFile? file,
    }) => guessStatementAccount(
      db,
      file: file ?? StatementFile(name: "nov.pdf", bytes: pdf),
      tables: tables,
      pdf: examined,
    );

    test('nothing names an account at its first statement', () async {
      StatementAccountGuess first = await guess(
        examined: await examine(FakePdfReader(fragmentsOf(uniNovember()))),
      );
      expect(first.accountPk, isNull);
      expect(first.sameFormat, isEmpty);
    });

    test('an earlier statement in the same format names its account, until two accounts have one', () async {
      ExaminedPdf examined = await examine(FakePdfReader(fragmentsOf(uniNovember())));
      // The parser's version changes with the app.
      await addImport(gold, parser: "uniCredit@0");
      await addImport(card, parser: "btDirect@1");
      expect((await guess(examined: examined)).accountPk, gold.externalAccountPk);

      await addImport(card, parser: "uniCredit@1");
      StatementAccountGuess both = await guess(examined: examined);
      expect(both.accountPk, isNull);
      expect(both.sameFormat, {card.externalAccountPk, gold.externalAccountPk});
    });

    test('a saved table format names its account', () async {
      StatementTable table = statementTableFromCsv(
        "Date;Details;Debit;Credit\n03.11.2026;ZIPRIDE*TRIP;23,40;",
      );
      ExternalSource source = await sourceOf(gold);
      await db.externalAccountsDao.saveTableTemplate(
        source.externalSourcePk,
        name: "Gold",
        definition: suggestStatementTemplate(table).toJson(),
      );
      expect((await guess(tables: [table])).accountPk, gold.externalAccountPk);
      StatementTable other = statementTableFromCsv("When;Shop;Spent\n03.11.2026;ZIPRIDE;23,40");
      expect((await guess(tables: [other])).accountPk, isNull);
    });

    test('the password and the IBAN count before the format, and the same file before both', () async {
      ExaminedPdf examined = ExaminedPdf(
        text: page(["Statement"]),
        openedBy: {card.externalAccountPk},
      );
      await addImport(gold, parser: "uniCredit@1");
      expect((await guess(examined: examined)).accountPk, card.externalAccountPk);

      StatementFile file = StatementFile(name: "nov.pdf", bytes: pdf);
      await addImport(gold, sha256: file.sha256);
      expect((await guess(examined: examined, file: file)).accountPk, gold.externalAccountPk);
    });

    test('the first IBAN on the statement names the account', () async {
      await db.externalAccountsDao.updateAccount(
        gold.copyWith(iban: const Value("RO49AAAA1B31007593840000")),
      );
      ExaminedPdf own = ExaminedPdf(
        text: page(["Account RO49 AAAA 1B31 0075 9384 0000", "Transfer to RO09BCYP0000001234567890"]),
      );
      expect((await guess(examined: own)).accountPk, gold.externalAccountPk);
      // A transfer to the user's other account doesn't make the statement that account's.
      ExaminedPdf other = ExaminedPdf(
        text: page(["Account RO09 BCYP 0000 0012 3456 7890", "Transfer to RO49AAAA1B31007593840000"]),
      );
      expect((await guess(examined: other)).accountPk, isNull);
    });
  });

  test('an IBAN is found with and without spaces, whatever its length', () {
    expect(firstIbanIs("IBAN DE89 3704 0044 0532 0130 00 BIC X", "DE89370400440532013000"), isTrue);
    expect(firstIbanIs("NO93 8601 1117 947", "NO9386011117947"), isTrue);
    expect(firstIbanIs("no account number", "DE89370400440532013000"), isFalse);
    expect(firstIbanIs("DE89 3704 0044 0532 0130 00", ""), isFalse);
  });

  test('a tax number or a reference before the IBAN does not hide it', () {
    const String iban = "RO49AAAA1B31007593840000";
    for (String before in [
      "BANCA EXEMPLU S.A. CUI RO361757 CAPITAL SOCIAL 100 LEI",
      "CUI RO12345678\nCONT CURENT",
      "VAT RO12345678 10 DEC 2026",
      "NR EX12 STATEMENT NUMBER ONE",
    ]) {
      expect(firstIbanIs("$before\nIBAN $iban", iban), isTrue, reason: before);
      expect(firstIbanIs("$before IBAN RO49 AAAA 1B31 0075 9384 0000 LEI", iban), isTrue, reason: before);
      // The first IBAN still decides.
      expect(
        firstIbanIs("$before\nIBAN RO09BCYP0000001234567890\nTransfer to $iban", iban),
        isFalse,
        reason: before,
      );
    }
  });

  test('an IBAN has the length of its country and a checksum that fits', () {
    for (String iban in [
      "NO9386011117947",
      "BE68539007547034",
      "GB82WEST12345698765432",
      "RO49AAAA1B31007593840000",
      "FR1420041010050500013M02606",
      "MT84MALT011000012345MTLCAST001S",
    ]) {
      expect(startsWithIban(iban), isTrue, reason: iban);
      expect(startsWithIban(iban + "LEI"), isTrue, reason: iban);
      expect(startsWithIban(iban.substring(0, iban.length - 1)), isFalse, reason: iban);
    }
    expect(startsWithIban("RO48AAAA1B31007593840000"), isFalse);
    expect(startsWithIban("EX12STATEMENTNUMBERONE"), isFalse);
    expect(startsWithIban("RO4"), isFalse);
  });
}
