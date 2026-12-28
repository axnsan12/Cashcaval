import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/receiptReviewPage.dart' show receiptScanAttachPhotoSetting;
import 'package:budget/pages/sharedFiles/sharedFilesFlow.dart';
import 'package:budget/struct/ai/aiProviders.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/openRouterClient.dart';
import 'package:budget/struct/external/pdfiumText.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/external/statementPasswords.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart' show appStateSettings;
import 'package:budget/struct/sharedFiles/sharedFile.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;

import 'fakes/fake_pdf_reader.dart';
import 'fakes/memory_secret_store.dart';
import 'helpers/file_storage.dart';
import 'helpers/pdf_fixture.dart';
import 'helpers/pdf_statement_fixtures.dart';
import 'helpers/settle_io.dart' show settleIo, appears, disappears;
import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart';

// What the user sees after sharing files with Cashcaval: SH-01 to SH-04 of docs/features/share-target.md. Data
// is invented.

SharedFile shared(StatementFile file) => SharedFile(name: file.name, bytes: file.bytes);

SharedFile photo(String name) =>
    SharedFile(name: name, bytes: img.encodeJpg(img.Image(width: 30, height: 40)));

SharedFile document(String name) =>
    SharedFile(name: name, bytes: Uint8List.fromList(utf8.encode("%PDF-1.4 $name")));

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount card;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  setUp(() async {
    secretStore = MemorySecretStore();
    statementPasswords = StatementPasswords(web: false);
    statementPdfReader = FakePdfReader(
      fragmentsOf([[const PdfFixtureText(40, 40, "FRESHMART")]]),
    );
    await connectTestFiles();
    keptReceiptPhotos = null;
  });
  tearDown(() => statementPdfReader = const PdfiumStatementReader());

  Finder key(String name) => find.byKey(ValueKey(name));

  Future<void> waitFor(WidgetTester tester, Finder finder) =>
      settleIo(tester, until: appears(finder));

  // Waits until the preview has tried out the import. The try holds the database, so a read inside runAsync before its
  // end would never finish.
  Future<void> waitForPreview(WidgetTester tester) => waitFor(
        tester,
        find.byWidgetPredicate((widget) =>
            widget is Button &&
            !widget.disabled &&
            const [ValueKey("statement-preview-import"), ValueKey("statement-preview-import-anyway")]
                .contains(widget.key)),
      );

  // The account that the preview's first row names.
  Finder previewAccount(String name) =>
      find.descendant(of: key("statement-preview-account"), matching: find.text(name));

  // Shares [files] and waits for [until], the first thing the user sees.
  Future<void> share(
    WidgetTester tester,
    List<SharedFile> files, {
    required Finder until,
    double textScale = 1,
  }) async {
    await pumpAndOpen(
      tester,
      (context) => openShare(context, Share(files: files)),
      textScale: textScale,
    );
    await waitFor(tester, until);
  }

  // Links "Meridian Gold" to an account of its own.
  Future<ExternalAccount> linkGold(WidgetTester tester) => run(tester, () async {
    await db.into(db.wallets).insert(
      WalletsCompanion.insert(
        walletPk: const Value("gold"),
        name: "Gold",
        order: 1,
        currency: const Value("ron"),
      ),
    );
    return db.externalAccountsDao.createAccount(
      walletPk: "gold",
      currency: "ron",
      name: "Meridian Gold",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10),
    );
  });

  // Saves the November statement's columns as the account's format, as an earlier import does.
  Future<void> saveFormat(WidgetTester tester, ExternalAccount account) => run(tester, () async {
    ExternalSource source = await db.externalAccountsDao.sourceOfKind(
      account.externalAccountPk,
      ExternalSourceKind.statement,
      label: "Statements",
    );
    StatementSetup setup = await setupStatement(
      db,
      source,
      readStatementTables(novemberStatement()),
    );
    await db.externalAccountsDao.saveTableTemplate(
      source.externalSourcePk,
      name: account.name,
      definition: setup.template.toJson(),
    );
  });

  Future<List<ExternalImport>> imports(WidgetTester tester) =>
      run(tester, () => db.select(db.externalImports).get());

  Future<List<ExternalSource>> sources(WidgetTester tester) =>
      run(tester, () => db.select(db.externalSources).get());

  for (double textScale in [1.0, 1.5]) {
    testWidgets('a photo asks whether to scan or attach it, at text scale $textScale (SH-01)', (
      tester,
    ) async {
      phoneScreen(tester, width: 360, height: 760);
      (db, card) = await openStatementDatabase(tester);
      await share(
        tester,
        [photo("IMG_2041.jpg")],
        until: find.text("Shared Photo"),
        textScale: textScale,
      );

      expect(find.text("Shared Photo"), findsOneWidget);
      expect(find.text("IMG_2041.jpg"), findsOneWidget);
      expect(find.text("No AI key"), findsOneWidget);
      expect(key("shared-new-transaction"), findsOneWidget);
      // A photo is never a statement.
      expect(key("shared-import-statement"), findsNothing);
      expect(tester.takeException(), isNull);
      expect(tester.getBottomLeft(key("shared-new-transaction")).dy, lessThanOrEqualTo(760));
    });
  }

  // Only a key lets a scan start.
  void addKey() => secretStore = MemorySecretStore()..values[geminiApiKeySecret] = "fake-gemini-key-1234";

  testWidgets('Scan Receipt starts a scan with the shared photos', (tester) async {
    addKey();
    phoneScreen(tester);
    (db, card) = await openStatementDatabase(tester);
    await share(tester, [photo("one.jpg"), photo("two.jpg")], until: find.text("Shared Photos"));
    expect(find.text("Shared Photos"), findsOneWidget);
    expect(find.text("2 files"), findsOneWidget);

    await tester.tap(key("shared-scan-receipt"));
    await settleIo(tester, until: appears(find.byType(AddTransactionPage)));
    AddTransactionPage page = tester.widget(find.byType(AddTransactionPage));
    expect(page.startWithItems!.scan, isTrue);
    expect([for (PickedReceiptFile f in page.startWithItems!.photos!.files) f.name], ["one.jpg", "two.jpg"]);
    // A scan that is closed offers the photos again, and a save attaches them.
    expect(keptReceiptPhotos, same(page.startWithItems!.photos));
    expect([for (SharedFile f in page.sharedFiles) f.name], ["one.jpg", "two.jpg"]);
  });

  testWidgets('a scan with a model that may train on the photo waits for the permission', (tester) async {
    List<http.Request> sent = [];
    OpenRouterClient realClient = openRouterClient;
    addTearDown(() => openRouterClient = realClient);
    openRouterClient = OpenRouterClient(
      httpClient: () => MockClient((request) async {
        sent.add(request);
        return http.Response("{}", 401);
      }),
      allowTraining: openRouterTrainingAllowed,
    );
    // The default model of a user with only this key is free and needs training allowed.
    secretStore = MemorySecretStore()..values[openRouterApiKeySecret] = "sk-or-invented-4321";
    phoneScreen(tester);
    (db, card) = await openStatementDatabase(tester);
    await share(tester, [photo("one.jpg")], until: find.text("Shared Photo"));
    expect(find.text("Fills in the items with AI"), findsOneWidget);
    await tester.tap(key("shared-scan-receipt"));
    await waitFor(tester, key("ai-needs-training"));

    expect(key("gemini-error"), findsNothing);
    await tester.tap(find.text("Agree and Send"));
    await settle(tester);
    expect(sent, isEmpty);
    await tester.tap(find.text("Allow Training"));
    await waitFor(tester, find.text("Allow"));
    await tester.tap(find.text("Allow"));
    await settleIo(tester, until: disappears(key("ai-needs-training")));
    await tester.tap(find.text("Agree and Send"));
    await waitFor(tester, key("gemini-error"));
    expect(sent.single.body, contains("data:image/jpeg;base64,"));
  });

  testWidgets('without a key, Scan Receipt says what it needs, and can go for good', (tester) async {
    phoneScreen(tester);
    (db, card) = await openStatementDatabase(tester);
    await share(tester, [photo("one.jpg")], until: find.text("Shared Photo"));
    await tester.tap(key("shared-scan-receipt"));
    await settleIo(tester, until: appears(find.textContaining("Add your AI key in the AI settings")));
    await tester.tap(find.text("Don't show again"));
    // The photo is still there to attach.
    await settleIo(tester, until: appears(key("shared-new-transaction")));
    expect(key("shared-scan-receipt"), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await settleIo(tester, until: disappears(key("shared-new-transaction")));

    // The next photo has nothing to ask about.
    await share(tester, [photo("two.jpg")], until: find.byType(AddTransactionPage));
    AddTransactionPage page = tester.widget(find.byType(AddTransactionPage));
    expect(page.startWithItems, isNull);
    expect([for (SharedFile f in page.sharedFiles) f.name], ["two.jpg"]);
  });

  testWidgets('a scan leaves nothing to attach when receipts are not attached by default', (tester) async {
    addKey();
    phoneScreen(tester);
    (db, card) = await openStatementDatabase(tester);
    appStateSettings[receiptScanAttachPhotoSetting] = false;
    await share(tester, [photo("one.jpg")], until: find.text("Shared Photo"));
    await tester.tap(key("shared-scan-receipt"));
    await waitFor(tester, find.byType(AddTransactionPage));
    expect(tester.widget<AddTransactionPage>(find.byType(AddTransactionPage)).sharedFiles, isEmpty);
  });

  testWidgets('a photo that cannot be read for a scan brings the sheet back', (tester) async {
    addKey();
    phoneScreen(tester);
    (db, card) = await openStatementDatabase(tester);
    await share(tester, [
      SharedFile(name: "broken.jpg", bytes: Uint8List.fromList([0xFF, 0xD8, 0xFF, 0, 1, 2])),
    ], until: key("shared-scan-receipt"));
    await tester.tap(key("shared-scan-receipt"));
    await settleIo(tester, until: appears(find.text("OK")));
    expect(find.text("broken.jpg"), findsWidgets);
    await tester.tap(find.text("OK"));
    await settle(tester);
    expect(key("shared-new-transaction"), findsOneWidget);
  });

  testWidgets('more photos than a receipt can have can only be attached', (tester) async {
    phoneScreen(tester);
    (db, card) = await openStatementDatabase(tester);
    await share(
      tester,
      [for (int i = 0; i < 4; i++) photo("p$i.jpg")],
      until: find.text("Up to 3 photos"),
    );
    expect(find.text("Up to 3 photos"), findsOneWidget);
    await tester.tap(key("shared-scan-receipt"));
    await settle(tester);
    expect(key("shared-scan-receipt"), findsOneWidget);
    expect(find.byType(AddTransactionPage), findsNothing);
  });

  testWidgets('a PDF in no known format asks what it is (SH-02)', (tester) async {
    phoneScreen(tester, width: 360, height: 760);
    (db, card) = await openStatementDatabase(tester);
    await share(
      tester,
      [document("document-88213.pdf")],
      until: find.text("Shared File"),
      textScale: 1.3,
    );
    expect(find.text("Shared File"), findsOneWidget);
    expect(find.textContaining("1 page"), findsOneWidget);
    expect(key("shared-scan-receipt"), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(key("shared-import-statement"));
    await waitFor(tester, find.text("Meridian Card"));
    // Nothing names an account, so the sheet lists them (SH-03).
    expect(find.text("Import Statement"), findsOneWidget);
    expect(find.text("Meridian Card"), findsOneWidget);
    expect(find.text("No statements yet"), findsOneWidget);
    expect(find.text("Link External Account"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a statement in a saved format opens the preview of its account (SH-04)', (
    tester,
  ) async {
    phoneScreen(tester);
    (db, card) = await openStatementDatabase(tester);
    await linkGold(tester);
    await saveFormat(tester, card);
    await share(tester, [shared(novemberStatement())], until: find.text("Statement Preview"));
    await waitForPreview(tester);
    expect(find.text("Statement Preview"), findsOneWidget);
    // The Change sheet marks the account whose format the file has.
    await tester.tap(key("statement-preview-account"));
    await settle(tester);
    expect(find.text("Same format · No statements yet"), findsOneWidget);
    await tester.tapAt(const Offset(200, 5));
    await settle(tester);
    expect(previewAccount("Meridian Card"), findsOneWidget);
    expect(await imports(tester), isEmpty);

    await tester.tap(find.text("Import 3 Rows"));
    await waitFor(tester, find.text("Statement Imported"));
    ExternalImport imported = (await imports(tester)).single;
    expect(imported.externalAccountFk, card.externalAccountPk);
    expect(imported.fileName, "meridian-nov.csv");
  });

  testWidgets('Change moves a statement to another account, and the first keeps no trace of it', (
    tester,
  ) async {
    phoneScreen(tester);
    (db, card) = await openStatementDatabase(tester);
    ExternalAccount gold = await linkGold(tester);
    await saveFormat(tester, gold);
    // A PDF in a known format whose account nothing names.
    statementPdfReader = FakePdfReader(fragmentsOf(uniNovember()));
    await share(tester, [document("nov.pdf")], until: find.text("Meridian Card"));
    await tester.tap(find.text("Meridian Card"));
    await waitForPreview(tester);
    expect(find.text("Statement Preview"), findsOneWidget);
    expect((await sources(tester)).map((s) => s.externalAccountFk), contains(card.externalAccountPk));

    await tester.tap(key("statement-preview-account"));
    await settle(tester);
    // Closing the sheet leaves the preview as it is.
    await tester.tapAt(const Offset(200, 5));
    await settle(tester);
    expect(find.text("Statement Preview"), findsOneWidget);

    await tester.tap(key("statement-preview-account"));
    await settle(tester);
    await tester.tap(key("shared-account-" + gold.externalAccountPk));
    await waitFor(tester, previewAccount("Meridian Gold"));
    await waitForPreview(tester);
    expect(find.text("Statement Preview"), findsOneWidget);
    expect(previewAccount("Meridian Gold"), findsOneWidget);
    expect((await sources(tester)).map((s) => s.externalAccountFk), [gold.externalAccountPk]);
  });

  testWidgets('a protected statement asks for its password after the account, and only once', (
    tester,
  ) async {
    phoneScreen(tester);
    (db, card) = await openStatementDatabase(tester);
    ExternalAccount gold = await linkGold(tester);
    statementPdfReader = FakePdfReader(fragmentsOf(uniNovember()), password: "4821");
    await share(tester, [document("nov.pdf")], until: find.text("Meridian Card"));
    // A PDF with a password is a statement, so the first question is the account.
    await tester.tap(find.text("Meridian Card"));
    await waitFor(tester, find.byType(EditableText));
    expect(find.text("Statement Preview"), findsNothing);
    await tester.enterText(find.byType(EditableText).first, "4821");
    await settle(tester);
    await tester.tap(find.text("Open"));
    await waitForPreview(tester);
    expect(find.text("Statement Preview"), findsOneWidget);

    await tester.tap(key("statement-preview-account"));
    await settle(tester);
    await tester.tap(key("shared-account-" + gold.externalAccountPk));
    await waitFor(tester, previewAccount("Meridian Gold"));
    expect(find.text("Statement Preview"), findsOneWidget);
  });

  testWidgets('several statements open one after another', (tester) async {
    phoneScreen(tester);
    (db, card) = await openStatementDatabase(tester);
    await saveFormat(tester, card);
    await share(tester, [
      shared(novemberStatement(name: "one.csv")),
      shared(csvStatement("two.csv", [
        "Date;Details;Debit;Credit;Balance",
        "03.12.2026;ZIPRIDE*TRIP;12,40;;1.204,50",
      ])),
      shared(csvStatement("three.csv", [
        "Date;Details;Debit;Credit;Balance",
        "03.01.2027;ZIPRIDE*TRIP;12,40;;1.204,50",
      ])),
    ], until: find.text("Statement 1 of 3"));
    await waitForPreview(tester);
    expect(find.text("Statement 1 of 3"), findsOneWidget);
    await tester.tap(find.text("Import 3 Rows"));
    await waitFor(tester, find.text("Statement Imported"));
    await tester.binding.handlePopRoute();
    await waitFor(tester, find.text("Statement 2 of 3"));

    // An imported statement goes straight to the next one. One that is closed asks first.
    await waitForPreview(tester);
    expect(find.text("Statement 2 of 3"), findsOneWidget);
    await tester.binding.handlePopRoute();
    await waitFor(tester, find.text("1 Statement Left"));
    expect(find.text("1 Statement Left"), findsOneWidget);
    await tester.tap(find.text("Next Statement"));
    await waitFor(tester, find.text("Statement 3 of 3"));
    await waitForPreview(tester);
    expect(find.text("Statement 3 of 3"), findsOneWidget);
    await tester.binding.handlePopRoute();
    await waitFor(tester, find.text("open"));
    expect(find.text("open"), findsOneWidget);
    expect([for (ExternalImport i in await imports(tester)) i.fileName], ["one.csv"]);
  });

  testWidgets('without an external account, the statement links one and goes on', (tester) async {
    phoneScreen(tester);
    (db, card) = await openStatementDatabase(tester);
    await run(tester, () => db.externalAccountsDao.unlinkAccount(card.externalAccountPk));
    await share(tester, [shared(novemberStatement())], until: key("shared-account-link"));
    expect(find.text("Meridian Card"), findsNothing);
    await tester.tap(key("shared-account-link"));
    await settle(tester);
    await tester.tap(find.text("Card").last);
    await settle(tester);
    // The statement is the first source, so the sheet has one button in place of the sources.
    expect(key("external-source-option-statement"), findsNothing);
    await tester.ensureVisible(key("external-link-for-statement"));
    await settle(tester);
    await tester.tap(key("external-link-for-statement"));
    await waitFor(tester, find.text("Statement Columns"));
    expect(find.text("Statement Columns"), findsOneWidget);
    expect((await run(tester, () => db.externalAccountsDao.getAccounts())).single.name, "Card");
  });

  testWidgets('files that cannot be used say why', (tester) async {
    phoneScreen(tester);
    (db, card) = await openStatementDatabase(tester);
    Future<void> expectRefusal(Share share, String title, String description) async {
      await pumpAndOpen(tester, (context) => openShare(context, share));
      await waitFor(tester, find.text(title));
      expect(find.text(title), findsOneWidget);
      expect(find.text(description), findsOneWidget);
      await tester.tap(find.text("OK"));
      await settle(tester);
      expect(find.text(title), findsNothing);
    }

    await expectRefusal(
      const Share(files: [], unreadable: 1),
      "Couldn't Open the Shared File",
      "Share it again, or save it and pick it in Cashcaval.",
    );
    await expectRefusal(
      const Share(files: [], tooLarge: 1),
      "Couldn't Open the Shared File",
      "A shared file can have up to 50 MB.",
    );
    await expectRefusal(
      Share(files: [SharedFile(name: "letter.docx", bytes: Uint8List.fromList([1, 2]))]),
      "Can't Use This File",
      "Cashcaval reads PDF, CSV, Excel and image files.",
    );
    await expectRefusal(
      Share(files: [photo("a.jpg"), shared(novemberStatement())]),
      "Can't Use These Files Together",
      "Share statements and photos separately.",
    );
    await expectRefusal(
      Share(files: [SharedFile(name: "old.xls", bytes: Uint8List.fromList([
        0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, ...List.filled(64, 0),
        for (int unit in "Workbook".codeUnits) ...[unit, 0], 0, 0,
      ]))]),
      "Can't Use This File",
      "Cashcaval reads .xlsx files. Save this one as .xlsx or CSV first.",
    );
    statementPdfReader = FakePdfReader(fragmentsOf([[]]), unreadable: true);
    // A PDF that doesn't open could be anything, so the user says what it is.
    await share(tester, [document("x.pdf")], until: find.text("Shared File"));
    expect(find.text("Shared File"), findsOneWidget);
  });

  testWidgets('files that were left out are named by the reason, and the rest opens', (tester) async {
    phoneScreen(tester);
    (db, card) = await openStatementDatabase(tester);
    await pumpAndOpen(
      tester,
      (context) => openShare(context, Share(files: [photo("a.jpg")], left: 2)),
    );
    await waitFor(tester, find.text("Shared Photo"));
    expect(find.text("Some Files Were Left Out"), findsOneWidget);
    expect(find.text("Shared Photo"), findsOneWidget);
    await dismissSnackbars(tester);
  });
}
