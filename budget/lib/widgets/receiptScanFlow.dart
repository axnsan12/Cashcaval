import 'package:budget/struct/depositsCategory.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart' show addAssociatedTitles;
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/pages/geminiSettingsPage.dart';
import 'package:budget/pages/receiptReviewPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/gemini/geminiSettings.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/askGeminiSheet.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

// The receipt scan from the user's tap to the filled editor: pick photos, ask before sending, read
// the receipt, review it, and fill the composite. Gemini is called only after the user sends.

const String receiptScanShareCategoriesSetting = "receiptScanShareCategories";
const String _shareCategoriesOption = "share-categories";

// What a finished scan leaves for the editor: the photos to attach when the composite is saved.
class ReceiptScanOutcome {
  const ReceiptScanOutcome({
    required this.photos,
    this.originals = const [],
    this.compress = false,
  });

  // Empty when the user turned "Attach the photo" off.
  final List<GeminiAttachment> photos;

  // The files as the user picked them, in the order of photos. Compression starts from these.
  final List<PickedReceiptFile> originals;

  // Whether the user ticked Compress on the review page.
  final bool compress;
}

// Runs a receipt scan into `draft`. Fills the draft's items when the user takes them and returns
// the photos to attach; returns null when the user stops on the way. Nothing in the draft changes
// before "Use Items".
Future<ReceiptScanOutcome?> scanReceiptInto(
    BuildContext context, CompositeDraft draft) async {
  while (context.mounted) {
    ReceiptPhotoSource? source = await pickReceiptSource(context);
    if (source == null || !context.mounted) return null;

    List<PickedReceiptFile> files;
    try {
      files = await receiptFilesPicker(source);
    } catch (e) {
      openSnackbar(SnackbarMessage(
        title: "error-getting-photo".tr(),
        description: e.toString(),
        icon: _icon(Icons.warning_outlined, Icons.warning_rounded),
      ));
      return null;
    }
    if (files.isEmpty || !context.mounted) return null;

    List<GeminiAttachment>? photos = await _preparePhotos(context, files);
    if (photos == null || !context.mounted) return null;

    List<TransactionCategory> categories =
        await database.getAllCategories(includeSubCategories: true);
    ReceiptCategoryKeys keys = ReceiptCategoryKeys.of(categories);
    if (!context.mounted) return null;
    GeminiRequest? request = await confirmGeminiRequest(
      context,
      subtitle: "scan-receipt".tr(),
      instructionsSummary: "receipt-instructions-summary".tr(),
      attachmentsNote:
          "receipt-photos-note".tr(args: [receiptPhotoMaxSide.toString()]),
      offerDontAskAgain: true,
      options: [
        if (!keys.isEmpty)
          GeminiSendOption(
            key: _shareCategoriesOption,
            title: "share-category-names".tr(),
            description: "share-category-names-description".tr(),
            initialValue:
                appStateSettings[receiptScanShareCategoriesSetting] != false,
          ),
      ],
      buildRequest: (options) => buildReceiptRequest(
        photos,
        categories: options[_shareCategoriesOption] == true ? keys : null,
        model: currentGeminiModel(),
        categoriesLabel: "gemini-category-names".tr(),
      ),
    );
    if (request == null || !context.mounted) return null;
    bool shared = request.data.isNotEmpty;
    if (!keys.isEmpty &&
        shared != (appStateSettings[receiptScanShareCategoriesSetting] != false)) {
      await updateSettings(receiptScanShareCategoriesSetting, shared,
          updateGlobalState: false);
    }

    _SendOutcome? sent = await openBottomSheet(
      context,
      _ReadingReceiptSheet(response: geminiClient.send(request)),
    );
    if (sent == null || !context.mounted) return null;
    if (sent.error is GeminiException) {
      await _showGeminiError(context, sent.error as GeminiException, request);
      return null;
    }

    ReceiptScanResult result;
    try {
      if (sent.error != null) throw sent.error!;
      result = parseReceipt(sent.response!.json);
    } on ReceiptParseException catch (e) {
      bool rescan = await _askToRescan(context, e);
      if (rescan) continue;
      return null;
    }
    if (!context.mounted) return null;

    ReceiptCategoryChoice? deposits = await _depositsChoice(result, categories);
    if (!context.mounted) return null;
    ReceiptCategoryChoice? fallback = await _fallbackCategory(draft);
    List<ReceiptTitleRule> rules = await _titleRules(categories);
    if (!context.mounted) return null;

    dynamic review = await pushRoute(
      context,
      ReceiptReviewPage(
        result: result,
        request: request,
        draft: draft,
        keys: shared ? keys : null,
        rules: rules,
        fallback: fallback,
        deposits: deposits,
      ),
    );
    if (review is! ReceiptReviewResult) return null;
    if (review.rescan) continue;

    applyReceiptToDraft(
      draft,
      review.items!,
      result: result,
      date: review.date,
      restCategory: review.restCategory,
    );
    await _learnTitles(review.learned, categories);
    return ReceiptScanOutcome(
      photos: review.attachPhotos ? photos : const [],
      originals: review.attachPhotos ? files : const [],
      compress: review.compressPhotos,
    );
  }
  return null;
}

