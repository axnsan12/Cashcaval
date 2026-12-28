import 'package:budget/struct/csvDateFormat.dart';
import 'package:budget/struct/csvParsing.dart';
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/xlsxRows.dart';

// Statement tables: CSV files and XLSX sheets with one transaction per row (docs/features/
// external-accounts.md §5.4, §7.1.3). One template kind covers both: a CSV file is a table of text
// cells, and a sheet keeps its date and number cells. The functions here find the header row,
// suggest a column mapping from the header names, and read the rows into ParsedRows.

const String statementTableParserVersion = "statementTable@1";

// The value of StatementTableTemplate.decimalSeparator that reads the separator from the file.
const String statementDecimalAuto = "auto";

// What a column of a statement table holds.
enum StatementColumn {
  // The row's date. When the statement prints a second date, the day the payment was made.
  date,
  // The day the bank posted the payment, when the statement prints it apart from `date`.
  bookingDate,
  // One column with signed amounts.
  amount,
  // Money out, in a column of its own.
  debit,
  // Money in, in a column of its own.
  credit,
  description,
  note,
  // The account's balance after the row.
  balance,
  // The currency of the row's amount.
  currency,
}

// What a mapping lacks before it can read rows.
enum StatementMappingProblem { noDate, noAmount, noDescription }

// How the statement signs its figures. With expensesNegative an expense lowers the balance, as
// Cashcaval counts it. With expensesPositive the statement counts what is owed, the way some card
// statements do: an expense and a debt are positive. The convention applies to a single amount
// column and to the balance column. Debit and credit columns need none: a debit is an expense
// whatever its sign.
enum StatementSignConvention { expensesNegative, expensesPositive }

// Why parseStatementTable read no rows.
enum StatementParseProblem { incompleteMapping, headerNotFound }

// Why parseStatementTable left a row out.
enum StatementRowProblem { noDate, unreadableDate, noAmount, unreadableAmount }

// Which column holds what. Each column of the table holds at most one thing.
class StatementColumns {
  StatementColumns([Map<StatementColumn, int>? indexes]) : indexes = {...?indexes};

  // Reads what `toJson` wrote. Unknown keys and values that are not column indexes are dropped.
  factory StatementColumns.fromJson(Object? json) {
    StatementColumns columns = StatementColumns();
    if (json is! Map) return columns;
    for (StatementColumn column in StatementColumn.values) {
      Object? index = json[column.name];
      if (index is int && index >= 0) columns.indexes[column] = index;
    }
    return columns;
  }

  final Map<StatementColumn, int> indexes;

  int? operator [](StatementColumn column) => indexes[column];

  // Sets the column that holds `column`, or clears it when `index` is null.
  void operator []=(StatementColumn column, int? index) {
    if (index == null) {
      indexes.remove(column);
    } else {
      indexes[column] = index;
    }
  }

  // True when debit and credit columns hold the amounts instead of one amount column.
  bool get usesDebitAndCredit =>
      indexes.containsKey(StatementColumn.amount) == false &&
      (indexes.containsKey(StatementColumn.debit) || indexes.containsKey(StatementColumn.credit));

  // Returns what the mapping still lacks: a date, an amount (one column, or a debit or credit
  // column) and a description.
  List<StatementMappingProblem> get problems => [
    if (indexes.containsKey(StatementColumn.date) == false &&
        indexes.containsKey(StatementColumn.bookingDate) == false)
      StatementMappingProblem.noDate,
    if (indexes.containsKey(StatementColumn.amount) == false && usesDebitAndCredit == false)
      StatementMappingProblem.noAmount,
    if (indexes.containsKey(StatementColumn.description) == false)
      StatementMappingProblem.noDescription,
  ];

  Map<String, int> toJson() => {
    for (StatementColumn column in StatementColumn.values)
      if (indexes.containsKey(column)) column.name: indexes[column]!,
  };
}

// A statement table template: how to read one bank's CSV or XLSX statements. Stored as the
// `definition` JSON of an external_parse_templates row of kind statementTable.
class StatementTableTemplate {
  StatementTableTemplate({
    this.sheet,
    required this.headerRow,
    List<String>? headers,
    StatementColumns? columns,
    this.sign = StatementSignConvention.expensesNegative,
    this.dateFormat = "",
    this.decimalSeparator = statementDecimalAuto,
  }) : headers = headers ?? [],
       columns = columns ?? StatementColumns();

