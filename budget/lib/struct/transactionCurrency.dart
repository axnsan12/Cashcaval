import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeCurrency.dart' show repairedItemsCurrency;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/external/settlement.dart' show takeAllStatementOriginals;
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:drift/drift.dart';

// Transactions in another currency (docs/features/transaction-currency.md).
//
// A transaction can hold two amounts: the original amount, which was paid in another currency, and `amount`, which
// the account pays in its own. Every balance and total reads `amount`. It is an estimate until the user types what
// the account was charged or the bank reports it.
//
// This file is the one writer of originalAmount, originalCurrency and amountSource, and of the rate columns of a
// transaction that has them. It keeps these rules:
// 1. The three columns are all null or all set, and the original currency is never the account's.
// 2. The two amounts have the same sign.
// 3. The fixed rate is in the original currency: 1 unit of the account's currency is worth originalAmount / amount units
//    of it, unrounded. With a rate that the user typed, it is 1 / that rate. Its origin is `user`, or `statement` when a
//    bank row gave an ordinary payment its original amount, which then goes with the link (withStatementOriginal).

// Whether an account amount from `source` is an estimate. The bank's amount replaces an estimate by itself, and
// screens mark one with "≈".
bool isEstimateSource(AccountAmountSource? source) => switch (source) {
      AccountAmountSource.dayRate ||
      AccountAmountSource.userRate ||
      AccountAmountSource.bankPending =>
        true,
      AccountAmountSource.userAmount || AccountAmountSource.bankBooked || null => false,
    };

// Whether the account amount is what the bank reported.
bool isBankSource(AccountAmountSource? source) =>
    source == AccountAmountSource.bankPending || source == AccountAmountSource.bankBooked;

// Whether a transaction's `amount` is an estimate.
bool hasEstimatedAmount(Transaction transaction) =>
    transaction.originalAmount != null && isEstimateSource(transaction.amountSource);

// Rounds an amount half away from zero. The nudge of a ten-millionth of the last decimal keeps a half that binary
// numbers store as slightly less, such as 1.005, a half.
double roundAmount(double value, int decimals) {
  num factor = pow(10, decimals);
  double scaled = value * factor;
  return (scaled + scaled.sign * 1e-7).round() / factor;
}

// The two amounts of a payment in another currency, and what the account's one comes from. Immutable: every edit
// of §5.1 returns a new value.
class TransactionCurrency {
  const TransactionCurrency({
    required this.originalAmount,
    required this.originalCurrency,
    required this.accountAmount,
    required this.source,
    required this.rate,
    this.decimals = 2,
  });

  // Signed, in originalCurrency.
  final double originalAmount;
  // Lower-case code.
  final String originalCurrency;
  // Signed like originalAmount, in the account's currency, rounded to its decimals.
  final double accountAmount;
  final AccountAmountSource source;
  // Units of the account's currency for one unit of the original currency, unrounded.
  final double rate;
  // The decimals of the account.
  final int decimals;

  // A payment whose account amount is worked out from a rate.
  factory TransactionCurrency.atRate({
    required double originalAmount,
    required String originalCurrency,
    required double rate,
    AccountAmountSource source = AccountAmountSource.dayRate,
    int decimals = 2,
  }) =>
      TransactionCurrency(
        originalAmount: originalAmount,
        originalCurrency: originalCurrency.toLowerCase(),
        accountAmount: roundAmount(originalAmount * rate, decimals),
        source: source,
        rate: rate,
        decimals: decimals,
      );

  // A payment whose account amount is known, so the rate follows from the two amounts. The account amount takes the
  // sign of the original one.
  factory TransactionCurrency.withAmounts({
    required double originalAmount,
    required String originalCurrency,
    required double accountAmount,
    required AccountAmountSource source,
    int decimals = 2,
  }) {
    double account = originalAmount.isNegative ? -accountAmount.abs() : accountAmount.abs();
    return TransactionCurrency(
      originalAmount: originalAmount,
      originalCurrency: originalCurrency.toLowerCase(),
      accountAmount: account,
      source: source,
      rate: originalAmount == 0 ? 0 : account / originalAmount,
      decimals: decimals,
    );
  }

  bool get isEstimate => isEstimateSource(source);

  // The same payment from an account with `decimals`.
  TransactionCurrency withDecimals(int decimals) => decimals == this.decimals
      ? this
      : TransactionCurrency(
          originalAmount: originalAmount,
          originalCurrency: originalCurrency,
          accountAmount: roundAmount(accountAmount, decimals),
          source: source,
          rate: rate,
          decimals: decimals,
        );

