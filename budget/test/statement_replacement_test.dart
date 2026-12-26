import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/replacement.dart';
import 'package:flutter_test/flutter_test.dart';

// Which rows of its source a statement deletes (docs/features/external-accounts.md §7.3), when it
// overlaps another statement of the source. Data is invented.
void main() {
  ParsedRow row(DateTime day, double amount, String text, {String parser = "statementTable@1"}) =>
      ParsedRow(eventDate: day, amount: amount, lineText: text, parserVersion: parser);

  List<(String, ParsedRow)> referenced(List<ParsedRow> rows) {
    List<String> refs = sourceRefs(ExternalSourceKind.statement, rows, decimals: 2);
    return [for (int i = 0; i < rows.length; i++) (refs[i], rows[i])];
  }

  // The rows of one import as they are stored, with their line text as the key.
  List<StoredSourceRow> storedOf(DateTime start, DateTime end, List<ParsedRow> rows) => [
    for ((String, ParsedRow) entry in referenced(rows))
      StoredSourceRow(
        pk: entry.$2.lineText!,
        sourceRef: entry.$1,
        postingDate: entry.$2.eventDate,
        parserVersion: entry.$2.parserVersion,
        listedBy: ListingImport(pk: "$start", periodStart: start, periodEnd: end),
      ),
  ];

  List<String> deletes(
    List<StoredSourceRow> stored,
    DateTime start,
    DateTime end,
    List<ParsedRow> rows,
  ) => planStatementReplacement(
    stored: stored,
    incoming: referenced(rows),
    periodStart: start,
    periodEnd: end,
  ).deletes;

  List<ParsedRow> october = [
    row(DateTime(2026, 10, 6), -20, "Bakery"),
    row(DateTime(2026, 10, 20), -35, "Pharmacy"),
    row(DateTime(2026, 11, 5), -48, "Bookshop"),
  ];
  List<ParsedRow> november = [
    row(DateTime(2026, 11, 3), -12, "Cafe"),
    row(DateTime(2026, 11, 18), -79.5, "Market"),
    row(DateTime(2026, 12, 4), -6, "Tram"),
  ];

  test('two statements that share a few days and no row keep their rows, in either order', () {
    expect(
      deletes(
        storedOf(DateTime(2026, 11, 3), DateTime(2026, 12, 4), november),
        DateTime(2026, 10, 6),
        DateTime(2026, 11, 5),
        october,
      ),
      isEmpty,
    );
    expect(
      deletes(
        storedOf(DateTime(2026, 10, 6), DateTime(2026, 11, 5), october),
        DateTime(2026, 11, 3),
        DateTime(2026, 12, 4),
        november,
      ),
      isEmpty,
    );
  });

  test('an export that repeats rows of another replaces those it no longer lists', () {
    List<StoredSourceRow> stored = storedOf(DateTime(2026, 10, 6), DateTime(2026, 11, 5), [
      ...october,
      row(DateTime(2026, 11, 4), -15, "Hold"),
    ]);
    expect(
      deletes(stored, DateTime(2026, 11, 3), DateTime(2026, 12, 4), [october.last, ...november]),
      ["Hold"],
    );
  });

  test('a second reading of a statement replaces the first, though its period starts later', () {
    List<StoredSourceRow> stored = storedOf(DateTime(2026, 11, 3), DateTime(2026, 12, 4), november);
    List<ParsedRow> reread = [
      for (ParsedRow r in november) row(r.eventDate, r.amount!, "${r.lineText} Riverside"),
    ];
    expect(deletes(stored, DateTime(2026, 11, 4), DateTime(2026, 12, 5), reread), [
      "Market",
      "Tram",
    ]);
  });

  test('a file of another format replaces the days it covers', () {
    List<StoredSourceRow> stored = storedOf(DateTime(2026, 10, 6), DateTime(2026, 11, 5), october);
    List<ParsedRow> pdf = [
      row(DateTime(2026, 11, 5), -48, "BOOKSHOP SRL 0042", parser: "btDirect@1"),
      row(DateTime(2026, 12, 4), -6, "TRAM TICKET", parser: "btDirect@1"),
    ];
    expect(deletes(stored, DateTime(2026, 11, 4), DateTime(2026, 12, 4), pdf), ["Bookshop"]);
  });

  test('a statement deletes a row whose import is gone', () {
    StoredSourceRow orphan = StoredSourceRow(
      pk: "Cafe",
      sourceRef: "s:2026-11-03|-12.00|cafe#1",
      postingDate: DateTime(2026, 11, 3),
      parserVersion: "statementTable@1",
    );
    expect(deletes([orphan], DateTime(2026, 10, 6), DateTime(2026, 11, 5), october), ["Cafe"]);
  });
}
