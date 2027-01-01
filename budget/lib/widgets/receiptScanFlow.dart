import 'package:budget/struct/depositsCategory.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart' show addAssociatedTitles;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/receiptReviewPage.dart';
import 'package:budget/pages/sharedFiles/filesToAttach.dart';
import 'package:budget/struct/attachedReceipts.dart';
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/dateFormats.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature;
import 'package:budget/struct/itemRenameRules.dart';
import 'package:budget/struct/labels.dart' show UnsavedLabels;
import 'package:budget/struct/phoneBars.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/receiptScanRecord.dart';
import 'package:budget/struct/receiptShop.dart';
import 'package:budget/struct/receiptSum.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/aiFeatureGate.dart';
import 'package:budget/widgets/askAiSheet.dart';
import 'package:budget/widgets/attachedReceiptSources.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/sendReceiptScan.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionItems/pageItems.dart' show StartWithItems;
import 'package:drift/drift.dart' hide Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The receipt scan from the user's tap to the filled editor: pick photos or attachments, ask before
// sending, read the receipt, review it, and fill the composite. Gemini is called only after the user
// sends. A scan that fails or stops keeps its photos, so the user can send them again.

const String receiptScanShareCategoriesSetting = "receiptScanShareCategories";
const String _shareCategoriesOption = "share-categories";

// What a finished scan leaves for the editor: the photos to attach when the composite is saved.
class ReceiptScanOutcome {
  const ReceiptScanOutcome({
    required this.photos,
    required this.read,
    this.originals = const [],
    this.compress = false,
    this.dateFromReceipt = false,
    this.existing,
  });

  // Empty when the user turned "Attach the photo" off, and when the photos are attached already.
  final List<AiAttachment> photos;

  // The files that the scan read, whether or not the user attaches them.
  final List<PickedReceiptFile> read;

  // The files as the user picked them, in the order of photos. Compression starts from these.
  final List<PickedReceiptFile> originals;

  // Whether the user ticked Compress on the review page.
  final bool compress;

  // Whether the draft's day is the one read from the receipt, which the user hasn't changed.
  final bool dateFromReceipt;

  // Set when the user adds the items to a saved transaction instead. The draft is then as it was.
  final ReceiptForExisting? existing;
}

// A reviewed receipt whose items go to a saved transaction.
class ReceiptForExisting {
  const ReceiptForExisting({required this.transaction, required this.labels, required this.fill});

  final Transaction transaction;
  // The tags and people that the user made in the review.
  final UnsavedLabels labels;
  // Fills a draft as the end of a scan into it does, and returns what that scan would.
  final Future<ReceiptScanOutcome> Function(BuildContext context, CompositeDraft draft) fill;
}

