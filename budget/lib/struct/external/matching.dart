import 'dart:math';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/merge.dart' show dayGap, softAmountTolerance;
import 'package:budget/struct/merchantNames.dart' show textSimilarity;
import 'package:budget/struct/renameRules.dart' show looksLikePerson;

// The matching engine (docs/features/external-accounts.md §7.4): pairs the external transactions of
// one account with the Cashcaval entries of its wallet, in passes. Pure Dart over plain inputs, so it
// runs in an isolate and in tests without a database. matchRunner.dart loads the inputs and writes
// the results.

// Pass windows, in days of Cashcaval date minus event date.
const int exactNearDays = 4;
const int exactFarDays = 12;
const int groupDays = 3;
const int amountDiffersDays = 2;
// The pass that proposes an entry with another amount.
const int amountDiffersPass = 5;
// The passes for estimates: an entry whose estimate is close to the bank's amount, and one that a row without an
// amount in the account's currency is linked to already.
const int estimatePass = 9;
const int openEntryPass = 10;
// The pass for a payment that only one side states in another currency, when nothing else fits.
const int otherCurrencyPass = 11;
// The pass for a row that has the amount of an entry together with its fees and what came back.
const int netPass = 12;
// The pass for money in that is exactly what an older purchase comes to. It goes after every other one.
const int refundByAmountPass = 13;
// Whether a suggestion of a pass has another amount than the external transaction.
bool proposesAnotherAmount(int? pass) =>
    pass == amountDiffersPass || pass == estimatePass || pass == openEntryPass || pass == otherCurrencyPass;

// How far a bank's amount may be from an estimate that it is suggested for.
const double estimateShare = 0.10;
// How far the amounts may be apart when one side states another currency and the names agree: the margin of a card that
// converts for the shop, and a tip.
const double otherCurrencyShare = 0.25;
const int otherAccountDays = 4;
const int transferPairDays = 3;
// How far the due date of a pending entry may lie from the payment, before or after it: within
// markPaidDays with a close amount, and within markPaidWordDays when only the names agree.
const int markPaidDays = 7;
const int markPaidWordDays = 3;
const int refundDays = 90;
// How many days after a purchase its refund may come when only the amount says that it is one.
const int refundByAmountDays = 60;
// How many days after its payment a refund that cancels it out may come (cancelledPairs.dart).
const int pairDays = 3;
const int pairPass = 8;
const double pairSimilarity = 0.5;
// The kind hints of rows that are no purchase and no refund of one.
const Set<String> _notCancellable = {
  "transfer",
  "atm",
  "exchange",
  "topup",
  "interest",
  "tax",
  "cashback",
  "settleUp",
};
// The kind hints of money in that gives no purchase back. A transfer can: a shop may send the money back by one.
final Set<String> _noRefund = _notCancellable.difference({"transfer"});
// The automatic rule's gap window and margin.
const int autoLinkEarliestGap = -3;
const int autoLinkLatestGap = 2;
const double autoLinkMargin = 1.0;
const double autoLinkSimilarity = 0.5;
// Group and split searches skip windows with more candidates than this.
const int subsetSearchLimit = 14;

class MatchAccount {
  const MatchAccount({
    required this.pk,
    required this.walletPk,
    required this.currency,
    required this.autoLink,
    required this.decimals,
  });
  final String pk;
  final String walletPk;
  final String currency;
  final bool autoLink;
  final int decimals;
}

// An external transaction the engine looks at: not voided, on or after Match from, and without a
// decision that settles it.
class MatchExternal {
  const MatchExternal({
    required this.pk,
    required this.eventDate,
    this.timeKnown = false,
    required this.amount,
    this.bookingDate,
    this.displayName,
    this.counterparty,
    this.note,
    this.merchantKey,
    this.groupRef,
    this.kindHint,
    this.rejected = const {},
    this.suggestOnly = false,
    this.originalAmount,
    this.originalCurrency,
    this.estimate,
  });
  final String pk;
  final DateTime eventDate;
  // Whether eventDate holds the time of the payment, not only its day.
  final bool timeKnown;
  final double? amount;
  final DateTime? bookingDate;
  final String? displayName;
  final String? counterparty;
  final String? note;
  final String? merchantKey;
  final String? groupRef;
  final String? kindHint;
  // Entry keys the user turned down for this external transaction.
  final Set<String> rejected;
  // Whether the engine may only propose: the row was half of a pair that no longer holds, and the user
  // decides what becomes of it.
  final bool suggestOnly;
  // What was paid, when a source names it, and its lower-case currency.
  final double? originalAmount;
  final String? originalCurrency;
  // What that is worth in the account's currency at the rate of its day, while `amount` is null.
  final double? estimate;

  String get text => [displayName, counterparty, note].whereType<String>().join(" ");

  // Whether the counterparty looks like a person: a transfer or settle-up from 2–4 alphabetic words.
  // Money from friends is a settle-up, never a refund.
  bool get fromPerson =>
      looksLikePerson(merchantKey ?? counterparty ?? "", counterparty: counterparty, kindHint: kindHint);

  // Whether pass 13 looks for the purchase that this money gives back.
  bool get mayGiveBack =>
      (amount ?? originalAmount ?? 0) > 0 && !_noRefund.contains(kindHint) && !fromPerson && !rejected.contains(notARefundKey);
}

// A Cashcaval entry: a plain transaction ("t:<pk>") or a composite ("c:<pk>") with its total.
class MatchEntry {
  const MatchEntry({
    required this.key,
    required this.walletPk,
    required this.date,
    required this.total,
    required this.name,
    this.note = "",
    this.composite = false,
    this.originalAmount,
    this.originalCurrency,
    this.estimated = false,
    this.fromBank = false,
    this.income,
    this.linked = const [],
    this.purchaseWalletPks = const {},
  });
  final String key;
  final String walletPk;
  final DateTime date;
  final double total;
  final String name;
  final String note;
  final bool composite;
  // What was paid in another currency, when the entry has it, and that currency.
  final double? originalAmount;
  final String? originalCurrency;
  // Whether `total` is an estimate, which the bank's amount replaces.
  final bool estimated;
  // Whether `total` came from the bank, which may still correct it.
  final bool fromBank;
  // The direction of an entry whose amount is still 0. Null follows the amount's sign.
  final bool? income;
  // The fees and the money that came back that day (entryNet.dart): the key of each one's own entry, and its amount.
  final List<(String, double)> linked;
  // The accounts that take part in the purchase that this is one account's part of. Empty for any other entry. The part
  // stays with its purchase: nothing combines it with other entries, or moves it into another one of these accounts.
  final Set<String> purchaseWalletPks;

  String get text => note.isEmpty ? name : "$name $note";
}

// A pending entry of the wallet: an unpaid upcoming, subscription or repetitive transaction, dated on its
// due date. Linking one marks it paid, so the engine only ever suggests it.
class MatchDue extends MatchEntry {
  const MatchDue({
    required super.key,
    required super.date,
    required double amount,
    required super.name,
    super.walletPk = "",
    super.originalAmount,
    super.originalCurrency,
    super.estimated,
    this.transfer = false,
    super.income,
  }) : super(total: amount);
  // Whether it is a leg of a transfer between two Cashcaval accounts.
  final bool transfer;

