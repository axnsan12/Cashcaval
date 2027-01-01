import 'dart:convert';
import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/decisions.dart' show ExternalConflict;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reconcileFits.dart';
import 'package:budget/struct/external/reconcileLookup.dart';
import 'package:budget/struct/external/reconcilePairs.dart';
import 'package:budget/struct/external/reconcileQuestions.dart';
import 'package:budget/struct/external/reviewQueue.dart'
    show ConflictCard, ReviewEntry, ReviewQueue, ReviewRow, SuggestionCard, loadReviewQueue;
import 'package:budget/struct/transactionLinks.dart' show wholeCompositeKey;
import 'package:flutter/foundation.dart' show listEquals;

// The conversation with a model about the rows that no link settles (docs/features/external-accounts.md §7.8,
// "The conversation"). It can be about several accounts at once, since money that moves between them only makes sense
// with all of them in view. The first message has the unlinked rows of both sides and what the device worked out about
// their numbers. The model can fetch more rows and hands in its findings, and the device checks each one before it
// becomes a suggestion. Nothing here writes to the database.

// The most requests of one conversation. The free tiers count each of them. In the last two, the model can only
// hand in what it has.
const int reconcileRounds = 6;

// The most rows that the model gets on top of the first message.
const int reconcileFetchLimit = 400;

// The most questions for a decision model. The free tier of Gemini counts its tokens per minute.
const int reconcileQuestionLimit = 90;

const String getTransactionsFunction = "get_transactions";
const String reportFunction = "report";
const String judgeFunction = "judge";

const String reconcileConversationInstructions = """
A user keeps a budgeting app next to their bank accounts. They type each payment themselves, with a short title: what was bought, the shop, or a person's name. Payments that agree are linked already. You get what is left on both sides, and find out which of these rows belong together, so that the user can correct the app.

Look for:
- same_payment, one bank row and one app transaction: they are the same payment. The amount can be typed wrong (digits swapped, a digit missing, a tip or fee left out, rounded), the sign can be wrong (an expense typed as income), or the date (another week or month).
- same_payment, one bank row and several app transactions: the user split one receipt. The amounts must add up exactly.
- same_payment, several bank rows and one app transaction: the user typed one sum for several payments, such as all rides of a trip, or a transfer of which a part came back. The amounts must add up exactly.
- duplicate, two app transactions: the user typed one payment twice. One of them may be linked already.
- other_account, a bank row and an app transaction of another account with the same amount: the user typed it under the wrong account.
- same_payment again, for a link that is wrong: some rows are linked although their amounts differ. When the texts fit, report the same rows, and the app takes the bank's amount. When something is missing, report the linked rows together with the unlinked ones that complete the amount. When the bank row belongs to another app transaction, report it with that one.
- refund, a bank row with a positive amount and the earlier purchase that the money came back for: often one or a few items of an older receipt. The amount is the price of what came back, or less.
- pass_through, bank rows of one account that add up to zero: the money only passed through, so the app needs none of them. The user often moves money from A to B and on to C, or withdraws it there, and types only one transfer from A to C. All rows in and out of B are then one pass_through, also when a part went back to A. They are never an other_account or a transfer. A payment that was cancelled is a pass_through too.
- transfer, a bank row of one account and one of another: money that the user moved between two of their accounts, and that the app has no transaction for at all. A term deposit that a bank opens or closes is no transfer.

A row can also belong to nothing: a fee that the user never typed, or cash that never went through the bank. Leave such rows out. App transactions that are newer than the bank's last balance are still on their way: a card repayment can take several working days until the bank shows it. They are neither wrong nor typed twice because the bank lacks them, so don't mention them.

How to work:
1. The app has compared the numbers and lists the rows whose amounts fit. Many of them are chance. Go through every line and judge it by its texts, accounts and dates. The app's own guesses can be wrong as well.
2. The texts have to fit: the title names the shop, the person, or something the shop sells. Titles can be in any language. An equal amount on the same day is no proof: when the title names something that this shop doesn't sell, they are two payments, and neither belongs in a finding.
3. Then look at the rows that no line explains. Fetch what could explain them with get_transactions, such as an older purchase that a refund belongs to, with everything you need in one round of calls. Leave out a row that stays unexplained after one or two rounds.
4. Call report once, with every finding. Each row belongs to one finding at most. The app may then ask about lines that you left out. Answer with judge.
5. Use the advice for what no finding can say. Be concrete, with amounts and dates:
   - A bank whose rows add up to more or less than its balances moved: its list lacks rows. Term deposits are a common reason. Fetch the older rows of that account about deposits, work out which deposit is still open, and say how much money the app counts in the account while the bank keeps it in a deposit.
   - Rows that the app needs no transaction for, such as a deposit that the bank opened or renewed.
""";

const String reconcileConversationHidden =
    "\nNames of people are hidden: a person has the same number in every text. Long numbers are replaced, the same "
    "way in every text.\n";

Map<String, Object?> _string(String description, {List<String>? values}) =>
    {"type": "STRING", "description": description, "enum": ?values};

Map<String, Object?> _ids(String description) => {
      "type": "ARRAY",
      "items": {"type": "STRING"},
      "description": description,
    };

final List<AiFunction> reconcileFunctions = [
  AiFunction(
    name: getTransactionsFunction,
    description: "Returns more rows as CSV, oldest first, and how many there are. Use it for rows that aren't in the "
        "first message: older ones, linked ones, and the user's other accounts. A receipt comes with its items, which "
        "name it in item_of. A transfer names both accounts in its text. An amount or a text also finds a receipt by its items, and an app transaction by what the "
        "bank printed for it.",
    parameters: {
      "type": "OBJECT",
      "properties": {
        "source": _string(
          "bank: the bank's rows. app: the app's transactions of the accounts that a bank reports. other_accounts: the "
          "app's transactions of the user's other accounts, such as cash.",
          values: [for (LookupSource source in LookupSource.values) source.wireName],
        ),
        "account": _string("Only rows of the account with this name"),
        "from_date": _string("First day, YYYY-MM-DD"),
        "to_date": _string("Last day, YYYY-MM-DD"),
        "min_amount": {"type": "NUMBER", "description": "Smallest amount without its sign"},
        "max_amount": {"type": "NUMBER", "description": "Largest amount without its sign"},
        "text": _string("Only rows whose text contains this"),
      },
      "required": ["source"],
    },
  ),
  AiFunction(
    name: reportFunction,
    description: "Hands in the findings. The app checks them and answers with what is wrong, or with ok.",
    parameters: {
      "type": "OBJECT",
      "properties": {
        "findings": {
          "type": "ARRAY",
          "items": {
            "type": "OBJECT",
            "properties": {
              "kind": _string("What the rows are", values: [for (FindingKind kind in FindingKind.values) kind.wireName]),
              "bank_ids": _ids("The bank rows. For duplicate, the unlinked bank row of that payment, or none."),
              "app_ids": _ids("The app transactions. For other_account, the one of the other account. For refund, the "
                  "purchase, or only the items of it that came back."),
              "text_fit": _string(
                "How the titles fit the bank's text. named: they name the shop or the person. sold: they name something "
                "that this shop or service sells. unclear: they say too little to tell. unrelated: they name something "
                "else. For pass_through and transfer: named.",
                values: ["named", "sold", "unclear", _unrelated],
              ),
              "confidence": {"type": "INTEGER", "description": "How sure you are, from 0 to 100"},
              "reason": _string("At most 12 words"),
            },
            "required": ["kind", "bank_ids", "app_ids", "text_fit", "confidence", "reason"],
          },
        },
        "advice": _string("What else the user should look at or do, that no finding says. At most six short sentences. "
            "Leave it out when there is nothing to add."),
      },
      "required": ["findings"],
    },
  ),
  judgeLines,
];

