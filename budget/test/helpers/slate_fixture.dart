import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/slateKeys.dart';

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
