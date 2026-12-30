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

  group("the references of a statement's rows", () {
    DateTime nov4 = DateTime(2026, 11, 4);
    String base = baseSourceRef(ExternalSourceKind.statement, row(nov4, -3, "Tram"), decimals: 2);
    // Card statements from the 6th to the 5th. Each opens at the balance at which the one before it closed.
    ListingImport statement(int month, {String device = "phone"}) => ListingImport(
          pk: "$month $device",
          periodStart: DateTime(2026, month, 6),
          periodEnd: DateTime(2026, month + 1, 5),
          openingBalance: -100.0 * month,
          closingBalance: -100.0 * (month + 1),
        );
    StoredSourceRow tram(String number, int month, {String device = "phone"}) => StoredSourceRow(
          pk: "$number $month $device",
          sourceRef: "$base#$number",
          postingDate: nov4,
          amount: -3,
          listedBy: statement(month, device: device),
        );
    List<String> numbers(List<StoredSourceRow> stored, int month, int rows) {
      List<ParsedRow> trams = [for (int i = 0; i < rows; i++) row(nov4, -3, "Tram")];
      ListingImport own = statement(month);
      return [
        for (String ref in statementRefs(
          stored: stored,
          rows: trams,
          statement: own,
          beside: statementsBeside(stored: stored, rows: trams, statement: own, decimals: 2),
          decimals: 2,
        ))
          ref.substring(base.length + 1),
      ];
    }

    test("name the stored rows first, then new ones", () {
      expect(numbers([], 10, 2), ["1", "2"]);
      expect(numbers([tram("1", 10)], 10, 2), ["1", "2"]);
      expect(numbers([tram("2", 10), tram("1", 10)], 10, 1), ["1"]);
      // The import with the first one was removed.
      expect(numbers([tram("2", 10)], 10, 3), ["2", "1", "3"]);
    });

    test("tell the rows of two statements that follow one another apart, in either order", () {
      expect(numbers([tram("1", 10)], 11, 2), ["1@2026-12-05", "2@2026-12-05"]);
      expect(numbers([tram("1", 10), tram("1@2026-12-05", 11)], 11, 1), ["1@2026-12-05"]);
      expect(numbers([tram("1", 10), tram("1@2026-12-05", 11)], 10, 1), ["1"]);
      expect(numbers([tram("1", 11)], 10, 1), ["1"]);
      // A statement is missing in between, so nothing says that the payments are others.
      expect(numbers([tram("1", 9)], 11, 1), ["1"]);
    });

    test("become the same after a sync of devices that imported them in other orders", () {
      Map<String, String> separated(List<StoredSourceRow> stored) => {
            for (MapEntry<String, String> ref in separatedStatementRefs(stored, decimals: 2).entries)
              ref.key: ref.value.substring(base.length + 1),
          };
      expect(separated([tram("1", 10), tram("1", 11, device: "laptop")]), {"1 11 laptop": "1@2026-12-05"});
      expect(separated([tram("1", 10), tram("1@2026-12-05", 11), tram("1", 11, device: "laptop")]),
          {"1 11 laptop": "1@2026-12-05"});
      // A plain number beside a marked row of the same statement, without the earlier one.
      expect(separated([tram("1@2026-12-05", 11), tram("1", 11, device: "laptop")]), {"1 11 laptop": "1@2026-12-05"});
      expect(separated([tram("1", 10), tram("1", 10, device: "laptop")]), isEmpty);
      expect(separated([tram("1", 11), tram("2", 11)]), isEmpty);
      expect(separated([tram("1", 9), tram("1", 11)]), isEmpty);
    });
  });
}
