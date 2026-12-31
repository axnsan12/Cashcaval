import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/issuers/issuers.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/merge.dart' show dayGap;
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/pdfiumText.dart';
import 'package:budget/struct/external/statementFiles.dart';
import 'package:budget/struct/external/statementTableParser.dart';
import 'package:budget/struct/external/statementTextTemplate.dart';
import 'package:budget/struct/external/statementTotals.dart';
import 'package:budget/struct/external/xlsxRows.dart';
import 'package:crypto/crypto.dart' as crypto;

// The statement upload flow without its screens (docs/features/external-accounts.md §5.4, EA-07 to
// EA-11, EA-41): read a file, choose the column mapping or the PDF issuer's parser, preview,
// import, and keep the file in Drive.

// A statement file the user picked.
class StatementFile {
  StatementFile({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
  // The password that opened a protected PDF. The upload holds it in memory to write the decrypted
  // copy after the import; nothing stores it.
  String? password;
  // Whether the file is a PDF with a security handler.
  bool protected = false;

  String get extension => fileExtensionOf(name);
  late final String sha256 = crypto.sha256.convert(bytes).toString();

  // Whether the file is a PDF: by its extension, or by "%PDF-" near its start.
  bool get isPdf {
    if (extension == ".pdf") return true;
    List<int> marker = utf8.encode("%PDF-");
    int end = bytes.length < 1024 ? bytes.length : 1024;
    for (int i = 0; i + marker.length <= end; i++) {
      if (_startsWith(Uint8List.sublistView(bytes, i), marker)) return true;
    }
    return false;
  }
}

// Why a file can't be read as a statement.
enum StatementFileProblem {
  // A PDF in a layout that no built-in parser reads. The table reader refuses every PDF with it too,
  // since PDFs take the PDF path.
  pdfNotSupported,
  // A file that claims to be a PDF but doesn't open as one.
  unreadablePdf,
  // An old binary .xls workbook.
  legacyXls,
  // A password-protected .xlsx workbook.
  encryptedXlsx,
  // A file that holds no rows, or that no reader understands.
  unreadable,
}

class StatementFileException implements Exception {
  const StatementFileException(this.problem);
  final StatementFileProblem problem;

  @override
  String toString() => "StatementFileException(${problem.name})";
}

bool _startsWith(Uint8List bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (int i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

// Decodes CSV text: UTF-8 when it is valid, else Latin-1, which older bank exports use. Drops a
// byte order mark.
String decodeStatementText(Uint8List bytes) {
  String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    text = latin1.decode(bytes);
  }
  return text.startsWith("\uFEFF") ? text.substring(1) : text;
}

// Reads the tables of a statement file: one for CSV, one per sheet for XLSX. Throws
// StatementFileException for a file it can't read.
List<StatementTable> readStatementTables(StatementFile file) {
  Uint8List bytes = file.bytes;
  String extension = file.extension;
  if (extension == ".pdf" || _startsWith(bytes, utf8.encode("%PDF"))) {
    throw const StatementFileException(StatementFileProblem.pdfNotSupported);
  }
  List<StatementTable> tables;
  bool zip = _startsWith(bytes, const [0x50, 0x4B, 0x03, 0x04]);
  if (zip || isCompoundFile(bytes) || extension == ".xlsx" || extension == ".xls") {
    try {
      tables = statementTablesFromXlsx(bytes);
    } on XlsxEncryptedException {
      throw const StatementFileException(StatementFileProblem.encryptedXlsx);
    } on XlsxLegacyFormatException {
      throw const StatementFileException(StatementFileProblem.legacyXls);
    } on XlsxReadException {
      throw const StatementFileException(StatementFileProblem.unreadable);
    }
  } else {
    tables = [statementTableFromCsv(decodeStatementText(bytes))];
  }
  tables = [
    for (StatementTable table in tables)
      if (table.rows.isNotEmpty) table,
  ];
  if (tables.isEmpty) throw const StatementFileException(StatementFileProblem.unreadable);
  return tables;
}

// How a statement is read. A CSV or XLSX statement has a column mapping: the table (sheet) and the
// template, which the columns page edits. A PDF statement has what its issuer's parser read.
class StatementSetup {
  StatementSetup({
    required this.tables,
    required this.tableIndex,
    required this.template,
    this.savedTemplatePk,
  }) : pdf = null,
       pendingTemplate = null,
       replacesTemplatePk = null;

  StatementSetup.pdf(
    PdfStatementParse this.pdf, {
    this.pendingTemplate,
    this.replacesTemplatePk,
  }) : tables = const [],
       tableIndex = 0,
       template = StatementTableTemplate(headerRow: 0),
       savedTemplatePk = null;

  final List<StatementTable> tables;
  int tableIndex;
  StatementTableTemplate template;
  // The saved template this setup started from. Null for a suggested mapping.
  final String? savedTemplatePk;
  // What the issuer's parser read from a PDF statement. Null for a table statement.
  final PdfStatementParse? pdf;
  // A PDF template that Gemini drafted and that is not stored yet. The import stores it, which is
  // the user's confirmation after the preview.
  final StatementTextTemplate? pendingTemplate;
  // The stored template that `pendingTemplate` replaces. Null when it is for a new layout.
  final String? replacesTemplatePk;

  StatementTable get table => tables[tableIndex];
  bool get fromSavedTemplate => savedTemplatePk != null;
  bool get isPdf => pdf != null;
}

// Reads a PDF statement's text with the built-in parser of its issuer, or with one of `saved`, the
// stored text templates. Throws StatementFileException(pdfNotSupported) for a layout no parser
// knows.
PdfStatementParse readPdfStatement(
  PdfStatementText text, {
  List<StatementIssuerParser> saved = const [],
}) {
  StatementIssuerParser? parser = issuerParserFor(
    text,
    parsers: [...statementIssuerParsers, ...saved],
  );
  if (parser == null) throw const StatementFileException(StatementFileProblem.pdfNotSupported);
  return parser.parse(text);
}

// Returns the stored text templates as parsers, the newest first. A template that no longer reads
// as one is left out.
Future<List<StatementIssuerParser>> savedStatementTextParsers(
  FinanceDatabase db,
) async {
  List<StatementIssuerParser> parsers = [];
  for (ExternalParseTemplate stored
      in await db.externalAccountsDao.statementTextTemplates()) {
    try {
      parsers.add(
        TemplateStatementParser(
          StatementTextTemplate.fromJson(
            (jsonDecode(stored.definition) as Map).cast<String, Object?>(),
          ),
          templatePk: stored.externalParseTemplatePk,
        ),
      );
    } catch (_) {}
  }
  return parsers;
}

// Returns how the first saved template of the source whose header the file holds reads the statement,
// or null when none fits.
Future<StatementSetup?> savedStatementSetup(
  FinanceDatabase db,
  ExternalSource source,
  List<StatementTable> tables,
) async {
  ExternalAccountsDao dao = db.externalAccountsDao;
  ExternalSource current = await dao.getSource(source.externalSourcePk) ?? source;
  for (ExternalParseTemplate saved in await dao.tableTemplatesOf(current)) {
    StatementTableTemplate template;
    try {
      template = StatementTableTemplate.fromJson(
        (jsonDecode(saved.definition) as Map).cast<String, Object?>(),
      );
    } catch (_) {
      continue;
    }
    if (template.columns.problems.isNotEmpty) continue;
    int preferred = tables.indexWhere((t) => t.sheet != null && t.sheet == template.sheet);
    for (int index in [
      if (preferred >= 0) preferred,
      for (int i = 0; i < tables.length; i++)
        if (i != preferred) i,
    ]) {
      if (findTemplateHeaderRow(tables[index], template) != null) {
        return StatementSetup(
          tables: tables,
          tableIndex: index,
          template: template,
          savedTemplatePk: saved.externalParseTemplatePk,
        );
      }
    }
  }
  return null;
}

// Chooses how to read a statement: a saved template of the source, else a suggested mapping that the
// user checks on the columns page.
Future<StatementSetup> setupStatement(
  FinanceDatabase db,
  ExternalSource source,
  List<StatementTable> tables, {
  bool preferDayFirst = true,
  String? locale,
  DateWords? words,
}) async {
  StatementSetup? saved = await savedStatementSetup(db, source, tables);
  if (saved != null) return saved;
  int index = suggestStatementTable(tables);
  return StatementSetup(
    tables: tables,
    tableIndex: index,
    template: suggestStatementTemplate(
      tables[index],
      preferDayFirst: preferDayFirst,
      locale: locale,
      words: words,
    ),
  );
}

// How a statement follows the one before it: consecutive statements chain, each
// one's opening balance equal to the previous one's closing balance (a card's total due).
class StatementChain {
  const StatementChain({required this.previous, required this.chained});

  // The source's import whose period ended last before this statement's period starts.
  final ExternalImport previous;
  // Whether this statement's opening balance equals the previous closing balance.
  final bool chained;

  double get previousClosing => previous.closingBalance!;
}

// What the preview shows (EA-08, EA-09) and the import writes.
class StatementPreview {
  StatementPreview({
    required this.parse,
    required this.totals,
    required this.periodStart,
    required this.periodEnd,
    this.sameFile,
    this.chain,
    this.pdfIssues = const [],
  });

  final StatementParseResult parse;
  final StatementTotalsResult totals;
  final DateTime periodStart;
  final DateTime periodEnd;
  // An earlier import of the same file, by its SHA-256.
  final ExternalImport? sameFile;
  // The check against the previous statement. Null when there is none with a closing balance, or
  // when this statement has no opening balance.
  final StatementChain? chain;
  // Lines of a PDF statement that look like transactions but couldn't be read, as printed.
  final List<String> pdfIssues;

  // The closing balance of the statement before this one, when it differs from this one's opening
  // balance.
  double? get previousClosing =>
      chain == null || chain!.chained ? null : chain!.previousClosing;

  bool get totalsFailed => totals.check == ExternalTotalsCheck.failed;
  bool get hasRows => parse.rows.isNotEmpty;
}

// Returns the day after the previous import's period, for a statement that prints only its end: a
// card cycle starts where the previous statement ended. Returns null without an end or a previous
// import, and when the previous import ended more than 45 days before, since a statement is then
// missing in between.
Future<DateTime?> _startAfterPrevious(
  ExternalAccountsDao dao,
  ExternalSource source,
  DateTime? end,
) async {
  if (end == null) return null;
  DateTime day = DateTime(end.year, end.month, end.day);
  ExternalImport? previous = await dao.importBefore(source.externalSourcePk, day);
  if (previous == null) return null;
  DateTime after = DateTime(
    previous.periodEnd.year,
    previous.periodEnd.month,
    previous.periodEnd.day + 1,
  );
  if (day.difference(after).inDays > 45) return null;
  return after;
}

// Parses the statement with its setup and checks it. `periodStart` and `periodEnd` override the
// period the statement prints or the rows set. A PDF statement is checked against the totals it
// prints; one that prints only its end starts the day after the previous import.
Future<StatementPreview> previewStatement(
  FinanceDatabase db, {
  required ExternalAccount account,
  required ExternalSource source,
  required StatementFile file,
  required StatementSetup setup,
  DateTime? periodStart,
  DateTime? periodEnd,
  bool preferDayFirst = true,
  String? locale,
  DateWords? words,
}) async {
  TransactionWallet? wallet = await db.getWalletInstanceOrNull(account.walletFk);
  int decimals = wallet?.decimals ?? 2;
  ExternalAccountsDao dao = db.externalAccountsDao;
  PdfStatementParse? pdf = setup.pdf;
  StatementParseResult parse;
  StatementPrintedTotals printed = const StatementPrintedTotals();
  DateTime? givenStart = periodStart;
  DateTime? givenEnd = periodEnd;
  if (pdf != null) {
    parse = StatementParseResult(rows: pdf.rows);
    printed = pdf.printed;
    givenEnd ??= pdf.periodEnd;
    givenStart ??= pdf.periodStart ?? await _startAfterPrevious(dao, source, givenEnd);
  } else {
    parse = parseStatementTable(
      setup.table,
      setup.template,
      accountCurrency: account.currency,
      preferDayFirst: preferDayFirst,
      locale: locale,
      words: words,
    );
  }
  StatementPeriod? period = statementPeriod(parse.rows, start: givenStart, end: givenEnd);
  DateTime today = DateTime.now();
  DateTime start = period?.start ?? DateTime(today.year, today.month, today.day);
  DateTime end = period?.end ?? start;
  StatementTotalsResult totals = checkStatementTotals(
    parse.rows,
    printed: printed,
    periodStart: start,
    periodEnd: end,
    decimals: decimals,
  );
  ExternalImport? previous = await dao.importBefore(source.externalSourcePk, start);
  double? opening = totals.openingBalance;
  StatementChain? chain = previous?.closingBalance == null || opening == null
      ? null
      : StatementChain(
          previous: previous!,
          chained: statementChains(previous.closingBalance!, opening, decimals: decimals),
        );
  return StatementPreview(
    parse: parse,
    totals: totals,
    periodStart: start,
    periodEnd: end,
    sameFile: await dao.importWithFile(source.externalSourcePk, file.sha256),
    chain: chain,
    pdfIssues: pdf?.issues ?? const [],
  );
}

// What importing a previewed statement does.
class StatementEffect {
  const StatementEffect({required this.effect, required this.awaiting});

  // What it does to the account's external transactions, with one entry per row of the statement.
  final ImportEffect effect;
  // The payments that other sources saw near the end of the period, that the statement doesn't list and that
  // may still post after it (EA-42), by date.
  final List<ExternalTransaction> awaiting;
}

// Returns the figures that an import stores. One that failed its check was accepted by the user.
ImportTotals _totalsOf(StatementTotalsResult totals) => ImportTotals(
      openingBalance: totals.openingBalance,
      closingBalance: totals.closingBalance,
      totalDebits: totals.totalDebits,
      totalCredits: totals.totalCredits,
      check: totals.check == ExternalTotalsCheck.failed ? ExternalTotalsCheck.acceptedByUser : totals.check,
    );

// Returns what importing a previewed statement would do, without what the user left out. Nothing is written.
Future<StatementEffect> tryStatement(
  FinanceDatabase db, {
  required ExternalAccount account,
  required ExternalSource source,
  required StatementPreview preview,
  ImportChoices choices = ImportChoices.all,
}) async {
  // A statement without rows can't be imported.
  ImportEffect effect = preview.hasRows
      ? await ExternalImporter(db).tryOut(
          ExternalImportRequest(
            accountPk: account.externalAccountPk,
            sourcePk: source.externalSourcePk,
            rows: preview.parse.rows,
            periodStart: preview.periodStart,
            periodEnd: preview.periodEnd,
            complete: true,
            choices: choices,
            totals: _totalsOf(preview.totals),
          ),
          linkedAfter: () => linkedByMatching(db, account.externalAccountPk),
        )
      : const ImportEffect(rows: [], others: []);
  AccountLinkState state = await loadLinkState(db, account);
  DateTime end = preview.periodEnd;
  bool mayPostLater(ExternalTransaction x) =>
      dayGap(x.eventDate, end) >= 0 &&
      dayGap(end, x.eventDate.add(Duration(days: state.postingDelay))) > 0;
  return StatementEffect(
    effect: effect,
    awaiting: [
      for (ExternalTransaction x in state.transactions.values)
        if (x.status != ExternalRowStatus.voided &&
            !confirmedByCompleteSource(x) &&
            !effect.listed.contains(x.externalTransactionPk) &&
            mayPostLater(x))
          x,
    ]..sort((a, b) => a.eventDate.compareTo(b.eventDate)),
  );
}

// Imports a previewed statement. With `saveTemplate`, the mapping of a table statement becomes the
// source's format; a PDF statement records its issuer's parser instead. When the totals failed,
// `totalsAccepted` must be true: the import is then marked "totals not verified". Matching runs with it, so that no
// page shows the new rows as unmatched in between.
Future<ExternalImportResult> importStatement(
  FinanceDatabase db, {
  required ExternalAccount account,
  required ExternalSource source,
  required StatementFile file,
  required StatementSetup setup,
  required StatementPreview preview,
  bool saveTemplate = false,
  bool totalsAccepted = false,
  ImportChoices choices = ImportChoices.all,
  ExternalImporter? importer,
}) async {
  if (preview.totalsFailed && !totalsAccepted) {
    throw StateError("The statement's totals failed and were not accepted");
  }
  ExternalAccountsDao dao = db.externalAccountsDao;
  String? templatePk = setup.savedTemplatePk;
  if (saveTemplate && !setup.isPdf) {
    templatePk = await dao.saveTableTemplate(
      source.externalSourcePk,
      templatePk: setup.savedTemplatePk,
      name: await dao.nameOf(account),
      definition: setup.template.toJson(),
    );
  }
  StatementTextTemplate? pending = setup.pendingTemplate;
  if (pending != null) {
    templatePk = await dao.saveStatementTextTemplate(
      templatePk: setup.replacesTemplatePk,
      name: pending.issuer,
      issuer: pending.issuer,
      definition: pending.toJson(),
    );
  }
  ExternalSource current = await dao.getSource(source.externalSourcePk) ?? source;
  ExternalImportRequest request = ExternalImportRequest(
      accountPk: account.externalAccountPk,
      sourcePk: source.externalSourcePk,
      rows: preview.parse.rows,
      periodStart: preview.periodStart,
      periodEnd: preview.periodEnd,
      complete: true,
      choices: choices,
      totals: _totalsOf(preview.totals),
      fileName: file.name,
      fileSha256: file.sha256,
      parserId: pending != null
          ? "$statementTextParserId:$templatePk"
          : setup.pdf?.parser.parserVersion ?? templatePk ?? statementTableParserVersion,
      keptCopy: keptCopyOf(dao.configOf(current)),
  );
  return db.transaction(() async {
    ExternalImportResult result = await (importer ?? ExternalImporter(db)).apply(request);
    if (result.importPk != null) await runMatchingForAccount(db, account.externalAccountPk);
    return result;
  });
}

// Keeps the statement file of an import when its source keeps files, and records it on the import. Returns the key of the
// file, whose upload follows, or null when the source keeps none. Throws and leaves the import as it was when the file
// can't be written, so the caller can offer Try again. The decrypted copy of a protected PDF is written by `pdfReader`
// with the password that opened the file.
Future<String?> keepStatementFile(
  FinanceDatabase db, {
  required ExternalAccount account,
  required ExternalSource source,
  required String importPk,
  required StatementFile file,
  required DateTime periodEnd,
  PdfStatementReader? pdfReader,
}) async {
  ExternalAccountsDao dao = db.externalAccountsDao;
  ExternalSource current = await dao.getSource(source.externalSourcePk) ?? source;
  ExternalKeptCopy keep = keptCopyOf(dao.configOf(current));
  if (keep == ExternalKeptCopy.none) return null;
  // CSV and XLSX files and PDFs without a security handler have no password, so the original is
  // also the decrypted copy.
  Uint8List bytes = file.bytes;
  if (keep == ExternalKeptCopy.decrypted && file.isPdf && file.protected) {
    bytes = await (pdfReader ?? statementPdfReader).decryptedCopy(
      file.bytes,
      password: file.password,
    );
  }
  String filePk = await addFile(
    db,
    bytes: bytes,
    path: statementPath(
      periodEnd: periodEnd,
      accountName: await dao.nameOf(account),
      extension: file.isPdf ? ".pdf" : file.extension,
    ),
  );
  await dao.setImportFile(importPk, namedFileFk: filePk, keptCopy: keep);
  return filePk;
}
