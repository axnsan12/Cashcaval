import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matching.dart' show amountDiffersPass;
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reconcilePairs.dart';
import 'package:budget/struct/gemini/digitMask.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/renameRules.dart' show looksLikePerson;
import 'package:drift/drift.dart';

// Gemini's suggestions for rows that Cashcaval could not pair (docs/features/external-accounts.md
// §5.6 "Gemini's suggestions", §7.8, §11.2): the rows, how names and numbers are hidden, the request,
// and the model of a suggestion. reconcilePairs.dart finds which rows can belong together. Nothing here
// calls Gemini or writes a decision; the Ask Gemini sheet starts every request and a confirmation
// writes every decision.

// The most rows of each side that are compared.
const int reconcileRowLimit = 100;

// The longest text a row sends, after names and digits are hidden.
const int reconcileTextLimit = 80;

// How many digits in a row make a number that is masked: IBANs, card and phone numbers.
const int reconcileMaskedRun = 5;

// How many digits make a masked number when single spaces or dashes split it into groups, such as
// "1234 5678 9012 3456" or "0722-123-456". A date has at most 8 digits, so it stays readable.
const int reconcileMaskedGrouped = 9;

// The note a confirmed suggestion leaves on the decision it writes.
const String geminiDecisionNote = "Suggested by Gemini";

// How long a suggestion that nobody confirmed or rejected stays on the device.
const Duration geminiSuggestionLifetime = Duration(days: 30);

enum ReconcileKind {
  // One bank row and one Cashcaval entry that are the same payment.
  link("link"),
  // Several bank rows that together are one Cashcaval entry.
  group("group"),
  // Two Cashcaval entries for one payment.
  duplicate("duplicate"),
  // A bank row whose entry Cashcaval has under another account.
  wrongAccount("wrong_account");

  const ReconcileKind(this.wireName);
  // The name that the store uses.
  final String wireName;

  static ReconcileKind? ofWireName(Object? name) {
    for (ReconcileKind kind in values) {
      if (kind.wireName == name) return kind;
    }
    return null;
  }
}

enum ReconcileSide {
  // A bank row.
  bank,
  // A Cashcaval entry of the account.
  cashcaval,
  // A Cashcaval entry of the account that a bank row is linked to. A second entry can be its duplicate.
  linked,
  // A Cashcaval transaction of another account.
  other,
}

// A row to find a counterpart for, with the real values the device knows. The request holds only its
// text.
class ReconcileRow {
  const ReconcileRow({
    required this.side,
    required this.key,
    required this.date,
    required this.amount,
    required this.text,
  });

  final ReconcileSide side;
  // The external transaction's key for a bank row, the stored entry ref for a Cashcaval entry.
  final String key;
  final DateTime date;
  final double amount;
  final String text;
}

// The rows of an account that aren't linked yet.
class ReconcileInput {
  ReconcileInput({
    required this.accountPk,
    required this.currency,
    required this.decimals,
    required this.difference,
    this.newer = const {},
    this.banks = const [],
    this.cashcaval = const [],
    this.linked = const [],
    this.others = const [],
    this.knownNames = const [],
    int? maskSeed,
  }) : maskSeed = maskSeed ?? Random.secure().nextInt(0x7fffffff);

  final String accountPk;
  // The account's ISO code, such as "ron".
  final String currency;
  final int decimals;
  // The bank's balance minus Cashcaval's, or null when no balance difference is known.
  final double? difference;
  // What each unlinked Cashcaval entry adds after the last balance, by the entry's key, also of entries
  // that aren't in `cashcaval`.
  final Map<String, double> newer;
  // The bank rows and the Cashcaval entries of the account that no link settles, and the unlinked
  // transactions of other accounts whose amount equals a bank row's. Each is nearest first.
  final List<ReconcileRow> banks;
  final List<ReconcileRow> cashcaval;
  // The linked entries that one of `cashcaval` can be a duplicate of.
  final List<ReconcileRow> linked;
  final List<ReconcileRow> others;
  // The names of the people in the account's bank rows, as the bank printed them.
  final List<String> knownNames;
  // Seeds the replacements of the long numbers. It is random and stays on the device, so the
  // replacements can't be undone, and every request built from this input shows the same ones.
  final int maskSeed;

