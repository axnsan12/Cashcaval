import 'package:excel_plus/excel_plus.dart' as xl;

// Reads the sheets of an .xlsx workbook into rows of typed cells, for the statement upload
// (docs/features/external-accounts.md §5.4). Date and number cells keep their values, so a
// statement's date format and decimal separator apply only to cells that hold text.

// What a cell holds.
enum SheetCellKind { empty, text, number, date }

// One cell of a statement table, typed as the file stores it. A CSV file gives text cells only.
class SheetCell {
  const SheetCell.empty() : kind = SheetCellKind.empty, text = "", number = null, date = null;

  const SheetCell.text(this.text) : kind = SheetCellKind.text, number = null, date = null;

  SheetCell.number(double this.number)
    : kind = SheetCellKind.number,
      text = _numberText(number),
      date = null;

  SheetCell.date(DateTime this.date)
    : kind = SheetCellKind.date,
      text = _dateText(date),
      number = null;

  // Reads a cell that `toJson` wrote.
  factory SheetCell.fromJson(Object? json) {
    if (json is String) return SheetCell.text(json);
    if (json is num) return SheetCell.number(json.toDouble());
    if (json is Map && json["date"] is String) {
      DateTime? date = DateTime.tryParse(json["date"] as String);
      if (date != null) return SheetCell.date(date);
    }
    return const SheetCell.empty();
  }

  final SheetCellKind kind;
  // The cell as text: the text itself, a number without a trailing ".0", or a date as yyyy-MM-dd
  // with the time when it has one.
  final String text;
  final double? number;
  final DateTime? date;

  bool get isBlank => text.trim().isEmpty;

  // Returns the cell for a row's raw JSON: text as a string, a number as a number, a date as
  // {"date": ISO 8601}, and an empty cell as null.
  Object? toJson() => switch (kind) {
    SheetCellKind.empty => null,
    SheetCellKind.text => text,
    SheetCellKind.number => number,
    SheetCellKind.date => {"date": date!.toIso8601String()},
  };

  @override
  String toString() => text;
}

String _numberText(double value) {
  if (value == value.truncateToDouble() && value.abs() < 1e15) return value.toInt().toString();
  return value.toString();
}

String _twoDigits(int value) => value.toString().padLeft(2, "0");

String _dateText(DateTime date) {
  String day =
      "${date.year.toString().padLeft(4, "0")}-${_twoDigits(date.month)}-"
      "${_twoDigits(date.day)}";
  if (date.hour == 0 && date.minute == 0 && date.second == 0) return day;
  return "$day ${_twoDigits(date.hour)}:${_twoDigits(date.minute)}:${_twoDigits(date.second)}";
}

// One sheet of a workbook. `rows` holds every row of the sheet's used range, blank ones included,
// each as wide as the widest.
class XlsxSheet {
  const XlsxSheet({required this.name, required this.rows});

  final String name;
  final List<List<SheetCell>> rows;
}

// Why a workbook can't be read. The upload shows a message for each type (§5.9).
sealed class XlsxReadException implements Exception {
  const XlsxReadException();
}

// The workbook has a password. Excel encrypts the whole file, so nothing in it can be read.
final class XlsxEncryptedException extends XlsxReadException {
  const XlsxEncryptedException();

  @override
  String toString() => "XlsxEncryptedException: the workbook is password-protected";
}

// The file is an old binary .xls workbook.
final class XlsxLegacyFormatException extends XlsxReadException {
  const XlsxLegacyFormatException();

  @override
  String toString() => "XlsxLegacyFormatException: the file is an .xls workbook";
}

// The file is not a workbook, or it is damaged.
final class XlsxUnreadableException extends XlsxReadException {
  const XlsxUnreadableException([this.cause]);

  final Object? cause;

  @override
  String toString() => "XlsxUnreadableException: $cause";
}

const List<int> _compoundFileSignature = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];

// Returns whether `bytes` start like an OLE compound file. Excel stores a password-protected
// workbook and an old .xls workbook in one.
bool isCompoundFile(List<int> bytes) {
  if (bytes.length < _compoundFileSignature.length) return false;
  for (int i = 0; i < _compoundFileSignature.length; i++) {
    if (bytes[i] != _compoundFileSignature[i]) return false;
  }
  return true;
}

