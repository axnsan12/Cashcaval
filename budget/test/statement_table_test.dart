import 'dart:typed_data';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/csvParsing.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/statementTableParser.dart';
import 'package:budget/struct/external/statementTotals.dart';
import 'package:budget/struct/external/xlsxRows.dart';
import 'package:excel_plus/excel_plus.dart' as xl;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

// Every statement below is invented: made-up merchants, amounts and account numbers.

// The statement of the column mapping mockup (EA-11), below a title block.
const String meridianCsv = """
Meridian Bank - account statement
IBAN;RO49 AAAA 1B31 0075 9384 0000

Date;Details;Debit;Credit;Balance
03.11.2026;ZIPRIDE*TRIP;23,40;;1.204,50
04.11.2026;SALARY ACME;;5.200,00;6.404,50
05.11.2026;FRESHMART 0423 LAKESIDE;84,00;;6.320,50
""";

ParsedRow row(DateTime date, double amount, {double? balance, DateTime? booking}) =>
    ParsedRow(eventDate: date, amount: amount, balanceAfter: balance, bookingDate: booking);

// Returns the bytes of an .xlsx workbook with `sheets`, in order. An empty list leaves a blank row.
List<int> workbook(Map<String, List<List<xl.CellValue?>>> sheets) {
  xl.Excel excel = xl.Excel.createExcel();
  String template = excel.getDefaultSheet()!;
  for (MapEntry<String, List<List<xl.CellValue?>>> sheet in sheets.entries) {
    for (int row = 0; row < sheet.value.length; row++) {
      for (int column = 0; column < sheet.value[row].length; column++) {
        excel[sheet.key].updateCell(
          xl.CellIndex.indexByColumnRow(columnIndex: column, rowIndex: row),
          sheet.value[row][column],
        );
      }
    }
  }
  if (sheets.containsKey(template) == false) excel.delete(template);
  return excel.save()!;
}

xl.TextCellValue text(String value) => xl.TextCellValue(value);

xl.DateCellValue day(int year, int month, int day) =>
    xl.DateCellValue(year: year, month: month, day: day);