  // Half a minor unit of the account's currency.
  double get unit => 0.5 / pow(10, decimals);
  bool get isEmpty => banks.isEmpty && cashcaval.isEmpty;
}

// Names of people.

// The letters that a name match looks past: accents fold to their base letter. Each character maps to
// one character, so a match's position in the folded text is its position in the original.
const String _accented = "ăâîșşțţéèêëáàäóòôöúùûüíìïçñ";
const String _plain = "aaisstteeeeaaaoooouuuuiiicn";

String _fold(String text) {
  StringBuffer out = StringBuffer();
  for (int i = 0; i < text.length; i++) {
    String lower = text[i].toLowerCase();
    if (lower.length != 1) lower = text[i];
    int at = _accented.indexOf(lower);
    out.write(at < 0 ? lower : _plain[at]);
  }
  return out.toString();
}

// The shortest word of a name that counts as the name. Shorter parts such as "de" and "la" appear in
// too many other words.
const int _minNameWord = 3;

// Returns the words of `name` that identify the person. A bank can print a phone or card number after
// the name. Its digit groups are not part of the name: the digit mask hides them, and a masked number
// that happens to hold the same group is no leak.
List<String> _nameWords(String name) => [
      for (String word in _fold(name).split(RegExp(r"[^\p{L}\p{N}]+", unicode: true)))
        if (word.length >= _minNameWord && !_onlyDigits.hasMatch(word)) word,
    ];

final RegExp _onlyDigits = RegExp(r"^\d+$");

RegExp _wordPattern(String word) => RegExp(
      r"(?<![\p{L}\p{N}])" + RegExp.escape(word) + r"(?![\p{L}\p{N}])",
      unicode: true,
    );

final RegExp _word = RegExp(r"[\p{L}\p{N}]+", unicode: true);

// How many people a placeholder names at most. A word that more people share becomes "a person".
const int _maxPeopleInPlaceholder = 3;

// Replaces the people's names in texts with placeholders, "Person 1", "Person 2", …. A person has the
// same placeholder in every text, for the whole name in any word order and for a part of it alone. A
// part that several people share becomes "Person 1 or Person 2".
class NamePseudonymiser {
  NamePseudonymiser(Iterable<String> names) {
    Set<String> seen = {};
    for (String name in names) {
      Set<String> words = _nameWords(name).toSet();
      if (words.isEmpty || !seen.add((words.toList()..sort()).join(" "))) continue;
      _people.add(words);
      int person = _people.length;
      for (String word in words) {
        _owners.putIfAbsent(word, () => {}).add(person);
      }
    }
  }

  // The words of each person's name. Person 1 comes first.
  final List<Set<String>> _people = [];
  // The people whose name holds a word.
  final Map<String, Set<int>> _owners = {};

  // Reads each run of name words that can belong to one person together, so a first name that two
  // people share still names the right one when the surname follows it.
  String apply(String text) {
    // The folded text has the length of `text`, so a position in one is the position in the other.
    String folded = _fold(text);
    List<Match> words = _word.allMatches(folded).toList();
    StringBuffer out = StringBuffer();
    int from = 0;
    int i = 0;
    while (i < words.length) {
      Set<int>? people = _owners[words[i][0]!];
      if (people == null) {
        i++;
        continue;
      }
      Set<String> used = {words[i][0]!};
      int next = i + 1;
      while (next < words.length) {
        Set<int> both = people!.intersection(_owners[words[next][0]!] ?? const {});
        if (both.isEmpty) break;
        people = both;
        used.add(words[next][0]!);
        next++;
      }
      out.write(text.substring(from, words[i].start));
      out.write(_placeholderOf(people!, used));
      from = words[next - 1].end;
      i = next;
    }
    out.write(text.substring(from));
    return out.toString();
  }

  String _placeholderOf(Set<int> people, Set<String> used) {
    // "Ana Pop" is Ana Pop, also when an Ana Maria Pop is known.
    List<int> exact = [for (int p in people) if (_people[p - 1].length == used.length) p];
    List<int> named = exact.length == 1 ? exact : (people.toList()..sort());
    if (named.length > _maxPeopleInPlaceholder) return "a person";
    return [for (int p in named) "Person $p"].join(" or ");
  }
}

