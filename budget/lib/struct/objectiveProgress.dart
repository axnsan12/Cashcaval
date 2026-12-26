import 'package:budget/database/tables.dart';
import 'package:budget/pages/objectivesListPage.dart'
    show getIsDifferenceOnlyLoan;
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';

/// Returns whether a goal's or loan's page shows it at 100 % or more: enough was saved or spent for
/// a goal, and everything was paid back for a loan. Amounts compare as they show in the primary
/// currency, so rounding in many small payments doesn't matter.
///
/// Counts [stillDue], an unpaid transaction, as if it were paid, when it belongs to the objective.
///
/// A loan that only tracks a balance has no amount to reach, and neither has a goal of 0.
Future<bool> isObjectiveReached(
  AllWallets allWallets,
  Objective objective, {
  Transaction? stillDue,
}) async {
  if (getIsDifferenceOnlyLoan(objective)) return false;
  String? currency = allWallets.indexedByPk[objective.walletFk]?.currency;
  double dueAmount = 0;
  if (stillDue != null &&
      objective.objectivePk ==
          (stillDue.objectiveFk ?? stillDue.objectiveLoanFk))
    dueAmount = stillDue.originalAmount != null && stillDue.originalCurrency == currency
        ? stillDue.originalAmount! * amountRatioToPrimaryCurrency(allWallets, currency)
        : stillDue.amount *
            amountRatioToPrimaryCurrencyGivenPk(allWallets, stillDue.walletFk);
  double total = dueAmount +
      await database.getTotalTowardsObjective(
          allWallets, objective.objectivePk, objective.type,
          objectiveCurrency: currency);
  double amount = objectiveAmountToPrimaryCurrency(allWallets, objective);
  double done;
  if (objective.type == ObjectiveType.loan) {
    // Transactions of the opposite direction are what was lent or borrowed. The rest pays it back.
    double lent = await database.getTotalTowardsObjective(
        allWallets, objective.objectivePk, objective.type,
        income: !objective.income, objectiveCurrency: currency);
    if (stillDue?.income == !objective.income) lent += dueAmount;
    amount += lent * (objective.income ? -1 : 1);
    done = (total - lent) * (objective.income ? 1 : -1);
  } else {
    done = total * (objective.income ? 1 : -1);
  }
  int decimals =
      allWallets.indexedByPk[appStateSettings["selectedWalletPk"]]?.decimals ??
          2;
  amount = roundToDecimals(amount, decimals);
  return amount > 0 && roundToDecimals(done, decimals) >= amount;
}
