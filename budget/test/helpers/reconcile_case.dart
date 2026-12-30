import 'dart:convert';

import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/reconcileConversation.dart';
import 'package:budget/struct/external/reconcileFits.dart';
import 'package:budget/struct/external/reconcileLookup.dart';
import 'package:http/http.dart' as http;

// Builds the rows of a conversation without a database. All data is invented.
class CaseBuilder {
  CaseBuilder({this.people = const []});

  final List<String> people;
  final DateTime first = DateTime(2026, 10, 1);
  final List<LookupRow> banks = [];
  final List<LookupRow> entries = [];
  final List<LookupRow> others = [];

  DateTime day(int day) => DateTime(first.year, first.month, first.day + day, 12);

  // The rows are of the account Card, unless `account` names another one. An entry with a `route` is a side of a transfer.
  // A `foreign` payment was in another currency.
  LookupRow bank(int on, double amount, String text, {String account = "Card", bool foreign = false}) =>
      _add(banks, "b", LookupSource.bank, "e", on, amount, text, account: account, foreign: foreign);

  LookupRow entry(int on, double amount, String text, {String account = "Card", String? route}) =>
      _add(entries, "a", LookupSource.app, "t:", on, amount, text, account: account, route: route);

  // A transaction of an account that no bank reports.
  LookupRow other(int on, double amount, String text, {String? route}) =>
      _add(others, "o", LookupSource.otherAccounts, "t:other", on, amount, text, account: "Cash", route: route);

  // Adds a receipt with its items. The items are i1, i2, … over all receipts.
  LookupRow receipt(int on, String text, Map<String, double> items) {
    LookupRow receipt = _add(entries, "a", LookupSource.app, "c:", on,
        items.values.fold(0.0, (sum, amount) => sum + amount), text);
    for (MapEntry<String, double> item in items.entries) {
      int number = entries.fold(0, (sum, row) => sum + row.items.length) + 1;
      receipt.items.add(LookupRow(
        id: "i$number",
        source: LookupSource.app,
        key: "item$number",
        date: receipt.date,
        amount: item.value,
        text: item.key,
        account: receipt.account,
        accountPk: receipt.accountPk,
        currency: receipt.currency,
        itemOf: receipt,
      ));
    }
    return receipt;
  }

  LookupRow _add(List<LookupRow> rows, String prefix, LookupSource source, String key, int on, double amount,
      String text,
      {String account = "Card", String? route, bool foreign = false}) {
    LookupRow row = LookupRow(
      id: "$prefix${rows.length + 1}",
      source: source,
      key: "$key${rows.length + 1}",
      date: day(on),
      amount: amount,
      text: text,
      account: account,
      accountPk: source == LookupSource.otherAccounts ? null : keyOf(account),
      currency: "ron",
      route: route,
      foreign: foreign,
    );
    rows.add(row);
    return row;
  }

  // The key of the external account behind an account.
  static String keyOf(String account) => account == "Card" ? "acc" : "acc-$account";

  void link(LookupRow bank, LookupRow entry) {
    bank.linkedTo.add(entry.id);
    entry.linkedTo.add(bank.id);
  }

  ReconcileRows get rows => ReconcileRows(
      from: DateTime(2025, 12, 1), unit: 0.005, banks: banks, entries: entries, others: others);

  List<LookupRow> get openBanks => [for (LookupRow row in banks) if (row.linkedTo.isEmpty) row];
  List<LookupRow> get openEntries => [for (LookupRow row in entries) if (row.linkedTo.isEmpty) row];

