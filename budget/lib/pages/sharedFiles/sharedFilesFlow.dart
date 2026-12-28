import 'package:budget/database/generatePreviewData.dart'
    show checkLockedFeatureIfInDemoMode;
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/newRowPrompt.dart' show newRowPrompts;
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/pages/receiptReviewPage.dart'
    show receiptScanAttachPhotoSetting;
import 'package:budget/pages/sharedFiles/filesToAttach.dart';
import 'package:budget/pages/sharedFiles/sharedFileSheet.dart';
import 'package:budget/pages/sharedFiles/statementAccountSheet.dart';
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature, loadLinkedAiProviders, showsAiFeature;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/pdfiumText.dart' show statementPdfReader;
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/external/statementPasswords.dart';
import 'package:budget/struct/external/statementTableParser.dart'
    show StatementTable;
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/sharedFiles/shareRouting.dart';
import 'package:budget/struct/sharedFiles/sharedFile.dart';
import 'package:budget/struct/sharedFiles/sharedFilesBridge.dart';
import 'package:budget/struct/sharedFiles/sharedFilesInbox.dart';
import 'package:budget/widgets/aiFeatureGate.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/receiptScanFlow.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// What the user sees after sharing files with Cashcaval (docs/features/share-target.md): the sheets SH-01 to
// SH-03, then the statement import, the receipt scan or a new transaction, which take the files over.

// Opens shared files once the app is ready for them. The app's lock, its navigator and its startup tell it
// when to look.
SharedFilesInbox sharedFilesInbox = SharedFilesInbox(
  bridge: const AndroidSharedFiles(),
  open: openShare,
  // Questions about new bank rows come after the share.
  onIdle: () => newRowPrompts.schedule(),
);

// Shows what a share needs and completes when the user is done with it.
Future<void> openShare(BuildContext context, Share share) async {
  List<SharedFile> files = [
    for (SharedFile file in share.files)
      if (file.kind != SharedFileKind.other) file,
  ];
  if (files.isEmpty) {
    await _refuse(
      context,
      title: share.files.isEmpty
          ? "shared-files-unavailable".tr()
          : "statement-upload-refused-title".tr(),
      description: share.files.isNotEmpty
          ? "shared-files-unsupported".tr()
          : share.unreadable == 0 && share.tooLarge > 0
          ? "shared-files-too-large".tr()
          : "shared-files-unavailable-description".tr(),
    );
    return;
  }
  if (share.missing > 0 || files.length < share.files.length) {
    openSnackbar(
      SnackbarMessage(
        title: "shared-files-left-out".tr(),
        description: "shared-files-left-out-description".tr(),
        icon: externalIcon(Icons.info_outlined, Icons.info_rounded),
      ),
    );
  }

  Map<SharedFile, ExaminedPdf> pdfs = {};
  if (files.any((file) => file.kind == SharedFileKind.pdf)) {
    dynamic examined = await openLoadingPopupTryCatch(
      () => _examinePdfs(files),
      context: context,
    );
    if (examined is! Map<SharedFile, ExaminedPdf> || !context.mounted) return;
    pdfs = examined;
  }
  switch (routeOfShare(files, pdfs)) {
    case ShareRoute.statements:
      await _importStatements(context, files, pdfs);
    case ShareRoute.ask:
      await _ask(context, files, pdfs);
    case ShareRoute.mixed:
      await _refuse(
        context,
        title: "shared-files-mixed".tr(),
        description: "shared-files-mixed-description".tr(),
      );
    case ShareRoute.unsupported:
      return;
  }
}

Future<Map<SharedFile, ExaminedPdf>> _examinePdfs(
  List<SharedFile> files,
) async => {
  for (SharedFile file in files)
    if (file.kind == SharedFileKind.pdf)
      file: await examinePdf(
        database,
        file.bytes,
        reader: statementPdfReader,
        passwords: statementPasswords,
      ),
};

Future<void> _refuse(
  BuildContext context, {
  required String title,
  String? subtitle,
  required String description,
}) => openPopup(
  context,
  icon: externalIcon(Icons.description_outlined, Icons.description_rounded),
  title: title,
  subtitle: subtitle,
  description: description,
  onSubmitLabel: "ok".tr(),
  onSubmit: () => popRoute(context),
);

