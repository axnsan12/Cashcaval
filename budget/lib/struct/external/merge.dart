import 'dart:math';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/editedValues.dart';
import 'package:budget/struct/external/scannedDays.dart';
import 'package:budget/struct/external/postingDelay.dart' show longestBooking;
import 'package:budget/struct/merchantNames.dart';

// Merging source rows into external transactions (docs/features/external-accounts.md §7.2). Rows
// from different sources that describe one purchase become one external transaction. Every function
// here is pure and deterministic, so two devices with the same rows make the same choices.

// The days a candidate may lie from a row: the batch only compares rows with external transactions
// dated this close (§7.2.2).
const int mergeCandidateDays = 6;

// The smallest posting delay the date rule of §7.2.1 allows for a booking date.
const int mergeMinimumPostingDelay = 5;

// How far a soft match's converted amount may differ, as a share of the other amount.
const double softAmountTolerance = 0.05;

// How far it may differ under names that are only similar. Beyond it, another payment of about the same amount is as
// likely, so the names must be nearly equal and the bank's day may not come before the payment's.
const double closeAmountTolerance = 0.01;

// The days between two dates that a pair costs when a scan lists the payment by its booking day. It is more
// than a pair by the day of the payment costs, so that one is taken first.
const int bookingDayCost = 2;

// What a pair costs when a row fits an edited transaction only by what its sources say. A row that fits what the user
// said is taken first.
const int uneditedCost = 2;

// The merchant similarity a match needs, and a soft match needs whatever the names say.
const double merchantSimilarityThreshold = 0.5;

// The order in which sources give a merged amount: bank booked, statement, API, bank pending, scan,
// notification, the user (§7.2.4).
int amountRank(MergeRow row) {
  switch (row.sourceKind) {
    case ExternalSourceKind.psd2:
      return row.status == ExternalRowStatus.pending ? 3 : 0;
    case ExternalSourceKind.statement:
      return 1;
    case ExternalSourceKind.api:
      return 2;
    case ExternalSourceKind.scan:
      return 4;
    case ExternalSourceKind.notification:
      return 5;
    case ExternalSourceKind.manual:
      return 6;
  }
}

// The order in which sources give a merged counterparty: scan, bank, statement, notification, API, the
// user. Scans carry the bank app's cleaned names.
int counterpartyRank(ExternalSourceKind kind) => const {
      ExternalSourceKind.scan: 0,
      ExternalSourceKind.psd2: 1,
      ExternalSourceKind.statement: 2,
      ExternalSourceKind.notification: 3,
      ExternalSourceKind.api: 4,
      ExternalSourceKind.manual: 5,
    }[kind]!;

// The order in which sources give a true event date: scan, bank, statement, API, notification, the user.
int eventDateRank(ExternalSourceKind kind) => const {
      ExternalSourceKind.scan: 0,
      ExternalSourceKind.psd2: 1,
      ExternalSourceKind.statement: 2,
      ExternalSourceKind.api: 3,
      ExternalSourceKind.notification: 4,
      ExternalSourceKind.manual: 5,
    }[kind]!;

// One source row as the merge sees it.
class MergeRow {
  const MergeRow({
    required this.pk,
    required this.sourcePk,
    required this.sourceKind,
    required this.status,
    required this.eventDate,
    this.eventTimeKnown = false,
    this.eventDateFromBooking = false,
    this.bookingDate,
    this.amount,
    this.originalAmount,
    this.originalCurrency,
    this.counterparty,
    this.merchantKey,
    this.note,
    this.mcc,
    required this.firstSeen,
  });

  final String pk;
  final String sourcePk;
  final ExternalSourceKind sourceKind;
  final ExternalRowStatus status;
  final DateTime eventDate;
  final bool eventTimeKnown;
  final bool eventDateFromBooking;
  final DateTime? bookingDate;
  final double? amount;
  final double? originalAmount;
  final String? originalCurrency;
  final String? counterparty;
  final String? merchantKey;
  final String? note;
  final int? mcc;
  final DateTime firstSeen;

  // Whether the user inserted it.
  bool get typed => sourceKind == ExternalSourceKind.manual;

  bool get fromBank => isBankKind(sourceKind);

  // The signed amount that tells the direction: the account amount, else the original one.
  double get directionAmount => amount ?? originalAmount ?? 0;

  // The same row with the amounts and the day that the user gave its transaction.
  MergeRow withEdits(EditedValues edits) => MergeRow(
        pk: pk,
        sourcePk: sourcePk,
        sourceKind: sourceKind,
        status: status,
        eventDate: edits.date ?? eventDate,
        eventTimeKnown: edits.date == null ? eventTimeKnown : edits.timeKnown,
        eventDateFromBooking: edits.date == null && eventDateFromBooking,
        bookingDate: bookingDate,
        amount: edits.amount ?? amount,
        originalAmount: edits.originalAmount ?? originalAmount,
        originalCurrency: originalCurrency,
        counterparty: counterparty,
        merchantKey: merchantKey,
        note: note,
        mcc: mcc,
        firstSeen: firstSeen,
      );
}

// Whether a source reads the bank's own books: a statement or the bank connection.
bool isBankKind(ExternalSourceKind kind) =>
    kind == ExternalSourceKind.statement || kind == ExternalSourceKind.psd2;

// Whether `scan` lists a payment by the day the bank booked it, as `bank` states it, more than a day after
// the payment. The day of the scan is then no day of the payment.
bool _isBookingDayOf(MergeRow bank, MergeRow scan) =>
    scan.sourceKind == ExternalSourceKind.scan &&
    bank.fromBank &&
    !bank.eventDateFromBooking &&
    bank.bookingDate != null &&
    dayGap(bank.bookingDate!, scan.eventDate) == 0 &&
    dayGap(bank.eventDate, scan.eventDate) > 1;

// Returns when the user inserted one of `rows`, or null when no row is the user's.
DateTime? typedAtOf(Iterable<MergeRow> rows) =>
    rows.where((r) => r.typed).map((r) => r.firstSeen).firstOrNull;

