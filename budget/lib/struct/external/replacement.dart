import 'dart:convert';
import 'dart:math';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/merge.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/statementTotals.dart' show statementChains;
import 'package:budget/struct/merchantNames.dart';
import 'package:crypto/crypto.dart';

// Source references and the replacement rules of each source (docs/features/external-accounts.md
// §7.1.2 and §7.3). A reference identifies a row within its source, so an import updates the row
// it saw before instead of adding another.

String _day(DateTime d) =>
    "${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-"
    "${d.day.toString().padLeft(2, '0')}";

String _amount(double? amount, int decimals) => (amount ?? 0).toStringAsFixed(decimals);

String _sha256(List<Object?> parts) =>
    sha256.convert(utf8.encode(jsonEncode(parts))).toString();

// Returns a row's reference without its "#n" counter. Statements use the date, amount and line text,
// and no period, so an overlapping statement with the same text updates rows instead of adding
// them. Scans use the date, amount and merchant key. Bank rows use the bank's entry reference when
// it has one, else a hash of the values that survive booking. Notifications and API rows carry the
// reference their parser made, and a row that the user inserted has one of its own.
String baseSourceRef(ExternalSourceKind kind, ParsedRow row, {required int decimals}) {
  switch (kind) {
    case ExternalSourceKind.statement:
      String text = foldMerchantText(row.lineText ?? row.counterparty ?? "")
          .replaceAll(RegExp(r' +'), ' ')
          .trim();
      return "s:${_day(row.bookingDate ?? row.eventDate)}|${_amount(row.amount, decimals)}|$text";
    case ExternalSourceKind.scan:
      String key = normalizeMerchant(row.counterparty ?? "");
      return "a:${_day(row.eventDate)}|${_amount(row.amount, decimals)}|$key";
    case ExternalSourceKind.psd2:
      if (row.sourceId != null) {
        String indicator = (row.amount ?? row.originalAmount ?? 0) < 0 ? "D" : "C";
        return "${row.sourceId}|$indicator|${_amount((row.amount ?? 0).abs(), decimals)}";
      }
      return "h:" +
          _sha256([
            _day(row.eventDate),
            _amount(row.amount, decimals),
            row.originalCurrency,
            (row.amount ?? row.originalAmount ?? 0) < 0 ? "D" : "C",
            row.counterparty,
            row.note,
          ]);
    case ExternalSourceKind.notification:
    case ExternalSourceKind.api:
    case ExternalSourceKind.manual:
      return row.sourceId ??
          _sha256([_day(row.eventDate), _amount(row.amount, decimals), row.counterparty]);
  }
}

// Returns whether a source's references count identical rows with "#n": statements, scans and bank
// rows without an entry reference, where two equal purchases on one day give one base reference.
bool _counted(ExternalSourceKind kind, ParsedRow row) =>
    kind == ExternalSourceKind.statement ||
    kind == ExternalSourceKind.scan ||
    (kind == ExternalSourceKind.psd2 && row.sourceId == null);

// Returns the reference of each row, in order. Identical base references get "#1", "#2"… in the
// order the rows came, so the third equal coffee of a day keeps "#3" on every re-import. The rows of a
// statement get theirs from `statementRefs`.
List<String> sourceRefs(ExternalSourceKind kind, List<ParsedRow> rows, {required int decimals}) {
  Map<String, int> seen = {};
  return [
    for (ParsedRow row in rows)
      () {
        String base = baseSourceRef(kind, row, decimals: decimals);
        if (!_counted(kind, row)) return base;
        int n = (seen[base] ?? 0) + 1;
        seen[base] = n;
        return "$base#$n";
      }(),
  ];
}

// A row of a source as it is stored, for the replacement plan.
class StoredSourceRow {
  const StoredSourceRow({
    required this.pk,
    required this.sourceRef,
    required this.postingDate,
    this.amount,
    this.eventDate,
    this.pending = false,
    this.parserVersion,
    this.listedBy,
  });
  final String pk;
  final String sourceRef;
  // The date a statement lists the row by: its booking date, else its event date.
  final DateTime postingDate;
  final double? amount;
  final DateTime? eventDate;
  final bool pending;
  // The parser that read the row, with its version or template.
  final String? parserVersion;
  // The import that wrote the row. Null when it is gone.
  final ListingImport? listedBy;
}