  // `known` leaves out unlinked rows that aren't in question, such as those before the clean slate. `gaps` names the
  // entries that are linked to bank rows with another amount, and `asked` the accounts that the question is about.
  ReconcileCase build({
    Set<String> rejected = const {},
    double? difference,
    double rowsOffBy = 0,
    bool Function(LookupRow row)? known,
    List<LookupRow> gaps = const [],
    Set<String> settledGaps = const {},
    List<LinkQuestion> questions = const [],
    List<MatcherGuess> guesses = const [],
    Set<String>? asked,
    Set<String> ownNames = const {},
    int decimals = 2,
  }) {
    ReconcileRow row(LookupRow r, ReconcileSide side) =>
        ReconcileRow(side: side, key: r.key, date: r.date, amount: r.amount, text: r.text);
    bool inQuestion(LookupRow r) => known == null || known(r);
    return ReconcileCase(
      accounts: [
        for (String account in {"Card", for (LookupRow r in [...banks, ...entries]) r.account})
          ReconcileAccount(
            name: account,
            asked: asked == null || asked.contains(account),
            balance: difference == null ? BalanceState.unknown : BalanceState.differ,
            input: ReconcileInput(
              accountPk: keyOf(account),
              currency: "ron",
              decimals: decimals,
              difference: difference,
              rowsOffBy: rowsOffBy,
              banks: [
                for (LookupRow r in openBanks)
                  if (r.account == account && inQuestion(r)) row(r, ReconcileSide.bank),
              ],
              cashcaval: [
                for (LookupRow r in openEntries)
                  if (r.account == account && inQuestion(r)) row(r, ReconcileSide.cashcaval),
              ],
              gaps: [
                for (LookupRow entry in gaps)
                  if (entry.account == account)
                    ReconcileGap(
                      banks: [for (LookupRow b in banks) if (b.linkedTo.contains(entry.id)) row(b, ReconcileSide.bank)],
                      entry: row(entry, ReconcileSide.cashcaval),
                    ),
              ],
              knownNames: people,
              maskSeed: 7,
            ),
          ),
      ],
      rows: rows,
      rejected: rejected,
      today: day(60),
      questions: questions,
      guesses: guesses,
      ownNames: ownNames,
      settledGaps: settledGaps,
    );
  }
}

Map<String, Object?> finding(
  String kind,
  List<String> banks,
  List<String> entries, {
  int confidence = 90,
  String textFit = "sold",
}) =>
    {
      "kind": kind,
      "bank_ids": banks,
      "app_ids": entries,
      "text_fit": textFit,
      "confidence": confidence,
      "reason": "",
    };

AiFunctionCall report(List<Map<String, Object?>> findings, {String? advice}) =>
    AiFunctionCall(id: "r", name: reportFunction, arguments: {"findings": findings, "advice": ?advice});

// The model's verdicts on the lines that its report left out: how sure it is that each belongs together, or null.
AiFunctionCall judge(Map<int, int?> sure) => AiFunctionCall(id: "j", name: judgeFunction, arguments: {
      "verdicts": [
        for (var MapEntry(key: int line, value: int? confidence) in sure.entries)
          {"line": line, "why": "The texts", "belongs": confidence != null, "confidence": confidence ?? 90},
      ],
    });

AiFunctionCall fetch(Map<String, Object?> arguments) =>
    AiFunctionCall(id: "f", name: getTransactionsFunction, arguments: arguments);

// The findings of a model that is sure of every fit, as far as no row is in two of them. A payment typed twice comes
// first, with the bank row that both entries fit.
List<Map<String, Object?>> sureOfAll(ReconcileCase subject, {int confidence = 94}) {
  Set<String> used = {};
  List<Map<String, Object?>> found = [];
  void take(FindingKind kind, List<LookupRow> banks, List<LookupRow> entries) {
    List<String> ids = [for (LookupRow row in [...banks, ...entries]) row.id];
    if (ids.any(used.contains)) return;
    used.addAll(ids);
    found.add(finding(kind.wireName, [for (LookupRow r in banks) r.id], [for (LookupRow r in entries) r.id],
        confidence: confidence));
  }

  for (ReconcileFit fit in subject.fits) {
    if (fit.kind != FindingKind.duplicate) continue;
    bool open = fit.entries.every((row) => row.linkedTo.isEmpty);
    take(fit.kind, [
      if (open) ...subject.banks.where((b) => (b.amount - fit.entries.first.amount).abs() < 0.005).take(1),
    ], fit.entries);
  }
  for (ReconcileFit fit in subject.fits) {
    if (fit.worthAsking) take(fit.kind, fit.banks, fit.entries);
  }
  return found;
}