  bool get outgoing => income == null ? total.isNegative : !income!;
}

// An unlinked external transaction of another linked account, for transfer suggestions.
class MatchOtherExternal {
  const MatchOtherExternal({
    required this.pk,
    required this.accountPk,
    required this.currency,
    required this.eventDate,
    required this.amount,
    this.kindHint,
  });
  final String pk;
  final String accountPk;
  final String currency;
  final DateTime eventDate;
  final double amount;
  final String? kindHint;
}

// Returns the days between an external transaction and one of another account that can be the two sides of one
// transfer, or null when they can't be: opposite amounts within transferPairDays, or an exchange on the same day.
int? transferGap(MatchAccount account, MatchExternal x, MatchOtherExternal other) {
  double amount = x.amount ?? 0;
  if (amount == 0 || other.amount.isNegative == amount.isNegative) return null;
  int gap = dayGap(x.eventDate, other.eventDate);
  bool fits = other.currency == account.currency
      ? (other.amount + amount).abs() < 0.5 / pow(10, account.decimals) && gap.abs() <= transferPairDays
      : gap == 0 && (other.kindHint == "exchange" || x.kindHint == "exchange");
  return fits ? gap : null;
}

// An earlier debit of the account that is linked to a Cashcaval entry, for refund suggestions.
class MatchPastDebit {
  const MatchPastDebit({
    required this.merchantKey,
    required this.eventDate,
    required this.amount,
    required this.entryKey,
    this.originalAmount,
    this.originalCurrency,
  });
  final String merchantKey;
  final DateTime eventDate;
  final double amount;
  final String entryKey;
  // What was paid, when a source names it, and its lower-case currency.
  final double? originalAmount;
  final String? originalCurrency;

  // The size of the debit and of a credit in one currency: the original one when both have the same, else the account's.
  // Null when they don't compare.
  (double, double)? comparedWith(MatchExternal credit) {
    if (originalAmount != null && credit.originalAmount != null && originalCurrency == credit.originalCurrency) {
      return (originalAmount!.abs(), credit.originalAmount!.abs());
    }
    return credit.amount == null ? null : (amount.abs(), credit.amount!.abs());
  }
}

// Something that was bought and hasn't come back yet, for pass 13: a transaction, an item of a composite ("t:<pk>"), or a
// whole composite ("c:<pk>").
class MatchPurchase {
  const MatchPurchase({
    required this.key,
    this.compositePk,
    required this.date,
    required this.walletPk,
    required this.names,
    required this.nets,
    this.originalCurrency,
    this.partly = false,
  });
  final String key;
  // The composite that it is, or is an item of.
  final String? compositePk;
  final DateTime date;
  final String walletPk;
  // Its name, and for an item also the one of the composite.
  final List<String> names;
  // What it comes to with its fees and what came back (netOf in transactionLinks.dart), unsigned, by lower-case currency.
  final Map<String, double> nets;
  // The one of those currencies that it was paid in, when it isn't the account's.
  final String? originalCurrency;
  // Whether a fee or money that came back is part of `nets`.
  final bool partly;

  bool get whole => key.startsWith("c:");
}

// A payment that the user's decision links to a transaction which it can let go of, for the pairs of a
// payment and its refund.
class MatchLinkedPayment {
  const MatchLinkedPayment(this.payment, this.entryKey);
  final MatchExternal payment;
  final String entryKey;
}

// An earlier result of the engine, for pass 0.
class MatchPrevious {
  const MatchPrevious({required this.kind, this.entryKey});
  final ExternalMatchKind kind;
  final String? entryKey;
}

class MatchInput {
  const MatchInput({
    required this.account,
    required this.externals,
    required this.entries,
    this.otherEntries = const [],
    this.openEntries = const [],
    this.dues = const [],
    this.otherExternals = const [],
    this.pastDebits = const [],
    this.purchases = const [],
    this.linkedPayments = const [],
    this.pairableEntries = const {},
    this.previous = const {},
    this.splitsEnabled = true,
    this.refundsEnabled = true,
  });
  final MatchAccount account;
  final List<MatchExternal> externals;
  // The wallet's candidates: qualifying entries that no other external transaction links.
  final List<MatchEntry> entries;
  // Qualifying entries of other wallets in the account's currency that no external transaction
  // links, for pass 6.
  final List<MatchEntry> otherEntries;
  // Entries that only rows without an amount in the account's currency are linked to, such as a notification in euros.
  // The row that the bank books still belongs to them.
  final List<MatchEntry> openEntries;
  final List<MatchDue> dues;
  final List<MatchOtherExternal> otherExternals;
  final List<MatchPastDebit> pastDebits;
  final List<MatchPurchase> purchases;
  // For the pairs of a payment and its refund: the payments that a decision links, and the entries which
  // an automatically linked payment can let go of.
  final List<MatchLinkedPayment> linkedPayments;
  final Set<String> pairableEntries;
  final Map<String, MatchPrevious> previous;
  final bool splitsEnabled;
  final bool refundsEnabled;
}

// Why the engine paired two things, as stored in external_matches.reason: "key=value" parts joined
// by ";". The card turns it into words ("same amount · 1 day apart · names partly agree").
class MatchReason {
  const MatchReason({
    this.gap,
    this.similarity,
    this.namesEqual = false,
    this.amountDifference,
    this.otherExternal,
    this.walletPk,
    this.net,
  });
  final int? gap;
  final double? similarity;
  final bool namesEqual;
  // Bank amount minus Cashcaval amount, when they differ.
  final double? amountDifference;
  // The other account's external transaction of a transfer suggestion, or the other half of a pair.
  final String? otherExternal;
  // The wallet of an other-account suggestion.
  final String? walletPk;
  // What the entry comes to with its fees and what came back, when that is the bank's amount.
  final double? net;

  String encode() => [
        if (gap != null) "gap=$gap",
        if (similarity != null) "sim=${similarity!.toStringAsFixed(2)}",
        if (namesEqual) "names=equal",
        if (amountDifference != null) "diff=${amountDifference!.toStringAsFixed(4)}",
        if (otherExternal != null) "other=$otherExternal",
        if (walletPk != null) "wallet=$walletPk",
        if (net != null) "net=${net!.toStringAsFixed(4)}",
      ].join(";");

  static MatchReason decode(String? text) {
    Map<String, String> parts = {
      for (String part in (text ?? "").split(";"))
        if (part.contains("=")) part.substring(0, part.indexOf("=")): part.substring(part.indexOf("=") + 1),
    };
    return MatchReason(
      gap: int.tryParse(parts["gap"] ?? ""),
      similarity: double.tryParse(parts["sim"] ?? ""),
      namesEqual: parts["names"] == "equal",
      amountDifference: double.tryParse(parts["diff"] ?? ""),
      otherExternal: parts["other"],
      walletPk: parts["wallet"],
      net: double.tryParse(parts["net"] ?? ""),
    );
  }
}

