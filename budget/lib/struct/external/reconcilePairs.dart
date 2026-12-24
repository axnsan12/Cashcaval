import 'dart:math';

import 'package:budget/struct/external/geminiReconcile.dart';
import 'package:budget/struct/external/matching.dart' show exactFarDays;
import 'package:budget/struct/gemini/geminiRequest.dart';

// Which rows of a reconciliation can belong together (docs/features/external-accounts.md §7.8,
// "Suggestions for unmatched rows"). The device finds every combination whose amounts and dates fit.
// Gemini judges only the texts of each one, with a yes/no question. The device then picks the
// combinations to suggest, so that no row is in two of them, and works out what they explain.

// How many days a bank row and an entry can be apart: as far as the matcher looks for an exact amount.
const int reconcileDayLimit = exactFarDays;

// How many bank rows a group holds at most, and over how many days they are spread.
const int reconcileGroupRows = 3;
const int reconcileGroupDays = 3;

// The most questions a request asks. A question takes about 100 tokens, and Gemini's free tier takes
// 50,000 tokens a minute.
const int reconcileQuestionLimit = 400;

// How sure Gemini must be of a combination to suggest it.
const double reconcileCertainty = 0.5;

// Rows whose amounts and dates let them be what `kind` says.
class ReconcileCandidate {
  const ReconcileCandidate(this.kind, this.rows);

  final ReconcileKind kind;
  // The bank rows first, then the entries. A duplicate's last entry is the one to spare, when the other is
  // linked.
  final List<ReconcileRow> rows;

  Iterable<ReconcileRow> get banks => rows.where((r) => r.side == ReconcileSide.bank);
  Iterable<ReconcileRow> get entries => rows.where((r) => r.side != ReconcileSide.bank);

  // Whether a bank row stands behind one of the rows, in the combination or through a link.
  bool get hasBankRow =>
      rows.any((r) => r.side == ReconcileSide.bank || r.side == ReconcileSide.linked);

  // The days between the first and the last of the rows.
  int get daysApart {
    List<int> days = [for (ReconcileRow r in rows) _dayNumber(r.date)];
    return days.reduce(max) - days.reduce(min);
  }
}

// Calendar days, counted in UTC so a clock change doesn't shorten one.
int _dayNumber(DateTime date) =>
    DateTime.utc(date.year, date.month, date.day).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;

