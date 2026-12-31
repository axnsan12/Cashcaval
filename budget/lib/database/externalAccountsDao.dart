import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/aiReconcileDiagnostics.dart' show reconcileAttempts;
import 'package:budget/struct/external/aiSuggestionStore.dart' show aiSuggestionStore;
import 'package:budget/struct/external/deletedRows.dart';
import 'package:budget/struct/external/reconcile.dart' show defaultOffsetAppliesTo;
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/external/statementPasswords.dart' show statementPasswords;
import 'package:drift/drift.dart';

part 'externalAccountsDao.g.dart';

// What unlinking an external account removes and keeps, for the sheet that asks first.
class ExternalUnlinkCounts {
  const ExternalUnlinkCounts({
    required this.sources,
    required this.externalTransactions,
    required this.readings,
    required this.offsets,
    required this.createdTransactions,
    required this.accountRules,
  });
  final int sources;
  final int externalTransactions;
  final int readings;
  final int offsets;
  // Cashcaval transactions made from the account's external transactions. They stay.
  final int createdTransactions;
  // Rename rules limited to the account. They become global.
  final List<MerchantRenameRule> accountRules;
}

// What removing one source removes, for the sheet that asks first.
class ExternalSourceRemovalCounts {
  const ExternalSourceRemovalCounts({required this.rows, required this.onlyThisSource});
  final int rows;
  // External transactions that only this source saw. They go, with their links.
  final int onlyThisSource;
}

// What removing one import removes, for the confirmation of the statement source page (EA-41).
class ExternalImportRemovalCounts {
  const ExternalImportRemovalCounts({required this.rows, required this.onlyThisImport});
  // The rows the import last wrote.
  final int rows;
  // External transactions with no rows from anywhere else. They go, with their links.
  final int onlyThisImport;
}

// An account with the time of its last balance of the bank's.
typedef AccountLastBalance = ({ExternalAccount account, String name, DateTime? lastBalance, bool archived});

extension ExternalAccountName on ExternalAccount {
  // Returns the name of the account, which is that of its Cashcaval account. `wallets` holds these by their key.
  String nameIn(Map<String, TransactionWallet> wallets) => wallets[walletFk]?.name ?? storedName;
}

