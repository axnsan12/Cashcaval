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
import 'package:budget/struct/dateFormats.dart';
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/recognizedLanguages.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/accountText.dart';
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

// A statement that another app shared, and its place among the statements of that share
// (docs/features/share-target.md §4).
class SharedStatement {
  const SharedStatement({
    required this.file,
    this.number = 1,
    this.count = 1,
    this.sameFormat = const {},
  });

  final StatementFile file;
  final int number;
  final int count;
  // The external accounts that have a format or an earlier statement of this kind.
  final Set<String> sameFormat;
}

// How the upload of a statement ended.
class StatementUploadResult {
  const StatementUploadResult({this.imported = false, this.changeTo});

  final bool imported;
  // The account that the user picked on the preview of a shared statement, to import it there instead.
  final ExternalAccount? changeTo;
}

// One statement on its way in: the file, its source, and the column mapping the columns page edits
// and the preview reads with.
class StatementUploadFlow {
  StatementUploadFlow({
    required this.account,
    required this.source,
    required this.file,
    required this.setup,
    required this.preferDayFirst,
    required this.words,
    this.locale,
    this.saveTemplate = false,
    this.keepChoice,
    this.pdfText,
    this.shared,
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
  // The month names that the statement's dates can have. The columns page changes their languages.
  DateWords words;
  // The copy to keep that the password prompt asked for at the source's first upload. Null when
  // the prompt didn't ask, so the preview does.
  final ExternalKeptCopy? keepChoice;
  // Whether the import stores the mapping as the source's format. The columns page sets it.
  bool saveTemplate;
  // Whether the user saw the columns page, so the preview says the columns are the user's.
  bool columnsShown = false;
  // The share that the statement came with. The preview then names the account and lets the user change it.
  final SharedStatement? shared;
  // The account that the user changed to.
  ExternalAccount? changeTo;
  bool imported = false;
}

// How the preview page closes.
enum StatementPreviewExit {
  // The user wants to change the column mapping.
  editColumns,
  // The upload is over: imported, or cancelled.
  closed,
  // The user picked another account for a shared statement.
  changeAccount,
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
  // The user typed the password already, before changing the account of a shared statement.
  if (file.password != null) {
    try {
      return UnlockedStatementPdf(
        text: await statementPdfReader.read(file.bytes, password: file.password),
        password: file.password,
      );
    } on PdfOpenException {
      file.password = null;
    }
  }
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
          accountName: shadowAccountName(context, account, listen: false),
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

// Picks a file, or takes `given`, and reads it: a PDF through its password and its issuer's parser, any
// other file as tables. Shows the reason for a file Cashcaval can't read, with Pick Another File. Returns
// null when the user stops.
Future<_ReadableFile?> _pickReadableFile(
  BuildContext context,
  ExternalAccount account, {
  StatementFile? given,
}) async {
  int decimals =
      (await database.getWalletInstanceOrNull(account.walletFk))?.decimals ?? 2;
  while (true) {
    StatementFile? file = given ?? await pickStatementFile();
    given = null;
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
// go straight to the preview. With `shared`, the upload reads that file instead of asking for one.
Future<StatementUploadResult> openStatementUpload(
  BuildContext context,
  ExternalAccount account, {
  SharedStatement? shared,
}) async {
  _ReadableFile? picked = await _pickReadableFile(
    context,
    account,
    given: shared?.file,
  );
  if (picked == null || !context.mounted) return const StatementUploadResult();
  // Whether the upload adds the account's statement source. A shared statement that isn't imported takes it
  // away again, because the user may have picked the account by mistake.
  bool newSource =
      shared != null &&
      (await database.externalAccountsDao.getSources(
        account.externalAccountPk,
      )).every((s) => s.kind != ExternalSourceKind.statement);
  if (!context.mounted) return const StatementUploadResult();
  String locale = context.locale.toString();
  bool preferDayFirst = prefersDayFirst(appStateSettings, locale);
  DateWords words = DateWords.of(recognizedLanguages(context));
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
          words: words,
        );
  if (!context.mounted) return const StatementUploadResult();
  StatementUploadFlow flow = StatementUploadFlow(
    account: account,
    source: source,
    file: picked.file,
    setup: setup,
    preferDayFirst: preferDayFirst,
    locale: locale,
    words: words,
    keepChoice: picked.keep,
    pdfText: picked.text,
    shared: shared,
  );

  await _showUpload(context, flow);
  if (newSource && !flow.imported) {
    await database.externalAccountsDao.removeSource(source.externalSourcePk);
  }
  return StatementUploadResult(imported: flow.imported, changeTo: flow.changeTo);
}

// Shows the preview, after the columns page when no saved format fits.
Future<void> _showUpload(BuildContext context, StatementUploadFlow flow) async {
  StatementPreviewExit? exit;
  if (flow.setup.isPdf || flow.setup.fromSavedTemplate) {
    exit = await pushRoute(context, StatementPreviewPage(flow: flow));
    if (!context.mounted) return;
    if (exit != StatementPreviewExit.editColumns) {
      await _afterUpload(context, flow.account, exit);
      return;
    }
  }
  exit = await pushRoute(context, StatementColumnsPage(flow: flow));
  if (context.mounted) await _afterUpload(context, flow.account, exit);
}

Future<void> _afterUpload(
  BuildContext context,
  ExternalAccount account,
  StatementPreviewExit? exit,
) async {
  if (exit != StatementPreviewExit.showTransactions) return;
  await pushRoute(context, ExternalTransactionsPage(account: account));
}
