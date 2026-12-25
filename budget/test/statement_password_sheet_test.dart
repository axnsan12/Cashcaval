import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/external/statementPasswordSheet.dart';
import 'package:budget/pages/external/statementPreviewPage.dart';
import 'package:budget/pages/external/statementSourcePage.dart';
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/pdfiumText.dart';
import 'package:budget/struct/external/statementFiles.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/external/statementPasswords.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes/fake_drive_files.dart';
import 'fakes/fake_pdf_reader.dart';
import 'fakes/memory_secret_store.dart';
import 'helpers/pdf_statement_fixtures.dart';
import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart';

// The password prompt of a protected PDF statement (EA-07), a protected PDF through the upload to
// the import and the copy kept in Drive, and the Password section of the statement source page
// (EA-41). Passwords and statements are invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;
  late MemorySecretStore store;
  late FakeDriveFiles drive;
  const String password = "nov-2026";

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  setUp(() {
    store = MemorySecretStore();
    statementPasswords = StatementPasswords(store: store, web: false);
    drive = FakeDriveFiles();
    statementDriveFiles = () async => drive;
  });

  tearDown(() {
    statementPasswords = StatementPasswords();
    statementPdfReader = const PdfiumStatementReader();
  });

  Finder field = find.byKey(const ValueKey("statement-password-field"));
  Finder open = find.byKey(const ValueKey("statement-password-open"));
  String key() => statementPasswordKey(account.externalAccountPk);

  StatementPasswordPrompt prompt(
    PdfStatementText text, {
    bool savedFailed = false,
    bool canRemember = true,
  }) => StatementPasswordPrompt(
    savedFailed: savedFailed,
    canRemember: canRemember,
    attempt: (typed) async => typed == password ? text : null,
  );

  testWidgets(
    'a wrong password shows the red line; the right one opens with Remember and the copy to keep',
    (tester) async {
      phoneScreen(tester);
      (db, account) = await openStatementDatabase(tester);
      PdfStatementText text = fragmentsOf(btNovember(), protected: true);
      StatementPasswordAnswer? answer;
      bool closed = false;
      await pumpAndOpen(tester, (context) async {
        answer = await openStatementPasswordSheet(
          context,
          accountName: "Meridian Card",
          fileName: "meridian-nov.pdf",
          prompt: prompt(text),
          askKeep: true,
        );
        closed = true;
      });

      expect(find.text("Password"), findsOneWidget);
      expect(find.text("This PDF is protected."), findsOneWidget);
      expect(find.text("meridian-nov.pdf"), findsOneWidget);
      expect(find.text("Remember for Meridian Card"), findsOneWidget);
      expect(
        find.text(
          "Saved once the file opens, in this phone's secure storage. Never synced or backed up.",
        ),
        findsOneWidget,
      );
      // The copy to keep defaults to the original.
      expect(find.text("Keep the Statement in Drive"), findsOneWidget);
      expect(
        tester.widget<SegmentedButton<ExternalKeptCopy>>(
          find.byType(SegmentedButton<ExternalKeptCopy>),
        ).selected,
        {ExternalKeptCopy.original},
      );
      expect(find.byKey(const ValueKey("statement-keep-decrypted-warning")), findsNothing);

      await tester.enterText(field, "nov-2025");
      await tester.tap(open);
      await settle(tester);
      expect(find.text("Wrong password."), findsOneWidget);
      expect(closed, isFalse);

      await tester.tap(find.text("Decrypted Copy"));
      await settle(tester);
      expect(
        find.text("No password: anyone who can open your Drive can read it."),
        findsOneWidget,
      );

      await tester.enterText(field, password);
      await tester.pump();
      expect(find.text("Wrong password."), findsNothing);
      await tester.tap(open);
      await settle(tester);
      expect(closed, isTrue);
      expect(answer!.password, password);
      expect(answer!.remember, isTrue);
      expect(answer!.keep, ExternalKeptCopy.decrypted);
      expect(answer!.text, same(text));
    },
  );

  testWidgets(
    'after the saved password failed the prompt says so; in the browser it has no Remember switch',
    (tester) async {
      phoneScreen(tester);
      (db, account) = await openStatementDatabase(tester);
      PdfStatementText text = fragmentsOf(btNovember(), protected: true);
      List<StatementPasswordAnswer?> answers = [];
      await pumpAndOpen(tester, (context) async {
        answers.add(
          await openStatementPasswordSheet(
            context,
            accountName: "Meridian Card",
            fileName: "meridian-nov.pdf",
            prompt: prompt(text, savedFailed: true, canRemember: false),
          ),
        );
      });

      expect(find.text("The saved password didn't open this statement."), findsOneWidget);
      expect(find.byKey(const ValueKey("statement-password-remember")), findsNothing);
      expect(find.textContaining("Remember for"), findsNothing);
      expect(find.byKey(const ValueKey("statement-keep-choice")), findsNothing);

      await tester.tap(find.byKey(const ValueKey("statement-password-cancel")));
      await settle(tester);
      expect(answers, [null]);
    },
  );

  testWidgets(
    'a protected PDF goes from the prompt to the preview and the import; the next one opens with '
    'the saved password',
    (tester) async {
      phoneScreen(tester);
      (db, account) = await openStatementDatabase(tester);
      FakePdfReader reader = FakePdfReader(
        fragmentsOf(btNovember(), protected: true),
        password: password,
      );
      statementPdfReader = reader;
      StatementFile pick() => StatementFile(
        name: "meridian-nov.pdf",
        bytes: Uint8List.fromList(utf8.encode("%PDF-1.4 invented")),
      );
      pickStatementFile = () async => pick();

      await pumpAndOpen(tester, (context) => openStatementUpload(context, account));
      expect(find.text("This PDF is protected."), findsOneWidget);
      await tester.enterText(field, password);
      await tester.tap(find.text("Decrypted Copy"));
      await settle(tester);
      await tester.tap(open);
      await settle(tester);

      expect(find.text("Statement Preview"), findsOneWidget);
      expect(find.text("Read by the built-in BT Direct reader"), findsOneWidget);
      expect(find.text("The rows add up to the statement's totals."), findsOneWidget);
      expect(find.byKey(const ValueKey("statement-preview-keep-file")), findsNothing);
      expect(find.text("Import 13 Rows"), findsOneWidget);
      expect(store.values[key()], password);

      await tester.tap(find.byKey(const ValueKey("statement-preview-import")));
      await settle(tester);
      expect(find.byKey(const ValueKey("statement-preview-result")), findsOneWidget);
      expect(find.text("Saved in Drive as 2026-11-05 Meridian Card statement.pdf"), findsOneWidget);
      expect(reader.decryptedCopies, 1);
      List<int> uploaded = [
        for (List<int> chunk in await run(tester, () => drive.media.values.single.stream.toList()))
          ...chunk,
      ];
      expect(uploaded, FakePdfReader.decryptedBytes);
      ExternalImport stored = (await run(tester, () => db.select(db.externalImports).get())).single;
      expect(stored.parserId, "btDirect@1");
      expect(stored.keptCopy, ExternalKeptCopy.decrypted);
      ExternalSource source = (await run(
        tester,
        () => db.externalAccountsDao.getSources(account.externalAccountPk),
      )).single;
      expect(keptCopyOf(db.externalAccountsDao.configOf(source)), ExternalKeptCopy.decrypted);

      await tester.tap(find.byKey(const ValueKey("statement-preview-done")));
      await settle(tester);

      // The second upload opens with the saved password: no prompt.
      reader.tried.clear();
      await tester.tap(find.text("open"));
      await settle(tester, rounds: 12);
      expect(find.text("This PDF is protected."), findsNothing);
      expect(find.text("Statement Preview"), findsOneWidget);
      expect(reader.tried, [null, password]);
      expect(find.byKey(const ValueKey("statement-preview-same-file")), findsOneWidget);
    },
  );

  testWidgets('the preview of a protected PDF offers the decrypted copy at the first upload', (
    tester,
  ) async {
    phoneScreen(tester);
    (db, account) = await openStatementDatabase(tester);
    ExternalSource source = await run(
      tester,
      () => db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.statement,
        label: "Statements",
      ),
    );
    StatementFile file = StatementFile(
      name: "meridian-nov.pdf",
      bytes: Uint8List.fromList(utf8.encode("%PDF-1.4 invented")),
    )..protected = true;
    StatementUploadFlow flow = StatementUploadFlow(
      account: account,
      source: source,
      file: file,
      setup: StatementSetup.pdf(readPdfStatement(fragmentsOf(btNovember()))),
      preferDayFirst: true,
      locale: "en",
    );
    await pumpAndOpen(tester, (context) => pushRoute(context, StatementPreviewPage(flow: flow)));

    Finder card = find.byKey(const ValueKey("statement-preview-keep-file"));
    expect(card, findsOneWidget);
    expect(find.descendant(of: card, matching: find.text("Decrypted Copy")), findsOneWidget);
    expect(
      tester.widget<SegmentedButton<ExternalKeptCopy>>(
        find.byType(SegmentedButton<ExternalKeptCopy>),
      ).selected,
      {ExternalKeptCopy.original},
    );
  });

  testWidgets('the statement source page shows, changes and removes the saved password', (
    tester,
  ) async {
    phoneScreen(tester);
    (db, account) = await openStatementDatabase(tester);
    ExternalSource source = await run(
      tester,
      () => db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.statement,
        label: "Statements",
      ),
    );
    store.values[key()] = password;
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        StatementSourcePage(externalSourcePk: source.externalSourcePk),
      ),
    );

    expect(find.text("Saved on this phone"), findsOneWidget);
    expect(
      find.text(
        "Tried first on every Meridian Card statement. Kept in secure storage; never synced or "
        "backed up.",
      ),
      findsOneWidget,
    );
    expect(find.text("Decrypted copy"), findsOneWidget);
    expect(find.textContaining("No password: anyone who can open your Drive"), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey("statement-password-change")));
    await settle(tester);
    expect(find.text("Change Password"), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey("statement-password-new")), "dec-2026");
    await tester.tap(find.byKey(const ValueKey("statement-password-save")));
    await settle(tester);
    expect(store.values[key()], "dec-2026");
    expect(find.text("Saved on this phone"), findsOneWidget);

    // Remove asks first; Cancel keeps it.
    await tester.tap(find.byKey(const ValueKey("statement-password-remove")));
    await settle(tester);
    expect(find.text("Remove the Saved Password?"), findsOneWidget);
    expect(
      find.text("Cashcaval will ask for it at the next protected Meridian Card statement."),
      findsOneWidget,
    );
    await tester.tap(find.text("Cancel"));
    await settle(tester);
    expect(store.values[key()], "dec-2026");

    await tester.tap(find.byKey(const ValueKey("statement-password-remove")));
    await settle(tester);
    await tester.tap(find.text("Remove").last);
    await settle(tester);
    expect(store.values, isEmpty);
    expect(find.text("Not saved on this device"), findsOneWidget);
    expect(find.byKey(const ValueKey("statement-password-remove")), findsNothing);
  });

  testWidgets('in the browser the statement source page says the password is asked every time', (
    tester,
  ) async {
    phoneScreen(tester);
    (db, account) = await openStatementDatabase(tester);
    statementPasswords = StatementPasswords(store: store, web: true);
    store.values[statementPasswordKey(account.externalAccountPk)] = password;
    ExternalSource source = await run(
      tester,
      () => db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.statement,
        label: "Statements",
      ),
    );
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        StatementSourcePage(externalSourcePk: source.externalSourcePk),
      ),
    );
    expect(find.text("Asked at every upload in the browser"), findsOneWidget);
    expect(find.text("Saved on this phone"), findsNothing);
    expect(find.byKey(const ValueKey("statement-password-change")), findsNothing);
  });
}
