import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/gemini/digitMask.dart';
import 'package:budget/struct/gemini/geminiClient.dart'
    show GeminiErrorKind, GeminiException;
import 'package:budget/struct/gemini/geminiPrompts.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/renameRules.dart' show looksLikePerson;
import 'package:drift/drift.dart';

// Gemini's suggestions for rows that Cashcaval could not pair (docs/features/external-accounts.md
// §5.6 "Gemini's suggestions", §7.8, §11.2): what the request holds, how names and numbers are
// hidden, how the answer is checked on the device, and the model of a suggestion. Nothing here calls
// Gemini or writes a decision; the Ask Gemini sheet starts every request and a confirmation writes
// every decision.

// The most rows of each side a request holds.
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
  // A bank row that Cashcaval lacks.
  missing("missing"),
  // A bank row whose entry Cashcaval has under another account.
  wrongAccount("wrong_account");

  const ReconcileKind(this.wireName);
  // The name the response schema uses.
  final String wireName;

  static ReconcileKind? ofWireName(Object? name) {
    for (ReconcileKind kind in values) {
      if (kind.wireName == name) return kind;
    }
    return null;
  }
}

enum ReconcileSide {
  // A bank row, token x1, x2, …
  bank("x"),
  // A Cashcaval entry of the account, token c1, c2, …
  cashcaval("c"),
  // A Cashcaval transaction of another account, token o1, o2, …
  other("o");

  const ReconcileSide(this.prefix);
  final String prefix;
}

// A row of the request, with the real values the device knows. The request holds only its token,
// day number, amount and hidden text.
class ReconcileRow {
  const ReconcileRow({
    required this.token,
    required this.side,
    required this.key,
    required this.date,
    required this.amount,
    required this.text,
  });

  final String token;
  final ReconcileSide side;
  // The external transaction's key for a bank row, the stored entry ref for a Cashcaval entry.
  final String key;
  final DateTime date;
  final double amount;
  final String text;
}

// What a request is made of.
class ReconcileInput {
  ReconcileInput({
    required this.accountPk,
    required this.currency,
    required this.decimals,
    required this.anchorDay,
    required this.difference,
    this.banks = const [],
    this.cashcaval = const [],
    this.others = const [],
    this.knownNames = const [],
    int? maskSeed,
  }) : maskSeed = maskSeed ?? Random.secure().nextInt(0x7fffffff),
       byToken = {
          for (ReconcileRow row in [...banks, ...cashcaval, ...others]) row.token: row,
        };

  final String accountPk;
  // The account's ISO code, such as "ron".
  final String currency;
  final int decimals;
  // The day that day numbers count from: the last day both sides agreed, else Match from.
  final DateTime anchorDay;
  // The bank's balance minus Cashcaval's, or null when no balance difference is known.
  final double? difference;
  // The unmatched bank rows, the unlinked Cashcaval entries of the account, and the unlinked
  // transactions of other accounts whose amount equals a bank row's. Each is nearest first.
  final List<ReconcileRow> banks;
  final List<ReconcileRow> cashcaval;
  final List<ReconcileRow> others;
  // The names of the people in the account's bank rows, as the bank printed them.
  final List<String> knownNames;
  // Seeds the replacements of the long numbers. It is random and stays on the device, so the
  // replacements can't be undone, and every request built from this input shows the same ones.
  final int maskSeed;
  final Map<String, ReconcileRow> byToken;

  // Half a minor unit of the account's currency.
  double get unit => 0.5 / pow(10, decimals);
  bool get isEmpty => banks.isEmpty && cashcaval.isEmpty;
  int get rowCount => banks.length + cashcaval.length + others.length;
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
      _originals["Person $person"] = name.trim();
      for (String word in words) {
        _owners.putIfAbsent(word, () => {}).add(person);
      }
    }
  }

  // The words of each person's name. Person 1 comes first.
  final List<Set<String>> _people = [];
  // The people whose name holds a word.
  final Map<String, Set<int>> _owners = {};
  final Map<String, String> _originals = {};

  // Puts the names back in place of the placeholders in `text`, for what the user reads on this
  // device. A placeholder that no name stands behind stays as it is.
  String restore(String text) => text.replaceAllMapped(
        RegExp(r"Person \d+(?!\d)"),
        (m) => _originals[m[0]!] ?? m[0]!,
      );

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

// A row of a data part, with its text in group 1.
final RegExp _rowOfRequest = RegExp(r"^[xco]\d+ \| -?\d+ \| -?[\d.]+ \| (.*)$");