// Returns when Cashcaval first saw a transaction that was created at `dateCreated` and has `rows`. Its
// rows can be newer than the transaction, because a source may replace them.
DateTime firstSeenOf(DateTime dateCreated, Iterable<MergeRow> rows) =>
    rows.map((r) => r.firstSeen).fold(dateCreated, (a, b) => b.isBefore(a) ? b : a);

// The name a merchant shows: a rename rule's name, or the fallback name of its counterparty.
class MerchantName {
  const MerchantName(this.displayName, {this.ruleFk});
  final String? displayName;
  final String? ruleFk;
}

// The title and the note that the user picked when merging external transactions by hand (§7.2.5). They are kept as
// texts and not as the row they come from, because an import may replace that row: a pending payment gives way to its
// booked row.
class PickedTexts {
  const PickedTexts({this.counterparty, this.note});

  static const PickedTexts none = PickedTexts();

  // What the source printed, so that rename rules still apply to it. Null for a title that follows the sources.
  final String? counterparty;
  // Null for a note that follows the sources.
  final String? note;

  bool get isEmpty => counterparty == null && note == null;
}

// The values of an external transaction, merged from its rows (§7.2.4).
class MergedValues {
  const MergedValues({
    required this.status,
    required this.eventDate,
    required this.eventTimeKnown,
    required this.eventDateFromBooking,
    this.bookingDate,
    this.amount,
    this.originalAmount,
    this.originalCurrency,
    this.counterparty,
    this.merchantKey,
    this.displayName,
    this.renameRuleFk,
    this.note,
    this.mcc,
    required this.sourceKinds,
    required this.primaryRowFk,
    required this.sourcesDisagree,
    this.stated = EditedValues.none,
  });

  final ExternalRowStatus status;
  final DateTime eventDate;
  final bool eventTimeKnown;
  // True when no row gave a true event date, so the event date is the earliest booking date.
  final bool eventDateFromBooking;
  final DateTime? bookingDate;
  final double? amount;
  final double? originalAmount;
  final String? originalCurrency;
  final String? counterparty;
  final String? merchantKey;
  final String? displayName;
  final String? renameRuleFk;
  final String? note;
  final int? mcc;
  // Bit i is set when a row of ExternalSourceKind.values[i] belongs to the transaction.
  final int sourceKinds;
  // The row whose amount the transaction shows.
  final String primaryRowFk;
  final bool sourcesDisagree;
  // The amounts and the day of the payment as the bank connection or an API states them. They come before an edit.
  final EditedValues stated;

  // Whether a scan, and whether the bank's own books, reported it.
  bool get hasScan => sourceKinds & (1 << ExternalSourceKind.scan.index) != 0;
  bool get hasBank => ExternalSourceKind.values.any((k) => isBankKind(k) && sourceKinds & (1 << k.index) != 0);

  // Whether only the user reported it.
  bool get onlyTyped => sourceKinds == 1 << ExternalSourceKind.manual.index;

  double get directionAmount => amount ?? originalAmount ?? 0;

  // The same values under the merchant of `other`.
  MergedValues withMerchantOf(MergedValues other) => MergedValues(
        status: status,
        eventDate: eventDate,
        eventTimeKnown: eventTimeKnown,
        eventDateFromBooking: eventDateFromBooking,
        bookingDate: bookingDate,
        amount: amount,
        originalAmount: originalAmount,
        originalCurrency: originalCurrency,
        counterparty: other.counterparty,
        merchantKey: other.merchantKey,
        displayName: other.displayName,
        renameRuleFk: other.renameRuleFk,
        note: note,
        mcc: mcc,
        sourceKinds: sourceKinds,
        primaryRowFk: primaryRowFk,
        sourcesDisagree: sourcesDisagree,
        stated: stated,
      );

  // These values with what the user edited (§7.2.6), or what the bank connection or an API states about a value that
  // they edited. Either settles what the sources disagree on. A booking date before the edited day says nothing about
  // the payment.
  MergedValues withEdits(EditedValues all) {
    if (all.isEmpty) return this;
    EditedValues edits = all.settledBy(stated);
    return MergedValues(
      status: status,
      eventDate: edits.date ?? eventDate,
      eventTimeKnown: edits.date == null ? eventTimeKnown : edits.timeKnown,
      eventDateFromBooking: edits.date == null && eventDateFromBooking,
      bookingDate: edits.date != null && bookingDate != null && dayGap(edits.date!, bookingDate!) < 0
          ? null
          : bookingDate,
      amount: edits.amount ?? amount,
      originalAmount: edits.originalAmount ?? originalAmount,
      originalCurrency: originalCurrency,
      counterparty: counterparty,
      merchantKey: merchantKey,
      displayName: edits.name ?? displayName,
      renameRuleFk: edits.name == null ? renameRuleFk : null,
      note: edits.note == null ? note : (edits.note!.isEmpty ? null : edits.note),
      mcc: mcc,
      sourceKinds: sourceKinds,
      primaryRowFk: primaryRowFk,
      sourcesDisagree: sourcesDisagree && edits.amount == null && edits.originalAmount == null,
      stated: stated,
    );
  }
}

