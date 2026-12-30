import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:drift/drift.dart' show Value;

// The balances that a user typed or a source reported, without the clean slates.
Future<List<ExternalBalance>> balancesWithoutSlates(FinanceDatabase db) =>
    (db.select(db.externalBalances)..where((b) => b.cleanSlate.equals(false))).get();

// Moves the clean slate without a balance that an external account starts with to the start of `day`.
Future<void> startAccountOn(FinanceDatabase db, String accountPk, DateTime day) =>
    db.externalAccountsDao.saveSlate(
      balancePk: firstSlateKey(accountPk),
      accountPk: accountPk,
      type: ExternalBalanceType.other,
      referenceDate: day,
    );

// Makes the bank connection of an account list every transaction from `from` until now, or until `to`, as its updates do.
// The bank's transactions then decide every balance line of that time (docs/features/balance-checks.md §5.1).
Future<void> bankListsSince(FinanceDatabase db, String accountPk, DateTime from, {DateTime? to}) async {
  ExternalSource bank =
      await db.externalAccountsDao.sourceOfKind(accountPk, ExternalSourceKind.psd2, label: "Bank");
  await db.into(db.externalImports).insert(ExternalImportsCompanion.insert(
        externalSourceFk: bank.externalSourcePk,
        externalAccountFk: accountPk,
        periodStart: from,
        periodEnd: to ?? DateTime.now(),
        complete: false,
        status: ExternalImportStatus.applied,
        totalsCheck: ExternalTotalsCheck.notApplicable,
        rowCount: 0,
        dateTimeModified: Value(DateTime.now()),
      ));
}