// Returns the names that still appear in `texts`: the leak check. A name appears when one of its
// parts of at least three letters does, ignoring case and accents.
List<String> findNameLeaks(Iterable<String> texts, Iterable<String> names) {
  List<String> folded = [for (String text in texts) _fold(text)];
  List<String> leaks = [];
  for (String name in names) {
    List<RegExp> patterns = [for (String word in _nameWords(name)) _wordPattern(word)];
    if (patterns.any((p) => folded.any(p.hasMatch)) && !leaks.contains(name)) leaks.add(name);
  }
  return leaks;
}

// A row's text in a question.
final RegExp _quoted = RegExp(r'"([^"]*)"');

// Returns the names that the rows' texts in a request still hold. The other words and the placeholders
// are Cashcaval's own, so a person called Bank is no leak in "The bank printed".
List<String> reconcileRequestLeaks(GeminiRequest request, Iterable<String> names) => findNameLeaks([
      for (GeminiQuestion question in request.questions ?? const [])
        for (RegExpMatch text in _quoted.allMatches(question.text)) text[1]!.replaceAll(_placeholder, ""),
    ], names);

// The request.

// A name's placeholder in a text that NamePseudonymiser.apply returned.
final RegExp _placeholder = RegExp(r"Person \d{1,4}(?!\d)");

// Hides the people's names and the long numbers in the texts of one request.
class ReconcileHiding {
  ReconcileHiding(Iterable<String> names, {required int seed})
      : _names = NamePseudonymiser(names),
        _numbers = NumberMask(
          seed: seed,
          minRun: reconcileMaskedRun,
          minGrouped: reconcileMaskedGrouped,
        );

  final NamePseudonymiser _names;
  final NumberMask _numbers;

  // The number mask skips the placeholders, so "Person 1" followed by a phone number stays "Person 1".
  String apply(String text) =>
      _names.apply(text).splitMapJoin(_placeholder, onNonMatch: _numbers.apply);
}

// Returns `text` as a row sends it: on one line, with `hiding` applied, and shortened. A null `hiding`
// keeps the names and the numbers.
String reconcileText(String text, ReconcileHiding? hiding) {
  String line = text.replaceAll(RegExp(r"[\r\n|]+"), " ").replaceAll(RegExp(r"\s+"), " ").trim();
  if (hiding != null) line = hiding.apply(line);
  if (line.length > reconcileTextLimit) line = line.substring(0, reconcileTextLimit).trimRight();
  return line;
}

// Returns the request that asks Gemini about `candidates`, at most reconcileQuestionLimit of them. The Ask
// Gemini sheet, the Prompt Preview and the send path all take this object. The names of people and the
// long numbers are hidden unless the user turned that off (`hidden` false).
GeminiRequest buildReconcileRequest(
  List<ReconcileCandidate> candidates,
  ReconcileInput input, {
  required String model,
  bool hidden = true,
}) {
  ReconcileHiding? hiding =
      hidden ? ReconcileHiding(input.knownNames, seed: input.maskSeed) : null;
  return GeminiRequest(
    purpose: GeminiPurpose.reconcile,
    instructions: reconcileQuestionContext + (hidden ? reconcileHiddenContext : ""),
    questions: [
      for (var (int i, ReconcileCandidate candidate) in candidates.take(reconcileQuestionLimit).indexed)
        reconcileQuestion(reconcileQuestionId(i), candidate, hiding),
    ],
    model: model,
  );
}

// The ID of the question about the candidate at `index`.
String reconcileQuestionId(int index) => "q${index + 1}";

// A suggestion.

// Identifies a combination of rows by its kind and their keys.
String reconcileFingerprint(ReconcileKind kind, Iterable<String> keys) =>
    "${kind.wireName}:${(keys.toList()..sort()).join(",")}";

// One suggestion: rows that can belong together, and how sure Gemini is that they do.
class GeminiSuggestion {
  const GeminiSuggestion({
    required this.kind,
    required this.accountPk,
    required this.certainty,
    required this.daysApart,
    required this.createdAt,
    this.externalPks = const [],
    this.entryKeys = const [],
    this.otherKeys = const [],
    this.linkedKey,
  });

  final ReconcileKind kind;
  final String accountPk;
  // How sure Gemini is, from 0 to 1.
  final double certainty;
  // The days between the first and the last of the rows.
  final int daysApart;
  final DateTime createdAt;
  // The bank rows, the Cashcaval entries of the account, and the transactions of other accounts.
  final List<String> externalPks;
  final List<String> entryKeys;
  final List<String> otherKeys;
  // The linked entry that the one in `entryKeys` duplicates. Null for a duplicate of two unlinked entries.
  final String? linkedKey;