  // Reads what `toJson` wrote. Missing and unknown values fall back to the defaults.
  factory StatementTableTemplate.fromJson(Map<String, Object?> json) {
    Object? headerRow = json["headerRow"];
    Object? headers = json["headers"];
    Object? dateFormat = json["dateFormat"];
    Object? decimalSeparator = json["decimalSeparator"];
    return StatementTableTemplate(
      sheet: json["sheet"] is String ? json["sheet"] as String : null,
      headerRow: headerRow is int && headerRow >= 0 ? headerRow : 0,
      headers: headers is List ? [for (Object? header in headers) header?.toString() ?? ""] : [],
      columns: StatementColumns.fromJson(json["columns"]),
      sign: StatementSignConvention.values.firstWhere(
        (sign) => sign.name == json["sign"],
        orElse: () => StatementSignConvention.expensesNegative,
      ),
      dateFormat: dateFormat is String ? dateFormat : "",
      decimalSeparator: decimalSeparator == "." || decimalSeparator == ","
          ? decimalSeparator as String
          : statementDecimalAuto,
    );
  }

  static const int formatVersion = 1;

  // The sheet the template reads, for a workbook. Null for a CSV file.
  String? sheet;
  // The header row, counted among the table's non-blank rows.
  int headerRow;
  // The header row's cells as text. A later file's header row is found by them.
  List<String> headers;
  StatementColumns columns;
  StatementSignConvention sign;
  // The intl pattern of dates in text cells. Empty: worked out from the column at each upload.
  String dateFormat;
  // "auto", "." or ",". Applies to amounts in text cells.
  String decimalSeparator;

  Map<String, Object?> toJson() => {
    "version": formatVersion,
    if (sheet != null) "sheet": sheet,
    "headerRow": headerRow,
    "headers": headers,
    "columns": columns.toJson(),
    "sign": sign.name,
    "dateFormat": dateFormat,
    "decimalSeparator": decimalSeparator,
  };
}

// The rows of one CSV file or one sheet of a workbook, without blank rows and each as wide as the
// widest.
class StatementTable {
  StatementTable({this.sheet, required List<List<SheetCell>> rows}) : rows = _tableRows(rows);

  // The sheet's name in a workbook. Null for a CSV file.
  final String? sheet;
  final List<List<SheetCell>> rows;

  // Returns the cell at `row` and `column`, or an empty cell outside the table.
  SheetCell cell(int row, int? column) {
    if (column == null || row < 0 || row >= rows.length) return const SheetCell.empty();
    List<SheetCell> cells = rows[row];
    return column < cells.length ? cells[column] : const SheetCell.empty();
  }
}

List<List<SheetCell>> _tableRows(List<List<SheetCell>> rows) {
  List<List<SheetCell>> kept = [
    for (List<SheetCell> row in rows)
      if (row.any((cell) => cell.isBlank == false)) row,
  ];
  int width = kept.fold(0, (widest, row) => row.length > widest ? row.length : widest);
  return [
    for (List<SheetCell> row in kept)
      row.length == width
          ? row
          : [...row, ...List.filled(width - row.length, const SheetCell.empty())],
  ];
}

// Reads a CSV statement. The delimiter comes from an Excel "sep=" first line or from the counts of
// the candidates (detectCsvDelimiter).
StatementTable statementTableFromCsv(String text) {
  String delimiter = detectCsvDelimiter(text);
  if (csvSeparatorLine(text) != null) {
    int end = text.indexOf(RegExp(r'\r\n|\r|\n'));
    text = end == -1 ? "" : text.substring(end).replaceFirst(RegExp(r'^(\r\n|\r|\n)'), "");
  }
  return StatementTable(
    rows: [
      for (List<String> row in readCsvRows(text, delimiter: delimiter))
        [for (String cell in row) SheetCell.text(cell)],
    ],
  );
}

// Reads every sheet of an XLSX statement, in the workbook's order. Throws the XlsxReadException of
// readXlsxSheets for a password-protected workbook, an .xls file or a file it can't read.
List<StatementTable> statementTablesFromXlsx(List<int> bytes) => [
  for (XlsxSheet sheet in readXlsxSheets(bytes))
    StatementTable(sheet: sheet.name, rows: sheet.rows),
];

// Header names

const Map<String, String> _foldedLetters = {
  "ă": "a", "â": "a", "á": "a", "à": "a", "ä": "a", "å": "a", "ã": "a", //
  "î": "i", "í": "i", "ì": "i", "ï": "i", //
  "ș": "s", "ş": "s", "ś": "s", "š": "s", //
  "ț": "t", "ţ": "t", //
  "é": "e", "è": "e", "ê": "e", "ë": "e", //
  "ó": "o", "ò": "o", "ô": "o", "ö": "o", "õ": "o", //
  "ú": "u", "ù": "u", "û": "u", "ü": "u", //
  "ç": "c", "ñ": "n", "ß": "ss",
};