// Returns the merged values of an external transaction's rows. `names` gives a row's display name;
// `decimals` is the account's, for the "sources disagree" test. The texts that the user picked come before
// those of the sources.
MergedValues mergeValues(
  List<MergeRow> rows, {
  required MerchantName Function(MergeRow row) names,
  required int decimals,
  PickedTexts picked = PickedTexts.none,
}) {
  assert(rows.isNotEmpty);
  int byKey(MergeRow a, MergeRow b) => a.pk.compareTo(b.pk);
  List<MergeRow> byAmount = [...rows]..sort((a, b) {
      int rank = amountRank(a).compareTo(amountRank(b));
      return rank != 0 ? rank : byKey(a, b);
    });
  MergeRow? firstWith(bool Function(MergeRow row) test) => byAmount.where(test).firstOrNull;
  MergeRow? withAmount = firstWith((r) => r.amount != null);
  MergeRow? withOriginal = firstWith((r) => r.originalAmount != null);

  // Event date: a known time, else the first true event date, else the earliest booking date. A scan that
  // lists the payment by its booking day doesn't give one.
  List<MergeRow> byEvent = [
    for (MergeRow row in rows)
      if (!rows.any((bank) => _isBookingDayOf(bank, row))) row,
  ]..sort((a, b) {
      int rank = eventDateRank(a.sourceKind).compareTo(eventDateRank(b.sourceKind));
      return rank != 0 ? rank : byKey(a, b);
    });
  MergeRow? timed = byEvent.where((r) => r.eventTimeKnown).firstOrNull;
  MergeRow? trueEvent = byEvent.where((r) => !r.eventDateFromBooking).firstOrNull;
  DateTime eventDate;
  bool fromBooking = false;
  if (timed != null) {
    eventDate = timed.eventDate;
  } else if (trueEvent != null) {
    eventDate = trueEvent.eventDate;
  } else {
    fromBooking = true;
    eventDate = rows
        .map((r) => r.bookingDate ?? r.eventDate)
        .reduce((a, b) => a.isBefore(b) ? a : b);
  }

  DateTime? bookingDate = rows
          .where((r) =>
              r.sourceKind == ExternalSourceKind.psd2 && r.status == ExternalRowStatus.booked)
          .map((r) => r.bookingDate)
          .whereType<DateTime>()
          .firstOrNull ??
      rows
          .where((r) => r.sourceKind == ExternalSourceKind.statement)
          .map((r) => r.bookingDate)
          .whereType<DateTime>()
          .firstOrNull;

  ExternalRowStatus status;
  if (byAmount.first.status == ExternalRowStatus.voided) {
    status = ExternalRowStatus.voided;
  } else if (rows.any((r) => r.status == ExternalRowStatus.booked)) {
    status = ExternalRowStatus.booked;
  } else {
    status = ExternalRowStatus.pending;
  }

  List<MergeRow> byCounterparty = [...rows]..sort((a, b) {
      int rank = counterpartyRank(a.sourceKind).compareTo(counterpartyRank(b.sourceKind));
      return rank != 0 ? rank : byKey(a, b);
    });
  MergeRow? named = picked.counterparty != null
      ? _rowNamed(picked.counterparty!, byCounterparty)
      : byCounterparty.where((r) => (r.counterparty ?? "").trim() != "").firstOrNull;
  // The first rule hit in counterparty order wins; else the chosen counterparty's fallback name. A picked title
  // leaves the rules of the other names out.
  MerchantName name = const MerchantName(null);
  for (MergeRow row in picked.counterparty != null ? const <MergeRow>[] : byCounterparty) {
    if ((row.counterparty ?? "").trim() == "") continue;
    MerchantName candidate = names(row);
    if (candidate.ruleFk != null) {
      name = candidate;
      break;
    }
  }
  if (name.ruleFk == null && named != null) name = names(named);

  double halfMinor = 0.5 / pow(10, decimals);
  bool disagree = false;
  List<double> amounts = rows.map((r) => r.amount).whereType<double>().toList();
  for (double a in amounts) {
    if (amounts.any((b) => (a - b).abs() > halfMinor)) disagree = true;
  }
  Map<String, List<double>> originals = {};
  for (MergeRow row in rows) {
    if (row.originalAmount == null || row.originalCurrency == null) continue;
    originals.putIfAbsent(row.originalCurrency!.toLowerCase(), () => []).add(row.originalAmount!);
  }
  for (List<double> sameCurrency in originals.values) {
    for (double a in sameCurrency) {
      if (sameCurrency.any((b) => (a - b).abs() > 0.005)) disagree = true;
    }
  }

  int kinds = 0;
  for (MergeRow row in rows) {
    kinds |= 1 << row.sourceKind.index;
  }

  Iterable<MergeRow> trusted = byAmount.where((r) => isTrustedKind(r.sourceKind));
  MergeRow? dated = trusted.where((r) => r.eventTimeKnown).firstOrNull ??
      trusted.where((r) => !r.eventDateFromBooking).firstOrNull;

  return MergedValues(
    status: status,
    eventDate: eventDate,
    eventTimeKnown: timed != null,
    eventDateFromBooking: fromBooking,
    bookingDate: bookingDate,
    amount: withAmount?.amount,
    originalAmount: withOriginal?.originalAmount,
    originalCurrency: withOriginal?.originalCurrency,
    counterparty: named?.counterparty,
    merchantKey: named?.merchantKey,
    displayName: name.displayName,
    renameRuleFk: name.ruleFk,
    note: picked.note ??
        byCounterparty.map((r) => r.note).where((n) => (n ?? "").trim() != "").firstOrNull,
    mcc: rows.map((r) => r.mcc).whereType<int>().firstOrNull,
    sourceKinds: kinds,
    primaryRowFk: (withAmount ?? byAmount.first).pk,
    sourcesDisagree: disagree,
    stated: EditedValues(
      amount: trusted.map((r) => r.amount).nonNulls.firstOrNull,
      originalAmount: trusted.map((r) => r.originalAmount).nonNulls.firstOrNull,
      date: dated?.eventDate,
      timeKnown: dated?.eventTimeKnown ?? false,
    ),
  );
}

// Returns the row that has `counterparty`, or one that stands for it when an import has replaced that row.
MergeRow _rowNamed(String counterparty, List<MergeRow> rows) =>
    rows.where((r) => r.counterparty == counterparty).firstOrNull ??
    MergeRow(
      pk: "",
      sourcePk: "",
      sourceKind: ExternalSourceKind.psd2,
      status: rows.first.status,
      eventDate: rows.first.eventDate,
      counterparty: counterparty,
      merchantKey: merchantKeyOf(counterparty),
      firstSeen: rows.first.firstSeen,
    );