  // Identifies the suggestion by its kind and rows, so a rejected one is not shown again.
  String get fingerprint =>
      reconcileFingerprint(kind, [...externalPks, ?linkedKey, ...entryKeys, ...otherKeys]);

  // How sure Gemini is in percent, rounded down, so it never reads as certain.
  int get percent => min(99, (certainty * 100).floor());

  Map<String, Object?> toJson() => {
        "kind": kind.wireName,
        "account": accountPk,
        "certainty": certainty,
        "daysApart": daysApart,
        "at": createdAt.millisecondsSinceEpoch,
        "external": externalPks,
        "entries": entryKeys,
        "others": otherKeys,
        if (linkedKey != null) "linked": linkedKey,
      };

  // Reads what `toJson` wrote. Returns null for anything else, such as a suggestion that an earlier
  // version stored with Gemini's own reason.
  static GeminiSuggestion? fromJson(Object? json) {
    if (json is! Map) return null;
    ReconcileKind? kind = ReconcileKind.ofWireName(json["kind"]);
    Object? account = json["account"];
    Object? certainty = json["certainty"];
    Object? at = json["at"];
    if (kind == null || account is! String || certainty is! num || at is! int) return null;
    List<String> strings(Object? value) =>
        value is List ? [for (Object? e in value) if (e is String) e] : const [];
    return GeminiSuggestion(
      kind: kind,
      accountPk: account,
      certainty: certainty.toDouble(),
      daysApart: json["daysApart"] is int ? json["daysApart"] as int : 0,
      createdAt: DateTime.fromMillisecondsSinceEpoch(at),
      externalPks: strings(json["external"]),
      entryKeys: strings(json["entries"]),
      otherKeys: strings(json["others"]),
      linkedKey: json["linked"] is String ? json["linked"] as String : null,
    );
  }
}

// What the device makes of Gemini's answers.
class ReconcileOutcome {
  const ReconcileOutcome({
    required this.suggestions,
    required this.breakdown,
    required this.missing,
    this.difference,
  });

  final List<GeminiSuggestion> suggestions;
  // The difference between the balances that `breakdown` explains. It leaves out what Cashcaval's entries
  // add after the last balance, except the entries that a suggestion uses. Null when none is known.
  final double? difference;
  final ReconcileBreakdown breakdown;
  // The keys of the bank rows that no suggestion finds an entry for.
  final List<String> missing;
}

// Returns the suggestions among `candidates`, from how likely a yes to each question is (`yes`, by the
// question's ID), and what they and the rows left over explain. A candidate that wasn't asked about, or
// that Gemini isn't sure enough of, gives no suggestion.
ReconcileOutcome reconcileOutcome(
  List<ReconcileCandidate> candidates,
  Map<String, double> yes,
  ReconcileInput input, {
  DateTime? now,
}) {
  now ??= DateTime.now();
  List<JudgedCandidate> picked = pickReconcileCandidates([
    for (var (int i, ReconcileCandidate candidate) in candidates.indexed)
      if (yes[reconcileQuestionId(i)] case double certainty) (candidate: candidate, certainty: certainty),
  ]);
  List<String> keys(ReconcileCandidate candidate, ReconcileSide side) => [
        for (ReconcileRow row in candidate.rows)
          if (row.side == side) row.key,
      ];
  Set<ReconcileRow> used = {for (JudgedCandidate p in picked) ...p.candidate.rows};
  double? difference = input.difference == null
      ? null
      : input.difference! +
          waitingEntries(input, [for (JudgedCandidate p in picked) p.candidate])
              .values
              .fold(0.0, (sum, amount) => sum + amount);
  return ReconcileOutcome(
    difference: difference == null || difference.abs() < input.unit ? null : difference,
    suggestions: [
      for (JudgedCandidate p in picked)
        GeminiSuggestion(
          kind: p.candidate.kind,
          accountPk: input.accountPk,
          certainty: p.certainty,
          daysApart: p.candidate.daysApart,
          createdAt: now,
          externalPks: keys(p.candidate, ReconcileSide.bank),
          entryKeys: keys(p.candidate, ReconcileSide.cashcaval),
          otherKeys: keys(p.candidate, ReconcileSide.other),
          linkedKey: keys(p.candidate, ReconcileSide.linked).firstOrNull,
        ),
    ],
    breakdown: reconcileBreakdown(input, [for (JudgedCandidate p in picked) p.candidate]),
    missing: [
      for (ReconcileRow x in input.banks)
        if (!used.contains(x)) x.key,
    ],
  );
}

