import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart' show offsetBeginning;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import 'helpers/throwaway_database.dart';

// A Cashcaval backup with rows in every external table restores them unchanged (EA1). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() => folder = Directory.systemTemp.createTempSync('cashcaval-external-backup'));
  tearDown(() => folder.deleteSync(recursive: true));

  Future<void> fill(FinanceDatabase db) async {
    DateTime day = DateTime(2026, 11, 3);
    ExternalAccount account = await db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
    String a = account.externalAccountPk;
    ExternalSource source = await db.externalAccountsDao
        .sourceOfKind(a, ExternalSourceKind.statement, label: "Statements");
    String s = source.externalSourcePk;
    await db.into(db.externalSourceStates).insert(ExternalSourceStatesCompanion.insert(
        externalSourceFk: s, status: ExternalSourceStatus.active, lastSuccess: Value(day)));
    await db.into(db.externalImports).insert(ExternalImportsCompanion.insert(
          externalImportPk: Value("i1"),
          externalSourceFk: s,
          externalAccountFk: a,
          periodStart: DateTime(2026, 10, 6),
          periodEnd: DateTime(2026, 11, 5),
          complete: true,
          status: ExternalImportStatus.applied,
          totalsCheck: ExternalTotalsCheck.passed,
          rowCount: 1,
          fileName: Value("nov.csv"),
          keptCopy: Value(ExternalKeptCopy.original),
          driveFileId: Value("drive-1"),
          namedFileFk: Value("4oymiquy7qobjgx36tejs35zeq"),
        ));
    await db.into(db.namedFiles).insert(NamedFilesCompanion.insert(
          filePk: "4oymiquy7qobjgx36tejs35zeq",
          provider: "cloud.example.org / Cashcaval",
          path: "Statements/Meridian Card/2026-11-05 Meridian Card statement.csv",
          mimeType: Value("text/csv"),
          size: 120,
          driveFileId: Value("drive-1"),
          dateCreated: Value(day),
        ));
    await db.into(db.externalTransactions).insert(ExternalTransactionsCompanion.insert(
          externalTransactionPk: "e-r1",
          externalAccountFk: a,
          status: ExternalRowStatus.booked,
          eventDate: day,
          amount: Value(-23.4),
          displayName: Value("ZipRide"),
          mcc: Value(4121),
          sourceKinds: 1 << ExternalSourceKind.statement.index,
          primaryRowFk: "r1",
          dateCreated: day,
        ));
    await db.into(db.externalSourceRows).insert(ExternalSourceRowsCompanion.insert(
          externalSourceRowPk: Value("r1"),
          externalSourceFk: s,
          externalAccountFk: a,
          externalImportFk: Value("i1"),
          sourceRef: "s:2026-11-03|-23.40|ZIPRIDE*TRIP#1",
          status: ExternalRowStatus.booked,
          eventDate: day,
          amount: Value(-23.4),
          counterparty: Value("ZIPRIDE*TRIP"),
          rawPayload: Value('{"row":3}'),
          externalTransactionFk: Value("e-r1"),
        ));
    // One that the user inserted by hand, with a source of its own.
    await ExternalImporter(db).insertTyped(
        a, ParsedRow(eventDate: day, amount: -25, counterparty: "Phone credit", note: "By hand"));
    await db.into(db.externalMatches).insert(ExternalMatchesCompanion.insert(
          externalTransactionFk: "e-r1",
          externalAccountFk: a,
          kind: ExternalMatchKind.suggested,
          entryRef: Value(CashcavalEntryRef(transactionPk: "t1")),
          cost: Value(1.2),
        ));
    await db.into(db.externalMatchDecisions).insert(ExternalMatchDecisionsCompanion.insert(
          externalTransactionFk: "e-r1",
          externalAccountFk: a,
          kind: ExternalDecisionKind.confirmed,
          entryRef: Value(CashcavalEntryRef(transactionPk: "t1")),
        ));
    // One half of a payment and the refund that cancels it out.
    await db.into(db.externalMatchDecisions).insert(ExternalMatchDecisionsCompanion.insert(
          externalTransactionFk: "e-r2",
          externalAccountFk: a,
          kind: ExternalDecisionKind.ignored,
          pairedExternalFk: Value("e-r3"),
        ));
    await db.into(db.externalBalances).insert(ExternalBalancesCompanion.insert(
          externalAccountFk: a,
          type: ExternalBalanceType.reading,
          amount: 3715.4,
          referenceDate: day,
          enteredByUser: Value(true),
        ));
    for (var (DateTime from, double limit) in [(offsetBeginning, 3000.0), (DateTime(2026, 1, 1), 5000.0)]) {
      await db.into(db.externalBalanceOffsets).insert(
          ExternalBalanceOffsetsCompanion.insert(externalAccountFk: a, effectiveFrom: from, amount: limit));
    }
    await db.externalAccountsDao.saveTableTemplate(s,
        name: "Northbank card", definition: {"version": 1, "headerRow": 1});
    await db.externalAccountsDao.saveRule(MerchantRenameRulesCompanion.insert(
      pattern: "ZIPRIDE*",
      displayName: "ZipRide",
      origin: RenameRuleOrigin.manual,
      externalAccountFk: Value(a),
    ));
  }

  test('every external table comes back from a backup unchanged', () async {
    FinanceDatabase db = FinanceDatabase(throwawayDatabase(File('${folder.path}/cashcaval.sqlite')));
    global.database = db;
    await fill(db);
    List<TableInfo> tables = [
      db.externalAccounts,
      db.externalSources,
      db.externalSourceStates,
      db.externalImports,
      db.externalSourceRows,
      db.externalTransactions,
      db.externalMatches,
      db.externalMatchDecisions,
      db.externalBalances,
      db.externalBalanceOffsets,
      db.externalParseTemplates,
      db.merchantRenameRules,
    ];
    Map<String, List<dynamic>> before = {
      for (TableInfo table in tables) table.actualTableName: await db.select(table).get(),
    };
    expect(before.values.every((rows) => rows.isNotEmpty), isTrue);

    File backup = File('${folder.path}/backup.sqlite');
    await db.customStatement('VACUUM INTO ?', [backup.path]);
    List<String> indexNames = db.localIndexes.map((index) => index.entityName).toList();
    await db.close();
    prepareExportSnapshot(sqlite3.open(backup.path), indexNames);

    FinanceDatabase restored = FinanceDatabase(throwawayDatabase(backup));
    global.database = restored;
    for (TableInfo table in tables) {
      expect(await restored.select(table).get(), before[table.actualTableName],
          reason: table.actualTableName);
    }
    await restored.close();
  });
}