// What the model thinks of the lines that its report left out. The device has the rows of each, so a yes or no is enough.
// Asked for another report instead, a model tends to repeat the first one.
final AiFunction judgeLines = AiFunction(
  name: judgeFunction,
  description: "Answers the app's question about lines that a report left out, with one verdict for each line.",
  parameters: {
    "type": "OBJECT",
    "properties": {
      "verdicts": {
        "type": "ARRAY",
        "items": {
          "type": "OBJECT",
          "properties": {
            "line": {"type": "INTEGER", "description": "The number of the line"},
            "why": _string("What the texts, accounts and dates say about it, in at most 12 words"),
            "belongs": {
              "type": "BOOLEAN",
              "description": "Whether these rows belong together in the way that the line says",
            },
            "confidence": {"type": "INTEGER", "description": "How sure you are, from 0 to 100"},
          },
          "required": ["line", "why", "belongs", "confidence"],
        },
      },
    },
    "required": ["verdicts"],
  },
);

const String _unrelated = "unrelated";

// What Gemini says about some rows, as it handed it in.
class ReconcileFinding {
  const ReconcileFinding({
    required this.kind,
    required this.bankIds,
    required this.entryIds,
    required this.certainty,
    required this.textsFit,
  });

  final FindingKind? kind;
  final List<String> bankIds;
  final List<String> entryIds;
  // From 0 to 1.
  final double certainty;
  final bool textsFit;

  Iterable<String> get ids => [...bankIds, ...entryIds];
  // The rows that belong to this finding alone.
  Iterable<String> get usedIds => bankOnly ? bankIds : ids;

  // Whether the finding is about bank rows alone. Then no title has to fit, and a transaction that it names is only
  // its evidence.
  bool get bankOnly => kind == FindingKind.passThrough || kind == FindingKind.transfer;

  // Whether the model is sure enough of it to suggest it.
  bool get sure => (textsFit || bankOnly) && certainty >= reconcileCertainty;

  static List<ReconcileFinding> listFrom(Object? json) {
    List<String> ids(Object? value) => value is List ? {for (Object? id in value) "$id".trim()}.toList() : const [];
    return [
      if (json is List)
        for (Object? item in json)
          if (item is Map)
            ReconcileFinding(
              kind: FindingKind.ofWireName(item["kind"]),
              bankIds: ids(item["bank_ids"]),
              entryIds: ids(item["app_ids"]),
              certainty: item["confidence"] is num ? ((item["confidence"] as num) / 100).clamp(0.0, 1.0).toDouble() : 0,
              textsFit: item["text_fit"] != _unrelated,
            ),
    ];
  }
}

// A question that the review queue asks about a linked row or its entry (reviewQueue.dart), other than one about
// amounts that differ.
typedef LinkQuestion = ({ExternalConflict conflict, LookupRow bank, List<LookupRow> entries});

// What the matcher proposes for an unlinked bank row, with the rows that it names.
typedef MatcherGuess = ({ExternalMatchKind kind, LookupRow bank, List<LookupRow> rows});

// How the balances of an account compare, as far as the model needs to know.
enum BalanceState { agree, differ, unknown }

// An external account and its unlinked rows, as a conversation knows them.
class ReconcileAccount {
  const ReconcileAccount({
    required this.name,
    required this.input,
    this.since,
    this.agreedOn,
    this.asked = true,
    this.balance = BalanceState.unknown,
  });

  // The name of the account in Cashcaval.
  final String name;
  final ReconcileInput input;
  // The first day in question, right after the clean slate. Null when there is none.
  final DateTime? since;
  // The last day on which the balances agreed, when they don't now.
  final DateTime? agreedOn;
  // Whether the question is about this account. The rows of the others are there to explain those of the asked ones.
  final bool asked;
  final BalanceState balance;

  String get pk => input.accountPk;
}

// The rows of the accounts and what they can be, as one conversation knows them.
class ReconcileCase {
  ReconcileCase({
    required this.accounts,
    required this.rows,
    required this.rejected,
    required this.today,
    this.questions = const [],
    this.guesses = const [],
    this.ownNames = const {},
    Set<String> settledGaps = const {},
  }) {
    LookupRow? rowOf(String key) => rows.byId[rows.idOf[key]];
    for (ReconcileAccount account in accounts) {
      ReconcileInput input = account.input;
      if (account.asked) _asked.add(account.pk);
      _openBanks.addAll([for (ReconcileRow row in input.banks) ?rowOf(row.key)]);
      _openEntries.addAll([for (ReconcileRow row in input.cashcaval) ?rowOf(row.key)]);
      for (ReconcileGap gap in input.gaps) {
        LookupRow? entry = rowOf(gap.entry.key);
        List<LookupRow> linked = [for (ReconcileRow row in gap.banks) ?rowOf(row.key)];
        if (settledGaps.contains(gap.entry.key) || entry == null || linked.length != gap.banks.length) continue;
        gaps.add((banks: linked, entry: entry));
      }
    }
    _openBanks.sort((a, b) => a.date.compareTo(b.date));
    _openEntries.sort((a, b) => a.date.compareTo(b.date));
    fits = [
      for (ReconcileFit fit in reconcileFits(rows, _openBanks, _openEntries,
          decimals: _decimals, gaps: gaps))
        if (fit.rows.any(isAsked) && !_wasRejected(fit.kind, fit.banks, fit.entries)) fit,
    ];
  }

  final List<ReconcileAccount> accounts;
  final ReconcileRows rows;
  // The fingerprints of the suggestions that the user rejected before.
  final Set<String> rejected;
  final DateTime today;

  final Set<String> _asked = {};
  final List<LookupRow> _openBanks = [];
  final List<LookupRow> _openEntries = [];
  // The links whose amounts differ, without those that the user accepted (`settledGaps` names their entries).
  final List<LinkedGap> gaps = [];
  // What else the review queue asks about linked rows, and what the matcher proposes for unlinked ones.
  final List<LinkQuestion> questions;
  final List<MatcherGuess> guesses;
  // The user's own name, as the banks print it on transfers between their accounts.
  final Set<String> ownNames;
  late final List<ReconcileFit> fits;

  // Whether a row is of an account that the question is about.
  bool isAsked(LookupRow row) => _asked.contains(row.accountPk);

  List<ReconcileAccount> get askedAccounts => [for (ReconcileAccount a in accounts) if (a.asked) a];
  Iterable<String> get knownNames => {...ownNames, for (ReconcileAccount a in accounts) ...a.input.knownNames};

  // The unlinked rows of the asked accounts, oldest first.
  late final List<LookupRow> banks = [for (LookupRow row in _openBanks) if (isAsked(row)) row];
  late final List<LookupRow> entries = [for (LookupRow row in _openEntries) if (isAsked(row)) row];

  late final Set<String> _open = {
    for (LookupRow row in [..._openBanks, ..._openEntries]) row.id,
    for (LinkedGap gap in gaps) ...[for (LookupRow row in gap.banks) row.id, gap.entry.id],
  };

  bool get isEmpty =>
      banks.isEmpty && entries.isEmpty && questions.isEmpty && !gaps.any((gap) => isAsked(gap.entry));

  // The first day of the rows that the first message sums up for `account`.
  DateTime startOf(ReconcileAccount account) {
    DateTime? since = account.since;
    if (since != null) return since;
    List<DateTime> days = [
      for (LookupRow row in [...banks, ...entries])
        if (row.accountPk == account.pk) row.date,
    ];
    DateTime first = days.isEmpty ? today : days.reduce((a, b) => a.isBefore(b) ? a : b);
    return DateTime(first.year, first.month, first.day);
  }

  // Returns the key by which a refund's link names what was bought.
  static String _purchaseKey(LookupRow row) {
    if (row.isItem) return row.key;
    var ref = entryRefOfKey(row.key);
    return ref.compositePk != null ? wholeCompositeKey(ref.compositePk!) : ref.transactionPk!;
  }

  // Whether another account has the other side of one of `banks`, so that their money passed through.
  bool _hasOtherSide(List<LookupRow> banks) => otherSides(rows, banks, (row) => _units([row])).isNotEmpty;