// Opens a new composite in the selected account and starts a receipt scan in it.
Future<void> openReceiptScanEditor() async {
  await pushRoute(
    null,
    CompositeTransactionPage(
      draft: CompositeDraft(
        walletPk: appStateSettings["selectedWalletPk"],
        date: DateTime.now(),
      ),
      startWithScan: true,
    ),
  );
}

IconData _icon(IconData outlined, IconData rounded) =>
    appStateSettings["outlinedIcons"] == true ? outlined : rounded;

// Asks where the photos come from. The camera is not offered on the web.
Future<ReceiptPhotoSource?> pickReceiptSource(BuildContext context) async {
  dynamic result = await openBottomSheet(
    context,
    PopupFramework(
      title: "scan-receipt".tr(),
      subtitle: "scan-receipt-description"
          .tr(args: [receiptPhotoLimit.toString()]),
      child: Column(
        children: [
          if (!kIsWeb)
            _SourceButton(
              key: const ValueKey("receipt-source-camera"),
              label: "take-photo".tr(),
              icon: _icon(Icons.camera_alt_outlined, Icons.camera_alt_rounded),
              source: ReceiptPhotoSource.camera,
            ),
          _SourceButton(
            key: const ValueKey("receipt-source-gallery"),
            label: "select-photos".tr(),
            icon: _icon(Icons.photo_library_outlined, Icons.photo_library_rounded),
            source: ReceiptPhotoSource.gallery,
          ),
          _SourceButton(
            key: const ValueKey("receipt-source-file"),
            label: "select-file".tr(),
            icon: _icon(Icons.file_open_outlined, Icons.file_open_rounded),
            source: ReceiptPhotoSource.file,
          ),
        ],
      ),
    ),
  );
  return result is ReceiptPhotoSource ? result : null;
}

class _SourceButton extends StatelessWidget {
  const _SourceButton({
    required this.label,
    required this.icon,
    required this.source,
    super.key,
  });

  final String label;
  final IconData icon;
  final ReceiptPhotoSource source;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 13),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButtonStacked(
              filled: false,
              alignStart: true,
              alignBeside: true,
              padding:
                  EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 20),
              text: label,
              iconData: icon,
              onTap: () => popRoute(context, source),
            ),
          ),
        ],
      ),
    );
  }
}

// Prepares the photos behind a loading popup. Returns null after telling the user when one can't be
// read.
Future<List<GeminiAttachment>?> _preparePhotos(
    BuildContext context, List<PickedReceiptFile> files) async {
  Object? failure;
  dynamic prepared = await openLoadingPopupTryCatch(
    () => prepareReceiptFiles(files),
    context: context,
    onError: (e) => failure = e,
  );
  if (prepared is List<GeminiAttachment>) return prepared;
  if (context.mounted) {
    await openPopup(
      context,
      icon: _icon(Icons.broken_image_outlined, Icons.broken_image_rounded),
      title: "couldnt-open-photo".tr(),
      description: failure is ReceiptPhotoException
          ? (failure as ReceiptPhotoException).name
          : failure?.toString(),
      onSubmitLabel: "ok".tr(),
      onSubmit: () => popRoute(context),
    );
  }
  return null;
}

Future<void> _showGeminiError(
    BuildContext context, GeminiException error, GeminiRequest request) {
  return openPopup(
    context,
    icon: _icon(Icons.error_outline, Icons.error_rounded),
    title: "receipt-scan-failed".tr(),
    description: error.message(model: request.model),
    onSubmitLabel: error.fixInSettings ? "open-gemini-settings".tr() : "ok".tr(),
    onSubmit: () {
      popRoute(context);
      if (error.fixInSettings) pushRoute(context, GeminiSettingsPage());
    },
    onCancelLabel: error.fixInSettings ? "cancel".tr() : null,
    onCancel: error.fixInSettings ? () => popRoute(context) : null,
  );
}

// Tells the user the photo showed no receipt Gemini could read. Returns whether to scan again.
Future<bool> _askToRescan(
    BuildContext context, ReceiptParseException error) async {
  bool rescan = false;
  await openPopup(
    context,
    icon: _icon(Icons.receipt_long_outlined, Icons.receipt_long_rounded),
    title: "couldnt-read-receipt".tr(),
    description: "couldnt-read-receipt-description".tr(),
    onSubmitLabel: "rescan".tr(),
    onSubmit: () {
      rescan = true;
      popRoute(context);
    },
    onCancelLabel: "cancel".tr(),
    onCancel: () => popRoute(context),
  );
  return rescan;
}

// The Deposits category when the user has one: the one linked transactions creates, or else a main
// category named Deposits in English or in the app's language.
ReceiptCategoryChoice? depositsCategoryIn(List<TransactionCategory> categories) {
  Iterable<TransactionCategory> mains =
      categories.where((c) => c.mainCategoryPk == null && !c.archived);
  TransactionCategory? found =
      mains.where((c) => c.categoryPk == depositsCategoryPk).firstOrNull;
  found ??= mains.where(isDepositsCategory).firstOrNull;
  return found == null ? null : ReceiptCategoryChoice(found.categoryPk);
}