// An external transaction that a row may join: its merged values and the sources of its rows.
class MergeCandidate {
  MergeCandidate({
    required this.pk,
    required this.values,
    this.edits = EditedValues.none,
    this.rows = const [],
    this.gone = const [],
    required this.sourcePks,
    this.mergeLocked = false,
    this.deleted = false,
    required this.firstSeen,
    this.typedAt,
  });
  final String pk;
  // What its sources say.
  final MergedValues values;
  // What the user changed about it.
  final EditedValues edits;
  // Its rows, and those that the import took away from it.
  final List<MergeRow> rows;
  // Those that the import took away from it.
  final List<MergeRow> gone;
  final Set<String> sourcePks;
  // Whether the user split it and nothing says which half a new row belongs to. It then takes only a row that comes in
  // the place of one in `gone`.
  final bool mergeLocked;
  // Whether the user deleted it. It then takes only what is certainly the same payment (`_isDeletedOne`).
  final bool deleted;
  final DateTime firstSeen;
  // When the user inserted one of its rows. Null when no row is the user's.
  final DateTime? typedAt;

  // What another source may report about it, with what a pair costs that agrees with it: the values that the user
  // gave it, and those of its sources.
  late final List<(MergedValues, int)> readings = [
    if (!edits.isEmpty) (values.withEdits(edits), 0),
    (values, edits.hasFigures ? uneditedCost : 0),
  ];

  // The same transaction with other values.
  MergeCandidate withValues(MergedValues values) => MergeCandidate(
        pk: pk,
        values: values,
        sourcePks: sourcePks,
        firstSeen: firstSeen,
        typedAt: typedAt,
      );
}

// What the merge needs to know about the account.
class MergeContext {
  const MergeContext({
    required this.decimals,
    this.postingDelayDays = mergeMinimumPostingDelay,
    this.convert,
    this.linkedWorth = const {},
    this.scanned = ScannedDays.none,
    required this.names,
  });
  final int decimals;
  // The days that the account's scans read in full.
  final ScannedDays scanned;
  // The account's posting delay; the date rule uses at least mergeMinimumPostingDelay.
  final int postingDelayDays;
  // Converts an original amount into the account's currency at the rate of a day, or returns null
  // when no rate is known.
  final double? Function(double amount, String currency, DateTime day)? convert;
  // What the Cashcaval payments that external transactions without an amount are linked to say they are worth, by the
  // external transactions' keys. With a rate that the user typed, that is a better number than the day's.
  final Map<String, double> linkedWorth;
  // Gives a row's display name.
  final MerchantName Function(MergeRow row) names;

  double get halfMinor => 0.5 / pow(10, decimals);
}

// A row that fits an external transaction, at a cost: lower is a better pair.
class MergeFit {
  const MergeFit({required this.cost, required this.soft, this.proven = true});
  final double cost;
  // Whether the amounts agreed only after converting an original amount.
  final bool soft;
  // False for a pair under other names that only may be one payment.
  final bool proven;

  MergeFit costing(int more) => more == 0 ? this : MergeFit(cost: cost + more, soft: soft, proven: proven);
}

// Returns the cheapest of `found`, or null when there is none.
MergeFit? _cheapest(Iterable<MergeFit?> found) =>
    found.nonNulls.fold(null, (best, fit) => best == null || fit.cost < best.cost ? fit : best);

// Returns the seconds between two payments when both times are known, to rank pairs of equal cost. A
// pair without them comes after the others.
int _timeGap(DateTime a, bool aKnown, DateTime b, bool bKnown) =>
    aKnown && bKnown ? a.difference(b).inSeconds.abs() : 1 << 30;

int _dayOf(DateTime d) => DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/ 86400000;

// Returns the whole days from `a` to `b`, by local calendar date.
int dayGap(DateTime a, DateTime b) => _dayOf(b) - _dayOf(a);

