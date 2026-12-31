import 'dart:async';
import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, balanceCorrectionCategoryPk, purchaseNamesOfLegs;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/cashcavalLines.dart';
import 'package:budget/struct/external/completeDays.dart';
import 'package:budget/struct/external/entryNet.dart' show linkedParts;
import 'package:budget/struct/external/datedAmounts.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/decisions.dart' show markedVoid;
import 'package:budget/struct/external/editedValues.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matching.dart' show markPaidDays;
import 'package:budget/struct/external/matchingDays.dart';
import 'package:budget/struct/external/merge.dart' show softAmountTolerance;
import 'package:budget/struct/external/postingDelay.dart';
import 'package:budget/struct/external/replacement.dart' show ListingImport, followOneAnother;
import 'package:budget/struct/external/slateKeys.dart';
import 'package:drift/drift.dart';

// Balance reconciliation of an external account (docs/features/external-accounts.md §7.5): the shown
// values and their offsets, the check that compares the bank's balance with Cashcaval's, and the
// statement checkpoints. The core works on plain inputs and never reads the database; the loader at
// the end of the file builds those inputs from synced rows.

// The most candidates the explanation search looks at: the ones nearest to the compared moment.
const int balanceCandidateLimit = 150;

// The largest set of candidates an explanation holds.
const int balanceExplanationSize = 4;

// How many sets of the same size the search collects before it stops looking for more.
const int balanceExplanationSetLimit = 12;
// The most same-size explanations the check lists. With more, so many combinations fit that none
// of them says anything, and the check reports no small explanation.
const int balanceListedExplanations = 3;

// How recent the unlinked rows of a timing result are.
const Duration balanceRecentWindow = Duration(days: 2);

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

// Returns the last moment of `d`'s day: a balance of a whole day is true then.
DateTime endOfDay(DateTime d) =>
    DateTime(d.year, d.month, d.day + 1).subtract(const Duration(milliseconds: 1));

DateTime _addDays(DateTime day, int days) => DateTime(day.year, day.month, day.day + days);

DateTime dayOfTime(DateTime d) => _day(d);
DateTime addDays(DateTime day, int days) => _addDays(day, days);

// The number of a calendar day. Two of them differ by the days in between, also over a change of the
// clocks.
int dayNumber(DateTime d) =>
    DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;

// Whether a balance of `type` holds a whole day: a booked closing or a statement's closing.
bool isDayBalance(ExternalBalanceType type) =>
    type == ExternalBalanceType.closingBooked || type == ExternalBalanceType.statementClosing;

// The bit of `type` in ExternalAccounts.offsetAppliesTo.
int balanceTypeBit(ExternalBalanceType type) => 1 << type.index;

// The types a card's offset applies to once it is linked: readings, app scans, notifications and the bank
// connection's available balance, whose bit can also stand for its other balances (ShownBalance.isShown).
final int cardOffsetAppliesTo = balanceTypeBit(ExternalBalanceType.reading) |
    balanceTypeBit(ExternalBalanceType.appScreen) |
    balanceTypeBit(ExternalBalanceType.notification) |
    balanceTypeBit(ExternalBalanceType.interimAvailable);

// The types that are shown values by default: readings, app scans and notifications, and on a card also the bank
// connection's available balance. In the balance mode there is no offset, so the bits only decide
// which values follow "Includes pending payments".
int defaultOffsetAppliesTo({required bool card}) => card
    ? cardOffsetAppliesTo
    : balanceTypeBit(ExternalBalanceType.reading) |
        balanceTypeBit(ExternalBalanceType.appScreen) |
        balanceTypeBit(ExternalBalanceType.notification);

// The amount the bank's app adds from a day on: the credit limit, or another fixed amount.
class BalanceOffsetInput {
  const BalanceOffsetInput(this.effectiveFrom, this.amount);
  final DateTime effectiveFrom;
  final double amount;
}

// The first day of an amount that applies from the beginning. It is stored as a day like any other, so an older version
// of Cashcaval converts with it too.
final DateTime offsetBeginning = DateTime(1970);

// Whether an amount that starts on `day` applies from the beginning. A device in another time zone can read the stored
// day as the one before it.
bool isOffsetBeginning(DateTime day) => day.year <= 1970;

// What the bank's app shows and how Cashcaval turns a shown value into the balance (§7.5.1). Nothing is
// stored converted, so a change of the limit history changes old balances at once.
class ShownBalance {
  ShownBalance({
    required this.mode,
    required this.appliesTo,
    required this.includesPendingSetting,
    this.bankBalances = const [],
    List<BalanceOffsetInput> offsets = const [],
  }) : offsets = [...offsets]..sort((a, b) => b.effectiveFrom.compareTo(a.effectiveFrom));

  final ExternalShownBalanceMode mode;
  // Bits of the types whose values are shown values.
  final int appliesTo;
  // The account's shownIncludesPending.
  final bool includesPendingSetting;
  // The balances that the sources reported. Those of the bank connection say which of its types are shown values.
  final List<BalanceRowInput> bankBalances;
  // The newest first.
  final List<BalanceOffsetInput> offsets;

  // The same with other amounts.
  ShownBalance withOffsets(List<BalanceOffsetInput> offsets) => ShownBalance(
        mode: mode,
        appliesTo: appliesTo,
        includesPendingSetting: includesPendingSetting,
        bankBalances: bankBalances,
        offsets: offsets,
      );

  // Returns the amount in force on `day`: 0 in the balance mode and before the first offset.
  double offsetAt(DateTime day) {
    if (mode == ExternalShownBalanceMode.balance) return 0;
    DateTime d = _day(day);
    for (BalanceOffsetInput o in offsets) {
      if (!_day(o.effectiveFrom).isAfter(d)) return o.amount;
    }
    return 0;
  }

  // The other types of the bank connection that the bit of `interimAvailable` stands for: those whose balances are what
  // the bank's app shows.
  late final Set<ExternalBalanceType> _bankTypes = {
    if (mode != ExternalShownBalanceMode.balance && isShownType(ExternalBalanceType.interimAvailable))
      for (ExternalBalanceType type in const [ExternalBalanceType.expected, ExternalBalanceType.closingBooked])
        if (_reportedAsShown(type)) type,
  };

  // Whether the bank connection's balances of `type` are what the bank's app shows. Most of them decide, so that a day on
  // which a card is overpaid or over its limit changes nothing. Where the bank also reports an available balance, a
  // balance counts as shown when it is nearer to the available one of its day than to that one less the offset. Where it
  // reports none, another amount applies to every balance, and a limit to those above zero: one below zero is what the
  // card owes.
  bool _reportedAsShown(ExternalBalanceType type) {
    Map<DateTime, double> available = {
      for (BalanceRowInput b in bankBalances)
        if (b.type == ExternalBalanceType.interimAvailable) _day(b.referenceDate): b.amount,
    };
    if (available.isEmpty && mode == ExternalShownBalanceMode.balancePlusAmount) return true;
    double votes = 0;
    for (BalanceRowInput b in bankBalances) {
      if (b.type != type) continue;
      if (available.isEmpty) {
        votes += b.amount.sign;
      } else if (available[_day(b.referenceDate)] case double shown) {
        double offset = offsetAt(b.referenceDate);
        votes += ((b.amount - (shown - offset)).abs() - (b.amount - shown).abs()).sign;
      }
    }
    return votes > 0;
  }

  // Whether values of `type` are shown values, whoever entered them.
  bool isShownType(ExternalBalanceType type) => appliesTo & balanceTypeBit(type) != 0;

  // Whether the row's amount is a shown value. An expected or a booked balance is one only as the bank reported it. One
  // of the user's, such as a clean slate, is the balance itself, so no change of the bank connection moves it.
  bool isShown(BalanceRowInput row) =>
      isShownType(row.type) ||
      (!row.enteredByUser && _bankTypes.contains(row.type));

  // Returns the balance a row stands for: a shown value less the offset of its day, or the amount as
  // it is.
  double balanceOf(BalanceRowInput row) =>
      isShown(row) ? row.amount - offsetAt(row.referenceDate) : row.amount;

  // Whether a row's value already holds the payments that aren't booked yet. A booked balance never does, also when
  // the offset applies to it, and one from a notification always does, because it comes with a pending payment. A clean
  // slate without a balance of the bank's divides the rows by date alone.
  bool includesPending(BalanceRowInput row) =>
      row.startOnly ||
      row.ofCashcaval ||
      row.type == ExternalBalanceType.expected ||
      row.type == ExternalBalanceType.interimAvailable ||
      row.type == ExternalBalanceType.notification ||
      (isShownType(row.type) && includesPendingSetting);
}

// A balance the user read or a source reported. The checks ask for its times once for every transaction, and making a local
// date is slow, so each is worked out once.
class BalanceRowInput {
  BalanceRowInput({
    required this.key,
    required this.type,
    required this.amount,
    required this.referenceDate,
    this.enteredByUser = false,
    this.cleanSlate = false,
    this.ignoresBefore = false,
    this.periodStart,
  });

  // The balance's primary key, or "import:<pk>" for the closing balance of a statement import.
  final String key;
  final ExternalBalanceType type;
  // As stored: a shown value for a type the offset applies to.
  final double amount;
  final DateTime referenceDate;
  final bool enteredByUser;
  // Whether the user set it as a clean slate: the newest one is where the checks and the review start
  // (§7.9.5).
  final bool cleanSlate;
  // Whether the user doesn't want to review what lies before this clean slate.
  final bool ignoresBefore;
  // A statement's first day.
  final DateTime? periodStart;

  // Whether it is a clean slate without a balance, which is worked back from the first one after it.
  bool get startOnly => cleanSlate && type == ExternalBalanceType.other;
  // Whether it is a clean slate that holds what Cashcaval had by then, not what the bank had.
  bool get ofCashcaval => cleanSlate && type == ExternalBalanceType.cashcaval;
  // Whether it is a balance of the user's at the start of its day, which holds nothing of that day. A clean
  // slate without a balance always starts with its day.
  late final bool startOfDay =
      startOnly || (enteredByUser && !isDayBalance(type) && referenceDate == _day(referenceDate));
  // Whether it is a clean slate at the end of its day.
  bool get endOfItsDay => cleanSlate && !time.isBefore(slateEndOf(referenceDate));
  // The same balance with another amount.
  BalanceRowInput withAmount(double amount) => BalanceRowInput(
        key: key,
        type: type,
        amount: amount,
        referenceDate: referenceDate,
        enteredByUser: enteredByUser,
        cleanSlate: cleanSlate,
        ignoresBefore: ignoresBefore,
        periodStart: periodStart,
      );
  // Whether something that happened at `t` belongs to it, as far as its time goes.
  bool includes(DateTime t) => startOfDay ? t.isBefore(time) : !t.isAfter(time);

  // Whether it stands for the end of a day: a day balance, or one that a source gave with a date and no
  // time. A notification always has a time.
  late final bool wholeDay = isDayBalance(type) ||
      (!enteredByUser && type != ExternalBalanceType.notification && referenceDate == _day(referenceDate));

  // When the value was true.
  late final DateTime time = wholeDay
      ? endOfDay(referenceDate)
      : startOnly
          ? _day(referenceDate)
          : referenceDate;
}

// An external transaction as the check reads it.
class ExternalRowInput {
  const ExternalRowInput({
    required this.key,
    required this.amount,
    required this.eventDate,
    this.bookingDate,
    this.status = ExternalRowStatus.booked,
    this.confirmed = false,
    this.statusUnknown = false,
    this.byHand = false,
    this.linkKey,
    this.pairKey,
    this.pendingKey,
    this.proposedKeys = const [],
    this.estimate,
    this.timeKnown = false,
    this.dateFromBooking = false,
  });