class MatchOutcome {
  const MatchOutcome({
    required this.kind,
    this.entryKey,
    this.entryKeys,
    this.groupId,
    this.pass,
    this.cost,
    this.reason,
  });
  final ExternalMatchKind kind;
  final String? entryKey;
  final List<String>? entryKeys;
  final String? groupId;
  final int? pass;
  final double? cost;
  final String? reason;

  static const MatchOutcome none = MatchOutcome(kind: ExternalMatchKind.none);

  @override
  bool operator ==(Object other) =>
      other is MatchOutcome &&
      other.kind == kind &&
      other.entryKey == entryKey &&
      _sameList(other.entryKeys, entryKeys) &&
      other.groupId == groupId &&
      other.pass == pass &&
      _sameCost(other.cost, cost) &&
      (other.reason ?? "") == (reason ?? "");

  @override
  int get hashCode => Object.hash(kind, entryKey, groupId, pass, reason);

  @override
  String toString() => "MatchOutcome($kind, $entryKey, $entryKeys, $groupId, pass $pass, "
      "cost $cost, $reason)";
}

bool _sameList(List<String>? a, List<String>? b) {
  if ((a ?? const []).length != (b ?? const []).length) return false;
  for (int i = 0; i < (a ?? const []).length; i++) {
    if (a![i] != b![i]) return false;
  }
  return true;
}

bool _sameCost(double? a, double? b) =>
    (a == null) == (b == null) && (a == null || (a - b!).abs() < 0.0005);

// Returns the cost of a pair (§7.4.2): |gap| + |amount gap| / 100 − 3 × similarity.
double pairCost(int gap, double amountGap, double similarity) =>
    gap.abs() + amountGap.abs() / 100 - 3 * similarity;

// The comparison of one external transaction with one entry.
class _Pair {
  _Pair(this.x, this.e, this.gap, this.similarity, this.namesEqual, this.amountGap, this.sameOriginal, {this.net})
      : cost = pairCost(gap, amountGap, similarity);
  final MatchExternal x;
  final MatchEntry e;
  final int gap;
  final double similarity;
  final bool namesEqual;
  final double amountGap;
  // Whether both say that the same was paid in the same currency. Then the account's amounts don't matter: one of them
  // is an estimate, or "Amounts differ" asks.
  final bool sameOriginal;
  // What the entry comes to with its fees and what came back, when the pair compares that with the row.
  final double? net;
  final double cost;

  // The seconds between the payment and the entry, for pairs of equal cost. Pairs without a known
  // payment time come after the others.
  int get timeGap =>
      x.timeKnown ? e.date.difference(x.eventDate).inSeconds.abs() : 1 << 30;

  MatchReason get reason => MatchReason(
        gap: gap,
        similarity: similarity,
        namesEqual: namesEqual,
        amountDifference: amountGap.abs() < 1e-9 ? null : amountGap,
        net: net,
      );
}

int _comparePairs(_Pair a, _Pair b) {
  int byCost = a.cost.compareTo(b.cost);
  if (byCost != 0) return byCost;
  int byTime = a.timeGap.compareTo(b.timeGap);
  if (byTime != 0) return byTime;
  int byDate = a.x.eventDate.compareTo(b.x.eventDate);
  if (byDate != 0) return byDate;
  int byKey = a.x.pk.compareTo(b.x.pk);
  return byKey != 0 ? byKey : a.e.key.compareTo(b.e.key);
}

// Rows of two accounts that can be one transfer.
class _Transfer {
  _Transfer(this.x, this.other, this.gap);
  final MatchExternal x;
  final MatchOtherExternal other;
  final int gap;

  bool get _out => x.amount!.isNegative;
  (DateTime, String) get from => _out ? (x.eventDate, x.pk) : (other.eventDate, other.pk);
  (DateTime, String) get to => _out ? (other.eventDate, other.pk) : (x.eventDate, x.pk);
}

int _compareTransfers(_Transfer a, _Transfer b) {
  int byGap = a.gap.abs().compareTo(b.gap.abs());
  if (byGap != 0) return byGap;
  for (var ((DateTime, String) one, (DateTime, String) two) in [(a.from, b.from), (a.to, b.to)]) {
    int byDate = one.$1.compareTo(two.$1);
    if (byDate != 0) return byDate;
    int byKey = one.$2.compareTo(two.$2);
    if (byKey != 0) return byKey;
  }
  return 0;
}

// Whether two external transactions show the same merchant.
bool _sameMerchant(MatchExternal a, MatchExternal b) {
  String name(MatchExternal x) => (x.displayName ?? x.counterparty ?? "").trim().toLowerCase();
  if (name(a).isNotEmpty && name(a) == name(b)) return true;
  return (a.merchantKey ?? "").isNotEmpty && a.merchantKey == b.merchantKey;
}

double _merchantSimilarity(MatchExternal a, MatchExternal b) =>
    textSimilarity(a.merchantKey ?? a.counterparty ?? "", b.merchantKey ?? b.counterparty ?? "");

// Returns the keys of the fees and of what came back that are in a row for the entry's net, so that no other row takes
// them. An item of a receipt isn't among them, because the receipt can have a row for the rest.
Iterable<String> wholeParts(MatchEntry e) => [
      for ((String, double) part in e.linked)
        if (!part.$1.startsWith("c:")) part.$1,
    ];

// Returns how `rejected` names an external transaction that isn't the other half of a pair.
String pairRejectionKey(String externalTransactionPk) => "x:" + externalTransactionPk;

// How `rejected` says that money in gives no purchase back, whatever its amount.
const String notARefundKey = "refund:none";

// Returns the amounts that the refund of a purchase has in each currency: what the account got, and what a source says
// was given back.
Map<String, double> refundAmounts(MatchExternal x, String accountCurrency) => {
      if (x.amount != null) accountCurrency: x.amount!,
      if (x.originalAmount != null && x.originalCurrency != null) x.originalCurrency!: x.originalAmount!.abs(),
    };

// Returns an amount as pass 13 compares it. Two amounts are the same when this is. An account can show fewer decimals than
// its amounts have.
String refundAmountKey(MatchAccount account, String currency, double amount) =>
    currency + " " + amount.toStringAsFixed(currency == account.currency ? max(2, account.decimals) : 2);

// Whether many unrelated payments have this amount: one without decimals, and in an account without decimals a multiple
// of 100.
bool isCommonAmount(MatchAccount account, double amount) {
  double unit = account.decimals == 0 ? 100 : 1;
  return (amount - (amount / unit).round() * unit).abs() < 0.005;
}

// A purchase of exactly the amount of money in.
class _Refund {
  _Refund(
    this.x,
    this.purchase, {
    required this.gap,
    required this.similarity,
    required this.namesEqual,
    required this.sameWallet,
    this.net,
  });
  final MatchExternal x;
  final MatchPurchase purchase;
  final int gap;
  final double similarity;
  final bool namesEqual;
  final bool sameWallet;
  // What is left of the purchase, signed, when that isn't its amount.
  final double? net;

