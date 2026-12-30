import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/balanceDue.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/settings.dart';

// The order of the shadow accounts' cards on the home page (docs/features/balance-checks.md, BC-12).

// The names are stored in the setting `externalAccountsOrder`.
enum ExternalAccountsOrder { issues, accounts, custom }

ExternalAccountsOrder externalAccountsOrder() =>
    ExternalAccountsOrder.values.asNameMap()[appStateSettings["externalAccountsOrder"]] ??
    ExternalAccountsOrder.issues;

// How much an account needs the user, the most urgent first.
enum ExternalAccountIssue {
  balanceDiffers,
  linesDiffer,
  toReview,
  checkDue,
  noBalance,
  none,
}

// `due` says when the account's balance is due to be checked.
ExternalAccountIssue externalAccountIssueOf(ReviewAccountQueue q, BalanceDue? due) {
  BalanceCheck check = q.queue.balances.check;
  if (check.kind == BalanceCheckKind.difference) return ExternalAccountIssue.balanceDiffers;
  if (!check.transactionsMatch) return ExternalAccountIssue.linesDiffer;
  if (q.queue.badgeCount > 0) return ExternalAccountIssue.toReview;
  if (check.kind == BalanceCheckKind.cantCheck) return ExternalAccountIssue.noBalance;
  if (due?.isDue(DateTime.now()) ?? false) return ExternalAccountIssue.checkDue;
  return ExternalAccountIssue.none;
}

// Returns the accounts in `order`. They come in the custom order, which decides between equal ones. `dues` has the due days
// of their checks, by account.
List<ReviewAccountQueue> orderedExternalAccounts(
  List<ReviewAccountQueue> custom,
  ExternalAccountsOrder order,
  Map<String, TransactionWallet> wallets,
  Map<String, BalanceDue> dues,
) {
  int rankOf(ReviewAccountQueue q) => switch (order) {
        ExternalAccountsOrder.issues => externalAccountIssueOf(q, dues[q.account.externalAccountPk]).index,
        // An account without its Cashcaval account comes last.
        ExternalAccountsOrder.accounts => wallets[q.account.walletFk]?.order ?? wallets.length,
        ExternalAccountsOrder.custom => 0,
      };
  List<(int, int, ReviewAccountQueue)> ranked = [
    for (var (int i, ReviewAccountQueue q) in custom.indexed) (rankOf(q), i, q),
  ];
  ranked.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
  return [for (var (_, _, ReviewAccountQueue q) in ranked) q];
}
