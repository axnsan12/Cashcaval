import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/external/statementPasswords.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_pdf_reader.dart';
import 'fakes/memory_secret_store.dart';
import 'helpers/pdf_statement_fixtures.dart';
import 'helpers/widget_harness.dart';

// Saved statement passwords (EA4, docs/features/external-accounts.md §5.4 "Saved passwords"): the
// saved one is tried first, a password is saved only after it opened a file and replaced after a
// failure, nothing is saved in the browser, and no password reaches the settings or the database.
// Passwords and statements are invented.

void main() {
  const String accountPk = "acc-1";
  const String key = "statement.password.acc-1";
  late MemorySecretStore store;
  late StatementPasswords passwords;
  late FakePdfReader reader;
  final Uint8List bytes = Uint8List.fromList(utf8.encode("%PDF-1.4 invented"));

  setUp(() {
    store = MemorySecretStore();
    passwords = StatementPasswords(store: store, web: false);
    reader = FakePdfReader(fragmentsOf(btNovember(), protected: true), password: "nov-2026");
  });

  // Runs the unlock with a prompt that tries `typed` in turn and answers with the last one.
  Future<(UnlockedStatementPdf?, List<StatementPasswordPrompt>)> unlock(
    List<String> typed, {
    bool remember = true,
    StatementPasswords? using,
  }) async {
    List<StatementPasswordPrompt> prompts = [];
    UnlockedStatementPdf? result = await unlockStatementPdf(
      reader: reader,
      passwords: using ?? passwords,
      externalAccountPk: accountPk,
      bytes: bytes,
      ask: (prompt) async {
        prompts.add(prompt);
        PdfStatementText? opened;
        String? last;
        for (String password in typed) {
          last = password;
          opened = await prompt.attempt(password);
          if (opened != null) break;
        }
        if (last == null) return null;
        return StatementPasswordAnswer(
          password: last,
          text: opened ?? reader.text,
          remember: remember && prompt.canRemember,
        );
      },
    );
    return (result, prompts);
  }

  test('the saved password is tried first, and the prompt stays closed when it works', () async {
    store.values[key] = "nov-2026";
    var (result, prompts) = await unlock([]);
    expect(prompts, isEmpty);
    expect(result!.password, "nov-2026");
    expect(result.text.protected, isTrue);
    expect(reader.tried, [null, "nov-2026"]);
  });

  test('a password is saved only after it opened a file, and only with Remember', () async {
    var (wrong, _) = await unlock(["guess-1"]);
    expect(wrong, isNull);
    expect(store.values, isEmpty);

    var (notRemembered, prompts) = await unlock(["guess-1", "nov-2026"], remember: false);
    expect(prompts.single.savedFailed, isFalse);
    expect(prompts.single.canRemember, isTrue);
    expect(notRemembered!.password, "nov-2026");
    expect(store.values, isEmpty);

    var (remembered, _) = await unlock(["guess-1", "nov-2026"]);
    expect(remembered!.password, "nov-2026");
    expect(store.values, {key: "nov-2026"});
  });

  test('a saved password that fails stays until Remember replaces it', () async {
    store.values[key] = "oct-2026";
    var (kept, prompts) = await unlock(["nov-2026"], remember: false);
    expect(prompts.single.savedFailed, isTrue);
    expect(kept!.password, "nov-2026");
    expect(reader.tried.take(2), [null, "oct-2026"]);
    expect(store.values[key], "oct-2026");

    var (replaced, _) = await unlock(["nov-2026"]);
    expect(replaced!.password, "nov-2026");
    expect(store.values[key], "nov-2026");
  });

  test('a PDF without a password opens at once; an unreadable one is refused before any prompt',
      () async {
    store.values[key] = "oct-2026";
    reader.password = null;
    var (open, prompts) = await unlock([]);
    expect(prompts, isEmpty);
    expect(open!.password, isNull);
    expect(reader.tried, [null]);

    reader.unreadable = true;
    await expectLater(
      unlock(["nov-2026"]),
      throwsA(isA<PdfOpenException>().having((e) => e.problem, "problem", PdfOpenProblem.unreadable)),
    );
  });

  test('in the browser nothing is saved or read, and the prompt offers no Remember', () async {
    StatementPasswords web = StatementPasswords(store: store, web: true);
    store.values[key] = "oct-2026";
    expect(web.canSave, isFalse);
    expect(await web.read(accountPk), isNull);
    expect(await web.isSaved(accountPk), isFalse);

    var (result, prompts) = await unlock(["nov-2026"], using: web);
    expect(prompts.single.canRemember, isFalse);
    expect(prompts.single.savedFailed, isFalse);
    expect(result!.password, "nov-2026");
    await web.save(accountPk, "nov-2026");
    await web.remove(accountPk);
    expect(store.values, {key: "oct-2026"});
  });

  test('remove forgets the saved password', () async {
    await passwords.save(accountPk, "nov-2026");
    expect(await passwords.isSaved(accountPk), isTrue);
    await passwords.remove(accountPk);
    expect(store.values, isEmpty);
    expect(await passwords.read(accountPk), isNull);
  });

  test('a remembered password reaches neither the settings nor the database', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadTestSettings({"selectedWalletPk": "0"});
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    global.database = db;
    await db.into(db.wallets).insert(WalletsCompanion.insert(
        walletPk: Value("0"), name: "Card", order: 0, currency: Value("ron")));
    ExternalAccount account = await db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Meridian Card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 9, 1),
    );
    ExternalSource source = await db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk, ExternalSourceKind.statement,
        label: "Statements");
    const String secret = "Zq7-invented-pass";
    reader.password = secret;

    UnlockedStatementPdf? unlocked = await unlockStatementPdf(
      reader: reader,
      passwords: passwords,
      externalAccountPk: account.externalAccountPk,
      bytes: bytes,
      ask: (prompt) async => StatementPasswordAnswer(
        password: secret,
        text: (await prompt.attempt(secret))!,
        remember: true,
        keep: ExternalKeptCopy.decrypted,
      ),
    );
    StatementFile file = StatementFile(name: "meridian-nov.pdf", bytes: bytes)
      ..password = unlocked!.password
      ..protected = unlocked.text.protected;
    await db.externalAccountsDao
        .setSourceConfig(source.externalSourcePk, "keepFiles", unlocked.keep!.name);
    StatementSetup setup = StatementSetup.pdf(readPdfStatement(unlocked.text));
    StatementPreview preview = await previewStatement(db,
        account: account, source: source, file: file, setup: setup);
    await importStatement(db,
        account: account,
        source: source,
        file: file,
        setup: setup,
        preview: preview,
        importer: ExternalImporter(db));
    await updateSettings("statementTestMarker", true, updateGlobalState: false);

    expect(store.values[statementPasswordKey(account.externalAccountPk)], secret);
    expect(jsonEncode(appStateSettings), isNot(contains(secret)));
    for (String prefsKey in global.sharedPreferences.getKeys()) {
      expect("${global.sharedPreferences.get(prefsKey)}", isNot(contains(secret)));
    }
    int rows = 0;
    for (TableInfo table in db.allTables) {
      for (QueryRow row in await db.customSelect("SELECT * FROM ${table.actualTableName}").get()) {
        rows++;
        expect(row.data.values.map((v) => "$v").join("|"), isNot(contains(secret)));
      }
    }
    expect(rows, greaterThan(13));
  });
}