  bool get namesAgree => namesEqual || similarity >= autoLinkSimilarity;
}

// The likelier purchase first: one whose name agrees, then one of the account that the money reached, then the newest. Of a
// composite and its item of the same amount, the item goes first.
int _compareRefunds(_Refund a, _Refund b) {
  if (a.namesAgree != b.namesAgree) return a.namesAgree ? -1 : 1;
  if (a.sameWallet != b.sameWallet) return a.sameWallet ? -1 : 1;
  int byGap = a.gap.compareTo(b.gap);
  if (byGap != 0) return byGap;
  int byDate = a.x.eventDate.compareTo(b.x.eventDate);
  if (byDate != 0) return byDate;
  int byRow = a.x.pk.compareTo(b.x.pk);
  if (byRow != 0) return byRow;
  if (a.purchase.whole != b.purchase.whole) return a.purchase.whole ? 1 : -1;
  return a.purchase.key.compareTo(b.purchase.key);
}

bool _sameName(MatchEntry a, MatchEntry b) =>
    a.name.trim().toLowerCase() == b.name.trim().toLowerCase();

class _Engine {
  _Engine(this.input)
      : unit = 0.5 / pow(10, input.account.decimals),
        externals = [...input.externals]..sort((a, b) {
            int byDate = a.eventDate.compareTo(b.eventDate);
            return byDate != 0 ? byDate : a.pk.compareTo(b.pk);
          });

  final MatchInput input;
  // Half a minor unit: amounts closer than this are equal.
  final double unit;
  final List<MatchExternal> externals;
  final Map<String, MatchOutcome> results = {};
  final Set<String> usedEntries = {};
  // Whether pass 1 may link. Only the first round of passes does.
  bool linking = true;

  bool done(MatchExternal x) => results.containsKey(x.pk);
  bool equal(double a, double b) => (a - b).abs() < unit;

  bool sameOriginal(MatchExternal x, MatchEntry e) =>
      x.originalAmount != null &&
      e.originalAmount != null &&
      x.originalCurrency == e.originalCurrency &&
      (x.originalAmount! - e.originalAmount!).abs() <= 0.005;

  // Whether the amounts of a row and an entry are equal: what was paid, or what the account paid.
  bool sameAmount(MatchExternal x, MatchEntry e) =>
      sameOriginal(x, e) || (x.amount != null && equal(x.amount!, e.total));
  bool exact(_Pair p) => sameAmount(p.x, p.e);

  // Whether a row that names no original amount is within `share` of the entry's estimate.
  bool nearEstimate(_Pair p, double share) =>
      p.e.estimated &&
      p.x.originalAmount == null &&
      p.e.total != 0 &&
      p.e.total.isNegative == p.x.amount!.isNegative &&
      p.amountGap.abs() <= share * p.e.total.abs();

  // Compares a row with an entry. Returns null when their amounts don't compare, when the user turned the entry down, or
  // when another row has it, unless `taken` is set. With `worth`, a row without an amount in the account's currency
  // compares by what it is worth. With `net`, the entry counts with that amount.
  _Pair? pair(MatchExternal x, MatchEntry e, {bool taken = false, bool worth = false, double? net}) {
    bool same = sameOriginal(x, e);
    double? amount = x.amount ?? (worth ? x.estimate : null);
    if (amount == null && !same) return null;
    if (x.rejected.contains(e.key) || (!taken && usedEntries.contains(e.key))) return null;
    int gap = dayGap(x.eventDate, e.date);
    String display = (x.displayName ?? "").trim().toLowerCase();
    bool namesEqual = display.isNotEmpty && display == e.name.trim().toLowerCase();
    double similarity = textSimilarity(e.text, x.text);
    double amountGap = same || net != null && equal(amount!, net) ? 0 : amount! - (net ?? e.total);
    return _Pair(x, e, gap, similarity, namesEqual, amountGap, same, net: net);
  }

  // Comparing the names takes long, so the amounts go first.
  List<_Pair> exactPairs(int days, {Iterable<MatchEntry>? entries, MatchExternal? of}) => [
        for (MatchExternal x in of == null ? externals : [of])
          if (!done(x))
            for (MatchEntry e in entries ?? input.entries)
              if (sameAmount(x, e) && dayGap(x.eventDate, e.date).abs() <= days) ?pair(x, e),
      ];

  // Returns the pairs of pass 9.
  List<_Pair> estimatePairs({MatchExternal? of}) => [
        for (MatchExternal x in of == null ? externals : [of])
          if (!done(x) && x.amount != null)
            for (MatchEntry e in input.entries)
              if (pair(x, e) case _Pair p
                  when nearEstimate(p, softAmountTolerance) && p.gap.abs() <= exactNearDays)
                p,
      ];

  // Takes the cheapest pairs, each external transaction and entry at most once.
  List<_Pair> greedy(List<_Pair> pairs) {
    pairs.sort(_comparePairs);
    List<_Pair> taken = [];
    Set<String> takenExternals = {};
    for (_Pair p in pairs) {
      if (takenExternals.contains(p.x.pk) || usedEntries.contains(p.e.key)) continue;
      takenExternals.add(p.x.pk);
      usedEntries.add(p.e.key);
      taken.add(p);
    }
    return taken;
  }

  // Whether `rival`, which shares a row with the pair `p`, pairs the other row of `p` with an
  // identical one: the same merchant or name, and the same amount, which every pass-1 pair has.
  // Swapping identical rows changes nothing, so such a rival leaves no doubt when both rows are of
  // one day, or when the pass paired the rival's row elsewhere at least as well.
  bool interchangeable(_Pair rival, _Pair p, List<_Pair> taken) {
    bool sameExternal = rival.x.pk == p.x.pk;
    if (sameExternal ? !_sameName(rival.e, p.e) : !_sameMerchant(rival.x, p.x)) return false;
    int days = sameExternal
        ? dayGap(rival.e.date, p.e.date)
        : dayGap(rival.x.eventDate, p.x.eventDate);
    return days == 0 ||
        taken.any((t) =>
            (sameExternal ? t.e.key == rival.e.key : t.x.pk == rival.x.pk) && t.cost <= rival.cost);
  }

  // Whether a pass-1 pair is linked without asking (§7.4.3). `pairs` are every pass-1 candidate
  // pair, before assignment, and `taken` the pairs that the pass chose.
  bool automatic(_Pair p, List<_Pair> pairs, List<_Pair> taken) {
    if (!input.account.autoLink || !linking || p.x.suggestOnly) return false;
    if (p.gap < autoLinkEarliestGap || p.gap > autoLinkLatestGap) return false;
    if (p.similarity < autoLinkSimilarity && !p.namesEqual) return false;
    double limit = p.cost + autoLinkMargin;
    return !pairs.any((o) =>
        o != p &&
        (o.x.pk == p.x.pk || o.e.key == p.e.key) &&
        o.cost < limit &&
        !interchangeable(o, p, taken));
  }

