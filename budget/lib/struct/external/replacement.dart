import 'dart:convert';
import 'dart:math';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/merge.dart';
import 'package:budget/struct/external/parsedRow.dart';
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
// order the rows came, so the third equal coffee of a day keeps "#3" on every re-import.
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
    this.eventDate,
    this.pending = false,
    this.parserVersion,
    this.listedBy,
  });
  final String pk;
  final String sourceRef;
  // The date a statement lists the row by: its booking date, else its event date.
  final DateTime postingDate;
  final DateTime? eventDate;
  final bool pending;
  // The parser that read the row, with its version or template.
  final String? parserVersion;
  // The import that wrote the row. Null when it is gone.
  final ListingImport? listedBy;
}

// The import that wrote a stored row, and the days it covers.
class ListingImport {
  const ListingImport({required this.pk, required this.periodStart, required this.periodEnd});
  final String pk;
  final DateTime periodStart;
  final DateTime periodEnd;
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
bool _followOneAnother(ListingImport a, DateTime start, DateTime end) {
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
        _followOneAnother(import, start, end);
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