// Queries and writes of the external account tables and the rename rules. Deleting a parent writes
// one delete log; its children go with it on every device through the sync's parent tombstones.
@DriftAccessor(tables: [
  ExternalAccounts,
  ExternalSources,
  ExternalSourceStates,
  ExternalImports,
  ExternalSourceRows,
  ExternalTransactions,
  ExternalMatches,
  ExternalMatchDecisions,
  ExternalBalances,
  ExternalBalanceOffsets,
  ExternalParseTemplates,
  MerchantRenameRules,
])
class ExternalAccountsDao extends DatabaseAccessor<FinanceDatabase>
    with _$ExternalAccountsDaoMixin {
  ExternalAccountsDao(FinanceDatabase db) : super(db);

  // Accounts

  Stream<List<ExternalAccount>> watchAccounts() => (select(externalAccounts)
        ..orderBy([(a) => OrderingTerm.asc(a.order)]))
      .watch();

  // The same, with the keys of the accounts that have a source besides what the user types.
  Stream<(List<ExternalAccount>, Set<String>)> watchAccountsWithSources() =>
      (select(externalAccounts).join([
        leftOuterJoin(
          externalSources,
          externalSources.externalAccountFk.equalsExp(externalAccounts.externalAccountPk) &
              externalSources.kind.equalsValue(ExternalSourceKind.manual).not(),
        ),
      ])..orderBy([OrderingTerm.asc(externalAccounts.order)]))
          .watch()
          .map((rows) => (
                {
                  for (TypedResult row in rows)
                    row.readTable(externalAccounts).externalAccountPk: row.readTable(externalAccounts),
                }.values.toList(),
                {
                  for (TypedResult row in rows)
                    ?row.readTableOrNull(externalSources)?.externalAccountFk,
                },
              ));

  Future<List<ExternalAccount>> getAccounts() => (select(externalAccounts)
        ..orderBy([(a) => OrderingTerm.asc(a.order)]))
      .get();

  Future<ExternalAccount?> getAccount(String accountPk) => (select(externalAccounts)
        ..where((a) => a.externalAccountPk.equals(accountPk)))
      .getSingleOrNull();

  // Returns the name of an account, for a text outside the app's widgets. Those have shadowAccountName.
  Future<String> nameOf(ExternalAccount account) async =>
      (await db.getWalletInstanceOrNull(account.walletFk))?.name ?? account.storedName;

  // Returns the names of the accounts by their key.
  Future<Map<String, String>> accountNames() async {
    Map<String, TransactionWallet> wallets = {
      for (TransactionWallet w in await db.getAllWallets()) w.walletPk: w,
    };
    return {for (ExternalAccount a in await getAccounts()) a.externalAccountPk: a.nameIn(wallets)};
  }

  // Emits every account in the custom order with its name, the time of its last balance of the bank's, and whether its
  // Cashcaval account is archived. A clean slate without a balance, or as it is in Cashcaval, is none of the bank's. A
  // statement's closing balance has the statement's last day. A balance of the bank connection counts up to its last
  // successful update, because the bank can date it by the last movement.
  Stream<List<AccountLastBalance>> watchLastBalances() => _lastBalances().watch();
  Future<List<AccountLastBalance>> getLastBalances() => _lastBalances().get();

  Selectable<AccountLastBalance> _lastBalances() => customSelect(
        "SELECT a.*, w.name AS wallet_name, w.archived AS wallet_archived, "
        "(SELECT MAX(b.reference_date) FROM external_balances b "
        "WHERE b.external_account_fk = a.external_account_pk "
        "AND b.type NOT IN (${ExternalBalanceType.other.index}, ${ExternalBalanceType.cashcaval.index})) AS last_balance, "
        "(SELECT MAX(i.period_end) FROM external_imports i "
        "JOIN external_sources s ON s.external_source_pk = i.external_source_fk "
        "WHERE i.external_account_fk = a.external_account_pk AND s.kind = ${ExternalSourceKind.statement.index} "
        "AND i.status = ${ExternalImportStatus.applied.index} AND i.complete = 1 "
        "AND i.closing_balance IS NOT NULL) AS last_closing, "
        "(SELECT MAX(t.last_success) FROM external_source_states t "
        "JOIN external_sources s ON s.external_source_pk = t.external_source_fk "
        "WHERE s.external_account_fk = a.external_account_pk AND s.kind = ${ExternalSourceKind.psd2.index} "
        "AND EXISTS (SELECT 1 FROM external_balances b WHERE b.external_account_fk = a.external_account_pk "
        "AND b.external_source_fk = s.external_source_pk)) AS last_update "
        "FROM external_accounts a LEFT JOIN wallets w ON w.wallet_pk = a.wallet_fk "
        "ORDER BY a.\"order\", a.date_created",
        readsFrom: {
          externalAccounts,
          externalBalances,
          externalImports,
          externalSources,
          externalSourceStates,
          db.wallets,
        },
      ).map((row) => (
            account: externalAccounts.map(row.data),
            name: row.readNullable<String>("wallet_name") ?? row.read<String>("name"),
            lastBalance: [
              for (String time in const ["last_balance", "last_closing", "last_update"])
                ?row.readNullable<DateTime>(time),
            ].fold<DateTime?>(null, (last, time) => last == null || time.isAfter(last) ? time : last),
            archived: row.readNullable<bool>("wallet_archived") ?? false,
          ));

  // Sets every how many days the balance of an account is due to be checked. 0 turns the checks off.
  Future<void> setCheckDays(String accountPk, int days) =>
      (update(externalAccounts)..where((a) => a.externalAccountPk.equals(accountPk))).write(
        ExternalAccountsCompanion(checkEveryDays: Value(days), dateTimeModified: Value(DateTime.now())),
      );

  // Emits the account on every change, and null once it is unlinked.
  Stream<ExternalAccount?> watchAccount(String accountPk) => (select(externalAccounts)
        ..where((a) => a.externalAccountPk.equals(accountPk)))
      .watchSingleOrNull();

  // Returns the external account linked to a wallet. A sync can bring two; the one created first
  // wins.
  Stream<ExternalAccount?> watchAccountOfWallet(String walletPk) =>
      _accountOfWallet(walletPk).watchSingleOrNull();

  // Reads run a query of their own and never take the first event of a stream. Equal streams are one, and it keeps
  // reading the way that its first listener does. Opened inside a ReadSession (recordedReads.dart), it would give the
  // session's stored answer to every page that watches the same rows.
  Future<ExternalAccount?> accountOfWallet(String walletPk) =>
      _accountOfWallet(walletPk).getSingleOrNull();

  SimpleSelectStatement<$ExternalAccountsTable, ExternalAccount> _accountOfWallet(String walletPk) =>
      select(externalAccounts)
        ..where((a) => a.walletFk.equals(walletPk))
        ..orderBy([
          (a) => OrderingTerm.asc(a.dateCreated),
          (a) => OrderingTerm.asc(a.externalAccountPk),
        ])
        ..limit(1);

  // Creates an external account for a wallet, with the wallet's name and currency, after the existing ones. It has no clean
  // slate, so everything that its sources bring is checked. With `matchFrom`, the checks and the review start on that
  // day, from a clean slate without a balance.
  Future<ExternalAccount> createAccount({
    required String walletPk,
    required String currency,
    required String name,
    required ExternalAccountKind kind,
    String? institution,
    DateTime? matchFrom,
  }) async {
    int? lastOrder = (await getAccounts()).lastOrNull?.order;
    ExternalAccountsCompanion row = ExternalAccountsCompanion.insert(
      storedName: name,
      kind: kind,
      institution: Value(institution),
      currency: currency.toLowerCase(),
      walletFk: walletPk,
      matchFrom: matchFrom ?? DateTime.now(),
      order: lastOrder == null ? 0 : lastOrder + 1,
      // A card's app usually shows the credit left, not what is owed. The limit then applies to
      // readings, app scans and the bank connection's available balance. Other accounts show the
      // balance; their readings and app scans still count as shown values, so "Includes pending
      // payments" decides whether they already subtract unbooked card payments.
      shownBalanceMode: Value(kind == ExternalAccountKind.card
          ? ExternalShownBalanceMode.availableCredit
          : ExternalShownBalanceMode.balance),
      offsetAppliesTo:
          Value(defaultOffsetAppliesTo(card: kind == ExternalAccountKind.card)),
      newRowAction: const Value(ExternalNewRowAction.addAtOnce),
      dateTimeModified: Value(DateTime.now()),
    );
    String pk = (await into(externalAccounts).insertReturning(row)).externalAccountPk;
    if (matchFrom != null) {
      await saveSlate(
        balancePk: firstSlateKey(pk),
        accountPk: pk,
        type: ExternalBalanceType.other,
        referenceDate: matchFrom,
      );
    }
    return (await getAccount(pk))!;
  }

  Future<void> updateAccount(ExternalAccount account) => into(externalAccounts)
      .insertOnConflictUpdate(account.copyWith(dateTimeModified: Value(DateTime.now())));

  // Puts the accounts in the order of `accountPks`. Accounts that it leaves out come last, in the order they had. Writes
  // only the rows whose place changes, so a sync brings no others.
  Future<void> reorderAccounts(List<String> accountPks) => transaction(() async {
        List<ExternalAccount> stored = await getAccounts();
        List<ExternalAccount> ordered = [
          for (String pk in accountPks) ...stored.where((a) => a.externalAccountPk == pk),
          ...stored.where((a) => !accountPks.contains(a.externalAccountPk)),
        ];
        DateTime now = DateTime.now();
        for (var (int order, ExternalAccount account) in ordered.indexed) {
          if (account.order == order) continue;
          await (update(externalAccounts)
                ..where((a) => a.externalAccountPk.equals(account.externalAccountPk)))
              .write(ExternalAccountsCompanion(
            order: Value(order),
            dateTimeModified: Value(now),
          ));
        }
      });

  // Sources

  Stream<List<ExternalSource>> watchSources(String accountPk) => _sources(accountPk).watch();

  Future<List<ExternalSource>> getSources(String accountPk) => _sources(accountPk).get();

  SimpleSelectStatement<$ExternalSourcesTable, ExternalSource> _sources(String accountPk) =>
      select(externalSources)
        ..where((s) => s.externalAccountFk.equals(accountPk))
        ..orderBy([(s) => OrderingTerm.asc(s.dateCreated)]);

  Future<ExternalSource?> getSource(String sourcePk) => (select(externalSources)
        ..where((s) => s.externalSourcePk.equals(sourcePk)))
      .getSingleOrNull();

  // Emits the source on every change, and null once it is removed.
  Stream<ExternalSource?> watchSource(String sourcePk) => (select(externalSources)
        ..where((s) => s.externalSourcePk.equals(sourcePk)))
      .watchSingleOrNull();

  // Returns the account's source of a kind, adding it when the account has none: an external
  // account has at most one source of each kind.
  Future<ExternalSource> sourceOfKind(
    String accountPk,
    ExternalSourceKind kind, {
    required String label,
    Map<String, Object?> config = const {},
  }) async {
    ExternalSource? found = (await getSources(accountPk))
        .where((s) => s.kind == kind)
        .firstOrNull;
    if (found != null) return found;
    String pk = (await into(externalSources).insertReturning(
      ExternalSourcesCompanion.insert(
        externalAccountFk: accountPk,
        kind: kind,
        label: label,
        config: Value(jsonEncode(config)),
        dateTimeModified: Value(DateTime.now()),
      ),
    ))
        .externalSourcePk;
    return (await getSource(pk))!;
  }

  // Returns the source that holds the rows the user inserted, adding it when the account has none. Its key
  // follows from the account's, so that two devices that each insert a first row share one source.
  Future<ExternalSource> manualSource(String accountPk) async {
    String pk = "manual-" + accountPk;
    await into(externalSources).insert(
      ExternalSourcesCompanion.insert(
        externalSourcePk: Value(pk),
        externalAccountFk: accountPk,
        kind: ExternalSourceKind.manual,
        label: "manual",
        dateTimeModified: Value(DateTime.now()),
      ),
      mode: InsertMode.insertOrIgnore,
    );
    return (await getSource(pk))!;
  }

  // Stores a source. With `keepTime`, the row keeps its time, for a change that every device makes by itself: a change
  // by the user on another device then wins over it (storage.md §5.1).
  Future<void> updateSource(ExternalSource source, {bool keepTime = false}) => into(externalSources)
      .insertOnConflictUpdate(keepTime ? source : source.copyWith(dateTimeModified: Value(DateTime.now())));

  // Returns a source's settings. A config that doesn't parse reads as empty.
  Map<String, dynamic> configOf(ExternalSource source) {
    try {
      Object? config = jsonDecode(source.config);
      if (config is Map<String, dynamic>) return config;
    } catch (_) {}
    return {};
  }

  // Writes one setting of a source; a null value removes it.
  Future<void> setSourceConfig(String sourcePk, String key, Object? value, {bool keepTime = false}) async {
    ExternalSource? source = await getSource(sourcePk);
    if (source == null) return;
    Map<String, dynamic> config = configOf(source);
    if (value == null) {
      config.remove(key);
    } else {
      config[key] = value;
    }
    await updateSource(source.copyWith(config: jsonEncode(config)), keepTime: keepTime);
  }

  // Returns every source of `kind`, of every account.
  Future<List<ExternalSource>> sourcesOfKind(ExternalSourceKind kind) =>
      (select(externalSources)..where((s) => s.kind.equalsValue(kind))).get();

  Stream<ExternalSourceState?> watchSourceState(String sourcePk) => (select(externalSourceStates)
        ..where((s) => s.externalSourceFk.equals(sourcePk)))
      .watchSingleOrNull();

  Future<ExternalSourceState?> getSourceState(String sourcePk) => (select(externalSourceStates)
        ..where((s) => s.externalSourceFk.equals(sourcePk)))
      .getSingleOrNull();

  // Records a run of a source: its status, when it ran, and either success or the error code. The
  // consent's end date stays as it was unless `consentValidUntil` is given.
  Future<void> recordSourceRun(
    String sourcePk, {
    required ExternalSourceStatus status,
    String? errorCode,
    DateTime? at,
    DateTime? consentValidUntil,
  }) async {
    DateTime now = at ?? DateTime.now();
    ExternalSourceState? old = await getSourceState(sourcePk);
    await into(externalSourceStates).insertOnConflictUpdate(ExternalSourceStatesCompanion.insert(
      externalSourceFk: sourcePk,
      status: status,
      consentValidUntil: Value(consentValidUntil ?? old?.consentValidUntil),
      lastAttempt: Value(now),
      lastSuccess: Value(errorCode == null ? now : old?.lastSuccess),
      lastErrorCode: Value(errorCode),
      dateTimeModified: Value(now),
    ));
  }

  // Records when a source's access ends, keeping its status and last run.
  Future<void> setConsentValidUntil(String sourcePk, DateTime? validUntil) async {
    ExternalSourceState? old = await getSourceState(sourcePk);
    await into(externalSourceStates).insertOnConflictUpdate(ExternalSourceStatesCompanion.insert(
      externalSourceFk: sourcePk,
      status: old?.status ?? ExternalSourceStatus.active,
      consentValidUntil: Value(validUntil),
      lastAttempt: Value(old?.lastAttempt),
      lastSuccess: Value(old?.lastSuccess),
      lastErrorCode: Value(old?.lastErrorCode),
      dateTimeModified: Value(DateTime.now()),
    ));
  }

  // Templates

  // Returns a template by its key.
  Future<ExternalParseTemplate?> getTemplate(String templatePk) => (select(externalParseTemplates)
        ..where((t) => t.externalParseTemplatePk.equals(templatePk)))
      .getSingleOrNull();

  // Returns the notification templates, Cashew's converted configurations included.
  Future<List<ExternalParseTemplate>> notificationTemplates() => (select(externalParseTemplates)
        ..where((t) => t.kind.equalsValue(ExternalTemplateKind.notification))
        ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)]))
      .get();

  // Saves a notification template: a new one when `templatePk` is null, else an update of it. With `timeOf`, the row has
  // the time of that template and not of now, for a change that every device makes by itself. Returns its key.
  Future<String> saveNotificationTemplate({
    String? templatePk,
    required String name,
    required String? appPackage,
    required Map<String, Object?> definition,
    List<String> samples = const [],
    ExternalParseTemplate? timeOf,
  }) async {
    DateTime now = DateTime.now();
    ExternalParseTemplate? old = templatePk == null ? null : await getTemplate(templatePk);
    String pk = templatePk ?? uuid.v4();
    await into(externalParseTemplates).insertOnConflictUpdate(ExternalParseTemplatesCompanion.insert(
      externalParseTemplatePk: Value(pk),
      kind: ExternalTemplateKind.notification,
      name: name,
      appPackage: Value(appPackage),
      definition: jsonEncode(definition),
      samples: Value(samples.isEmpty ? (old ?? timeOf)?.samples : jsonEncode(samples)),
      origin: old?.origin ?? ExternalTemplateOrigin.user,
      scannerTemplateFk: Value(old?.scannerTemplateFk),
      dateCreated: Value((old ?? timeOf)?.dateCreated ?? now),
      dateTimeModified: Value(timeOf == null ? now : timeOf.dateTimeModified ?? timeOf.dateCreated),
    ));
    return pk;
  }

  // Returns the scan templates saved for an app package, the newest first.
  Future<List<ExternalParseTemplate>> scanTemplatesOf(String appPackage) => (select(externalParseTemplates)
        ..where((t) =>
            t.kind.equalsValue(ExternalTemplateKind.scan) & t.appPackage.equals(appPackage))
        ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)]))
      .get();

  // Saves a scan template for an app package and version: a new one, or an update of `templatePk`.
  // The version and the template go together in `definition`, so a later scan can tell which app
  // version a template was built for. Returns its key.
  Future<String> saveScanTemplate({
    String? templatePk,
    required String name,
    required String appPackage,
    required Map<String, Object?> definition,
    List<String> samples = const [],
    ExternalTemplateOrigin origin = ExternalTemplateOrigin.gemini,
  }) async {
    DateTime now = DateTime.now();
    ExternalParseTemplate? old = templatePk == null ? null : await getTemplate(templatePk);
    String pk = templatePk ?? uuid.v4();
    await into(externalParseTemplates).insertOnConflictUpdate(ExternalParseTemplatesCompanion.insert(
      externalParseTemplatePk: Value(pk),
      kind: ExternalTemplateKind.scan,
      name: name,
      appPackage: Value(appPackage),
      definition: jsonEncode(definition),
      samples: Value(samples.isEmpty ? old?.samples : jsonEncode(samples)),
      origin: origin,
      dateCreated: Value(old?.dateCreated ?? now),
      dateTimeModified: Value(now),
    ));
    return pk;
  }

  // Deletes a template with a delete log, for a scan template the user removes.
  Future<void> deleteTemplate(String templatePk) async {
    await db.createDeleteLog(DeleteLogType.ExternalParseTemplate, templatePk);
    await (delete(externalParseTemplates)..where((t) => t.externalParseTemplatePk.equals(templatePk))).go();
  }

  // Returns the statement table templates saved for a statement source, the newest first.
  Future<List<ExternalParseTemplate>> tableTemplatesOf(ExternalSource source) async {
    List<String> pks = [
      for (Object? pk in (configOf(source)["templatePks"] as List?) ?? const []) "$pk",
    ];
    if (pks.isEmpty) return [];
    List<ExternalParseTemplate> found = await (select(externalParseTemplates)
          ..where((t) =>
              t.externalParseTemplatePk.isIn(pks) &
              t.kind.equalsValue(ExternalTemplateKind.statementTable)))
        .get();
    return [
      for (String pk in pks) ...found.where((t) => t.externalParseTemplatePk == pk),
    ];
  }

  // Returns the statement text templates (PDF layouts), the newest first. They belong to a layout,
  // not to an account, so every account's PDF upload tries them.
  Future<List<ExternalParseTemplate>> statementTextTemplates() => (select(externalParseTemplates)
        ..where((t) => t.kind.equalsValue(ExternalTemplateKind.statementText))
        ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)]))
      .get();

  // Saves a statement text template for a PDF layout: a new one when `templatePk` is null, else in
  // place of that one. `issuer` names the layout. Returns its key.
  Future<String> saveStatementTextTemplate({
    String? templatePk,
    required String name,
    required String issuer,
    required Map<String, Object?> definition,
    ExternalTemplateOrigin origin = ExternalTemplateOrigin.gemini,
  }) async {
    String pk = templatePk ?? uuid.v4();
    await into(externalParseTemplates).insertOnConflictUpdate(
      ExternalParseTemplatesCompanion.insert(
        externalParseTemplatePk: Value(pk),
        kind: ExternalTemplateKind.statementText,
        name: name,
        issuer: Value(issuer),
        definition: jsonEncode(definition),
        origin: origin,
        dateTimeModified: Value(DateTime.now()),
      ),
    );
    return pk;
  }

  // Saves a statement table template for a source: `templatePk` names one to replace. The saved
  // template moves to the front of the source's list. Returns its key.
  Future<String> saveTableTemplate(
    String sourcePk, {
    String? templatePk,
    required String name,
    required Map<String, Object?> definition,
  }) async {
    String pk = templatePk ?? uuid.v4();
    DateTime now = DateTime.now();
    await into(externalParseTemplates).insertOnConflictUpdate(
      ExternalParseTemplatesCompanion.insert(
        externalParseTemplatePk: Value(pk),
        kind: ExternalTemplateKind.statementTable,
        name: name,
        definition: jsonEncode(definition),
        origin: ExternalTemplateOrigin.user,
        dateTimeModified: Value(now),
      ),
    );
    ExternalSource? source = await getSource(sourcePk);
    if (source != null) {
      List<String> pks = [
        pk,
        for (Object? other in (configOf(source)["templatePks"] as List?) ?? const [])
          if ("$other" != pk) "$other",
      ];
      await setSourceConfig(sourcePk, "templatePks", pks);
    }
    return pk;
  }

  // Imports

  Stream<List<ExternalImport>> watchImports(String sourcePk) => (select(externalImports)
        ..where((i) => i.externalSourceFk.equals(sourcePk))
        ..orderBy([(i) => OrderingTerm.desc(i.periodEnd)]))
      .watch();

  // Emits the applied imports of every source of an account, the latest period first.
  SimpleSelectStatement<$ExternalImportsTable, ExternalImport> _accountImports(String accountPk) => (select(externalImports)
        ..where((i) =>
            i.externalAccountFk.equals(accountPk) &
            i.status.equalsValue(ExternalImportStatus.applied))
        ..orderBy([
          (i) => OrderingTerm.desc(i.periodEnd),
          (i) => OrderingTerm.desc(i.dateCreated),
        ]));

  Stream<List<ExternalImport>> watchAccountImports(String accountPk) => _accountImports(accountPk).watch();

  Future<List<ExternalImport>> getAccountImports(String accountPk) => _accountImports(accountPk).get();

  // Counts what removing an import takes away: the rows it last wrote, and the external
  // transactions whose every row came from it. The rows of deleted transactions stay (`removeImport`).
  Future<ExternalImportRemovalCounts> importRemovalCounts(String importPk) async {
    ExternalImport? import =
        await (select(externalImports)..where((i) => i.externalImportPk.equals(importPk))).getSingleOrNull();
    Set<String> deleted = {
      if (import != null)
        for (ExternalMatchDecision d in await deletionsOf(import.externalAccountFk).get()) d.externalTransactionFk,
    };
    List<ExternalSourceRow> rows = [
      for (ExternalSourceRow r in await (select(externalSourceRows)
            ..where((r) => r.externalImportFk.equals(importPk)))
          .get())
        if (!deleted.contains(r.externalTransactionFk)) r,
    ];
    int only = 0;
    for (String pk in rows.map((r) => r.externalTransactionFk).whereType<String>().toSet()) {
      bool others = await (select(externalSourceRows)
                ..where((r) =>
                    r.externalTransactionFk.equals(pk) &
                    (r.externalImportFk.isNull() | r.externalImportFk.equals(importPk).not()))
                ..limit(1))
              .getSingleOrNull() !=
          null;
      if (!others) only++;
    }
    return ExternalImportRemovalCounts(rows: rows.length, onlyThisImport: only);
  }

  Future<ExternalImport?> importWithFile(String sourcePk, String sha256) =>
      (select(externalImports)
            ..where((i) =>
                i.externalSourceFk.equals(sourcePk) &
                i.fileSha256.equals(sha256) &
                i.status.equalsValue(ExternalImportStatus.applied))
            ..orderBy([(i) => OrderingTerm.desc(i.dateCreated)])
            ..limit(1))
          .getSingleOrNull();

  // Returns the parsers that read the imports of a source, such as "uniCredit@1".
  Future<List<String>> statementParsersOf(String sourcePk) async {
    Expression<String> parser = externalImports.parserId;
    List<TypedResult> rows = await (selectOnly(externalImports, distinct: true)
          ..addColumns([parser])
          ..where(externalImports.externalSourceFk.equals(sourcePk) &
              externalImports.status.equalsValue(ExternalImportStatus.applied) &
              parser.isNotNull()))
        .get();
    return [for (TypedResult row in rows) row.read(parser)!];
  }

  // Returns the import of a source whose period ended last.
  Future<ExternalImport?> latestImport(String sourcePk) => (select(externalImports)
        ..where((i) =>
            i.externalSourceFk.equals(sourcePk) &
            i.status.equalsValue(ExternalImportStatus.applied))
        ..orderBy([(i) => OrderingTerm.desc(i.periodEnd)])
        ..limit(1))
      .getSingleOrNull();

  // Records the copy of an import's statement file that Cashcaval keeps.
  Future<void> setImportFile(
    String importPk, {
    required String namedFileFk,
    required ExternalKeptCopy keptCopy,
  }) =>
      (update(externalImports)..where((i) => i.externalImportPk.equals(importPk)))
          .write(ExternalImportsCompanion(
        namedFileFk: Value(namedFileFk),
        keptCopy: Value(keptCopy),
        dateTimeModified: Value(DateTime.now()),
      ));

  // Returns the latest import of a source that ended before `day`: the statement before the one
  // being imported.
  Future<ExternalImport?> importBefore(String sourcePk, DateTime day) =>
      (select(externalImports)
            ..where((i) =>
                i.externalSourceFk.equals(sourcePk) &
                i.periodEnd.isSmallerThanValue(day) &
                i.status.equalsValue(ExternalImportStatus.applied))
            ..orderBy([(i) => OrderingTerm.desc(i.periodEnd)])
            ..limit(1))
          .getSingleOrNull();

  // External transactions

  Stream<List<ExternalTransaction>> watchTransactions(String accountPk) =>
      (select(externalTransactions)
            ..where((t) => t.externalAccountFk.equals(accountPk))
            ..orderBy([
              (t) => OrderingTerm.desc(t.eventDate),
              (t) => OrderingTerm.asc(t.externalTransactionPk),
            ]))
          .watch();

  // Finds the external transactions that the user deleted (deletedRows.dart).
  Selectable<ExternalMatchDecision> deletionsOf(String accountPk) => select(externalMatchDecisions)
    ..where((d) =>
        d.externalAccountFk.equals(accountPk) &
        d.kind.equalsValue(ExternalDecisionKind.ignored) &
        d.note.equals(deletedDecisionNote));

  // Returns the external transactions of an account without those that the user deleted.
  Future<List<ExternalTransaction>> listedTransactions(String accountPk) async {
    Set<String> deleted = {
      for (ExternalMatchDecision d in await deletionsOf(accountPk).get()) d.externalTransactionFk,
    };
    return [
      for (ExternalTransaction x in await (select(externalTransactions)
            ..where((x) => x.externalAccountFk.equals(accountPk)))
          .get())
        if (!deleted.contains(x.externalTransactionPk)) x,
    ];
  }

  // Emits how many external transactions an account holds, without those that the user deleted.
  Stream<int> watchTransactionCount(String accountPk) => (selectOnly(externalTransactions)
        ..addColumns([countAll()])
        ..where(externalTransactions.externalAccountFk.equals(accountPk) &
            externalTransactions.externalTransactionPk.isNotInQuery(selectOnly(externalMatchDecisions)
              ..addColumns([externalMatchDecisions.externalTransactionFk])
              ..where(externalMatchDecisions.externalAccountFk.equals(accountPk) &
                  externalMatchDecisions.kind.equalsValue(ExternalDecisionKind.ignored) &
                  externalMatchDecisions.note.equals(deletedDecisionNote)))))
      .map((row) => row.read(countAll()) ?? 0)
      .watchSingle();

  Future<ExternalTransaction?> getTransaction(String externalTransactionPk) =>
      (select(externalTransactions)
            ..where((t) => t.externalTransactionPk.equals(externalTransactionPk)))
          .getSingleOrNull();

  Stream<ExternalTransaction?> watchTransaction(String externalTransactionPk) =>
      (select(externalTransactions)
            ..where((t) => t.externalTransactionPk.equals(externalTransactionPk)))
          .watchSingleOrNull();

  // Returns the account's newest applied import from its source of `kind`, such as the last
  // statement upload, whose file type the statement badge shows.
  Future<ExternalImport?> lastImportOfKind(String accountPk, ExternalSourceKind kind) =>
      (select(externalImports)
            ..where((i) =>
                i.externalAccountFk.equals(accountPk) &
                i.status.equalsValue(ExternalImportStatus.applied) &
                i.externalSourceFk.isInQuery(selectOnly(externalSources)
                  ..addColumns([externalSources.externalSourcePk])
                  ..where(externalSources.externalAccountFk.equals(accountPk) &
                      externalSources.kind.equalsValue(kind))))
            ..orderBy([(i) => OrderingTerm.desc(i.dateCreated)])
            ..limit(1))
          .getSingleOrNull();

  // Returns the imports of `importPks` by key, for the file names on the source rows they wrote.
  Future<Map<String, ExternalImport>> importsByPk(Iterable<String> importPks) async => {
        for (ExternalImport i in await (select(externalImports)
              ..where((i) => i.externalImportPk.isIn(importPks.toSet())))
            .get())
          i.externalImportPk: i,
      };

  Stream<List<ExternalSourceRow>> watchRowsOf(String externalTransactionPk) =>
      (select(externalSourceRows)
            ..where((r) => r.externalTransactionFk.equals(externalTransactionPk))
            ..orderBy([(r) => OrderingTerm.asc(r.firstSeen)]))
          .watch();

  Future<List<ExternalSourceRow>> rowsOfSource(String sourcePk) =>
      (select(externalSourceRows)..where((r) => r.externalSourceFk.equals(sourcePk))).get();

  Future<ExternalMatchDecision?> decisionOf(String externalTransactionPk) =>
      (select(externalMatchDecisions)
            ..where((d) => d.externalTransactionFk.equals(externalTransactionPk)))
          .getSingleOrNull();

  // Balances and offsets

  // Emits the account's stored balances, the newest first.
  Stream<List<ExternalBalance>> watchBalances(String accountPk) => (select(externalBalances)
        ..where((b) => b.externalAccountFk.equals(accountPk))
        ..orderBy([
          (b) => OrderingTerm.desc(b.referenceDate),
          (b) => OrderingTerm.asc(b.externalBalancePk),
        ]))
      .watch();

  Future<ExternalBalance?> getBalance(String balancePk) => (select(externalBalances)
        ..where((b) => b.externalBalancePk.equals(balancePk)))
      .getSingleOrNull();

  // Saves a balance the user read in the bank's app: a new reading, or a new value and time for
  // `balancePk`. `amount` is the value as the app shows it. Returns the reading's key.
  Future<String> saveReading({
    String? balancePk,
    required String accountPk,
    required double amount,
    required DateTime referenceDate,
    ExternalBalanceType type = ExternalBalanceType.reading,
  }) async {
    String pk = balancePk ?? uuid.v4();
    await into(externalBalances).insertOnConflictUpdate(
      ExternalBalancesCompanion.insert(
        externalBalancePk: Value(pk),
        externalAccountFk: accountPk,
        externalSourceFk: const Value(null),
        type: type,
        amount: amount,
        referenceDate: referenceDate,
        enteredByUser: const Value(true),
        dateTimeModified: Value(DateTime.now()),
      ),
    );
    return pk;
  }

  // Saves a balance a source reported. Each source keeps one balance per type and day: a later
  // report on the same day replaces it, and earlier days stay as history.
  Future<void> saveSourceBalance({
    required String accountPk,
    required String sourcePk,
    required ExternalBalanceType type,
    required double amount,
    required DateTime referenceDate,
    bool unlessSame = false,
  }) async {
    String day = "${referenceDate.year}-${referenceDate.month}-${referenceDate.day}";
    if (unlessSame) {
      ExternalBalance? stored = await getBalance("$sourcePk|${type.name}|$day");
      if (stored != null && stored.amount == amount && stored.referenceDate.isAtSameMomentAs(referenceDate)) return;
    }
    await into(externalBalances).insertOnConflictUpdate(
      ExternalBalancesCompanion.insert(
        externalBalancePk: Value("$sourcePk|${type.name}|$day"),
        externalAccountFk: accountPk,
        externalSourceFk: Value(sourcePk),
        type: type,
        amount: amount,
        referenceDate: referenceDate,
        dateTimeModified: Value(DateTime.now()),
      ),
    );
  }

  // Saves a clean slate (§7.9.5): a new one, or other values for `balancePk`. The type says how `amount`
  // reads; one of the type `other` has none. A clean slate with a balance replaces the ones without a balance
  // that are dated after it. The match run then writes its balance correction. Returns the clean slate's key.
  Future<String> saveSlate({
    String? balancePk,
    required String accountPk,
    required ExternalBalanceType type,
    double amount = 0,
    required DateTime referenceDate,
  }) async {
    String pk = balancePk ?? uuid.v4();
    await transaction(() async {
      await into(externalBalances).insertOnConflictUpdate(
        ExternalBalancesCompanion.insert(
          externalBalancePk: Value(pk),
          externalAccountFk: accountPk,
          externalSourceFk: const Value(null),
          type: type,
          amount: amount,
          referenceDate: referenceDate,
          enteredByUser: const Value(true),
          cleanSlate: const Value(true),
          dateTimeModified: Value(DateTime.now()),
        ),
      );
      if (type == ExternalBalanceType.other) return;
      for (ExternalBalance start in await (select(externalBalances)
            ..where((b) =>
                b.externalAccountFk.equals(accountPk) &
                b.cleanSlate.equals(true) &
                b.type.equalsValue(ExternalBalanceType.other) &
                b.referenceDate.isBiggerThanValue(referenceDate) &
                b.externalBalancePk.equals(pk).not()))
          .get()) {
        await _deleteBalance(start.externalBalancePk);
      }
    });
    return pk;
  }

  // Deletes a clean slate and its balance correction, each with a delete log.
  Future<void> deleteSlate(String balancePk) => transaction(() async {
        await _deleteBalance(balancePk);
        await db.deleteTransaction(correctionKey(balancePk));
      });

  // Turns a clean slate into an ordinary balance of the user's, of the same type and amount, and deletes its
  // balance correction.
  Future<void> slateToBalance(String balancePk) => transaction(() async {
        await (update(externalBalances)..where((b) => b.externalBalancePk.equals(balancePk))).write(
          ExternalBalancesCompanion(
            cleanSlate: const Value(false),
            note: const Value(null),
            dateTimeModified: Value(DateTime.now()),
          ),
        );
        await db.deleteTransaction(correctionKey(balancePk));
      });

  // Marks a clean slate as one whose user doesn't want to review what lies before it, or takes the mark off.
  Future<void> ignoreBeforeSlate(String balancePk, bool ignored) =>
      (update(externalBalances)..where((b) => b.externalBalancePk.equals(balancePk))).write(
        ExternalBalancesCompanion(
          note: Value(ignored ? ignoresBeforeNote : null),
          dateTimeModified: Value(DateTime.now()),
        ),
      );

  Future<void> _deleteBalance(String balancePk) async {
    await db.createDeleteLog(DeleteLogType.ExternalBalance, balancePk);
    await (delete(externalBalances)..where((b) => b.externalBalancePk.equals(balancePk))).go();
  }

  // Deletes one of the user's readings with a delete log. Balances that sources reported stay.
  Future<void> deleteReading(String balancePk) async {
    ExternalBalance? reading = await getBalance(balancePk);
    if (reading == null || !reading.enteredByUser) return;
    await transaction(() => _deleteBalance(balancePk));
  }

  SimpleSelectStatement<$ExternalBalanceOffsetsTable, ExternalBalanceOffset> _offsetsOf(String accountPk) =>
      select(externalBalanceOffsets)
        ..where((o) => o.externalAccountFk.equals(accountPk))
        ..orderBy([
          (o) => OrderingTerm.desc(o.effectiveFrom),
          (o) => OrderingTerm.desc(o.dateTimeModified),
          (o) => OrderingTerm.desc(o.externalBalanceOffsetPk),
        ]);

  // Keeps the offset that was saved last for each day. Two devices can each add one for the same day.
  static List<ExternalBalanceOffset> _onePerDay(List<ExternalBalanceOffset> offsets) => [
        for (int i = 0; i < offsets.length; i++)
          if (i == 0 || offsets[i].effectiveFrom != offsets[i - 1].effectiveFrom) offsets[i],
      ];

  // Emits the account's offsets, one for each day: the limit history, the newest first.
  Stream<List<ExternalBalanceOffset>> watchOffsets(String accountPk) =>
      _offsetsOf(accountPk).watch().map(_onePerDay);

  Future<List<ExternalBalanceOffset>> getOffsets(String accountPk) async =>
      _onePerDay(await _offsetsOf(accountPk).get());

  // Saves the amount the bank's app adds from a day on: a new one, or `offsetPk`'s new amount and
  // day. It replaces the one that the day has already. Returns its key.
  Future<String> saveOffset({
    String? offsetPk,
    required String accountPk,
    required DateTime effectiveFrom,
    required double amount,
  }) async {
    DateTime day = DateTime(effectiveFrom.year, effectiveFrom.month, effectiveFrom.day);
    return transaction(() async {
      List<ExternalBalanceOffset> sameDay = await _offsetsOnDay(accountPk, day);
      String pk = offsetPk ?? sameDay.firstOrNull?.externalBalanceOffsetPk ?? uuid.v4();
      await _deleteOffsets(sameDay.where((o) => o.externalBalanceOffsetPk != pk));
      await into(externalBalanceOffsets).insertOnConflictUpdate(
        ExternalBalanceOffsetsCompanion.insert(
          externalBalanceOffsetPk: Value(pk),
          externalAccountFk: accountPk,
          effectiveFrom: day,
          amount: amount,
          dateTimeModified: Value(DateTime.now()),
        ),
      );
      return pk;
    });
  }

  // Deletes an offset, with the ones of the same day that it stands for (_onePerDay).
  Future<void> deleteOffset(ExternalBalanceOffset offset) => transaction(() async =>
      _deleteOffsets(await _offsetsOnDay(offset.externalAccountFk, offset.effectiveFrom)));

  Future<List<ExternalBalanceOffset>> _offsetsOnDay(String accountPk, DateTime day) =>
      (_offsetsOf(accountPk)..where((o) => o.effectiveFrom.equals(day))).get();

  Future<void> _deleteOffsets(Iterable<ExternalBalanceOffset> offsets) async {
    for (ExternalBalanceOffset o in offsets) {
      await db.createDeleteLog(DeleteLogType.ExternalBalanceOffset, o.externalBalanceOffsetPk);
      await delete(externalBalanceOffsets).delete(o);
    }
  }

  // Unlinking

  Future<ExternalUnlinkCounts> unlinkCounts(String accountPk) async {
    Future<int> count(TableInfo table, Expression<bool> where) async =>
        (await (selectOnly(table)
                  ..addColumns([countAll()])
                  ..where(where))
                .map((row) => row.read(countAll()))
                .getSingle()) ??
        0;
    return ExternalUnlinkCounts(
      // Those that the user set up.
      sources: await count(
          externalSources,
          externalSources.externalAccountFk.equals(accountPk) &
              externalSources.kind.equalsValue(ExternalSourceKind.manual).not()),
      externalTransactions: await count(externalTransactions,
          externalTransactions.externalAccountFk.equals(accountPk)),
      // The balances that the user entered. A clean slate without a balance holds none.
      readings: await count(
          externalBalances,
          externalBalances.externalAccountFk.equals(accountPk) &
              externalBalances.enteredByUser.equals(true) &
              externalBalances.type.equalsValue(ExternalBalanceType.other).not()),
      offsets: await count(externalBalanceOffsets,
          externalBalanceOffsets.externalAccountFk.equals(accountPk)),
      createdTransactions: await count(
          externalMatchDecisions,
          externalMatchDecisions.kind.equalsValue(ExternalDecisionKind.created) &
              externalMatchDecisions.externalAccountFk.equals(accountPk)),
      accountRules: await accountRules(accountPk),
    );
  }

  // Removes an external account and everything below it with one delete log. Cashcaval transactions
  // stay, and the account's rename rules become global.
  Future<void> unlinkAccount(String accountPk) async {
    await transaction(() async {
      await db.createDeleteLog(DeleteLogType.ExternalAccount, accountPk);
      await _deleteAccountChildren(accountPk);
      await (delete(externalAccounts)..where((a) => a.externalAccountPk.equals(accountPk)))
          .go();
      await (update(merchantRenameRules)
            ..where((r) => r.externalAccountFk.equals(accountPk)))
          .write(MerchantRenameRulesCompanion(
        externalAccountFk: const Value(null),
        dateTimeModified: Value(DateTime.now()),
      ));
    });
    // What this device keeps about the account outside the database goes with it: the saved
    // statement password, Gemini's suggestions and the latest request to Gemini.
    await statementPasswords.remove(accountPk);
    reconcileAttempts.forget(accountPk);
    await aiSuggestionStore.forgetAccount(accountPk);
  }

  // Unlinks every external account of a wallet, before the wallet goes.
  Future<void> unlinkAccountsOfWallet(String walletPk) async {
    for (ExternalAccount account in await (select(externalAccounts)
          ..where((a) => a.walletFk.equals(walletPk)))
        .get()) {
      await unlinkAccount(account.externalAccountPk);
    }
  }

  // Moves the external account of `fromWalletPk` to `toWalletPk`, as merging accounts does. When the
  // target has one already, `keepMoved` picks which of the two stays; the other is unlinked. An
  // account whose currency differs from the target's is unlinked, since an external account mirrors
  // a Cashcaval account of its own currency.
  Future<void> moveAccountsToWallet(
    String fromWalletPk,
    String toWalletPk, {
    bool keepMoved = false,
  }) async {
    if (fromWalletPk == toWalletPk) return;
    ExternalAccount? target = await accountOfWallet(toWalletPk);
    String? targetCurrency = (await (select(db.wallets)
              ..where((w) => w.walletPk.equals(toWalletPk)))
            .getSingleOrNull())
        ?.currency
        ?.toLowerCase();
    for (ExternalAccount account in await (select(externalAccounts)
          ..where((a) => a.walletFk.equals(fromWalletPk)))
        .get()) {
      if (account.currency != targetCurrency || (target != null && !keepMoved)) {
        await unlinkAccount(account.externalAccountPk);
        continue;
      }
      if (target != null) await unlinkAccount(target.externalAccountPk);
      await updateAccount(account.copyWith(walletFk: toWalletPk));
      target = account;
      keepMoved = false;
    }
  }

  // Deletes the rows below an account without logs of their own.
  Future<void> _deleteAccountChildren(String accountPk) async {
    await (delete(externalMatches)..where((m) => m.externalAccountFk.equals(accountPk))).go();
    await (delete(externalMatchDecisions)
          ..where((d) => d.externalAccountFk.equals(accountPk)))
        .go();
    await (delete(externalSourceStates)
          ..where((s) => s.externalSourceFk.isInQuery(selectOnly(externalSources)
            ..addColumns([externalSources.externalSourcePk])
            ..where(externalSources.externalAccountFk.equals(accountPk)))))
        .go();
    await (delete(externalSourceRows)..where((r) => r.externalAccountFk.equals(accountPk)))
        .go();
    await (delete(externalTransactions)
          ..where((t) => t.externalAccountFk.equals(accountPk)))
        .go();
    await (delete(externalImports)..where((i) => i.externalAccountFk.equals(accountPk)))
        .go();
    await (delete(externalBalances)..where((b) => b.externalAccountFk.equals(accountPk)))
        .go();
    await (delete(externalBalanceOffsets)
          ..where((o) => o.externalAccountFk.equals(accountPk)))
        .go();
    await (delete(externalSources)..where((s) => s.externalAccountFk.equals(accountPk)))
        .go();
  }

  Future<ExternalSourceRemovalCounts> sourceRemovalCounts(String sourcePk) async {
    List<ExternalSourceRow> rows = await rowsOfSource(sourcePk);
    int only = 0;
    for (String pk in rows.map((r) => r.externalTransactionFk).whereType<String>().toSet()) {
      bool others = await (select(externalSourceRows)
                ..where((r) =>
                    r.externalTransactionFk.equals(pk) &
                    r.externalSourceFk.equals(sourcePk).not())
                ..limit(1))
              .getSingleOrNull() !=
          null;
      if (!others) only++;
    }
    return ExternalSourceRemovalCounts(rows: rows.length, onlyThisSource: only);
  }

  // Removes one source with one delete log. External transactions left without rows go with their
  // own logs; their match and decision go with them. Returns the external transactions that kept
  // other rows, which the caller merges again.
  Future<Set<String>> removeSource(String sourcePk) async {
    Set<String> touched = {};
    await transaction(() async {
      ExternalSource? source = await getSource(sourcePk);
      if (source == null) return;
      List<ExternalSourceRow> rows = await rowsOfSource(sourcePk);
      touched = rows.map((r) => r.externalTransactionFk).whereType<String>().toSet();
      await db.createDeleteLog(DeleteLogType.ExternalSource, sourcePk);
      await (delete(externalSourceRows)..where((r) => r.externalSourceFk.equals(sourcePk)))
          .go();
      await (delete(externalImports)..where((i) => i.externalSourceFk.equals(sourcePk))).go();
      await (delete(externalBalances)..where((b) => b.externalSourceFk.equals(sourcePk)))
          .go();
      await (delete(externalSourceStates)
            ..where((s) => s.externalSourceFk.equals(sourcePk)))
          .go();
      await (delete(externalSources)..where((s) => s.externalSourcePk.equals(sourcePk))).go();
      Set<String> emptied = await deleteEmptyTransactions(touched);
      touched = touched.difference(emptied);
    });
    return touched;
  }

  // Deletes external transactions for good, with what every source reported about them. The rows leave
  // delete logs of their own, because the sync removes a row only with its source or its account.
  Future<void> deleteTransactions(Iterable<String> externalTransactionPks) =>
      transaction(() async {
        for (String pk in externalTransactionPks) {
          for (ExternalSourceRow row in await (select(externalSourceRows)
                ..where((r) => r.externalTransactionFk.equals(pk)))
              .get()) {
            await deleteRow(row.externalSourceRowPk);
          }
        }
        await deleteEmptyTransactions(externalTransactionPks);
      });

  // Deletes one row of a source with a delete log.
  Future<void> deleteRow(String sourceRowPk) async {
    await db.createDeleteLog(DeleteLogType.ExternalSourceRow, sourceRowPk);
    await (delete(externalSourceRows)..where((r) => r.externalSourceRowPk.equals(sourceRowPk)))
        .go();
  }

  // Deletes those of `externalTransactionPks` that have no rows left, each with a delete log, and
  // their matches and decisions without logs. Returns the deleted keys.
  Future<Set<String>> deleteEmptyTransactions(Iterable<String> externalTransactionPks) async {
    Set<String> deleted = {};
    for (String pk in externalTransactionPks) {
      bool hasRows = await (select(externalSourceRows)
                ..where((r) => r.externalTransactionFk.equals(pk))
                ..limit(1))
              .getSingleOrNull() !=
          null;
      if (hasRows) continue;
      await db.createDeleteLog(DeleteLogType.ExternalTransaction, pk);
      await (delete(externalMatches)..where((m) => m.externalTransactionFk.equals(pk))).go();
      await (delete(externalMatchDecisions)..where((d) => d.externalTransactionFk.equals(pk)))
          .go();
      await (delete(externalTransactions)..where((t) => t.externalTransactionPk.equals(pk)))
          .go();
      deleted.add(pk);
    }
    return deleted;
  }

  // Rename rules

  Expression<bool> _isForItems($MerchantRenameRulesTable r) =>
      r.appliesTo.bitwiseAnd(const Constant(renameRuleIsForItems)).equals(renameRuleIsForItems);

  // The rules for merchants. The item rename rules share their table and have their own queries below.
  Stream<List<MerchantRenameRule>> watchRules() => _rules().watch();

  Future<List<MerchantRenameRule>> getRules() => _rules().get();

  SimpleSelectStatement<$MerchantRenameRulesTable, MerchantRenameRule> _rules() =>
      select(merchantRenameRules)
        ..where((r) => _isForItems(r).not())
        ..orderBy([(r) => OrderingTerm.asc(r.dateCreated)]);

  Stream<List<MerchantRenameRule>> watchItemRules() =>
      (select(merchantRenameRules)..where(_isForItems)).watch();

  Future<List<MerchantRenameRule>> getItemRules() =>
      (select(merchantRenameRules)..where(_isForItems)).get();

  Future<List<MerchantRenameRule>> accountRules(String accountPk) =>
      (select(merchantRenameRules)..where((r) => r.externalAccountFk.equals(accountPk))).get();

  Future<void> saveRule(MerchantRenameRulesCompanion rule) => into(merchantRenameRules)
      .insertOnConflictUpdate(rule.copyWith(dateTimeModified: Value(DateTime.now())));

  Future<void> deleteRule(String rulePk) async {
    await db.createDeleteLog(DeleteLogType.MerchantRenameRule, rulePk);
    await (delete(merchantRenameRules)..where((r) => r.merchantRenameRulePk.equals(rulePk)))
        .go();
  }

  // Cashew's notification configurations

  // Returns the key of the notification template converted from a Cashew scanner template. Every
  // device derives the same key, so sync merges their conversions into one row.
  static String cashewTemplatePk(String scannerTemplatePk) => "cashew-$scannerTemplatePk";

  // Converts each scanner template that has no Cashcaval notification template yet into one, with
  // Cashew's fields in a "delimiters" definition. Running it again adds nothing. Then it removes
  // other copies of a scanner template's conversion, such as ones that sync brought from devices
  // that converted it under another key: sources that use a copy move to the derived template, and
  // the copy goes with a delete log. A migration passes `removeCopies: false`, since its tables
  // follow an older schema and hold no copies yet. A template that the user deleted stays deleted. Every device
  // converts by itself, so a template has the time of the configuration, and a change on another device wins over it.
  // Returns how many templates it added.
  Future<int> convertCashewScannerTemplates({bool removeCopies = true}) async {
    List<QueryRow> rows = await customSelect(
      "SELECT * FROM scanner_templates WHERE 'cashew-' || scanner_template_pk NOT IN "
      "(SELECT external_parse_template_pk FROM external_parse_templates) AND 'cashew-' || scanner_template_pk NOT IN "
      "(SELECT entry_pk FROM delete_logs WHERE type = ${DeleteLogType.ExternalParseTemplate.index})",
    ).get();
    int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    for (QueryRow row in rows) {
      Map<String, Object?> data = row.data;
      Map<String, Object?> definition = {
        "type": "delimiters",
        "contains": data["contains"],
        "titleBefore": data["title_transaction_before"],
        "titleAfter": data["title_transaction_after"],
        "amountBefore": data["amount_transaction_before"],
        "amountAfter": data["amount_transaction_after"],
        "defaultTitle": data["default_title"],
        "defaultCategoryFk": data["default_category_fk"],
        "walletFk": data["wallet_fk"],
      };
      await customStatement(
        "INSERT OR IGNORE INTO external_parse_templates (external_parse_template_pk, kind, name, "
        "definition, origin, scanner_template_fk, date_created, date_time_modified) "
        "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
        [
          cashewTemplatePk(data["scanner_template_pk"] as String),
          ExternalTemplateKind.notification.index,
          data["template_name"],
          jsonEncode(definition),
          ExternalTemplateOrigin.cashewImport.index,
          data["scanner_template_pk"],
          data["date_created"] ?? now,
          data["date_time_modified"] ?? data["date_created"] ?? now,
        ],
      );
    }
    if (removeCopies) await _removeCashewCopies();
    return rows.length;
  }

  Future<void> _removeCashewCopies() async {
    List<ExternalParseTemplate> copies = await (select(externalParseTemplates)
          ..where((t) =>
              t.scannerTemplateFk.isNotNull() &
              t.origin.equalsValue(ExternalTemplateOrigin.cashewImport)))
        .get();
    Set<String> keys = {for (ExternalParseTemplate t in copies) t.externalParseTemplatePk};
    copies.removeWhere((t) =>
        t.externalParseTemplatePk == cashewTemplatePk(t.scannerTemplateFk!) ||
        !keys.contains(cashewTemplatePk(t.scannerTemplateFk!)));
    if (copies.isEmpty) return;
    List<ExternalSource> sources = await select(externalSources).get();
    for (ExternalParseTemplate copy in copies) {
      String derived = cashewTemplatePk(copy.scannerTemplateFk!);
      // The links of a copy go with it, so the template that stays takes them when it has none.
      ExternalParseTemplate? stays = await getTemplate(derived);
      if (stays != null) {
        Map<String, Object?> from = Map<String, Object?>.from(jsonDecode(copy.definition) as Map);
        Map<String, Object?> to = Map<String, Object?>.from(jsonDecode(stays.definition) as Map);
        if ((from["links"] as List? ?? const []).isNotEmpty && (to["links"] as List? ?? const []).isEmpty) {
          await saveNotificationTemplate(
            templatePk: derived,
            name: stays.name,
            appPackage: copy.appPackage ?? stays.appPackage,
            definition: {...to, "links": from["links"], if (from["appLabel"] != null) "appLabel": from["appLabel"]},
            timeOf: stays,
          );
        }
      }
      for (ExternalSource source in sources) {
        if (configOf(source)["templatePk"] == copy.externalParseTemplatePk) {
          await setSourceConfig(source.externalSourcePk, "templatePk", derived, keepTime: true);
        }
      }
      await transaction(() async {
        await db.createDeleteLog(DeleteLogType.ExternalParseTemplate, copy.externalParseTemplatePk);
        await (delete(externalParseTemplates)
              ..where((t) => t.externalParseTemplatePk.equals(copy.externalParseTemplatePk)))
            .go();
      });
    }
  }
}