// Returns the names that the row texts of a request still hold. The other lines and the placeholders
// are Cashcaval's own words, so a person called Ron is no leak in "Currency: RON".
List<String> reconcileRequestLeaks(GeminiRequest request, Iterable<String> names) => findNameLeaks([
      for (String part in request.data)
        for (String line in part.split("\n"))
          if (_rowOfRequest.firstMatch(line) case Match row) row[1]!.replaceAll(_placeholder, ""),
    ], names);

// The request.

// The names of the request's data parts, for the Ask Gemini sheet and the Prompt Preview.
class ReconcileLabels {
  const ReconcileLabels({
    this.context = "Difference to explain",
    this.bank = "Bank rows",
    this.cashcaval = "Cashcaval transactions",
    this.other = "Other accounts",
  });

  final String context;
  final String bank;
  final String cashcaval;
  final String other;
}

// The line that tells Gemini how to read the texts.
String _hiddenLine(bool hidden) =>
    "Hidden in the texts: ${hidden ? "names of people and long numbers" : "nothing"}";

String _amountText(double amount, int decimals) => amount.toStringAsFixed(decimals);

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

String _rowLine(ReconcileRow row, ReconcileInput input, ReconcileHiding? hiding) {
  // Calendar days between two dates, counted in UTC so a clock change doesn't shorten a day.
  DateTime a = DateTime.utc(row.date.year, row.date.month, row.date.day);
  DateTime b = DateTime.utc(input.anchorDay.year, input.anchorDay.month, input.anchorDay.day);
  int day = a.difference(b).inDays;
  return [
    row.token,
    day.toString(),
    _amountText(row.amount, input.decimals),
    reconcileText(row.text, hiding),
  ].join(" | ");
}

String _table(String title, List<ReconcileRow> rows, ReconcileInput input, ReconcileHiding? hiding) =>
    ["$title (${rows.length})", for (ReconcileRow row in rows) _rowLine(row, input, hiding)]
        .join("\n");

// Returns the request that asks Gemini to pair `input`'s rows. Both the Ask Gemini sheet, the Prompt
// Preview and the send path take this object. The names of people and the long numbers are hidden
// unless the user turned that off (`hidden` false).
GeminiRequest buildReconcileRequest(
  ReconcileInput input, {
  required String model,
  ReconcileLabels labels = const ReconcileLabels(),
  bool hidden = true,
}) {
  ReconcileHiding? hiding =
      hidden ? ReconcileHiding(input.knownNames, seed: input.maskSeed) : null;
  List<(String, String)> parts = [
    (
      labels.context,
      [
        input.difference == null
            ? "Difference to explain: none given"
            : "Difference to explain: ${_amountText(input.difference!, input.decimals)}",
        "Currency: ${input.currency.toUpperCase()}",
        _hiddenLine(hidden),
      ].join("\n"),
    ),
    if (input.banks.isNotEmpty)
      (labels.bank, _table("Bank rows not in Cashcaval", input.banks, input, hiding)),
    if (input.cashcaval.isNotEmpty)
      (
        labels.cashcaval,
        _table("Cashcaval transactions not linked to a bank row", input.cashcaval, input, hiding),
      ),
    if (input.others.isNotEmpty)
      (
        labels.other,
        _table("Transactions of other accounts with the same amount", input.others, input, hiding),
      ),
  ];
  return GeminiRequest(
    purpose: GeminiPurpose.reconcile,
    instructions: geminiPrompt(GeminiPurpose.reconcile),
    data: [for ((String, String) part in parts) part.$2],
    dataLabels: [for ((String, String) part in parts) part.$1],
    responseSchema: reconcileResponseSchema(input.byToken.keys),
    model: model,
  );
}

// Returns the JSON schema of Gemini's answer: a list of suggestions, each a kind, the tokens it uses,
// a reason and the amount it explains.
Map<String, Object?> reconcileResponseSchema(Iterable<String> tokens) => {
      "type": "OBJECT",
      "properties": {
        "summary": {"type": "STRING"},
        "suggestions": {
          "type": "ARRAY",
          "items": {
            "type": "OBJECT",
            "properties": {
              "kind": {
                "type": "STRING",
                "enum": [for (ReconcileKind kind in ReconcileKind.values) kind.wireName],
              },
              "rows": {
                "type": "ARRAY",
                "items": {
                  "type": "STRING",
                  if (tokens.isNotEmpty) "enum": tokens.toList(),
                },
              },
              "reason": {"type": "STRING"},
              "explains": {"type": "NUMBER", "nullable": true},
            },
            "required": ["kind", "rows", "reason"],
          },
        },
      },
      "required": ["suggestions", "summary"],
      // The summary comes after the suggestions, so it describes the ones Gemini has just written.
      "propertyOrdering": ["suggestions", "summary"],
    };