  final String key;
  // In the account's currency. Null when only an amount in another currency is known.
  final double? amount;
  // The amount at the day's rate, for a row without `amount`. Null when no rate is known either.
  final double? estimate;
  final DateTime eventDate;
  // Whether `eventDate` has the payment's time.
  final bool timeKnown;
  // Whether the sources gave only the day the bank booked it.
  final bool dateFromBooking;
  // The day the bank booked it, or the earliest one possible when only its statement tells (_postedFrom).
  final DateTime? bookingDate;
  final ExternalRowStatus status;
  // A statement row or a booked bank row confirms it.
  final bool confirmed;
  // Only notifications or the user reported it, so its status says nothing about the bank.
  final bool statusUnknown;
  // Only the user typed it, so nothing says yet when the bank booked it.
  final bool byHand;
  // The stored ref of the Cashcaval entry it is linked to.
  final String? linkKey;
  // The other half of a payment and the refund that cancels it out (cancelledPairs.dart).
  final String? pairKey;
  // The stored ref of the pending entry that the matching engine proposes for it.
  final String? pendingKey;
  // The stored refs of the paid entries that the matching engine takes for this payment, until the user reviews it.
  final List<String> proposedKeys;

  // Whether the bank lists it as pending.
  bool get pending => status == ExternalRowStatus.pending && !statusUnknown;
  bool get voided => status == ExternalRowStatus.voided;
  bool get counts => !voided && amount != null;
  // What it adds to the sums of the balance lines.
  double? get sumAmount => amount ?? estimate;
  bool get estimated => amount == null && estimate != null;

  // The same row with another date.
  ExternalRowInput on(DateTime date) => date == eventDate
      ? this
      : ExternalRowInput(
          key: key,
          amount: amount,
          estimate: estimate,
          eventDate: date,
          timeKnown: timeKnown,
          dateFromBooking: dateFromBooking,
          bookingDate: bookingDate,
          status: status,
          confirmed: confirmed,
          statusUnknown: statusUnknown,
          byHand: byHand,
          linkKey: linkKey,
          pairKey: pairKey,
          pendingKey: pendingKey,
          proposedKeys: proposedKeys,
        );
}

// A Cashcaval transaction of the linked account.
class CashcavalRowInput {
  const CashcavalRowInput({
    required this.key,
    required this.entryKey,
    required this.amount,
    required this.date,
    this.paid = true,
    this.recurring = false,
    this.skipPaid = false,
    this.leftBehind = false,
  });

  final String key;
  // The stored ref of the entry it belongs to: the transaction, or its composite.
  final String entryKey;
  final double amount;
  final DateTime date;
  final bool paid;
  // An upcoming, subscription or repetitive transaction.
  final bool recurring;
  final bool skipPaid;
  // Whether it corrected a clean slate of an external account that was unlinked since. Unlinking keeps it as
  // an ordinary balance correction.
  final bool leftBehind;
  // Whether it waits to be paid, as isPendingEntry in links.dart.
  bool get pending => !paid && recurring && !skipPaid;
  // Whether it is the balance correction of a clean slate.
  bool get correction => isSlateCorrection(key) && !leftBehind;

  // The same transaction with another date, and with another amount for one that counts only in part.
  CashcavalRowInput on(DateTime date, {double? amount}) => date == this.date && amount == null
      ? this
      : CashcavalRowInput(
          key: key,
          entryKey: entryKey,
          amount: amount ?? this.amount,
          date: date,
          paid: paid,
          recurring: recurring,
          skipPaid: skipPaid,
          leftBehind: leftBehind,
        );
}

class BalanceCheckInput {
  BalanceCheckInput({
    required this.shown,
    this.decimals = 2,
    this.card = false,
    this.balances = const [],
    this.externals = const [],
    this.cashcaval = const [],
    this.periods = const [],
    this.complete = CompleteDays.always,
    this.hasSource = true,
    this.postingDelay = defaultPostingDelay,
    this.closing,
    this.held = const {},
    this.correcting = const {},
    this.linkedParts = const {},
  });

  final ShownBalance shown;
  // The linked account's decimals, for the minor unit.
  final int decimals;
  final bool card;
  final List<BalanceRowInput> balances;
  final List<ExternalRowInput> externals;
  final List<CashcavalRowInput> cashcaval;
  // The account's applied, complete imports.
  final List<CompletePeriod> periods;
  // The days of which the sources list every transaction. On the others, Cashcaval's transactions check a balance.
  final CompleteDays complete;
  // Whether the account has a source besides what the user types.
  final bool hasSource;
  final int postingDelay;
  // The key of the balance that ends the check of a past stretch (slateStretch.dart). Nothing comes after it,
  // and nothing waits for a newer balance. Null for the check up to now.
  final String? closing;
  // The keys of the external transactions that some balances hold, by the balance's key, for the check of a past
  // stretch: the check up to now has settled them. For the others, the check works it out.
  final Map<String, Set<String>> held;
  // The clean slates that the user is correcting the account to, by their keys. The others keep a correction that is
  // stored, and never get a new one.
  final Set<String> correcting;
  // The fees and what came back that day of each Cashcaval entry (entryNet.dart), by the entry's key: the key of each
  // one's own entry, and its amount.
  final Map<String, List<(String, double)>> linkedParts;

  // The clean slate that applies: the newest one. Rows that it holds are never candidates, and the search for
  // the last match stops at it.
  late final BalanceRowInput? slate = balances
      .where((b) => b.cleanSlate)
      .fold(null, (a, b) => a == null || compareSlates(a, b) < 0 ? b : a);

  BalanceCheckInput copyWith({
    List<BalanceRowInput>? balances,
    ShownBalance? shown,
    List<ExternalRowInput>? externals,
    List<CashcavalRowInput>? cashcaval,
    Set<String>? correcting,
  }) =>
      BalanceCheckInput(
        shown: shown ?? this.shown,
        decimals: decimals,
        card: card,
        balances: balances ?? this.balances,
        externals: externals ?? this.externals,
        cashcaval: cashcaval ?? this.cashcaval,
        periods: periods,
        complete: complete,
        hasSource: hasSource,
        postingDelay: postingDelay,
        closing: closing,
        held: held,
        correcting: correcting ?? this.correcting,
        linkedParts: linkedParts,
      );
}

// Returns the time of a clean slate at the end of a day. The database keeps whole seconds.
DateTime slateEndOf(DateTime day) => DateTime(day.year, day.month, day.day, 23, 59, 59);

// Returns the time of a clean slate that the user sets for a day: its end, or this minute for today, because
// what still happens today comes after it.
DateTime slateTimeOn(DateTime day) {
  DateTime end = slateEndOf(day);
  DateTime now = DateTime.now();
  now = DateTime(now.year, now.month, now.day, now.hour, now.minute);
  return end.isAfter(now) ? now : end;
}

// The balance correction of a clean slate, as the match run writes it.
CashcavalRowInput correctionRow(BalanceRowInput slate, double amount) => CashcavalRowInput(
      key: correctionKey(slate.key),
      entryKey: storedEntryRef(CashcavalEntryRef(transactionPk: correctionKey(slate.key))),
      amount: amount,
      date: slate.time,
    );

// Orders clean slates by which of them applies: the later one, then one that has a balance.
int compareSlates(BalanceRowInput a, BalanceRowInput b) {
  int byTime = a.time.compareTo(b.time);
  if (byTime != 0) return byTime;
  if (a.startOnly != b.startOnly) return a.startOnly ? -1 : 1;
  return a.key.compareTo(b.key);
}

// Both sides at one moment. Cashcaval's side leaves out the payments that the balance can't hold yet:
// those not posted by a statement's last day (§7.5.3), or the pending ones when the value doesn't
// include pending payments.
class BalancePoint {
  const BalancePoint({
    required this.time,
    required this.bank,
    required this.cashcaval,
    this.leftOut = 0,
    this.waiting = const [],
    this.halfPairs = 0,
  });

  final DateTime time;
  final double bank;
  // Cashcaval's balance with `leftOut` taken out and `halfPairs` added.
  final double cashcaval;
  // The sum of the Cashcaval transactions linked to `waiting`, as left out of Cashcaval's side.
  final double leftOut;
  // The external transactions the balance doesn't hold yet.
  final List<String> waiting;

  // The sum of the payments that the balance holds and that a later refund cancels out. Cashcaval has a
  // transaction for neither.
  final double halfPairs;

  double get cashcavalWithAll => cashcaval + leftOut - halfPairs;
  double get difference => bank - cashcaval;
}

enum BalanceCandidateKind {
  // A bank row that no Cashcaval entry links: adding it.
  missingInCashcaval,
  // A Cashcaval entry that no bank row links: deleting it.
  notAtBank,
  // A linked pair whose amounts differ.
  amountDiffers,
  // A pending entry that the bank may have paid: marking it paid.
  unpaid,
}

// One change that would move Cashcaval's balance by `effect`.
class BalanceCandidate {
  const BalanceCandidate({
    required this.kind,
    required this.effect,
    required this.minor,
    required this.date,
    this.externalKeys = const [],
    this.entryKey,
    this.transactionKey,
    this.bankAmount,
    this.cashcavalAmount,
  });

  final BalanceCandidateKind kind;
  final double effect;
  // The effect in minor units.
  final int minor;
  final DateTime date;
  final List<String> externalKeys;
  final String? entryKey;
  // The transaction to mark paid.
  final String? transactionKey;
  final double? bankAmount;
  final double? cashcavalAmount;
}

enum BalanceCheckKind { ok, timing, difference, cantCheck }

// The part of a difference that was there before the first statement: what the bank had on the day before it, less what
// Cashcaval had. No bank row is known for that time, so nothing on the page can explain it. Or the part that was there at
// the clean slate, because Cashcaval's transactions before it changed since.
class EarlierDifference {
  const EarlierDifference({
    required this.from,
    required this.amount,
    required this.bank,
    this.rows = const {},
    this.entries = const {},
    this.slate,
  });
  // The statement's first day, or the time of the clean slate.
  final DateTime from;
  final double amount;
  // What the bank had at the end of the day before.
  final double bank;
  // The keys of the bank rows that it holds, and of the Cashcaval entries that are linked to those. They explain
  // nothing that came later.
  final Set<String> rows;
  final Set<String> entries;
  // The key of the clean slate that Cashcaval no longer agrees with. Null for a statement.
  final String? slate;
}

class BalanceCheck {
  const BalanceCheck({
    required this.kind,
    this.basis,
    this.basisBalance,
    this.carried = false,
    this.rowsSince = 0,
    this.comparedAt,
    this.bank,
    this.cashcaval,
    this.anchor,
    this.earlier,
    this.explanations = const [],
    this.timingRows = const [],
    this.mayMissRows = false,
    this.unmatchedExternals = 0,
    this.unmatchedCashcaval = 0,
    this.lines,
    this.newerEntries = const {},
  });