// Runs a receipt scan into `draft`. Fills the draft's items when the user takes them and returns
// the photos to attach; returns null when the user stops on the way. Nothing in the draft changes
// before "Use Items". Calls `onPicked` once the scan has photos. With `startFrom`, the scan reads those
// photos instead of asking for a source; a rescan asks. With `offerExisting`, the review can offer a saved transaction
// that fits the receipt. That one takes `categoryBefore`, the category that the user had picked. With `keepDate`, the
// draft keeps its date and time, whatever the receipt says.
Future<ReceiptScanOutcome?> scanReceiptInto(
    BuildContext context, CompositeDraft draft,
    {ReceiptPhotoSet? startFrom, VoidCallback? onPicked,
    bool offerExisting = false, CategoryChoice? categoryBefore, bool keepDate = false}) async {
  // The model of the last request, which a rescan starts from.
  String? lastModel;
  while (context.mounted) {
    ReceiptPhotoSet? picked =
        startFrom ?? await pickReceiptPhotos(context, note: draft.note);
    startFrom = null;
    if (picked == null || !context.mounted) return null;
    onPicked?.call();
    List<AiAttachment> photos = picked.photos;
    bool attached = photosAreAttachedTo(picked, draft.note);

    List<TransactionCategory> categories =
        await database.getAllCategories(includeSubCategories: true);
    ReceiptCategoryKeys keys = ReceiptCategoryKeys.of(categories);
    if (!context.mounted) return null;
    bool dayFirst = prefersDayFirst(appStateSettings, context.locale.toString());
    bool otherPhoto = false;
    ReceiptScanRecord record = ReceiptScanRecord();
    AiAnswer<ReceiptScanResult>? answer = await askAi(
      context,
      subtitle: "scan-receipt".tr(),
      askingTitle: "reading-receipt".tr(),
      askingDescription: "reading-receipt-description".tr(),
      failedTitle: "receipt-scan-failed".tr(),
      instructionsSummary: "receipt-instructions-summary".tr(),
      attachmentsNote:
          "receipt-photos-note".tr(args: [receiptPhotoMaxSide.toString()]),
      offerDontAskAgain: true,
      initialModel: lastModel,
      options: [
        if (!keys.isEmpty)
          AiSendOption(
            key: _shareCategoriesOption,
            title: "share-category-names".tr(),
            description: "share-category-names-description".tr(),
            initialValue:
                appStateSettings[receiptScanShareCategoriesSetting] != false,
          ),
      ],
      buildRequest: (options, model) => buildReceiptRequest(
        photos,
        categories: options[_shareCategoriesOption] == true ? keys : null,
        model: model,
        dayFirst: dayFirst,
        todayLabel: "gemini-todays-date".tr(),
        categoriesLabel: "gemini-category-names".tr(),
      ),
      send: (request, cancellation) {
        lastModel = request.model;
        return scanReceipt(
          request,
          read: (response) => parseReceipt(response.json, dayFirst: dayFirst),
          cancellation: cancellation,
          ask: record.ask,
          onCheck: () => cancellation.progress.value = "checking-receipt-total".tr(),
        );
      },
      describeError: (error, request) {
        if (!receiptErrorForDevelopers(error)) return null;
        void send(BuildContext context) => sendReceiptScan(context, record);
        if (error is ReceiptParseException) {
          return AiSheetError(
            title: "couldnt-read-receipt".tr(),
            message: "couldnt-read-receipt-description".tr(),
            actionLabel: "receipt-other-photo".tr(),
            onAction: (context) {
              otherPhoto = true;
              popRoute(context);
            },
            onSendToDevelopers: send,
          );
        }
        return AiSheetError(
          message: error is AiException
              ? error.message(model: request.model)
              : error.toString(),
          onSendToDevelopers: send,
        );
      },
    );
    if (!context.mounted) return null;
    if (otherPhoto) continue;
    if (answer == null) return null;
    AiRequest request = answer.request;
    ReceiptScanResult result = answer.value;
    ReceiptShop? shop = result.merchant == null
        ? null
        : await receiptShopOf(database, result.merchant!, walletPk: draft.walletPk);
    result = result.copyWith(merchant: shop?.name);
    bool shared = request.data.contains(receiptCategoriesDataPart(keys));
    if (!keys.isEmpty &&
        shared != (appStateSettings[receiptScanShareCategoriesSetting] != false)) {
      await updateSettings(receiptScanShareCategoriesSetting, shared,
          updateGlobalState: false);
    }
    if (!context.mounted) return null;

    ReceiptCategoryChoice? deposits = await _depositsChoice(result, categories);
    if (!context.mounted) return null;
    ReceiptCategoryChoice? fallback = await _fallbackCategory(draft, shop?.category, categories);
    List<ReceiptTitleRule> rules = await _titleRules(categories);
    ItemRenameRules itemRules = await loadItemRenameRules(database, categories: categories);
    if (!context.mounted) return null;

    dynamic review = await pushRoute(
      context,
      ReceiptReviewPage(
        result: result,
        request: request,
        record: record,
        draft: draft,
        keys: shared ? keys : null,
        rules: rules,
        itemRules: itemRules,
        fallback: fallback,
        deposits: deposits,
        offerToAttach: !attached,
        offerExisting: offerExisting,
        categoryBefore: categoryBefore,
        keepDate: keepDate,
      ),
    );
    if (review is! ReceiptReviewResult) return null;
    if (review.rescan) continue;

    Future<ReceiptScanOutcome> fill(BuildContext context, CompositeDraft into) async {
      applyReceiptToDraft(
        into,
        review.items!,
        result: result,
        paid: review.paid,
        date: review.date,
        category: review.category,
        fallback: fallback,
        account: Provider.of<AllWallets>(context, listen: false).indexedByPk[into.walletPk],
      );
      await _learnTitles(review.learned, categories);
      await database.transaction(() async {
        for (MapEntry<String, ItemRenameRule?> entry in review.itemRules.entries) {
          ItemRenameRule? rule = entry.value;
          await (rule == null
              ? deleteItemRenameRule(database, entry.key)
              : saveItemRenameRule(database, rule));
        }
      });
      return ReceiptScanOutcome(
        photos: review.attachPhotos ? photos : const [],
        read: picked.files,
        originals: review.attachPhotos ? picked.files : const [],
        compress: review.compressPhotos,
        dateFromReceipt: review.dateFromReceipt,
      );
    }

    if (!context.mounted) return null;
    if (review.existing case Transaction transaction) {
      return ReceiptScanOutcome(
        photos: const [],
        read: picked.files,
        existing: ReceiptForExisting(
            transaction: transaction, labels: UnsavedLabels.from(draft.unsavedLabels), fill: fill),
      );
    }
    ReceiptScanOutcome outcome = await fill(context, draft);
    keptReceiptPhotos = null;
    return outcome;
  }
  return null;
}