// Returns every combination of `input`'s rows that the amounts and the dates allow, in the order they
// are asked: single rows, then duplicates, then groups, each from the first bank row on. Combinations
// that the user rejected before, by fingerprint in `rejected`, are left out.
List<ReconcileCandidate> reconcileCandidates(ReconcileInput input, {Set<String> rejected = const {}}) {
  num scale = pow(10, input.decimals);
  int units(ReconcileRow row) => (row.amount * scale).round();
  Map<int, List<ReconcileRow>> byAmount(List<ReconcileRow> rows) {
    Map<int, List<ReconcileRow>> found = {};
    for (ReconcileRow row in rows) {
      (found[units(row)] ??= []).add(row);
    }
    return found;
  }

  bool near(ReconcileRow a, ReconcileRow b, int days) =>
      (_dayNumber(a.date) - _dayNumber(b.date)).abs() <= days;
  Map<int, List<ReconcileRow>> entries = byAmount(input.cashcaval);
  Map<int, List<ReconcileRow>> linked = byAmount(input.linked);
  Map<int, List<ReconcileRow>> others = byAmount(input.others);
  Map<int, List<ReconcileRow>> banks = byAmount(input.banks);

  List<ReconcileCandidate> single = [
    for (ReconcileRow x in input.banks) ...[
      for (ReconcileRow c in entries[units(x)] ?? const [])
        if (near(x, c, reconcileDayLimit)) ReconcileCandidate(ReconcileKind.link, [x, c]),
      for (ReconcileRow o in others[units(x)] ?? const [])
        if (near(x, o, reconcileDayLimit)) ReconcileCandidate(ReconcileKind.wrongAccount, [x, o]),
    ],
  ];

  // An entry can be a second one for a payment only when the bank has fewer rows of that amount left than
  // Cashcaval has entries. The first one can be linked already.
  List<ReconcileCandidate> duplicates = [
    for (MapEntry<int, List<ReconcileRow>> e in entries.entries)
      if (e.value.length > (banks[e.key]?.length ?? 0)) ...[
        for (ReconcileRow twin in linked[e.key] ?? const [])
          for (ReconcileRow c in e.value)
            if (near(twin, c, 1)) ReconcileCandidate(ReconcileKind.duplicate, [twin, c]),
        for (int i = 0; i < e.value.length; i++)
          for (int j = i + 1; j < e.value.length; j++)
            if (near(e.value[i], e.value[j], 1))
              ReconcileCandidate(ReconcileKind.duplicate, [e.value[i], e.value[j]]),
      ],
  ];

  List<ReconcileCandidate> groups = [];
  void grow(List<ReconcileRow> group, int from, int sum) {
    if (group.length > 1) {
      for (ReconcileRow c in entries[sum] ?? const []) {
        if (near(group.first, c, reconcileDayLimit)) {
          groups.add(ReconcileCandidate(ReconcileKind.group, [...group, c]));
        }
      }
    }
    if (group.length == reconcileGroupRows) return;
    for (int i = from; i < input.banks.length; i++) {
      ReconcileRow next = input.banks[i];
      if (group.every((r) => near(r, next, reconcileGroupDays))) {
        grow([...group, next], i + 1, sum + units(next));
      }
    }
  }

  if (entries.isNotEmpty) grow(const [], 0, 0);

  return [
    for (ReconcileCandidate candidate in [...single, ...duplicates, ...groups])
      if (!_wasRejected(candidate, rejected)) candidate,
  ];
}

// Whether the user rejected `candidate` before. A duplicate counts with and without the bank row that
// came with it.
bool _wasRejected(ReconcileCandidate candidate, Set<String> rejected) =>
    candidate.kind == ReconcileKind.duplicate
        ? rejected.any((f) =>
            f.startsWith("${ReconcileKind.duplicate.wireName}:") &&
            candidate.entries.every((r) => f.contains(r.key)))
        : rejected.contains(reconcileFingerprint(candidate.kind, candidate.rows.map((r) => r.key)));

// What every question is about. Gemini reads it once, before the questions.
const String reconcileQuestionContext =
    "A user keeps a budgeting app next to a bank account and types a short title for each payment: a first "
    "name or a nickname for a person, or what was bought instead of the shop's name. The amounts below are "
    "equal, so only the texts can tell whether a title belongs to a bank row. Two unrelated payments often "
    "have the same amount.";

const String reconcileHiddenContext =
    " Names are hidden: a person has the same number in every text. Long numbers are replaced, the same way "
    "in every text.";

// Returns the question about `candidate`. The wording decides how sure Gemini is, so reconcileCertainty
// holds for these words only.
GeminiQuestion reconcileQuestion(String id, ReconcileCandidate candidate, ReconcileHiding? hiding) {
  String quoted(ReconcileRow row) {
    String text = reconcileText(row.text, hiding).replaceAll('"', "'");
    return '"${text.isEmpty ? "(no title)" : text}"';
  }

  List<String> texts = [for (ReconcileRow row in candidate.rows) quoted(row)];
  switch (candidate.kind) {
    case ReconcileKind.link:
    case ReconcileKind.wrongAccount:
      return GeminiQuestion(
        id: id,
        text: "The bank printed ${texts[0]}. The user's title is ${texts[1]}. Can both be the same payment?",
        yes: "The title names the person or their nickname, the shop, or something this shop or service sells",
        no: "The title names another person, or something this shop or service does not sell",
      );
    case ReconcileKind.group:
      String banks = texts.sublist(0, texts.length - 1).join(" and ");
      return GeminiQuestion(
        id: id,
        text: "The bank printed $banks, which together have the amount of the entry that the user titled "
            "${texts.last}. Can the title stand for all of them?",
        yes: "The title fits one of the bank rows, and the others are its fee, tax or interest, or more of the same",
        no: "The title fits none of the bank rows",
      );
    case ReconcileKind.duplicate:
      return GeminiQuestion(
        id: id,
        text: "Two titles that the user typed: ${texts[0]} and ${texts[1]}. Can both name the same payment?",
        yes: "Both titles fit one purchase or one person, in the same or in other words",
        no: "The titles name different purchases or different people",
      );
  }
}

