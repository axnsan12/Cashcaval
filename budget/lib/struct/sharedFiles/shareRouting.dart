import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/iban.dart';
import 'package:budget/struct/external/issuers/issuers.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/external/statementPasswords.dart';
import 'package:budget/struct/external/statementTableParser.dart'
    show StatementTable;
import 'package:budget/struct/sharedFiles/sharedFile.dart';

// Where a shared file goes (docs/features/share-target.md §3): what a PDF is, what the files of one
// share are together, and which external account a statement belongs to. Nothing here shows a screen or
// writes to the database.

// What a shared PDF says about itself.
class ExaminedPdf {
  const ExaminedPdf({
    this.text,
    this.parser,
    this.openedBy = const {},
    this.locked = false,
    this.unreadable = false,
  });

  // Null while no known password opens the file, and for a file that doesn't open at all.
  final PdfStatementText? text;
  // The built-in or stored format that reads the PDF as a statement.
  final StatementIssuerParser? parser;
  // The external accounts whose saved password opened the file.
  final Set<String> openedBy;
  // Whether the file has a password that no account has saved.
  final bool locked;
  final bool unreadable;

  // Banks protect statements with a password, and shops don't protect receipts.
  bool get isStatement => parser != null || locked || openedBy.isNotEmpty;
}

// Reads a shared PDF: without a password, or else with the passwords saved on this device.
Future<ExaminedPdf> examinePdf(
  FinanceDatabase db,
  Uint8List bytes, {
  required PdfStatementReader reader,
  required StatementPasswords passwords,
}) async {
  PdfStatementText text;
  Set<String> openedBy = {};
  try {
    text = await reader.read(bytes);
  } on PdfOpenException catch (e) {
    if (e.problem == PdfOpenProblem.unreadable) {
      return const ExaminedPdf(unreadable: true);
    }
    PdfStatementText? opened;
    // Two accounts at one bank often have the same password.
    Map<String, bool> opens = {};
    for (ExternalAccount account in await db.externalAccountsDao.getAccounts()) {
      String? saved = await passwords.read(account.externalAccountPk);
      if (saved == null) continue;
      if (!opens.containsKey(saved)) {
        try {
          opened = await reader.read(bytes, password: saved);
          opens[saved] = true;
        } on PdfOpenException {
          opens[saved] = false;
        }
      }
      if (opens[saved]!) openedBy.add(account.externalAccountPk);
    }
    if (opened == null) return const ExaminedPdf(locked: true);
    text = opened;
  }
  return ExaminedPdf(
    text: text,
    openedBy: openedBy,
    parser: issuerParserFor(
      text,
      parsers: [
        ...statementIssuerParsers,
        ...await savedStatementTextParsers(db),
      ],
    ),
  );
}

enum ShareRoute {
  // Every file goes to the statement import, one after another.
  statements,
  // The user decides: scan, attach, or import when there is no image among the files.
  ask,
  // Photos came together with statements.
  mixed,
  // No file is of a kind that Cashcaval reads.
  unsupported,
}

// Returns where the files of a share go. Files of other kinds don't count: the caller leaves them out.
ShareRoute routeOfShare(
  List<SharedFile> files,
  Map<SharedFile, ExaminedPdf> pdfs,
) {
  bool any(SharedFileKind kind) => files.any((file) => file.kind == kind);
  bool images = any(SharedFileKind.image);
  bool statements =
      any(SharedFileKind.table) || pdfs.values.any((pdf) => pdf.isStatement);
  if (images && statements) return ShareRoute.mixed;
  if (statements) return ShareRoute.statements;
  if (images || any(SharedFileKind.pdf)) return ShareRoute.ask;
  return ShareRoute.unsupported;
}

// Which external account a shared statement belongs to.
class StatementAccountGuess {
  const StatementAccountGuess({this.accountPk, this.sameFormat = const {}});

  // The account that the file names. Null when the user has to pick one.
  final String? accountPk;
  // The accounts that have a format or an earlier statement of this kind.
  final Set<String> sameFormat;
}

// Returns whether the first IBAN in `text` is `iban`. A statement prints its own account's IBAN first, and
// can print the user's other accounts further down, in transfers between them.
bool firstIbanIs(String text, String iban) {
  RegExp space = RegExp(r'\s');
  String wanted = iban.replaceAll(space, "").toUpperCase();
  if (wanted.isEmpty) return false;
  RegExp characters = RegExp(r'(?:[A-Z0-9]\s*){4,34}');
  for (RegExpMatch start in RegExp(r'\b[A-Z]{2}\d{2}').allMatches(text)) {
    // Runs on into the words after a short IBAN, so only its start counts.
    String printed = characters
        .matchAsPrefix(text, start.start)![0]!
        .replaceAll(space, "");
    if (printed.startsWith(wanted)) return true;
    if (startsWithIban(printed)) return false;
  }
  return false;
}

// Finds the account of a shared statement. The first of these that names exactly one account decides:
// the account that imported the same file; the accounts whose saved password opened the PDF, or whose
// IBAN it prints first; the accounts with a format or an earlier statement of this kind.
Future<StatementAccountGuess> guessStatementAccount(
  FinanceDatabase db, {
  required StatementFile file,
  List<StatementTable>? tables,
  ExaminedPdf? pdf,
}) async {
  ExternalAccountsDao dao = db.externalAccountsDao;
  Set<String> sameFile = {};
  Set<String> named = {...?pdf?.openedBy};
  Set<String> sameFormat = {};
  String? format = pdf?.parser == null ? null : _formatOf(pdf!.parser!.parserVersion);
  for (ExternalAccount account in await dao.getAccounts()) {
    String pk = account.externalAccountPk;
    if (pdf?.text != null &&
        account.iban != null &&
        firstIbanIs(pdf!.text!.text, account.iban!)) {
      named.add(pk);
    }
    ExternalSource? source = (await dao.getSources(
      pk,
    )).where((s) => s.kind == ExternalSourceKind.statement).firstOrNull;
    if (source == null) continue;
    if (await dao.importWithFile(source.externalSourcePk, file.sha256) != null) {
      sameFile.add(pk);
    }
    if (tables != null && await savedStatementSetup(db, source, tables) != null) {
      sameFormat.add(pk);
    }
    if (format != null &&
        (await dao.statementParsersOf(source.externalSourcePk)).any(
          (parser) => _formatOf(parser) == format,
        )) {
      sameFormat.add(pk);
    }
  }
  for (Set<String> found in [sameFile, named, sameFormat]) {
    if (found.length == 1) {
      return StatementAccountGuess(
        accountPk: found.single,
        sameFormat: sameFormat,
      );
    }
  }
  return StatementAccountGuess(sameFormat: sameFormat);
}

// The format in a parser's ID, without the version of a built-in parser: "uniCredit" for "uniCredit@2".
String _formatOf(String parserId) => parserId.split("@").first;