// Loading the rows.

String _bankText(ExternalTransaction x) {
  String name = (x.displayName ?? x.counterparty ?? "").trim();
  String note = (x.note ?? "").trim();
  return [if (name.isNotEmpty) name, if (note.isNotEmpty && note != name) note].join(" · ");
}

// Reads the rows of `account` that Gemini can help to pair: the bank rows and the Cashcaval entries that no
// link settles, the linked entries that one of them can duplicate, and the unlinked transactions of other
// accounts whose amount equals such a bank row's, all after the balance anchor. Each side holds at most
// `limit` rows, nearest to now first. `focusPk` puts one bank row first.
Future<ReconcileInput> loadReconcileInput(
  FinanceDatabase db,
  ExternalAccount account, {
  String? focusPk,
  DateTime? now,
  int limit = reconcileRowLimit,
}) async {
  now ??= DateTime.now();
  BalanceCheckData data = await loadBalanceCheck(db, account, now: now);
  BalanceCheck check = data.check;
  AccountLinkState state = data.linkState;
  DateTime? anchor = check.anchor;
  // The rows since the last match, and none from before the clean slate.
  bool sinceMatch(DateTime d) => !d.isAfter(now!) && (anchor == null || d.isAfter(anchor));
  bool inWindow(DateTime d) => data.reconciler.afterSlate(d) && sinceMatch(d);
  Set<String> beforeSlate = data.reconciler.lines.beforeSlate;
  double? difference = check.kind == BalanceCheckKind.difference ? check.difference : null;

  Map<String, ExternalSourceRow> primary = {
    for (ExternalSourceRow r in await (db.select(db.externalSourceRows)
          ..where((r) => r.externalAccountFk.equals(account.externalAccountPk)))
        .get())
      r.externalSourceRowPk: r,
  };
  List<String> people = [];
  for (ExternalTransaction x in state.transactions.values) {
    String name = (x.counterparty ?? x.displayName ?? "").trim();
    if (name.isEmpty || people.contains(name)) continue;
    if (looksLikePerson(x.merchantKey ?? x.counterparty ?? "",
        counterparty: x.counterparty, kindHint: primary[x.primaryRowFk]?.kindHint)) {
      people.add(name);
    }
  }

  // The matcher proposes an entry of the same amount whatever the texts say, so Gemini judges those rows
  // too. A question about texts can't judge its other proposals: an entry with another amount, a transfer,
  // an unpaid bill, a split or a refund. Their rows stay out.
  bool staysOut(ExternalMatch? m) => switch (m?.kind) {
        null ||
        ExternalMatchKind.none ||
        ExternalMatchKind.autoLinked ||
        ExternalMatchKind.groupSuggested ||
        ExternalMatchKind.otherAccountSuggested =>
          false,
        ExternalMatchKind.suggested => m!.pass == amountDiffersPass,
        _ => true,
      };
  Set<String> proposed = {
    for (ExternalMatch m in state.matches.values)
      if (staysOut(m)) ...[
        if (m.entryRef != null) entryKey(m.entryRef!),
        ...?m.entryRefs,
      ],
  };

  List<ExternalTransaction> unmatched = [
    for (ExternalTransaction x in state.transactions.values)
      if (x.amount != null &&
          !staysOut(state.matches[x.externalTransactionPk]) &&
          x.status != ExternalRowStatus.voided &&
          !state.links.containsKey(x.externalTransactionPk) &&
          state.decisions[x.externalTransactionPk]?.kind != ExternalDecisionKind.ignored &&
          state.decisions[x.externalTransactionPk]?.kind != ExternalDecisionKind.confirmed &&
          state.decisions[x.externalTransactionPk]?.kind != ExternalDecisionKind.created &&
          !beforeSlate.contains(x.externalTransactionPk) &&
          sinceMatch(x.eventDate))
        x,
  ]..sort((a, b) {
      if (a.externalTransactionPk == focusPk) return -1;
      if (b.externalTransactionPk == focusPk) return 1;
      int byDate = b.eventDate.compareTo(a.eventDate);
      return byDate != 0 ? byDate : a.externalTransactionPk.compareTo(b.externalTransactionPk);
    });
  unmatched = unmatched.take(limit).toList();
  List<ReconcileRow> banks = [
    for (ExternalTransaction x in unmatched)
      ReconcileRow(
        side: ReconcileSide.bank,
        key: x.externalTransactionPk,
        date: x.eventDate,
        amount: x.amount!,
        text: _bankText(x),
      ),
  ];

  // The account's Cashcaval entries, as one entry each.
  Map<String, List<CashcavalRowInput>> byEntry = {};
  for (CashcavalRowInput k in data.input.cashcaval) {
    if (!k.paid || k.correction || proposed.contains(k.entryKey) || !inWindow(k.date)) continue;
    byEntry.putIfAbsent(k.entryKey, () => []).add(k);
  }
  double unit = 0.5 / pow(10, data.input.decimals);
  List<ReconcileRow> entriesOf(ReconcileSide side) => [
        for (MapEntry<String, List<CashcavalRowInput>> e in byEntry.entries)
          if (state.externalsByEntry.containsKey(e.key) == (side == ReconcileSide.linked))
            ReconcileRow(
              side: side,
              key: e.key,
              date: e.value.map((k) => k.date).reduce((a, b) => a.isAfter(b) ? a : b),
              amount: e.value.fold(0.0, (sum, k) => sum + k.amount),
              text: data.entryNames[e.key] ?? "",
            ),
      ]
        ..removeWhere((row) => row.amount.abs() < unit)
        ..sort((a, b) {
          int byDate = b.date.compareTo(a.date);
          return byDate != 0 ? byDate : a.key.compareTo(b.key);
        });
  List<ReconcileRow> cashcaval = entriesOf(ReconcileSide.cashcaval).take(limit).toList();
  List<ReconcileRow> linked = [
    for (ReconcileRow row in entriesOf(ReconcileSide.linked))
      if (cashcaval.any((c) => (c.amount - row.amount).abs() < unit)) row,
  ];

  List<ReconcileRow> others = await _otherAccountRows(
      db, account, banks, inWindow, data.input.decimals, limit);

  return ReconcileInput(
    accountPk: account.externalAccountPk,
    currency: account.currency,
    decimals: data.input.decimals,
    difference: difference,
    newer: check.newerEntries,
    banks: banks,
    cashcaval: cashcaval,
    linked: linked.take(limit).toList(),
    others: others,
    knownNames: people,
  );
}