  final BalanceCheckKind kind;
  // The balance the check started from. Null when the account has none.
  final BalanceRowInput? basis;
  final double? basisBalance;
  // Whether the basis was carried forward to now with the external transactions seen since. Only the
  // check of a value that isn't saved yet compares at the basis's own time.
  final bool carried;
  // How many transactions `bank` adds to the basis: the external ones that it doesn't hold, and Cashcaval's newer ones
  // when no source is complete since.
  final int rowsSince;
  final DateTime? comparedAt;
  // The basis with those transactions, and with the payments that the bank has yet to book.
  final double? bank;
  final double? cashcaval;
  // The last moment both sides agreed. Null when they haven't since Match from.
  final DateTime? anchor;
  // Null when both sides agreed at some time, with a clean slate that has a balance, or without a statement.
  final EarlierDifference? earlier;
  // The smallest sets of candidates that explain what came after `earlier`: one, several of the same size,
  // or none.
  final List<List<BalanceCandidate>> explanations;
  // Timing: the recent unlinked rows that make up the difference.
  final List<String> timingRows;
  // No complete source covers the days after the anchor.
  final bool mayMissRows;
  // The bank rows and Cashcaval entries after the anchor that nothing links.
  final int unmatchedExternals;
  final int unmatchedCashcaval;
  // The balance lines. Null for the check of a value that isn't saved yet.
  final BalanceLines? lines;
  // What each Cashcaval entry that no external transaction links adds after the basis, by the entry's
  // key. No balance could confirm it yet.
  final Map<String, double> newerEntries;
  double get newerSum => newerEntries.values.fold(0.0, (sum, amount) => sum + amount);

  double get difference => (bank ?? 0) - (cashcaval ?? 0);

  // The expected balance: what the bank should show now, without the payments that it has yet to book.
  double? get expected => bank == null ? null : bank! - (lines?.notBookedSum ?? 0);

  // The part of the difference that isn't only waiting for a newer balance.
  double get differenceToExplain =>
      kind == BalanceCheckKind.difference ? difference + newerSum : 0;

  // The part of it that something after `earlier` has to explain.
  double get differenceSinceEarlier => differenceToExplain - (earlier?.amount ?? 0);

  // Whether the external transactions add up to the balances, so that the lines that don't match, if
  // any, cancel out.
  bool get transactionsMatch => linesOffBy == 0;
  double get linesOffBy => lines?.offBy ?? 0;

  // Whether something is wrong: Cashcaval differs from the balance, or the external transactions do. The balance card's
  // outline is yellow then, and the account's card on Home has a warning sign. A difference that is only waiting is no
  // warning by itself.
  bool get hasWarning =>
      basis != null && (kind == BalanceCheckKind.difference || !transactionsMatch);

  // Whether nothing is wrong or waiting on either side.
  bool get allMatch => kind == BalanceCheckKind.ok && transactionsMatch;

  // The candidates of every explanation, each once, in the order found.
  List<BalanceCandidate> get explanationCandidates {
    List<BalanceCandidate> all = [];
    for (List<BalanceCandidate> set in explanations) {
      for (BalanceCandidate c in set) {
        if (!all.contains(c)) all.add(c);
      }
    }
    return all;
  }
}

// A statement's closing balance against Cashcaval on its last day (§7.5.3).
class StatementCheckpoint {
  const StatementCheckpoint({required this.row, required this.point, required this.agrees});
  final BalanceRowInput row;
  final BalancePoint point;
  final bool agrees;

  String? get importPk => row.key.startsWith(statementCheckpointPrefix)
      ? row.key.substring(statementCheckpointPrefix.length)
      : null;
}

// The key prefix of a statement's closing balance read from its import.
const String statementCheckpointPrefix = "import:";

int _priority(ExternalBalanceType type) => switch (type) {
      ExternalBalanceType.closingBooked || ExternalBalanceType.statementClosing => 0,
      ExternalBalanceType.reading => 1,
      ExternalBalanceType.interimAvailable || ExternalBalanceType.expected => 2,
      ExternalBalanceType.apiBalance => 3,
      ExternalBalanceType.appScreen => 4,
      ExternalBalanceType.notification => 5,
      ExternalBalanceType.other || ExternalBalanceType.cashcaval => 6,
    };

// The check of §7.5.2 over one account's inputs at `now`.
class BalanceReconciler {
  BalanceReconciler(this.input, {DateTime? now}) : now = now ?? DateTime.now() {
    _prepare();
  }

  final BalanceCheckInput input;
  final DateTime now;

  ShownBalance get shown => input.shown;

  late final double _scale = pow(10, input.decimals).toDouble();
  final List<CashcavalRowInput> _paid = [];
  final List<double> _paidSums = [];
  final Map<String, List<CashcavalRowInput>> _entries = {};
  final Map<String, List<ExternalRowInput>> _linked = {};
  final Map<String, List<ExternalRowInput>> _proposed = {};

  void _prepare() {
    _paid.addAll(input.cashcaval.where((k) => k.paid));
    _paid.sort((a, b) => a.date.compareTo(b.date));
    double sum = 0;
    for (CashcavalRowInput k in _paid) {
      sum += k.amount;
      _paidSums.add(sum);
    }
    for (CashcavalRowInput k in input.cashcaval) {
      _entries.putIfAbsent(k.entryKey, () => []).add(k);
    }
    for (ExternalRowInput x in input.externals) {
      if (x.linkKey != null) {
        _linked.putIfAbsent(x.linkKey!, () => []).add(x);
      } else if (!x.voided && x.sumAmount != null && x.proposedKeys.every(_entries.containsKey)) {
        for (String key in x.proposedKeys) {
          _proposed.putIfAbsent(key, () => []).add(x);
        }
      }
    }
  }

  int minorOf(double value) => (value * _scale).round();
  double ofMinor(int value) => value / _scale;

  // How far the amount of a row may be off, because it is converted at the day's rate.
  int toleranceOf(ExternalRowInput x) =>
      x.estimated ? (minorOf(x.estimate!).abs() * softAmountTolerance).floor() : 0;

  // The balance lines, with the sums that the balance card shows.
  late final BalanceLines lines =
      input.complete.isAlways ? bankLines : checkedByCashcaval(this, bankLines);

  // The lines as the bank's transactions alone check them. They settle which external transactions each balance holds,
  // and so what the clean slates hold of Cashcaval's.
  late final BalanceLines bankLines = balanceLinesOf(this);

  // The days at the end of which both sides agree.
  late final MatchingDays matchingDays = MatchingDays(this);

  bool agrees(double a, double b) => minorOf(a - b) == 0;

  // The external transactions that are linked to a Cashcaval entry, without those that never happened.
  List<ExternalRowInput> linkedTo(String entryKey) => [
        for (ExternalRowInput x in _linked[entryKey] ?? const <ExternalRowInput>[])
          if (!x.voided) x,
      ];

  // The external transactions that are the payment of a Cashcaval entry: those linked to it or, without any, those that
  // wait for the user to confirm it, or else those of the entry that it is a fee of. Both sides have such a payment, so it
  // counts once.
  List<ExternalRowInput> paymentsOf(String entryKey) {
    List<ExternalRowInput> own = _ownPaymentsOf(entryKey);
    return own.isEmpty ? _inNetRows[entryKey] ?? const [] : own;
  }

  List<ExternalRowInput> _ownPaymentsOf(String entryKey) {
    List<ExternalRowInput> linked = linkedTo(entryKey);
    return linked.isEmpty ? _proposed[entryKey] ?? const [] : linked;
  }

  // The fees and what came back that are in the bank's transactions of their entry already, by their own key: those add up
  // to the entry's net, and not to its total (entryNet.dart). One with a payment of its own isn't among them, and neither
  // is an item of a receipt, because the receipt can have a payment for the rest.
  late final Map<String, List<ExternalRowInput>> _inNetRows = () {
    Map<String, List<ExternalRowInput>> found = {};
    input.linkedParts.forEach((entryKey, parts) {
      List<ExternalRowInput> rows = _ownPaymentsOf(entryKey);
      if (rows.isEmpty || rows.any((x) => x.amount == null)) return;
      List<(String, double)> open = [
        for ((String, double) part in parts)
          if (_ownPaymentsOf(part.$1).isEmpty) part,
      ];
      int sum = rows.fold(0, (sum, x) => sum + minorOf(x.amount!));
      int total = _paidOf(entryKey) ?? 0;
      int net = open.fold(total, (sum, part) => sum + minorOf(part.$2));
      if (sum == total || sum != net) return;
      for ((String, double) part in open) {
        if (entryRefOfKey(part.$1).compositePk == null) found[part.$1] = rows;
      }
    });
    return found;
  }();

  // What the paid transactions of an entry add up to, or null without any.
  int? _paidOf(String entryKey) {
    Iterable<CashcavalRowInput> paid = (_entries[entryKey] ?? const <CashcavalRowInput>[]).where((k) => k.paid);
    return paid.isEmpty ? null : paid.fold<int>(0, (sum, k) => sum + minorOf(k.amount));
  }

  List<ExternalRowInput> externalsOf(Set<String> keys) => [
        for (ExternalRowInput x in input.externals)
          if (keys.contains(x.key)) x,
      ];

  // K(t): the sum of the paid transactions dated up to `t`.
  double cashcavalAt(DateTime t) {
    int until = _paidUntil(t);
    return until == 0 ? 0 : _paidSums[until - 1];
  }

  // How many of the paid transactions are dated up to `t`.
  int _paidUntil(DateTime t) {
    int low = 0;
    int high = _paid.length;
    while (low < high) {
      int mid = (low + high) >> 1;
      if (_paid[mid].date.isAfter(t)) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }
    return low;
  }

  // Orders the balances of one day by which of them counts: a day balance first, then a reading, then
  // the bank connection's balances, then an API's, then an app scan's, then a notification's. On a card with two bank
  // balances of opposite sign, the negative one.
  int compareOfDay(BalanceRowInput a, BalanceRowInput b) {
    int byPriority = _priority(a.type).compareTo(_priority(b.type));
    if (byPriority != 0) return byPriority;
    if (input.card && _priority(a.type) == 2 && (a.amount < 0) != (b.amount < 0)) {
      return a.amount < 0 ? -1 : 1;
    }
    int byTime = b.time.compareTo(a.time);
    return byTime != 0 ? byTime : a.key.compareTo(b.key);
  }

  // Returns the balance that the check starts from: the last balance line, unless that is a clean slate
  // without a balance.
  BalanceRowInput? newestBalance() => lines.expected == null ? null : lines.last?.row;

  // The date of a Cashcaval entry, or null when it isn't in this account.
  DateTime? dateOfEntry(String entryKey) => _entries[entryKey]?.first.date;

  // The amounts of the stored balance corrections, by the key of their clean slate.
  late final Map<String, double> _stored = {
    for (CashcavalRowInput k in input.cashcaval)
      if (k.correction) slateOfCorrection(k.key): k.amount,
  };

  // Whether the account has a balance correction for the clean slate `key`, or gets one now. Only the user makes one
  // (§7.9.5), so it stands for their decision to keep the account at that balance.
  bool corrects(String key) => _stored.containsKey(key) || input.correcting.contains(key);

  // Whether the balance of a clean slate is what Cashcaval's account holds at its time: one that took Cashcaval's
  // balance, until the user corrects it. The check of a past stretch gets the balances as they are.
  bool follows(BalanceRowInput slate) => slate.ofCashcaval && !corrects(slate.key) && input.closing == null;

  // The balance that a row stands for: that of its line for a clean slate that follows Cashcaval's account, whose stored
  // amount is the one from when the user set it.
  double balanceOf(BalanceRowInput row) =>
      (follows(row) ? bankLines.lines.where((line) => line.row.key == row.key).firstOrNull?.balance : null) ??
      shown.balanceOf(row);

  // What Cashcaval's account holds at a clean slate that follows it. `held` has the keys of the linked external
  // transactions that the clean slate holds.
  double followedBalance(BalanceRowInput slate, Set<String> held) {
    int sum = _heldBy(slate, held);
    for (BalanceRowInput b in input.balances) {
      if (b.cleanSlate && compareSlates(b, slate) < 0) sum += minorOf(_stored[b.key] ?? 0);
    }
    return ofMinor(sum);
  }