// The import that wrote a stored row, the days it covers, and the balances that a statement starts and ends with. These
// are null unless the statement's totals passed their check.
class ListingImport {
  const ListingImport({
    required this.pk,
    required this.periodStart,
    required this.periodEnd,
    this.openingBalance,
    this.closingBalance,
  });
  final String pk;
  final DateTime periodStart;
  final DateTime periodEnd;
  final double? openingBalance;
  final double? closingBalance;
}

// What an import does to its source's stored rows: update the rows it saw again, insert the new
// ones, and delete the ones the source no longer lists.
class ReplacementPlan {
  const ReplacementPlan({required this.updates, required this.inserts, required this.deletes});
  // The stored row's key and the incoming row with its reference.
  final List<(String pk, String sourceRef, ParsedRow row)> updates;
  final List<(String sourceRef, ParsedRow row)> inserts;
  final List<String> deletes;
}

DateTime _midnight(DateTime d) => DateTime(d.year, d.month, d.day);

// Returns whether two statement periods follow one another: each covers days before or after the
// other's, and they share less than half of the shorter one. They overlap when a statement lists its
// payments by the day they were made, because a payment from the last days of one statement can post
// on the next. Two readings of one statement cover the same days, or most of them.
bool followOneAnother(ListingImport a, DateTime start, DateTime end) {
  DateTime from = _midnight(a.periodStart);
  DateTime to = _midnight(a.periodEnd);
  bool before = from.isBefore(start) && to.isBefore(end);
  bool after = from.isAfter(start) && to.isAfter(end);
  if (!before && !after) return false;
  int days(DateTime first, DateTime last) => dayGap(first, last) + 1;
  int shared = before ? days(start, to) : days(from, end);
  int shorter = min(days(start, end), days(from, to));
  return shared * 2 < shorter;
}

// A statement row's reference: "<day, amount and text>#<n>", or "…#<n>@<last day>" for a row of a statement that
// continues another one with an equal row.
final RegExp _statementRef = RegExp(r'^(.*)#(\d+)(?:@(\d{4}-\d{2}-\d{2}))?$', dotAll: true);

({String base, int n, String of}) _partsOf(String ref) {
  RegExpMatch? parts = _statementRef.firstMatch(ref);
  return parts == null ? (base: ref, n: 0, of: "") : (base: parts[1]!, n: int.parse(parts[2]!), of: parts[3] ?? "");
}

Map<String, List<StoredSourceRow>> _byImport(List<StoredSourceRow> stored) {
  Map<String, List<StoredSourceRow>> rows = {};
  for (StoredSourceRow row in stored) {
    if (row.listedBy case ListingImport import) rows.putIfAbsent(import.pk, () => []).add(row);
  }
  return rows;
}

bool _covers(ListingImport statement, DateTime day) =>
    !_midnight(day).isBefore(_midnight(statement.periodStart)) &&
    !_midnight(day).isAfter(_midnight(statement.periodEnd));

// Whether two imports read one statement: it covers the same days, or the same balances when somebody changed the period.
bool _sameStatement(ListingImport a, ListingImport b, int decimals) {
  bool same(double? x, double? y) => x != null && y != null && statementChains(x, y, decimals: decimals);
  if (dayGap(a.periodStart, b.periodStart) == 0 && dayGap(a.periodEnd, b.periodEnd) == 0) return true;
  return same(a.openingBalance, b.openingBalance) &&
      same(a.closingBalance, b.closingBalance) &&
      !_midnight(a.periodStart).isAfter(_midnight(b.periodEnd)) &&
      !_midnight(b.periodStart).isAfter(_midnight(a.periodEnd));
}

// The posting day and the amount of a payment.
typedef _Posted = (DateTime day, double? amount);

_Posted _storedPosted(StoredSourceRow row) => (row.postingDate, row.amount);

// Whether a statement opens at the balance at which an earlier one closed.
//
// One that lists the last payments of the earlier one again opens at the balance before them. When this holds all the
// same, those payments add up to zero, such as a payment and its refund. `_allNew` and `_noneRepeated` rule that out,
// each from the payments of one of the two. All payments of the later one are then others.
bool _opensWhereItClosed(ListingImport later, ListingImport earlier, int decimals) =>
    _midnight(earlier.periodStart).isBefore(_midnight(later.periodStart)) &&
    _midnight(earlier.periodEnd).isBefore(_midnight(later.periodEnd)) &&
    earlier.closingBalance != null &&
    later.openingBalance != null &&
    statementChains(earlier.closingBalance!, later.openingBalance!, decimals: decimals);