// SH-01 and SH-02. A photo that can't be read for a scan brings the sheet back, so the user can still attach
// it.
Future<void> _ask(
  BuildContext context,
  List<SharedFile> files,
  Map<SharedFile, ExaminedPdf> pdfs,
) async {
  // Photos can only be attached when receipt scans were turned off, so there is nothing to ask.
  bool onlyAttach = !showsAiFeature(AiFeature.receiptScan) && !SharedFileSheet.canImportAll(files);
  while (true) {
    bool hasKey = (await loadLinkedAiProviders()).isNotEmpty;
    if (!context.mounted) return;
    dynamic choice = onlyAttach
        ? SharedFileChoice.newTransaction
        : await openBottomSheet(
            context,
            fullSnap: true,
            SharedFileSheet(
              files: files,
              hasAiKey: hasKey,
              offersScan: showsAiFeature(AiFeature.receiptScan),
              pages: files.length == 1 ? pdfs[files.single]?.text?.pages.length : null,
            ),
          );
    if (choice is! SharedFileChoice || !context.mounted) return;
    switch (choice) {
      case SharedFileChoice.importStatement:
        await _importStatements(context, files, pdfs);
        return;
      case SharedFileChoice.newTransaction:
        // Attachments go to Drive, which the demo doesn't have.
        if (await checkLockedFeatureIfInDemoMode(context) != true) return;
        if (!context.mounted) return;
        await pushRoute(
          context,
          AddTransactionPage(
            routesToPopAfterDelete: RoutesToPopAfterDelete.None,
            sharedFiles: files,
          ),
        );
        return;
      case SharedFileChoice.scanReceipt:
        bool on = await checkAiFeature(context, AiFeature.receiptScan);
        if (!context.mounted) return;
        if (!on) continue;
        ReceiptPhotoSet? photos = await prepareReceiptPhotos(context, [
          for (SharedFile file in files) file.toReceipt(),
        ]);
        if (!context.mounted) return;
        if (photos == null) continue;
        // A scan that ends before its review leaves the files to attach, unless the user keeps receipts out
        // of the attachments.
        await openReceiptScanEditor(
          photos: photos,
          filesToAttach: appStateSettings[receiptScanAttachPhotoSetting] == false
              ? null
              : FilesToAttach(files),
        );
        return;
    }
  }
}

// Imports the statements one after another. After one that the user didn't import, asks whether to go on
// with the next.
Future<void> _importStatements(
  BuildContext context,
  List<SharedFile> files,
  Map<SharedFile, ExaminedPdf> pdfs,
) async {
  for (int i = 0; i < files.length; i++) {
    bool imported = await _importStatement(
      context,
      files[i].toStatement(),
      pdfs[files[i]],
      number: i + 1,
      count: files.length,
    );
    if (!context.mounted) return;
    int left = files.length - 1 - i;
    if (imported || left == 0) continue;
    bool? next = await openPopup<bool>(
      context,
      icon: externalIcon(Icons.description_outlined, Icons.description_rounded),
      title: externalCount("shared-statements-left", left),
      onSubmitLabel: "shared-next-statement".tr(),
      onSubmit: () => popRoute(context, true),
      onCancelLabel: "shared-stop".tr(),
      onCancel: () => popRoute(context, false),
    );
    if (next != true || !context.mounted) return;
  }
}

// Imports one shared statement: finds its account, or asks for it, and opens the upload there. Returns
// whether it was imported.
Future<bool> _importStatement(
  BuildContext context,
  StatementFile file,
  ExaminedPdf? pdf, {
  required int number,
  required int count,
}) async {
  List<StatementTable>? tables;
  try {
    if (pdf?.unreadable == true) {
      throw const StatementFileException(StatementFileProblem.unreadablePdf);
    }
    if (pdf == null) tables = readStatementTables(file);
  } on StatementFileException catch (e) {
    await _refuse(
      context,
      title: "statement-upload-refused-title".tr(),
      subtitle: file.name,
      description: statementFileProblemMessage(e.problem),
    );
    return false;
  }
  StatementAccountGuess guess = await guessStatementAccount(
    database,
    file: file,
    tables: tables,
    pdf: pdf,
  );
  ExternalAccount? account = guess.accountPk == null
      ? null
      : await database.externalAccountsDao.getAccount(guess.accountPk!);
  if (!context.mounted) return false;
  account ??= await pickStatementAccount(
    context,
    fileName: file.name,
    sameFormat: guess.sameFormat,
  );
  while (account != null && context.mounted) {
    StatementUploadResult result = await openStatementUpload(
      context,
      account,
      shared: SharedStatement(
        file: file,
        number: number,
        count: count,
        sameFormat: guess.sameFormat,
      ),
    );
    if (result.changeTo == null) return result.imported;
    account = result.changeTo;
  }
  return false;
}