  // Returns the balance correction of each clean slate that has one, by its key: what Cashcaval's account lacks to be
  // at that balance (§7.9.5). Each one builds on those of the older clean slates.
  Map<String, double> slateCorrections() => _slates.$1;

  // Returns how far Cashcaval's account is from each clean slate with a balance and without a correction, by its key.
  Map<String, double> slateDifferences() => _slates.$2;

  late final (Map<String, double>, Map<String, double>) _slates = () {
    Map<String, double> corrections = {};
    Map<String, double> differences = {};
    int older = 0;
    for (BalanceLine line in bankLines.lines) {
      if (!line.row.cleanSlate || line.row.startOnly) continue;
      int lacking = minorOf(line.balance) - minorOf(heldBySlate(line)) - older;
      if (corrects(line.row.key)) {
        corrections[line.row.key] = ofMinor(lacking);
        older += lacking;
      } else {
        differences[line.row.key] = follows(line.row) ? 0 : ofMinor(lacking);
      }
    }
    return (corrections, differences);
  }();

  // What the paid entries that a clean slate holds add up to, without any balance correction of a clean slate.
  double heldBySlate(BalanceLine line) => ofMinor(_heldBy(line.row, bankLines.heldBySlates[line.row.key]!));

  int _heldBy(BalanceRowInput slate, Set<String> held) {
    DateTime last = _lastOf(slate);
    return _entries.entries
        .where((e) => !e.value.first.correction)
        .fold(0, (sum, e) => sum + (_heldOf(last, held, e.key) ?? 0));
  }

  // Returns what a clean slate holds of the paid transactions of a Cashcaval entry, or null when it holds none of
  // them.
  double? heldOf(BalanceLine line, String entryKey) {
    int? held = _heldOf(_lastOf(line.row), bankLines.heldBySlates[line.row.key]!, entryKey);
    return held == null ? null : ofMinor(held);
  }

  // The bank says when money moved. An entry whose external transactions all come after the clean slate therefore counts
  // after it, whatever day the user gave it, and one with some on both sides counts there with what came later, such as
  // a purchase that the user lowered by its refund. An entry that nothing links goes by its own date. `last` is the last
  // moment that belongs to the balance, worked out once for all of its entries, and `held` has the external transactions
  // that it holds. `payments` are those of the entry, by default the linked ones.
  int? _heldOf(DateTime last, Set<String> held, String entryKey, {List<ExternalRowInput>? payments}) {
    List<CashcavalRowInput> rows = _entries[entryKey]!;
    int? all() => _paidOf(entryKey);
    List<ExternalRowInput> linked = payments ?? linkedTo(entryKey);
    List<ExternalRowInput> later = [
      for (ExternalRowInput x in linked)
        if (!held.contains(x.key)) x,
    ];
    if (linked.isEmpty || (later.length < linked.length && later.any((x) => x.sumAmount == null))) {
      return rows.first.date.isAfter(last) ? null : all();
    }
    if (later.length == linked.length) return null;
    int? total = all();
    return total == null ? null : later.fold<int>(total, (sum, x) => sum - minorOf(x.sumAmount!));
  }

  // Whether something dated `t` comes after the clean slate that applies.
  bool afterSlate(DateTime t) => input.slate == null || !input.slate!.includes(t);

  // The day that a search back in time stops at: the clean slate's, or without one the day before the
  // first external transaction.
  late final DateTime firstDay = () {
    if (input.slate != null) return _day(input.slate!.time);
    DateTime? oldest = input.externals.map((x) => x.eventDate).fold<DateTime?>(
        null, (a, b) => a == null || b.isBefore(a) ? b : a);
    return _addDays(_day(oldest ?? now), -1);
  }();

  // Whether `b` doesn't hold `x` yet although `x` happened by `b`'s time: a payment that waits for
  // a later statement, or a payment not booked by then when `b` holds booked payments only. A payment
  // that only notifications or the user reported counts as booked once its posting delay has passed.
  bool _notYetIn(BalanceRowInput b, ExternalRowInput x) =>
      b.key != input.closing && !x.voided && !x.eventDate.isAfter(b.time) && notBookedBy(b, x);

  // Whether `b` leaves out `x`, which happened by `b`'s day, because the bank hadn't booked it then.
  bool notBookedBy(BalanceRowInput b, ExternalRowInput x) => notBookedOn(
        dayNumber(b.time),
        statement: b.type == ExternalBalanceType.statementClosing,
        includesPending: shown.includesPending(b),
        x: x,
        eventDay: dayNumber(x.eventDate),
        bookingDay: x.bookingDate == null ? null : dayNumber(x.bookingDate!),
      );

  // The same for a balance of `day`, with the days as numbers. A statement leaves a payment for a later
  // one when a row posted it after `day`, or when nothing posted it yet and its posting window runs past
  // `day`. A payment that only notifications or the user reported counts as booked once that window has
  // passed.
  bool notBookedOn(
    int day, {
    required bool statement,
    required bool includesPending,
    required ExternalRowInput x,
    required int eventDay,
    required int? bookingDay,
  }) {
    if (statement ? !x.confirmed : x.statusUnknown && !includesPending) {
      return eventDay <= day && eventDay + input.postingDelay > day;
    }
    if (!statement && includesPending) return false;
    return (!statement && x.pending) || (bookingDay != null && bookingDay > day);
  }

  // The Cashcaval entries linked to payments that `b` doesn't hold yet, and those payments.
  (Set<String>, List<String>) _leftOutOf(BalanceRowInput b) {
    Set<String> entries = {};
    List<String> waiting = [];
    for (ExternalRowInput x in input.externals) {
      if (!_notYetIn(b, x)) continue;
      waiting.add(x.key);
      if (x.linkKey != null) entries.add(x.linkKey!);
    }
    return (entries, waiting);
  }

  // What a balance holds of an entry by all of the payments that stand for it (paymentsOf), such as a suggested one. A
  // fee in the bank's transactions of its entry comes with the first of them, and the entry is what the later ones leave.
  int? heldAt(BalanceRowInput b, Set<String> held, String entryKey) {
    Set<String> now = {
      for (ExternalRowInput x in paymentsOf(entryKey))
        if (held.contains(x.key) && !_laterThatDay(b, x, entryKey)) x.key,
    };
    return _inNetRows.containsKey(entryKey)
        ? (now.isEmpty ? null : _paidOf(entryKey))
        : _heldOf(_lastOf(b), now, entryKey, payments: _ownPaymentsOf(entryKey));
  }

  // Whether the entry of a payment says that it came after `b` on the same day. The bank often gives only the day of a
  // payment, and then counts it as part of a balance of that day. A clean slate stays as its correction was worked out.
  bool _laterThatDay(BalanceRowInput b, ExternalRowInput x, String entryKey) {
    DateTime? entered = dateOfEntry(entryKey);
    return entered != null &&
        !x.timeKnown &&
        !b.wholeDay &&
        !b.cleanSlate &&
        entered.isAfter(_lastOf(b)) &&
        dayNumber(entered) == dayNumber(b.time) &&
        dayNumber(x.eventDate) == dayNumber(b.time);
  }

  // The same for any of the entries that a payment is linked to or suggested for.
  bool comesLaterThatDay(BalanceRowInput b, ExternalRowInput x) =>
      [?x.linkKey, ...x.proposedKeys].any((key) => _laterThatDay(b, x, key));

  // The entries with a paid transaction dated after `b`, up to now, that no payment of the bank's stands for, and what
  // those transactions add up to. `held` has the external transactions that `b` holds. An entry whose payment is among
  // them although it came later that day comes with the bank's amount.
  Map<String, double> entriesAfter(BalanceRowInput b, Set<String> held) {
    Map<String, double> newer = {};
    for (CashcavalRowInput k in _paid) {
      if (!k.date.isAfter(_lastOf(b)) || k.date.isAfter(now)) continue;
      List<ExternalRowInput> payments = paymentsOf(k.entryKey);
      if (payments.isEmpty) {
        newer[k.entryKey] = (newer[k.entryKey] ?? 0) + k.amount;
      } else if (!_inNetRows.containsKey(k.entryKey)) {
        Iterable<ExternalRowInput> later =
            payments.where((x) => held.contains(x.key) && _laterThatDay(b, x, k.entryKey));
        if (later.isNotEmpty) newer[k.entryKey] = later.fold(0, (sum, x) => sum + (x.sumAmount ?? 0));
      }
    }
    return newer;
  }

  // The entries with a paid transaction dated after `time`, up to now, that nothing links, and what those transactions add
  // up to.
  Map<String, double> _newerEntries(DateTime time) {
    Map<String, double> newer = {};
    for (CashcavalRowInput k in _paid) {
      if (k.date.isAfter(time) && !k.date.isAfter(now) && !_linked.containsKey(k.entryKey)) {
        newer[k.entryKey] = (newer[k.entryKey] ?? 0) + k.amount;
      }
    }
    return newer;
  }

  // The time of the first paid entry. Null without any.
  DateTime? get firstEntry => _paid.where((k) => !k.correction).firstOrNull?.date;

  // The keys of the entries with a paid transaction, without the corrections of clean slates.
  Set<String> paidEntries() => {
        for (CashcavalRowInput k in _paid)
          if (!_entries[k.entryKey]!.first.correction) k.entryKey,
      };

  // How many Cashcaval entries a clean slate holds.
  int entriesHeldBy(BalanceLine slate) =>
      _entries.entries.where((e) => !e.value.first.correction && heldOf(slate, e.key) != null).length;

  // Returns what moved Cashcaval's balance from the balance `from` to the balance `to`, the oldest first, or everything up
  // to `to` without `from`. `rows` are the external transactions that only one of the two holds, or all that `to` holds.
  // As for a clean slate (§7.9.5), the bank says when the money of a linked entry moved, and any other entry goes by its
  // own date. An entry that is only proposed for a payment counts as linked here, a fee goes with the payment that it is
  // in, and on the day of a balance the entry's time decides where the bank gives none. The corrections of clean slates
  // are left out, because both balances have them.
  List<CashcavalLineEntry> entriesBetween(
    BalanceRowInput? from,
    BalanceRowInput to,
    List<ExternalRowInput> rows, {
    required Set<String> heldByFrom,
    required Set<String> heldByTo,
  }) {
    Set<String> moved = {for (ExternalRowInput x in rows) x.key};
    DateTime last = _lastOf(to);
    DateTime? lastBefore = from == null ? null : _lastOf(from);
    int first = lastBefore == null ? 0 : _paidUntil(lastBefore);
    int end = _paidUntil(last);
    // The entries that can count on one side only.
    Set<String> keys = {
      for (ExternalRowInput x in rows)
        for (String key in [?x.linkKey, ...x.proposedKeys]) ...[
          key,
          for ((String, double) part in input.linkedParts[key] ?? const []) part.$1,
        ],
      for (int i = first; i < end; i++) _paid[i].entryKey,
    };
    return [
      for (String key in keys)
        if (_entries[key] case List<CashcavalRowInput> entry when !entry.first.correction)
          if ((heldAt(to, heldByTo, key) ?? 0) - (from == null ? 0 : heldAt(from, heldByFrom, key) ?? 0)
              case int amount when amount != 0)
            CashcavalLineEntry(entryKey: key, amount: ofMinor(amount), date: entry.first.date),
      // Cashcaval has no entry for a payment and the refund that cancels it out. The balance holds the first one alone.
      for (ExternalRowInput x in rows)
        if (cancelsOut(x) && !moved.contains(x.pairKey))
          CashcavalLineEntry(
            externalKey: x.key,
            amount: heldByTo.contains(x.key) ? x.sumAmount ?? 0 : -(x.sumAmount ?? 0),
            date: x.eventDate,
          ),
    ]..sort((a, b) {
        int byDate = a.date.compareTo(b.date);
        return byDate != 0
            ? byDate
            : (a.entryKey ?? a.externalKey!).compareTo(b.entryKey ?? b.externalKey!);
      });
  }

