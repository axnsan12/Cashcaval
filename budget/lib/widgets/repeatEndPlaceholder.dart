import 'package:budget/database/tables.dart';
import 'package:budget/pages/objectivesListPage.dart'
    show getIsDifferenceOnlyLoan;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// Builds with the text that stands for the end of a repeating transaction without an end date: until
/// its goal or loan is reached, or forever. A loan that only tracks a balance has nothing to reach.
class RepeatEndPlaceholder extends StatelessWidget {
  const RepeatEndPlaceholder({
    required this.goalPk,
    required this.loanPk,
    required this.builder,
    super.key,
  });
  final String? goalPk;
  final String? loanPk;
  final Widget Function(String placeholder) builder;

  @override
  Widget build(BuildContext context) {
    if (loanPk == null) {
      return builder(
          goalPk == null ? "until-forever".tr() : "until-goal-reached".tr());
    }
    return StreamBuilder<Objective>(
      stream: database.getObjective(loanPk!),
      builder: (context, snapshot) {
        Objective? loan = snapshot.data;
        return builder(loan != null && getIsDifferenceOnlyLoan(loan)
            ? "until-forever".tr()
            : "until-loan-reached".tr());
      },
    );
  }
}