// A suggestion.

// One suggestion that passed the on-device checks. It names real rows, not tokens.
class GeminiSuggestion {
  const GeminiSuggestion({
    required this.kind,
    required this.accountPk,
    required this.reason,
    required this.createdAt,
    this.externalPks = const [],
    this.entryKeys = const [],
    this.otherKeys = const [],
    this.explains,
  });

  final ReconcileKind kind;
  final String accountPk;
  // Gemini's reason, in its own words.
  final String reason;
  final DateTime createdAt;
  // The bank rows, the Cashcaval entries of the account, and the transactions of other accounts.
  final List<String> externalPks;
  final List<String> entryKeys;
  final List<String> otherKeys;
  // How much the suggestion moves Cashcaval's balance toward the bank's. Null when it doesn't move it
  // or no difference was given.
  final double? explains;

  // Identifies the suggestion by its kind and rows, so a rejected one is not shown again.
  String get fingerprint =>
      "${kind.wireName}:${([...externalPks, ...entryKeys, ...otherKeys]..sort()).join(",")}";

  Map<String, Object?> toJson() => {
        "kind": kind.wireName,
        "account": accountPk,
        "reason": reason,
        "at": createdAt.millisecondsSinceEpoch,
        "external": externalPks,
        "entries": entryKeys,
        "others": otherKeys,
        if (explains != null) "explains": explains,
      };

  static GeminiSuggestion? fromJson(Object? json) {
    if (json is! Map) return null;
    ReconcileKind? kind = ReconcileKind.ofWireName(json["kind"]);
    Object? account = json["account"];
    Object? at = json["at"];
    if (kind == null || account is! String || at is! int) return null;
    List<String> strings(Object? value) =>
        value is List ? [for (Object? e in value) if (e is String) e] : const [];
    Object? explains = json["explains"];
    return GeminiSuggestion(
      kind: kind,
      accountPk: account,
      reason: json["reason"] is String ? json["reason"] as String : "",
      createdAt: DateTime.fromMillisecondsSinceEpoch(at),
      externalPks: strings(json["external"]),
      entryKeys: strings(json["entries"]),
      otherKeys: strings(json["others"]),
      explains: explains is num ? explains.toDouble() : null,
    );
  }
}

// What the checks kept of an answer.
class ReconcileOutcome {
  const ReconcileOutcome({
    required this.suggestions,
    required this.dropped,
    required this.repeated,
    this.summary,
  });

  final List<GeminiSuggestion> suggestions;
  // Gemini's own words on why the balances differ, with the people's names restored. Cashcaval
  // doesn't check it, and the page says so. Null when the answer has none.
  final String? summary;
  // Suggestions that failed a check ("2 of Gemini's suggestions didn't check out").
  final int dropped;
  // Valid suggestions that the user rejected before, which are not shown again.
  final int repeated;
}

// The longest reason that is kept.
const int reconcileReasonLimit = 240;

// The longest summary that is kept.
const int reconcileSummaryLimit = 700;

