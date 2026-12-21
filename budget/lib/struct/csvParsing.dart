import 'package:csv/csv.dart';

// Reads CSV text into rows of cells and finds the header row. The CSV import of Cashcaval transactions
// (widgets/importCSV.dart) and the statement upload (struct/external/statementTableParser.dart)
// both use it. Dates in the cells are read by struct/csvDateFormat.dart.

// Decodes `text` into rows of cells, with `delimiter` between the fields. Pads every row with empty
// cells to the width of the widest row, and drops the rows whose cells are all blank.
List<List<String>> readCsvRows(String text, {String delimiter = ","}) {
  List<List<String>> rows = Csv(
    fieldDelimiter: delimiter,
    autoDetect: false,
    skipEmptyLines: false,
  ).decode(text).map((row) => row.map((field) => field.toString()).toList()).toList();
  int maxColumns = rows.fold(0, (widest, row) => row.length > widest ? row.length : widest);
  return [
    for (List<String> row in rows)
      if (row.any((cell) => cell.trim().isNotEmpty)) row + List.filled(maxColumns - row.length, ""),
  ];
}

// Returns the index of the first row after `afterIndex` with more than three non-empty cells. Rows
// with fewer cells are titles, comments or other notes above the table. Returns null when no row
// has that many cells.
int? findCsvRowWithSeveralCells(List<List<String>> rows, {int? afterIndex}) {
  for (int i = 0; i < rows.length; i++) {
    if (afterIndex != null && i <= afterIndex) continue;
    int nonEmptyCount = rows[i].where((cell) => cell.isNotEmpty).length;
    if (nonEmptyCount > 3) return i;
  }
  return null;
}

// Returns the index of the header row: the first row with more than three non-empty cells, or the
// first row when none has that many.
int csvHeaderRowIndex(List<List<String>> rows) => findCsvRowWithSeveralCells(rows) ?? 0;

// Returns the index of the first entry below the header at `headerIndex`: the next row with more
// than three non-empty cells, or 1 when none follows.
int csvFirstEntryRowIndex(List<List<String>> rows, int headerIndex) =>
    findCsvRowWithSeveralCells(rows, afterIndex: headerIndex) ?? 1;

const List<String> _csvDelimiters = [",", ";", "\t", "|"];

// Returns the delimiter that an Excel "sep=" first line names, or null when `text` has no such
// line. Excel writes "sep=;" as the first line of some exports.
String? csvSeparatorLine(String text) {
  String head = text.startsWith("\ufeff") ? text.substring(1) : text;
  if (head.startsWith("sep=") == false) return null;
  int end = head.indexOf(RegExp(r'\r\n|\r|\n'));
  String delimiter = head.substring(4, end == -1 ? head.length : end);
  return delimiter.isEmpty ? null : delimiter;
}

// Returns the field delimiter of `text`. An Excel "sep=" first line names it. Otherwise each of
// `,` `;` tab and `|` is counted outside quotes on each of the first 50 lines. The delimiter whose
// count repeats on the most lines wins; a tie goes to the higher count, then to the earlier
// candidate. Returns "," when no candidate appears.
String detectCsvDelimiter(String text) {
  String? named = csvSeparatorLine(text);
  if (named != null) return named;

  List<Map<String, int>> lineCounts = [];
  Map<String, int> counts = {for (String delimiter in _csvDelimiters) delimiter: 0};
  bool inQuotes = false;
  for (int i = 0; i < text.length && lineCounts.length < 50; i++) {
    String character = text[i];
    if (character == '"') {
      inQuotes = !inQuotes;
    } else if (inQuotes == false && (character == "\n" || character == "\r")) {
      if (counts.values.any((count) => count > 0)) lineCounts.add(counts);
      counts = {for (String delimiter in _csvDelimiters) delimiter: 0};
    } else if (inQuotes == false && counts.containsKey(character)) {
      counts[character] = counts[character]! + 1;
    }
  }
  if (counts.values.any((count) => count > 0)) lineCounts.add(counts);

  String best = ",";
  int bestLines = 0;
  int bestCount = 0;
  for (String delimiter in _csvDelimiters) {
    Map<int, int> linesPerCount = {};
    for (Map<String, int> line in lineCounts) {
      int count = line[delimiter]!;
      if (count > 0) linesPerCount[count] = (linesPerCount[count] ?? 0) + 1;
    }
    for (MapEntry<int, int> entry in linesPerCount.entries) {
      bool better = entry.value > bestLines || (entry.value == bestLines && entry.key > bestCount);
      if (better) {
        best = delimiter;
        bestLines = entry.value;
        bestCount = entry.key;
      }
    }
  }
  return best;
}