// Returns `header` in lower case without accents, with every run of other characters than letters
// and digits turned into one space. "Auftraggeber/Empfänger" becomes "auftraggeber empfanger".
String normalizeStatementHeader(String header) {
  StringBuffer folded = StringBuffer();
  for (String character in header.toLowerCase().split("")) {
    folded.write(_foldedLetters[character] ?? character);
  }
  return folded.toString().replaceAll(RegExp(r'[^a-z0-9]+'), " ").trim();
}

// Header names in English, Romanian and German, normalized, the likeliest first. "Valuta" is the
// currency in Romanian and the value date in German: the values in the column decide. Value dates
// map to nothing.
const Map<StatementColumn, List<String>> statementHeaderNames = {
  StatementColumn.date: [
    "transaction date", "date", "trans date", "purchase date", "operation date", "date operation",
    "data tranzactiei", "data tranzactie", "data operatiei", "data operatie", "data", //
    "transaktionsdatum", "umsatzdatum", "belegdatum", "kaufdatum", "datum",
  ],
  StatementColumn.bookingDate: [
    "booking date", "posting date", "posted date", "post date", "entry date", "settlement date",
    "data inregistrarii", "data inregistrare", "data contabila", "data contabilizarii",
    "data decontarii", "data procesarii", //
    "buchungstag", "buchungsdatum", "buchung",
  ],
  StatementColumn.amount: [
    "amount", "transaction amount", //
    "suma", "suma tranzactiei", "valoare", //
    "betrag", "umsatz",
  ],
  StatementColumn.debit: [
    "debit", "debits", "debit amount", "withdrawal", "withdrawals", "paid out", "money out", "out",
    "outflow", //
    "suma debit", "debitare", "plati", //
    "soll", "belastung", "ausgang", "ausgaben",
  ],
  StatementColumn.credit: [
    "credit", "credits", "credit amount", "deposit", "deposits", "paid in", "money in", "in",
    "inflow", //
    "suma credit", "creditare", "incasari", //
    "haben", "gutschrift", "eingang", "einnahmen",
  ],
  StatementColumn.description: [
    "description", "details", "transaction details", "narrative", "payee", "merchant",
    "counterparty", "beneficiary", "particulars", "name", //
    "descriere", "detalii", "detalii tranzactie", "explicatii", "explicatie", "beneficiar", //
    "beschreibung", "auftraggeber empfanger", "beguenstigter zahlungspflichtiger",
    "name zahlungsbeteiligter", "zahlungsempfanger", "empfanger", "buchungstext", "text",
  ],
  StatementColumn.note: [
    "note", "notes", "memo", "reference", "remarks", "comment", //
    "nota", "observatii", "referinta", "mentiuni", //
    "verwendungszweck", "mitteilung",
  ],
  StatementColumn.balance: [
    "balance", "running balance", "balance after", //
    "sold", "sold final", "sold curent", //
    "saldo", "kontostand", "neuer saldo",
  ],
  StatementColumn.currency: [
    "currency", "ccy", "curr", //
    "moneda", "valuta", //
    "wahrung", "waehrung",
  ],
};

// How well `header` names `column`: 2 for a known name, 1 when it starts with a known name and a
// word follows ("Amount EUR"), 0 otherwise. `rank` gets the matching name's position in the list.
int _headerMatch(StatementColumn column, String normalized, void Function(int rank) rank) {
  List<String> names = statementHeaderNames[column]!;
  int exact = names.indexOf(normalized);
  if (exact != -1) {
    rank(exact);
    return 2;
  }
  for (int i = 0; i < names.length; i++) {
    if (normalized.startsWith("${names[i]} ")) {
      rank(i);
      return 1;
    }
  }
  return 0;
}

// Returns how many kinds of column the text cells of `row` name.
int _headerScore(List<SheetCell> row) {
  Set<StatementColumn> named = {};
  for (SheetCell cell in row) {
    if (cell.kind != SheetCellKind.text) continue;
    String normalized = normalizeStatementHeader(cell.text);
    if (normalized.isEmpty) continue;
    for (StatementColumn column in StatementColumn.values) {
      if (_headerMatch(column, normalized, (_) {}) > 0) named.add(column);
    }
  }
  return named.length;
}

// Returns the index of the header row among `rows`. A title block can sit above it. The header row
// is the row among the first 30 that names the most kinds of column, at least two; the earliest
// wins a tie. Without one, it is the first row with more than three non-empty cells (the CSV
// import's rule), else the first row with two, else the first row.
int detectStatementHeaderRow(List<List<SheetCell>> rows) {
  int best = -1;
  int bestScore = 1;
  for (int i = 0; i < rows.length && i < 30; i++) {
    int score = _headerScore(rows[i]);
    if (score > bestScore) {
      best = i;
      bestScore = score;
    }
  }
  if (best != -1) return best;
  int? several = findCsvRowWithSeveralCells([
    for (List<SheetCell> row in rows) [for (SheetCell cell in row) cell.text.trim()],
  ]);
  if (several != null) return several;
  int two = rows.indexWhere((row) => row.where((cell) => cell.isBlank == false).length >= 2);
  return two == -1 ? 0 : two;
}