  // What the rate columns of the transaction hold: units of the original currency for one unit of the account's.
  // Null while either amount is zero.
  double? get fixedRate => rate == 0 || !rate.isFinite ? null : 1 / rate;

  // Whether the account amount can't be worked out yet, because no rate is known. The user then types a rate or what
  // the account was charged.
  bool get needsRate => rate == 0 && originalAmount != 0;

  // The user typed another original amount. An estimate follows it at its rate, and a final amount stays.
  TransactionCurrency withOriginalAmount(double amount) => isEstimate
      ? TransactionCurrency.atRate(
          originalAmount: amount,
          originalCurrency: originalCurrency,
          rate: rate,
          source: source,
          decimals: decimals,
        )
      : TransactionCurrency.withAmounts(
          originalAmount: amount,
          originalCurrency: originalCurrency,
          accountAmount: accountAmount,
          source: source,
          decimals: decimals,
        );

  // Another part of the same payment, at its rate. `accountAmount` is worked out also when it is final.
  TransactionCurrency scaledTo(double amount) => TransactionCurrency(
        originalAmount: amount,
        originalCurrency: originalCurrency,
        accountAmount: roundAmount(amount * rate, decimals),
        source: source,
        rate: rate,
        decimals: decimals,
      );

  // The user picked another currency for the same number. A final amount stays, and an estimate starts again at
  // `dayRate`, the new currency's rate of the day.
  TransactionCurrency withCurrency(String currency, double dayRate) => isEstimate
      ? TransactionCurrency.atRate(
          originalAmount: originalAmount,
          originalCurrency: currency,
          rate: dayRate,
          decimals: decimals,
        )
      : TransactionCurrency.withAmounts(
          originalAmount: originalAmount,
          originalCurrency: currency,
          accountAmount: accountAmount,
          source: source,
          decimals: decimals,
        );

  // The user typed a rate.
  TransactionCurrency withTypedRate(double typed) => TransactionCurrency.atRate(
        originalAmount: originalAmount,
        originalCurrency: originalCurrency,
        rate: typed,
        source: AccountAmountSource.userRate,
        decimals: decimals,
      );

  // The user typed what the account was charged, or the bank reported it.
  TransactionCurrency withAccountAmount(
    double amount, {
    AccountAmountSource source = AccountAmountSource.userAmount,
  }) =>
      TransactionCurrency.withAmounts(
        originalAmount: originalAmount,
        originalCurrency: originalCurrency,
        accountAmount: amount,
        source: source,
        decimals: decimals,
      );

  // Goes back to the rate of a day.
  TransactionCurrency atDayRate(double dayRate) => TransactionCurrency.atRate(
        originalAmount: originalAmount,
        originalCurrency: originalCurrency,
        rate: dayRate,
        decimals: decimals,
      );

  // The payment moved to a day whose rate is `dayRate`. Only an amount at the rate of its day follows.
  TransactionCurrency onDayWithRate(double dayRate) =>
      source == AccountAmountSource.dayRate ? atDayRate(dayRate) : this;

  // The same payment without a sign, as a page shows it that knows whether it is an expense.
  TransactionCurrency get unsigned => originalAmount < 0 || accountAmount < 0 ? negated : this;

  // The other sign: an expense that becomes income, or back.
  TransactionCurrency get negated => TransactionCurrency(
        originalAmount: -originalAmount,
        originalCurrency: originalCurrency,
        accountAmount: -accountAmount,
        source: source,
        rate: rate,
        decimals: decimals,
      );

  @override
  bool operator ==(Object other) =>
      other is TransactionCurrency &&
      other.originalAmount == originalAmount &&
      other.originalCurrency == originalCurrency &&
      other.accountAmount == accountAmount &&
      other.source == source &&
      other.rate == rate &&
      other.decimals == decimals;

  @override
  int get hashCode =>
      Object.hash(originalAmount, originalCurrency, accountAmount, source, rate, decimals);

  @override
  String toString() =>
      "$originalAmount $originalCurrency = $accountAmount (${source.name}, rate $rate)";
}