// Returns how a row fits an external transaction (§7.2.1), or null when it doesn't: same direction,
// no row of the row's source yet, amounts and dates that agree, and merchants that agree. A row that the
// user inserted fits only what Cashcaval saw later, whatever the merchants say, when the amounts are equal
// and both event dates are true (§7.9.7). Money that comes in also fits when the bank's own books have it up to
// `longestBooking` days later.
//
// With `anyName`, a payment of a scan and one of the bank's own books fit whatever their merchants say, when
// the amounts are equal and neither is voided. The pair is `proven` when the scan read all the days in full on
// which the bank's payment can be, and lists it on the bank's day: the app then shows no other payment that it
// could be, unless another pair says so. A bank that states only the booking day may mean a payment of the days
// before. The day of the scan itself counts when the bank had listed the payment by then.
MergeFit? fits(MergeRow r, MergeCandidate e, MergeContext context, {bool anyName = false}) {
  MergedValues v = e.values;
  bool scan = r.sourceKind == ExternalSourceKind.scan;
  DateTime knownAt = scan ? e.firstSeen : r.firstSeen;
  if (anyName) {
    if (!(scan ? v.hasBank : r.fromBank && v.hasScan)) return null;
    if (r.status == ExternalRowStatus.voided || v.status == ExternalRowStatus.voided) return null;
  }
  if (e.sourcePks.contains(r.sourcePk)) return null;
  if ((r.directionAmount < 0) != (v.directionAmount < 0)) return null;
  if (_seenBeforeTyped(r.typed ? r.firstSeen : e.typedAt, r.typed ? e.firstSeen : r.firstSeen)) {
    return null;
  }

  // Amounts: equal account amounts, or equal original amounts in one currency, or, when one side has
  // only an original amount, that amount converted at the day's rate within `softAmountTolerance`.
  double amountGap;
  bool exact = true;
  bool soft = false;
  bool far = false;
  bool accountsEqual = r.amount != null &&
      v.amount != null &&
      (r.amount! - v.amount!).abs() <= context.halfMinor;
  bool originalsEqual = r.originalAmount != null &&
      v.originalAmount != null &&
      (r.originalCurrency ?? "").toLowerCase() == (v.originalCurrency ?? "").toLowerCase() &&
      (r.originalAmount! - v.originalAmount!).abs() <= 0.005;
  if (accountsEqual) {
    amountGap = (r.amount! - v.amount!).abs();
  } else if (originalsEqual) {
    amountGap = 0;
  } else {
    exact = false;
    double? converted;
    double? other;
    if (r.amount == null && r.originalAmount != null && v.amount != null) {
      converted = context.convert?.call(r.originalAmount!, r.originalCurrency ?? "", r.eventDate);
      other = v.amount;
    } else if (v.amount == null && v.originalAmount != null && r.amount != null) {
      converted = context.linkedWorth[e.pk] ??
          context.convert?.call(v.originalAmount!, v.originalCurrency ?? "", v.eventDate);
      other = r.amount;
    }
    if (converted == null || other == null || other == 0) return null;
    amountGap = (converted - other).abs();
    if (amountGap > softAmountTolerance * other.abs()) return null;
    soft = true;
    far = amountGap > closeAmountTolerance * other.abs();
  }

  // Dates: true event dates within a day; a booking date within the posting delay after the event;
  // two booking dates within two days. A scan may also list the payment by the day the bank booked it. That
  // takes a scan that read the day of the payment in full and doesn't have it there: otherwise the row of the
  // booking day is as likely another payment.
  int delay = max(context.postingDelayDays, mergeMinimumPostingDelay);
  bool proven = true;
  int gap;
  // The user types the day on which money was sent, and the bank's own books have the day on which it arrived.
  int arrival = dayGap(v.eventDate, r.eventDate);
  bool arrived = !anyName &&
      exact &&
      v.onlyTyped &&
      r.fromBank &&
      r.directionAmount > 0 &&
      arrival >= 0 &&
      arrival <= longestBooking;
  if (arrived) {
    gap = arrival;
  } else if (!r.eventDateFromBooking && !v.eventDateFromBooking) {
    gap = dayGap(v.eventDate, r.eventDate);
    if (anyName) {
      if (gap != 0) return null;
      proven = context.scanned.contains(r.eventDate, knownAt: knownAt);
    } else if (gap.abs() > 1) {
      DateTime? booked = scan ? v.bookingDate : (r.fromBank && v.hasScan ? r.bookingDate : null);
      if (booked == null || dayGap(booked, scan ? r.eventDate : v.eventDate) != 0) return null;
      if (!context.scanned.contains(scan ? v.eventDate : r.eventDate)) return null;
      gap = bookingDayCost;
    }
  } else if (r.eventDateFromBooking && v.eventDateFromBooking) {
    gap = dayGap(v.eventDate, r.eventDate);
    if (anyName || gap.abs() > 2) return null;
  } else {
    DateTime booking = r.eventDateFromBooking ? r.eventDate : v.eventDate;
    DateTime event = r.eventDateFromBooking ? v.eventDate : r.eventDate;
    gap = dayGap(event, booking);
    if (gap < -1 || gap > delay) return null;
    if (anyName) {
      proven = gap == 0 &&
          context.scanned.containsAll(booking.subtract(Duration(days: min(delay, mergeCandidateDays))), booking,
              knownAt: knownAt);
    }
  }

  // Merchants: equal display names, similar keys, or one side without a merchant. Nobody types a merchant
  // the way a bank prints it, so a typed row with true dates needs none.
  String rowName = (context.names(r).displayName ?? "").trim().toLowerCase();
  String txName = (v.displayName ?? "").trim().toLowerCase();
  double similarity = (r.merchantKey ?? "") == "" || (v.merchantKey ?? "") == ""
      ? 0
      : textSimilarity(r.merchantKey!, v.merchantKey!);
  bool namesEqual = rowName != "" && rowName == txName;
  bool noMerchant = (r.merchantKey ?? "") == "" || (v.merchantKey ?? "") == "";
  bool anyMerchant = exact &&
      (noMerchant ||
          arrived ||
          ((r.typed || v.onlyTyped) && !r.eventDateFromBooking && !v.eventDateFromBooking));
  if (anyName) {
    if (!exact) return null;
  } else if (soft) {
    if (similarity < merchantSimilarityThreshold) return null;
    if (far) {
      int bankAfterPayment =
          r.amount == null ? dayGap(r.eventDate, v.eventDate) : dayGap(v.eventDate, r.eventDate);
      if (bankAfterPayment < 0) return null;
      if (!namesEqual && !_nearlyEqual(r.merchantKey!, v.merchantKey!)) return null;
    }
  } else if (!namesEqual && similarity < merchantSimilarityThreshold && !anyMerchant) {
    return null;
  }
  if (namesEqual) similarity = max(similarity, 1.0);

  return MergeFit(cost: gap.abs() + amountGap / 100 - 3 * similarity, soft: soft, proven: proven);
}

// Returns how a row fits an external transaction as the user edited it, or as its sources report it (`fits`).
MergeFit? _fitsReading(MergeRow r, MergeCandidate e, MergeContext context) => _cheapest([
      for ((MergedValues, int) reading in e.readings)
        fits(r, e.withValues(reading.$1), context)?.costing(reading.$2),
    ]);

// Returns how a row fits an external transaction by its merged values (`_fitsReading`), or else by what one of its
// rows says. The transaction shows one name and one day, but its sources may print others: the bank's app calls a
// payment "Card Refund" that the statement lists under a person. A row of the bank's own books, and one that the
// import took away, lends its day too, because the next row of its kind states the same one. Another kind of row lends
// its name alone. The amounts have to be equal, without a conversion, and a name that the user typed says nothing.
MergeFit? fitsAnyRow(MergeRow r, MergeCandidate e, MergeContext context) {
  MergeFit? fit = _fitsReading(r, e, context);
  if (fit != null) return fit;
  bool near(double? a, double? b) => a != null && b != null && (a - b).abs() <= max(context.halfMinor, 0.005);
  EditedValues edits = e.edits.settledBy(e.values.stated);
  List<MergeFit?> found = [];
  for (MergeRow own in e.rows) {
    if (own.typed || (own.merchantKey ?? "") == "") continue;
    bool sameCalendar = own.fromBank || own.sourcePk == r.sourcePk;
    for ((MergedValues, int) reading in e.readings) {
      MergedValues values = reading.$1;
      if (!near(r.amount, own.amount) &&
          !near(r.amount, values.amount) &&
          !near(r.originalAmount, own.originalAmount) &&
          !near(r.originalAmount, values.originalAmount)) {
        continue;
      }
      MergeRow said = identical(values, e.values) ? own : own.withEdits(edits);
      MergedValues alone = mergeValues([said], names: context.names, decimals: context.decimals);
      MergeFit? byOwn = fits(r, e.withValues(sameCalendar ? alone : values.withMerchantOf(alone)), context);
      if (byOwn != null && !byOwn.soft) found.add(byOwn.costing(reading.$2));
    }
  }
  return _cheapest(found);
}

