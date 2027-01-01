import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/attachmentCompressionWidgets.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart' show selectCategorySequence;
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/categoryQuestion.dart';
import 'package:budget/struct/ai/categorySuggester.dart';
import 'package:budget/struct/itemRenameRules.dart';
import 'package:budget/struct/labels.dart' show LabelHolder;
import 'package:budget/struct/receiptDiagnostics.dart';
import 'package:budget/struct/receiptMatch.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/receiptScanRecord.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/categoryHeading.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/categorySuggestion.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/existingTransactionBox.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/pickWithSuggestion.dart';
import 'package:budget/widgets/sendReceiptScan.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart' show formatQuantity;
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:budget/widgets/transactionItems/itemRows.dart' show transferChip, unnamedTransferTitle;
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:budget/struct/unusualDate.dart';
import 'package:budget/widgets/unusualDatePopup.dart';

// Settings keys of the review step. Each one keeps the user's last choice.
const String receiptScanDetailSetting = "receiptScanDetail";
const String receiptScanMergeDiscountsSetting = "receiptScanMergeDiscounts";
const String receiptScanAttachPhotoSetting = "receiptScanAttachPhoto";
const String receiptScanReceiptDiscountsSetting = "receiptScanReceiptDiscounts";

// What the user decided on the review page.
class ReceiptReviewResult {
  const ReceiptReviewResult.useItems({
    required List<CompositeItemDraft> this.items,
    required DateTime this.date,
    required this.attachPhotos,
    required this.learned,
    this.itemRules = const {},
    this.dateFromReceipt = false,
    this.paid,
    this.compressPhotos = false,
    this.category,
    this.existing,
  }) : rescan = false;

  const ReceiptReviewResult.rescan()
      : rescan = true,
        items = null,
        paid = null,
        date = null,
        dateFromReceipt = false,
        attachPhotos = false,
        compressPhotos = false,
        learned = const {},
        itemRules = const {},
        category = null,
        existing = null;

  final bool rescan;
  final List<CompositeItemDraft>? items;
  // What was paid for the receipt, or null when it prints no total.
  final double? paid;
  final DateTime? date;
  // Whether the day is the one read from the receipt, which the user left as it is.
  final bool dateFromReceipt;
  final bool attachPhotos;
  // Whether the attached photos are compressed by the compression settings.
  final bool compressPhotos;
  // The categories the user corrected, by the line text as printed, or by the user's own name of a line that has one.
  // Each becomes an associated title.
  final Map<String, ReceiptCategoryChoice> learned;
  // The item rename rules for the lines that the user renamed, by itemRuleKey of the printed text. Null for a line that
  // has its printed name again, whose rule goes.
  final Map<String, ItemRenameRule?> itemRules;
  // The category the user picked for the whole receipt, or null to take the one that holds most of
  // the items' value.
  final CategoryChoice? category;
  // The saved transaction that the user adds the items to, in place of the draft that the scan started for.
  final Transaction? existing;
}

// Shows what Gemini read from a receipt before anything reaches the editor: the merchant, the date,
// whether the lines add up to the total, and the lines with their categories. Pops a
// ReceiptReviewResult, or nothing when the user goes back.
class ReceiptReviewPage extends StatefulWidget {
  const ReceiptReviewPage({
    required this.result,
    required this.request,
    required this.record,
    required this.draft,
    this.keys,
    this.rules = const [],
    this.itemRules = const ItemRenameRules.none(),
    this.fallback,
    this.deposits,
    this.offerToAttach = true,
    this.offerExisting = false,
    this.categoryBefore,
    this.keepDate = false,
    super.key,
  });

  final ReceiptScanResult result;
  // The request that was sent, for Show Prompt.
  final AiRequest request;
  // What the scan sent and got, for the diagnostics that the user can send. Only this page holds it.
  final ReceiptScanRecord record;
  // The composite the items go to. Its account, its date and its kept total frame the review.
  final CompositeDraft draft;
  // The category keys the request shared, or null when it shared no names.
  final ReceiptCategoryKeys? keys;
  final List<ReceiptTitleRule> rules;
  // The user's own names for printed lines.
  final ItemRenameRules itemRules;
  final ReceiptCategoryChoice? fallback;
  final ReceiptCategoryChoice? deposits;
  // Whether the page offers to attach the photos. False when the scan read them from the transaction's
  // attachments.
  final bool offerToAttach;
  // Whether the page offers to add the items to a transaction that exists, when one fits the receipt.
  final bool offerExisting;
  // The category that the user had picked for the new transaction. It wins over the one of a transaction that exists.
  final CategoryChoice? categoryBefore;
  // Whether the date of the draft stays, because the user picked it.
  final bool keepDate;

  @override
  State<ReceiptReviewPage> createState() => _ReceiptReviewPageState();
}

class _ReceiptReviewPageState extends State<ReceiptReviewPage> {
  late ReceiptDetail detail =
      receiptDetailFromSetting(appStateSettings[receiptScanDetailSetting]);
  late bool mergeDiscounts =
      appStateSettings[receiptScanMergeDiscountsSetting] != false;
  late bool attachPhoto = widget.offerToAttach &&
      appStateSettings[receiptScanAttachPhotoSetting] != false;
  late bool compressPhoto = compressAttachmentsByDefault();
  late ReceiptDiscountMode receiptDiscounts = receiptDiscountModeFromSetting(
      appStateSettings[receiptScanReceiptDiscountsSetting]);
  late DateTime date = existing || widget.keepDate
      ? draft.date
      : widget.result.dateTime(draft.date);
  late bool dateFromReceipt = !existing && !widget.keepDate && widget.result.date != null;

  // The transaction that fits the receipt, and the draft that adds the items to it once the user takes it.
  Transaction? found;
  CompositeDraft? taken;
  // The day before the user took it, for the way back.
  ({DateTime date, bool fromReceipt})? _dateBefore;
  ScannedPayment? _searched;