  // The last moment that belongs to a balance. One at the start of its day holds nothing of it.
  DateTime _lastOf(BalanceRowInput b) =>
      b.startOfDay ? b.time.subtract(const Duration(milliseconds: 1)) : b.time;

  double _entryTotal(String entryKey, DateTime until) {
    double total = 0;
    for (CashcavalRowInput k in _entries[entryKey] ?? const <CashcavalRowInput>[]) {
      if (k.paid && !k.date.isAfter(until)) total += k.amount;
    }
    return total;
  }

  // What Cashcaval has of the payments that `b`, a balance that isn't saved yet, doesn't have because the bank books them
  // later (latePayments.dart). 0 when they don't explain how far it is off.
  double notBookedIn(BalanceRowInput b) {
    BalanceReconciler then =
        BalanceReconciler(input.copyWith(balances: [...input.balances, b]), now: now);
    BalanceLine? line = then.lines.lines.where((line) => line.row.key == b.key).firstOrNull;
    return line?.status != BalanceLineStatus.matches
        ? 0
        : line!.notBooked.fold(0.0, (sum, e) => e.entryKey == null ? sum : sum + e.amount);
  }

  // Compares `b` with Cashcaval at `b`'s time.
  BalancePoint pointAt(BalanceRowInput b) {
    var (entries, waiting) = _leftOutOf(b);
    double leftOut = 0;
    for (String entry in entries) {
      leftOut += _entryTotal(entry, b.time);
    }
    double halfPairs =
        _halfPairs((x) => !x.eventDate.isAfter(b.time) && !_notYetIn(b, x));
    return BalancePoint(
      time: b.time,
      bank: balanceOf(b),
      cashcaval: cashcavalAt(b.time) - leftOut + halfPairs,
      leftOut: leftOut,
      waiting: waiting,
      halfPairs: halfPairs,
    );
  }

  // The external transactions in pairs of a payment and its refund, by key. A pair with one half before the
  // clean slate isn't one: the clean slate's balance holds the payment, and the refund is missing.
  late final Map<String, ExternalRowInput> _paired = {
    for (ExternalRowInput x in input.externals)
      if (x.pairKey != null &&
          bankLines.beforeSlate.contains(x.key) == bankLines.beforeSlate.contains(x.pairKey))
        x.key: x,
  };

  // Whether a payment and its refund cancel each other out, so that Cashcaval has an entry for neither.
  bool cancelsOut(ExternalRowInput x) => _paired.containsKey(x.key) && _paired.containsKey(x.pairKey);

  // The sum of the rows that `held` picks without the other half of their pair.
  double _halfPairs(bool Function(ExternalRowInput x) held) {
    double sum = 0;
    for (ExternalRowInput x in _paired.values) {
      ExternalRowInput? other = _paired[x.pairKey];
      if (other != null && held(x) && !held(other)) sum += x.amount ?? 0;
    }
    return sum;
  }

  // The statement checkpoints, the latest first.
  List<StatementCheckpoint> statementCheckpoints() {
    List<BalanceRowInput> statements = [
      for (BalanceRowInput b in input.balances)
        if (b.type == ExternalBalanceType.statementClosing && !b.enteredByUser) b,
    ]..sort((a, b) => b.time.compareTo(a.time));
    List<StatementCheckpoint> checkpoints = [];
    for (BalanceRowInput row in statements) {
      BalancePoint point = pointAt(row);
      checkpoints.add(StatementCheckpoint(
        row: row,
        point: point,
        agrees: minorOf(point.difference) == 0,
      ));
    }
    return checkpoints;
  }

  // Runs the check from the newest balance, carried forward to now with the external transactions it
  // doesn't hold.
  BalanceCheck check() {
    BalanceRowInput? b = newestBalance();
    if (b == null) return BalanceCheck(kind: BalanceCheckKind.cantCheck, lines: lines);
    return _check(b, carried: true);
  }

  // Compares `b` with Cashcaval at `b`'s own time, as the Record Balance sheet does before it saves a
  // value.
  BalanceCheck checkAt(BalanceRowInput b) => _check(b, carried: false);

  BalanceCheck _check(BalanceRowInput b, {required bool carried}) {
    DateTime comparedAt = carried ? now : b.time;
    BalancePoint at = pointAt(b);
    double bank = carried ? lines.expected! + lines.notBookedSum : at.bank;
    double cashcaval = carried ? cashcavalAt(now) : at.cashcaval;
    // Without a complete source since `b`, they count on both sides (docs/features/balance-checks.md §5.3).
    Map<String, double> newer = carried && lines.sinceComplete ? _newerEntries(b.time) : const {};
    double newerSum = newer.values.fold(0, (sum, amount) => sum + amount);
    BalanceCheck result(BalanceCheckKind kind, {
      DateTime? anchor,
      EarlierDifference? earlier,
      List<List<BalanceCandidate>> explanations = const [],
      List<String> timingRows = const [],
      bool mayMissRows = false,
      int unmatchedExternals = 0,
      int unmatchedCashcaval = 0,
      bool withNewer = true,
    }) =>
        BalanceCheck(
          kind: kind,
          basis: b,
          basisBalance: at.bank,
          carried: carried,
          rowsSince: carried ? lines.since.length + lines.entriesSince.length : 0,
          comparedAt: comparedAt,
          bank: bank,
          cashcaval: cashcaval,
          anchor: anchor,
          earlier: earlier,
          explanations: explanations,
          timingRows: timingRows,
          mayMissRows: mayMissRows,
          unmatchedExternals: unmatchedExternals,
          unmatchedCashcaval: unmatchedCashcaval,
          lines: carried ? lines : null,
          newerEntries: withNewer ? newer : const {},
        );

    int tolerance = carried ? minorOf(lines.expectedTolerance) : 0;
    bool none(int minor) => minor.abs() <= tolerance;
    int difference = minorOf(bank - cashcaval);
    if (none(difference)) return result(BalanceCheckKind.ok);

    bool within(ExternalRowInput x) =>
        !x.voided && !x.eventDate.isAfter(comparedAt) && (carried || !_notYetIn(b, x));
    bool counted(ExternalRowInput x) => x.counts && within(x);

    // The recent bank rows that nothing links. A past stretch has none: nothing is still on its way.
    DateTime recentFrom = comparedAt.subtract(balanceRecentWindow);
    List<ExternalRowInput> recent = [
      for (ExternalRowInput x in input.externals)
        if (input.closing == null && _open(x) && counted(x) && x.eventDate.isAfter(recentFrom))
          x,
    ];
    int recentSum = minorOf(recent.fold<double>(0, (sum, x) => sum + x.amount!));
    // Waiting: what is too new for one of the two sides makes up the whole difference.
    int target = difference + minorOf(newerSum);
    if (newer.isNotEmpty && none(target)) return result(BalanceCheckKind.timing);
    bool recentAlone = none(difference - recentSum);
    if (recent.isNotEmpty && (recentAlone || none(target - recentSum))) {
      return result(
        BalanceCheckKind.timing,
        timingRows: [for (ExternalRowInput x in recent) x.key],
        withNewer: !recentAlone,
      );
    }

    DateTime? anchor = _anchor(b, at, comparedAt);
    EarlierDifference? earlier = anchor == null ? _earlierDifference(difference) : null;
    if (earlier != null) target -= minorOf(earlier.amount);
    bool inWindow(DateTime d) => !d.isAfter(comparedAt) && (anchor == null || d.isAfter(anchor));
    Set<String> leftOutEntries = carried ? const {} : _leftOutOf(b).$1;
    List<BalanceCandidate> candidates = _candidates(
      counted: counted,
      within: within,
      inWindow: inWindow,
      earlier: earlier,
      knownFrom: earlier?.from ?? (input.slate == null ? _firstKnownDay : null),
      until: comparedAt,
      leftOutEntries: leftOutEntries,
      newerEntries: {...newer.keys, if (carried) ...lines.entriesSince.keys},
    );
    int unmatchedExternals = input.externals
        .where((x) => _open(x) && counted(x) && inWindow(x.eventDate))
        .length;
    int unmatchedCashcaval =
        candidates.where((c) => c.kind == BalanceCandidateKind.notAtBank).length;
    candidates.sort((a, b) {
      int byDistance = comparedAt
          .difference(a.date)
          .abs()
          .compareTo(comparedAt.difference(b.date).abs());
      return byDistance;
    });
    if (candidates.length > balanceCandidateLimit) {
      candidates = candidates.sublist(0, balanceCandidateLimit);
    }
    List<List<int>> sets = none(target)
        ? []
        : smallestExplanations(
            [for (BalanceCandidate c in candidates) c.minor],
            target,
            limit: balanceListedExplanations + 1,
          );
    if (sets.length > balanceListedExplanations) sets = [];
    DateTime coveredFrom = anchor == null
        ? firstDay
        : _day(anchor.add(const Duration(milliseconds: 1)));
    return result(
      BalanceCheckKind.difference,
      anchor: anchor,
      earlier: earlier,
      explanations: [
        for (List<int> set in sets) [for (int i in set) candidates[i]],
      ],
      mayMissRows: !periodsCover(input.periods, coveredFrom, comparedAt),
      unmatchedExternals: unmatchedExternals,
      unmatchedCashcaval: unmatchedCashcaval,
    );
  }

  // Returns the last moment both sides agreed, up to `until`: `b`'s own time, a day found walking
  // back from it to the clean slate, or another balance that agreed with Cashcaval at its own time. For the time up to a
  // first balance whose line starts at the last match, it is that one, so that the two never differ.
  DateTime? _anchor(BalanceRowInput b, BalancePoint at, DateTime until) {
    BalanceLine? first = lines.lines.where((line) => line.listed && !line.time.isAfter(b.time)).firstOrNull;
    if (first?.row.key == b.key) return _lastMatchOf(first!);
    DateTime t = b.time;
    DateTime? found;
    if (minorOf(at.difference) == 0) {
      found = t;
    } else {
      // From the end of the first balance's day on, or the day after a balance of a whole day.
      found = _walkBack(
          b, at, first == null ? firstDay : _day(first.time.add(const Duration(seconds: 1))));
    }
    if (first != null) found ??= _lastMatchOf(first);
    for (BalanceRowInput r in input.balances) {
      if (r.key == b.key || r.startOnly || r.time.isAfter(until)) continue;
      if (first != null && (r.key == first.row.key || r.time.isBefore(first.time))) continue;
      // What agreed before the clean slate says nothing about the time since.
      if (input.slate case BalanceRowInput slate when r.time.isBefore(slate.time)) continue;
      if (found != null && !r.time.isAfter(found)) continue;
      if (minorOf(pointAt(r).difference) == 0) found = r.time;
    }
    return found;
  }

  // The last moment up to a first balance that is `listed` at which both sides agreed: its own time, also when it waits for
  // payments that Cashcaval has, or that of its start.
  DateTime? _lastMatchOf(BalanceLine first) {
    int off = minorOf(first.cashcaval!) - minorOf(first.balance);
    for (CashcavalLineEntry e in first.notBooked) {
      if (e.entryKey != null) off -= minorOf(e.amount);
    }
    return off == 0
        ? first.time
        : (first.start?.agreed ?? false)
            ? first.start!.time
            : null;
  }