  // Whether the bank printed the same name for all of `banks`.
  bool _sameName(List<LookupRow> banks) => banks.every((row) => row.name == banks.first.name);

  ReconcileKind _kindOf(FindingKind kind, List<LookupRow> banks, List<LookupRow> entries) => switch (kind) {
        FindingKind.samePayment => banks.length > 1
            ? ReconcileKind.group
            : entries.length > 1
                ? ReconcileKind.split
                : ReconcileKind.link,
        FindingKind.duplicate => ReconcileKind.duplicate,
        FindingKind.otherAccount => ReconcileKind.wrongAccount,
        FindingKind.refund => ReconcileKind.refund,
        FindingKind.passThrough => _hasOtherSide(banks) ? ReconcileKind.passThrough : ReconcileKind.cancelled,
        FindingKind.transfer => ReconcileKind.transfer,
      };

  // Whether the user turned these rows down before. A duplicate counts with and without its bank row, and rows that add
  // up to nothing count under either name.
  bool _wasRejected(FindingKind kind, List<LookupRow> banks, List<LookupRow> entries) {
    if (kind == FindingKind.passThrough) {
      return [ReconcileKind.cancelled, ReconcileKind.passThrough]
          .any((k) => rejected.contains(reconcileFingerprint(k, [for (LookupRow row in banks) row.key])));
    }
    if (kind == FindingKind.duplicate) {
      return rejected.any((f) =>
          f.startsWith("${ReconcileKind.duplicate.wireName}:") && entries.every((row) => f.contains(row.key)));
    }
    return rejected.contains(reconcileFingerprint(_kindOf(kind, banks, entries), [
      for (LookupRow row in banks) row.key,
      for (LookupRow row in entries) kind == FindingKind.refund ? _purchaseKey(row) : row.key,
    ]));
  }

  // The decimals of the finest currency among the accounts. A model always reads at least two.
  late final int _decimals = accounts.fold(0, (most, a) => max(most, a.input.decimals));
  late final num _scale = pow(10, _decimals);

  String _money(double amount) => amount.toStringAsFixed(max(2, _decimals));
  String _moneyOf(int units) => _money(units / _scale);

  // Returns what `rows` add up to in the smallest unit, as the fits count it.
  int _units(Iterable<LookupRow> rows) => rows.fold(0, (sum, row) => sum + (row.amount * _scale).round());

  // Whether `finding` takes two payments at one shop for one with a wrong amount (areTwoPayments).
  bool joinsTwoPayments(ReconcileFinding finding) {
    if (finding.kind != FindingKind.samePayment) return false;
    if ((finding.bankIds, finding.entryIds) case ([String bankId], [String entryId])) {
      LookupRow? bank = rows.byId[bankId], entry = rows.byId[entryId];
      return bank != null &&
          entry != null &&
          _units([bank]) != _units([entry]) &&
          !bank.linkedTo.contains(entryId) &&
          areTwoPayments(rows, bank, entry, (row) => _units([row]), whole: _scale.toInt());
    }
    return false;
  }

  // Returns what is wrong with a report, in words that the model can act on, by the number of the finding. A finding
  // that isn't named is right.
  Map<int, String> problemsOf(List<ReconcileFinding> findings) {
    Map<int, String> problems = {};
    Map<String, ReconcileFinding> used = {};
    for (var (int i, ReconcileFinding finding) in findings.indexed) {
      if (!finding.sure) continue;
      String? problem = _problemOf(finding);
      if (problem == null) {
        String? taken = finding.usedIds.where(used.containsKey).firstOrNull;
        if (used[taken] case ReconcileFinding kept) {
          problem = "$taken is already in the ${kept.kind!.wireName} of ${kept.usedIds.join(" + ")}, which the app keeps, "
              "so leave this one out";
        }
      }
      if (problem != null) {
        problems[i] = problem;
      } else {
        used.addAll({for (String id in finding.usedIds) id: finding});
      }
    }
    return problems;
  }

  String? _problemOf(ReconcileFinding finding) {
    FindingKind? kind = finding.kind;
    if (kind == null) return "unknown kind";
    List<String> unknown = [for (String id in finding.ids) if (!rows.byId.containsKey(id)) id];
    if (unknown.isNotEmpty) return "no row has the ID ${unknown.join(", ")}";
    List<LookupRow> banks = [for (String id in finding.bankIds) rows.byId[id]!];
    List<LookupRow> own = [if (!finding.bankOnly) for (String id in finding.entryIds) rows.byId[id]!];
    if (banks.any((r) => r.source != LookupSource.bank)) return "bank_ids can hold only bank rows";
    if (own.any((r) => r.source == LookupSource.bank)) return "app_ids can't hold a bank row";
    if (![...banks, ...own].any(isAsked)) return "none of these rows is of an account in question";
    List<String> settled = [
      for (LookupRow row in [...banks, if (kind == FindingKind.samePayment) ...own])
        if (!_open.contains(row.id)) row.id,
    ];
    if (settled.isNotEmpty) return "${settled.join(", ")} isn't an unlinked row of an account in question";
    if (kind == FindingKind.samePayment) {
      // An entry keeps the bank rows that it is linked to, so that none of them loses its entry unnoticed.
      for (LookupRow row in own) {
        List<String> further = [for (String id in row.linkedTo) if (!finding.bankIds.contains(id)) id];
        if (further.isNotEmpty) return "${row.id} is linked to ${further.join(" + ")}, which has to be in the finding too";
      }
    } else if (banks.any((row) => row.linkedTo.isNotEmpty)) {
      return "a linked bank row can only be in a same_payment";
    }
    Set<String?> held = {for (LookupRow row in [...banks, ...own]) row.accountPk};
    int bank = _units(banks), entry = _units(own);
    switch (kind) {
      case FindingKind.samePayment:
        if (banks.isEmpty || own.isEmpty || (banks.length > 1 && own.length > 1)) {
          return "needs one row on one side and one or more on the other";
        }
        if (held.length > 1) return "these rows are of different accounts";
        if (banks.length + own.length > 2 && bank != entry) {
          return "the bank rows add up to ${_moneyOf(bank)} and the app transactions to ${_moneyOf(entry)}";
        }
        if (own.length > 1 && own.any(isReceipt)) return "a receipt can't be a part of another one";
      case FindingKind.duplicate:
        if (own.length != 2 || own.any((r) => r.source != LookupSource.app || r.isItem) || banks.length > 1) {
          return "needs exactly two app transactions, and one bank row at most";
        }
        if (held.length > 1) return "these rows are of different accounts";
        if (_units(own.take(1)) != _units(own.skip(1))) return "the two amounts differ";
        if (own.every((r) => r.linkedTo.isNotEmpty)) {
          return "both are linked to bank rows of their own, so neither is too many";
        }
        if (own.any((r) => r.linkedTo.isEmpty && !_open.contains(r.id))) return "one of them isn't in question";
        if (banks.isNotEmpty && (own.any((r) => r.linkedTo.isNotEmpty) || bank != _units(own.take(1)))) {
          return "the bank row isn't the one of this payment";
        }
      case FindingKind.otherAccount:
        if (banks.length != 1 ||
            own.length != 1 ||
            held.length != 2 ||
            own.single.isItem ||
            own.single.currency != banks.single.currency ||
            bank != entry) {
          return "needs one bank row and one transaction of another account with the same amount";
        }
        if (own.single.linkedTo.isNotEmpty) return "${own.single.id} is linked in its own account";
      case FindingKind.refund:
        if (banks.length != 1 || own.isEmpty || bank <= 0 || own.any((r) => r.source != LookupSource.app)) {
          return "needs one bank row with a positive amount, and the purchase or its items";
        }
        if (own.any((r) => r.route != null)) return "a transfer is no purchase that money can come back for";
        if (own.length > 1 && own.any((r) => !r.isItem || r.itemOf != own.first.itemOf)) {
          return "several things that came back have to be items of one receipt";
        }
        if (own.any((r) => r.amount >= 0)) return "what came back has to be an expense";
        if (bank > -entry) return "${_moneyOf(bank)} came back, but this cost ${_moneyOf(-entry)}";
        DateTime back = banks.single.date;
        if (own.any((r) => !r.date.isBefore(DateTime(back.year, back.month, back.day + 1)))) {
          return "the purchase is later than the refund";
        }
      case FindingKind.passThrough:
        if (banks.length < 2 || held.length > 1) return "needs two or more bank rows of one account";
        if (bank != 0) return "these rows add up to ${_moneyOf(bank)}, not to zero";
        // Rows with one name are a cancelled payment.
        if (!_sameName(banks) && !_hasOtherSide(banks)) {
          return "no other account has the other side of one of these rows, and their names differ, so they are neither "
              "money that passed through nor a cancelled payment";
        }
      case FindingKind.transfer:
        if (banks.length != 2 || held.length != 2 || (banks.first.amount < 0) == (banks.last.amount < 0)) {
          return "needs a bank row of one account with money out and one of another account with money in";
        }
        if (banks.first.currency == banks.last.currency && bank != 0) return "the two amounts differ";
        for (LookupRow row in banks) {
          LookupRow? has = _openEntries
              .where((e) =>
                  e.route != null &&
                  e.accountPk == row.accountPk &&
                  _units([e]) == _units([row]) &&
                  e.date.difference(row.date).inDays.abs() <= reconcileDayLimit)
              .firstOrNull;
          if (has != null) return "the app has this transfer already: report ${row.id} and ${has.id} as a same_payment";
        }
    }
    if (_wasRejected(kind, banks, own)) return "the user turned this down before";
    return null;
  }