  // The draft that frames the page.
  CompositeDraft get draft => taken ?? widget.draft;

  // The user's changes, by printed line. Category corrections and deleted lines survive a change of
  // the discount setting; other edits are dropped then, since the rows are read again.
  final Map<int, ReceiptCategoryChoice> categoryOverrides = {};
  final Set<int> removed = {};
  final Map<int, CompositeItemDraft> edited = {};
  // The names that the user typed, by printed line, the latest last. The other lines with the same printed name follow
  // it, so their names are never taken from `edited`.
  final Map<int, String> typedNames = {};
  // The category the user picked for the whole receipt. Without it, the receipt follows its lines.
  CategoryChoice? pickedCategory;

  // The page's route, which says whether the review is still open while the page animates away.
  ModalRoute<dynamic>? route;

  // The tags and people of the edited lines, until the review closes. The editor below holds those of
  // its own items, which the lines have become by then.
  late final LabelHolder labelHolder = LabelHolder(
    has: (pk) =>
        route?.isActive != false &&
        edited.values.any((item) => itemHasLabel(item, pk)),
    replace: (old, now) {
      if (!mounted) return;
      setState(() {
        for (CompositeItemDraft item in edited.values) {
          replaceLabelOfItem(item, old, now);
        }
      });
    },
  );

  // The suggested categories of the lines that have none of their own, by printed line.
  Map<int, CategorySuggester> suggesters = {};