// Reading cells

// Returns the sign and the digits of an amount: `text` without currency codes and symbols, signs,
// brackets, spaces and apostrophes. "DR" after or before the number makes it negative. Returns null
// when what remains is not digits with `.` and `,`.
(bool, String)? _amountCore(String text) {
  String rest = text
      .replaceAll(RegExp('[\u00A0\u2007\u2009\u202F]'), " ")
      .replaceAll(RegExp('[\u2212\u2013]'), "-")
      .trim();
  bool negative = false;
  RegExp prefixToken = RegExp(r'^[^\d\s+\-().,]+');
  RegExp suffixToken = RegExp(r'[^\d\s+\-().,]+$');
  while (rest.isNotEmpty) {
    if (rest.startsWith("-")) {
      negative = true;
      rest = rest.substring(1).trimLeft();
    } else if (rest.startsWith("+")) {
      rest = rest.substring(1).trimLeft();
    } else if (rest.startsWith("(") && rest.endsWith(")")) {
      negative = true;
      rest = rest.substring(1, rest.length - 1).trim();
    } else if (prefixToken.firstMatch(rest) case RegExpMatch token) {
      if (token[0]!.toUpperCase() == "DR") negative = true;
      rest = rest.substring(token.end).trimLeft();
    } else if (rest.endsWith("-")) {
      negative = true;
      rest = rest.substring(0, rest.length - 1).trimRight();
    } else if (rest.endsWith("+")) {
      rest = rest.substring(0, rest.length - 1).trimRight();
    } else if (suffixToken.firstMatch(rest) case RegExpMatch token) {
      if (token[0]!.toUpperCase() == "DR") negative = true;
      rest = rest.substring(0, token.start).trimRight();
    } else {
      break;
    }
  }
  String core = rest.replaceAll(RegExp(r"[\s'’]"), "");
  if (RegExp(r'^(\d[\d.,]*\d|\d|[.,]\d+)$').hasMatch(core) == false) return null;
  return (negative, core);
}

// Returns the decimal separator of `core` by the "auto" rule: the last `.` or `,` followed by
// exactly two digits. Without one: with both characters the later one; one character that appears
// once is a decimal separator, unless three digits follow it and a non-zero number precedes it
// ("1.234"); otherwise there is none and every `.` and `,` groups digits.
String? _autoDecimalSeparator(String core) {
  RegExpMatch? twoDigits = RegExp(r'[.,]\d{2}$').firstMatch(core);
  if (twoDigits != null) return core[twoDigits.start];
  int lastDot = core.lastIndexOf(".");
  int lastComma = core.lastIndexOf(",");
  if (lastDot == -1 && lastComma == -1) return null;
  if (lastDot != -1 && lastComma != -1) return lastDot > lastComma ? "." : ",";
  String separator = lastDot != -1 ? "." : ",";
  int position = lastDot != -1 ? lastDot : lastComma;
  if (core.indexOf(separator) != position) return null;
  String whole = core.substring(0, position);
  bool groupsThousands = core.length - position - 1 == 3 && whole.isNotEmpty && whole != "0";
  return groupsThousands ? null : separator;
}

// Returns whether the grouping characters of `whole`, the digits before the decimal separator,
// split it the way thousands are grouped: one to three digits, then groups of two or three, the
// last of three. A date such as 03.11.2026 fails.
bool _groupsDigits(String whole) {
  List<String> groups = whole.split(RegExp(r'[.,]'));
  if (groups.length == 1) return true;
  if (groups.first.isEmpty || groups.first.length > 3 || groups.last.length != 3) return false;
  return groups.skip(1).every((group) => group.length == 2 || group.length == 3);
}

// Returns the amount that `text` holds, or null when it holds none. Reads 1.234,56, 1,234.56,
// 1234,56, 1 234,56 and 1'234.56; a leading or trailing sign, brackets or "DR" for a negative
// amount; and a currency code or symbol before or after the number. With "auto", the decimal
// separator is the last `.` or `,` followed by exactly two digits. With "." or ",", the other
// character groups digits.
double? parseStatementAmount(String text, {String decimalSeparator = statementDecimalAuto}) {
  (bool, String)? parts = _amountCore(text);
  if (parts == null) return null;
  var (negative, core) = parts;
  String? separator = decimalSeparator == "." || decimalSeparator == ","
      ? decimalSeparator
      : _autoDecimalSeparator(core);
  int decimalAt = separator == null ? -1 : core.lastIndexOf(separator);
  if (separator != null && core.indexOf(separator) != decimalAt) return null;
  String whole = decimalAt == -1 ? core : core.substring(0, decimalAt);
  String fraction = decimalAt == -1 ? "" : core.substring(decimalAt + 1);
  if (_groupsDigits(whole) == false || fraction.contains(RegExp(r'[.,]'))) return null;
  core = whole.replaceAll(RegExp(r'[.,]'), "") + (fraction.isEmpty ? "" : ".$fraction");
  double? value = double.tryParse(core);
  if (value == null) return null;
  return negative ? -value : value;
}