  // Returns the suggestions that `findings` give, and what they and the rows left over explain, by the key of each asked
  // account. A finding with a problem, or one that the model isn't sure enough of, gives none. One that joins two
  // accounts is suggested for the first asked one.
  Map<String, ReconcileOutcome> outcomesOf(List<ReconcileFinding> findings, {DateTime? now}) {
    Map<int, String> problems = problemsOf(findings);
    Map<String, ReconcileRow> known = {
      for (ReconcileAccount account in accounts) ...{
        for (ReconcileRow row in [...account.input.banks, ...account.input.cashcaval]) row.key: row,
        for (ReconcileGap gap in account.input.gaps)
          for (ReconcileRow row in [...gap.banks, gap.entry]) row.key: row,
      },
    };
    ReconcileRow asRow(ReconcileSide side, LookupRow row, {String? key}) => ReconcileRow(
        side: side, key: key ?? row.key, date: row.date, amount: row.amount, text: row.text);
    List<(Set<String?>, JudgedCandidate)> picked = [
      for (var (int i, ReconcileFinding finding) in findings.indexed)
        if (finding.sure && !problems.containsKey(i))
          () {
            FindingKind kind = finding.kind!;
            List<LookupRow> banks = [for (String id in finding.bankIds) rows.byId[id]!];
            List<LookupRow> own = [
              if (!finding.bankOnly)
                for (String id in finding.entryIds) rows.byId[id]!,
            ]
              // The entry to spare is the last one, so a linked one comes first.
              ..sort((a, b) => (a.linkedTo.isEmpty ? 1 : 0).compareTo(b.linkedTo.isEmpty ? 1 : 0));
            return (
              {
                for (LookupRow row in [...banks, ...own])
                  if (isAsked(row)) row.accountPk,
              },
              (
                candidate: ReconcileCandidate(_kindOf(kind, banks, own), [
                  for (LookupRow row in banks) known[row.key]!,
                  for (LookupRow row in own)
                    switch (kind) {
                      FindingKind.refund => asRow(ReconcileSide.purchase, row, key: _purchaseKey(row)),
                      FindingKind.otherAccount => asRow(ReconcileSide.other, row),
                      _ => known[row.key] ?? asRow(ReconcileSide.linked, row),
                    },
                ]),
                certainty: finding.certainty,
              ),
            );
          }(),
    ];
    return {
      for (ReconcileAccount account in askedAccounts)
        account.pk: reconcileOutcome(
          [for (var (Set<String?> held, JudgedCandidate p) in picked) if (held.first == account.pk) p],
          account.input,
          further: [
            for (var (Set<String?> held, JudgedCandidate p) in picked)
              if (held.first != account.pk && held.contains(account.pk)) p,
          ],
          now: now,
        ),
    };
  }

  // Returns the outcome for the only asked account.
  ReconcileOutcome outcomeOf(List<ReconcileFinding> findings, {DateTime? now}) =>
      outcomesOf(findings, now: now).values.single;

  // Returns the fits that no finding of `findings` uses a row of.
  List<ReconcileFit> unused(List<ReconcileFinding> findings) {
    Set<String> used = {for (ReconcileFinding finding in findings) ...finding.usedIds};
    return [
      for (ReconcileFit fit in fits)
        if (fit.worthAsking && !fit.rows.any((row) => used.contains(row.id))) fit,
    ];
  }
}

// Reads the unlinked rows of `asked` and everything that a conversation about them can ask for. The other linked accounts
// are read too, since a row can have its other half there.
Future<ReconcileCase> loadReconcileCase(
  FinanceDatabase db,
  List<ExternalAccount> asked, {
  String? focusPk,
  Set<String> rejected = const {},
  DateTime? now,
}) async {
  now ??= DateTime.now();
  Set<String> askedPks = {for (ExternalAccount a in asked) a.externalAccountPk};
  List<ExternalAccount> all = [
    ...asked,
    for (ExternalAccount a in await db.externalAccountsDao.getAccounts())
      if (!askedPks.contains(a.externalAccountPk)) a,
  ];
  List<ReviewQueue> queues = [for (ExternalAccount a in all) await loadReviewQueue(db, a, now: now)];
  ReconcileRows rows = await loadReconcileRows(db, [for (ReviewQueue q in queues) q.balances]);
  LookupRow? rowOf(String? key) => rows.byId[rows.idOf[key]];
  Map<String, String> wallets = {
    for (TransactionWallet w in await db.select(db.wallets).get()) w.walletPk: w.name,
  };
  List<ReconcileAccount> accounts = [];
  Set<String> askedGaps = {};
  List<LinkQuestion> questions = [];
  List<MatcherGuess> guesses = [];
  for (var (int i, ReviewQueue queue) in queues.indexed) {
    ExternalAccount account = all[i];
    BalanceCheck check = queue.balances.check;
    bool isAsked = i < asked.length;
    ReconcileInput input =
        await loadReconcileInput(db, account, focusPk: focusPk, now: now, loaded: queue.balances);
    DateTime? slateDay = switch (queue.balances.input.slate) {
      BalanceRowInput slate when slate.startOfDay => dayOfTime(slate.time),
      BalanceRowInput slate => addDays(dayOfTime(slate.time), slate.wholeDay || slate.endOfItsDay ? 1 : 0),
      null => null,
    };
    accounts.add(ReconcileAccount(
      name: wallets[account.walletFk] ?? account.storedName,
      input: input,
      since: slateDay != null && (input.bankFrom?.isAfter(slateDay) ?? false) ? input.bankFrom : slateDay,
      agreedOn: check.anchor,
      asked: isAsked,
      balance: switch (check.kind) {
        BalanceCheckKind.ok || BalanceCheckKind.timing => BalanceState.agree,
        BalanceCheckKind.difference => BalanceState.differ,
        BalanceCheckKind.cantCheck => BalanceState.unknown,
      },
    ));
    for (ConflictCard card in queue.conflicts) {
      if (card.kind == ExternalConflict.amountsDiffer || card.kind == ExternalConflict.groupDoesntAddUp) {
        askedGaps.add(card.entry!.key);
        continue;
      }
      LookupRow? bank = rowOf(card.row.pk);
      if (!isAsked || bank == null) continue;
      questions.add((
        conflict: card.kind,
        bank: bank,
        entries: [for (ReviewEntry entry in [?card.entry, ...card.duplicates]) ?rowOf(entry.key)],
      ));
    }
    if (!isAsked) continue;
    for (SuggestionCard card in queue.suggested) {
      // The fits by amount name these purchases already.
      if (card.refundByAmount) continue;
      for (ReviewRow row in card.rows) {
        LookupRow? bank = rowOf(row.pk);
        if (bank == null) continue;
        guesses.add((
          kind: card.kind,
          bank: bank,
          rows: [
            for (ReviewEntry entry in [?card.entry, ...card.entries]) ?rowOf(entry.key),
            for (ReviewRow other in card.rows)
              if (card.kind == ExternalMatchKind.pairSuggested && other.pk != row.pk) ?rowOf(other.pk),
            ?rowOf(card.otherExternal?.externalTransactionPk),
          ],
        ));
      }
    }
  }
  // Money that the user moved between two of these accounts names them.
  Set<String> names = {for (ReconcileAccount a in accounts) a.name};
  Set<String> ownNames = {
    for (LookupRow entry in rows.entries)
      if (entry.route?.split(" → ").every(names.contains) ?? false)
        for (String id in entry.linkedTo)
          for (ReviewQueue queue in queues)
            if (queue.state.transactions[rows.byId[id]!.key]?.counterparty case String name) name.trim(),
  };
  return ReconcileCase(
    accounts: accounts,
    ownNames: {for (String name in ownNames) if (accounts.any((a) => a.input.knownNames.contains(name))) name},
    rows: rows,
    rejected: rejected,
    today: now,
    questions: questions,
    guesses: guesses,
    settledGaps: {
      for (ReconcileAccount account in accounts)
        for (ReconcileGap gap in account.input.gaps)
          if (!askedGaps.contains(gap.entry.key)) gap.entry.key,
    },
  );
}