  @override
  void initState() {
    super.initState();
    widget.draft.unsavedLabels.addHolder(labelHolder);
    // The amounts and their currency need the accounts, which the first build reads.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) suggestCategories(Provider.of<AllWallets>(context, listen: false));
    });
  }

  // Looks for a transaction that fits the amount, the day and the shop that the page shows, once they change. An amount
  // that the user typed and that the receipt doesn't have belongs to another payment.
  void findExisting(AllWallets wallets) {
    if (!widget.offerExisting || taken != null) return;
    double? paid = amountPaid(wallets);
    String? receiptCurrency = currency(wallets);
    double? typed = ownAmount(wallets);
    if (paid == null || receiptCurrency == null || typed != null && (typed - paid).abs() >= 0.005) return;
    ScannedPayment payment =
        (amount: paid, currency: receiptCurrency, date: date, name: widget.result.merchant ?? "");
    if (payment == _searched) return;
    _searched = payment;
    findTransactionOfReceipt(database, payment).then((transaction) {
      if (mounted && payment == _searched && taken == null) setState(() => found = transaction);
    });
  }

  void takeExisting(AllWallets wallets) {
    setState(() {
      _dateBefore = (date: date, fromReceipt: dateFromReceipt);
      taken = draftFromTransaction(found!, decimals: wallets.indexedByPk[found!.walletFk]?.decimals ?? 2);
      date = taken!.date;
      dateFromReceipt = false;
      pickedCategory ??= widget.categoryBefore;
    });
  }

  void leaveExisting() {
    setState(() {
      taken = null;
      date = _dateBefore!.date;
      dateFromReceipt = _dateBefore!.fromReceipt;
      // A new transaction follows its lines, unless the user picked a category on this page.
      if (pickedCategory == widget.categoryBefore) pickedCategory = null;
    });
  }

  // Asks for the categories of the lines whose category is only a guess, or that were hard to read.
  void suggestCategories(AllWallets wallets) {
    List<ReceiptItemLine> open = [
      for (ReceiptItemLine row in lineRows(wallets))
        if (row.sourceIndex >= 0 &&
            needsCategory(widget.result.lines[row.sourceIndex]))
          row,
    ];
    List<CategorySuggester> asked = CategorySuggester.together([
      for (ReceiptItemLine row in open)
        CategoryAsk(
          title: row.item.name,
          amount: row.item.amount,
          currency: currency(wallets),
          income: row.item.kind == CompositeItemKind.income,
        ),
    ]);
    suggesters = {
      for (int i = 0; i < open.length; i++) open[i].sourceIndex: asked[i],
    };
    for (CategorySuggester suggester in asked) {
      suggester.addListener(suggestionChanged);
    }
  }

  void suggestionChanged() {
    if (mounted) setState(() {});
  }

  ResolvedReceiptCategory resolveCategory(ReceiptLine line) =>
      resolveReceiptCategory(line,
          ownName: widget.itemRules.of(line.text)?.name,
          keys: widget.keys,
          rules: widget.rules,
          fallback: widget.fallback);

  bool needsCategory(ReceiptLine line) {
    if (line.kind != ReceiptLineKind.item && line.kind != ReceiptLineKind.fee) return false;
    if (widget.itemRules.of(line.text)?.categoryPk != null) return false;
    ResolvedReceiptCategory resolved = resolveCategory(line);
    return resolved.source != ReceiptCategorySource.title && (line.lowConfidence || resolved.guessed);
  }

  // The suggestion that `line` takes its category from while the user hasn't picked one, or null. One that isn't sure
  // is still a better guess than the category of the whole receipt.
  CategorySuggestion? suggestionOf(ReceiptLine line) {
    CategorySuggestion? found =
        suggesters[widget.result.lines.indexOf(line)]?.suggestion;
    return found != null && (found.sure || resolveCategory(line).guessed)
        ? found
        : null;
  }

  // The suggestion that `row` shows, which is the category it has.
  CategorySuggestion? shownSuggestion(ReceiptItemLine row) {
    if (detail != ReceiptDetail.lines || row.sourceIndex < 0) return null;
    CategorySuggestion? found =
        suggestionOf(widget.result.lines[row.sourceIndex]);
    return found != null &&
            categoryOverrides[row.sourceIndex] == null &&
            found.option.main.categoryPk == row.item.categoryPk &&
            found.option.sub?.categoryPk == row.item.subCategoryPk
        ? found
        : null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    for (CategorySuggester suggester in suggesters.values) {
      suggester.dispose();
    }
    widget.draft.unsavedLabels.removeHolder(labelHolder);
    super.dispose();
  }

  bool get existing =>
      draft.compositePk != null || draft.adoptPk != null;

  // The amount that the items must make up when the draft has one of its own: what the bank charged, when
  // the items go to a transaction that exists or to a bank row's new one, or the amount that the user
  // typed. It counts in the receipt's direction: positive for money spent, negative for an income. For a receipt in
  // another currency it is what the account was charged, which the items don't add up to.
  double? ownAmount(AllWallets wallets) {
    double? total;
    if (currencyDiffers(wallets)) {
      total = accountCharge(draft);
    } else if (existing || draft.hasOwnTotal) {
      total = draft.keepTotal ? draft.total! : draft.itemsSum;
    }
    return total == null || total == 0 ? null : -total;
  }

  TransactionWallet? account(AllWallets wallets) =>
      wallets.indexedByPk[draft.walletPk];

  // Whether the receipt names another currency than the draft's amounts.
  bool currencyDiffers(AllWallets wallets) =>
      receiptCurrencyDiffers(widget.result, draft, account(wallets));

  // The currency of the receipt's lines, and the decimals they show.
  String? currency(AllWallets wallets) => currencyDiffers(wallets)
      ? widget.result.currency!.toLowerCase()
      : draft.currencyIn(account(wallets));
  int decimals(AllWallets wallets) => currency(wallets) == account(wallets)?.currency
      ? account(wallets)?.decimals ?? 2
      : 2;

  // The rows before the edits of the lines, with the categories that the user corrected or, without `corrected`, with
  // the ones that the scan gave.
  List<ReceiptItemLine> readRows(AllWallets wallets, {bool corrected = true}) => receiptItemLines(
        widget.result,
        categoryFor: (line) => switch (suggestionOf(line)) {
          CategorySuggestion(:CategoryOption option, :bool sure) =>
            ResolvedReceiptCategory(
                ReceiptCategoryChoice(
                    option.main.categoryPk, option.sub?.categoryPk),
                source: ReceiptCategorySource.suggestion,
                guessed: !sure),
          null => resolveCategory(line),
        },
        mergeDiscounts: mergeDiscounts,
        receiptDiscounts: receiptDiscounts,
        decimals: decimals(wallets),
        deposits: widget.deposits,
        categoryOverrides: corrected ? categoryOverrides : const {},
        removed: removed,
        itemRules: widget.itemRules,
        discountName: "receipt-discount".tr(),
        discountNote: (gross, discount) => "line-with-discount".tr(args: [
          noteMoney(wallets, gross),
          "−" + noteMoney(wallets, discount.abs()),
        ]),
      );

  // The rows as the user left them.
  List<ReceiptItemLine> lineRows(AllWallets wallets) =>
      [for (ReceiptItemLine row in readRows(wallets)) editedRow(row)];

  ReceiptItemLine editedRow(ReceiptItemLine row) {
    int index = row.sourceIndex;
    CompositeItemDraft? edit = edited[index];
    String? name = typedNames[index] ?? sharedName(index);
    if (edit == null && name == null) return row;
    CompositeItemDraft item = (edit ?? row.item).copy();
    // The discount of a category has no printed line, and a transfer can go without a name.
    if (index >= 0 && item.name.trim().isNotEmpty) item.name = name ?? row.item.name;
    return ReceiptItemLine(
      item: item,
      sourceIndex: index,
      sourceText: row.sourceText,
      discount: row.discount,
      grossAmount: row.grossAmount,
      flagged: edit == null && row.flagged,
      categorySource: row.categorySource,
      namedByRule: row.namedByRule && item.name == row.item.name,
    );
  }

  // Returns the name that the user typed last for a line with the same printed name as the line `index`, or null. An
  // item rename rule comes before it, and so does the printed name when it can't have a rule, such as "1".
  String? sharedName(int index) {
    if (index < 0) return null;
    List<ReceiptLine> lines = widget.result.lines;
    String printed = lines[index].text;
    if (!canNameItem(printed) || widget.itemRules.of(printed) != null) return null;
    String key = itemRuleKey(printed);
    return typedNames.entries.where((typed) => itemRuleKey(lines[typed.key].text) == key).lastOrNull?.value;
  }

  List<ReceiptItemLine> shownRows(AllWallets wallets,
      Map<String, TransactionCategory> categories) {
    List<ReceiptItemLine> rows = lineRows(wallets);
    if (detail == ReceiptDetail.lines) return rows;
    return foldReceiptLines(
      rows,
      decimals: decimals(wallets),
      categoryName: (choice) {
        String main = categories[choice.categoryPk]?.name ?? "";
        String? sub = categories[choice.subCategoryPk]?.name;
        return sub == null ? main : "$main › $sub";
      },
    );
  }

  // What was paid for the receipt, with the lines as the user left them.
  double? amountPaid(AllWallets wallets) =>
      receiptAmountPaid(widget.result, lineRows(wallets));

  List<CompositeItemDraft> finalItems(AllWallets wallets,
          Map<String, TransactionCategory> categories) =>
      [
        for (ReceiptItemLine row in shownRows(wallets, categories)) row.item
      ];

  Future<void> editRow(ReceiptItemLine row, AllWallets wallets) async {
    if (detail != ReceiptDetail.lines) return;
    CompositeDraft scratch = CompositeDraft(
      walletPk: draft.walletPk,
      date: date,
      items: [for (ReceiptItemLine r in lineRows(wallets)) r.item],
      tagPks: draft.tagPks,
      personPks: draft.personPks,
      unsavedLabels: widget.draft.unsavedLabels,
      currency: receiptCurrency(wallets),
    )..setRootCategory(pickedCategory);
    CompositeItemSheetResult? result = await openCompositeItemSheet(
      context,
      item: row.item,
      draft: scratch,
      isNew: false,
    );
    if (!mounted) return;
    if (result != null) setState(() => applyEdit(row, result));
    // The sheet may have made a label that no line has.
    widget.draft.unsavedLabels.dropUnheld();
  }

  // The receipt's amounts at the rate of its day, for the sheet of a line. Null in the account's currency.
  TransactionCurrency? receiptCurrency(AllWallets wallets) {
    String? own = account(wallets)?.currency;
    String? receipt = currency(wallets);
    if (receipt == null || own == null || receipt == own) return null;
    return TransactionCurrency.atRate(
      originalAmount: 0,
      originalCurrency: receipt,
      rate: accountRateOn(date, currency: receipt, accountCurrency: own) ?? 0,
      decimals: account(wallets)?.decimals ?? 2,
    );
  }

  // Takes over what the sheet of a line returned.
  void applyEdit(ReceiptItemLine row, CompositeItemSheetResult result) {
    if (result.deleted) {
      removed.add(row.sourceIndex);
      edited.remove(row.sourceIndex);
      return;
    }
    CompositeItemDraft item = result.item!;
    if (item.categoryPk != null &&
        (item.categoryPk != row.item.categoryPk ||
            item.subCategoryPk != row.item.subCategoryPk)) {
      categoryOverrides[row.sourceIndex] =
          ReceiptCategoryChoice(item.categoryPk!, item.subCategoryPk);
    }
    if (row.sourceIndex >= 0 && item.name.trim() != row.item.name.trim()) {
      typeName(row.sourceIndex, item.name.trim());
    }
    edited[row.sourceIndex] = item;
  }

  // Takes over the name that the user typed for the line `index`. One that the line has anyway doesn't count as typed.
  void typeName(int index, String name) {
    typedNames.remove(index);
    String printed = widget.result.lines[index].text;
    String own = sharedName(index) ?? widget.itemRules.of(printed)?.name ?? printed.trim();
    if (name.isNotEmpty && name != own) typedNames[index] = name;
  }

  void dropEdits() {
    edited.clear();
    typedNames.clear();
  }

  void setMergeDiscounts(bool merge) {
    setState(() {
      mergeDiscounts = merge;
      dropEdits();
    });
    updateSettings(receiptScanMergeDiscountsSetting, merge,
        updateGlobalState: false);
  }

  void setReceiptDiscounts(ReceiptDiscountMode value) {
    setState(() {
      receiptDiscounts = value;
      dropEdits();
    });
    updateSettings(receiptScanReceiptDiscountsSetting,
        value == ReceiptDiscountMode.spread ? "lines" : "categories",
        updateGlobalState: false);
  }

  // The discounts on the whole receipt, as printed (negative), leaving out lines the user deleted.
  double receiptDiscountTotal() => sumOf([
        for (int i = 0; i < widget.result.lines.length; i++)
          if (!removed.contains(i) && widget.result.lines[i].isReceiptDiscount)
            widget.result.lines[i].amount
      ]);

  void setDetail(ReceiptDetail value) {
    setState(() => detail = value);
    updateSettings(receiptScanDetailSetting,
        value == ReceiptDetail.categories ? "categories" : "lines",
        updateGlobalState: false);
  }

  void useItems(AllWallets wallets, Map<String, TransactionCategory> categories) {
    List<CompositeItemDraft> items = finalItems(wallets, categories);
    Map<String, ReceiptCategoryChoice> learned = {};
    Map<String, ItemRenameRule?> itemRules = {};
    for (var (int i, ReceiptLine line) in widget.result.lines.indexed) {
      String printed = line.text.trim();
      if (printed.isEmpty || removed.contains(i)) continue;
      String key = itemRuleKey(printed);
      ItemRenameRule? stored = widget.itemRules.of(printed);
      // A receipt can print one text twice. What the user did to the earlier line then counts before the stored rule.
      ItemRenameRule? rule = itemRules.containsKey(key) ? itemRules[key] : stored;
      // The name of a line that took it from another one counts too, because that one can be deleted by now. A name typed
      // for the line itself comes first.
      String typed = typedNames[i] ?? (itemRules.containsKey(key) ? null : sharedName(i)) ?? "";
      if (typed.isNotEmpty && typed != (stored?.name ?? printed) && canNameItem(printed)) {
        rule = typed == printed
            ? null
            : ItemRenameRule(
                printed: printed,
                name: typed,
                categoryPk: rule?.categoryPk,
                subCategoryPk: rule?.subCategoryPk,
              );
        itemRules[key] = rule;
      }
      ReceiptCategoryChoice? corrected = categoryOverrides[i];
      if (corrected == null) continue;
      if (rule == null || line.kind == ReceiptLineKind.discount) {
        learned[printed] = corrected;
      } else {
        learned[rule.name] = corrected;
        itemRules[key] = ItemRenameRule(
          printed: rule.printed,
          name: rule.name,
          categoryPk: corrected.categoryPk,
          subCategoryPk: corrected.subCategoryPk,
        );
      }
    }
    popRoute(
      context,
      ReceiptReviewResult.useItems(
        items: items,
        paid: amountPaid(wallets),
        date: date,
        dateFromReceipt: dateFromReceipt,
        attachPhotos: attachPhoto,
        compressPhotos: attachPhoto && compressPhoto,
        learned: learned,
        itemRules: itemRules,
        category: pickedCategory,
        existing: taken == null ? null : found,
      ),
    );
  }

  // Opens the sheet that sends this scan to the developers. Only the sheet holds the files.
  Future<void> sendDiagnostics(
      AllWallets wallets, Map<String, TransactionCategory> categories) async {
    List<ReceiptItemLine> shown = lineRows(wallets);
    ReceiptScanResult result = widget.result;
    ReceiptScanTurn? turn = widget.record.turnOf(result);
    double sum = itemsAmount([for (ReceiptItemLine row in shown) row.item]);
    double? goal = target(wallets);
    bool ownGoal = !currencyDiffers(wallets) && ownAmount(wallets) != null;
    String? categoryName(String? main, String? sub) => main == null
        ? null
        : [
            categories[main]?.name ?? "",
            if (categories[sub]?.name case String name) name,
          ].join(" › ");
    await sendReceiptScan(
      context,
      widget.record,
      preview: receiptPreviewJson(
        result: result,
        read: readRows(wallets, corrected: false),
        shown: shown,
        removed: removed,
        categoryName: categoryName,
        receipt: {
          // Which request the page shows the answer of, from 1.
          "request": turn == null ? null : widget.record.turns.indexOf(turn) + 1,
          // As printed. The page shows the user's own name for the shop, which stays on the device.
          "merchant": turn?.result?.merchant,
          "shopHasOwnName": turn != null && turn.result!.merchant != result.merchant,
          "currency": result.currency,
          "printedTotal": result.total,
          "dateRead": result.date?.toIso8601String().substring(0, 10),
          "timeRead": result.hasTime
              ? "${result.hour}:${result.minute.toString().padLeft(2, "0")}"
              : null,
          // The date of a saved transaction is not from the receipt.
          if (!existing) "dateShown": date.toIso8601String().substring(0, 16),
          "categoryPickedByUser":
              categoryName(pickedCategory?.categoryPk, pickedCategory?.subCategoryPk),
        },
        settings: {
          "detail": detail.name,
          "mergeDiscounts": mergeDiscounts,
          "receiptDiscounts": receiptDiscounts.name,
          "decimals": decimals(wallets),
        },
        check: {
          "itemsSum": sum,
          "paid": amountPaid(wallets),
          "target": goal,
          "targetFrom": goal == null
              ? null
              : !ownGoal
                  ? "receipt"
                  : existing
                      ? "transaction"
                      : "typed",
          "difference": goal == null
              ? null
              : roundToDecimals(goal - sum, decimals(wallets)),
          "intoExisting": existing,
          // A saved transaction that fits the receipt. Only its amount goes in, once the user takes it.
          "existingOffered": found != null,
          "otherCurrency": currencyDiffers(wallets),
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    findExisting(wallets);
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return StreamBuilder<Map<String, TransactionCategory>>(
      stream: database.watchAllCategoriesIndexed(),
      builder: (context, snapshot) {
        Map<String, TransactionCategory> categories = snapshot.data ?? {};
        List<ReceiptItemLine> rows = shownRows(wallets, categories);
        List<CompositeItemDraft> items = finalItems(wallets, categories);
        Map<ReceiptCategoryChoice, int> lineCounts =
            foldedLineCounts(lineRows(wallets));
        return PageFramework(
          title: "review-receipt".tr(),
          dragDownToDismiss: true,
          horizontalPaddingConstrained: true,
          actions: [
            CustomPopupMenuButton(
              showButtons: false,
              keepOutFirst: false,
              items: [
                DropdownItemMenu(
                  id: "keep-discounts-separate",
                  label: mergeDiscounts
                      ? "keep-discounts-separate".tr()
                      : "merge-discounts-into-lines".tr(),
                  icon: outlined
                      ? Icons.local_offer_outlined
                      : Icons.local_offer_rounded,
                  action: () => setMergeDiscounts(!mergeDiscounts),
                ),
                DropdownItemMenu(
                  id: "show-prompt",
                  label: "show-prompt".tr(),
                  icon: outlined
                      ? Icons.description_outlined
                      : Icons.description_rounded,
                  action: () => pushRoute(
                      context, PromptPreviewPage(request: widget.request)),
                ),
                DropdownItemMenu(
                  id: "send-diagnostics",
                  label: "diagnostics-send-to-developers".tr(),
                  icon: outlined
                      ? Icons.bug_report_outlined
                      : Icons.bug_report_rounded,
                  action: () => sendDiagnostics(wallets, categories),
                ),
              ],
            ),
          ],
          staticOverlay: Align(
            alignment: AlignmentDirectional.bottomCenter,
            child: BottomButtonPair(
              other: BottomButton(
                key: const ValueKey("receipt-rescan"),
                label: "rescan".tr(),
                color: Theme.of(context).colorScheme.tertiaryContainer,
                textColor: Theme.of(context).colorScheme.onTertiaryContainer,
                onTap: () =>
                    popRoute(context, const ReceiptReviewResult.rescan()),
              ),
              main: BottomButton(
                key: const ValueKey("receipt-use-items"),
                label: "use-items".tr(),
                disabled: items.isEmpty,
                onTap: () => useItems(wallets, categories),
              ),
            ),
          ),
          listWidgets: [
            headerCard(wallets, items, categories),
            AnimatedSizeSwitcher(
              child: switch (found) {
                Transaction transaction => ExistingTransactionBox(
                    transaction: transaction,
                    category: categories[transaction.categoryFk],
                    taken: taken != null,
                    onTake: () => takeExisting(wallets),
                    onLeave: leaveExisting,
                  ),
                null => SizedBox.shrink(key: const ValueKey("no-receipt-existing")),
              },
            ),
            ...stateCards(wallets, items),
            if (mergeDiscounts && receiptDiscountTotal() != 0)
              receiptDiscountCard(wallets),
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: 18, vertical: 8),
              child: SizedBox(
                width: double.infinity,
                child: SegmentedButton<ReceiptDetail>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: ReceiptDetail.lines,
                      label: Text("every-line".tr()),
                    ),
                    ButtonSegment(
                      value: ReceiptDetail.categories,
                      label: Text("by-category".tr()),
                    ),
                  ],
                  selected: {detail},
                  onSelectionChanged: (values) => setDetail(values.first),
                ),
              ),
            ),
            for (ReceiptItemLine row in rows)
              _ReviewRow(
                key: ValueKey("receipt-line-${row.sourceIndex}"),
                row: row,
                suggestion: shownSuggestion(row),
                category: categories[row.item.isTransfer ? balanceCorrectionCategoryPk : row.item.categoryPk],
                subCategory: categories[row.item.subCategoryPk],
                folded: detail == ReceiptDetail.categories,
                foldedLines: row.item.categoryPk == null
                    ? 1
                    : lineCounts[ReceiptCategoryChoice(
                            row.item.categoryPk!, row.item.subCategoryPk)] ??
                        1,
                currencyKey: currency(wallets),
                decimals: decimals(wallets),
                onTap: () => editRow(row, wallets),
              ),
            SizedBox(height: 6),
            if (widget.offerToAttach)
              Padding(
                padding: const EdgeInsetsDirectional.symmetric(horizontal: 4),
                child: SettingsContainerSwitch(
                  key: const ValueKey("receipt-attach-photo"),
                  title: "attach-the-photo".tr(),
                  description: "attach-the-photo-description".tr(),
                  initialValue: attachPhoto,
                  icon: outlined
                      ? Icons.attachment_outlined
                      : Icons.attachment_rounded,
                  onSwitched: (value) => setState(() => attachPhoto = value),
                ),
              ),
            AnimatedSizeSwitcher(
              child: attachPhoto
                  ? Padding(
                      key: const ValueKey("receipt-compress-photo"),
                      padding: const EdgeInsetsDirectional.only(
                          start: 22, end: 18, top: 2),
                      child: CompressPhotosCheckbox(
                        value: compressPhoto,
                        withOtherFiles: false,
                        onChanged: (value) =>
                            setState(() => compressPhoto = value),
                      ),
                    )
                  : SizedBox.shrink(key: const ValueKey("no-compress-photo")),
            ),
            SizedBox(height: 90 * MediaQuery.textScalerOf(context).scale(1)),
          ],
        );
      },
    );
  }

  String money(AllWallets wallets, double amount) => convertToMoney(wallets, amount,
      currencyKey: currency(wallets), decimals: decimals(wallets));

  // The size of the draft's own amount: in the currency of the lines, or in the account's while the receipt has
  // another one.
  String ownMoney(AllWallets wallets, double amount) => currencyDiffers(wallets)
      ? convertToMoney(wallets, amount.abs(),
          currencyKey: account(wallets)?.currency,
          decimals: account(wallets)?.decimals)
      : money(wallets, amount.abs());

  // An amount for a note, with every decimal, so "14.90" and "2.00" read alike.
  String noteMoney(AllWallets wallets, double amount) =>
      convertToMoney(wallets, amount,
          currencyKey: currency(wallets),
          decimals: decimals(wallets),
          forceAllDecimals: true);

  // The amount the items must make up: the draft's own amount, or else what was paid for the receipt. Null
  // when neither is known.
  double? target(AllWallets wallets) {
    double? own = currencyDiffers(wallets) ? null : ownAmount(wallets);
    return own ?? amountPaid(wallets);
  }

  double itemsAmount(List<CompositeItemDraft> items) =>
      sumOf(items.map((item) => -item.amount));

  // An amount in the receipt's direction, turned to show the way the draft's own amount does: an income
  // reads as a positive amount.
  double facing(AllWallets wallets, double amount) =>
      (ownAmount(wallets) ?? 0).isNegative ? -amount : amount;

  // Asks for the category of the whole receipt. The lines keep theirs.
  Future<void> pickCategory(CategoryChoice? shown,
      Map<String, TransactionCategory> categories) async {
    TransactionCategory? main = categories[shown?.categoryPk];
    AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
    CategoryAsk ask = CategoryAsk(
      title: widget.result.merchant ?? "",
      amount: target(wallets),
      currency: currency(wallets),
      income: main?.income,
    );
    await pickWithSuggestion(ask, (suggester) => selectCategorySequence(
      context,
      suggester: suggester,
      selectedCategory: main,
      setSelectedCategory: (c) => setState(() => pickedCategory = (
            categoryPk: c.categoryPk,
            subCategoryPk:
                c.categoryPk == shown?.categoryPk ? shown?.subCategoryPk : null,
          )),
      selectedSubCategory: categories[shown?.subCategoryPk],
      setSelectedSubCategory: (c) => setState(() {
        String? mainPk = pickedCategory?.categoryPk ?? shown?.categoryPk;
        if (mainPk == null) return;
        pickedCategory = (categoryPk: mainPk, subCategoryPk: c?.categoryPk);
      }),
      skipIfSet: false,
      selectedIncomeInitial: main?.income ?? false,
      hideCategoryFks: const [balanceCorrectionCategoryPk],
    ));
  }

  Widget headerCard(AllWallets wallets, List<CompositeItemDraft> items,
      Map<String, TransactionCategory> categories) {
    CategoryChoice? shown =
        pickedCategory ??
            receiptCategory(draft, items,
                total: currencyDiffers(wallets)
                    ? -(amountPaid(wallets) ?? itemsAmount(items))
                    : null);
    double? own = ownAmount(wallets);
    double? goal = target(wallets);
    double sum = itemsAmount(items);
    bool adds = goal != null && (goal - sum).abs() < 0.005;
    return Container(
      margin: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 4),
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 15, vertical: 12),
      decoration: BoxDecoration(
        color: appStateSettings["materialYou"]
            ? Theme.of(context).colorScheme.secondaryContainer.withOpacity(0.5)
            : getColor(context, "canvasContainer"),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CategoryIcon(
                key: const ValueKey("receipt-category"),
                category:
                    categories[shown?.categoryPk] ?? receiptWithoutCategory(),
                size: 24,
                sizePadding: 14,
                margin: EdgeInsetsDirectional.zero,
                borderRadius: 100,
                canEditByLongPress: false,
                onTap: () => pickCategory(shown, categories),
              ),
              SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // A date that doesn't fit beside the merchant goes under it.
                    SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        spacing: 8,
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          TextFont(
                            text: widget.result.merchant ?? "receipt".tr(),
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            maxLines: 2,
                          ),
                          BesideLabel(
                            labelSize: 18,
                            textSize: 14,
                            child: receiptDate(),
                          ),
                        ],
                      ),
                    ),
                    Tappable(
                      key: const ValueKey("receipt-category-name"),
                      color: Colors.transparent,
                      borderRadius: 8,
                      onTap: () => pickCategory(shown, categories),
                      child: CategoryPickerLabel(
                        text: categories[shown?.categoryPk]?.name ??
                            "select-category".tr(),
                        fontSize: 14,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: 4),
          Wrap(
            spacing: 10,
            runSpacing: 2,
            alignment: WrapAlignment.spaceBetween,
            children: [
              TextFont(
                text: own == null
                    ? account(wallets)?.name ?? ""
                    : existing
                        ? "card-charge-kept".tr(args: [
                            (own > 0 ? "−" : "+") + ownMoney(wallets, own),
                          ])
                        : "expected-amount".tr(args: [ownMoney(wallets, own)]),
                fontSize: 14,
                textColor: getColor(context, "textLight"),
              ),
              if (goal != null)
                TextFont(
                  key: const ValueKey("receipt-check-line"),
                  text: adds
                      ? "items-equal-total".tr(args: [
                          money(wallets, facing(wallets, sum)),
                          money(wallets, facing(wallets, goal)),
                        ])
                      : "items-of-total".tr(args: [
                          money(wallets, facing(wallets, sum)),
                          money(wallets, facing(wallets, goal)),
                        ]),
                  fontSize: 14,
                  maxLines: 2,
                  textColor: adds
                      ? getColor(context, "incomeAmount")
                      : getColor(context, "warningOrange"),
                ),
            ],
          ),
        ],
      ),
    );
  }

  // The purchase's date and time, which a tap changes. A day that is far in the past or in the future is
  // orange.
  Widget receiptDate() {
    bool standsOut = !existing && unusualDate(date) != null;
    return Tappable(
      key: const ValueKey("receipt-date"),
      color: Colors.transparent,
      borderRadius: 8,
      onTap: pickDate,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(vertical: 2),
        child: TextFont(
          text: dateWithOtherYear(date) +
              " · " +
              DateFormat.Hm(context.locale.toString()).format(date),
          fontSize: 14,
          fontWeight: standsOut ? FontWeight.bold : FontWeight.normal,
          textColor:
              getColor(context, standsOut ? "warningOrange" : "textLight"),
        ),
      ),
    );
  }

  Future<void> pickDate() async {
    DateTime? day = await showCustomDatePicker(context, date);
    if (day == null || !mounted) return;
    setState(() {
      date = DateTime(day.year, day.month, day.day, date.hour, date.minute);
      dateFromReceipt = false;
    });
  }

  // Says how much the receipt takes off the whole purchase and lets the user choose where it goes.
  Widget receiptDiscountCard(AllWallets wallets) {
    return Container(
      key: const ValueKey("receipt-discount-card"),
      margin: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 4),
      padding: const EdgeInsetsDirectional.only(start: 15, end: 15, top: 10, bottom: 12),
      decoration: BoxDecoration(
        color: appStateSettings["materialYou"]
            ? Theme.of(context).colorScheme.secondaryContainer.withOpacity(0.5)
            : getColor(context, "canvasContainer"),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFont(
            text: "receipt-discount-amount".tr(
                args: ["−" + money(wallets, receiptDiscountTotal().abs())]),
            fontSize: 15,
            fontWeight: FontWeight.bold,
            maxLines: 2,
          ),
          SizedBox(height: 2),
          TextFont(
            text: receiptDiscounts == ReceiptDiscountMode.perCategory
                ? "receipt-discount-per-category-description".tr()
                : "receipt-discount-in-lines-description".tr(),
            fontSize: 13,
            maxLines: 4,
            textColor: getColor(context, "textLight"),
          ),
          SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<ReceiptDiscountMode>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: ReceiptDiscountMode.spread,
                  label: Text("in-the-lines".tr()),
                ),
                ButtonSegment(
                  value: ReceiptDiscountMode.perCategory,
                  label: Text("one-per-category".tr()),
                ),
              ],
              selected: {receiptDiscounts},
              onSelectionChanged: (values) => setReceiptDiscounts(values.first),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> stateCards(AllWallets wallets, List<CompositeItemDraft> items) {
    List<Widget> cards = [];
    double? own = currencyDiffers(wallets) ? null : ownAmount(wallets);
    double? goal = target(wallets);
    double sum = itemsAmount(items);
    if (goal != null && (goal - sum).abs() >= 0.005) {
      double gap = roundToDecimals(goal - sum, decimals(wallets));
      // Something is missing when the gap points the same way as the total, also for an income.
      bool missing = gap.isNegative == goal.isNegative;
      cards.add(_WarningCard(
        key: const ValueKey("receipt-mismatch"),
        title: (missing ? "amount-not-itemized" : "items-exceed-total-by")
            .tr(args: [money(wallets, gap.abs())]),
        description: (own == null
                ? "lines-add-up-to-receipt"
                : existing
                    ? "lines-add-up-to-charge"
                    : "lines-add-up-to-typed")
            .tr(args: [
              money(wallets, facing(wallets, sum)),
              money(wallets, facing(wallets, goal)),
            ]) +
            (missing ? " " + "difference-goes-to-rest".tr() : ""),
      ));
    }
    return cards;
  }
}