  // Returns the end of the latest day before `b`'s, and not before `stop`, on which both sides agree.
  DateTime? _walkBack(BalanceRowInput b, BalancePoint at, DateTime stop) {
    for (var (DateTime end, int difference, int tolerance, _) in _backFrom(b, at, stop)) {
      if (difference.abs() <= tolerance) return end;
    }
    return null;
  }

  // Returns what the two sides differed by before the first statement, or at the clean slate. A statement lists every row
  // of its days, so its closing balance without them is what the bank had before. `difference` is how far they are apart
  // now, in the minor unit.
  EarlierDifference? _earlierDifference(int difference) {
    if (input.slate case BalanceRowInput slate when !slate.startOnly) {
      int off = minorOf(slateDifferences()[slate.key] ?? 0);
      // A clean slate can be off while the account is right now, such as when the user entered a fee of today on the day
      // of its purchase. A correction would then do harm.
      if ((difference - off).abs() >= difference.abs()) return null;
      return EarlierDifference(
        from: slate.time,
        amount: ofMinor(off),
        bank: lines.slate!.balance,
        slate: slate.key,
      );
    }
    BalanceRowInput? first;
    for (BalanceRowInput b in input.balances) {
      if (b.type != ExternalBalanceType.statementClosing || b.enteredByUser || b.periodStart == null) continue;
      if (!afterSlate(b.periodStart!)) continue;
      if (first == null || b.periodStart!.isBefore(first.periodStart!)) first = b;
    }
    if (first == null) return null;
    DateTime from = _day(first.periodStart!);
    DateTime before = _addDays(from, -1);
    for (var (DateTime end, int difference, int tolerance, double bank) in _backFrom(first, pointAt(first), before)) {
      if (_day(end) != before) continue;
      Set<String> rows = {
        for (ExternalRowInput x in input.externals)
          if (!x.voided && !_notYetIn(first, x) && !postedIn(first, x).isAfter(end)) x.key,
      };
      var (Set<String> entries, double? split) = _pairsBefore(end, rows, _leftOutOf(first).$1);
      if (split == null) return null;
      int amount = difference - minorOf(split);
      return amount.abs() <= tolerance
          ? null
          : EarlierDifference(
              from: from, amount: ofMinor(amount), bank: ofMinor(minorOf(bank)), rows: rows, entries: entries);
    }
    return null;
  }

  // Gives each linked pair to one side of `end` as a whole, by the day on which the bank posted it. A card payment is
  // often posted days after it was made, and Cashcaval's transaction can have another day, too. Returns the entries whose
  // rows are all among `rows`, the ones posted by `end`, and by how much the pairs that fall on both sides shift the
  // difference at `end`. That is null when a row's worth isn't known.
  (Set<String>, double?) _pairsBefore(DateTime end, Set<String> rows, Set<String> leftOut) {
    Set<String> before = {};
    double split = 0;
    for (MapEntry<String, List<ExternalRowInput>> pair in _linked.entries) {
      List<ExternalRowInput> links = [for (ExternalRowInput x in pair.value) if (!x.voided) x];
      List<CashcavalRowInput> paid = [
        for (CashcavalRowInput k in _entries[pair.key] ?? const <CashcavalRowInput>[])
          if (k.paid && !k.date.isAfter(now)) k,
      ];
      if (links.isEmpty ? paid.every((k) => !k.date.isAfter(end)) : links.every((x) => rows.contains(x.key))) {
        before.add(pair.key);
        for (CashcavalRowInput k in paid) {
          if (k.date.isAfter(end)) split += k.amount;
        }
        continue;
      }
      for (ExternalRowInput x in links) {
        if (!rows.contains(x.key)) continue;
        if (x.sumAmount == null) return (before, null);
        split += x.sumAmount!;
      }
      if (leftOut.contains(pair.key)) continue;
      for (CashcavalRowInput k in paid) {
        if (!k.date.isAfter(end)) split -= k.amount;
      }
    }
    return (before, split);
  }

  // The day on which `b` counts a payment: the one it was made on when `b` includes pending payments, else the one the
  // bank booked it on.
  DateTime postedIn(BalanceRowInput b, ExternalRowInput x) =>
      shown.includesPending(b) ? x.eventDate : (x.bookingDate ?? x.eventDate);

  // The first day with a bank row, or of a statement. No row says what the bank had before it.
  late final DateTime _firstKnownDay = [
    _addDays(firstDay, 1),
    for (BalanceRowInput b in input.balances)
      if (b.periodStart != null && !b.enteredByUser) _day(b.periodStart!),
  ].reduce((a, b) => b.isBefore(a) ? b : a);

  // Walks back day by day from the day before `b`'s to `stop`, taking out of `b` the payments it holds that
  // were posted after each day. Returns the end of each day with the difference and its tolerance, in minor units, and
  // the bank's balance. It goes no further back than a payment whose worth isn't known.
  Iterable<(DateTime, int, int, double)> _backFrom(BalanceRowInput b, BalancePoint at, DateTime stop) sync* {
    DateTime posted(ExternalRowInput x) => postedIn(b, x);
    List<ExternalRowInput> held = [
      for (ExternalRowInput x in input.externals)
        if (!x.voided && !x.eventDate.isAfter(b.time) && !_notYetIn(b, x)) x,
    ]..sort((x, y) => posted(y).compareTo(posted(x)));
    Set<String> heldKeys = {for (ExternalRowInput x in held) x.key};
    var (entries, _) = _leftOutOf(b);
    List<CashcavalRowInput> leftOutRows = [
      for (String entry in entries)
        for (CashcavalRowInput k in _entries[entry] ?? const <CashcavalRowInput>[])
          if (k.paid) k,
    ]..sort((x, y) => x.date.compareTo(y.date));
    DateTime day = _addDays(_day(b.time), -1);
    double removed = 0;
    int tolerance = 0;
    int next = 0;
    while (!day.isBefore(stop)) {
      DateTime end = endOfDay(day);
      while (next < held.length && posted(held[next]).isAfter(end)) {
        if (held[next].sumAmount == null) return;
        removed += held[next].sumAmount!;
        tolerance += toleranceOf(held[next]);
        next++;
      }
      double leftOut = 0;
      for (CashcavalRowInput k in leftOutRows) {
        if (k.date.isAfter(end)) break;
        leftOut += k.amount;
      }
      double halfPairs = _halfPairs((x) => heldKeys.contains(x.key) && !posted(x).isAfter(end));
      int difference = minorOf((at.bank - removed) - (cashcavalAt(end) - leftOut + halfPairs));
      yield (end, difference, tolerance, at.bank - removed);
      day = _addDays(day, -1);
    }
  }

  // Whether nothing links a bank row, not even the refund that cancels it out, and no clean slate holds it.
  bool _open(ExternalRowInput x) =>
      x.linkKey == null && !_paired.containsKey(x.key) && !lines.beforeSlate.contains(x.key);

  List<BalanceCandidate> _candidates({
    required bool Function(ExternalRowInput x) counted,
    required bool Function(ExternalRowInput x) within,
    required bool Function(DateTime d) inWindow,
    required EarlierDifference? earlier,
    // Bank rows are known from this day on. A Cashcaval entry from before it can't be missing at the bank.
    required DateTime? knownFrom,
    required DateTime until,
    required Set<String> leftOutEntries,
    required Set<String> newerEntries,
  }) {
    List<BalanceCandidate> found = [];
    bool known(DateTime d) => knownFrom == null || !d.isBefore(knownFrom);
    // The pending entries by their stored ref, each with its first transaction and its amount. The items of a
    // composite wait together.
    Map<String, (CashcavalRowInput, double)> pending = {};
    for (CashcavalRowInput k in input.cashcaval) {
      if (!k.pending) continue;
      pending.update(k.entryKey, (e) => (e.$1, e.$2 + k.amount), ifAbsent: () => (k, k.amount));
    }
    // The pending entries that a bank row pays. Row and entry are one change, not two that explain the
    // same amount.
    Set<String> paidByRow = {};
    for (ExternalRowInput x in input.externals) {
      if (!_open(x) || !counted(x) || !inWindow(x.eventDate)) continue;
      CashcavalRowInput? due = pending[x.pendingKey]?.$1;
      if (due != null) paidByRow.add(due.entryKey);
      if (earlier?.rows.contains(x.key) ?? false) continue;
      found.add(BalanceCandidate(
        kind: due == null ? BalanceCandidateKind.missingInCashcaval : BalanceCandidateKind.unpaid,
        effect: x.amount!,
        minor: minorOf(x.amount!),
        date: due?.date ?? x.eventDate,
        externalKeys: [x.key],
        entryKey: due?.entryKey,
        transactionKey: due?.key,
        bankAmount: x.amount,
        cashcavalAmount: pending[x.pendingKey]?.$2,
      ));
    }
    // A bill can be paid as long before its due date as the matching engine looks ahead.
    DateTime dueUntil = _addDays(_day(until), markPaidDays + 1);
    _entries.forEach((entryKey, rows) {
      List<ExternalRowInput>? links = _linked[entryKey];
      if (links != null || newerEntries.contains(entryKey) || rows.first.correction) return;
      List<CashcavalRowInput> paid = [
        for (CashcavalRowInput k in rows)
          if (k.paid && !k.date.isAfter(until)) k,
      ];
      // Without a source, no entry has an external transaction, so that says nothing.
      if (input.hasSource &&
          paid.isNotEmpty &&
          paid.any((k) => afterSlate(k.date) && known(k.date) && inWindow(k.date))) {
        double total = paid.fold(0, (sum, k) => sum + k.amount);
        if (minorOf(total) != 0) {
          found.add(BalanceCandidate(
            kind: BalanceCandidateKind.notAtBank,
            effect: -total,
            minor: -minorOf(total),
            date: paid.map((k) => k.date).reduce((a, b) => a.isAfter(b) ? a : b),
            entryKey: entryKey,
            cashcavalAmount: total,
          ));
        }
      }
      (CashcavalRowInput, double)? due = pending[entryKey];
      if (due == null || paidByRow.contains(entryKey)) return;
      DateTime date = due.$1.date;
      if (!afterSlate(date) || !known(date) || !date.isBefore(dueUntil)) return;
      if (!date.isAfter(until) && !inWindow(date)) return;
      found.add(BalanceCandidate(
        kind: BalanceCandidateKind.unpaid,
        effect: due.$2,
        minor: minorOf(due.$2),
        date: date,
        entryKey: entryKey,
        transactionKey: due.$1.key,
        cashcavalAmount: due.$2,
      ));
    });
    _linked.forEach((entryKey, links) {
      if (leftOutEntries.contains(entryKey) || (earlier?.entries.contains(entryKey) ?? false)) return;
      if (links.every((x) => lines.beforeSlate.contains(x.key))) return;
      List<ExternalRowInput> xs = [for (ExternalRowInput x in links) if (within(x)) x];
      // Nothing compares with a row whose worth isn't known.
      if (xs.any((x) => x.sumAmount == null)) return;
      List<CashcavalRowInput> rows = [
        for (CashcavalRowInput k in _entries[entryKey] ?? const <CashcavalRowInput>[])
          if (k.paid && !k.date.isAfter(until)) k,
      ];
      List<DateTime> dates = [
        for (ExternalRowInput x in xs) x.eventDate,
        for (CashcavalRowInput k in rows) k.date,
      ];
      if (!dates.any(inWindow)) return;
      double bankAmount = xs.fold(0, (sum, x) => sum + x.sumAmount!);
      double cashcavalAmount = rows.fold(0, (sum, k) => sum + k.amount);
      int minor = minorOf(bankAmount) - minorOf(cashcavalAmount);
      if (minor.abs() <= xs.fold<int>(0, (sum, x) => sum + toleranceOf(x))) return;
      // A bank row linked to a recurring entry that isn't marked paid: marking it paid.
      CashcavalRowInput? unpaid = rows.isNotEmpty
          ? null
          : (_entries[entryKey] ?? const <CashcavalRowInput>[])
              .where((k) => k.pending)
              .firstOrNull;
      found.add(BalanceCandidate(
        kind: unpaid != null ? BalanceCandidateKind.unpaid : BalanceCandidateKind.amountDiffers,
        transactionKey: unpaid?.key,
        effect: bankAmount - cashcavalAmount,
        minor: minor,
        date: dates.reduce((a, b) => a.isAfter(b) ? a : b),
        externalKeys: [for (ExternalRowInput x in xs) x.key],
        entryKey: entryKey,
        bankAmount: bankAmount,
        cashcavalAmount: cashcavalAmount,
      ));
    });
    return found;
  }
}