// Opens the add page and starts a receipt scan for its items, from `photos` when they are given. `filesToAttach` are
// attached when no review reads them. While receipt scans are off, the user reads what they are first.
Future<void> openReceiptScanEditor(
    {ReceiptPhotoSet? photos, FilesToAttach? filesToAttach}) async {
  BuildContext? context = navigatorKey.currentContext;
  if (context == null || !await checkAiFeature(context, AiFeature.receiptScan)) return;
  await pushRoute(
    null,
    AddTransactionPage(
      sharedFiles: filesToAttach?.files ?? const [],
      startWithItems: StartWithItems(scan: true, photos: photos),
      routesToPopAfterDelete: RoutesToPopAfterDelete.None,
    ),
  );
}

IconData _icon(IconData outlined, IconData rounded) =>
    appStateSettings["outlinedIcons"] == true ? outlined : rounded;

// Asks for the photos of a receipt and prepares them. The files attached in `note`, the note of the
// transaction being scanned into, are offered first. Returns null when the user stops or a photo can't be
// read.
Future<ReceiptPhotoSet?> pickReceiptPhotos(BuildContext context,
    {String note = ""}) async {
  Object? source = await _pickReceiptSource(context, note);
  if (source is ReceiptPhotoSet) return source;
  if (source is List<String> && context.mounted) {
    return await loadAttachedReceipts(context, source);
  }
  if (source is! ReceiptPhotoSource || !context.mounted) return null;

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
  return prepareReceiptPhotos(context, files);
}

// Prepares files for a scan and keeps them until a receipt uses them. Returns null after telling the user
// when one can't be read.
Future<ReceiptPhotoSet?> prepareReceiptPhotos(
    BuildContext context, List<PickedReceiptFile> files) async {
  ReceiptPhotoSet? photos = await _preparePhotos(context, files);
  if (photos == null) return null;
  return keptReceiptPhotos = photos;
}

// After Android ended the app while the camera or the gallery was open for a receipt, keeps the photos
// that came in and offers to go on with the scan. The app calls it at startup.
Future<void> offerLostReceiptPhotos() async {
  try {
    List<PickedReceiptFile> files = await lostReceiptFilesReader();
    if (files.isEmpty) return;
    keptReceiptPhotos = await _photoSet(files);
  } catch (e) {
    print("Error reading a receipt photo from before the restart: " +
        e.toString());
    return;
  }
  openSnackbar(SnackbarMessage(
    title: "receipt-photo-kept".tr(),
    description: "receipt-photo-kept-description".tr(),
    icon: _icon(Icons.receipt_long_outlined, Icons.receipt_long_rounded),
    timeout: Duration(seconds: 10),
    onTap: () => openReceiptScanEditor(),
  ));
}