// Returns the decimal separator that most of `values` show by the "auto" rule: "." or ",", or null
// when none shows one or the two tie. Reading a whole file's amounts with one separator keeps a
// value such as 1.204 right in a file of 1.204,50s.
String? detectDecimalSeparator(Iterable<String> values) {
  int dots = 0;
  int commas = 0;
  for (String value in values) {
    String? core = _amountCore(value)?.$2;
    if (core == null) continue;
    RegExpMatch? twoDigits = RegExp(r'[.,]\d{2}$').firstMatch(core);
    if (twoDigits == null) continue;
    if (core[twoDigits.start] == ".") {
      dots++;
    } else {
      commas++;
    }
  }
  if (dots == commas) return null;
  return dots > commas ? "." : ",";
}

// Returns the amount in `cell`: a number cell's value, or the amount in a text cell read with
// `decimalSeparator`. Returns null for a date cell and for text without an amount.
double? readStatementAmount(SheetCell cell, {String decimalSeparator = statementDecimalAuto}) =>
    switch (cell.kind) {
      SheetCellKind.number => cell.number,
      SheetCellKind.text => parseStatementAmount(cell.text, decimalSeparator: decimalSeparator),
      _ => null,
    };

// Returns the date in `cell`. A date cell gives its value. A number cell is an Excel serial date,
// or a yyyyMMdd date when it has eight digits. A text cell is read with `dateFormat`, or, when that
// is empty, as ISO 8601, with `guess` and then with the common formats.
DateTime? readStatementDate(
  SheetCell cell, {
  String dateFormat = "",
  CsvDateFormatGuess? guess,
  String? locale,
  DateWords? words,
}) {
  switch (cell.kind) {
    case SheetCellKind.date:
      return cell.date;
    case SheetCellKind.number:
      double value = cell.number!;
      if (value >= 10000000 && value <= 99991231 && value == value.truncateToDouble()) {
        int digits = value.toInt();
        int year = digits ~/ 10000, month = digits ~/ 100 % 100, day = digits % 100;
        DateTime date = DateTime(year, month, day);
        bool valid = date.year == year && date.month == month && date.day == day;
        return valid ? date : null;
      }
      if (value >= 1 && value <= excelLastSerial) return excelSerialDate(value);
      return null;
    case SheetCellKind.text:
      if (cell.isBlank) return null;
      if (dateFormat.trim().isNotEmpty) {
        return parseCsvDateWithPattern(dateFormat.trim(), cell.text, locale: locale, words: words);
      }
      return parseCsvDate(cell.text, guess: guess, locale: locale, words: words);
    case SheetCellKind.empty:
      return null;
  }
}

// Returns the date pattern of the text cells of `column` below `headerRow`, worked out as the CSV
// import does (guessCsvDateFormat). Returns null when the column holds no text dates.
CsvDateFormatGuess? guessStatementDateFormat(
  StatementTable table,
  int headerRow,
  int? column, {
  bool preferDayFirst = true,
  String? locale,
  DateWords? words,
}) {
  if (column == null) return null;
  List<String> texts = [
    for (int row = headerRow + 1; row < table.rows.length; row++)
      if (table.cell(row, column).kind == SheetCellKind.text) table.cell(row, column).text,
  ];
  if (texts.isEmpty) return null;
  return guessCsvDateFormat(texts, preferDayFirst: preferDayFirst, locale: locale, words: words);
}

// Suggesting a mapping

List<SheetCell> _samples(StatementTable table, int headerRow, int column) => [
  for (int row = headerRow + 1; row < table.rows.length && row <= headerRow + 30; row++)
    if (table.cell(row, column).isBlank == false) table.cell(row, column),
];

// Returns whether at least half of `samples` pass `test`. A column without values passes.
bool _mostly(List<SheetCell> samples, bool Function(SheetCell cell) test) =>
    samples.where(test).length * 2 >= samples.length;

bool _holdsDates(StatementTable table, int headerRow, int column, String? locale, DateWords? words) {
  List<SheetCell> samples = _samples(table, headerRow, column);
  if (samples.isEmpty) return false;
  CsvDateFormatGuess? guess = guessStatementDateFormat(table, headerRow, column, locale: locale, words: words);
  return _mostly(samples, (cell) {
    if (cell.kind == SheetCellKind.number) {
      // Serials from 1950 to 2100, or yyyyMMdd.
      double value = cell.number!;
      return (value >= 18264 && value <= 73051) || readStatementDate(cell) != null;
    }
    return readStatementDate(cell, guess: guess, locale: locale, words: words) != null;
  });
}

