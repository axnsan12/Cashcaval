import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/cleanSlates.dart';
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAccount;
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateKeys.dart';

// What the user does with a clean slate (docs/features/external-accounts.md §7.9.5). Nothing else makes a balance
// correction: the match run only keeps the stored ones up to date.

// Saves a clean slate, new or in place of `editing`, and corrects the account to it. One that takes Cashcaval's own
// balance needs no correction, and loses the one it had. Returns its key.
Future<String> setSlate(FinanceDatabase db, BalanceCheckData data, BalanceRowInput slate, {String? editing}) async {
  String accountPk = data.account.externalAccountPk;
  Set<String> agreeing = agreeingSlates(data).difference({editing});
  String key = await db.transaction(() async {
    String key = await db.externalAccountsDao.saveSlate(
      balancePk: editing,
      accountPk: accountPk,
      type: slate.type,
      amount: slate.amount,
      referenceDate: slate.referenceDate,
    );
    if (slate.ofCashcaval && await db.tryGetTransactionFromPk(correctionKey(key)) != null) {
      await db.deleteTransaction(correctionKey(key));
    }
    return key;
  });
  await runMatchingForAccount(db, accountPk, correcting: {if (hasBankBalance(slate)) key, ...agreeing});
  return key;
}

// Corrects the account to a clean slate that it no longer agrees with.
Future<void> correctToSlate(FinanceDatabase db, BalanceCheckData data, String key) =>
    runMatchingForAccount(db, data.account.externalAccountPk, correcting: {key});

// Takes the correction of a clean slate back. The clean slate stays, and shows how far the account is from it. The newer
// ones that the account agrees with are corrected for it.
Future<void> removeCorrection(FinanceDatabase db, BalanceCheckData data, String key) async {
  Set<String> agreeing = agreeingSlates(data).difference({key});
  await db.deleteTransaction(correctionKey(key));
  await runMatchingForAccount(db, data.account.externalAccountPk, correcting: agreeing);
}

// Moves the balance of a clean slate by `amount`, because the next balance shows that it was off, and corrects the
// account to it.
Future<void> moveSlateBalance(FinanceDatabase db, BalanceCheckData data, BalanceLine slate, double amount) async {
  Set<String> agreeing = agreeingSlates(data);
  await db.externalAccountsDao.saveSlate(
    balancePk: slate.row.key,
    accountPk: data.account.externalAccountPk,
    type: slate.row.type,
    amount: slate.balance + amount,
    referenceDate: slate.row.referenceDate,
  );
  await runMatchingForAccount(db, data.account.externalAccountPk, correcting: {slate.row.key, ...agreeing});
}

// Removes a clean slate with its balance correction. The newer ones that the account agrees with are corrected for it.
Future<void> removeSlateOf(FinanceDatabase db, BalanceCheckData data, String key) async {
  Set<String> agreeing = agreeingSlates(data).difference({key});
  await removeSlate(db, data, key);
  await runMatchingForAccount(db, data.account.externalAccountPk, correcting: agreeing);
}