// What the device makes of those findings.
ReconcileOutcome sureOutcome(ReconcileCase subject, {DateTime? now}) =>
    subject.outcomeOf(ReconcileFinding.listFrom(sureOfAll(subject)), now: now);

// A turn of a Gemini model that makes `calls`.
http.Response geminiTurn(List<AiFunctionCall> calls, {String signature = "signed"}) => http.Response(
      jsonEncode({
        "candidates": [
          {
            "content": {
              "role": "model",
              "parts": [
                for (AiFunctionCall call in calls)
                  {
                    "functionCall": {"id": call.id, "name": call.name, "args": call.arguments},
                    "thoughtSignature": signature,
                  },
              ],
            },
            "finishReason": "STOP",
          }
        ],
      }),
      200,
      headers: {"content-type": "application/json; charset=utf-8"},
    );

// The same from a model of OpenRouter.
http.Response openRouterTurn(List<AiFunctionCall> calls) => http.Response(
      jsonEncode({
        "choices": [
          {
            "finish_reason": "tool_calls",
            "message": {
              "role": "assistant",
              "content": null,
              "tool_calls": [
                for (AiFunctionCall call in calls)
                  {
                    "id": call.id,
                    "type": "function",
                    "function": {"name": call.name, "arguments": jsonEncode(call.arguments)},
                  },
              ],
            },
          },
        ],
      }),
      200,
      headers: {"content-type": "application/json; charset=utf-8"},
    );

// Plays the model: each round returns the calls that `rounds` holds for it. After the last one, it fails with
// `failure`.
class ScriptedModel {
  ScriptedModel(this.rounds);

  final List<List<AiFunctionCall>> rounds;
  AiException? failure;
  // What each round was limited to.
  final List<String?> only = [];

  Future<AiTurn> converse(AiRequest request, List<(AiTurn, AiFunctionResults)> turns,
      {String? only, AiCancellation? cancellation}) async {
    if (cancellation?.isCancelled ?? false) throw const AiCancelledException();
    this.only.add(only);
    if (this.only.length > rounds.length && failure != null) throw failure!;
    List<AiFunctionCall> calls = rounds[this.only.length - 1];
    return AiTurn(content: const {"role": "model"}, calls: calls, text: calls.isEmpty ? "Let me think." : "");
  }
}

// A decision model that says how likely a yes is by `likely`, which gets the text of a question. It keeps the requests.
class ScriptedDecider {
  ScriptedDecider(this.likely);

  final double Function(String question) likely;
  final List<AiRequest> requests = [];
  // Fails from this request on.
  int? failsFrom;

  Future<AiDecisions> decide(AiRequest request, {AiCancellation? cancellation}) async {
    requests.add(request);
    if (failsFrom != null && requests.length > failsFrom!) throw const AiException(AiErrorKind.unavailable);
    return AiDecisions(text: "{}", yes: {for (AiQuestion q in request.questions!) q.id: likely(q.text)});
  }
}

// What Gemini answers to a request of the app for decisions, with `likely` as in ScriptedDecider.
http.Response geminiDecisions(http.Request request, double Function(String question) likely) {
  Map<String, dynamic> questions = (jsonDecode(request.body) as Map)["questions"] as Map<String, dynamic>;
  return http.Response(
      jsonEncode({
        "answers": {
          for (MapEntry<String, dynamic> q in questions.entries)
            q.key: {"type": "noul", "noul": likely((q.value as Map)["instructions"] as String)},
        },
      }),
      200,
      headers: {"content-type": "application/json; charset=utf-8"});
}