// Returns how many units of the account's currency one unit of `currency` was worth on the day of `date`, custom
// rates included. The setting that converts totals at the rate of their day has no say in it. Null when no rate is
// known for either currency: an amount is never taken 1:1.
double? accountRateOn(
  DateTime date, {
  required String currency,
  required String accountCurrency,
  DatedRates? rates,
}) {
  DatedRates dated = rates ?? currentDatedRates;
  if (!dated.knows(currency) || !dated.knows(accountCurrency)) return null;
  double rate = dated.rateOn(dayOf(date), currency, accountCurrency);
  return rate > 0 && rate.isFinite ? rate : null;
}

// Returns the two amounts of a transaction, or null for one in its account's currency.
TransactionCurrency? currencyOfTransaction(Transaction t, {int decimals = 2}) {
  if (t.originalAmount == null || t.originalCurrency == null || t.amountSource == null) return null;
  double? fixed = t.exchangeRate;
  return TransactionCurrency(
    originalAmount: t.originalAmount!,
    originalCurrency: t.originalCurrency!,
    accountAmount: t.amount,
    source: t.amountSource!,
    rate: fixed != null && fixed != 0
        ? 1 / fixed
        : (t.originalAmount == 0 ? 0 : t.amount / t.originalAmount!),
    decimals: decimals,
  );
}

// Whether the original amount that `t` has from a statement is still the statement's with the two amounts of `currency`:
// nothing changed, or the bank corrected what it booked.
bool _staysFromStatement(Transaction t, TransactionCurrency currency) =>
    t.exchangeRateOrigin == FixedRateOrigin.statement &&
    t.exchangeRateCurrency == currency.originalCurrency &&
    !currency.isEstimate &&
    currency.fixedRate != null &&
    (sameRate(t.exchangeRate ?? 0, currency.fixedRate!) ||
        (isBankSource(currency.source) && t.originalAmount?.abs() == currency.originalAmount.abs()));

// Returns the transaction with the two amounts of `currency`, and the rate columns that follow from them. The
// account's amount becomes `amount`.
Transaction withTransactionCurrency(Transaction t, TransactionCurrency currency) => t.copyWith(
      amount: currency.accountAmount,
      income: currency.accountAmount == 0 ? t.income : currency.accountAmount > 0,
      originalAmount: Value(currency.originalAmount),
      originalCurrency: Value(currency.originalCurrency),
      amountSource: Value(currency.source),
      exchangeRate: Value(currency.fixedRate),
      exchangeRateCurrency:
          Value(currency.fixedRate == null ? null : currency.originalCurrency),
      exchangeRateOrigin:
          Value(_staysFromStatement(t, currency) ? FixedRateOrigin.statement : FixedRateOrigin.user),
    );

// Whether `t` is an ordinary payment whose original amount in `currency` a statement gives. The others keep the rate alone:
// - an item of a composite, which the user typed in the account's currency;
// - a side of a transfer, which has its currencies already;
// - what counts toward a goal or a loan in `currency`. It counts an original amount in its own currency in place of the
//   account's, so a link would change how far it is.
Future<bool> takesStatementOriginal(FinanceDatabase db, Transaction t, String currency) async {
  if (t.compositeFk != null || t.categoryFk == "0") return false;
  for (String? pk in [t.objectiveFk, t.objectiveLoanFk]) {
    Objective? objective = pk == null ? null : await db.getObjectiveInstanceOrNull(pk);
    if (objective == null) continue;
    if ((await db.getWalletInstanceOrNull(objective.walletFk))?.currency == currency) return false;
  }
  return true;
}

// Returns an ordinary payment with the original amount that a statement says for it. What its account pays stays as it
// is, as booked by the bank or, when that is another amount than `booked`, as typed by the user.
Transaction withStatementOriginal(
  Transaction t, {
  required double original,
  required String currency,
  required double booked,
}) {
  TransactionCurrency payment = TransactionCurrency.withAmounts(
    originalAmount: t.amount.isNegative ? -original.abs() : original.abs(),
    originalCurrency: currency,
    accountAmount: t.amount,
    source: (t.amount - booked).abs() < 0.005 ? AccountAmountSource.bankBooked : AccountAmountSource.userAmount,
  );
  // The quotient of the two amounts, to the last digit as applyStatementRate works it out. A device on 7.6.2 compares its
  // own one with it, and would write another one again.
  return withTransactionCurrency(t, payment).copyWith(
    exchangeRate: Value(payment.originalAmount / t.amount),
    exchangeRateOrigin: const Value(FixedRateOrigin.statement),
  );
}

// SharedPreferences flag, outside the settings: this device ran convertStatementRates for the payments that it had.
const String statementRatesConvertedPreference = "statementRatesConverted";

