import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/statementColumnsPage.dart';
import 'package:budget/pages/external/statementPasswordSheet.dart';
import 'package:budget/pages/external/statementPreviewPage.dart';
import 'package:budget/pages/external/statementTemplateFlow.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/issuers/issuers.dart'
    show PdfStatementParse, StatementIssuerParser, statementIssuerParsers;
import 'package:budget/struct/external/pdfText.dart'
    show PdfOpenException, PdfStatementText;
import 'package:budget/struct/external/pdfiumText.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/external/statementDiagnostics.dart';
import 'package:budget/struct/external/statementPasswords.dart';
import 'package:budget/struct/external/statementTableParser.dart'
    show StatementTable;
import 'package:budget/struct/external/statementTextTemplate.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/importCSVDateFormat.dart' show csvPreferDayFirst;
import 'package:budget/widgets/openPopup.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

// The statement upload of an external account (docs/features/external-accounts.md §5.4, EA-07 to
// EA-11): pick a file, read it, map its columns when no saved format fits, preview and import. A
// PDF opens with the account's saved password or the password prompt, and its issuer's parser
// reads it.

// The file types the picker offers. .xls files and PDFs in an unknown layout are refused with a
// message after picking, so the user learns what to do instead.
const List<String> statementFileExtensions = ["csv", "xlsx", "xls", "pdf"];

// Opens the device's file picker. Returns null when the user picks nothing.
Future<StatementFile?> pickStatementFileFromDevice() async {
  PlatformFile? picked = await FilePicker.pickFile(
    type: FileType.custom,
    allowedExtensions: statementFileExtensions,
  );
  if (picked == null) return null;
  return StatementFile(name: picked.name, bytes: await picked.readAsBytes());
}

// The picker the upload calls. Tests replace it with one that returns files they made.
Future<StatementFile?> Function() pickStatementFile =
    pickStatementFileFromDevice;

// Returns the message for a file Cashcaval can't read as a statement (§5.9).
String statementFileProblemMessage(StatementFileProblem problem) =>
    switch (problem) {
      StatementFileProblem.pdfNotSupported =>
        "statement-upload-pdf-not-supported".tr(),
      StatementFileProblem.unreadablePdf => "statement-pdf-unreadable".tr(),
      StatementFileProblem.legacyXls => "statement-upload-legacy-xls".tr(),
      StatementFileProblem.encryptedXlsx =>
        "statement-upload-encrypted-xlsx".tr(),
      StatementFileProblem.unreadable => "statement-upload-unreadable".tr(),
    };

// One statement on its way in: the file, its source, and the column mapping the columns page edits
// and the preview reads with.
class StatementUploadFlow {
  StatementUploadFlow({
    required this.account,
    required this.source,
    required this.file,
    required this.setup,
    required this.preferDayFirst,
    this.locale,
    this.saveTemplate = false,
    this.keepChoice,
    this.pdfText,
  });

  final ExternalAccount account;
  final ExternalSource source;
  final StatementFile file;
  // The preview replaces it when Gemini drafts a new layout for the statement.
  StatementSetup setup;
  // The text of a PDF statement. Null for a table statement.
  final PdfStatementText? pdfText;
  // How ambiguous text dates read when the mapping has no date format.
  final bool preferDayFirst;
  final String? locale;
  // The copy to keep that the password prompt asked for at the source's first upload. Null when
  // the prompt didn't ask, so the preview does.
  final ExternalKeptCopy? keepChoice;
  // Whether the import stores the mapping as the source's format. The columns page sets it.
  bool saveTemplate;
  // Whether the user saw the columns page, so the preview says the columns are the user's.
  bool columnsShown = false;
}

// How the preview page closes.
enum StatementPreviewExit {
  // The user wants to change the column mapping.
  editColumns,
  // The upload is over: imported, or cancelled.
  closed,
  // The upload is over and the user asked for the account's external transactions.
  showTransactions,
}

// A picked file that the upload can read: the tables of a CSV or XLSX statement, or what the
// issuer's parser read from a PDF statement.
class _ReadableFile {
  _ReadableFile.tables(this.file, List<StatementTable> this.tables)
    : pdf = null,
      text = null,
      keep = null,
      pendingTemplate = null;
  _ReadableFile.pdf(
    this.file,
    PdfStatementParse this.pdf,
    PdfStatementText this.text, {
    this.keep,
    this.pendingTemplate,
  }) : tables = null;

  final StatementFile file;
  final List<StatementTable>? tables;
  final PdfStatementParse? pdf;
  final PdfStatementText? text;
  // The copy to keep that the password prompt asked for.
  final ExternalKeptCopy? keep;
  // A template Gemini drafted for this statement, stored when the import is confirmed.
  final StatementTextTemplate? pendingTemplate;
}

// Opens a PDF statement of `account`: the saved password first, then the password prompt (EA-07),
// which offers the copy to keep when the account's statement source has no setting for it yet.
// Returns null when the user cancelled the prompt. Throws StatementFileException(unreadablePdf)
// for a file that doesn't open as a PDF.
Future<UnlockedStatementPdf?> _unlockPdf(
  BuildContext context,
  ExternalAccount account,
  StatementFile file,
) async {
  ExternalAccountsDao dao = database.externalAccountsDao;
  ExternalSource? source = (await dao.getSources(
    account.externalAccountPk,
  )).where((s) => s.kind == ExternalSourceKind.statement).firstOrNull;
  bool askKeep =
      source == null || !dao.configOf(source).containsKey("keepFiles");
  try {
    return await unlockStatementPdf(
      reader: statementPdfReader,
      passwords: statementPasswords,
      externalAccountPk: account.externalAccountPk,
      bytes: file.bytes,
      ask: (prompt) async {
        if (!context.mounted) return null;
        return openStatementPasswordSheet(
          context,
          accountName: account.name,
          fileName: file.name,
          prompt: prompt,
          askKeep: askKeep,
        );
      },
    );
  } on PdfOpenException {
    throw const StatementFileException(StatementFileProblem.unreadablePdf);
  }
}