// Whether the payments of the later statement on the days of the earlier one all go one way, so that no part of them
// adds up to zero. Some of the last day can be newer than the earlier statement, so their sum alone says too little.
bool _allNew(Iterable<_Posted> ofLater, ListingImport earlier) {
  List<double?> inside = [for (var (DateTime day, double? amount) in ofLater) if (_covers(earlier, day)) amount];
  return inside.isNotEmpty &&
      (inside.every((amount) => amount != null && amount > 0) ||
          inside.every((amount) => amount != null && amount < 0));
}

// Whether the payments of the earlier statement don't add up to zero from any day on. The days after `from`, on which
// the later one starts at the latest, can't be the first one that it repeats.
bool _noneRepeated(Iterable<_Posted> ofEarlier, DateTime from, int decimals) {
  List<_Posted> newestFirst = [...ofEarlier]..sort((a, b) => _midnight(b.$1).compareTo(_midnight(a.$1)));
  double sum = 0;
  bool nothing() => sum.abs() < 0.5 * pow(10, -decimals);
  for (var (int i, (DateTime day, double? amount)) in newestFirst.indexed) {
    if (amount == null) return false;
    sum += amount;
    bool wholeDay = i + 1 == newestFirst.length || dayGap(newestFirst[i + 1].$1, day) != 0;
    if (wholeDay && dayGap(day, from) >= 0 && nothing()) return false;
  }
  return newestFirst.isNotEmpty && !nothing();
}

// Returns the first day that a statement is known to list.
DateTime _firstDayOf(ListingImport statement, Iterable<StoredSourceRow> rows) => rows
    .map((row) => row.postingDate)
    .fold(statement.periodStart, (first, day) => day.isBefore(first) ? day : first);

// Returns the imports of `stored` that `statement`, which has `rows`, continues, and those that continue it. The
// payments of the two are certainly others (`_opensWhereItClosed`).
({Set<String> before, Set<String> after}) statementsBeside({
  required List<StoredSourceRow> stored,
  required List<ParsedRow> rows,
  required ListingImport statement,
  required int decimals,
}) {
  List<_Posted> own = [for (ParsedRow row in rows) (row.bookingDate ?? row.eventDate, row.amount)];
  Set<String> before = {};
  Set<String> after = {};
  _byImport(stored).forEach((pk, theirs) {
    ListingImport other = theirs.first.listedBy!;
    if (_opensWhereItClosed(statement, other, decimals) && _allNew(own, other)) before.add(pk);
    if (_opensWhereItClosed(other, statement, decimals) &&
        _noneRepeated(own, _firstDayOf(other, theirs), decimals)) {
      after.add(pk);
    }
  });
  return (before: before, after: after);
}

// Returns the reference of each row of a statement, in order. A row takes the reference of the stored row that it is,
// if there is one: of the same day, amount and text, and not of one of the statements `beside` it. A new one gets the
// next free number.
//
// A second ticket of one day can be on the statement after the one with the first ticket. Its reference then ends with
// the last day of its statement, so that it is the same on a device that imports the two in another order, or only one
// of them (`separatedStatementRefs`).
List<String> statementRefs({
  required List<StoredSourceRow> stored,
  required List<ParsedRow> rows,
  required ListingImport statement,
  required ({Set<String> before, Set<String> after}) beside,
  required int decimals,
}) {
  // What the references of this statement's rows end with, where they do.
  Map<String, String> marks = {};
  Map<String, List<({int n, String of})>> known = {};
  for (StoredSourceRow s in stored) {
    var (:String base, :int n, :String of) = _partsOf(s.sourceRef);
    if (beside.before.contains(s.listedBy?.pk)) {
      marks.putIfAbsent(base, () => _day(statement.periodEnd));
    } else if (!beside.after.contains(s.listedBy?.pk)) {
      known.putIfAbsent(base, () => []).add((n: n, of: of));
      if (of != "" && s.listedBy != null && _sameStatement(s.listedBy!, statement, decimals)) marks[base] = of;
    }
  }
  Map<String, Set<int>> used = {};
  known.forEach((base, all) {
    String own = marks[base] ?? "";
    int rank(String of) => of == own ? 0 : (of == "" ? 1 : 2);
    all.sort((a, b) {
      int c = rank(a.of).compareTo(rank(b.of));
      if (c == 0) c = a.of.compareTo(b.of);
      return c != 0 ? c : a.n.compareTo(b.n);
    });
    used[base] = {for (var ref in all) if (ref.of == own) ref.n};
  });
  String text(String base, int n, String of) => of == "" ? "$base#$n" : "$base#$n@$of";
  return [
    for (ParsedRow row in rows)
      () {
        String base = baseSourceRef(ExternalSourceKind.statement, row, decimals: decimals);
        List<({int n, String of})> stored = known[base] ?? [];
        if (stored.isNotEmpty) {
          var (:int n, :String of) = stored.removeAt(0);
          return text(base, n, of);
        }
        Set<int> taken = used.putIfAbsent(base, () => {});
        int n = 1;
        while (!taken.add(n)) {
          n++;
        }
        return text(base, n, marks[base] ?? "");
      }(),
  ];
}