// Returns the smallest sets of up to four of `effects` (in minor units) that sum to `target`, as
// sorted index lists: every set of the smallest size found, up to the set limit, or none. Sizes 1
// and 2 are searched directly; sizes 3 and 4 by meet-in-the-middle over the sums of pairs.
List<List<int>> smallestExplanations(
  List<int> effects,
  int target, {
  int limit = balanceExplanationSetLimit,
}) {
  int n = effects.length;
  List<List<int>> sets = [];
  for (int i = 0; i < n && sets.length < limit; i++) {
    if (effects[i] == target) sets.add([i]);
  }
  if (sets.isNotEmpty) return sets;

  Map<int, List<int>> byEffect = {};
  for (int i = 0; i < n; i++) {
    byEffect.putIfAbsent(effects[i], () => []).add(i);
  }
  for (int i = 0; i < n && sets.length < limit; i++) {
    for (int j in byEffect[target - effects[i]] ?? const <int>[]) {
      if (j <= i) continue;
      sets.add([i, j]);
      if (sets.length >= limit) break;
    }
  }
  if (sets.isNotEmpty) return sets;

  // Every pair (i, j) with i < j, keyed by its sum. A set {a < b < c} is found once, as the pair
  // (a, b) and c; a set {a < b < c < d} once, as the pairs (a, b) and (c, d).
  Map<int, List<(int, int)>> pairs = {};
  for (int i = 0; i < n; i++) {
    for (int j = i + 1; j < n; j++) {
      pairs.putIfAbsent(effects[i] + effects[j], () => []).add((i, j));
    }
  }
  for (int k = 0; k < n && sets.length < limit; k++) {
    for ((int, int) pair in pairs[target - effects[k]] ?? const <(int, int)>[]) {
      if (pair.$2 >= k) continue;
      sets.add([pair.$1, pair.$2, k]);
      if (sets.length >= limit) break;
    }
  }
  if (sets.isNotEmpty) return sets;

  outer:
  for (MapEntry<int, List<(int, int)>> first in pairs.entries) {
    List<(int, int)>? seconds = pairs[target - first.key];
    if (seconds == null) continue;
    for ((int, int) a in first.value) {
      for ((int, int) b in seconds) {
        if (b.$1 <= a.$2) continue;
        sets.add([a.$1, a.$2, b.$1, b.$2]);
        if (sets.length >= limit) break outer;
      }
    }
  }
  return sets;
}

// Loading

// What the balance screens read about one account: the inputs, the check, the statement
// checkpoints, and the rows behind them by key for names and actions.
class BalanceCheckData {
  BalanceCheckData({
    required this.account,
    required this.input,
    required this.now,
    required this.linkState,
    required this.balanceRows,
    required this.statementImports,
    required this.entryNames,
    required this.sourceKinds,
    required this.offsets,
  });

  final ExternalAccount account;
  final BalanceCheckInput input;
  final DateTime now;
  final AccountLinkState linkState;
  // The stored balances by key.
  final Map<String, ExternalBalance> balanceRows;
  // The statement imports whose closing balances are checkpoints, by checkpoint key.
  final Map<String, ExternalImport> statementImports;
  // The name of each Cashcaval entry, by stored ref.
  final Map<String, String> entryNames;
  // The kind of each source, by key.
  final Map<String, ExternalSourceKind> sourceKinds;
  // The limit history, the newest first.
  final List<ExternalBalanceOffset> offsets;

  late final BalanceReconciler reconciler = BalanceReconciler(input, now: now);
  late final BalanceCheck check = reconciler.check();
  // The balance corrections of the clean slates that have one, by the clean slate's key.
  late final Map<String, double> corrections = reconciler.slateCorrections();

  // How far Cashcaval's account is from the clean slate `key`, when that is a reason why it differs from the bank now.
  // Null otherwise.
  double? offFromSlate(String key) => check.earlier?.slate == key ? check.earlier!.amount : null;
  late final List<StatementCheckpoint> checkpoints = reconciler.statementCheckpoints();

  ExternalTransaction? external(String key) => linkState.transactions[key];

  // The check of the same account at another time, over other inputs.
  BalanceCheckData asOf(DateTime now, BalanceCheckInput input) => BalanceCheckData(
        account: account,
        input: input,
        now: now,
        linkState: linkState,
        balanceRows: balanceRows,
        statementImports: statementImports,
        entryNames: entryNames,
        sourceKinds: sourceKinds,
        offsets: offsets,
      );

  // The kind of source that reported a balance, or null for a reading.
  ExternalSourceKind? sourceKindOf(BalanceRowInput row) {
    ExternalImport? import = statementImports[row.key];
    if (import != null) return sourceKinds[import.externalSourceFk];
    String? sourcePk = balanceRows[row.key]?.externalSourceFk;
    return sourcePk == null ? null : sourceKinds[sourcePk];
  }
}

// Returns the closing balances of the account's applied, complete statement imports as balance
// rows, keyed "import:<pk>". A statement whose closing a source already stored as a balance of the
// same day is left out.
List<(BalanceRowInput, ExternalImport)> statementClosingRows(
  List<ExternalImport> imports,
  Map<String, ExternalSourceKind> sourceKinds,
  List<ExternalBalance> stored,
) {
  Set<String> storedDays = {
    for (ExternalBalance b in stored)
      if (b.type == ExternalBalanceType.statementClosing)
        "${b.externalSourceFk}|${_day(b.referenceDate)}",
  };
  return [
    for (ExternalImport i in imports)
      if (i.status == ExternalImportStatus.applied &&
          i.complete &&
          i.closingBalance != null &&
          sourceKinds[i.externalSourceFk] == ExternalSourceKind.statement &&
          !storedDays.contains("${i.externalSourceFk}|${_day(i.periodEnd)}"))
        (
          BalanceRowInput(
            key: statementCheckpointPrefix + i.externalImportPk,
            type: ExternalBalanceType.statementClosing,
            amount: i.closingBalance!,
            referenceDate: _day(i.periodEnd),
            periodStart: _day(i.periodStart),
          ),
          i,
        ),
  ];
}

// Returns the check's view of a stored balance.
BalanceRowInput balanceRowOf(ExternalBalance b) => BalanceRowInput(
      key: b.externalBalancePk,
      type: b.type,
      amount: b.amount,
      referenceDate: b.referenceDate,
      enteredByUser: b.enteredByUser,
      cleanSlate: b.cleanSlate,
      ignoresBefore: b.cleanSlate && b.note == ignoresBeforeNote,
    );

// Reads the account's balances, offsets, external transactions with their links, and the linked
// account's transactions, and builds the check's inputs. `correcting` has the keys of the clean slates that the user is
// correcting the account to.
Future<BalanceCheckData> loadBalanceCheck(
  FinanceDatabase db,
  ExternalAccount account, {
  DateTime? now,
  AccountLinkState? linkState,
  Set<String> correcting = const {},
}) async {
  String accountPk = account.externalAccountPk;
  AccountLinkState state = linkState ?? await loadLinkState(db, account);
  List<ExternalBalance> stored = await (db.select(db.externalBalances)
        ..where((b) => b.externalAccountFk.equals(accountPk)))
      .get();
  List<ExternalBalanceOffset> offsets = await db.externalAccountsDao.getOffsets(accountPk);
  List<ExternalSource> sources = await db.externalAccountsDao.getSources(accountPk);
  Map<String, ExternalSourceKind> sourceKinds = {
    for (ExternalSource s in sources) s.externalSourcePk: s.kind,
  };
  List<ExternalImport> imports = await (db.select(db.externalImports)
        ..where((i) =>
            i.externalAccountFk.equals(accountPk) &
            i.status.equalsValue(ExternalImportStatus.applied)))
      .get();
  List<(BalanceRowInput, ExternalImport)> closings =
      statementClosingRows(imports, sourceKinds, stored);
  TransactionWallet? wallet = await (db.select(db.wallets)
        ..where((w) => w.walletPk.equals(account.walletFk)))
      .getSingleOrNull();
  List<_LinkedTransaction> transactions = await _linkedTransactions(db, account.walletFk);
  List<CompletePeriod> periods = await completePeriodsOf(db, accountPk);

  Set<String> datedByBooking = await _datedByBooking(db, accountPk);
  Map<String, DateTime> postedFrom = await _postedFrom(db, accountPk, imports, sourceKinds);

  Set<String> leftBehind = await _leftBehindCorrections(db, transactions);
  Map<String, String> entryNames = await _entryNames(db, transactions);
  // A payment in another currency says what the one row that it is linked to is worth until the bank does, so the pair
  // moves no difference.
  Map<String, double> payments = {
    for (_LinkedTransaction t in transactions)
      if (t.inOtherCurrency && state.externalsByEntry[t.entryKey]?.length == 1) t.entryKey: 0,
  };
  for (_LinkedTransaction t in transactions) {
    if (payments[t.entryKey] case double sum) payments[t.entryKey] = sum + t.amount;
  }
  // Money that comes in counts from the day that the bank booked it, when the day before that is only what the user typed
  // (docs/features/balance-checks.md §5.6).
  bool arrived(ExternalTransaction x) =>
      x.sourceKinds & (1 << ExternalSourceKind.manual.index) != 0 &&
      (x.amount ?? 0) > 0 &&
      (x.bookingDate?.isAfter(x.eventDate) ?? false);
  List<BalanceRowInput> balances = [for (ExternalBalance b in stored) balanceRowOf(b)];
  List<ExternalRowInput> externals = [
    for (ExternalTransaction x in state.transactions.values)
      ExternalRowInput(
        key: x.externalTransactionPk,
        amount: x.amount,
        eventDate: arrived(x) ? x.bookingDate! : x.eventDate,
        bookingDate: x.bookingDate ?? postedFrom[x.externalTransactionPk],
        status: markedVoid(state.decisions[x.externalTransactionPk])
            ? ExternalRowStatus.voided
            : x.status,
        confirmed: confirmedByCompleteSource(x),
        statusUnknown: statusUnknown(x),
        byHand: typedOnly(x),
        linkKey: state.links[x.externalTransactionPk]?.key,
        pairKey: state.pairs[x.externalTransactionPk],
        pendingKey: decisionSettles(state.decisions[x.externalTransactionPk])
            ? null
            : _pendingKeyOf(state.matches[x.externalTransactionPk]),
        proposedKeys: decisionSettles(state.decisions[x.externalTransactionPk])
            ? const []
            : _proposedKeysOf(state.matches[x.externalTransactionPk], state.decisions[x.externalTransactionPk]),
        estimate: x.amount == null
            ? (payments[state.links[x.externalTransactionPk]?.key] ?? estimateOf(x, account.currency))
            : null,
        timeKnown: x.eventTimeKnown && !arrived(x),
        dateFromBooking: arrived(x) ||
            datedByBooking.contains(x.externalTransactionPk) &&
                editedValuesOf(state.decisions[x.externalTransactionPk]?.rejectedEntryRefs).date == null,
      ),
  ];
  BalanceCheckInput input = BalanceCheckInput(
    shown: ShownBalance(
      mode: account.shownBalanceMode,
      appliesTo: account.offsetAppliesTo,
      includesPendingSetting: account.shownIncludesPending,
      bankBalances: [for (BalanceRowInput b in balances) if (!b.enteredByUser) b],
      offsets: [for (ExternalBalanceOffset o in offsets) BalanceOffsetInput(o.effectiveFrom, o.amount)],
    ),
    decimals: wallet?.decimals ?? 2,
    card: account.kind == ExternalAccountKind.card,
    balances: [
      ...balances,
      for ((BalanceRowInput, ExternalImport) c in closings) c.$1,
    ],
    externals: externals,
    cashcaval: [
      for (_LinkedTransaction t in transactions)
        CashcavalRowInput(
          key: t.pk,
          entryKey: t.entryKey,
          amount: t.amount,
          date: t.date,
          paid: t.paid,
          recurring: pendingTypes.contains(t.type),
          skipPaid: t.skipPaid,
          leftBehind: leftBehind.contains(t.pk),
        ),
    ],
    periods: periods,
    complete: CompleteDays.ofSources(
      sources,
      imports,
      lastSuccess: {
        for (ExternalSource s in sources)
          if (s.kind == ExternalSourceKind.psd2)
            s.externalSourcePk: (await db.externalAccountsDao.getSourceState(s.externalSourcePk))?.lastSuccess,
      },
      configOf: db.externalAccountsDao.configOf,
    ),
    hasSource: sources.any((s) => s.kind != ExternalSourceKind.manual),
    postingDelay: state.postingDelay,
    correcting: correcting,
    linkedParts: await linkedParts(db, account.walletFk),
  );
  return BalanceCheckData(
    account: account,
    input: input,
    now: now ?? DateTime.now(),
    linkState: state,
    balanceRows: {for (ExternalBalance b in stored) b.externalBalancePk: b},
    statementImports: {for ((BalanceRowInput, ExternalImport) c in closings) c.$1.key: c.$2},
    entryNames: entryNames,
    sourceKinds: sourceKinds,
    offsets: offsets,
  );
}