// A combination and how sure Gemini is of it, from 0 to 1.
typedef JudgedCandidate = ({ReconcileCandidate candidate, double certainty});

// Picks the combinations to suggest: those Gemini is sure enough of, so that no row is in two of them
// and the most rows find their place with the most certainty. Between equals, the closest days win.
List<JudgedCandidate> pickReconcileCandidates(List<JudgedCandidate> judged) {
  List<JudgedCandidate> sure = [
    for (JudgedCandidate j in judged)
      if (j.certainty >= reconcileCertainty) j,
  ];
  // A duplicate takes the bank row that fits one of its two entries, so that deleting the other one
  // also links the one that stays.
  for (JudgedCandidate twin in [...sure]) {
    if (twin.candidate.kind != ReconcileKind.duplicate || twin.candidate.hasBankRow) continue;
    Map<ReconcileRow, double> fits = {};
    for (JudgedCandidate link in sure) {
      if (link.candidate.kind != ReconcileKind.link) continue;
      if (!twin.candidate.rows.contains(link.candidate.rows.last)) continue;
      fits.update(link.candidate.rows.first, (c) => max(c, link.certainty), ifAbsent: () => link.certainty);
    }
    for (MapEntry<ReconcileRow, double> fit in fits.entries) {
      sure.add((
        candidate: ReconcileCandidate(ReconcileKind.duplicate, [fit.key, ...twin.candidate.rows]),
        certainty: min(twin.certainty, fit.value),
      ));
    }
  }

  // Only combinations that share a row, directly or through others, compete.
  List<JudgedCandidate> picked = [];
  List<JudgedCandidate> left = [...sure];
  while (left.isNotEmpty) {
    List<JudgedCandidate> rivals = [left.removeAt(0)];
    Set<ReconcileRow> rows = {...rivals.first.candidate.rows};
    for (int i = 0; i < left.length;) {
      if (left[i].candidate.rows.any(rows.contains)) {
        JudgedCandidate next = left.removeAt(i);
        rivals.add(next);
        rows.addAll(next.candidate.rows);
        i = 0;
      } else {
        i++;
      }
    }
    picked.addAll(_bestOf(rivals));
  }
  return picked;
}

double _worth(JudgedCandidate j) => j.certainty * j.candidate.rows.length - 0.01 * j.candidate.daysApart;

// With more rivals than this, trying every choice takes too long.
const int _maxExactRivals = 18;

// Returns the choice among `rivals` that is worth the most, without using a row twice. Many rivals mean
// many payments of one amount, and then the best ones are taken in turn.
List<JudgedCandidate> _bestOf(List<JudgedCandidate> rivals) {
  rivals.sort((a, b) => _worth(b).compareTo(_worth(a)));
  if (rivals.length > _maxExactRivals) {
    Set<ReconcileRow> used = {};
    return [
      for (JudgedCandidate j in rivals)
        if (!j.candidate.rows.any(used.contains))
          () {
            used.addAll(j.candidate.rows);
            return j;
          }(),
    ];
  }
  (double, List<JudgedCandidate>) best(int from, Set<ReconcileRow> used) {
    if (from == rivals.length) return (0, const []);
    JudgedCandidate j = rivals[from];
    (double, List<JudgedCandidate>) without = best(from + 1, used);
    if (j.candidate.rows.any(used.contains)) return without;
    (double, List<JudgedCandidate>) rest = best(from + 1, {...used, ...j.candidate.rows});
    double worth = rest.$1 + _worth(j);
    return worth > without.$1 ? (worth, [j, ...rest.$2]) : without;
  }

  return best(0, const {}).$2;
}