// Gives the ordinary payments that have only the rate of a statement their original amount: the one that their bank rows
// name, and for a payment without them the one that lists show (shownOriginalAmount). Cashcaval up to 7.6.2 stored no
// more than that rate. Returns whether it changed anything. The rows keep their modification time and what the account
// paid. All of it is one database transaction, so one that is cut off starts over.
Future<bool> convertStatementRates(FinanceDatabase db) => db.transaction(() async {
      Future<List<Transaction>> withRateAlone() => (db.select(db.transactions)
            ..where((t) =>
                t.exchangeRateOrigin.equalsValue(FixedRateOrigin.statement) &
                t.originalAmount.isNull() &
                t.exchangeRate.isNotNull() &
                t.compositeFk.isNull() &
                t.categoryFk.equals("0").not()))
          .get();
      if ((await withRateAlone()).isEmpty) return false;
      bool linked = await takeAllStatementOriginals(db);
      List<Transaction> rows = await withRateAlone();
      Map<String, String?> currencies = {
        for (TransactionWallet w in await db.select(db.wallets).get()) w.walletPk: w.currency,
      };
      bool changed = linked;
      for (Transaction t in rows) {
        var original = shownOriginalAmount(t, accountCurrency: currencies[t.walletFk]);
        if (original == null || original.amount == 0 || !await takesStatementOriginal(db, t, original.currency)) continue;
        // The rate is that of the booked amount, so the original amount of another one isn't a whole cent.
        bool booked = (t.amount * t.exchangeRate! - original.amount).abs() < 1e-6;
        await db.update(db.transactions).replace(withStatementOriginal(t,
            original: original.amount,
            currency: original.currency,
            booked: booked ? t.amount : 0));
        changed = true;
      }
      return changed;
    });

// Returns the transaction in its account's currency, with `amount`, or the amount that it has. The rate came from the
// original amount, so it goes too.
Transaction withoutTransactionCurrency(Transaction t, {double? amount}) =>
    t.originalAmount == null && t.originalCurrency == null && t.amountSource == null
        ? (amount == null ? t : t.copyWith(amount: amount))
        : t.copyWith(
            amount: amount ?? t.amount,
            originalAmount: const Value(null),
            originalCurrency: const Value(null),
            amountSource: const Value(null),
            exchangeRate: const Value(null),
            exchangeRateCurrency: const Value(null),
            exchangeRateOrigin: const Value(null),
          );

// Returns a payment in another currency at the rate of its date (§5.1). A payment whose date changed follows it only
// while it is at the rate of its day. A copy, such as a duplicate or the next occurrence, always starts there: a typed
// rate and an amount that the account was charged belong to the payment that was copied. Without a known rate, the
// amounts stay as they are.
Transaction atRateOfItsDay(
  Transaction t, {
  required TransactionWallet? account,
  required bool copied,
  DatedRates? rates,
}) {
  TransactionCurrency? currency = currencyOfTransaction(t, decimals: account?.decimals ?? 2);
  if (currency == null || account?.currency == null) return t;
  double? rate = accountRateOn(t.dateCreated,
      currency: currency.originalCurrency, accountCurrency: account!.currency!, rates: rates);
  if (rate == null) return t;
  TransactionCurrency moved = copied ? currency.atDayRate(rate) : currency.onDayWithRate(rate);
  return moved == currency ? t : withTransactionCurrency(t, moved);
}

// Returns the transaction with `amount` as what its account pays, signed like the transaction. For a payment in
// another currency it is an amount that the user typed.
Transaction withPaidAmount(Transaction t, double amount, {int decimals = 2}) {
  TransactionCurrency? currency = currencyOfTransaction(t, decimals: decimals);
  return currency == null
      ? t.copyWith(amount: amount)
      : withTransactionCurrency(t, currency.withAccountAmount(amount));
}

// Returns the transaction as it reads in an account in another currency, by the rules of §5.1: at the rate of its day,
// or, in an account in the original currency, as an ordinary transaction of the original amount. Returns null when
// no rate is known.
Transaction? movedToAccountCurrency(
  Transaction t, {
  required String accountCurrency,
  required int decimals,
  DatedRates? rates,
}) {
  TransactionCurrency? currency = currencyOfTransaction(t, decimals: decimals);
  if (currency == null) return t;
  if (currency.originalCurrency == accountCurrency) {
    return withoutTransactionCurrency(t, amount: currency.originalAmount);
  }
  double? rate = accountRateOn(t.dateCreated,
      currency: currency.originalCurrency, accountCurrency: accountCurrency, rates: rates);
  return rate == null ? null : withTransactionCurrency(t, currency.atDayRate(rate));
}