bool _holdsAmounts(StatementTable table, int headerRow, int column) =>
    _mostly(_samples(table, headerRow, column), (cell) => readStatementAmount(cell) != null);

bool _holdsCurrencies(StatementTable table, int headerRow, int column) {
  List<SheetCell> samples = _samples(table, headerRow, column);
  return samples.isNotEmpty &&
      _mostly(samples, (cell) => RegExp(r'^([A-Za-z]{3}|[€$£¥₽₺₴₹])$').hasMatch(cell.text.trim()));
}

// Returns the columns that the header names at `headerRow` suggest, checked against the values
// below: a date column must hold dates, an amount column amounts and a currency column codes. A
// known name beats one that only starts the header; then the likelier name, then the leftmost
// column. One amount column wins over debit and credit columns, unless both of those have known
// names and the amount column's name only starts with one. When only a booking date is found, it
// becomes the date.
StatementColumns suggestStatementColumns(
  StatementTable table,
  int headerRow, {
  String? locale,
  DateWords? words,
}) {
  List<(int, StatementColumn, int, int)> candidates = [];
  if (headerRow >= 0 && headerRow < table.rows.length) {
    List<SheetCell> header = table.rows[headerRow];
    for (int index = 0; index < header.length; index++) {
      if (header[index].kind != SheetCellKind.text) continue;
      String normalized = normalizeStatementHeader(header[index].text);
      if (normalized.isEmpty) continue;
      for (StatementColumn column in StatementColumn.values) {
        int rank = 0;
        int score = _headerMatch(column, normalized, (value) => rank = value);
        if (score == 0) continue;
        bool fits = switch (column) {
          StatementColumn.date ||
          StatementColumn.bookingDate => _holdsDates(table, headerRow, index, locale, words),
          StatementColumn.amount ||
          StatementColumn.debit ||
          StatementColumn.credit ||
          StatementColumn.balance => _holdsAmounts(table, headerRow, index),
          StatementColumn.currency => _holdsCurrencies(table, headerRow, index),
          StatementColumn.description || StatementColumn.note => true,
        };
        if (fits) candidates.add((score, column, rank, index));
      }
    }
  }
  candidates.sort((a, b) {
    if (a.$1 != b.$1) return b.$1.compareTo(a.$1);
    if (a.$3 != b.$3) return a.$3.compareTo(b.$3);
    if (a.$4 != b.$4) return a.$4.compareTo(b.$4);
    return a.$2.index.compareTo(b.$2.index);
  });

  StatementColumns columns = StatementColumns();
  Map<StatementColumn, int> scores = {};
  Set<int> taken = {};
  for (var (score, column, _, index) in candidates) {
    if (columns[column] != null || taken.contains(index)) continue;
    columns[column] = index;
    scores[column] = score;
    taken.add(index);
  }
  if (scores[StatementColumn.amount] == 1 &&
      scores[StatementColumn.debit] == 2 &&
      scores[StatementColumn.credit] == 2) {
    columns[StatementColumn.amount] = null;
  }
  if (columns[StatementColumn.amount] != null) {
    columns[StatementColumn.debit] = null;
    columns[StatementColumn.credit] = null;
  }
  if (columns[StatementColumn.date] == null) {
    columns[StatementColumn.date] = columns[StatementColumn.bookingDate];
    columns[StatementColumn.bookingDate] = null;
  }
  return columns;
}

// Returns a template for `table`: its header row, the suggested columns and the date pattern worked
// out from the date column. The user checks it on the column mapping screen (EA-11).
StatementTableTemplate suggestStatementTemplate(
  StatementTable table, {
  bool preferDayFirst = true,
  String? locale,
  DateWords? words,
}) {
  int headerRow = detectStatementHeaderRow(table.rows);
  StatementColumns columns = suggestStatementColumns(table, headerRow, locale: locale, words: words);
  CsvDateFormatGuess? guess = guessStatementDateFormat(
    table,
    headerRow,
    columns[StatementColumn.date],
    preferDayFirst: preferDayFirst,
    locale: locale,
    words: words,
  );
  return StatementTableTemplate(
    sheet: table.sheet,
    headerRow: headerRow,
    headers: headerRow < table.rows.length
        ? [for (SheetCell cell in table.rows[headerRow]) cell.text]
        : [],
    columns: columns,
    dateFormat: guess?.pattern ?? "",
  );
}

