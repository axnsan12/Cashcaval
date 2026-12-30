import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/editBudgetPage.dart';
import 'package:budget/pages/editObjectivesPage.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/pages/homePage/homePageBudgets.dart';
import 'package:budget/pages/homePage/homePageNetWorth.dart';
import 'package:budget/pages/homePage/homePageObjectives.dart';
import 'package:budget/pages/homePage/homePageWalletSwitcher.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/widgets/accountPicker.dart';
import 'package:budget/widgets/bankRowPicker.dart';
import 'package:budget/widgets/budgetHistory/budgetAppliesTo.dart';
import 'package:budget/widgets/exportExternalTools.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/homeScreenWidgetSettings.dart';
import 'package:budget/widgets/linkPickerSheet.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/selectCategory.dart';
import 'package:budget/widgets/selectCategoryImage.dart';
import 'package:budget/widgets/selectCurrencySheet.dart';

import 'helpers/large_data_harness.dart';

// The sheets with lists that grow with the user's data. A new one is one more entry here.

Future<ExternalAccount> _account(FinanceDatabase db) async =>
    (await db.externalAccountsDao.getAccounts()).firstWhere((a) => a.externalAccountPk == LargeData.externalAccountPk);

Future<ExternalTransaction> _bankRow(FinanceDatabase db, String pk) async =>
    (await db.externalAccountsDao.getTransaction(pk))!;

void main() {
  useLargeData();

  largeSheet(
    "Account picker",
    (context, db) =>
        openAccountPicker(context, () => AccountPicker(getSelected: (w) => w?.walletPk == "0", onSelect: (_) {})),
  );
  largeSheet("Select account", (context, db) => selectWalletPopup(context, allowEditWallet: true));
  largeSheet(
    "Select category",
    (context, db) => selectCategorySequence(
      context,
      selectedCategory: null,
      setSelectedCategory: null,
      selectedSubCategory: null,
      setSelectedSubCategory: null,
      selectedIncomeInitial: null,
    ),
  );
  largeSheet(
    "Select currency",
    (context, db) => openSelectCurrencySheet(context, selected: "ron", accountCurrency: "ron"),
  );
  largeSheet("Select budget", (context, db) => selectAddableBudgetPopup(context));
  largeSheet("Select goal", (context, db) => selectObjectivePopup(context, objectiveType: ObjectiveType.goal));
  largeSheet("Select loan", (context, db) => selectObjectivePopup(context, objectiveType: ObjectiveType.loan));
  largeSheet("Select transaction", (context, db) => selectTransactionPopup(context));
  largeSheet("Default budget of the widget", (context, db) => openDefaultBudgetPicker(context));
  largeSheet(
    "Pinned accounts",
    (context, _) => openBottomSheet(
      context,
      const EditHomePagePinnedWalletsPopup(homePageWidgetDisplay: HomePageWidgetDisplay.WalletSwitcher),
    ),
  );
  largeSheet(
    "Pinned budgets",
    (context, _) => openBottomSheet(context, const EditHomePagePinnedBudgetsPopup(showBudgetsTotalLabelSetting: false)),
  );
  largeSheet(
    "Pinned goals",
    (context, _) => openBottomSheet(
      context,
      const EditHomePagePinnedGoalsPopup(showGoalsTotalLabelSetting: false, objectiveType: ObjectiveType.goal),
    ),
  );
  largeSheet(
    "Accounts and period of net worth",
    (context, _) => openBottomSheet(
      context,
      PopupFramework(
        child: const WalletPickerPeriodCycle(
          allWalletsSettingKey: "netWorthAllWallets",
          cycleSettingsExtension: "NetWorth",
          homePageWidgetDisplay: HomePageWidgetDisplay.NetWorth,
        ),
      ),
    ),
  );
  largeSheet(
    "Transaction filters",
    (context, _) => openBottomSheet(
      context,
      PopupFramework(
        hasPadding: false,
        child: TransactionFiltersSelection(
          searchFilters: SearchFilters(),
          setSearchFilters: (_) {},
          clearSearchFilters: () {},
        ),
      ),
    ),
  );
  largeSheet(
    "Category icon",
    (context, _) => openBottomSheet(
      context,
      PopupFramework(
        child: SelectCategoryImage(setSelectedImage: (_) {}, setSelectedTitle: (_) {}, setSelectedEmoji: (_) {}),
      ),
    ),
  );
  largeSheet(
    "Categories of a budget",
    (context, _) => openBottomSheet(
      context,
      PopupFramework(
        child: SelectCategory(selectedCategories: const [], setSelectedCategories: (_) {}, popRoute: false),
      ),
    ),
  );
  largeSheet("Periods of a budget", (context, db) async {
    Budget budget = await db.getBudgetInstance("budget0");
    openBudgetPeriodList(
      context,
      title: "Periods",
      history: currentBudgetHistories.of(budget),
      selected: null,
      openLabel: "Beginning",
      onSelected: (_) {},
    );
  });
  largeSheet("Export for external tools", (context, db) async {
    ExternalToolsData data = await loadExternalToolsData(db);
    openBottomSheet(context, fullSnap: true, ExportExternalToolsSheet(data: data, onExport: (_, __, ___) async => false));
  });
  largeSheet("Link picker", (context, db) async => openLinkPicker(context, row: await db.getTransactionFromPk("t3")));
  largeSheet("Bank rows picker", (context, db) async {
    CashcavalEntryRef ref = const CashcavalEntryRef(transactionPk: "t9");
    pickBankRowsFor(context, ref, await _account(db), (await resolveEntry(db, ref))!);
  });
  largeSheet(
    "Entry picker",
    (context, db) async => pickCashcavalEntry(context, [await _bankRow(db, "e3")], await _account(db)),
  );
}