  MatchOutcome outcomeOf(_Pair p, ExternalMatchKind kind, int pass) => MatchOutcome(
        kind: kind,
        entryKey: p.e.key,
        pass: pass,
        cost: double.parse(p.cost.toStringAsFixed(4)),
        reason: p.reason.encode(),
      );

  void record(_Pair p, ExternalMatchKind kind, int pass) => results[p.x.pk] = outcomeOf(p, kind, pass);

  Map<String, MatchOutcome> run() {
    passes();
    List<_Pair> pending = betterDues();
    // The entries that rows leave for a pending one are free for other rows, so the passes run again
    // without those rows. The automatic links stay as the first round made them.
    bool again = pending.any((p) => done(p.x));
    if (again) {
      results.removeWhere((_, outcome) => outcome.kind != ExternalMatchKind.autoLinked);
      usedEntries
        ..clear()
        ..addAll([for (MatchOutcome link in results.values) link.entryKey!]);
      linking = false;
    }
    pending.forEach(recordDue);
    if (again) passes();
    greedy([...duePairs(closeDue), ...duePairs((p) => !closeDue(p) && namedDue(p))])
        .forEach(recordDue);
    refundPass();
    otherCurrencyPassOf();
    refundByAmount();

    return {
      for (MatchExternal x in externals) x.pk: results[x.pk] ?? MatchOutcome.none,
    };
  }

  // The automatic links of pass 1, and nothing else. As in a whole run, a payment that a refund cancels out gets none.
  Map<String, MatchOutcome> automaticLinks(
    List<MatchExternal> rivals,
    bool Function(MatchExternal x, MatchEntry e) allowed,
  ) {
    pairs();
    List<_Pair> near = [
      ...exactPairs(exactNearDays),
      for (MatchExternal x in rivals) ...exactPairs(exactNearDays, of: x),
    ];
    List<_Pair> nearest = greedy([...near]);
    Set<String> own = {for (MatchExternal x in externals) x.pk};
    return {
      for (_Pair p in nearest)
        if (own.contains(p.x.pk) && automatic(p, near, nearest) && allowed(p.x, p.e))
          p.x.pk: outcomeOf(p, ExternalMatchKind.autoLinked, 1),
    };
  }

  // Passes 0 to 6 and the transfers of pass 7, on the rows without a result.
  void passes() {
    Map<String, MatchEntry> entriesByKey = {for (MatchEntry e in input.entries) e.key: e};

    // Pass 0: earlier automatic links that still pass pass 1's test stay where they are.
    for (MatchExternal x in externals) {
      if (done(x) || x.suggestOnly) continue;
      MatchPrevious? previous = input.previous[x.pk];
      if (previous?.kind != ExternalMatchKind.autoLinked || previous?.entryKey == null) continue;
      MatchEntry? e = entriesByKey[previous!.entryKey!];
      _Pair? p = e == null ? null : pair(x, e);
      // A bank that corrects its amount keeps the link to the payment that took it, and so does an estimate.
      bool kept = p != null &&
          (exact(p) ||
              e!.fromBank && e.total.isNegative == (x.amount ?? 0).isNegative ||
              nearEstimate(p, softAmountTolerance));
      if (!kept || p.gap.abs() > exactNearDays) continue;
      usedEntries.add(e!.key);
      record(p, ExternalMatchKind.autoLinked, exact(p) ? 1 : estimatePass);
    }

    pairs();

    // Pass 1: exact amount, near.
    List<_Pair> near = exactPairs(exactNearDays);
    List<_Pair> nearest = greedy([...near]);
    for (_Pair p in nearest) {
      record(p, automatic(p, near, nearest) ? ExternalMatchKind.autoLinked : ExternalMatchKind.suggested, 1);
    }

    // Pass 9: a row that names no original amount, close to what a payment in another currency was worth.
    List<_Pair> estimates = estimatePairs();
    List<_Pair> settled = greedy([...estimates]);
    for (_Pair p in settled) {
      record(p, automatic(p, estimates, settled) ? ExternalMatchKind.autoLinked : ExternalMatchKind.suggested,
          estimatePass);
    }

    netPairs();

    // Pass 2: exact amount, far.
    for (_Pair p in greedy(exactPairs(exactFarDays))) {
      record(p, ExternalMatchKind.suggested, 2);
    }

    groupPass();
    if (input.splitsEnabled) splitPass();

    // Pass 5: same direction, amount within 5 % (at least 1.00), or within 10 % of an estimate.
    List<_Pair> close = [
      for (MatchExternal x in externals)
        if (!done(x) && x.amount != null && x.amount != 0)
          for (MatchEntry e in input.entries)
            if (pair(x, e) case _Pair p
                when p.gap.abs() <= amountDiffersDays &&
                    e.total.isNegative == x.amount!.isNegative &&
                    e.total != 0 &&
                    (p.amountGap.abs() <= max(0.05 * x.amount!.abs(), 1.0) ||
                        nearEstimate(p, estimateShare)))
              p,
    ];
    for (_Pair p in greedy(close)) {
      record(p, ExternalMatchKind.suggested, amountDiffersPass);
    }

    // Pass 6: exact amount in another wallet.
    for (_Pair p in greedy(exactPairs(otherAccountDays, entries: input.otherEntries))) {
      results[p.x.pk] = MatchOutcome(
        kind: ExternalMatchKind.otherAccountSuggested,
        entryKey: p.e.key,
        pass: 6,
        cost: double.parse(p.cost.toStringAsFixed(4)),
        reason: MatchReason(
          gap: p.gap,
          similarity: p.similarity,
          namesEqual: p.namesEqual,
          walletPk: p.e.walletPk,
        ).encode(),
      );
    }

    transferPass();
    openEntryPassOf();
  }

  // Pass 12: a row that has the amount of an entry together with its fees and what came back that day, because the bank
  // took them at once. It comes before the splits, which would combine the entry with its fee. The ones that another row
  // takes don't count, since the bank lists those apart. It only proposes.
  void netPairs() {
    double? netOf(MatchEntry e) {
      List<double> open = [
        for ((String, double) part in e.linked)
          if (!usedEntries.contains(part.$1)) part.$2,
      ];
      return open.isEmpty ? null : open.fold<double>(e.total, (sum, amount) => sum + amount);
    }

    List<_Pair> pairs = [
      for (MatchEntry e in input.entries)
        if (netOf(e) case double net when !equal(net, 0) && net.isNegative == e.total.isNegative)
          for (MatchExternal x in externals)
            if (!done(x) && x.amount != null && equal(x.amount!, net))
              if (pair(x, e, net: net) case _Pair p when p.gap.abs() <= exactNearDays) p,
    ];
    for (_Pair p in greedy(pairs)) {
      record(p, ExternalMatchKind.suggested, netPass);
      usedEntries.addAll(wholeParts(p.e));
    }
  }

