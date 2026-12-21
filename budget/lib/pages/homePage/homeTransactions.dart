import 'package:budget/functions.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:flutter/material.dart';

// Lists every transaction of the last days that hold one, and of the next
// futureTransactionDaysHomePage days.
class HomeTransactions extends StatelessWidget {
  const HomeTransactions({super.key});
  @override
  Widget build(BuildContext context) {
    int numberOfFutureDays = appStateSettings["futureTransactionDaysHomePage"];
    return TransactionEntries(
      showNumberOfDaysUntilForFutureDates: true,
      renderType: TransactionEntriesRenderType.implicitlyAnimatedNonSlivers,
      showNoResults: false,
      DateTime.now().justDay(monthOffset: -1),
      DateTime.now().justDay(dayOffset: numberOfFutureDays),
      dateDividerColor: Colors.transparent,
      useHorizontalPaddingConstrained: false,
      pastDaysLimitToShow: 7,
      limitPerDay: 50,
      searchFilters: SearchFilters(),
      enableFutureTransactionsCollapse: false,
    );
  }
}