// Returns the paid transactions of other accounts in the account's currency that no external
// transaction links and whose amount equals the amount of one of `banks`: the candidates for "wrong
// account". Cashcaval sends no more of the other accounts than these.
Future<List<ReconcileRow>> _otherAccountRows(
  FinanceDatabase db,
  ExternalAccount account,
  List<ReconcileRow> banks,
  bool Function(DateTime day) inWindow,
  int decimals,
  int limit,
) async {
  if (banks.isEmpty) return [];
  double unit = 0.5 / pow(10, decimals);
  Set<String> linked = await linkedEntryKeys(db);
  Set<String> wallets = await walletsInCurrency(db, account.currency);
  List<Transaction> found = [
    for (Transaction t in await (db.select(db.transactions)
          ..where((t) =>
              t.walletFk.equals(account.walletFk).not() &
              t.paid.equals(true) &
              t.compositeFk.isNull()))
        .get())
      if (wallets.contains(t.walletFk) &&
          inWindow(t.dateCreated) &&
          !linked.contains("t:${t.transactionPk}") &&
          banks.any((b) => (b.amount - t.amount).abs() < unit))
        t,
  ]..sort((a, b) {
      int byDate = b.dateCreated.compareTo(a.dateCreated);
      return byDate != 0 ? byDate : a.transactionPk.compareTo(b.transactionPk);
    });
  return [
    for (Transaction t in found.take(limit))
      ReconcileRow(
        side: ReconcileSide.other,
        key: "t:${t.transactionPk}",
        date: t.dateCreated,
        amount: t.amount,
        text: t.name,
      ),
  ];
}