// An amber card for a state of the review, such as a total that doesn't add up.
class _WarningCard extends StatelessWidget {
  const _WarningCard({
    required this.title,
    this.description,
    super.key,
  });

  final String title;
  final String? description;

  @override
  Widget build(BuildContext context) {
    Color warning = getColor(context, "warningOrange");
    return Container(
      margin: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 4),
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 15, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: warning, width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _Dot(color: warning),
              SizedBox(width: 8),
              Expanded(
                child: TextFont(
                  text: title,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  maxLines: 3,
                  textColor: warning,
                ),
              ),
            ],
          ),
          if (description != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4),
              child: TextFont(
                text: description!,
                fontSize: 13,
                maxLines: 5,
                textColor: getColor(context, "textLight"),
              ),
            ),
        ],
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color, super.key});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

// One line of the review: the category icon, the line text, its category, quantity or discount, and
// the amount. A transfer has the account at its other end in place of a category. An amber dot marks a line to check.
class _ReviewRow extends StatelessWidget {
  const _ReviewRow({
    required this.row,
    required this.category,
    required this.subCategory,
    required this.folded,
    required this.foldedLines,
    required this.currencyKey,
    required this.decimals,
    required this.onTap,
    this.suggestion,
    super.key,
  });

  // The suggestion that the category comes from.
  final CategorySuggestion? suggestion;
  final ReceiptItemLine row;
  final TransactionCategory? category;
  final TransactionCategory? subCategory;
  final bool folded;
  final int foldedLines;
  final String? currencyKey;
  final int decimals;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    CompositeItemDraft item = row.item;
    String money(double amount) => convertToMoney(wallets, amount,
        currencyKey: currencyKey, decimals: decimals);
    String categoryLabel = category == null
        ? "select-category".tr()
        : subCategory == null
            ? category!.name
            : category!.name + " · " + subCategory!.name;
    String? transferAccount = wallets.indexedByPk[item.transferWalletPk]?.name;
    bool unnamed = item.name.trim().isEmpty;
    String title = !unnamed
        ? item.name
        : item.isTransfer
            ? unnamedTransferTitle(item, transferAccount)
            : categoryLabel;
    // Everything under the name starts 3 in, as the margin of a chip has it, and so does the name.
    List<Widget> meta = [
      if (row.flagged) ...[
        Padding(
          // What follows the dot brings a margin of 3 too.
          padding: const EdgeInsetsDirectional.only(start: 3, end: 1),
          child: _Dot(
            key: const ValueKey("receipt-line-dot"),
            color: getColor(context, "warningOrange"),
          ),
        ),
      ],
      if (folded)
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 3),
          child: TextFont(
            text: foldedLines == 1
                ? "one-line".tr()
                : "n-lines".tr(args: [foldedLines.toString()]),
            fontSize: 12,
            textColor: getColor(context, "textLight"),
          ),
        ),
      if (item.isTransfer) ...[
        if (!unnamed && transferAccount != null) transferChip(context, item, transferAccount),
      ] else if (!folded)
        TransactionTag(
          color: category == null
              ? getColor(context, "warningOrange")
              : HexColor(category!.colour,
                  defaultColor: Theme.of(context).colorScheme.primary),
          name: categoryLabel +
              (row.flagged && category != null && suggestion?.sure != true
                  ? "?"
                  : ""),
        ),
      if (!folded) ...[
        if (item.quantity != null && item.unitPrice != null)
          TransactionTag(
            color: Colors.grey,
            name: formatQuantity(item.quantity!, item.quantityUnit) +
                " × " +
                convertToMoney(wallets, item.unitPrice!,
                    currencyKey: currencyKey,
                    decimals: decimals,
                    addCurrencyName: false,
                    allDecimals: true),
          ),
        if (row.discount != null && row.grossAmount != null)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 4),
            child: TextFont(
              text: "line-with-discount".tr(args: [
                money(row.grossAmount!),
                "−" + money(row.discount!.abs()),
              ]),
              fontSize: 12,
              textColor: getColor(context, "textLight"),
            ),
          ),
      ],
    ];
    Widget icon = CategoryIcon(
      categoryPk: item.isTransfer ? balanceCorrectionCategoryPk : item.categoryPk ?? "-1",
      category: category,
      size: 22,
      sizePadding: 14,
      margin: EdgeInsetsDirectional.zero,
      borderRadius: 100,
      canEditByLongPress: false,
    );
    return Tappable(
      color: Colors.transparent,
      onTap: folded ? null : onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
        child: Row(
          children: [
            suggestion == null || suggestion!.known
                ? icon
                : SuggestedRowIcon(
                    key: ValueKey("receipt-suggestion-${row.sourceIndex}"),
                    suggestion: suggestion!,
                    size: 36,
                    child: icon,
                  ),
            SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 3),
                    child: TextFont(
                      text: title,
                      fontSize: 15,
                      maxLines: 2,
                    ),
                  ),
                  // The printed name under the user's own, to compare the line with the receipt.
                  if (!folded &&
                      row.sourceIndex >= 0 &&
                      (!unnamed || item.isTransfer) &&
                      title.trim() != row.sourceText.trim())
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: 3, top: 1),
                      child: TextFont(
                        text: row.sourceText,
                        fontSize: 12,
                        maxLines: 2,
                        textColor: getColor(context, "textLight"),
                      ),
                    ),
                  if (meta.isNotEmpty)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(top: 2),
                      child: Wrap(
                        runSpacing: 2,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: meta,
                      ),
                    ),
                ],
              ),
            ),
            SizedBox(width: 8),
            TextFont(
              text: (item.amount < 0 ? "−" : "+") + money(item.amount.abs()),
              fontSize: 15,
              fontWeight: FontWeight.bold,
              textColor: item.amount < 0
                  ? getColor(context, "expenseAmount")
                  : getColor(context, "incomeAmount"),
            ),
          ],
        ),
      ),
    );
  }
}
