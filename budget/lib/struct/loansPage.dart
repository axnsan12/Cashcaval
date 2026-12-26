import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/objectivesListPage.dart'
    show getIsDifferenceOnlyLoan;
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:drift/drift.dart';

/// The All / Lent / Borrowed toggle of the Loans page.
enum LoanFilter {
  all,
  lent,
  borrowed;

  /// Returns the filter for an `isCredit` page argument: true for lent, false
  /// for borrowed and null for all.
  static LoanFilter ofIsCredit(bool? isCredit) {
    if (isCredit == null) return LoanFilter.all;
    return isCredit ? LoanFilter.lent : LoanFilter.borrowed;
  }

  /// Returns true for lent, false for borrowed and null for all, the form the
  /// loan queries take.
  bool? get isCredit {
    switch (this) {
      case LoanFilter.all:
        return null;
      case LoanFilter.lent:
        return true;
      case LoanFilter.borrowed:
        return false;
    }
  }

  /// True when a long-term loan shows under this filter. Lent loans are the
  /// ones marked as income.
  bool includesLongTermLoan(Objective loan) {
    bool? credit = isCredit;
    return credit == null || loan.income == credit;
  }
}

/// The orders of the Long Term tab, picked in the Sort Loans sheet.
enum LoanSort {
  /// The order set on the Edit Loans page.
  defaultOrder,

  /// The loan's date, newest first.
  dateCreated,

  /// The loan's name from A to Z, ignoring case.
  title;

  /// The settings key of the sort, Cashew's name for it.
  static const String settingsKey = "creditDebtPageSortFiltersString";

  /// The name of the entry that holds the sort inside the settings value.
  static const String entryName = "loanSort";

  /// The translation key of the sort's label in the sheet.
  String get labelKey {
    switch (this) {
      case LoanSort.defaultOrder:
        return "sort-default";
      case LoanSort.dateCreated:
        return "sort-date-created";
      case LoanSort.title:
        return "sort-title";
    }
  }

  /// Returns the settings value. The default order is stored as null, like
  /// Cashew stores it; the others as a "loanSort:-:<name>:-:" entry, in the
  /// key and value pairs of Cashew's filter strings.
  String? encode() {
    if (this == LoanSort.defaultOrder) return null;
    return entryName + ":-:" + name + ":-:";
  }

  /// Reads a value written by [encode]. Returns [defaultOrder] for null and
  /// for any value without a known "loanSort" entry, such as one Cashew wrote.
  static LoanSort decode(Object? value) {
    if (value is! String) return LoanSort.defaultOrder;
    List<String> elements = value.split(":-:");
    for (int i = 0; i + 1 < elements.length; i += 2) {
      if (elements[i] != entryName) continue;
      for (LoanSort sort in LoanSort.values) {
        if (sort.name == elements[i + 1]) return sort;
      }
    }
    return LoanSort.defaultOrder;
  }

  /// Reads the Loans page's sort from [settings], which defaults to
  /// [appStateSettings].
  static LoanSort ofLoansPage([Map<String, dynamic>? settings]) {
    return decode((settings ?? appStateSettings)[settingsKey]);
  }
}

/// Returns [search] without surrounding spaces, or null when nothing is left.
String? loanSearchQuery(String? search) {
  String? query = search?.trim();
  if (query == null || query == "") return null;
  return query;
}

/// Returns the long-term loans the Loans page lists: those that match
/// [filter] and contain [search] in their name, in [sort]
/// order. Loans that tie keep the Edit Loans order.
List<Objective> arrangeLongTermLoans(
  List<Objective> loans, {
  LoanFilter filter = LoanFilter.all,
  String? search,
  LoanSort sort = LoanSort.defaultOrder,
}) {
  SearchQuery query = SearchQuery(search ?? "");
  List<Objective> result = [
    for (Objective loan in loans)
      if (filter.includesLongTermLoan(loan) && query.matches(loan.name))
        loan
  ];
  int byOrder(Objective a, Objective b) {
    int order = a.order.compareTo(b.order);
    if (order != 0) return order;
    return a.objectivePk.compareTo(b.objectivePk);
  }

  result.sort((Objective a, Objective b) {
    int compared = 0;
    switch (sort) {
      case LoanSort.defaultOrder:
        break;
      case LoanSort.dateCreated:
        compared = b.dateCreated.compareTo(a.dateCreated);
        break;
      case LoanSort.title:
        compared = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        break;
    }
    if (compared != 0) return compared;
    return byOrder(a, b);
  });
  return result;
}

/// Returns what [loans] add to the Loans page total before any of their
/// transactions, in the primary currency. A borrowed loan's amount counts as
/// owed (positive) and a lent loan's as owed to the user (negative).
/// Difference-only loans have no amount, and loans on an account missing from
/// [allWallets] are left out.
double longTermLoansPrincipal(List<Objective> loans, AllWallets allWallets) {
  double total = 0;
  for (Objective loan in loans) {
    if (getIsDifferenceOnlyLoan(loan)) continue;
    TransactionWallet? wallet = allWallets.indexedByPk[loan.walletFk];
    if (wallet == null) continue;
    total += loan.amount.abs() *
        (loan.income ? -1 : 1) *
        amountRatioToPrimaryCurrency(allWallets, wallet.currency);
  }
  return total;
}

/// Returns the translation key of the label above the Loans page total: "you
/// owe" above a positive total, "you are owed" above a negative one and none
/// above zero.
String? loansTotalLabelKey(double total) {
  if (total.abs() < 0.000001) return null;
  return total > 0 ? "you-owe" : "you-are-owed";
}