// Returns whether the compound file `bytes` has a directory entry called `name`. Directory entries
// store their names in UTF-16LE with a two-byte terminator, so the search looks for that sequence.
bool _compoundFileHasEntry(List<int> bytes, String name) {
  List<int> pattern = [
    for (int unit in name.codeUnits) ...[unit & 0xFF, unit >> 8],
    0,
    0,
  ];
  outer:
  for (int start = 0; start + pattern.length <= bytes.length; start++) {
    for (int i = 0; i < pattern.length; i++) {
      if (bytes[start + i] != pattern[i]) continue outer;
    }
    return true;
  }
  return false;
}

// Throws the reason a compound file can't be read: an encrypted workbook holds an "EncryptionInfo"
// stream, an .xls workbook a "Workbook" or "Book" stream.
Never _refuseCompoundFile(List<int> bytes) {
  if (_compoundFileHasEntry(bytes, "EncryptionInfo") ||
      _compoundFileHasEntry(bytes, "EncryptedPackage")) {
    throw const XlsxEncryptedException();
  }
  if (_compoundFileHasEntry(bytes, "Workbook") || _compoundFileHasEntry(bytes, "Book")) {
    throw const XlsxLegacyFormatException();
  }
  throw const XlsxUnreadableException("a compound file that is not a workbook");
}

// Returns the sheets of the .xlsx workbook in `bytes`, in the workbook's order. Throws
// XlsxEncryptedException for a password-protected workbook, XlsxLegacyFormatException for an .xls
// file and XlsxUnreadableException for anything else it can't read.
List<XlsxSheet> readXlsxSheets(List<int> bytes) {
  if (isCompoundFile(bytes)) _refuseCompoundFile(bytes);
  try {
    xl.Excel workbook = xl.Excel.decodeBytes(bytes);
    Map<String, xl.Sheet> sheets = workbook.tables;
    List<String> order = [
      ...workbook.sheetOrder.where(sheets.containsKey),
      ...sheets.keys.where((name) => workbook.sheetOrder.contains(name) == false),
    ];
    return [for (String name in order) XlsxSheet(name: name, rows: _sheetRows(sheets[name]!))];
  } on XlsxReadException {
    rethrow;
  } catch (e) {
    throw XlsxUnreadableException(e);
  }
}

List<List<SheetCell>> _sheetRows(xl.Sheet sheet) => [
  for (List<xl.Data?> row in sheet.rows) [for (xl.Data? cell in row) _cell(cell?.value)],
];

SheetCell _cell(xl.CellValue? value) {
  switch (value) {
    case null:
      return const SheetCell.empty();
    case xl.TextCellValue():
      String text = value.value.toString();
      return text.isEmpty ? const SheetCell.empty() : SheetCell.text(text);
    case xl.IntCellValue():
      return SheetCell.number(value.value.toDouble());
    case xl.DoubleCellValue():
      return SheetCell.number(value.value);
    case xl.DateCellValue():
      return SheetCell.date(value.asDateTimeLocal());
    case xl.DateTimeCellValue():
      return SheetCell.date(value.asDateTimeLocal());
    case xl.FormulaCellValue():
      String? cached = value.cachedValue;
      if (cached == null || cached.isEmpty) return const SheetCell.empty();
      double? number = double.tryParse(cached);
      return number != null ? SheetCell.number(number) : SheetCell.text(cached);
    default:
      String text = value.toString();
      return text.isEmpty ? const SheetCell.empty() : SheetCell.text(text);
  }
}

// The largest serial Excel accepts: Dec 31, 9999.
const int excelLastSerial = 2958465;

// Returns the local date and time of the Excel serial `serial`, in the 1900 date system: day 1 is
// Jan 1, 1900, and the fraction is the time of day, rounded to the second. Excel counts a Feb 29,
// 1900 that never was, as serial 60, so serials from 61 on count from Dec 30, 1899.
DateTime excelSerialDate(double serial) {
  int days = serial.floor();
  int seconds = ((serial - days) * Duration.secondsPerDay).round();
  if (seconds == Duration.secondsPerDay) {
    days += 1;
    seconds = 0;
  }
  int epochDay = days < 61 ? 31 : 30;
  return DateTime(1899, 12, epochDay + days, 0, 0, seconds);
}