// Whether a row takes the place of one that the import took away from an external transaction: the two say the same
// about the payment.
bool _replacesGone(MergeRow r, MergeCandidate e, MergeContext context) => e.gone.any((MergeRow row) {
      MergedValues alone = mergeValues([row], names: context.names, decimals: context.decimals);
      MergeFit? fit = fits(r, e.withValues(alone), context);
      return fit != null && !fit.soft;
    });

// Whether a row is a payment that the user deleted, for one that fits it (`fitsAnyRow`). A deletion must not take another
// payment with it, such as the next one of the same amount at the same shop. So the row is of the same day, or the bank
// booked it on that day or within the posting delay after it. The merchants have to be known and agree too, unless the
// row takes the place of one that its source no longer lists.
bool _isDeletedOne(MergeRow r, MergeCandidate e, MergeContext context) {
  int delay = max(context.postingDelayDays, mergeMinimumPostingDelay);
  bool sameDay(MergedValues v) {
    int gap = dayGap(v.eventDate, r.eventDate);
    if (r.eventDateFromBooking == v.eventDateFromBooking) return gap == 0;
    int booked = r.eventDateFromBooking ? gap : -gap;
    return booked >= 0 && booked <= delay;
  }

  bool sameMerchant(MergedValues v) {
    if ((r.merchantKey ?? "") == "" || (v.merchantKey ?? "") == "") return false;
    String name = (context.names(r).displayName ?? "").trim().toLowerCase();
    return (name != "" && name == (v.displayName ?? "").trim().toLowerCase()) ||
        textSimilarity(r.merchantKey!, v.merchantKey!) >= merchantSimilarityThreshold;
  }

  List<MergedValues> said = [
    for ((MergedValues, int) reading in e.readings) reading.$1,
    for (MergeRow row in e.rows)
      if (!row.typed) mergeValues([row], names: context.names, decimals: context.decimals),
  ];
  return said.any(sameDay) && (said.any(sameMerchant) || _replacesGone(r, e, context));
}

// Whether each word of the shorter merchant is in the other one, give or take an ending of two letters: "carrefour
// hypermarke" and "carrefour hypermarket", but not "book" and "booknook".
bool _nearlyEqual(String a, String b) {
  Set<String> left = similarityWords(a);
  Set<String> right = similarityWords(b);
  if (left.length > right.length) (left, right) = (right, left);
  return left.isNotEmpty &&
      left.every((word) => right.any((other) =>
          (word.length - other.length).abs() <= 2 &&
          (word.startsWith(other) || other.startsWith(word))));
}

// Whether something first seen at `seen` was already in the list when the user inserted a row at
// `typedAt`. The user then saw it, so the inserted row is another payment.
bool _seenBeforeTyped(DateTime? typedAt, DateTime seen) =>
    typedAt != null && !seen.isAfter(typedAt);

// Where one row of a batch goes: into an existing external transaction, or into a new one with the
// key "e-" + the row's key.
class MergeAssignment {
  const MergeAssignment(this.row, this.externalTransactionPk, {required this.isNew});
  final MergeRow row;
  final String externalTransactionPk;
  final bool isNew;
}

// Returns the key of the external transaction a row founds.
String foundedTransactionKey(MergeRow row) => "e-" + row.pk;

const String _splitMark = "-split-";

// Returns the key of the external transaction that the user splits off `from`, with `rowPk` as its first row. It names
// the other half, so that an import knows whether both are still there.
String splitTransactionKey(String from, String rowPk) => "$from$_splitMark$rowPk";

// Returns those of `keys` that were one external transaction with `pk` before the user split it, without `pk`. Null when
// one of them is gone, or when the keys don't say, as after a split by Cashcaval up to 7.4.0.
Set<String>? otherHalvesOf(String pk, Iterable<String> keys) {
  String root(String key) => key.split(_splitMark).first;
  Set<String> family = {for (String key in keys) if (root(key) == root(pk)) key};
  for (String key in family) {
    int at = key.lastIndexOf(_splitMark);
    if (at != -1 && !family.contains(key.substring(0, at))) return null;
  }
  return family.length < 2 ? null : family.difference({pk});
}

// Assigns the rows of one import, all from one source, to external transactions (§7.2.2). Rows try
// `preferred` first (the transactions the import emptied, so their keys, links and decisions
// stay), then `candidates`. Each pass takes the cheapest pairs first, each row and each transaction
// once; ties go to a transaction that the user didn't delete, then to the closest times when both are known, then by row
// date, row key and transaction key. A locked transaction takes only what replaces a row that it lost, and a deleted
// one only what is certainly the same payment. Rows left over found new transactions.
List<MergeAssignment> assignBatch(
  List<MergeRow> rows,
  List<MergeCandidate> candidates,
  MergeContext context, {
  List<MergeCandidate> preferred = const [],
}) {
  List<MergeAssignment> result = [];
  Set<String> placed = {};
  Set<String> taken = {};
  for (List<MergeCandidate> pool in [preferred, candidates]) {
    List<(MergeRow, MergeCandidate, double)> pairs = [];
    for (MergeRow row in rows) {
      if (placed.contains(row.pk)) continue;
      for (MergeCandidate candidate in pool) {
        if (taken.contains(candidate.pk)) continue;
        if (candidate.readings
            .every((reading) => dayGap(reading.$1.eventDate, row.eventDate).abs() > mergeCandidateDays)) {
          continue;
        }
        if (candidate.mergeLocked && !_replacesGone(row, candidate, context)) continue;
        MergeFit? fit = fitsAnyRow(row, candidate, context);
        if (fit == null || (candidate.deleted && !_isDeletedOne(row, candidate, context))) continue;
        pairs.add((row, candidate, fit.cost));
      }
    }
    pairs.sort((a, b) {
      int c = a.$3.compareTo(b.$3);
      if (c != 0) return c;
      if (a.$2.deleted != b.$2.deleted) return a.$2.deleted ? 1 : -1;
      int gap((MergeRow, MergeCandidate, double) p) => _timeGap(
          p.$1.eventDate, p.$1.eventTimeKnown, p.$2.values.eventDate, p.$2.values.eventTimeKnown);
      c = gap(a).compareTo(gap(b));
      if (c != 0) return c;
      c = a.$1.eventDate.compareTo(b.$1.eventDate);
      if (c != 0) return c;
      c = a.$1.pk.compareTo(b.$1.pk);
      if (c != 0) return c;
      return a.$2.pk.compareTo(b.$2.pk);
    });
    for ((MergeRow, MergeCandidate, double) pair in pairs) {
      if (placed.contains(pair.$1.pk) || taken.contains(pair.$2.pk)) continue;
      placed.add(pair.$1.pk);
      taken.add(pair.$2.pk);
      result.add(MergeAssignment(pair.$1, pair.$2.pk, isNew: false));
    }
  }
  for (MergeRow row in rows) {
    if (placed.contains(row.pk)) continue;
    result.add(MergeAssignment(row, foundedTransactionKey(row), isNew: true));
  }
  return result;
}