// Returns a minimal OLE compound file: the 512-byte header, a FAT sector and a directory sector
// that lists `streams` after the root entry.
List<int> compoundFile(List<String> streams) {
  Uint8List bytes = Uint8List(512 * 3);
  ByteData data = ByteData.view(bytes.buffer);
  bytes.setRange(0, 8, [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]);
  data.setUint16(24, 0x003E, Endian.little);
  data.setUint16(26, 0x0003, Endian.little);
  data.setUint16(28, 0xFFFE, Endian.little);
  data.setUint16(30, 9, Endian.little);
  data.setUint16(32, 6, Endian.little);
  data.setUint32(44, 1, Endian.little);
  data.setUint32(48, 1, Endian.little);
  data.setUint32(56, 4096, Endian.little);
  data.setUint32(60, 0xFFFFFFFE, Endian.little);
  data.setUint32(68, 0xFFFFFFFE, Endian.little);
  data.setUint32(76, 0, Endian.little);
  for (int i = 1; i < 109; i++) {
    data.setUint32(76 + 4 * i, 0xFFFFFFFF, Endian.little);
  }
  // Sector 0 holds the FAT: itself, then the directory's one-sector chain.
  data.setUint32(512, 0xFFFFFFFD, Endian.little);
  data.setUint32(516, 0xFFFFFFFE, Endian.little);
  for (int i = 2; i < 128; i++) {
    data.setUint32(512 + 4 * i, 0xFFFFFFFF, Endian.little);
  }
  // Sector 1 holds the directory, 128 bytes per entry.
  List<String> names = ["Root Entry", ...streams];
  for (int i = 0; i < names.length; i++) {
    int offset = 1024 + 128 * i;
    for (int c = 0; c < names[i].length; c++) {
      data.setUint16(offset + 2 * c, names[i].codeUnitAt(c), Endian.little);
    }
    data.setUint16(offset + 64, (names[i].length + 1) * 2, Endian.little);
    bytes[offset + 66] = i == 0 ? 5 : 2;
    data.setUint32(offset + 68, 0xFFFFFFFF, Endian.little);
    data.setUint32(offset + 72, 0xFFFFFFFF, Endian.little);
    data.setUint32(offset + 76, i == 0 && names.length > 1 ? 1 : 0xFFFFFFFF, Endian.little);
    data.setUint32(offset + 116, 0xFFFFFFFE, Endian.little);
  }
  return bytes;
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting("en");
  });

  group('amounts', () {
    test('reads European and English number forms', () {
      expect(parseStatementAmount("1.234,56"), 1234.56);
      expect(parseStatementAmount("1,234.56"), 1234.56);
      expect(parseStatementAmount("1234,56"), 1234.56);
      expect(parseStatementAmount("1 234,56"), 1234.56);
      expect(parseStatementAmount("1\u00A0234,56"), 1234.56);
      expect(parseStatementAmount("1'234.56"), 1234.56);
      expect(parseStatementAmount("1.234.567,89"), 1234567.89);
      expect(parseStatementAmount("12"), 12);
    });

    test('reads signs, brackets and DR in front of or after the number', () {
      expect(parseStatementAmount("-23,40"), -23.40);
      expect(parseStatementAmount("23,40-"), -23.40);
      expect(parseStatementAmount("\u22127,50"), -7.50);
      expect(parseStatementAmount("+5.00"), 5.00);
      expect(parseStatementAmount("(12.30)"), -12.30);
      expect(parseStatementAmount("12.30 DR"), -12.30);
      expect(parseStatementAmount("12.30 CR"), 12.30);
    });

    test('drops a currency code or symbol before or after the number', () {
      expect(parseStatementAmount("RON -12,30"), -12.30);
      expect(parseStatementAmount("-12,30 RON"), -12.30);
      expect(parseStatementAmount("-12,30 lei"), -12.30);
      expect(parseStatementAmount("€1,234.56"), 1234.56);
      expect(parseStatementAmount("-€12.30"), -12.30);
      expect(parseStatementAmount("1.234,56 €"), 1234.56);
      expect(parseStatementAmount("EUR 1.234,56"), 1234.56);
    });

    test('auto takes the last . or , followed by exactly two digits', () {
      expect(parseStatementAmount("1.234"), 1234);
      expect(parseStatementAmount("1,234"), 1234);
      expect(parseStatementAmount("12.5"), 12.5);
      expect(parseStatementAmount("0.125"), 0.125);
      expect(parseStatementAmount("1,234.5"), 1234.5);
    });

    test('a set separator makes the other character group digits', () {
      expect(parseStatementAmount("1.234", decimalSeparator: ","), 1234);
      expect(parseStatementAmount("1.234", decimalSeparator: "."), 1.234);
      expect(parseStatementAmount("12,5", decimalSeparator: ","), 12.5);
      expect(parseStatementAmount("1,234,56", decimalSeparator: ","), isNull);
    });

    test('text without an amount, and dates, read as nothing', () {
      expect(parseStatementAmount(""), isNull);
      expect(parseStatementAmount("Total"), isNull);
      expect(parseStatementAmount("-"), isNull);
      expect(parseStatementAmount("12abc34"), isNull);
      expect(parseStatementAmount("03.11.2026"), isNull);
      expect(parseStatementAmount("2026-11-03"), isNull);
    });

    test('the file decides the separator by the values that show it', () {
      expect(detectDecimalSeparator(["23,40", "1.204,50", "1.204"]), ",");
      expect(detectDecimalSeparator(["1,204.50", "3.10", "7"]), ".");
      expect(detectDecimalSeparator(["1.204", "7"]), isNull);
      expect(detectDecimalSeparator([]), isNull);
    });
  });

  group('CSV files', () {
    test('readCsvRows pads short rows and drops blank ones; the header is the first wide row', () {
      List<List<String>> rows = readCsvRows(
        "Statement\n\nDate,Title,Amount,Category\n1,2,3,4\n,,\n5,6",
      );
      expect(rows, [
        ["Statement", "", "", ""],
        ["Date", "Title", "Amount", "Category"],
        ["1", "2", "3", "4"],
        ["5", "6", "", ""],
      ]);
      expect(csvHeaderRowIndex(rows), 1);
      expect(csvFirstEntryRowIndex(rows, 1), 2);
      expect(
        csvHeaderRowIndex([
          ["a", "b"],
        ]),
        0,
      );
    });

    test('finds the delimiter outside quotes, and takes an Excel sep= line', () {
      expect(detectCsvDelimiter(meridianCsv), ";");
      expect(
        detectCsvDelimiter('Date,Description,Amount\n2026-11-03,"Cafe, Main St",-4.50\n'),
        ",",
      );
      expect(detectCsvDelimiter("Date\tDescription\tAmount\n2026-11-03\tCafe\t-4,50\n"), "\t");
      StatementTable table = statementTableFromCsv(
        "sep=;\nDate;Details;Amount\n03.11.2026;Cafe;-4,50\n",
      );
      expect(table.rows.first.map((cell) => cell.text), ["Date", "Details", "Amount"]);
    });

    test('finds the header below a title block and maps debit and credit columns', () {
      StatementTable table = statementTableFromCsv(meridianCsv);
      StatementTableTemplate template = suggestStatementTemplate(table);
      expect(template.headerRow, 2);
      expect(template.headers, ["Date", "Details", "Debit", "Credit", "Balance"]);
      expect(template.columns.toJson(), {
        "date": 0,
        "debit": 2,
        "credit": 3,
        "description": 1,
        "balance": 4,
      });
      expect(template.columns.usesDebitAndCredit, isTrue);
      expect(template.dateFormat, "dd.MM.yyyy");

      StatementParseResult result = parseStatementTable(table, template);
      expect(result.problem, isNull);
      expect(result.issues, isEmpty);
      expect(result.decimalSeparator, ",");
      expect(result.rows.map((row) => row.amount), [-23.40, 5200.00, -84.00]);
      expect(result.rows.map((row) => row.balanceAfter), [1204.50, 6404.50, 6320.50]);
      ParsedRow first = result.rows.first;
      expect(first.eventDate, DateTime(2026, 11, 3));
      expect(first.bookingDate, DateTime(2026, 11, 3));
      expect(first.eventDateFromBooking, isTrue);
      expect(first.eventTimeKnown, isFalse);
      expect(first.counterparty, "ZIPRIDE*TRIP");
      expect(first.lineText, "ZIPRIDE*TRIP");
      expect(first.parserVersion, statementTableParserVersion);
      expect(first.raw, {
        "row": 3,
        "headers": ["Date", "Details", "Debit", "Credit", "Balance"],
        "cells": ["03.11.2026", "ZIPRIDE*TRIP", "23,40", "", "1.204,50"],
      });
    });

    test('suggests Romanian and German mappings', () {
      StatementTable romanian = statementTableFromCsv(
        "Data tranzactiei;Data inregistrarii;Descriere;Suma;Valuta;Sold\n"
        "01.11.2026;03.11.2026;PLATA POS ZIPRIDE;-23,40;RON;1.204,50\n",
      );
      expect(suggestStatementColumns(romanian, 0).toJson(), {
        "date": 0,
        "bookingDate": 1,
        "amount": 3,
        "description": 2,
        "balance": 5,
        "currency": 4,
      });

      StatementTable german = statementTableFromCsv(
        "Buchungstag;Valuta;Auftraggeber/Empfänger;Verwendungszweck;Betrag;Währung\n"
        "03.11.2026;04.11.2026;Musterladen GmbH;Rechnung 4711;-23,40;EUR\n",
      );
      // "Valuta" holds value dates here, so it is not the currency, and the booking day becomes the
      // date.
      expect(suggestStatementColumns(german, 0).toJson(), {
        "date": 0,
        "amount": 4,
        "description": 2,
        "note": 3,
        "currency": 5,
      });

      StatementTable english = statementTableFromCsv(
        "Transaction date,Posting date,Description,Amount (EUR),Running balance\n"
        "2026-11-01,2026-11-03,ZIPRIDE TRIP,-23.40,1204.50\n",
      );
      expect(suggestStatementColumns(english, 0).toJson(), {
        "date": 0,
        "bookingDate": 1,
        "amount": 3,
        "description": 2,
        "balance": 4,
      });
    });

    test('a statement with two dates gives the event date and the booking date', () {
      StatementTable table = statementTableFromCsv(
        "Transaction date,Posting date,Description,Amount\n"
        "2026-11-01,2026-11-03,ZIPRIDE TRIP,-23.40\n"
        ",2026-11-04,MONTHLY FEE,-2.00\n",
      );
      StatementParseResult result = parseStatementTable(table, suggestStatementTemplate(table));
      expect(result.rows[0].eventDate, DateTime(2026, 11, 1));
      expect(result.rows[0].bookingDate, DateTime(2026, 11, 3));
      expect(result.rows[0].eventDateFromBooking, isFalse);
      // Without its own date, the fee keeps only the booking date.
      expect(result.rows[1].eventDate, DateTime(2026, 11, 4));
      expect(result.rows[1].eventDateFromBooking, isTrue);
    });

    test('a template with only a booking date column reads it as the posting date', () {
      StatementTable table = statementTableFromCsv(
        "Posting date;Details;Amount\n03.11.2026;Cafe;-4,50\n",
      );
      StatementTableTemplate template = StatementTableTemplate(
        headerRow: 0,
        columns: StatementColumns({
          StatementColumn.bookingDate: 0,
          StatementColumn.description: 1,
          StatementColumn.amount: 2,
        }),
        dateFormat: "dd.MM.yyyy",
      );
      ParsedRow parsed = parseStatementTable(table, template).rows.single;
      expect(parsed.eventDate, DateTime(2026, 11, 3));
      expect(parsed.bookingDate, DateTime(2026, 11, 3));
      expect(parsed.eventDateFromBooking, isTrue);
    });

    test('the sign convention turns positive expenses and debts around', () {
      StatementTable table = statementTableFromCsv(
        "Date,Description,Amount,Balance\n"
        "03/11/2026,GADGETHUB,249.00,647.40\n"
        "04/11/2026,PAYMENT THANK YOU,-400.00,247.40\n",
      );
      StatementTableTemplate template = suggestStatementTemplate(table);
      expect(template.sign, StatementSignConvention.expensesNegative);
      List<ParsedRow> asPrinted = parseStatementTable(table, template).rows;
      expect(asPrinted.map((row) => row.amount), [249.00, -400.00]);

      template.sign = StatementSignConvention.expensesPositive;
      List<ParsedRow> owed = parseStatementTable(table, template).rows;
      expect(owed.map((row) => row.amount), [-249.00, 400.00]);
      expect(owed.map((row) => row.balanceAfter), [-647.40, -247.40]);
      expect(owed.first.isCredit, isFalse);
    });

    test('debit and credit cells count by their column whatever their sign', () {
      StatementTable table = statementTableFromCsv(
        "Date;Details;Debit;Credit\n03.11.2026;Cafe;-4,50;\n04.11.2026;Refund;;-2,00\n",
      );
      List<ParsedRow> rows = parseStatementTable(table, suggestStatementTemplate(table)).rows;
      expect(rows.map((row) => row.amount), [-4.50, 2.00]);
    });

    test('date formats: worked out from the column, or the template\'s pattern', () {
      // 13/11 can only be day first.
      StatementTable dayFirst = statementTableFromCsv(
        "Date,Description,Amount\n03/11/2026,A,-1.00\n13/11/2026,B,-2.00\n",
      );
      StatementTableTemplate dayFirstTemplate = suggestStatementTemplate(dayFirst);
      expect(dayFirstTemplate.dateFormat, "dd/MM/yyyy");
      expect(parseStatementTable(dayFirst, dayFirstTemplate).rows.map((row) => row.eventDate), [
        DateTime(2026, 11, 3),
        DateTime(2026, 11, 13),
      ]);
      // A template without a pattern works it out at each upload.
      StatementParseResult result = parseStatementTable(
        dayFirst,
        dayFirstTemplate..dateFormat = "",
      );
      expect(result.dateGuess?.pattern, "dd/MM/yyyy");
      expect(result.rows.map((row) => row.eventDate), [
        DateTime(2026, 11, 3),
        DateTime(2026, 11, 13),
      ]);

      // 11/13 can only be month first, even when the day-first order is preferred.
      StatementTable monthFirst = statementTableFromCsv(
        "Date,Description,Amount\n11/03/2026,A,-1.00\n11/13/2026,B,-2.00\n",
      );
      List<ParsedRow> rows = parseStatementTable(
        monthFirst,
        suggestStatementTemplate(monthFirst),
      ).rows;
      expect(rows.map((row) => row.eventDate), [DateTime(2026, 11, 3), DateTime(2026, 11, 13)]);

      StatementTable iso = statementTableFromCsv(
        "Date,Description,Amount\n2026-11-03 14:05:00,A,-1.00\n",
      );
      StatementTableTemplate isoTemplate = suggestStatementTemplate(iso);
      expect(isoTemplate.dateFormat, "");
      ParsedRow withTime = parseStatementTable(iso, isoTemplate).rows.single;
      expect(withTime.eventDate, DateTime(2026, 11, 3, 14, 5));
      expect(withTime.eventTimeKnown, isTrue);

      StatementTable named = statementTableFromCsv(
        "Date,Description,Amount\n3 Nov 2026,A,-1.00\n4 Nov 2026,B,-1.00\n",
      );
      StatementTableTemplate namedTemplate = suggestStatementTemplate(named)
        ..dateFormat = "d MMM yyyy";
      expect(parseStatementTable(named, namedTemplate).rows.map((row) => row.eventDate), [
        DateTime(2026, 11, 3),
        DateTime(2026, 11, 4),
      ]);
    });

    test('rows without a readable date or amount become issues; blank rows are passed over', () {
      StatementTable table = statementTableFromCsv(
        "Date;Details;Amount;Balance\n"
        "01.11.2026;Opening balance;;1.227,90\n"
        "03.11.2026;ZIPRIDE*TRIP;-23,40;1.204,50\n"
        "31.13.2026;Broken date;-1,00;1.203,50\n"
        "04.11.2026;Broken amount;n/a;1.203,50\n"
        ";Total;-24,40;\n"
        ";Generated by Meridian;;\n",
      );
      StatementTableTemplate template = suggestStatementTemplate(table);
      StatementParseResult result = parseStatementTable(table, template);
      expect(result.rows.map((row) => row.lineText), ["ZIPRIDE*TRIP"]);
      expect(result.issues.map((issue) => (issue.row, issue.problem)), [
        (1, StatementRowProblem.noAmount),
        (3, StatementRowProblem.unreadableDate),
        (4, StatementRowProblem.unreadableAmount),
        (5, StatementRowProblem.noDate),
      ]);
    });

    test('one separator reads the whole file, so 1.204 is a thousand and more', () {
      StatementTable table = statementTableFromCsv(
        "Date;Details;Amount\n"
        "03.11.2026;Rent;-1.204\n04.11.2026;Cafe;-4,50\n05.11.2026;Bus;-1,20\n",
      );
      StatementParseResult result = parseStatementTable(table, suggestStatementTemplate(table));
      expect(result.decimalSeparator, ",");
      expect(result.rows.map((row) => row.amount), [-1204, -4.50, -1.20]);
    });

    test('the line text joins the description and the note', () {
      StatementTable table = statementTableFromCsv(
        "Date;Details;Reference;Amount\n03.11.2026;  Musterladen   GmbH ;Invoice 4711;-23,40\n",
      );
      ParsedRow parsed = parseStatementTable(table, suggestStatementTemplate(table)).rows.single;
      expect(parsed.counterparty, "Musterladen GmbH");
      expect(parsed.note, "Invoice 4711");
      expect(parsed.lineText, "Musterladen GmbH Invoice 4711");
    });

    test('a row in another currency keeps only its original amount', () {
      StatementTable table = statementTableFromCsv(
        "Date;Details;Amount;Currency\n03.11.2026;Cafe;-4,50;RON\n04.11.2026;Hotel;-80,00;EUR\n",
      );
      List<ParsedRow> rows = parseStatementTable(
        table,
        suggestStatementTemplate(table),
        accountCurrency: "ron",
      ).rows;
      expect(rows[0].amount, -4.50);
      expect(rows[0].originalCurrency, isNull);
      expect(rows[1].amount, isNull);
      expect(rows[1].originalAmount, -80.00);
      expect(rows[1].originalCurrency, "EUR");
    });

    test('a saved template survives JSON and finds its header when the title block grows', () {
      StatementTableTemplate template = suggestStatementTemplate(
        statementTableFromCsv(meridianCsv),
      );
      Map<String, Object?> json = template.toJson();
      expect(json, {
        "version": 1,
        "headerRow": 2,
        "headers": ["Date", "Details", "Debit", "Credit", "Balance"],
        "columns": {"date": 0, "debit": 2, "credit": 3, "description": 1, "balance": 4},
        "sign": "expensesNegative",
        "dateFormat": "dd.MM.yyyy",
        "decimalSeparator": "auto",
      });
      StatementTableTemplate restored = StatementTableTemplate.fromJson(json);
      expect(restored.toJson(), json);

      StatementTable longer = statementTableFromCsv(
        "Meridian Bank - account statement\nHolder;Jane Example\nPeriod;01.11.2026 - 30.11.2026\n"
        "IBAN;RO49 AAAA 1B31 0075 9384 0000\nDate;Details;Debit;Credit;Balance\n"
        "06.11.2026;BOOKSHOP;12,00;;6.308,50\n",
      );
      StatementParseResult result = parseStatementTable(longer, restored);
      expect(result.headerRow, 4);
      expect(result.rows.single.amount, -12.00);

      StatementTable other = statementTableFromCsv(
        "When;What;How much\n06.11.2026;BOOKSHOP;-12,00\n",
      );
      expect(parseStatementTable(other, restored).problem, StatementParseProblem.headerNotFound);
    });

    test('an incomplete mapping reads nothing and says what it lacks', () {
      StatementTableTemplate template = StatementTableTemplate(
        headerRow: 0,
        columns: StatementColumns({StatementColumn.date: 0}),
      );
      expect(template.columns.problems, [
        StatementMappingProblem.noAmount,
        StatementMappingProblem.noDescription,
      ]);
      StatementParseResult result = parseStatementTable(
        statementTableFromCsv(meridianCsv),
        template,
      );
      expect(result.problem, StatementParseProblem.incompleteMapping);
      expect(result.rows, isEmpty);
    });

    test('unknown template values fall back to the defaults', () {
      StatementTableTemplate template = StatementTableTemplate.fromJson({
        "headerRow": -3,
        "columns": {"date": 0, "amount": "x", "nonsense": 4},
        "sign": "sideways",
        "decimalSeparator": ";",
      });
      expect(template.headerRow, 0);
      expect(template.columns.toJson(), {"date": 0});
      expect(template.sign, StatementSignConvention.expensesNegative);
      expect(template.decimalSeparator, statementDecimalAuto);
      expect(template.sheet, isNull);
    });
  });

  group('period and totals', () {
    test('the period runs from the first to the last posting day unless given', () {
      List<ParsedRow> rows = [
        row(DateTime(2026, 11, 4, 18, 30), -1),
        row(DateTime(2026, 10, 5), -1, booking: DateTime(2026, 10, 7)),
        row(DateTime(2026, 10, 30), -1),
      ];
      StatementPeriod period = statementPeriod(rows)!;
      expect(period.start, DateTime(2026, 10, 7));
      expect(period.end, DateTime(2026, 11, 4));
      expect(period.fromRows, isTrue);

      StatementPeriod given = statementPeriod(
        rows,
        start: DateTime(2026, 10, 6),
        end: DateTime(2026, 11, 5, 23, 59),
      )!;
      expect(given.start, DateTime(2026, 10, 6));
      expect(given.end, DateTime(2026, 11, 5));
      expect(given.fromRows, isFalse);

      expect(statementPeriod([], end: DateTime(2026, 11, 5)), isNull);
    });

    test('a balance column checks the closing balance', () {
      StatementTable table = statementTableFromCsv(meridianCsv);
      List<ParsedRow> rows = parseStatementTable(table, suggestStatementTemplate(table)).rows;
      StatementTotalsResult result = checkStatementTotals(rows);
      expect(result.check, ExternalTotalsCheck.passed);
      expect(result.period!.start, DateTime(2026, 11, 3));
      expect(result.period!.end, DateTime(2026, 11, 5));
      expect(result.opening!.statement, 1227.90);
      expect(result.opening!.passed, isNull);
      expect(result.closing!.statement, 6320.50);
      expect(result.closing!.rows, 6320.50);
      expect(result.closing!.passed, isTrue);
      expect(result.debits.rows, 107.40);
      expect(result.debits.passed, isNull);
      expect(result.credits.rows, 5200.00);
      expect(result.totalDebits, 107.40);
      expect(result.openingBalance, 1227.90);
      expect(result.closingBalance, 6320.50);
      expect(result.lines.map((line) => line.kind), StatementTotalKind.values);
      expect(result.missing, isNull);
    });

    test('a row missing between two balances fails the closing balance', () {
      StatementTable table = statementTableFromCsv(meridianCsv);
      List<ParsedRow> rows = parseStatementTable(table, suggestStatementTemplate(table)).rows;
      rows.removeAt(1);
      StatementTotalsResult result = checkStatementTotals(rows);
      expect(result.check, ExternalTotalsCheck.failed);
      expect(result.closing!.passed, isFalse);
      expect(result.firstFailure!.kind, StatementTotalKind.closing);
      expect(result.missing, 5200.00);
    });

    test('a statement listed newest first checks the same way', () {
      List<ParsedRow> newestFirst = [
        row(DateTime(2026, 11, 5), -84.00, balance: 6320.50),
        row(DateTime(2026, 11, 4), 5200.00, balance: 6404.50),
        row(DateTime(2026, 11, 3), -23.40, balance: 1204.50),
      ];
      StatementTotalsResult result = checkStatementTotals(newestFirst);
      expect(result.opening!.statement, 1227.90);
      expect(result.closing!.statement, 6320.50);
      expect(result.check, ExternalTotalsCheck.passed);
    });

    test('balances printed once a day still give the opening and closing balances', () {
      List<ParsedRow> rows = [
        row(DateTime(2026, 11, 3), -10.00),
        row(DateTime(2026, 11, 3), -5.00, balance: 85.00),
        row(DateTime(2026, 11, 4), 20.00),
      ];
      StatementTotalsResult result = checkStatementTotals(rows);
      expect(result.opening!.statement, 100.00);
      expect(result.closing!.statement, 105.00);
      expect(result.check, ExternalTotalsCheck.passed);
    });

    test('printed totals that the rows reproduce pass', () {
      List<ParsedRow> rows = [
        row(DateTime(2026, 10, 8), -1000.00),
        row(DateTime(2026, 10, 20), -262.30),
        row(DateTime(2026, 10, 25), 400.00),
      ];
      StatementTotalsResult result = checkStatementTotals(
        rows,
        printed: StatementPrintedTotals(
          openingBalance: -398.40,
          totalDebits: 1262.30,
          totalCredits: 400.00,
          closingBalance: -1260.70,
        ),
        periodStart: DateTime(2026, 10, 6),
        periodEnd: DateTime(2026, 11, 5),
      );
      expect(result.check, ExternalTotalsCheck.passed);
      expect(result.lines.map((line) => line.passed), [true, true, true, true]);
      expect(result.period!.start, DateTime(2026, 10, 6));
    });

    test('rows that lack a payment fail with the amount that is missing', () {
      // The statement of EA-09: debits 1,262.30 on the statement, 1,240.10 in the rows.
      List<ParsedRow> rows = [
        row(DateTime(2026, 10, 8), -1000.00),
        row(DateTime(2026, 10, 20), -240.10),
        row(DateTime(2026, 10, 25), 400.00),
      ];
      StatementTotalsResult result = checkStatementTotals(
        rows,
        printed: StatementPrintedTotals(
          openingBalance: -398.40,
          totalDebits: 1262.30,
          totalCredits: 400.00,
          closingBalance: -1260.70,
        ),
      );
      expect(result.check, ExternalTotalsCheck.failed);
      expect(result.opening!.passed, isTrue);
      expect(result.debits.statement, 1262.30);
      expect(result.debits.rows, 1240.10);
      expect(result.debits.passed, isFalse);
      expect(result.credits.passed, isTrue);
      expect(result.closing!.rows, -1238.50);
      expect(result.closing!.passed, isFalse);
      expect(result.firstFailure!.kind, StatementTotalKind.debits);
      expect(result.missing, 22.20);
    });

    test('half a minor unit is the tolerance', () {
      List<ParsedRow> rows = [row(DateTime(2026, 11, 3), -0.1), row(DateTime(2026, 11, 3), -0.2)];
      expect(
        checkStatementTotals(rows, printed: StatementPrintedTotals(totalDebits: 0.3)).check,
        ExternalTotalsCheck.passed,
      );
      expect(
        checkStatementTotals(rows, printed: StatementPrintedTotals(totalDebits: 0.31)).check,
        ExternalTotalsCheck.failed,
      );
      expect(
        checkStatementTotals(
          rows,
          printed: StatementPrintedTotals(totalDebits: 0.3),
          decimals: 0,
        ).check,
        ExternalTotalsCheck.passed,
      );
    });

    test('without printed totals or balances there is nothing to check', () {
      StatementTotalsResult result = checkStatementTotals([row(DateTime(2026, 11, 3), -4.50)]);
      expect(result.check, ExternalTotalsCheck.notApplicable);
      expect(result.opening, isNull);
      expect(result.closing, isNull);
      expect(result.debits.rows, 4.50);
    });
  });

  group('XLSX workbooks', () {
    List<int> twoSheets() => workbook({
      "Summary": [
        [text("Northbank card statement")],
        [text("Card"), text("•• 4821")],
      ],
      "Transactions": [
        [text("Northbank - transactions")],
        [text("Period"), text("01.11.2026 - 30.11.2026")],
        [],
        [text("Booking date"), text("Description"), text("Amount"), text("Balance")],
        [
          day(2026, 11, 3),
          text("ZIPRIDE*TRIP"),
          xl.DoubleCellValue(-23.4),
          xl.DoubleCellValue(1204.5),
        ],
        [xl.IntCellValue(46330), text("SALARY ACME"), text("5.200,00"), text("6.404,50")],
        [text("05.11.2026"), text("FRESHMART"), xl.IntCellValue(-84), xl.DoubleCellValue(6320.5)],
      ],
    });

    test('reads every sheet in order, with text, number and date cells', () {
      List<XlsxSheet> sheets = readXlsxSheets(twoSheets());
      expect(sheets.map((sheet) => sheet.name), ["Summary", "Transactions"]);
      List<SheetCell> first = sheets[1].rows[4];
      expect(first[0].kind, SheetCellKind.date);
      expect(first[0].date, DateTime(2026, 11, 3));
      expect(first[1].kind, SheetCellKind.text);
      expect(first[2].kind, SheetCellKind.number);
      expect(first[2].number, -23.4);
      expect(sheets[1].rows[5][0].kind, SheetCellKind.number);
      expect(sheets[1].rows[5][2].text, "5.200,00");
      expect(sheets[1].rows[3].map((cell) => cell.text), [
        "Booking date",
        "Description",
        "Amount",
        "Balance",
      ]);
    });

    test('picks the transactions sheet and reads cells by their type', () {
      List<StatementTable> tables = statementTablesFromXlsx(twoSheets());
      expect(tables.map((table) => table.sheet), ["Summary", "Transactions"]);
      int index = suggestStatementTable(tables);
      expect(index, 1);

      StatementTable table = tables[index];
      StatementTableTemplate template = suggestStatementTemplate(table);
      expect(template.sheet, "Transactions");
      // The blank row under the title block is left out of the table.
      expect(template.headerRow, 2);
      expect(template.columns.toJson(), {"date": 0, "amount": 2, "description": 1, "balance": 3});

      StatementParseResult result = parseStatementTable(table, template);
      expect(result.issues, isEmpty);
      // A date cell, an Excel serial in a number cell, and a text date.
      expect(result.rows.map((row) => row.eventDate), [
        DateTime(2026, 11, 3),
        DateTime(2026, 11, 4),
        DateTime(2026, 11, 5),
      ]);
      // Number cells as they are; text cells that hold 1.234,56.
      expect(result.rows.map((row) => row.amount), [-23.4, 5200.00, -84.0]);
      expect(result.rows.map((row) => row.balanceAfter), [1204.5, 6404.5, 6320.5]);
      expect(result.rows.first.raw!["sheet"], "Transactions");
      expect(result.rows.first.raw!["cells"], [
        {"date": DateTime(2026, 11, 3).toIso8601String()},
        "ZIPRIDE*TRIP",
        -23.4,
        1204.5,
      ]);
      expect(checkStatementTotals(result.rows).check, ExternalTotalsCheck.passed);

      expect(suggestStatementTable(tables, template: template), 1);
    });

    test('the date format and the separator apply only to text cells', () {
      List<int> bytes = workbook({
        "Sheet1": [
          [text("Date"), text("Details"), text("Amount")],
          [day(2026, 11, 3), text("A"), xl.DoubleCellValue(1234.56)],
          [text("11/04/2026"), text("B"), text("1.234,56")],
        ],
      });
      StatementTable table = statementTablesFromXlsx(bytes).single;
      StatementTableTemplate template = StatementTableTemplate(
        sheet: "Sheet1",
        headerRow: 0,
        columns: StatementColumns({
          StatementColumn.date: 0,
          StatementColumn.description: 1,
          StatementColumn.amount: 2,
        }),
        dateFormat: "MM/dd/yyyy",
        decimalSeparator: ",",
      );
      List<ParsedRow> rows = parseStatementTable(table, template).rows;
      expect(rows.map((row) => row.eventDate), [DateTime(2026, 11, 3), DateTime(2026, 11, 4)]);
      expect(rows.map((row) => row.amount), [1234.56, 1234.56]);
    });

    test('Excel serial dates count from the end of 1899', () {
      expect(excelSerialDate(46329), DateTime(2026, 11, 3));
      expect(excelSerialDate(45000), DateTime(2023, 3, 15));
      expect(excelSerialDate(45000.5), DateTime(2023, 3, 15, 12));
      expect(excelSerialDate(45000.56784722222), DateTime(2023, 3, 15, 13, 37, 42));
      expect(excelSerialDate(1), DateTime(1900, 1, 1));
      expect(excelSerialDate(61), DateTime(1900, 3, 1));
      expect(readStatementDate(SheetCell.number(20261103)), DateTime(2026, 11, 3));
      expect(readStatementDate(SheetCell.number(20261332)), isNull);
    });

    test('cells survive the raw JSON', () {
      List<SheetCell> cells = [
        const SheetCell.empty(),
        const SheetCell.text("1.234,56"),
        SheetCell.number(-23.4),
        SheetCell.date(DateTime(2026, 11, 3, 14, 5)),
      ];
      List<SheetCell> restored = [for (SheetCell cell in cells) SheetCell.fromJson(cell.toJson())];
      expect(restored.map((cell) => cell.kind), cells.map((cell) => cell.kind));
      expect(restored.map((cell) => cell.text), ["", "1.234,56", "-23.4", "2026-11-03 14:05:00"]);
      expect(SheetCell.number(1204).text, "1204");
    });

    test('a password-protected workbook is refused', () {
      List<int> encrypted = compoundFile(["EncryptionInfo", "EncryptedPackage"]);
      expect(() => readXlsxSheets(encrypted), throwsA(isA<XlsxEncryptedException>()));
      expect(() => statementTablesFromXlsx(encrypted), throwsA(isA<XlsxEncryptedException>()));
    });

    test('an old .xls workbook is refused', () {
      expect(
        () => readXlsxSheets(compoundFile(["Workbook", "\u0005SummaryInformation"])),
        throwsA(isA<XlsxLegacyFormatException>()),
      );
      expect(
        () => readXlsxSheets(compoundFile(["Book"])),
        throwsA(isA<XlsxLegacyFormatException>()),
      );
    });

    test('other files are unreadable', () {
      expect(
        () => readXlsxSheets(compoundFile(["WordDocument"])),
        throwsA(isA<XlsxUnreadableException>()),
      );
      expect(
        () => readXlsxSheets("Date;Amount\n03.11.2026;-4,50\n".codeUnits),
        throwsA(isA<XlsxUnreadableException>()),
      );
      expect(() => readXlsxSheets([]), throwsA(isA<XlsxReadException>()));
    });
  });
}