// Checks Gemini's answer against `input` and returns what passes (§7.8): every token exists, no row
// is used twice, a link or group adds up within half a minor unit, a duplicate's two entries have
// the same amount and dates at most a day apart, and a claimed explanation equals the suggestion's
// own effect on the balance. A suggestion that fails is dropped and counted. A suggestion that the
// user rejected before, by fingerprint in `rejected`, is left out and counted separately.
//
// With `hidden`, the request held placeholders for people, and the kept texts get the names back.
//
// Throws a GeminiException when the answer is not a list of suggestions.
ReconcileOutcome validateReconcileAnswer(
  Object? json,
  ReconcileInput input, {
  Set<String> rejected = const {},
  DateTime? now,
  bool hidden = true,
}) {
  Object? list = json is Map ? json["suggestions"] : null;
  if (list is! List) {
    throw const GeminiException(GeminiErrorKind.malformedAnswer, detail: "no suggestions list");
  }
  now ??= DateTime.now();
  NamePseudonymiser names = NamePseudonymiser(input.knownNames);
  String shown(String text) => hidden ? names.restore(text.trim()) : text.trim();
  double unit = input.unit;
  bool same(double a, double b) => (a - b).abs() < unit;
  Set<String> used = {};
  Set<String> fingerprints = {};
  List<GeminiSuggestion> kept = [];
  int dropped = 0;
  int repeated = 0;

  GeminiSuggestion? check(Object? item) {
    if (item is! Map) return null;
    ReconcileKind? kind = ReconcileKind.ofWireName(item["kind"]);
    Object? reason = item["reason"];
    Object? rows = item["rows"];
    if (kind == null || reason is! String || reason.trim().isEmpty || rows is! List) return null;
    List<String> tokens = [for (Object? t in rows) if (t is String) t.trim()];
    if (tokens.length != rows.length || tokens.toSet().length != tokens.length) return null;
    if (tokens.any((t) => !input.byToken.containsKey(t) || used.contains(t))) return null;
    List<ReconcileRow> xs = [], cs = [], os = [];
    for (String t in tokens) {
      ReconcileRow row = input.byToken[t]!;
      (switch (row.side) {
        ReconcileSide.bank => xs,
        ReconcileSide.cashcaval => cs,
        ReconcileSide.other => os,
      })
          .add(row);
    }
    double effect = 0;
    switch (kind) {
      case ReconcileKind.link:
        if (xs.length != 1 || cs.length != 1 || os.isNotEmpty) return null;
        if (!same(xs[0].amount, cs[0].amount)) return null;
      case ReconcileKind.group:
        if (xs.length < 2 || cs.length != 1 || os.isNotEmpty) return null;
        if (!same(xs.fold(0.0, (sum, r) => sum + r.amount), cs[0].amount)) return null;
      case ReconcileKind.duplicate:
        if (cs.length != 2 || xs.length > 1 || os.isNotEmpty) return null;
        if (!same(cs[0].amount, cs[1].amount)) return null;
        DateTime a = DateTime.utc(cs[0].date.year, cs[0].date.month, cs[0].date.day);
        DateTime b = DateTime.utc(cs[1].date.year, cs[1].date.month, cs[1].date.day);
        if (a.difference(b).inDays.abs() > 1) return null;
        if (xs.isNotEmpty && !same(xs[0].amount, cs[0].amount)) return null;
        effect = -cs[0].amount;
      case ReconcileKind.missing:
        if (xs.length != 1 || cs.isNotEmpty || os.isNotEmpty) return null;
        effect = xs[0].amount;
      case ReconcileKind.wrongAccount:
        if (xs.length != 1 || os.length != 1 || cs.isNotEmpty) return null;
        if (!same(xs[0].amount, os[0].amount)) return null;
        effect = os[0].amount;
    }
    Object? claimed = item["explains"];
    if (claimed != null && claimed is! num) return null;
    if (claimed is num && input.difference != null && effect != 0 && !same(claimed.toDouble(), effect)) {
      return null;
    }
    used.addAll(tokens);
    String text = shown(reason);
    if (text.length > reconcileReasonLimit) text = text.substring(0, reconcileReasonLimit).trimRight();
    return GeminiSuggestion(
      kind: kind,
      accountPk: input.accountPk,
      reason: text,
      createdAt: now!,
      externalPks: [for (ReconcileRow r in xs) r.key],
      entryKeys: [for (ReconcileRow r in cs) r.key],
      otherKeys: [for (ReconcileRow r in os) r.key],
      explains: input.difference == null || effect == 0 ? null : effect,
    );
  }

  for (Object? item in list) {
    GeminiSuggestion? suggestion = check(item);
    if (suggestion == null) {
      dropped++;
    } else if (rejected.contains(suggestion.fingerprint) ||
        !fingerprints.add(suggestion.fingerprint)) {
      repeated++;
    } else {
      kept.add(suggestion);
    }
  }
  Object? rawSummary = json is Map ? json["summary"] : null;
  String summary = rawSummary is String ? shown(rawSummary) : "";
  if (summary.length > reconcileSummaryLimit) {
    summary = summary.substring(0, reconcileSummaryLimit).trimRight();
  }
  return ReconcileOutcome(
    suggestions: kept,
    dropped: dropped,
    repeated: repeated,
    summary: summary.isEmpty ? null : summary,
  );
}

// Loading the rows.

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

String _bankText(ExternalTransaction x) {
  String name = (x.displayName ?? x.counterparty ?? "").trim();
  String note = (x.note ?? "").trim();
  return [if (name.isNotEmpty) name, if (note.isNotEmpty && note != name) note].join(" · ");
}