/// Returns a stream that follows the stream [mapper] builds from the latest
/// event of [source]. A new event cancels the stream built from the one
/// before. Each listener gets its own subscription to [source], so the
/// stream can be listened to again after a widget remounts.
Stream<T> switchToLatest<S, T>(
    Stream<S> source, Stream<T> Function(S event) mapper) {
  return Stream<T>.multi((MultiStreamController<T> controller) {
    StreamSubscription<T>? innerSubscription;
    StreamSubscription<S> sourceSubscription = source.listen(
      (S event) {
        innerSubscription?.cancel();
        innerSubscription =
            mapper(event).listen(controller.add, onError: controller.addError);
      },
      onError: controller.addError,
    );
    controller.onPause = () {
      sourceSubscription.pause();
      innerSubscription?.pause();
    };
    controller.onResume = () {
      sourceSubscription.resume();
      innerSubscription?.resume();
    };
    controller.onCancel = () async {
      await innerSubscription?.cancel();
      await sourceSubscription.cancel();
    };
  });
}

extension LoansPageQueries on FinanceDatabase {
  /// Watches the total and the transaction count the Loans page shows above
  /// both tabs. It covers one-time and long-term loans alike, so it does not
  /// depend on the tab. [filter] and [search] narrow it the way they narrow
  /// the two lists: one-time loans through their transactions, long-term
  /// loans through their names. Archived long-term loans are left out.
  Stream<TotalWithCount> watchLoansPageTotal({
    required AllWallets allWallets,
    LoanFilter filter = LoanFilter.all,
    String? search,
  }) {
    return switchToLatest(
      watchAllObjectives(
        objectiveType: ObjectiveType.loan,
        hideArchived: true,
      ),
      (List<Objective> allLoans) {
        List<Objective> loans =
            arrangeLongTermLoans(allLoans, filter: filter, search: search);
        double principal = longTermLoansPrincipal(loans, allWallets);
        return watchLoanTransactionsTotal(
          allWallets: allWallets,
          filter: filter,
          search: search,
          longTermLoanPks: [for (Objective loan in loans) loan.objectivePk],
        ).map((TotalWithCount transactionsTotal) => TotalWithCount(
              total: transactionsTotal.total + principal,
              count: transactionsTotal.count,
            ));
      },
    );
  }

  /// Watches the sum and count of the paid transactions behind the Loans page
  /// total, in the primary currency: one-time loans that match [filter] and
  /// [search], and every transaction of the long-term loans in
  /// [longTermLoanPks]. Transactions on an account missing from [allWallets]
  /// are left out. A payment in the currency of its long-term loan counts what
  /// was paid, so the loan settles at the amount that is owed.
  Stream<TotalWithCount> watchLoanTransactionsTotal({
    required AllWallets allWallets,
    required LoanFilter filter,
    required String? search,
    required List<String> longTermLoanPks,
  }) {
    // The currency that a row counts in when it isn't its account's.
    final Expression<String> countedCurrency = CustomExpression<String>(
      "CASE WHEN transactions.original_amount IS NOT NULL AND transactions.original_currency = "
      "(SELECT w.currency FROM objectives o JOIN wallets w ON w.wallet_pk = o.wallet_fk "
      "WHERE o.objective_pk = transactions.objective_loan_fk) THEN transactions.original_currency END",
      watchedTables: [objectives, wallets],
    );
    final Expression<double> totalAmt = CaseWhenExpression<double>(
      cases: [CaseWhen(countedCurrency.isNotNull(), then: transactions.originalAmount)],
      orElse: transactions.amount,
    ).sum();
    final totalCount = transactions.transactionPk.count();
    final $CategoriesTable subCategories = alias(categories, 'subCategories');
    Expression<bool> oneTimeType;
    switch (filter) {
      case LoanFilter.all:
        oneTimeType =
            transactions.type.equals(TransactionSpecialType.credit.index) |
                transactions.type.equals(TransactionSpecialType.debt.index);
        break;
      case LoanFilter.lent:
        oneTimeType =
            transactions.type.equals(TransactionSpecialType.credit.index);
        break;
      case LoanFilter.borrowed:
        oneTimeType =
            transactions.type.equals(TransactionSpecialType.debt.index);
        break;
    }
    Expression<bool> oneTime = transactions.objectiveLoanFk.isNull() &
        oneTimeType &
        onlyShowTransactionBasedOnSearchQuery(
          transactions,
          loanSearchQuery(search),
          withCategories: true,
          joinedWithSubcategoriesTable: subCategories,
          joinedWithObjectiveLoans: null,
        );
    Expression<bool> longTerm = longTermLoanPks.isEmpty
        ? const Constant(false)
        : transactions.objectiveLoanFk.isIn(longTermLoanPks);
    final query = selectOnly(transactions)
      ..addColumns([transactions.walletFk, countedCurrency, totalAmt, totalCount])
      ..join([
        innerJoin(categories,
            categories.categoryPk.equalsExp(transactions.categoryFk)),
        leftOuterJoin(subCategories,
            subCategories.categoryPk.equalsExp(transactions.subCategoryFk)),
      ])
      ..where(transactions.paid.equals(true) & (oneTime | longTerm))
      ..groupBy([transactions.walletFk, countedCurrency]);
    return query.watch().map((List<TypedResult> rows) {
      double total = 0;
      int count = 0;
      for (TypedResult row in rows) {
        TransactionWallet? wallet =
            allWallets.indexedByPk[row.read(transactions.walletFk)];
        if (wallet == null) continue;
        total += (row.read(totalAmt) ?? 0) *
            amountRatioToPrimaryCurrency(
                allWallets, row.read(countedCurrency) ?? wallet.currency);
        count += row.read(totalCount) ?? 0;
      }
      return TotalWithCount(total: total, count: count);
    });
  }
}