  // Pass 10: the row that the bank booked for a payment that a row without an amount is linked to. Close ones merge
  // on import, so this takes the ones that the merge left apart, and the user decides.
  void openEntryPassOf() {
    List<_Pair> pairs = [
      for (MatchExternal x in externals)
        if (!done(x) && x.amount != null)
          for (MatchEntry e in input.openEntries)
            if (pair(x, e, taken: true) case _Pair p
                when p.gap.abs() <= exactNearDays && (p.sameOriginal || nearEstimate(p, estimateShare)))
              p,
    ]..sort(_comparePairs);
    Set<String> settledEntries = {};
    for (_Pair p in pairs) {
      if (done(p.x) || !settledEntries.add(p.e.key)) continue;
      record(p, ExternalMatchKind.suggested, openEntryPass);
    }
  }

  // Pass 11: a row and an entry of one name, of which only one states the payment in another currency. The other one has
  // what somebody made of it in the account's currency: the bank with its margin, or the user when they typed it. So the
  // amounts may be further apart than for two of one currency. It comes after everything else, also the pending entries
  // and the refunds, because it says less than any of them. It keeps the user from adding a payment that Cashcaval has.
  // An open entry has the other currency from the rows that are linked to it.
  void otherCurrencyPassOf() {
    bool comparable(MatchExternal x, MatchEntry e, bool open) =>
        (open ? x.originalAmount == null : (x.originalAmount != null) != (e.originalAmount != null)) &&
        e.total != 0 &&
        dayGap(x.eventDate, e.date).abs() <= exactNearDays;
    bool fits(_Pair p) =>
        p.amountGap.abs() <= otherCurrencyShare * p.e.total.abs() &&
        (p.namesEqual || p.similarity >= autoLinkSimilarity);
    Set<String> proposed = {...usedEntries, for (MatchOutcome outcome in results.values) ?outcome.entryKey};
    List<_Pair> pairs = [
      for (MatchExternal x in externals)
        if (!done(x))
          for (var (List<MatchEntry> entries, bool open) in [
            (input.entries, false),
            if (x.amount != null) (input.openEntries, true),
          ])
            for (MatchEntry e in entries)
              if (comparable(x, e, open) && !proposed.contains(e.key))
                if (pair(x, e, taken: true, worth: true) case _Pair p when fits(p)) p,
    ]..sort(_comparePairs);
    for (_Pair p in pairs) {
      if (done(p.x) || !proposed.add(p.e.key)) continue;
      usedEntries.add(p.e.key);
      record(p, ExternalMatchKind.suggested, otherCurrencyPass);
    }
  }

  // Before pass 1: a payment and the refund that cancels it out, on the same day or up to `pairDays` later,
  // so that a cancelled payment takes no transaction of another purchase. The refund names the payment, and
  // an open payment names the refund. A linked payment keeps its link until the user decides. A refund that
  // Cashcaval has a transaction for is left to pass 1, or to pass 9 when that is an estimate.
  void pairs() {
    List<(MatchExternal, String?)> payments = [
      for (MatchExternal x in externals)
        if (_cancellable(x) && x.amount! < 0)
          if (!done(x))
            (x, null)
          else if (results[x.pk] case MatchOutcome link
              when link.kind == ExternalMatchKind.autoLinked &&
                  input.pairableEntries.contains(link.entryKey))
            (x, link.entryKey),
      for (MatchLinkedPayment p in input.linkedPayments)
        if (_cancellable(p.payment) && p.payment.amount! < 0) (p.payment, p.entryKey),
    ];
    if (payments.isEmpty) return;
    Set<String> used = {};
    for (MatchExternal refund in externals) {
      if (done(refund) || !_cancellable(refund) || refund.amount! < 0) continue;
      if (exactPairs(exactNearDays, of: refund).isNotEmpty || estimatePairs(of: refund).isNotEmpty) continue;
      (MatchExternal, String?)? best;
      for ((MatchExternal, String?) p in payments) {
        if (used.contains(p.$1.pk) || !_cancels(p.$1, refund)) continue;
        if (best == null || _comparePayments(p, best, refund) < 0) best = p;
      }
      if (best == null) continue;
      MatchExternal payment = best.$1;
      used.add(payment.pk);
      MatchOutcome outcome(String other, String? entryKey) => MatchOutcome(
            kind: ExternalMatchKind.pairSuggested,
            entryKey: entryKey,
            pass: pairPass,
            reason: MatchReason(
              gap: dayGap(payment.eventDate, refund.eventDate),
              similarity: _merchantSimilarity(payment, refund),
              namesEqual: _sameMerchant(payment, refund),
              otherExternal: other,
            ).encode(),
          );
      results[refund.pk] = outcome(payment.pk, best.$2);
      if (best.$2 == null) results[payment.pk] = outcome(refund.pk, null);
    }
  }

  bool _cancellable(MatchExternal x) =>
      (x.amount ?? 0) != 0 && !x.fromPerson && !_notCancellable.contains(x.kindHint);

  bool _cancels(MatchExternal payment, MatchExternal refund) {
    int gap = dayGap(payment.eventDate, refund.eventDate);
    if (gap < 0 || gap > pairDays || !equal(refund.amount!, -payment.amount!)) return false;
    if (payment.timeKnown && refund.timeKnown && refund.eventDate.isBefore(payment.eventDate)) {
      return false;
    }
    if (refund.rejected.contains(pairRejectionKey(payment.pk)) ||
        payment.rejected.contains(pairRejectionKey(refund.pk))) {
      return false;
    }
    return _sameMerchant(payment, refund) || _merchantSimilarity(payment, refund) >= pairSimilarity;
  }

  // Orders the payments that a refund can cancel out: an open one before a linked one, then the nearest.
  int _comparePayments((MatchExternal, String?) a, (MatchExternal, String?) b, MatchExternal refund) {
    if ((a.$2 == null) != (b.$2 == null)) return a.$2 == null ? -1 : 1;
    int byDay = dayGap(a.$1.eventDate, refund.eventDate)
        .compareTo(dayGap(b.$1.eventDate, refund.eventDate));
    if (byDay != 0) return byDay;
    if (a.$1.timeKnown && b.$1.timeKnown) {
      int byTime = b.$1.eventDate.compareTo(a.$1.eventDate);
      if (byTime != 0) return byTime;
    }
    return a.$1.pk.compareTo(b.$1.pk);
  }

  DateTime bookingDay(MatchExternal x) {
    DateTime day = x.bookingDate ?? x.eventDate;
    return DateTime(day.year, day.month, day.day);
  }

  bool sameBookingDay(List<MatchExternal> rows) =>
      rows.every((x) => bookingDay(x) == bookingDay(rows.first));