// What the balance check reads of a transaction of the linked account.
class _LinkedTransaction {
  _LinkedTransaction({
    required this.pk,
    required this.compositePk,
    required this.name,
    required this.categoryPk,
    required this.amount,
    required this.date,
    required this.paid,
    required this.type,
    required this.skipPaid,
    required this.inOtherCurrency,
  });

  final String pk;
  final String? compositePk;
  final String name;
  final String categoryPk;
  final double amount;
  final DateTime date;
  final bool paid;
  final TransactionSpecialType? type;
  final bool skipPaid;
  // Whether the transaction has an original amount in another currency.
  final bool inOtherCurrency;

  late final String entryKey = storedEntryRef(compositePk != null
      ? CashcavalEntryRef(compositePk: compositePk)
      : CashcavalEntryRef(transactionPk: pk));
}

// Reads every transaction of an account, with only the columns that the check needs. An account can have
// thousands of them. Building an object of all forty columns for each takes long, and so does looking each column up
// through drift's typed rows.
Future<List<_LinkedTransaction>> _linkedTransactions(FinanceDatabase db, String walletPk) async => [
      for (QueryRow row in await db.customSelect(
        "SELECT transaction_pk, composite_fk, name, category_fk, amount, date_created, paid, type, skip_paid, "
        "original_amount FROM transactions WHERE wallet_fk = ?",
        variables: [Variable(walletPk)],
      ).get())
        if (row.data case Map<String, Object?> data)
          _LinkedTransaction(
            pk: data["transaction_pk"] as String,
            compositePk: data["composite_fk"] as String?,
            name: data["name"] as String,
            categoryPk: data["category_fk"] as String,
            amount: (data["amount"] as num).toDouble(),
            date: row.read<DateTime>("date_created"),
            paid: data["paid"] == 1,
            type: data["type"] == null ? null : TransactionSpecialType.values[data["type"] as int],
            skipPaid: data["skip_paid"] == 1,
            inOtherCurrency: data["original_amount"] != null,
          ),
    ];

// Returns the balance corrections among `transactions` whose clean slate went with an account that was
// unlinked: it isn't stored any more, and unlinking writes no delete log for it.
Future<Set<String>> _leftBehindCorrections(
    FinanceDatabase db, List<_LinkedTransaction> transactions) async {
  Map<String, String> bySlate = {
    for (_LinkedTransaction t in transactions)
      if (isSlateCorrection(t.pk)) slateOfCorrection(t.pk): t.pk,
  };
  if (bySlate.isEmpty) return const {};
  for (ExternalBalance b in await (db.select(db.externalBalances)
        ..where((b) => b.externalBalancePk.isIn(bySlate.keys)))
      .get()) {
    bySlate.remove(b.externalBalancePk);
  }
  if (bySlate.isEmpty) return const {};
  for (DeleteLog l in await (db.select(db.deleteLogs)
        ..where((l) =>
            l.type.equalsValue(DeleteLogType.ExternalBalance) & l.entryPk.isIn(bySlate.keys)))
      .get()) {
    bySlate.remove(l.entryPk);
  }
  return bySlate.values.toSet();
}

// Returns the stored ref of the pending entry that a match proposes to mark paid.
String? _pendingKeyOf(ExternalMatch? match) => match?.kind == ExternalMatchKind.markPaidSuggested
    ? (match!.entryRef == null ? null : storedEntryRef(match.entryRef!))
    : null;

// Returns the stored refs of the entries that a match takes for the same payment: one, or all that add up to it. A refund
// is a payment of its own, and so is one whose entry is in another account. Leaves out what the user rejected, which the
// next match run replaces.
List<String> _proposedKeysOf(ExternalMatch? match, ExternalMatchDecision? decision) {
  List<String> keys = switch (match?.kind) {
    ExternalMatchKind.suggested || ExternalMatchKind.groupSuggested => [
        if (match!.entryRef != null) storedEntryRef(match.entryRef!),
      ],
    ExternalMatchKind.splitSuggested => match!.entryRefs ?? const [],
    _ => const [],
  };
  List<String> rejected = decision?.rejectedEntryRefs ?? const [];
  return keys.any(rejected.contains) ? const [] : keys;
}

// Returns what an amount in another currency is worth in `currency` at the rate of the payment's day, or
// null without a rate for both currencies.
double? estimateOf(ExternalTransaction x, String currency) {
  if (x.originalAmount == null) return null;
  return datedConverter(currency)(x.originalAmount!, x.originalCurrency ?? "", x.eventDate);
}

// Returns the external transactions of which no source gave the day of the payment, only the day the
// bank booked it.
Future<Set<String>> _datedByBooking(FinanceDatabase db, String accountPk) async {
  $ExternalSourceRowsTable rows = db.externalSourceRows;
  Expression<bool> all = rows.eventDateFromBooking.cast<int>().min().equals(1);
  return {
    for (TypedResult found in await (db.selectOnly(rows)
          ..addColumns([rows.externalTransactionFk])
          ..where(rows.externalAccountFk.equals(accountPk) &
              rows.externalTransactionFk.isNotNull())
          ..groupBy([rows.externalTransactionFk], having: all))
        .get())
      found.read(rows.externalTransactionFk)!,
  };
}

// Returns the earliest day on which the bank can have posted a payment, for those whose statement gives only the day
// they were made. A payment made before the statement before that one closed, which doesn't list it, posted after that
// day. So the closing balance of that statement doesn't hold it.
Future<Map<String, DateTime>> _postedFrom(
  FinanceDatabase db,
  String accountPk,
  List<ExternalImport> imports,
  Map<String, ExternalSourceKind> sourceKinds,
) async {
  List<ExternalImport> statements = [
    for (ExternalImport i in imports)
      if (i.complete && sourceKinds[i.externalSourceFk] == ExternalSourceKind.statement) i,
  ]..sort((a, b) => a.periodEnd.compareTo(b.periodEnd));
  // The day the statement before each one closed.
  Map<String, DateTime> closedBefore = {};
  for (int at = 1; at < statements.length; at++) {
    ExternalImport statement = statements[at];
    for (ExternalImport earlier in statements.take(at).toList().reversed) {
      if (earlier.externalSourceFk != statement.externalSourceFk) continue;
      ListingImport before = ListingImport(
        pk: earlier.externalImportPk,
        periodStart: earlier.periodStart,
        periodEnd: earlier.periodEnd,
      );
      if (!followOneAnother(before, _day(statement.periodStart), _day(statement.periodEnd))) continue;
      closedBefore[statement.externalImportPk] = _day(earlier.periodEnd);
      break;
    }
  }
  if (closedBefore.isEmpty) return const {};
  $ExternalSourceRowsTable rows = db.externalSourceRows;
  Map<String, DateTime> postedFrom = {};
  for (TypedResult found in await (db.selectOnly(rows)
        ..addColumns([rows.externalTransactionFk, rows.externalImportFk, rows.eventDate])
        ..where(rows.externalAccountFk.equals(accountPk) &
            rows.externalTransactionFk.isNotNull() &
            rows.bookingDate.isNull() &
            rows.externalImportFk.isIn(closedBefore.keys)))
      .get()) {
    DateTime closed = closedBefore[found.read(rows.externalImportFk)]!;
    if (_day(found.read(rows.eventDate)!).isAfter(closed)) continue;
    postedFrom[found.read(rows.externalTransactionFk)!] = _addDays(closed, 1);
  }
  return postedFrom;
}

// Returns the name of each entry of `transactions`: a composite's name, else the transaction's
// title, else the name of the purchase whose transfer item it is the other side of, else its category's name.
Future<Map<String, String>> _entryNames(
  FinanceDatabase db,
  List<_LinkedTransaction> transactions,
) async {
  Set<String> compositePks = {
    for (_LinkedTransaction t in transactions)
      if (t.compositePk != null) t.compositePk!,
  };
  Map<String, String> compositeNames = {
    if (compositePks.isNotEmpty)
      for (CompositeTransaction c in await (db.select(db.compositeTransactions)
            ..where((c) => c.compositePk.isIn(compositePks)))
          .get())
        c.compositePk: c.name,
  };
  Map<String, String> purchases = await purchaseNamesOfLegs(db, legPks: {
    for (_LinkedTransaction t in transactions)
      if (t.compositePk == null && t.name.trim().isEmpty && t.categoryPk == balanceCorrectionCategoryPk) t.pk,
  });
  Set<String> untitled = {
    for (_LinkedTransaction t in transactions)
      if (t.compositePk == null && t.name.trim().isEmpty) t.categoryPk,
  };
  Map<String, String> categoryNames = {
    if (untitled.isNotEmpty)
      for (TransactionCategory c in await (db.select(db.categories)
            ..where((c) => c.categoryPk.isIn(untitled)))
          .get())
        c.categoryPk: c.name,
  };
  return {
    for (_LinkedTransaction t in transactions)
      t.entryKey: t.compositePk != null
          ? (compositeNames[t.compositePk!] ?? t.name)
          : t.name.trim().isNotEmpty
              ? t.name.trim()
              : purchases[t.pk] ?? categoryNames[t.categoryPk] ?? "",
  };
}