// What the conversation writes and answers. It hides the names of people and the long numbers in every text, unless
// the user turned that off (`hidden` false), and refuses to write a text that still holds a name.
class ReconcileScribe {
  ReconcileScribe(this.subject, {this.hidden = true})
      : _hiding = hidden
            ? ReconcileHiding(subject.knownNames,
                own: subject.ownNames, seed: subject.accounts.first.input.maskSeed)
            : null;

  final ReconcileCase subject;
  final bool hidden;
  final ReconcileHiding? _hiding;
  final Map<String, String> _texts = {};
  // How many rows Gemini got on top of the first message.
  int fetched = 0;

  // Returns a row's text as the model sees it. A side of a transfer also says where the money went.
  String textOf(LookupRow row) => _texts[row.id] ??= [
        reconcileText(row.text, _hiding),
        if (row.route != null) "[${reconcileText(row.route!, _hiding)}]",
      ].join(" ");

  final Map<String, String> _accounts = {};
  String _nameOf(String account) => _accounts[account] ??= reconcileText(account, _hiding);

  // Returns a text of the model as the user reads it: with the names of the people, and the texts of rows in place of
  // their IDs.
  String readable(String text) => (_hiding?.restore(text) ?? text).replaceAllMapped(
        _rowId,
        (m) => subject.rows.byId[m[0]] == null ? m[0]! : subject.rows.byId[m[0]]!.text,
      );

  static final RegExp _rowId = RegExp(r"\b[abio]\d+\b");

  // Returns what the bank printed for the rows that the entry `row` is linked to, and nothing for a bank row.
  String _bankTextOf(LookupRow row) => row.source == LookupSource.bank
      ? ""
      : [for (String id in row.linkedTo) textOf(subject.rows.byId[id]!)].join(" + ");

  // Checks the texts of `rows` for names that are still in them.
  void _guard(Iterable<LookupRow> rows) {
    if (!hidden) return;
    List<String> leaks = findNameLeaks(
      [
        for (LookupRow row in rows) withoutPlaceholders(textOf(row)),
        for (String account in {for (LookupRow row in rows) row.account}) withoutPlaceholders(_nameOf(account)),
      ],
      subject.knownNames,
    );
    if (leaks.isNotEmpty) throw ReconcileLeakException(leaks);
  }

  static String _day(DateTime date) =>
      "${date.year}-${date.month.toString().padLeft(2, "0")}-${date.day.toString().padLeft(2, "0")}";

  static String _cell(String text) =>
      text.contains(",") || text.contains('"') ? '"${text.replaceAll('"', "'")}"' : text;

  String _csv(Iterable<LookupRow> rows, {bool accounts = true, bool links = false, bool bankTexts = false}) => [
        [
          "id",
          if (accounts) "account",
          "date",
          "amount",
          "text",
          if (links) "linked_to",
          if (bankTexts) ...["bank_text", "item_of"],
        ].join(","),
        for (LookupRow row in rows)
          [
            row.id,
            if (accounts) _cell(_nameOf(row.account)),
            _day(row.date),
            subject._money(row.amount),
            _cell(textOf(row)),
            if (links) row.linkedTo.join(" + "),
            if (bankTexts) ...[_cell(_bankTextOf(row)), row.itemOf?.id ?? ""],
          ].join(","),
      ].join("\n");

  String _sum(Iterable<LookupRow> rows) => subject._money(rows.fold(0.0, (sum, row) => sum + row.amount));

  // Sums up one account: its period, both sides, and how the balances compare.
  String _summary(ReconcileAccount account) {
    DateTime start = subject.startOf(account);
    List<LookupRow> since(List<LookupRow> rows) => [
          for (LookupRow row in rows)
            if (row.accountPk == account.pk && !row.date.isBefore(start)) row,
        ];
    List<LookupRow> banks = since(subject.rows.banks);
    List<LookupRow> entries = since(subject.rows.entries);
    double? difference = account.input.difference;
    double offBy = account.input.rowsOffBy;
    List<String> newer = [for (String key in account.input.newer.keys) ?subject.rows.idOf[key]];
    return [
      "Account ${_nameOf(account.name)} (${account.input.currency.toUpperCase()}), ${_day(start)} to "
          "${_day(subject.today)}: the bank has ${banks.length} rows, sum ${_sum(banks)}. The app has "
          "${entries.length} transactions, sum ${_sum(entries)}.",
      switch (account.balance) {
        BalanceState.agree => "The balances agree.",
        BalanceState.differ when difference != null =>
          "The bank's balance minus the app's: ${subject._money(difference)}."
              "${account.agreedOn == null ? "" : " They last agreed on ${_day(account.agreedOn!)}."}",
        _ => "No balance of the bank is known.",
      },
      if (offBy.abs() >= 0.005)
        "The bank's rows add up to ${subject._money(offBy.abs())} ${offBy > 0 ? "more" : "less"} than its balances "
            "moved, so its list lacks rows.",
      if (newer.isNotEmpty) "Newer than the bank's last balance, so still on their way: ${newer.join(", ")}.",
    ].join(" ");
  }

  // The parts of the first message: the accounts with the bank's side, the app's side, and what the device worked out.
  // The last one is left out when nothing fits.
  late final List<String> firstMessage = () {
    ReconcileCase c = subject;
    List<ReconcileAccount> asked = c.askedAccounts;
    List<String> others = [for (ReconcileAccount a in c.accounts) if (!a.asked) _nameOf(a.name)];
    bool several = asked.length > 1;
    _guard([...c.banks, ...c.entries]);
    String fits = _fits();
    return [
      [
        for (ReconcileAccount account in asked) _summary(account),
        if (c.ownNames.isNotEmpty)
          "Money that the user moves between their own accounts carries their name: "
              "${{for (String name in c.ownNames) reconcileText(name, _hiding)}.join(", ")}.",
        "Rows since ${_day(c.rows.from)} can be fetched"
            "${others.isEmpty ? "" : ", also those of ${others.join(", ")}"}.",
        "",
        "Unlinked bank rows, ${c.banks.length}, sum ${_sum(c.banks)}:",
        _csv(c.banks, accounts: several),
      ].join("\n"),
      [
        "Unlinked app transactions, ${c.entries.length}, sum ${_sum(c.entries)}:",
        _csv(c.entries, accounts: several),
      ].join("\n"),
      if (fits.isNotEmpty) fits,
    ];
  }();