// Returns the index of the table in `tables` that the statement is in. With a template: the sheet
// it names when its header row is there, else the first table that holds that header row.
// Otherwise, or when none does: the table whose header row names the most kinds of column, then the
// one with the most rows. Returns 0 when `tables` is empty.
int suggestStatementTable(List<StatementTable> tables, {StatementTableTemplate? template}) {
  if (template != null) {
    int named = tables.indexWhere(
      (table) => table.sheet == template.sheet && findTemplateHeaderRow(table, template) != null,
    );
    if (named != -1) return named;
    int holding = tables.indexWhere((table) => findTemplateHeaderRow(table, template) != null);
    if (holding != -1) return holding;
  }
  int best = 0;
  (int, int)? bestScore;
  for (int i = 0; i < tables.length; i++) {
    List<List<SheetCell>> rows = tables[i].rows;
    int score = rows.isEmpty ? 0 : _headerScore(rows[detectStatementHeaderRow(rows)]);
    if (bestScore == null ||
        score > bestScore.$1 ||
        (score == bestScore.$1 && rows.length > bestScore.$2)) {
      best = i;
      bestScore = (score, rows.length);
    }
  }
  return best;
}

// Returns the index of `template`'s header row in `table`: the row at `template.headerRow` when its
// mapped columns carry the template's header names, else the first row that does. Title blocks that
// grow or shrink between statements move the header row. Without saved header names, returns
// `template.headerRow`. Returns null when no row carries them.
int? findTemplateHeaderRow(StatementTable table, StatementTableTemplate template) {
  if (template.headers.isEmpty) {
    return template.headerRow < table.rows.length ? template.headerRow : null;
  }
  List<int> mapped = [
    for (int index in template.columns.indexes.values.toSet())
      if (index < template.headers.length && template.headers[index].trim().isNotEmpty) index,
  ];
  if (mapped.isEmpty) return template.headerRow < table.rows.length ? template.headerRow : null;
  bool holdsHeaders(int row) => mapped.every(
    (index) =>
        normalizeStatementHeader(table.cell(row, index).text) ==
        normalizeStatementHeader(template.headers[index]),
  );
  if (template.headerRow < table.rows.length && holdsHeaders(template.headerRow)) {
    return template.headerRow;
  }
  for (int row = 0; row < table.rows.length; row++) {
    if (holdsHeaders(row)) return row;
  }
  return null;
}

// Parsing rows

// A row that parseStatementTable left out: its index in StatementTable.rows and why.
class StatementRowIssue {
  const StatementRowIssue(this.row, this.problem);

  final int row;
  final StatementRowProblem problem;
}

class StatementParseResult {
  StatementParseResult({
    this.rows = const [],
    this.issues = const [],
    this.headerRow,
    this.problem,
    this.decimalSeparator,
    this.dateGuess,
  });

  // The transactions, in the table's order.
  final List<ParsedRow> rows;
  final List<StatementRowIssue> issues;
  // The header row the template matched. Null when it matched none.
  final int? headerRow;
  // Why no row was read, when none was.
  final StatementParseProblem? problem;
  // The decimal separator of amounts in text cells: the template's, or the one the file showed for
  // "auto". Null when each value showed its own.
  final String? decimalSeparator;
  // The pattern worked out for text dates in the date column, when the template has none.
  final CsvDateFormatGuess? dateGuess;
}

String _cellText(SheetCell cell) => cell.text.replaceAll(RegExp(r'\s+'), " ").trim();