// The original amount that a row shows below the account's: the stored one, or what the statement's rate of a receipt or
// a transfer in its account's currency says that was paid. Null when neither is known.
({double amount, String currency})? shownOriginalAmount(Transaction t, {required String? accountCurrency}) {
  if (t.originalAmount != null && t.originalCurrency != null) {
    return (amount: t.originalAmount!, currency: t.originalCurrency!);
  }
  if (t.exchangeRateOrigin == FixedRateOrigin.statement &&
      t.exchangeRate != null &&
      t.exchangeRateCurrency != null &&
      t.exchangeRateCurrency != accountCurrency) {
    return (amount: roundAmount(t.amount * t.exchangeRate!, 2), currency: t.exchangeRateCurrency!);
  }
  return null;
}

// Whether `amount` is `exact` rounded to the account's decimals or to fewer. The account may have had fewer when the
// amount was worked out. `units` is how far off rounding may be, in units of the last decimal.
bool isRounded(double amount, double exact, {required int decimals, required double units}) {
  bool within(int places) {
    double unit = 1 / pow(10, places);
    return (amount - exact).abs() <= unit * (units + 1e-4);
  }

  if (within(decimals)) return true;
  for (int places = decimals - 1; places >= 0; places--) {
    if ((amount - roundAmount(amount, places)).abs() < 1e-9 && within(places)) return true;
  }
  return false;
}

// Returns the transaction with its columns in agreement, or the same one when they agree already. A device on an older
// version, a file or other code may have changed some of them alone:
// - without all three columns, with an original currency that the account has or with a rate in another currency, it
//   becomes a transaction in its account's currency and keeps its amount;
// - with an amount that doesn't fit the rate, the amount counts as typed by the user, and the rate follows it.
// The items of a composite share a rate, so they go through repairedItemsCurrency instead.
Transaction repairedTransactionCurrency(
  Transaction t, {
  required String? accountCurrency,
  required int decimals,
}) {
  if (t.originalAmount == null && t.originalCurrency == null && t.amountSource == null) return t;
  TransactionCurrency? currency = currencyOfTransaction(t, decimals: decimals);
  bool fits = currency != null &&
      currency.originalCurrency != accountCurrency &&
      (t.exchangeRate == null || t.exchangeRateCurrency == currency.originalCurrency);
  if (!fits) {
    // A rate in a currency that isn't the original one is a choice of its own.
    return t.copyWith(
      originalAmount: const Value(null),
      originalCurrency: const Value(null),
      amountSource: const Value(null),
      exchangeRate: Value(t.exchangeRateCurrency == t.originalCurrency ? null : t.exchangeRate),
      exchangeRateCurrency:
          Value(t.exchangeRateCurrency == t.originalCurrency ? null : t.exchangeRateCurrency),
      exchangeRateOrigin:
          Value(t.exchangeRateCurrency == t.originalCurrency ? null : t.exchangeRateOrigin),
    );
  }
  if (t.amount == 0 || currency.originalAmount == 0) return t;
  bool sameSign = t.amount.isNegative == currency.originalAmount.isNegative;
  double exact = (currency.originalAmount * currency.rate).abs();
  bool agrees = t.exchangeRate != null &&
      isRounded(t.amount.abs(), exact, decimals: decimals, units: 0.5);
  if (sameSign && agrees && t.exchangeRateOrigin != null) return t;
  double original =
      t.amount.isNegative ? -currency.originalAmount.abs() : currency.originalAmount.abs();
  return withTransactionCurrency(
    t,
    agrees
        ? TransactionCurrency(
            originalAmount: original,
            originalCurrency: currency.originalCurrency,
            accountAmount: t.amount,
            source: currency.source,
            rate: currency.rate,
            decimals: decimals,
          )
        : TransactionCurrency.withAmounts(
            originalAmount: original,
            originalCurrency: currency.originalCurrency,
            accountAmount: t.amount,
            source: AccountAmountSource.userAmount,
            decimals: decimals,
          ),
  );
}

