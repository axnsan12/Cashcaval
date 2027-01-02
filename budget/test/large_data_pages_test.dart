import 'package:budget/database/tables.dart';
import 'package:budget/pages/accountsPage.dart';
import 'package:budget/pages/activityPage.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/addCategoryPage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/budgetPage.dart';
import 'package:budget/pages/budgetsListPage.dart';
import 'package:budget/pages/calendarPage.dart';
import 'package:budget/pages/creditDebtTransactionsPage.dart';
import 'package:budget/pages/editAssociatedTitlesPage.dart';
import 'package:budget/pages/editBudgetLimitsPage.dart';
import 'package:budget/pages/editBudgetPage.dart';
import 'package:budget/pages/editCategoriesPage.dart';
import 'package:budget/pages/editHomePage.dart';
import 'package:budget/pages/editObjectivesPage.dart';
import 'package:budget/pages/editPeoplePage.dart';
import 'package:budget/pages/editTagsPage.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/exchangeRatesPage.dart';
import 'package:budget/pages/homePage/homePage.dart';
import 'package:budget/pages/objectivePage.dart';
import 'package:budget/pages/objectivesListPage.dart';
import 'package:budget/pages/pastBudgetsPage.dart';
import 'package:budget/pages/pinnedTransactionsPage.dart';
import 'package:budget/pages/subscriptionsPage.dart';
import 'package:budget/pages/transactionsListPage.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/pages/walletDetailsPage.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:drift/drift.dart' show OrderingTerm;

import 'helpers/large_data_harness.dart';

// The pages with lists that grow with the user's data. A new one is one more line here.

const RoutesToPopAfterDelete _none = RoutesToPopAfterDelete.None;

void main() {
  useLargeData();

  largePage(
    "Home",
    (_) => HomePage(),
    // About fifteen sections, each with data of its own.
    limits: const ScreenLimits(openQueries: 260, writeQueries: 200),
  );
  largePage("Transactions", (_) => TransactionsListPage());
  largePage("Search", (_) => const TransactionsSearchPage());
  largePage("Search at an old transaction", (db) async {
    Transaction old = await (db.select(db.transactions)
          ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)])
          ..limit(1, offset: 5000))
        .getSingle();
    return TransactionsSearchPage(
      initialFilters: SearchFilters(),
      scrollTo: SearchPageTarget(date: old.dateCreated, transactionPks: [old.transactionPk]),
    );
  });
  largePage("Budgets", (_) => const BudgetsListPage(enableBackButton: true));
  largePage("Goals", (_) => const ObjectivesListPage(backButton: true));
  largePage("Accounts (All Spending)", (_) => const AccountsPage());
  largePage("Subscriptions", (_) => const SubscriptionsPage());
  largePage("Upcoming", (_) => const UpcomingOverdueTransactions(overdueTransactions: null));
  largePage("Loans", (_) => const CreditDebtTransactions(isCredit: null));
  largePage("Calendar", (_) => const CalendarPage());
  largePage("Pinned transactions", (_) => const PinnedTransactionsPage());
  largePage("Activity log", (_) => const ActivityPage());
  largePage("Account", (db) async => WalletDetailsPage(wallet: await db.getWalletInstance(LargeData.busyWalletPk)));
  largePage("All accounts summary", (_) => const WalletDetailsPage(wallet: null));
  largePage("Budget", (_) => const BudgetPage(budgetPk: "budget0"));
  largePage("Past budgets", (_) => const PastBudgetsPage(budgetPk: "budget0"));
  largePage("Budget limits", (db) async => EditBudgetLimitsPage(budget: await db.getBudgetInstance("budget0")));
  largePage("Goal", (_) => const ObjectivePage(objectivePk: "goal0"));
  largePage("Loan", (_) => const ObjectivePage(objectivePk: "loan0"));
  largePage("Edit accounts", (_) => EditWalletsPage());
  largePage("Edit categories", (_) => EditCategoriesPage());
  largePage("Edit titles", (_) => EditAssociatedTitlesPage());
  largePage("Edit tags", (_) => const EditTagsPage());
  largePage("Edit people", (_) => const EditPeoplePage());
  largePage("Edit budgets", (_) => EditBudgetPage());
  largePage("Edit goals", (_) => EditObjectivesPage(objectiveType: ObjectiveType.goal));
  largePage("Edit loans", (_) => EditObjectivesPage(objectiveType: ObjectiveType.loan));
  largePage("Edit home", (_) => EditHomePage());
  largePage(
    "Exchange rates",
    (_) => ExchangeRatesPage(),
    // "1 RON = 0.2 EUR", in parts.
    limits: ScreenLimits(visibleInPrivateMode: RegExp(r"^(?:1| = [\d.]+) [A-Z]{3}$")),
  );
  largePage("New transaction", (_) => AddTransactionPage(routesToPopAfterDelete: _none));
  largePage(
    "Transaction",
    (db) async => AddTransactionPage(transaction: await db.getTransactionFromPk("t1"), routesToPopAfterDelete: _none),
  );
  largePage("New budget", (_) => AddBudgetPage(routesToPopAfterDelete: _none));
  largePage(
    "Category",
    (db) async => AddCategoryPage(
      category: await db.getCategoryInstance(LargeData.busyCategoryPk),
      routesToPopAfterDelete: _none,
    ),
  );
  largePage("Transfer", (_) => const TransferBalancePage());
}