// An external transaction as consolidation sees it: its rows and whether the user locked it.
class ConsolidationEntry {
  ConsolidationEntry({
    required this.pk,
    required this.rows,
    required this.values,
    this.edits = EditedValues.none,
    this.mergeLocked = false,
    required this.dateCreated,
    this.linkedTo,
    this.linkedByUser = false,
    this.deletedAt,
  });
  final String pk;
  List<MergeRow> rows;
  // What its sources say.
  final MergedValues values;
  // What the user changed about it.
  final EditedValues edits;
  // What it shows.
  late final MergedValues shown = values.withEdits(edits);
  final bool mergeLocked;
  final DateTime dateCreated;
  // The key of the Cashcaval entry it is linked to. Null when it has none.
  final String? linkedTo;
  // Whether the user made that link, or the app by itself.
  final bool linkedByUser;
  // When the user deleted it. Null when they didn't.
  final DateTime? deletedAt;

  Set<String> get sourcePks => rows.map((r) => r.sourcePk).toSet();
  DateTime get firstSeen => firstSeenOf(dateCreated, rows);
  DateTime? get typedAt => typedAtOf(rows);
}

// Two external transactions that are one: `absorbed` moves its rows into `survivor` and goes.
class ConsolidationMerge {
  const ConsolidationMerge(this.survivor, this.absorbed);
  final String survivor;
  final String absorbed;
}

// Finds the external transactions of one account that describe the same purchase (§7.2.3): pairs
// that are not merge-locked, share no source, and where every row of the one with fewer rows fits
// the other. Takes the cheapest pairs first, by the cost of their primary rows, and among equal ones
// the closest times when both are known. The survivor is the one created first, then the one with the
// smaller key.
//
// When no pair is left, a payment of a scan and one of the bank's own books are one whatever their merchants
// say, as long as the scan proves it (`_certainPairs`): the bank's app often prints another name than the
// statement. Two that are locked or linked to different Cashcaval entries are not merged. They still count as
// what the other may be, unless the user made both links.
//
// One that the user deleted merges with one that Cashcaval saw only after that, when the two are certainly the same
// payment (`_isDeletedOne`). One that was in the list then is what the user kept, such as the other one of a payment
// that was listed twice.
List<ConsolidationMerge> findConsolidations(
  List<ConsolidationEntry> entries,
  MergeContext context,
) {
  List<ConsolidationMerge> merges = _consolidationPairs(entries, context, anyName: false);
  return merges.isNotEmpty ? merges : _consolidationPairs(entries, context, anyName: true);
}

