import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/postingDelay.dart';
import 'package:budget/struct/external/reconcile.dart';

// The key of the clean slate that `checkInput` adds.
const String startKey = "start";

// A clean slate without a balance at the start of `day`, like the one an account is linked with.
BalanceRowInput startOn(DateTime day, {String key = startKey}) => BalanceRowInput(
      key: key,
      type: ExternalBalanceType.other,
      amount: 0,
      referenceDate: day,
      enteredByUser: true,
      cleanSlate: true,
    );

// The inputs of the balance check for an account that starts on the day `from`.
BalanceCheckInput checkInput({
  required ShownBalance shown,
  required DateTime from,
  int decimals = 2,
  bool card = false,
  List<BalanceRowInput> balances = const [],
  List<ExternalRowInput> externals = const [],
  List<CashcavalRowInput> cashcaval = const [],
  List<CompletePeriod> periods = const [],
  int postingDelay = defaultPostingDelay,
}) =>
    BalanceCheckInput(
      shown: shown,
      decimals: decimals,
      card: card,
      balances: [startOn(from), ...balances],
      externals: externals,
      cashcaval: cashcaval,
      periods: periods,
      postingDelay: postingDelay,
    );