  String _joined(List<LookupRow> rows) => rows.map((r) => r.id).join(" + ");

  // Returns how many bank rows of their account have the amount of `entries` around the same days.
  String _near(List<LookupRow> entries) {
    int count = subject.rows.banks
        .where((row) =>
            row.accountPk == entries.first.accountPk &&
            (row.amount - entries.first.amount).abs() < subject.rows.unit &&
            entries.any((entry) => row.date.difference(entry.date).inDays.abs() <= 3))
        .length;
    return count == 1 ? "1 row" : "$count rows";
  }

  // Returns a fit on one line.
  String _line(ReconcileFit fit) {
    String days = fit.daysApart == 1 ? "1 day apart" : "${fit.daysApart} days apart";
    String pair = "${_joined(fit.banks)} and ${_joined(fit.entries)}";
    return switch (fit.reason) {
      FitReason.sameAmount => "$pair: same amount, $days",
      FitReason.oppositeSign => "$pair: opposite sign, $days",
      FitReason.sameDigits => "$pair: same digits in another order, $days",
      FitReason.closeAmount => "$pair: amounts ${fit.percentApart}% apart, $days",
      FitReason.sum => fit.banks.length > 1
          ? "${_joined(fit.entries)} = ${_joined(fit.banks)}"
          : "${_joined(fit.banks)} = ${_joined(fit.entries)}",
      FitReason.linkedGap => fit.banks.length > 1
          ? "${_joined(fit.entries)} is linked to ${_joined(fit.banks)}, which add up to ${_sum(fit.banks)}"
          : "${_joined(fit.banks)} is linked to ${_joined(fit.entries)}, but the amounts differ",
      FitReason.cancelsOut => "${_joined(fit.banks)} cancel out, $days"
          "${switch (fit.evidence) {
            [] => "",
            [LookupRow(source: LookupSource.bank), ...] => ", and ${_joined(fit.evidence)} of another account fits one of them",
            _ => ", and the app has ${_joined(fit.evidence)} between other accounts",
          }}",
      FitReason.betweenAccounts => "${_joined(fit.banks)}: a transfer between two accounts? $days",
      FitReason.named => _joined([...fit.rows]),
      FitReason.typedTwice => "${_joined(fit.entries)}: typed twice? $days, and the bank has ${_near(fit.entries)} of this amount",
      FitReason.otherAccount => "$pair: in another account, $days",
      FitReason.refund => "${_joined(fit.banks)} gives back ${_joined(fit.entries)}, bought ${_day(fit.entries.first.date)}",
    };
  }

  // Returns a question of the review queue on one line.
  String _questionLine(LinkQuestion question) {
    String entries = _joined(question.entries);
    String bank = question.bank.id;
    return switch (question.conflict) {
      ExternalConflict.notConfirmed => "$bank: the bank's complete lists don't have it",
      ExternalConflict.sourcesDisagree => "$bank: its sources report different data",
      ExternalConflict.duplicateInCashcaval => "$bank: $entries fit it alike, typed twice?",
      ExternalConflict.duplicateFromBank => "$bank: the bank may have listed it twice",
      ExternalConflict.amountsDiffer || ExternalConflict.groupDoesntAddUp => "$bank and $entries: amounts differ",
    };
  }

  // Returns what the matcher proposes for a bank row on one line.
  String _guessLine(MatcherGuess guess) {
    String bank = guess.bank.id;
    String rows = _joined(guess.rows);
    return switch (guess.kind) {
      ExternalMatchKind.otherAccountSuggested => "$bank is $rows of another account",
      ExternalMatchKind.transferSuggested => "$bank and $rows are one transfer",
      ExternalMatchKind.pairSuggested => "$bank and $rows cancel out",
      ExternalMatchKind.refundSuggested => "$bank gives back $rows",
      ExternalMatchKind.markPaidSuggested => "$bank pays a planned transaction",
      _ => "$bank = $rows",
    };
  }

  // The fits, the open questions and the matcher's guesses, with the rows that the first message doesn't show
  // otherwise: linked ones, those of other accounts, and purchases.
  String _fits() {
    Set<String> named = {};
    // The matcher looks at two rows at a time, so it takes a half of a transfer past an account for a whole one.
    Set<String> passed = passedThrough(subject.fits);
    List<MatcherGuess> guesses = [
      for (MatcherGuess guess in subject.guesses)
        if ((guess.rows.isNotEmpty || guess.kind == ExternalMatchKind.markPaidSuggested) &&
            ![guess.bank, ...guess.rows].any((row) => passed.contains(row.id)))
          // Both rows of a pair or a transfer say the same.
          if (named.add(({guess.bank.id, for (LookupRow row in guess.rows) row.id}.toList()..sort()).join(" "))) guess,
    ];
    if (subject.fits.isEmpty && subject.questions.isEmpty && guesses.isEmpty) return "";
    Set<String> shown = {for (LookupRow row in [...subject.banks, ...subject.entries]) row.id};
    Map<String, LookupRow> further = {};
    for (LookupRow row in [
      for (ReconcileFit fit in subject.fits) ...[...fit.rows, ...fit.evidence],
      for (MatcherGuess guess in guesses) ...guess.rows,
      for (LinkQuestion question in subject.questions) ...[question.bank, ...question.entries],
    ]) {
      // An item says little without its receipt.
      for (LookupRow each in [?row.itemOf, row]) {
        if (!shown.contains(each.id)) further[each.id] = each;
      }
    }
    _guard([
      ...further.values,
      for (LookupRow row in further.values)
        for (String id in row.linkedTo) subject.rows.byId[id]!,
    ]);
    return [
      if (subject.fits.isNotEmpty) ...[
        "Rows whose numbers can fit, as the app calculated. Many are chance, so judge their texts:",
        for (ReconcileFit fit in subject.fits) _line(fit),
      ],
      if (subject.questions.isNotEmpty) ...[
        if (subject.fits.isNotEmpty) "",
        "What the app asks the user about other rows:",
        for (LinkQuestion question in subject.questions) _questionLine(question),
      ],
      if (guesses.isNotEmpty) ...[
        "",
        "The app's own guesses, which can be wrong:",
        for (MatcherGuess guess in guesses) _guessLine(guess),
      ],
      if (further.isNotEmpty) ...[
        "",
        "The rows above that are linked already, in another account, or bought earlier:",
        _csv(further.values, links: true, bankTexts: true),
      ],
    ].join("\n");
  }

  // Runs get_transactions.
  Map<String, Object?> getTransactions(Map<String, Object?> arguments) {
    LookupFilter? filter = LookupFilter.fromArguments(arguments);
    if (filter == null) return {"error": "source has to be bank, app or other_accounts"};
    LookupAnswer answer = subject.rows.find(
      filter,
      textOf: (row) => row.linkedTo.isEmpty ? textOf(row) : "${textOf(row)} ${_bankTextOf(row)}",
      accountOf: (row) => _nameOf(row.account),
    );
    int left = reconcileFetchLimit - fetched;
    List<LookupRow> rows = [];
    for (LookupRow row in answer.rows) {
      if (rows.length + 1 + row.items.length > left) break;
      rows.addAll([row, ...row.items]);
    }
    _guard([
      ...rows,
      for (LookupRow row in rows)
        for (String id in row.linkedTo) subject.rows.byId[id]!,
    ]);
    fetched += rows.length;
    int whole = rows.where((row) => !row.isItem).length;
    return {
      "count": answer.count,
      if (rows.isNotEmpty)
        "rows": _csv(rows,
            links: filter.source != LookupSource.otherAccounts, bankTexts: filter.source == LookupSource.app),
      if (whole < answer.count)
        "note": left <= rows.length || whole < answer.rows.length
            ? "No more rows can be sent. Report what you have."
            : "Only the first $whole are here. Narrow the filter.",
    };
  }

  // Returns what the texts say of each row of `fit`. A linked entry also says what the bank printed for it.
  List<String> _rowsOf(ReconcileFit fit) => [
        for (LookupRow row in {...fit.rows, ...fit.evidence})
          "${row.id} ${_nameOf(row.account)} ${_day(row.date)} ${subject._money(row.amount)} ${textOf(row)}"
              "${row.source == LookupSource.bank || row.linkedTo.isEmpty ? "" : "; the bank's row: ${_bankTextOf(row)}"}",
      ];

  // Returns the questions whether the rows of `fits` belong together, for the decision model `model`.
  AiRequest questionsAbout(List<ReconcileFit> fits, {required String model}) {
    _guard([
      for (ReconcileFit fit in fits)
        for (LookupRow row in {...fit.rows, ...fit.evidence}) ...[
          row,
          for (String id in row.linkedTo) subject.rows.byId[id]!,
        ],
    ]);
    String owner = {for (String name in subject.ownNames) reconcileText(name, _hiding)}.join(", ");
    return AiRequest(
      purpose: AiPurpose.reconcileRows,
      instructions: reconcileQuestionsAbout(owner.isEmpty ? null : owner),
      model: model,
      questions: [
        for (var (int i, ReconcileFit fit) in fits.indexed)
          reconcileQuestion("q${i + 1}", fit, line: _line(fit), rows: _rowsOf(fit)),
      ],
    );
  }

  // The fits that the questions of the conversation are about, the likelier ones first.
  late final List<ReconcileFit> asked = [
    for (ReconcileFit fit in subject.fits) if (fit.worthAsking) fit,
    for (ReconcileFit fit in subject.fits)
      if (!fit.worthAsking && fit.reason == FitReason.closeAmount) fit,
  ].take(reconcileQuestionLimit).toList();

  // Answers a report that has problems.
  Map<String, Object?> refusal(Map<int, String> problems) => {
        "ok": false,
        "problems": [for (MapEntry<int, String> p in problems.entries) "Finding ${p.key + 1}: ${p.value}"],
        "note": "The app keeps the other findings. Call report with only the corrected ones, or with an empty list.",
      };

  // Answers a report that leaves lines of the first message without a finding, with what the rows of each say.
  Map<String, Object?> further(List<ReconcileFit> unused) => {
        "ok": true,
        "not_used": [
          for (var (int i, ReconcileFit fit) in unused.indexed)
            {
              "line": i + 1,
              "fit": _line(fit),
              "rows": _rowsOf(fit),
            },
        ],
        "note": "The app keeps these findings. The lines above fit by their numbers too, and no finding uses their "
            "rows. Call judge with a verdict for every line.",
      };
}