// The category for the receipt's deposit and deposit refund lines. Cashcaval's Deposits category comes
// with the subcategory of the newest deposit item from the same merchant.
Future<ReceiptCategoryChoice?> _depositsChoice(
    ReceiptScanResult result, List<TransactionCategory> categories) async {
  ReceiptCategoryChoice? choice = depositsCategoryIn(categories);
  bool hasDeposits = result.lines.any((line) =>
      line.kind == ReceiptLineKind.deposit ||
      line.kind == ReceiptLineKind.depositRefund);
  if (!hasDeposits || choice?.categoryPk != depositsCategoryPk) return choice;
  String? sub = await lastDepositSubcategoryOf(database, result.merchant ?? "");
  return sub == null ? choice : ReceiptCategoryChoice(depositsCategoryPk, sub);
}

// The category for lines that nothing else places: the Not itemized category of the draft, its
// first item's, or the category of the newest expense.
Future<ReceiptCategoryChoice?> _fallbackCategory(CompositeDraft draft) async {
  if (draft.restCategoryPk != null) {
    return ReceiptCategoryChoice(
        draft.restCategoryPk!, draft.restSubCategoryPk);
  }
  CompositeItemDraft? first =
      draft.items.where((i) => !i.isTransfer && i.categoryPk != null).firstOrNull;
  if (first != null) {
    return ReceiptCategoryChoice(first.categoryPk!, first.subCategoryPk);
  }
  Transaction? newest = await (database.select(database.transactions)
        ..where((t) =>
            t.categoryFk.equals(balanceCorrectionCategoryPk).not() &
            t.income.equals(false))
        ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)])
        ..limit(1))
      .getSingleOrNull();
  return newest == null
      ? null
      : ReceiptCategoryChoice(newest.categoryFk, newest.subCategoryFk);
}

// The user's associated titles as rules. A title in a subcategory names its main category too.
Future<List<ReceiptTitleRule>> _titleRules(
    List<TransactionCategory> categories) async {
  Map<String, TransactionCategory> byPk = {
    for (TransactionCategory c in categories) c.categoryPk: c
  };
  List<TransactionAssociatedTitle> titles =
      await database.getAllAssociatedTitles();
  return [
    for (TransactionAssociatedTitle title in titles)
      if (!title.archived && byPk[title.categoryFk] != null)
        ReceiptTitleRule(
          title.title,
          byPk[title.categoryFk]!.mainCategoryPk == null
              ? ReceiptCategoryChoice(title.categoryFk)
              : ReceiptCategoryChoice(
                  byPk[title.categoryFk]!.mainCategoryPk!, title.categoryFk),
        ),
  ];
}

// Adds an associated title for each corrected line, so the next scan places it without Gemini.
Future<void> _learnTitles(Map<String, ReceiptCategoryChoice> learned,
    List<TransactionCategory> categories) async {
  for (MapEntry<String, ReceiptCategoryChoice> entry in learned.entries) {
    String pk = entry.value.subCategoryPk ?? entry.value.categoryPk;
    TransactionCategory? category =
        categories.where((c) => c.categoryPk == pk).firstOrNull;
    if (category != null) await addAssociatedTitles(entry.key, category);
  }
}

class _SendOutcome {
  const _SendOutcome({this.response, this.error});

  final GeminiResponse? response;
  final Object? error;
}

// "Reading receipt…" while Gemini answers. Pops the answer or the error. Cancel pops nothing, and the
// answer that arrives later is dropped.
class _ReadingReceiptSheet extends StatefulWidget {
  const _ReadingReceiptSheet({required this.response});

  final Future<GeminiResponse> response;

  @override
  State<_ReadingReceiptSheet> createState() => _ReadingReceiptSheetState();
}

class _ReadingReceiptSheetState extends State<_ReadingReceiptSheet> {
  @override
  void initState() {
    super.initState();
    widget.response.then(
      (response) {
        if (mounted) popRoute(context, _SendOutcome(response: response));
      },
      onError: (Object error) {
        if (mounted) popRoute(context, _SendOutcome(error: error));
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "reading-receipt".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: LinearProgressIndicator(minHeight: 6),
          ),
          SizedBox(height: 12),
          TextFont(
            text: "reading-receipt-description".tr(),
            fontSize: 14,
            maxLines: 4,
            textAlign: TextAlign.center,
          ),
          SizedBox(height: 15),
          Button(
            key: const ValueKey("receipt-cancel-reading"),
            label: "cancel".tr(),
            expandedLayout: true,
            color: Theme.of(context).colorScheme.tertiaryContainer,
            textColor: Theme.of(context).colorScheme.onTertiaryContainer,
            onTap: () => popRoute(context),
          ),
        ],
      ),
    );
  }
}