  // Pass 3: 2–3 external transactions that sum to one entry, within 3 days of it. Rows booked on
  // the same day, such as interest and its tax or a payment and its fee, may be as far as pass 2
  // reaches. Rows that share a group reference go first, then smaller groups, then smaller gaps.
  void groupPass() {
    List<MatchEntry> entries = [...input.entries]..sort((a, b) {
        int byDate = a.date.compareTo(b.date);
        return byDate != 0 ? byDate : a.key.compareTo(b.key);
      });
    for (MatchEntry e in entries) {
      if (usedEntries.contains(e.key)) continue;
      bool candidate(MatchExternal x, int days) =>
          !done(x) &&
          x.amount != null &&
          !x.rejected.contains(e.key) &&
          dayGap(x.eventDate, e.date).abs() <= days;
      List<MatchExternal> window = [
        for (MatchExternal x in externals)
          if (candidate(x, groupDays)) x,
      ];
      Map<DateTime, List<MatchExternal>> sameDay = {};
      for (MatchExternal x in externals) {
        if (candidate(x, exactFarDays)) sameDay.putIfAbsent(bookingDay(x), () => []).add(x);
      }
      List<MatchExternal>? best;
      (int, int, int)? bestRank;
      void consider(List<MatchExternal> group) {
        double sum = group.fold(0.0, (s, x) => s + x.amount!);
        if (!equal(sum, e.total)) return;
        bool mixed = group.any((x) => x.amount!.isNegative != group.first.amount!.isNegative);
        if (mixed && !sameBookingDay(group)) return;
        String? ref = group.first.groupRef;
        bool shared = ref != null && group.every((x) => x.groupRef == ref);
        int gaps = group.fold(0, (s, x) => s + dayGap(x.eventDate, e.date).abs());
        (int, int, int) rank = (shared ? 0 : 1, group.length, gaps);
        if (bestRank == null ||
            rank.$1 < bestRank!.$1 ||
            (rank.$1 == bestRank!.$1 &&
                (rank.$2 < bestRank!.$2 || (rank.$2 == bestRank!.$2 && rank.$3 < bestRank!.$3)))) {
          best = group;
          bestRank = rank;
        }
      }

      void search(List<MatchExternal> rows) {
        if (rows.length < 2 || rows.length > subsetSearchLimit) return;
        for (int i = 0; i < rows.length; i++) {
          for (int j = i + 1; j < rows.length; j++) {
            consider([rows[i], rows[j]]);
            for (int k = j + 1; k < rows.length; k++) {
              consider([rows[i], rows[j], rows[k]]);
            }
          }
        }
      }

      search(window);
      for (List<MatchExternal> rows in sameDay.values) {
        search(rows);
      }
      if (best == null) continue;
      usedEntries.add(e.key);
      String groupId = "g:${e.key}";
      for (MatchExternal x in best!) {
        int gap = dayGap(x.eventDate, e.date);
        results[x.pk] = MatchOutcome(
          kind: ExternalMatchKind.groupSuggested,
          entryKey: e.key,
          groupId: groupId,
          pass: 3,
          reason: MatchReason(gap: gap).encode(),
        );
      }
    }
  }

  // Pass 4: one external transaction that equals 2–4 plain transactions of the wallet, all of its
  // direction. Smaller sets go first, then smaller gaps.
  void splitPass() {
    for (MatchExternal x in externals) {
      if (done(x) || x.amount == null || x.amount == 0) continue;
      List<MatchEntry> window = [
        for (MatchEntry e in input.entries)
          if (!e.composite &&
              e.purchaseWalletPks.isEmpty &&
              !usedEntries.contains(e.key) &&
              !x.rejected.contains(e.key) &&
              e.total != 0 &&
              e.total.isNegative == x.amount!.isNegative &&
              dayGap(x.eventDate, e.date).abs() <= groupDays)
            e,
      ]..sort((a, b) => a.key.compareTo(b.key));
      if (window.length < 2 || window.length > subsetSearchLimit) continue;
      List<MatchEntry>? best;
      (int, int)? bestRank;
      void search(int start, List<MatchEntry> chosen, double sum) {
        if (chosen.length >= 2 && equal(sum, x.amount!)) {
          int gaps = chosen.fold(0, (s, e) => s + dayGap(x.eventDate, e.date).abs());
          (int, int) rank = (chosen.length, gaps);
          if (bestRank == null ||
              rank.$1 < bestRank!.$1 ||
              (rank.$1 == bestRank!.$1 && rank.$2 < bestRank!.$2)) {
            best = [...chosen];
            bestRank = rank;
          }
        }
        if (chosen.length == 4) return;
        for (int i = start; i < window.length; i++) {
          search(i + 1, [...chosen, window[i]], sum + window[i].total);
        }
      }

      search(0, [], 0);
      if (best == null) continue;
      usedEntries.addAll(best!.map((e) => e.key));
      results[x.pk] = MatchOutcome(
        kind: ExternalMatchKind.splitSuggested,
        entryKeys: [for (MatchEntry e in best!) e.key],
        pass: 4,
        reason: MatchReason(gap: dayGap(x.eventDate, best!.first.date)).encode(),
      );
    }
  }

  // Pass 7: opposite amounts in two linked accounts within 3 days, or an exchange on the same day. The nearest rows
  // go together first. Ties go by the side that the money left, so that the runs of both accounts pair the same rows.
  void transferPass() {
    List<_Transfer> pairs = [
      for (MatchExternal x in externals)
        if (!done(x))
          for (MatchOtherExternal o in input.otherExternals)
            if (transferGap(input.account, x, o) case int gap) _Transfer(x, o, gap),
    ]..sort(_compareTransfers);
    Set<String> taken = {};
    for (_Transfer t in pairs) {
      if (done(t.x) || !taken.add(t.other.pk)) continue;
      results[t.x.pk] = MatchOutcome(
        kind: ExternalMatchKind.transferSuggested,
        pass: 7,
        reason: MatchReason(gap: t.gap, otherExternal: t.other.pk).encode(),
      );
    }
  }

  // Pass 7: pending entries, whose amount or name fits near their due date. They go before the other
  // passes where they fit better (`betterDues`), and take what is left at the end.

  // Within 5 % (at least 0.50) and 7 days of the due date.
  bool closeDue(_Pair p) =>
      p.gap.abs() <= markPaidDays && p.amountGap.abs() <= max(0.05 * p.e.total.abs(), 0.5);

  // Shares a word of the name, within 3 days of the due date.
  bool namedDue(_Pair p) => p.gap.abs() <= markPaidWordDays && p.similarity > 0;

  // Returns the pairs of rows and free pending entries of the same direction that pass `test`. Leaves out
  // the rows with a result, unless `settled` is set.
  List<_Pair> duePairs(bool Function(_Pair p) test, {bool settled = false}) => [
        for (MatchExternal x in externals)
          if ((settled || !done(x)) && x.amount != 0)
            for (MatchDue due in input.dues)
              if (pair(x, due) case _Pair p
                  when due.outgoing == (x.amount ?? x.originalAmount!).isNegative && test(p))
                p,
      ];

  // Returns the pairs of rows and pending entries with a close amount that fit better than what the
  // other passes propose for the rows, each row and entry at most once.
  List<_Pair> betterDues() => greedy(duePairs((p) => closeDue(p) && fitsBetter(p), settled: true));