List<ConsolidationMerge> _consolidationPairs(
  List<ConsolidationEntry> entries,
  MergeContext context, {
  required bool anyName,
}) {
  // Sorted by date, so each entry meets only the ones within the candidate window after it.
  List<ConsolidationEntry> sorted = [...entries]..sort((a, b) {
      int c = a.shown.eventDate.compareTo(b.shown.eventDate);
      return c != 0 ? c : a.pk.compareTo(b.pk);
    });
  List<(ConsolidationEntry, ConsolidationEntry, double)> pairs = [];
  List<(String bank, String scan, bool proven)> options = [];
  for (int i = 0; i < sorted.length; i++) {
    for (int j = i + 1; j < sorted.length; j++) {
      ConsolidationEntry first = sorted[i];
      ConsolidationEntry second = sorted[j];
      if (dayGap(first.shown.eventDate, second.shown.eventDate) > mergeCandidateDays) break;
      // Each pair keeps the smaller key first, so the order of equal costs is the same everywhere.
      bool firstSmaller = first.pk.compareTo(second.pk) < 0;
      ConsolidationEntry a = firstSmaller ? first : second;
      ConsolidationEntry b = firstSmaller ? second : first;
      if (a.rows.isEmpty || b.rows.isEmpty) continue;
      if (a.sourcePks.intersection(b.sourcePks).isNotEmpty) continue;
      bool linkedApart = a.linkedTo != null && b.linkedTo != null && a.linkedTo != b.linkedTo;
      if (anyName && linkedApart && a.linkedByUser && b.linkedByUser) continue;
      // With `anyName`, two that can't be merged may still be one payment, so the pair counts as an option.
      bool oneDeleted = (a.deletedAt == null) != (b.deletedAt == null);
      bool mergeable = !a.mergeLocked && !b.mergeLocked && !(anyName && (linkedApart || oneDeleted));
      if (oneDeleted) {
        ConsolidationEntry deleted = a.deletedAt != null ? a : b;
        ConsolidationEntry listed = identical(deleted, a) ? b : a;
        mergeable = mergeable && !listed.linkedByUser && listed.firstSeen.isAfter(deleted.deletedAt!);
      }
      if (!mergeable && !anyName) continue;
      if (_seenBeforeTyped(a.typedAt, b.firstSeen) || _seenBeforeTyped(b.typedAt, a.firstSeen)) {
        continue;
      }
      ConsolidationEntry fewer = a.rows.length <= b.rows.length ? a : b;
      ConsolidationEntry more = identical(fewer, a) ? b : a;
      MergeCandidate target = MergeCandidate(
        pk: more.pk,
        values: more.values,
        edits: more.edits,
        rows: more.rows,
        sourcePks: more.sourcePks,
        firstSeen: more.firstSeen,
        typedAt: more.typedAt,
      );
      // Under two names, the amount and the day are all that speaks for a pair, so what the user edited counts alone. A
      // payment that they gave another amount isn't one of the old amount.
      EditedValues edits = fewer.edits.settledBy(fewer.values.stated);
      MergeCandidate shown = target.withValues(more.shown);
      MergeFit? fitOf(MergeRow row) => anyName
          ? fits(row.withEdits(edits), shown, context, anyName: true)
          : !edits.hasFigures
          ? fitsAnyRow(row, target, context)
          : _cheapest([
              fitsAnyRow(row.withEdits(edits), target, context),
              fitsAnyRow(row, target, context)?.costing(uneditedCost),
            ]);
      List<MergeFit?> found = [for (MergeRow row in fewer.rows) fitOf(row)];
      mergeable = mergeable && !found.contains(null);
      if (mergeable && oneDeleted) {
        ConsolidationEntry deleted = a.deletedAt != null ? a : b;
        MergeCandidate gone = MergeCandidate(
          pk: deleted.pk,
          values: deleted.values,
          edits: deleted.edits,
          rows: deleted.rows,
          sourcePks: deleted.sourcePks,
          firstSeen: deleted.firstSeen,
          typedAt: deleted.typedAt,
        );
        mergeable = (identical(deleted, a) ? b : a).rows.every((row) => _isDeletedOne(row, gone, context));
      }
      if (anyName && found.any((fit) => fit != null)) {
        bool proven = mergeable && found.every((fit) => fit!.proven);
        options.add(a.values.hasScan ? (b.pk, a.pk, proven) : (a.pk, b.pk, proven));
      }
      if (!mergeable) continue;
      MergeRow primary = fewer.rows.firstWhere((r) => r.pk == fewer.values.primaryRowFk,
          orElse: () => fewer.rows.first);
      double cost = fitOf(primary)!.cost;
      pairs.add((a, b, cost));
    }
  }
  if (anyName) {
    Map<String, String> certain = _certainPairs(options);
    pairs.retainWhere((pair) => certain[pair.$1.pk] == pair.$2.pk || certain[pair.$2.pk] == pair.$1.pk);
  }
  pairs.sort((x, y) {
    int c = x.$3.compareTo(y.$3);
    if (c != 0) return c;
    // Of equal ones, the pair without a deleted one comes first.
    int deleted((ConsolidationEntry, ConsolidationEntry, double) p) =>
        (p.$1.deletedAt == null ? 0 : 1) + (p.$2.deletedAt == null ? 0 : 1);
    c = deleted(x).compareTo(deleted(y));
    if (c != 0) return c;
    int gap((ConsolidationEntry, ConsolidationEntry, double) p) => _timeGap(
        p.$1.shown.eventDate, p.$1.shown.eventTimeKnown, p.$2.shown.eventDate, p.$2.shown.eventTimeKnown);
    c = gap(x).compareTo(gap(y));
    if (c != 0) return c;
    c = x.$1.pk.compareTo(y.$1.pk);
    return c != 0 ? c : x.$2.pk.compareTo(y.$2.pk);
  });
  Set<String> used = {};
  List<ConsolidationMerge> merges = [];
  for ((ConsolidationEntry, ConsolidationEntry, double) pair in pairs) {
    if (used.contains(pair.$1.pk) || used.contains(pair.$2.pk)) continue;
    used.add(pair.$1.pk);
    used.add(pair.$2.pk);
    ConsolidationEntry a = pair.$1;
    ConsolidationEntry b = pair.$2;
    int byAge = a.dateCreated.compareTo(b.dateCreated);
    bool aSurvives = byAge < 0 || (byAge == 0 && a.pk.compareTo(b.pk) < 0);
    merges.add(aSurvives ? ConsolidationMerge(a.pk, b.pk) : ConsolidationMerge(b.pk, a.pk));
  }
  return merges;
}

// Returns the scan's payment that each payment of the bank's is for certain, by key. Each of `options` is a
// payment of the bank's, one of a scan's that it may be, and whether the two can be merged and the scan shows
// every payment that the bank's one may be.
//
// With such a scan, the only option of a payment of the bank's is that payment, unless it is the only option of
// another one too. A payment that has found its own leaves the options of the others: of two equal withdrawals
// four days apart, the bank's later booking may be either, until the earlier booking has taken the earlier one.
Map<String, String> _certainPairs(List<(String bank, String scan, bool proven)> options) {
  Map<String, String> certain = {};
  while (true) {
    Set<String> gone = certain.values.toSet();
    Map<String, List<(String, bool)>> left = {};
    for (var (String bank, String scan, bool proven) in options) {
      if (certain.containsKey(bank) || gone.contains(scan)) continue;
      left.putIfAbsent(bank, () => []).add((scan, proven));
    }
    Map<String, List<(String, bool)>> onlyOptionOf = {};
    left.forEach((bank, scans) {
      if (scans case [(String scan, bool proven)]) onlyOptionOf.putIfAbsent(scan, () => []).add((bank, proven));
    });
    int before = certain.length;
    onlyOptionOf.forEach((scan, banks) {
      if (banks case [(String bank, true)]) certain[bank] = scan;
    });
    if (certain.length == before) return certain;
  }
}

// Returns a row's merchant key, from its counterparty.
String? merchantKeyOf(String? counterparty) {
  if (counterparty == null || counterparty.trim() == "") return null;
  String key = normalizeMerchant(counterparty);
  return key == "" ? null : key;
}
