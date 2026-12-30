import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/balanceHistoryPage.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalAccountsPage.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/external/shownBalancePage.dart';
import 'package:budget/pages/external/statementSourcePage.dart';
import 'package:budget/pages/renameRules/historySuggestionsPage.dart';
import 'package:budget/pages/renameRules/itemRenameRulesPage.dart';
import 'package:budget/pages/renameRules/renameRulesPage.dart';

import 'helpers/large_data_harness.dart';

// The pages of the external accounts and the rename rules with lists that grow with the user's data. A new one is one
// more line here.

Future<ExternalAccount> _account(FinanceDatabase db) async =>
    (await db.externalAccountsDao.getAccounts()).firstWhere((a) => a.externalAccountPk == LargeData.externalAccountPk);

void main() {
  useLargeData();

  largePage(
    "External accounts",
    (_) => const ExternalAccountsPage(),
    // The card of each account and its queue both read the account's sources.
    limits: const ScreenLimits(openQueries: 120),
  );
  largePage("External account", (_) => const ExternalAccountPage(externalAccountPk: LargeData.externalAccountPk));
  largePage("External transactions", (db) async => ExternalTransactionsPage(account: await _account(db)));
  largePage(
    "External transaction",
    (_) => const ExternalTransactionPage(externalTransactionPk: "e0"),
    // Its parts each read the link and the decisions of the page's one bank row.
    limits: const ScreenLimits(repeatedQueries: 5),
  );
  largePage("Statements", (_) => const StatementSourcePage(externalSourcePk: LargeData.statementSourcePk));
  largePage("Balance history", (_) => const BalanceHistoryPage(externalAccountPk: LargeData.externalAccountPk));
  largePage("Balance shown", (_) => const ShownBalancePage(externalAccountPk: LargeData.externalAccountPk));
  largePage(
    "Review queue",
    (_) => const ReviewQueuePage(),
    // It shows the queues of all accounts, each with queries of its own.
    limits: const ScreenLimits(openQueries: 210),
  );
  largePage("Rename rules", (_) => const RenameRulesPage());
  largePage("Item rename rules", (_) => const ItemRenameRulesPage());
  largePage("Rename suggestions", (_) => const HistorySuggestionsPage());
}