// Some rows of one kind, and how far they move Cashcaval's balance toward the bank's.
class ReconcileShare {
  const ReconcileShare(this.count, this.amount);

  final int count;
  final double amount;

  Map<String, Object?> toJson() => {"count": count, "amount": amount};

  static ReconcileShare fromJson(Object? json) =>
      json is Map && json["count"] is int && json["amount"] is num
          ? ReconcileShare(json["count"] as int, (json["amount"] as num).toDouble())
          : const ReconcileShare(0, 0);
}

// Why the bank's balance and Cashcaval's differ, as far as the rows tell. Each share is an exact sum.
class ReconcileBreakdown {
  const ReconcileBreakdown({
    required this.duplicates,
    required this.wrongAccount,
    required this.missing,
    required this.extra,
  });

  // Entries that the suggestions call entered twice, one of each pair.
  final ReconcileShare duplicates;
  // Bank rows whose entry is in another account.
  final ReconcileShare wrongAccount;
  // Bank rows that no suggestion finds an entry for.
  final ReconcileShare missing;
  // Entries that no suggestion finds a bank row for.
  final ReconcileShare extra;

  List<ReconcileShare> get shares => [duplicates, wrongAccount, missing, extra];

  // Returns the part of `difference` that the shares don't explain.
  double unexplained(double difference) =>
      shares.fold(difference, (left, share) => left - share.amount);

  Map<String, Object?> toJson() => {
        "duplicates": duplicates.toJson(),
        "wrongAccount": wrongAccount.toJson(),
        "missing": missing.toJson(),
        "extra": extra.toJson(),
      };

  static ReconcileBreakdown? fromJson(Object? json) => json is! Map
      ? null
      : ReconcileBreakdown(
          duplicates: ReconcileShare.fromJson(json["duplicates"]),
          wrongAccount: ReconcileShare.fromJson(json["wrongAccount"]),
          missing: ReconcileShare.fromJson(json["missing"]),
          extra: ReconcileShare.fromJson(json["extra"]),
        );
}

// Returns what the entries that no picked combination uses add after the last balance, by the entry's key.
// They wait for a newer balance, so they explain nothing.
Map<String, double> waitingEntries(ReconcileInput input, Iterable<ReconcileCandidate> picked) {
  Set<String> used = {
    for (ReconcileCandidate p in picked)
      for (ReconcileRow row in p.rows)
        if (row.side == ReconcileSide.cashcaval) row.key,
  };
  return {
    for (MapEntry<String, double> e in input.newer.entries)
      if (!used.contains(e.key)) e.key: e.value,
  };
}

// Returns what the picked combinations and the rows they leave out explain.
ReconcileBreakdown reconcileBreakdown(ReconcileInput input, Iterable<ReconcileCandidate> picked) {
  Set<ReconcileRow> used = {for (ReconcileCandidate p in picked) ...p.rows};
  Map<String, double> waiting = waitingEntries(input, picked);
  // What the entry adds up to the last balance.
  double settled(ReconcileRow c) => c.amount - (waiting[c.key] ?? 0);
  Iterable<ReconcileCandidate> of(ReconcileKind kind) => picked.where((p) => p.kind == kind);
  ReconcileShare share(Iterable<double> amounts) =>
      ReconcileShare(amounts.length, amounts.fold(0.0, (sum, a) => sum + a));
  return ReconcileBreakdown(
    duplicates: share([for (ReconcileCandidate p in of(ReconcileKind.duplicate)) -p.rows.last.amount]),
    wrongAccount: share([for (ReconcileCandidate p in of(ReconcileKind.wrongAccount)) p.rows.last.amount]),
    missing: share([
      for (ReconcileRow x in input.banks)
        if (!used.contains(x)) x.amount,
    ]),
    extra: share([
      for (ReconcileRow c in input.cashcaval)
        if (!used.contains(c) && settled(c).abs() >= input.unit) -settled(c),
      // The entry that stays of a duplicate without a bank row has no bank row either.
      for (ReconcileCandidate p in of(ReconcileKind.duplicate))
        if (!p.hasBankRow) -p.rows.last.amount,
    ]),
  );
}
