import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/entryNet.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/postingDelay.dart' show CompletePeriod;
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reconcilePairs.dart';
import 'package:budget/struct/ai/digitMask.dart';
import 'package:budget/struct/renameRules.dart' show looksLikePerson;

// Gemini's suggestions for rows that Cashcaval could not pair (docs/features/external-accounts.md
// §5.6 "Gemini's suggestions", §7.8, §11.2): the rows, how names and numbers are hidden, the request,
// and the model of a suggestion. reconcilePairs.dart finds which rows can belong together. Nothing here
// calls Gemini or writes a decision; the Ask AI sheet starts every request and a confirmation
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
const String geminiDecisionNote = "Suggested by AI";

enum ReconcileKind {
  // One bank row and one Cashcaval entry that are the same payment.
  link("link"),
  // Several bank rows that together are one Cashcaval entry.
  group("group"),
  // Two Cashcaval entries for one payment.
  duplicate("duplicate"),
  // A bank row whose entry Cashcaval has under another account.
  wrongAccount("wrong_account"),
  // One bank row that Cashcaval has as several entries.
  split("split"),
  // A bank row with money that came back for an earlier purchase, or for items of it.
  refund("refund"),
  // Bank rows of one account that add up to nothing, such as a payment and its reversal, so that Cashcaval needs none of
  // them.
  cancelled("cancelled"),
  // The same for money that came from another account and went on, or the other way.
  passThrough("pass_through"),
  // Bank rows of two accounts that are one transfer, which Cashcaval doesn't have.
  transfer("transfer");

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
  // A purchase that money came back for. Its key is the one that a link names (transactionLinks.dart).
  purchase,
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

// Thrown when a request still holds the name of a person. Nothing is sent.
class ReconcileLeakException implements Exception {
  const ReconcileLeakException(this.names);
  final List<String> names;

  @override
  String toString() => "ReconcileLeakException(${names.length} names)";
}

// An entry whose amount differs from the bank rows that it is linked to.
class ReconcileGap {
  const ReconcileGap({required this.banks, required this.entry});