// Reads the rows of `account` that a request holds: the bank rows nothing links, the Cashcaval
// entries of the account that no bank row links or proposes, and the unlinked transactions of other accounts
// whose amount equals an unmatched bank row's, all after the balance anchor. Each side holds at most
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
  DateTime firstDay = _day(account.matchFrom);
  DateTime? anchor = check.anchor;
  DateTime anchorDay = _day(anchor ?? account.matchFrom);
  bool inWindow(DateTime d) =>
      !d.isBefore(firstDay) && !d.isAfter(now!) && (anchor == null || d.isAfter(anchor));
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

  // The review queue's Suggested segment already proposes an entry for these rows. Asking Gemini
  // about them too could claim the same entry twice.
  bool suggestedMatch(ExternalMatch? m) =>
      m != null && m.kind != ExternalMatchKind.none && m.kind != ExternalMatchKind.autoLinked;
  Set<String> proposed = {
    for (ExternalMatch m in state.matches.values)
      if (suggestedMatch(m)) ...[
        if (m.entryRef != null) entryKey(m.entryRef!),
        ...?m.entryRefs,
      ],
  };

  List<ExternalTransaction> unmatched = [
    for (ExternalTransaction x in state.transactions.values)
      if (x.amount != null &&
          !suggestedMatch(state.matches[x.externalTransactionPk]) &&
          x.status != ExternalRowStatus.voided &&
          !state.links.containsKey(x.externalTransactionPk) &&
          state.decisions[x.externalTransactionPk]?.kind != ExternalDecisionKind.ignored &&
          state.decisions[x.externalTransactionPk]?.kind != ExternalDecisionKind.confirmed &&
          state.decisions[x.externalTransactionPk]?.kind != ExternalDecisionKind.created &&
          inWindow(x.eventDate))
        x,
  ]..sort((a, b) {
      if (a.externalTransactionPk == focusPk) return -1;
      if (b.externalTransactionPk == focusPk) return 1;
      int byDate = b.eventDate.compareTo(a.eventDate);
      return byDate != 0 ? byDate : a.externalTransactionPk.compareTo(b.externalTransactionPk);
    });
  unmatched = unmatched.take(limit).toList();
  int n = 0;
  List<ReconcileRow> banks = [
    for (ExternalTransaction x in unmatched)
      ReconcileRow(
        token: "${ReconcileSide.bank.prefix}${++n}",
        side: ReconcileSide.bank,
        key: x.externalTransactionPk,
        date: x.eventDate,
        amount: x.amount!,
        text: _bankText(x),
      ),
  ];

  // The account's Cashcaval entries that no bank row links, as one entry each.
  Map<String, List<CashcavalRowInput>> byEntry = {};
  for (CashcavalRowInput k in data.input.cashcaval) {
    if (!k.paid || state.externalsByEntry.containsKey(k.entryKey) || proposed.contains(k.entryKey)) {
      continue;
    }
    if (!inWindow(k.date)) continue;
    byEntry.putIfAbsent(k.entryKey, () => []).add(k);
  }
  List<(String, DateTime, double)> entries = [
    for (MapEntry<String, List<CashcavalRowInput>> e in byEntry.entries)
      (
        e.key,
        e.value.map((k) => k.date).reduce((a, b) => a.isAfter(b) ? a : b),
        e.value.fold(0.0, (sum, k) => sum + k.amount),
      ),
  ]..removeWhere((e) => e.$3.abs() < 0.5 / pow(10, data.input.decimals))
    ..sort((a, b) {
      int byDate = b.$2.compareTo(a.$2);
      return byDate != 0 ? byDate : a.$1.compareTo(b.$1);
    });
  n = 0;
  List<ReconcileRow> cashcaval = [
    for ((String, DateTime, double) e in entries.take(limit))
      ReconcileRow(
        token: "${ReconcileSide.cashcaval.prefix}${++n}",
        side: ReconcileSide.cashcaval,
        key: e.$1,
        date: e.$2,
        amount: e.$3,
        text: data.entryNames[e.$1] ?? "",
      ),
  ];

  List<ReconcileRow> others = await _otherAccountRows(
      db, account, banks, inWindow, data.input.decimals, limit);

  return ReconcileInput(
    accountPk: account.externalAccountPk,
    currency: account.currency,
    decimals: data.input.decimals,
    anchorDay: anchorDay,
    difference: difference,
    banks: banks,
    cashcaval: cashcaval,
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
  int n = 0;
  return [
    for (Transaction t in found.take(limit))
      ReconcileRow(
        token: "${ReconcileSide.other.prefix}${++n}",
        side: ReconcileSide.other,
        key: "t:${t.transactionPk}",
        date: t.dateCreated,
        amount: t.amount,
        text: t.name,
      ),
  ];
}