// Returns the references that rows of one source's statements should have (`statementRefs`), by the keys of the rows
// with another one. A device that didn't know the statement before gave them a plain number, and so does Cashcaval up to
// 7.4.0, also beside a row of the same statement that has its mark.
Map<String, String> separatedStatementRefs(List<StoredSourceRow> stored, {required int decimals}) {
  Map<String, List<StoredSourceRow>> byImport = _byImport(stored);
  List<StoredSourceRow> listed = [for (List<StoredSourceRow> rows in byImport.values) ...rows];
  Map<String, List<StoredSourceRow>> equal = {};
  for (StoredSourceRow row in listed) {
    equal.putIfAbsent(_partsOf(row.sourceRef).base, () => []).add(row);
  }
  Map<(String, String), bool> continued = {};
  // A stored row stands for the import that wrote it last, so neither statement has all of its rows for certain. Both
  // tests have to pass.
  bool continues(ListingImport later, ListingImport earlier) => continued.putIfAbsent((later.pk, earlier.pk), () {
        if (!_opensWhereItClosed(later, earlier, decimals)) return false;
        bool isLater(StoredSourceRow row) => _sameStatement(row.listedBy!, later, decimals);
        return _allNew(
                listed.where((row) => isLater(row) || _covers(later, row.postingDate)).map(_storedPosted), earlier) &&
            _noneRepeated(listed.where((row) => _sameStatement(row.listedBy!, earlier, decimals)).map(_storedPosted),
                _firstDayOf(later, listed.where(isLater)), decimals);
      });
  String? markOf(StoredSourceRow row, List<StoredSourceRow> equal) {
    for (StoredSourceRow other in equal) {
      String of = _partsOf(other.sourceRef).of;
      if (of != "" && _sameStatement(other.listedBy!, row.listedBy!, decimals)) return of;
    }
    return equal.any((other) => continues(row.listedBy!, other.listedBy!)) ? _day(row.listedBy!.periodEnd) : null;
  }

  Map<String, String> corrected = {};
  for (List<StoredSourceRow> rows in equal.values) {
    if (rows.length < 2) continue;
    for (StoredSourceRow row in rows) {
      if (_partsOf(row.sourceRef).of != "") continue;
      if (markOf(row, rows) case String mark) corrected[row.pk] = "${row.sourceRef}@$mark";
    }
  }
  return corrected;
}

// Returns the parser of a `parserVersion` such as "btDirect@1" or "statementText:<template>", without
// its version or template. References compare only between rows of one parser.
String? _parserOf(String? parserVersion) => parserVersion?.split(RegExp('[@:]')).first;