  bool fitsBetter(_Pair p) {
    MatchOutcome? rival = results[p.x.pk];
    bool exact = this.exact(p);
    // Costs are stored with four decimals.
    double ahead = (rival?.cost ?? 0) - p.cost;
    switch (rival?.kind) {
      case ExternalMatchKind.autoLinked || ExternalMatchKind.pairSuggested:
        return false;
      case ExternalMatchKind.suggested:
        // The exact amount within 4 days says more than a close one, unless only the pending entry has the
        // name.
        return ahead > 0.0001 &&
            (exact ||
                rival!.pass != 1 && rival.pass != netPass ||
                p.similarity > (MatchReason.decode(rival.reason).similarity ?? 0));
      case ExternalMatchKind.otherAccountSuggested:
        // The pending entry is in the right account.
        return ahead > -0.0001;
      case ExternalMatchKind.groupSuggested || ExternalMatchKind.splitSuggested:
        // As pass 1 goes before the groups.
        return exact && p.gap.abs() <= exactNearDays;
      case ExternalMatchKind.transferSuggested:
        return (p.e as MatchDue).transfer || p.similarity > 0;
      default:
        return true;
    }
  }

  void recordDue(_Pair p) {
    usedEntries.add(p.e.key);
    results[p.x.pk] = MatchOutcome(
      kind: ExternalMatchKind.markPaidSuggested,
      entryKey: p.e.key,
      pass: 7,
      cost: double.parse(p.cost.toStringAsFixed(4)),
      reason: MatchReason(
        gap: p.gap,
        similarity: p.similarity,
        namesEqual: p.namesEqual,
        amountDifference: exact(p) ? null : p.amountGap,
      ).encode(),
    );
  }

  int _comparePastDebits(MatchPastDebit a, MatchPastDebit b, MatchExternal credit) {
    bool exact(MatchPastDebit d) => switch (d.comparedWith(credit)) {
          (double paid, double back) => equal(paid, back),
          null => false,
        };
    bool exactA = exact(a);
    if (exactA != exact(b)) return exactA ? -1 : 1;
    int byDate = b.eventDate.compareTo(a.eventDate);
    return byDate != 0 ? byDate : a.entryKey.compareTo(b.entryKey);
  }

  // Pass 7: a credit whose merchant matches an earlier debit of at least its amount within 90 days. A debit
  // of exactly its amount goes before the others, and then the newest one.
  void refundPass() {
    if (!input.refundsEnabled) return;
    for (MatchExternal x in externals) {
      if (done(x) || (x.amount ?? x.originalAmount ?? 0) <= 0 || (x.merchantKey ?? "").isEmpty || x.fromPerson) {
        continue;
      }
      MatchPastDebit? debit;
      for (MatchPastDebit d in input.pastDebits) {
        int gap = dayGap(d.eventDate, x.eventDate);
        if (d.merchantKey != x.merchantKey || gap < 0 || gap > refundDays) continue;
        (double, double)? sizes = d.comparedWith(x);
        if (sizes == null || sizes.$1 + unit < sizes.$2 || x.rejected.contains(d.entryKey)) continue;
        if (debit == null || _comparePastDebits(d, debit, x) < 0) debit = d;
      }
      if (debit == null) continue;
      results[x.pk] = MatchOutcome(
        kind: ExternalMatchKind.refundSuggested,
        entryKey: debit.entryKey,
        pass: 7,
        reason: MatchReason(gap: dayGap(debit.eventDate, x.eventDate)).encode(),
      );
    }
  }

  // Pass 13: money in of exactly the amount that a purchase of the last 60 days comes to, whatever the names say. For
  // a common amount, such as 100.00, they have to agree. It only looks at rows that no other pass has anything for, and
  // takes nothing from them. Each purchase goes to one row, and a composite and its items don't go to two.
  void refundByAmount() {
    if (!input.refundsEnabled || input.purchases.isEmpty) return;
    String accountCurrency = input.account.currency;
    Map<String, List<MatchPurchase>> byAmount = {};
    for (MatchPurchase p in input.purchases) {
      for (MapEntry<String, double> net in p.nets.entries) {
        byAmount.putIfAbsent(refundAmountKey(input.account, net.key, net.value), () => []).add(p);
      }
    }
    // The purchases that pass 7 proposes already.
    Set<String> taken = {
      for (MatchOutcome o in results.values)
        if (o.kind == ExternalMatchKind.refundSuggested) o.entryKey!,
    };

    _Refund? refundOf(MatchExternal x, MatchPurchase p, String currency) {
      int gap = dayGap(p.date, x.eventDate);
      if (gap < 0 || gap > refundByAmountDays || x.rejected.contains(p.key)) return null;
      // Two payments in one original currency compare in it alone.
      if (p.originalCurrency != null && p.originalCurrency == x.originalCurrency && currency != p.originalCurrency) return null;
      String display = (x.displayName ?? "").trim().toLowerCase();
      _Refund refund = _Refund(
        x,
        p,
        gap: gap,
        similarity: p.names.map((name) => textSimilarity(name, x.text)).fold(0, max),
        namesEqual: display.isNotEmpty && p.names.any((name) => name.trim().toLowerCase() == display),
        sameWallet: p.walletPk == input.account.walletPk,
        net: p.partly && currency == accountCurrency ? -p.nets[currency]! : null,
      );
      return refund.namesAgree || !isCommonAmount(input.account, p.nets[currency]!) ? refund : null;
    }

    List<_Refund> refunds = [
      for (MatchExternal x in externals)
        if (!done(x) && x.mayGiveBack)
          for (MapEntry<String, double> amount in refundAmounts(x, accountCurrency).entries)
            for (MatchPurchase p in byAmount[refundAmountKey(input.account, amount.key, amount.value)] ?? const [])
              ?refundOf(x, p, amount.key),
    ]..sort(_compareRefunds);
    Set<String> itemsTaken = {
      for (MatchPurchase p in input.purchases)
        if (!p.whole && p.compositePk != null && taken.contains(p.key)) p.compositePk!,
    };
    for (_Refund r in refunds) {
      MatchPurchase p = r.purchase;
      String? compositePk = p.compositePk;
      if (done(r.x) || taken.contains(p.key)) continue;
      if (compositePk != null && (p.whole ? itemsTaken.contains(compositePk) : taken.contains("c:" + compositePk))) continue;
      taken.add(p.key);
      if (!p.whole && compositePk != null) itemsTaken.add(compositePk);
      results[r.x.pk] = MatchOutcome(
        kind: ExternalMatchKind.refundSuggested,
        entryKey: p.key,
        pass: refundByAmountPass,
        reason: MatchReason(gap: r.gap, similarity: r.similarity, namesEqual: r.namesEqual, net: r.net).encode(),
      );
    }
  }
}

// Returns the engine's result for every external transaction of the input.
Map<String, MatchOutcome> runMatching(MatchInput input) => _Engine(input).run();

// Returns only the links that pass 1 makes without asking (§7.4.3), by external transaction. A pair that isn't `allowed`
// stays unlinked, and its entry goes to no other row. `rivals` are external transactions that get no result here, but may
// be the payment of the same entries.
Map<String, MatchOutcome> automaticLinks(
  MatchInput input, {
  List<MatchExternal> rivals = const [],
  required bool Function(MatchExternal x, MatchEntry e) allowed,
}) =>
    _Engine(input).automaticLinks(rivals, allowed);