  final List<ReconcileRow> banks;
  final ReconcileRow entry;
}

// The rows of an account that aren't linked yet.
class ReconcileInput {
  ReconcileInput({
    required this.accountPk,
    required this.currency,
    required this.decimals,
    required this.difference,
    this.newer = const {},
    this.rowsOffBy = 0,
    this.bankFrom,
    this.banks = const [],
    this.cashcaval = const [],
    this.gaps = const [],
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
  // How far the bank's rows add up to more than its balances moved, because its list lacks rows.
  final double rowsOffBy;
  // The day before the bank's first row or statement, when no clean slate says what the bank had before it.
  final DateTime? bankFrom;
  // The bank rows and the Cashcaval entries of the account that no link settles, nearest first.
  final List<ReconcileRow> banks;
  final List<ReconcileRow> cashcaval;
  // The links whose amounts differ.
  final List<ReconcileGap> gaps;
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
  // `own` are the names of the user among `names`: money that they moved between their accounts carries them.
  NamePseudonymiser(Iterable<String> names, {Iterable<String> own = const []}) {
    Set<String> seen = {};
    Set<String> user = {for (String name in own) _wordKey(name)};
    for (String name in names) {
      Set<String> words = _nameWords(name).toSet();
      if (words.isEmpty || !seen.add(_wordKey(name))) continue;
      _people.add(words);
      int person = _people.length;
      if (user.contains(_wordKey(name))) _own.add(person);
      for (String word in words) {
        _owners.putIfAbsent(word, () => {}).add(person);
      }
      _printed.add(name.trim());
    }
  }

  // Identifies a name by its words, whatever their order.
  static String _wordKey(String name) => (_nameWords(name).toSet().toList()..sort()).join(" ");

  // The numbers of the people who are the user.
  final Set<int> _own = {};
  // Each person's name as the bank printed it.
  final List<String> _printed = [];

  // Puts the names back in place of the placeholders of a text that the model wrote.
  String restore(String text) => text.replaceAllMapped(_placeholder, (m) {
        int person = int.parse(m[0]!.substring("Person ".length));
        return person > 0 && person <= _printed.length ? _printed[person - 1] : m[0]!;
      });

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
    return {for (int p in named) _own.contains(p) ? "the user" : "Person $p"}.join(" or ");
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

// What a request sends.

// A name's placeholder in a text that NamePseudonymiser.apply returned.
final RegExp _placeholder = RegExp(r"Person \d{1,4}(?!\d)");

// Returns `text` without the placeholders, for the leak check: a person called Person is no leak in "Person 1".
String withoutPlaceholders(String text) => text.replaceAll(_placeholder, "");

// Hides the people's names and the long numbers in the texts of one request.
class ReconcileHiding {
  ReconcileHiding(Iterable<String> names, {required int seed, Iterable<String> own = const []})
      : _names = NamePseudonymiser(names, own: own),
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

  // Returns a text of the model with the people's names. The long numbers stay replaced.
  String restore(String text) => _names.restore(text);
}

// Returns `text` as a row sends it: on one line, with `hiding` applied, and shortened. A null `hiding`
// keeps the names and the numbers.
String reconcileText(String text, ReconcileHiding? hiding) {
  String line = text.replaceAll(RegExp(r"[\r\n|]+"), " ").replaceAll(RegExp(r"\s+"), " ").trim();
  if (hiding != null) line = hiding.apply(line);
  if (line.length > reconcileTextLimit) line = line.substring(0, reconcileTextLimit).trimRight();
  return line;
}

// A suggestion.

// Identifies a combination of rows by its kind and their keys.
String reconcileFingerprint(ReconcileKind kind, Iterable<String> keys) =>
    "${kind.wireName}:${(keys.toList()..sort()).join(",")}";

// One suggestion: rows that can belong together, and how sure Gemini is that they do.
class AiSuggestion {
  const AiSuggestion({
    required this.kind,
    required this.accountPk,
    required this.certainty,
    required this.daysApart,
    required this.createdAt,
    this.externalPks = const [],
    this.entryKeys = const [],
    this.otherKeys = const [],
    this.purchaseKeys = const [],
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
  // What a refund gives money back for: transactions, items of one receipt, or a whole receipt.
  final List<String> purchaseKeys;
  // The linked entry that the one in `entryKeys` duplicates. Null for a duplicate of two unlinked entries.
  final String? linkedKey;

  // Identifies the suggestion by its kind and rows, so a rejected one is not shown again.
  String get fingerprint =>
      reconcileFingerprint(kind, [...externalPks, ?linkedKey, ...entryKeys, ...otherKeys, ...purchaseKeys]);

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
        if (purchaseKeys.isNotEmpty) "purchases": purchaseKeys,
        if (linkedKey != null) "linked": linkedKey,
      };

  // Reads what `toJson` wrote. Returns null for anything else, such as a suggestion that an earlier
  // version stored with Gemini's own reason.
  static AiSuggestion? fromJson(Object? json) {
    if (json is! Map) return null;
    ReconcileKind? kind = ReconcileKind.ofWireName(json["kind"]);
    Object? account = json["account"];
    Object? certainty = json["certainty"];
    Object? at = json["at"];
    if (kind == null || account is! String || certainty is! num || at is! int) return null;
    List<String> strings(Object? value) =>
        value is List ? [for (Object? e in value) if (e is String) e] : const [];
    return AiSuggestion(
      kind: kind,
      accountPk: account,
      certainty: certainty.toDouble(),
      daysApart: json["daysApart"] is int ? json["daysApart"] as int : 0,
      createdAt: DateTime.fromMillisecondsSinceEpoch(at),
      externalPks: strings(json["external"]),
      entryKeys: strings(json["entries"]),
      otherKeys: strings(json["others"]),
      purchaseKeys: strings(json["purchases"]),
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

  final List<AiSuggestion> suggestions;
  // The difference between the balances that `breakdown` explains. It leaves out what Cashcaval's entries
  // add after the last balance, except the entries that a suggestion uses. Null when none is known.
  final double? difference;
  final ReconcileBreakdown breakdown;
  // The keys of the bank rows that no suggestion finds an entry for.
  final List<String> missing;
}

// Returns the suggestions for the combinations in `picked`, and what they and the rows left over explain. No row
// may be in two of them. `further` are combinations that hold rows of `input` but are suggested for another account.
ReconcileOutcome reconcileOutcome(List<JudgedCandidate> picked, ReconcileInput input,
    {List<JudgedCandidate> further = const [], DateTime? now}) {
  now ??= DateTime.now();
  List<String> keys(ReconcileCandidate candidate, ReconcileSide side) => [
        for (ReconcileRow row in candidate.rows)
          if (row.side == side) row.key,
      ];
  List<ReconcileCandidate> all = [for (JudgedCandidate p in [...picked, ...further]) p.candidate];
  Set<ReconcileRow> used = {for (ReconcileCandidate p in all) ...p.rows};
  double? difference = input.difference == null
      ? null
      : input.difference! + waitingEntries(input, all).values.fold(0.0, (sum, amount) => sum + amount);
  return ReconcileOutcome(
    difference: difference == null || difference.abs() < input.unit ? null : difference,
    suggestions: [
      for (JudgedCandidate p in picked)
        AiSuggestion(
          kind: p.candidate.kind,
          accountPk: input.accountPk,
          certainty: p.certainty,
          daysApart: p.candidate.daysApart,
          createdAt: now,
          externalPks: keys(p.candidate, ReconcileSide.bank),
          entryKeys: keys(p.candidate, ReconcileSide.cashcaval),
          otherKeys: keys(p.candidate, ReconcileSide.other),
          purchaseKeys: keys(p.candidate, ReconcileSide.purchase),
          linkedKey: keys(p.candidate, ReconcileSide.linked).firstOrNull,
        ),
    ],
    breakdown: reconcileBreakdown(input, all),
    missing: [
      for (ReconcileRow x in input.banks)
        if (!used.contains(x)) x.key,
    ],
  );
}

// Loading the rows.

// Words that a bank prints for its own business. "Term deposit principal" has the shape of a name, and hiding it would
// take away the only thing that the row says.
const Set<String> _bankWords = {
  "account", "adjustment", "closing", "comision", "commission", "creation", "deposit", "depozit", "dobanda", "economii",
  "fee", "impozit", "interest", "loan", "principal", "savings", "tax", "term", "withholding", //
};

bool _isBankText(String name) => _nameWords(name).any(_bankWords.contains);

// Returns what the bank printed for a row: the other party, then the note.
String reconcileBankText(ExternalTransaction x) {
  String name = (x.displayName ?? x.counterparty ?? "").trim();
  String note = (x.note ?? "").trim();
  return [if (name.isNotEmpty) name, if (note.isNotEmpty && note != name) note].join(" · ");
}

// Reads the rows of `account` that a model can help to pair: the bank rows and the Cashcaval entries that no link
// settles, whatever the matcher proposes for them, and the links whose amounts differ, all after the clean slate. Each side holds at most `limit` rows,
// nearest to now first. `focusPk` puts one bank row first.
Future<ReconcileInput> loadReconcileInput(
  FinanceDatabase db,
  ExternalAccount account, {
  String? focusPk,
  DateTime? now,
  int limit = reconcileRowLimit,
  BalanceCheckData? loaded,
}) async {
  now ??= DateTime.now();
  BalanceCheckData data = loaded ?? await loadBalanceCheck(db, account, now: now);
  BalanceCheck check = data.check;
  AccountLinkState state = data.linkState;
  bool past(DateTime d) => !d.isAfter(now!);
  // Unless a clean slate says what the bank had, nothing is known of the days before its first row or statement. An entry
  // from then, such as the balance that the account started with, lacks no bank row.
  BalanceRowInput? slate = data.input.slate;
  List<DateTime> known = [
    if (slate == null || slate.startOnly) ...[
      for (ExternalRowInput x in data.input.externals)
        if (data.reconciler.afterSlate(x.eventDate)) x.eventDate,
      for (CompletePeriod period in data.input.periods) period.start,
    ],
  ];
  DateTime? bankFrom =
      known.isEmpty ? null : addDays(dayOfTime(known.reduce((a, b) => a.isBefore(b) ? a : b)), -1);
  // Rows from before the last match have netted out together, but each of them is still open.
  bool inWindow(DateTime d) =>
      data.reconciler.afterSlate(d) && !(bankFrom != null && d.isBefore(bankFrom)) && past(d);
  Set<String> beforeSlate = data.reconciler.lines.beforeSlate;
  // The entries since the last balance that count on both sides wait for a newer balance like the others, so the
  // difference comes without them.
  Map<String, double> counted = check.lines?.entriesSince ?? const {};
  double? difference = check.kind == BalanceCheckKind.difference
      ? counted.values.fold<double>(check.difference, (sum, amount) => sum - amount)
      : null;

  Map<String, ExternalSourceRow> primary = {
    for (ExternalSourceRow r in await (db.select(db.externalSourceRows)
          ..where((r) => r.externalAccountFk.equals(account.externalAccountPk)))
        .get())
      r.externalSourceRowPk: r,
  };
  List<String> people = [];
  for (ExternalTransaction x in state.transactions.values) {
    String name = (x.counterparty ?? x.displayName ?? "").trim();
    if (name.isEmpty || people.contains(name) || _isBankText(name)) continue;
    if (looksLikePerson(x.merchantKey ?? x.counterparty ?? "",
        counterparty: x.counterparty, kindHint: primary[x.primaryRowFk]?.kindHint)) {
      people.add(name);
    }
  }

  List<ExternalTransaction> unmatched = [
    for (ExternalTransaction x in state.transactions.values)
      if (x.amount != null &&
          x.status != ExternalRowStatus.voided &&
          !state.links.containsKey(x.externalTransactionPk) &&
          state.decisions[x.externalTransactionPk]?.kind != ExternalDecisionKind.ignored &&
          state.decisions[x.externalTransactionPk]?.kind != ExternalDecisionKind.confirmed &&
          state.decisions[x.externalTransactionPk]?.kind != ExternalDecisionKind.created &&
          !beforeSlate.contains(x.externalTransactionPk) &&
          past(x.eventDate))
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
        text: reconcileBankText(x),
      ),
  ];

  // The account's Cashcaval entries, as one entry each.
  Map<String, List<CashcavalRowInput>> byEntry = {};
  for (CashcavalRowInput k in data.input.cashcaval) {
    if (!k.paid || k.correction || !inWindow(k.date)) continue;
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

  Map<String, double> linkedOfEntries =
      await linkedSums(db, account.walletFk, linked: state.externalsByEntry.keys.toSet());
  List<ReconcileGap> gaps = [];
  for (ReconcileRow entry in entriesOf(ReconcileSide.linked)) {
    List<ExternalTransaction> rows = [
      for (String pk in state.externalsByEntry[entry.key]!) state.transactions[pk]!,
    ];
    // The part of a link from before the clean slate is in its balance.
    if (rows.any((x) =>
        x.amount == null || !past(x.eventDate) || beforeSlate.contains(x.externalTransactionPk))) continue;
    double sum = rows.fold(0.0, (sum, x) => sum + x.amount!);
    // A bank row can have the entry's fees and what came back in its amount.
    double net = entry.amount + (linkedOfEntries[entry.key] ?? 0);
    if ((sum - entry.amount).abs() < unit || (sum - net).abs() < unit) continue;
    gaps.add(ReconcileGap(
      banks: [
        for (ExternalTransaction x in rows)
          ReconcileRow(
            side: ReconcileSide.bank,
            key: x.externalTransactionPk,
            date: x.eventDate,
            amount: x.amount!,
            text: reconcileBankText(x),
          ),
      ],
      entry: ReconcileRow(
        side: ReconcileSide.cashcaval,
        key: entry.key,
        date: entry.date,
        amount: entry.amount,
        text: entry.text,
      ),
    ));
  }

  return ReconcileInput(
    accountPk: account.externalAccountPk,
    currency: account.currency,
    decimals: data.input.decimals,
    difference: difference,
    newer: {...check.newerEntries, ...counted},
    rowsOffBy: check.linesOffBy,
    bankFrom: bankFrom,
    banks: banks,
    cashcaval: cashcaval,
    gaps: gaps,
    knownNames: people,
  );
}