// Plans a statement import (§7.3): a row with the same reference is updated in place, and the
// source's other rows inside the period, by posting date, are deleted. Rows outside the period stay,
// and so do rows of other sources, which never reach this plan. The rows of a statement that follows
// this one, or that this one follows, stay too, unless this one lists some of them: the two then
// overlap, and this one says what the days they share hold.
ReplacementPlan planStatementReplacement({
  required List<StoredSourceRow> stored,
  required List<(String sourceRef, ParsedRow row)> incoming,
  required DateTime periodStart,
  required DateTime periodEnd,
}) {
  Map<String, StoredSourceRow> byRef = {for (StoredSourceRow s in stored) s.sourceRef: s};
  Set<String> seen = {};
  List<(String, String, ParsedRow)> updates = [];
  List<(String, ParsedRow)> inserts = [];
  for ((String, ParsedRow) entry in incoming) {
    seen.add(entry.$1);
    StoredSourceRow? existing = byRef[entry.$1];
    if (existing != null) {
      updates.add((existing.pk, entry.$1, entry.$2));
    } else {
      inserts.add(entry);
    }
  }
  DateTime start = _midnight(periodStart);
  DateTime end = _midnight(periodEnd);
  Set<String?> parsers = {
    for ((String, ParsedRow) entry in incoming) _parserOf(entry.$2.parserVersion),
  };
  Set<String> repeated = {
    for (StoredSourceRow s in stored)
      if (seen.contains(s.sourceRef)) ?s.listedBy?.pk,
  };
  bool ofAnotherStatement(StoredSourceRow s) {
    ListingImport? import = s.listedBy;
    return import != null &&
        parsers.contains(_parserOf(s.parserVersion)) &&
        !repeated.contains(import.pk) &&
        followOneAnother(import, start, end);
  }

  List<String> deletes = [
    for (StoredSourceRow s in stored)
      if (!seen.contains(s.sourceRef) &&
          !_midnight(s.postingDate).isBefore(start) &&
          !_midnight(s.postingDate).isAfter(end) &&
          !ofAnotherStatement(s))
        s.pk,
  ];
  return ReplacementPlan(updates: updates, inserts: inserts, deletes: deletes);
}

// Plans an import that only adds and updates (notifications, booked bank rows, API rows): a row
// with the same reference is updated, the others are inserted, and nothing is deleted.
ReplacementPlan planUpsert({
  required List<StoredSourceRow> stored,
  required List<(String sourceRef, ParsedRow row)> incoming,
}) {
  Map<String, StoredSourceRow> byRef = {for (StoredSourceRow s in stored) s.sourceRef: s};
  return ReplacementPlan(
    updates: [
      for ((String, ParsedRow) e in incoming)
        if (byRef[e.$1] != null) (byRef[e.$1]!.pk, e.$1, e.$2),
    ],
    inserts: [
      for ((String, ParsedRow) e in incoming)
        if (byRef[e.$1] == null) e,
    ],
    deletes: const [],
  );
}

// Plans a scan import (§7.3): a row with the same reference is updated, the others are inserted, and
// the source's other rows are deleted on the days the scan read in full, `readDays` at midnight. The
// scan's other days only gain and update rows.
ReplacementPlan planScanReplacement({
  required List<StoredSourceRow> stored,
  required List<(String sourceRef, ParsedRow row)> incoming,
  required Set<DateTime> readDays,
}) {
  ReplacementPlan upsert = planUpsert(stored: stored, incoming: incoming);
  Set<String> seen = {for ((String, ParsedRow) e in incoming) e.$1};
  return ReplacementPlan(
    updates: upsert.updates,
    inserts: upsert.inserts,
    deletes: [
      for (StoredSourceRow s in stored)
        if (!seen.contains(s.sourceRef) && readDays.contains(_midnight(s.postingDate))) s.pk,
    ],
  );
}

// Plans a bank fetch (§7.3): a row with the same reference is updated and the others are inserted.
// The source's pending rows dated on or after `periodStart`, the first day the fetch covered, that
// the fetch no longer returns are deleted. Booked rows are never deleted.
ReplacementPlan planBankReplacement({
  required List<StoredSourceRow> stored,
  required List<(String sourceRef, ParsedRow row)> incoming,
  required DateTime periodStart,
}) {
  ReplacementPlan upsert = planUpsert(stored: stored, incoming: incoming);
  Set<String> seen = {for ((String, ParsedRow) e in incoming) e.$1};
  DateTime start = _midnight(periodStart);
  return ReplacementPlan(
    updates: upsert.updates,
    inserts: upsert.inserts,
    deletes: [
      for (StoredSourceRow s in stored)
        if (s.pending &&
            !seen.contains(s.sourceRef) &&
            !_midnight(s.eventDate ?? s.postingDate).isBefore(start))
          s.pk,
    ],
  );
}