// Reads the transactions of `table` with `template`. Rows whose date and amount cells are all blank
// are passed over; rows without a readable date or amount become issues. With one date column, that
// date is the posting date: it is the row's event date and booking date, and eventDateFromBooking
// is set (§7.1.1). With a date and a booking date column, the date is the event date. With
// `accountCurrency`, a row in another currency keeps its amount as the original amount only.
// `preferDayFirst` and `locale` read text dates when the template has no date format, and `words` are the month
// names that a date can have.
StatementParseResult parseStatementTable(
  StatementTable table,
  StatementTableTemplate template, {
  String? accountCurrency,
  bool preferDayFirst = true,
  String? locale,
  DateWords? words,
}) {
  StatementColumns columns = template.columns;
  if (columns.problems.isNotEmpty) {
    return StatementParseResult(problem: StatementParseProblem.incompleteMapping);
  }
  int? headerRow = findTemplateHeaderRow(table, template);
  if (headerRow == null) {
    return StatementParseResult(problem: StatementParseProblem.headerNotFound);
  }

  int? dateColumn = columns[StatementColumn.date] ?? columns[StatementColumn.bookingDate];
  int? bookingColumn = columns[StatementColumn.date] == null
      ? null
      : columns[StatementColumn.bookingDate];
  bool debitAndCredit = columns.usesDebitAndCredit;
  List<int?> amountColumns = debitAndCredit
      ? [columns[StatementColumn.debit], columns[StatementColumn.credit]]
      : [columns[StatementColumn.amount]];

  String? separator = template.decimalSeparator;
  if (separator != "." && separator != ",") {
    separator = detectDecimalSeparator([
      for (int row = headerRow + 1; row < table.rows.length; row++)
        for (int? column in [...amountColumns, columns[StatementColumn.balance]])
          if (table.cell(row, column).kind == SheetCellKind.text) table.cell(row, column).text,
    ]);
  }
  String amountSeparator = separator ?? statementDecimalAuto;

  CsvDateFormatGuess? guess(int? column) => template.dateFormat.trim().isNotEmpty
      ? null
      : guessStatementDateFormat(
          table,
          headerRow,
          column,
          preferDayFirst: preferDayFirst,
          locale: locale,
          words: words,
        );
  CsvDateFormatGuess? dateGuess = guess(dateColumn);
  CsvDateFormatGuess? bookingGuess = guess(bookingColumn);
  double sign = template.sign == StatementSignConvention.expensesPositive ? -1 : 1;
  List<String> headers = [for (SheetCell cell in table.rows[headerRow]) cell.text];

  List<ParsedRow> rows = [];
  List<StatementRowIssue> issues = [];
  for (int row = headerRow + 1; row < table.rows.length; row++) {
    SheetCell dateCell = table.cell(row, dateColumn);
    SheetCell bookingCell = table.cell(row, bookingColumn);
    List<SheetCell> amountCells = [for (int? column in amountColumns) table.cell(row, column)];
    if (dateCell.isBlank && bookingCell.isBlank && amountCells.every((cell) => cell.isBlank)) {
      continue;
    }

    DateTime? date = readStatementDate(
      dateCell,
      dateFormat: template.dateFormat,
      guess: dateGuess,
      locale: locale,
      words: words,
    );
    DateTime? booking = readStatementDate(
      bookingCell,
      dateFormat: template.dateFormat,
      guess: bookingGuess,
      locale: locale,
      words: words,
    );
    if (dateCell.isBlank && bookingCell.isBlank) {
      issues.add(StatementRowIssue(row, StatementRowProblem.noDate));
      continue;
    }
    if ((dateCell.isBlank == false && date == null) ||
        (bookingCell.isBlank == false && booking == null)) {
      issues.add(StatementRowIssue(row, StatementRowProblem.unreadableDate));
      continue;
    }

    if (amountCells.every((cell) => cell.isBlank)) {
      issues.add(StatementRowIssue(row, StatementRowProblem.noAmount));
      continue;
    }
    List<double?> values = [
      for (SheetCell cell in amountCells)
        cell.isBlank ? 0 : readStatementAmount(cell, decimalSeparator: amountSeparator),
    ];
    if (values.contains(null)) {
      issues.add(StatementRowIssue(row, StatementRowProblem.unreadableAmount));
      continue;
    }
    double amount = debitAndCredit ? values[1]!.abs() - values[0]!.abs() : values[0]! * sign;

    SheetCell balanceCell = table.cell(row, columns[StatementColumn.balance]);
    double? balance = readStatementAmount(balanceCell, decimalSeparator: amountSeparator);
    String currency = _cellText(table.cell(row, columns[StatementColumn.currency])).toUpperCase();
    bool foreign =
        accountCurrency != null &&
        currency.isNotEmpty &&
        currency != accountCurrency.trim().toUpperCase();
    String description = _cellText(table.cell(row, columns[StatementColumn.description]));
    String note = _cellText(table.cell(row, columns[StatementColumn.note]));

    // With a date column and a booking date column, a blank date leaves only the booking date.
    DateTime eventDate = date ?? booking!;
    bool fromBooking = bookingColumn == null || date == null;
    rows.add(
      ParsedRow(
        eventDate: eventDate,
        eventTimeKnown: eventDate.hour != 0 || eventDate.minute != 0 || eventDate.second != 0,
        eventDateFromBooking: fromBooking,
        bookingDate: bookingColumn == null ? date : booking,
        amount: foreign ? null : amount,
        originalAmount: foreign ? amount : null,
        originalCurrency: foreign ? currency : null,
        counterparty: description.isEmpty ? null : description,
        note: note.isEmpty ? null : note,
        balanceAfter: balance == null ? null : balance * sign,
        lineText: [description, note].where((text) => text.isNotEmpty).join(" "),
        raw: {
          if (table.sheet != null) "sheet": table.sheet,
          "row": row,
          "headers": headers,
          "cells": [for (SheetCell cell in table.rows[row]) cell.toJson()],
        },
        parserVersion: statementTableParserVersion,
      ),
    );
  }
  return StatementParseResult(
    rows: rows,
    issues: issues,
    headerRow: headerRow,
    decimalSeparator: separator,
    dateGuess: dateGuess,
  );
}
