import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';

import 'widget_harness.dart';

// An in-memory database with Cashcaval accounts, one external account linked to "card", and helpers to
// add bank rows, statements and Cashcaval transactions, for the matching engine's database tests. All
// data is invented.
class MatchingFixture {
  late FinanceDatabase db;
  late ExternalAccount account;
  late ExternalSource notifications;
  late ExternalSource statements;

  String get accountPk => account.externalAccountPk;

  // Opens the database and fills it. An `interceptor` sees every query. `executor` replaces the database in memory.
  Future<void> setUp(
      {DateTime? matchFrom,
      bool autoLink = true,
      QueryInterceptor? interceptor,
      QueryExecutor? executor}) async {
    await loadTestSettings({"selectedWalletPk": "card"});
    executor ??= NativeDatabase.memory(setup: registerSearchFunctions);
    if (interceptor != null) executor = executor.interceptWith(interceptor);
    db = FinanceDatabase(executor);
    global.database = db;
    int order = 0;
    for ((String, String, String) w in [
      ("card", "Card", "ron"),
      ("cash", "Cash", "ron"),
      ("pending", "Pending reimbursements", "ron"),
      ("savings", "Savings", "ron"),
      ("euro", "Euro", "eur"),
    ]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(w.$1), name: w.$2, order: order++, currency: Value(w.$3)));
    }
    for ((String, String) c in [
      ("0", "Balance Correction"),
      ("food", "Food"),
      ("fees", "Fees"),
      ("transport", "Transport"),
    ]) {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value(c.$1), name: c.$2, order: 0));
    }
    account = await db.externalAccountsDao.createAccount(
      walletPk: "card",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: matchFrom ?? DateTime(2026, 10, 1),
    );
    if (!autoLink) {
      await db.externalAccountsDao.updateAccount(account.copyWith(autoLink: false));
      account = (await db.externalAccountsDao.getAccount(accountPk))!;
    }
    notifications = await db.externalAccountsDao
        .sourceOfKind(accountPk, ExternalSourceKind.notification, label: "Notifications");
    statements = await db.externalAccountsDao
        .sourceOfKind(accountPk, ExternalSourceKind.statement, label: "Statements");
  }

  Future<void> tearDown() => db.close();

  static ParsedRow row(DateTime day, double? amount, String counterparty,
          {String? note,
          String? kindHint,
          String? groupRef,
          DateTime? booked,
          double? originalAmount,
          String? originalCurrency,
          ExternalRowStatus status = ExternalRowStatus.booked}) =>
      ParsedRow(
        eventDate: day,
        bookingDate: booked,
        amount: amount,
        counterparty: counterparty,
        note: note,
        kindHint: kindHint,
        groupRef: groupRef,
        originalAmount: originalAmount,
        originalCurrency: originalCurrency,
        status: status,
        lineText: "$counterparty ${day.toIso8601String()} $amount",
        sourceId: "$counterparty:${day.toIso8601String()}:$amount",
      );

  // Adds rows that a notification source saw.
  Future<void> notify(List<ParsedRow> rows, {String? accountPk}) async {
    await ExternalImporter(db).apply(ExternalImportRequest(
      accountPk: accountPk ?? this.accountPk,
      sourcePk: notifications.externalSourcePk,
      rows: rows,
    ));
  }

  // Imports a complete statement for a period.
  Future<void> statement(List<ParsedRow> rows, DateTime start, DateTime end) async {
    await ExternalImporter(db).apply(ExternalImportRequest(
      accountPk: accountPk,
      sourcePk: statements.externalSourcePk,
      rows: rows,
      periodStart: start,
      periodEnd: end,
      complete: true,
    ));
  }

  // Adds a Cashcaval transaction and returns its key. A subscription or a repetitive one repeats monthly.
  Future<String> cashcaval(String pk, String name, double amount, DateTime date,
      {String wallet = "card",
      String category = "food",
      String note = "",
      String? paired,
      bool paid = true,
      TransactionSpecialType? type,
      DateTime? endDate,
      String? goal}) async {
    bool repeats = type == TransactionSpecialType.subscription ||
        type == TransactionSpecialType.repetitive;
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value(pk),
          name: name,
          amount: amount,
          note: note,
          categoryFk: category,
          walletFk: Value(wallet),
          dateCreated: Value(date),
          income: Value(amount > 0),
          paid: Value(paid),
          // The add page saves ordinary transactions with skipPaid set.
          skipPaid: Value(type == null),
          type: Value(type),
          reoccurrence: Value(repeats ? BudgetReoccurence.monthly : null),
          periodLength: Value(repeats ? 1 : null),
          createdAnotherFutureTransaction: Value(type == null ? null : false),
          endDate: Value(endDate),
          objectiveFk: Value(goal),
          pairedTransactionFk: Value(paired),
        ));
    return pk;
  }

  // Runs the matching, as after a change. `correcting` has the clean slates that the user has just set.
  Future<MatchRunResult> run({Set<String> correcting = const {}}) =>
      runMatchingForAccount(db, accountPk, correcting: correcting);

  // Returns the external transaction whose display name or counterparty contains `text`.
  Future<ExternalTransaction> external(String text) async {
    List<ExternalTransaction> all = await (db.select(db.externalTransactions)
          ..where((x) => x.externalAccountFk.equals(accountPk)))
        .get();
    return all.firstWhere((x) =>
        (x.counterparty ?? "").toLowerCase().contains(text.toLowerCase()) ||
        (x.displayName ?? "").toLowerCase().contains(text.toLowerCase()));
  }

  Future<ExternalMatch?> matchOf(String text) async {
    ExternalTransaction x = await external(text);
    return (db.select(db.externalMatches)
          ..where((m) => m.externalTransactionFk.equals(x.externalTransactionPk)))
        .getSingleOrNull();
  }

  Future<ExternalMatchDecision?> decisionOf(String text) async =>
      db.externalAccountsDao.decisionOf((await external(text)).externalTransactionPk);
}