// Picks a file and reads it: a PDF through its password and its issuer's parser, any other file
// as tables. Shows the reason for a file Cashcaval can't read, with Pick Another File. Returns null
// when the user stops.
Future<_ReadableFile?> _pickReadableFile(
  BuildContext context,
  ExternalAccount account,
) async {
  int decimals =
      (await database.getWalletInstanceOrNull(account.walletFk))?.decimals ?? 2;
  while (true) {
    StatementFile? file = await pickStatementFile();
    if (file == null) return null;
    try {
      if (file.isPdf) {
        if (!context.mounted) return null;
        UnlockedStatementPdf? unlocked = await _unlockPdf(
          context,
          account,
          file,
        );
        if (unlocked == null) return null;
        file.password = unlocked.password;
        file.protected = unlocked.text.protected;
        List<StatementIssuerParser> saved = await savedStatementTextParsers(
          database,
        );
        try {
          return _ReadableFile.pdf(
            file,
            readPdfStatement(unlocked.text, saved: saved),
            unlocked.text,
            keep: unlocked.keep,
          );
        } on StatementFileException catch (e) {
          if (e.problem != StatementFileProblem.pdfNotSupported) rethrow;
          if (!context.mounted) return null;
          StatementLayoutResult? layout = await resolveUnknownStatementLayout(
            context,
            StatementReadAttempt.unknownLayout(
              file: file,
              text: unlocked.text,
              builtInParsers: [for (var p in statementIssuerParsers) p.id],
              savedTemplates: saved.length,
              decimals: decimals,
            ),
          );
          if (layout == null) return null;
          if (layout.pickAnother) continue;
          return _ReadableFile.pdf(
            file,
            layout.parse!,
            unlocked.text,
            keep: unlocked.keep,
            pendingTemplate: layout.template,
          );
        }
      }
      return _ReadableFile.tables(file, readStatementTables(file));
    } on StatementFileException catch (e) {
      if (!context.mounted) return null;
      if (e.problem == StatementFileProblem.unreadablePdf) {
        bool another = await offerUnreadableStatement(
          context,
          StatementReadAttempt.unreadable(file: file, cause: e.toString()),
        );
        if (!another || !context.mounted) return null;
        continue;
      }
      bool? again = await openPopup<bool>(
        context,
        icon: externalIcon(
          Icons.description_outlined,
          Icons.description_rounded,
        ),
        title: "statement-upload-refused-title".tr(),
        subtitle: file.name,
        description: statementFileProblemMessage(e.problem),
        onSubmitLabel: "statement-upload-pick-another".tr(),
        onSubmit: () => popRoute(context, true),
        onCancelLabel: "cancel".tr(),
        onCancel: () => popRoute(context, false),
      );
      if (again != true || !context.mounted) return null;
    }
  }
}

// Opens the statement upload of an external account: pick a file, map its columns, preview and
// import (EA-07 to EA-11). A format saved for the account and a PDF that a built-in parser reads
// go straight to the preview.
Future<void> openStatementUpload(
  BuildContext context,
  ExternalAccount account,
) async {
  _ReadableFile? picked = await _pickReadableFile(context, account);
  if (picked == null || !context.mounted) return;
  String locale = context.locale.toString();
  bool preferDayFirst = csvPreferDayFirst(appStateSettings, locale);
  ExternalSource source = await database.externalAccountsDao.sourceOfKind(
    account.externalAccountPk,
    ExternalSourceKind.statement,
    label: "external-source-statements".tr(),
  );
  PdfStatementParse? pdf = picked.pdf;
  StatementSetup setup = pdf != null
      ? StatementSetup.pdf(pdf, pendingTemplate: picked.pendingTemplate)
      : await setupStatement(
          database,
          source,
          picked.tables!,
          preferDayFirst: preferDayFirst,
          locale: locale,
        );
  if (!context.mounted) return;
  StatementUploadFlow flow = StatementUploadFlow(
    account: account,
    source: source,
    file: picked.file,
    setup: setup,
    preferDayFirst: preferDayFirst,
    locale: locale,
    keepChoice: picked.keep,
    pdfText: picked.text,
  );

  StatementPreviewExit? exit;
  if (setup.isPdf) {
    exit = await pushRoute(context, StatementPreviewPage(flow: flow));
    if (context.mounted) await _afterUpload(context, account, exit);
    return;
  }
  if (setup.fromSavedTemplate) {
    exit = await pushRoute(context, StatementPreviewPage(flow: flow));
    if (exit != StatementPreviewExit.editColumns) {
      if (context.mounted) await _afterUpload(context, account, exit);
      return;
    }
    if (!context.mounted) return;
  }
  exit = await pushRoute(context, StatementColumnsPage(flow: flow));
  if (context.mounted) await _afterUpload(context, account, exit);
}

Future<void> _afterUpload(
  BuildContext context,
  ExternalAccount account,
  StatementPreviewExit? exit,
) async {
  if (exit != StatementPreviewExit.showTransactions) return;
  await pushRoute(context, ExternalTransactionsPage(account: account));
}