// Says that AI reads the receipt, and asks where the photos come from. Returns the links of attachments, a ReceiptPhotoSource, the photos kept
// from the last scan, or null. Kept photos that are attached to the note show as attachments. The camera
// is not offered on the web.
Future<Object?> _pickReceiptSource(BuildContext context, String note) async {
  List<String> attached = attachedFileLinks(note);
  ReceiptPhotoSet? kept = keptReceiptPhotos;
  bool keptIsAttached = kept != null && photosAreAttachedTo(kept, note);
  return await openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(
      title: "scan-receipt".tr(),
      subtitle: "scan-receipt-description"
          .tr(args: [receiptPhotoLimit.toString()]),
      child: Column(
        children: [
          Padding(
            key: const ValueKey("receipt-scan-ai"),
            padding: const EdgeInsetsDirectional.only(bottom: 8),
            child: Row(
              children: [
                Icon(
                  _icon(Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
                  size: 18,
                  color: Theme.of(context).colorScheme.primary,
                ),
                SizedBox(width: 8),
                Expanded(
                  child: TextFont(
                    text: "receipt-scan-ai".tr(),
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    maxLines: 2,
                  ),
                ),
              ],
            ),
          ),
          if (attached.isNotEmpty)
            AttachedReceiptSources(links: attached, kept: kept),
          if (kept != null && !keptIsAttached)
            _SourceButton(
              key: const ValueKey("receipt-source-kept"),
              label: (kept.photos.length == 1
                      ? "receipt-use-last-photo"
                      : "receipt-use-last-photos")
                  .tr(),
              icon: _icon(Icons.history_outlined, Icons.history_rounded),
              source: kept,
              preview: _KeptPhotos(photos: kept.photos),
            ),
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
}

// Small pictures of the kept photos.
class _KeptPhotos extends StatelessWidget {
  const _KeptPhotos({required this.photos});

  final List<AiAttachment> photos;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (AiAttachment photo in photos)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 8),
            child: ReceiptPhotoPreview(photo: photo),
          ),
      ],
    );
  }
}

class _SourceButton extends StatelessWidget {
  const _SourceButton({
    required this.label,
    required this.icon,
    required this.source,
    this.preview,
    super.key,
  });

  final String label;
  final IconData icon;
  // What the sheet returns when the user picks this button.
  final Object source;
  final Widget? preview;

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
              afterWidget: preview,
              onTap: () => popRoute(context, source),
            ),
          ),
        ],
      ),
    );
  }
}

// Cuts this phone's bars off the screenshots among `files`, and prepares the result.
Future<ReceiptPhotoSet> _photoSet(List<PickedReceiptFile> files) async {
  files = await cutPhoneBars(files);
  return ReceiptPhotoSet(files: files, photos: await prepareReceiptFiles(files));
}

// Prepares the photos behind a loading popup. Returns null after telling the user when one can't be
// read.
Future<ReceiptPhotoSet?> _preparePhotos(
    BuildContext context, List<PickedReceiptFile> files) async {
  Object? failure;
  dynamic prepared = await openLoadingPopupTryCatch(
    () => _photoSet(files),
    context: context,
    onError: (e) => failure = e,
  );
  if (prepared is ReceiptPhotoSet) return prepared;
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

// The category for lines that nothing else places: the draft's own one, or else the category that a rename rule gives the `shop`, or else the category of the newest
// expense.
Future<ReceiptCategoryChoice?> _fallbackCategory(CompositeDraft draft,
    ReceiptCategoryChoice? shop, List<TransactionCategory> categories) async {
  CategoryChoice? own = draft.rootCategory;
  if (own != null) {
    return ReceiptCategoryChoice(own.categoryPk, own.subCategoryPk);
  }
  if (shop != null && categories.any((c) => c.categoryPk == shop.categoryPk && !c.archived)) {
    return shop;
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