// Returns the request that opens the conversation, which the Ask AI sheet and the Prompt Preview show. `labels` and
// `notes` name its data parts there. The model writes its advice in the language with the code `language`.
// With `decisionModel`, that model judges what fits by its numbers before the conversation starts.
AiRequest buildReconcileConversation(
  ReconcileScribe scribe, {
  required String model,
  String? decisionModel,
  String language = "en",
  List<String> labels = const [],
  List<String> notes = const [],
}) =>
    AiRequest(
      purpose: AiPurpose.reconcileRows,
      instructions: reconcileConversationInstructions +
          "\nWrite the advice in the language with the code $language. Name a row by its text, date and amount, not by "
              "its ID.\n" +
          (scribe.hidden ? reconcileConversationHidden : ""),
      data: scribe.firstMessage,
      dataLabels: labels,
      dataNotes: notes,
      functions: reconcileFunctions,
      model: model,
      temperature: geminiDefaultTemperature,
      first: decisionModel == null || scribe.asked.isEmpty
          ? null
          : scribe.questionsAbout(scribe.asked, model: decisionModel),
    );

// What a conversation gave: the findings, and what else the model has to say.
typedef ReconcileAnswer = ({List<ReconcileFinding> findings, String? advice});

// Asks a decision model, as decideAi does.
typedef ReconcileDecide = Future<AiDecisions> Function(AiRequest request, {AiCancellation? cancellation});

// Sends the next request of the conversation, as converseAi does.
typedef ReconcileConverse = Future<AiTurn> Function(
  AiRequest request,
  List<(AiTurn, AiFunctionResults)> turns, {
  String? only,
  AiCancellation? cancellation,
});

// A conversation that `request` opens. It keeps its turns, so that one that was cut off goes on where it stopped: an
// answer is slow and can cost money.
class ReconcileConversation {
  // The most lines that the model is asked about after its report.
  static const int _mostLines = 40;

  ReconcileConversation(this.request, this.scribe);

  final AiRequest request;
  final ReconcileScribe scribe;
  // What was said so far, for the next request and for the diagnostics.
  final List<(AiTurn, AiFunctionResults)> turns = [];

  // How likely the rows of each fit that the questions are about belong together. Null while no decision model said so:
  // the text model judges them then.
  List<double>? _likely;
  String? _decided;
  List<ReconcileFinding> _kept = [];
  String? _advice;
  // Whether the text model handed in a report that the app could use.
  bool _reported = false;
  // The lines that the report left out, once the model has been asked about them.
  List<ReconcileFit>? _asked;
  // Whether the model can only report from now on.
  bool _onlyReport = false;
  bool _done = false;

  // Whether the decision model answered.
  bool get isDecided => _likely != null;

  // What both models said, as JSON, or null while neither did.
  String? get transcript {
    if (turns.isEmpty && _decided == null) return null;
    return reconcileTranscript(turns, decided: _decided);
  }

  // Whether another run would start over. The rounds are used up, or everything is answered.
  bool get isOver => _done || turns.length >= reconcileRounds;

  // Returns the conversation to hold when the user asks again after `earlier`, so that no model answers the same twice:
  // `earlier` itself when it asks the same and isn't over, or else this one. It takes over the decision model's answers
  // when its questions were the same, and the text model's turns when only the decision model is another one.
  ReconcileConversation after(ReconcileConversation earlier) {
    if (!earlier.isOver &&
        earlier.request.model == request.model &&
        earlier.request.instructions == request.instructions &&
        listEquals(earlier.request.data, request.data)) {
      if (earlier.request.first?.model == request.first?.model) return earlier;
      // Which lines a report leaves out depends on the decision model, so the turns count only up to the first report.
      if (!earlier._reported) {
        turns.addAll(earlier.turns);
        scribe.fetched = earlier.scribe.fetched;
        _onlyReport = earlier._onlyReport;
        _advice = earlier._advice;
      }
    }
    AiRequest? questions = request.first, before = earlier.request.first;
    if (questions != null &&
        before?.model == questions.model &&
        before?.instructions == questions.instructions &&
        listEquals([for (AiQuestion q in before!.questions!) q.text], [for (AiQuestion q in questions.questions!) q.text])) {
      _likely = earlier._likely;
      _decided = earlier._decided;
    }
    return this;
  }

  // Asks the decision model, sends the rounds that are left, and returns what the models found. After the first report
  // that the app could use, that is also what they found by the time the rounds run out or a call fails. `onFetched` hears
  // how many more rows the text model got. Throws an AiException for a call that fails before such a report, after which
  // another run goes on, or when the text model never hands one in: the decision model's answers alone are no result.
  Future<ReconcileAnswer> run({
    required ReconcileConverse converse,
    ReconcileDecide? decide,
    AiCancellation? cancellation,
    void Function(int rows)? onFetched,
  }) async {
    if (request.first case AiRequest questions when decide != null && _likely == null) {
      try {
        AiDecisions answers = await decide(questions, cancellation: cancellation);
        _likely = [for (AiQuestion question in questions.questions!) answers.yes[question.id] ?? 0];
        _decided = answers.text;
      } on AiException {
        // The text model judges the fits then.
      }
    }
    while (!isOver) {
      AiTurn turn;
      try {
        turn = await converse(
          request,
          turns,
          only: _asked != null
              ? judgeFunction
              : _onlyReport || turns.length >= reconcileRounds - 2
                  ? reportFunction
                  : null,
          cancellation: cancellation,
        );
      } on AiException {
        if (!_reported) rethrow;
        break;
      }
      turns.add((turn, [for (AiFunctionCall call in turn.calls) (call, _answer(turn, call))]));
      if (scribe.fetched > 0) onFetched?.call(scribe.fetched);
      // An answer in words instead of a call.
      if (turn.calls.isEmpty) _onlyReport = true;
    }
    if (!_reported) {
      throw AiException(AiErrorKind.malformedAnswer, detail: "no report", answer: transcript);
    }
    return (findings: isDecided ? await _settled(decide!, cancellation) : _kept, advice: _advice);
  }