// Restores the rules above after a sync merge or a restored backup, which can also bring payments that have only the rate
// of a statement. Returns whether it changed anything. The rows keep
// their modification time, because every device makes these changes by itself.
Future<bool> repairTransactionCurrencies(FinanceDatabase db) async {
  bool changed = await convertStatementRates(db);
  await db.transaction(() async {
    List<Transaction> rows = await (db.select(db.transactions)
          ..where((t) =>
              t.originalAmount.isNotNull() |
              t.originalCurrency.isNotNull() |
              t.amountSource.isNotNull()))
        .get();
    if (rows.isEmpty) return;
    Map<String, TransactionWallet> wallets = {
      for (TransactionWallet w in await db.select(db.wallets).get()) w.walletPk: w,
    };
    Future<void> write(Transaction t, Transaction fixed) async {
      if (fixed == t) return;
      changed = true;
      await db.update(db.transactions).replace(fixed);
    }

    for (Transaction t in rows) {
      if (t.compositeFk != null) continue;
      TransactionWallet? wallet = wallets[t.walletFk];
      await write(
          t,
          repairedTransactionCurrency(t,
              accountCurrency: wallet?.currency, decimals: wallet?.decimals ?? 2));
    }
    for (String composite in {for (Transaction t in rows) ?t.compositeFk}) {
      List<Transaction> items = await (db.select(db.transactions)
            ..where((t) => t.compositeFk.equals(composite))
            ..orderBy([
              (t) => OrderingTerm.asc(t.compositeOrder),
              (t) => OrderingTerm.asc(t.transactionPk),
            ]))
          .get();
      TransactionWallet? wallet = wallets[items.first.walletFk];
      List<Transaction> fixed = repairedItemsCurrency(items,
          accountCurrency: wallet?.currency, decimals: wallet?.decimals ?? 2);
      for (int i = 0; i < items.length; i++) {
        await write(items[i], fixed[i]);
      }
    }
  });
  return changed;
}

// Returns the currencies of the payments in another currency since `since`, the last used first.
Future<List<String>> recentOriginalCurrencies(FinanceDatabase db, {required DateTime since, int limit = 3}) async {
  Expression<DateTime> last = db.transactions.dateCreated.max();
  List<TypedResult> rows = await (db.selectOnly(db.transactions)
        ..addColumns([db.transactions.originalCurrency, last])
        ..where(db.transactions.originalCurrency.isNotNull() &
            db.transactions.dateCreated.isBiggerOrEqualValue(since))
        ..groupBy([db.transactions.originalCurrency])
        ..orderBy([OrderingTerm.desc(last)])
        ..limit(limit))
      .get();
  return [for (TypedResult row in rows) row.read(db.transactions.originalCurrency)!];
}

// Writes the two amounts of a stored transaction for the app, as when the bank's amount arrives. The row keeps its
// modification time, so a change that the user made on another device wins over this one (rowVersions.dart).
Future<void> setTransactionCurrency(
  FinanceDatabase db,
  Transaction transaction,
  TransactionCurrency currency,
) =>
    db.update(db.transactions).replace(withTransactionCurrency(transaction, currency));

// Cashcaval's CSV columns for the original amount, after the columns of the fixed rate.
const String csvOriginalAmount = "original amount";
const String csvOriginalCurrency = "original currency";
const String csvAmountSource = "amount source";

// Returns a transaction's columns for Cashcaval's CSV export, empty for one in its account's currency.
Map<String, String> transactionCurrencyCsvValues(Transaction t) => {
      csvOriginalAmount: t.originalAmount?.toString() ?? "",
      csvOriginalCurrency: (t.originalCurrency ?? "").toUpperCase(),
      csvAmountSource: t.amountSource?.name ?? "",
    };

// Reads a row's columns, found by their header names. Gives nulls unless all three hold a value that Cashcaval knows.
({double? amount, String? currency, AccountAmountSource? source}) transactionCurrencyFromCsv(
  List<String> headers,
  List<String> row,
) {
  String cell(String name) {
    int index = headers.indexWhere((h) => h.trim().toLowerCase() == name);
    return index < 0 || index >= row.length ? "" : row[index].trim();
  }

  double? amount = double.tryParse(cell(csvOriginalAmount));
  String currency = cell(csvOriginalCurrency).toLowerCase();
  AccountAmountSource? source = AccountAmountSource.values.asNameMap()[cell(csvAmountSource)];
  if (amount == null || currency == "" || source == null) {
    return (amount: null, currency: null, source: null);
  }
  return (amount: amount, currency: currency, source: source);
}