  // Returns the findings of the fits that the decision model says yes to, and what else the text model found, as far as
  // the decision model agrees. Of two findings with one row, one whose numbers agree counts before one with a close
  // amount, then the likelier one, and then the one with closer days.
  Future<List<ReconcileFinding>> _settled(ReconcileDecide decide, AiCancellation? cancellation) async {
    String rowsOf(Iterable<String> ids) => (ids.toList()..sort()).join(" ");
    ReconcileFinding findingOf(ReconcileFit fit, double likely) => ReconcileFinding(
          kind: fit.kind,
          bankIds: [for (LookupRow row in fit.banks) row.id],
          entryIds: [for (LookupRow row in fit.entries) row.id],
          certainty: likely,
          textsFit: true,
        );
    List<(ReconcileFit, double)> yes(List<ReconcileFit> fits, List<double> likely) => [
          for (var (int i, ReconcileFit fit) in fits.indexed)
            if (likely[i] >= reconcileCertainty) (fit, likely[i]),
        ]..sort((a, b) {
            int closeOf(ReconcileFit fit) => fit.reason == FitReason.closeAmount ? 1 : 0;
            int byLikely = (b.$2 * 10).round().compareTo((a.$2 * 10).round());
            return [closeOf(a.$1).compareTo(closeOf(b.$1)), byLikely, a.$1.daysApart.compareTo(b.$1.daysApart)]
                .firstWhere((order) => order != 0, orElse: () => 0);
          });
    List<ReconcileFinding> found = [for (var (fit, likely) in yes(scribe.asked, _likely!)) findingOf(fit, likely)];

    Set<String> decided = {
      for (ReconcileFit fit in scribe.asked) rowsOf([for (LookupRow row in fit.rows) row.id]),
    };
    List<ReconcileFinding> further = [
      for (ReconcileFinding finding in _kept)
        if (finding.sure && !decided.contains(rowsOf(finding.usedIds))) finding,
    ];
    if (further.isNotEmpty) {
      List<LookupRow> rowsBy(List<String> ids) => [for (String id in ids) scribe.subject.rows.byId[id]!];
      List<ReconcileFit> fits = [
        for (ReconcileFinding finding in further)
          ReconcileFit(finding.kind!, FitReason.named, rowsBy(finding.bankIds),
              finding.bankOnly ? const [] : rowsBy(finding.entryIds),
              evidence: finding.bankOnly ? rowsBy(finding.entryIds) : const []),
      ];
      try {
        AiRequest questions = scribe.questionsAbout(fits, model: request.first!.model);
        AiDecisions answers = await decide(questions, cancellation: cancellation);
        List<double> likely = [for (AiQuestion question in questions.questions!) answers.yes[question.id] ?? 0];
        found.addAll([for (var (fit, likely) in yes(fits, likely)) findingOf(fit, likely)]);
      } on AiException {
        found.addAll(further);
      }
    }
    Map<int, String> problems = scribe.subject.problemsOf(found);
    return [
      for (var (int i, ReconcileFinding finding) in found.indexed)
        if (!problems.containsKey(i)) finding,
    ];
  }

  Map<String, Object?> _answer(AiTurn turn, AiFunctionCall call) {
    if (call.name == getTransactionsFunction) return scribe.getTransactions(call.arguments);
    if (call.name == judgeFunction) return _judged(call.arguments["verdicts"]);
    if (call.name != reportFunction) return {"error": "There is no such function"};
    if (call.arguments["findings"] is! List) return {"error": "findings has to be a list"};
    // Some models write next to the call what others put into it.
    String? written = [
      if (call.arguments["advice"] case String text) text,
      turn.text,
    ].map((text) => text.trim()).where((text) => text.isNotEmpty).firstOrNull;
    if (written != null) _advice = scribe.readable(written);
    // A later report can repeat what the app has kept, and the app leaves out two payments that the model took for one,
    // because asking for a correction costs a request. The others keep their place in this report.
    List<(int, ReconcileFinding)> fresh = [
      for (var (int place, ReconcileFinding finding)
          in ReconcileFinding.listFrom(call.arguments["findings"]).indexed)
        if (!_kept.any((k) => k.kind == finding.kind && k.ids.toSet().containsAll(finding.ids)) &&
            !scribe.subject.joinsTwoPayments(finding))
          (place, finding),
    ];
    List<ReconcileFinding> all = [..._kept, for (var (_, ReconcileFinding finding) in fresh) finding];
    Map<int, String> problems = scribe.subject.problemsOf(all);
    int before = _kept.length;
    _kept = [
      for (var (int i, ReconcileFinding finding) in all.indexed)
        if (!problems.containsKey(i)) finding,
    ];
    // A report in which everything is wrong says no more than none.
    if (problems.isEmpty || _kept.isNotEmpty) _reported = true;
    if (problems.isNotEmpty) {
      return scribe.refusal({for (MapEntry<int, String> p in problems.entries) fresh[p.key - before].$1: p.value});
    }
    List<ReconcileFit> unused = _asked != null || isDecided ? const [] : scribe.subject.unused(_kept).take(_mostLines).toList();
    if (unused.isNotEmpty) {
      _asked = unused;
      return scribe.further(unused);
    }
    _done = true;
    return {"ok": true};
  }

  // Makes findings of the lines that belong together. Of two lines with one row, the surer one counts.
  Map<String, Object?> _judged(Object? verdicts) {
    List<ReconcileFit> lines = _asked ?? const [];
    if (lines.isEmpty) return {"error": "There is no question to answer"};
    if (verdicts is! List) return {"error": "verdicts has to be a list"};
    List<ReconcileFinding> further = [
      for (Object? verdict in verdicts)
        if (verdict case {"line": num line, "belongs": true, "confidence": num confidence})
          if (line >= 1 && line <= lines.length)
            ReconcileFinding(
              kind: lines[line.toInt() - 1].kind,
              bankIds: [for (LookupRow row in lines[line.toInt() - 1].banks) row.id],
              entryIds: [for (LookupRow row in lines[line.toInt() - 1].entries) row.id],
              certainty: (confidence / 100).clamp(0.0, 1.0).toDouble(),
              textsFit: true,
            ),
    ]..sort((a, b) => b.certainty.compareTo(a.certainty));
    List<ReconcileFinding> all = [..._kept, ...further];
    Map<int, String> problems = scribe.subject.problemsOf(all);
    _kept = [
      for (var (int i, ReconcileFinding finding) in all.indexed)
        if (!problems.containsKey(i)) finding,
    ];
    _done = true;
    return {"ok": true};
  }
}

// Returns the turns of a conversation as JSON, without the signatures that only the provider can read.
String reconcileTranscript(List<(AiTurn, AiFunctionResults)> turns, {String? decided}) => jsonEncode([
      if (decided != null) {"decisions": decided},
      for (var (AiTurn turn, AiFunctionResults results) in turns)
        {
          if (turn.text.isNotEmpty) "text": turn.text,
          "calls": [
            for (var (AiFunctionCall call, Map<String, Object?> result) in results)
              {"name": call.name, "arguments": call.arguments, "result": result},
          ],
        },
    ]);
