import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiPrompts.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart' show openRouterTrainingAllowed;
import 'package:budget/struct/ai/openRouterModels.dart' show openRouterModelTakesTemperature;
import 'package:budget/struct/compositeTransactions.dart' show CompositeItemDraft;
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/external/statementDiagnostics.dart' show currentDiagnosticsEnvironment;
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/receiptScanRecord.dart';
import 'package:flutter/foundation.dart' show mapEquals;

// The diagnostics bundle of one receipt scan (docs/diagnostics.md): the receipt as the model got it, every request with
// its answer, and the items that the review shows. It is built for the confirmation sheet, and it leaves the device only
// when the user confirms there. Nothing here names the account, another transaction or an API key.

const String receiptBundleKind = "receipt";
const String receiptRequestsFileName = "requests.json";
const String receiptPreviewFileName = "preview.json";

// Whether a request of the scan, also a failed one, holds the names of all the user's categories.
bool receiptCategoriesShared(ReceiptScanRecord record) =>
    record.turns.any((turn) => sharesReceiptCategories(turn.request));

// Builds the bundle of `record`. `preview` is what receiptPreviewJson returned, or null for a scan that failed.
DiagnosticsBundle receiptDiagnosticsBundle(
  ReceiptScanRecord record, {
  required Map<String, Object?>? preview,
  DiagnosticsEnvironment? environment,
}) {
  bool categoriesShared = receiptCategoriesShared(record);
  DiagnosticsReport report = DiagnosticsReport(
    kind: receiptBundleKind,
    environment: environment ?? currentDiagnosticsEnvironment(),
  );
  // The requests of a scan send the same photos, so each name goes in once.
  Map<String, AiAttachment> photos = {
    for (ReceiptScanTurn turn in record.turns)
      for (AiAttachment photo in turn.request.attachments) photo.name: photo,
  };
  report.facts
    ..["photos"] = [
      for (AiAttachment photo in photos.values)
        {
          "name": photo.name,
          "mimeType": photo.mimeType,
          "bytes": photo.size,
          "width": ?photo.width,
          "height": ?photo.height,
        },
    ]
    ..["categoriesShared"] = categoriesShared
    ..["check"] = preview?["check"];
  for (var (int i, ReceiptScanTurn turn) in record.turns.indexed) {
    report.add(DiagnosticsStage(
      "request-${i + 1}",
      ok: turn.error == null,
      detail: _errorText(turn.error),
      elapsed: turn.elapsed,
      data: {
        ..._modelJson(turn.request.model),
        "finishReason": ?turn.finishReason,
      },
    ));
  }
  return DiagnosticsBundle(
    kind: receiptBundleKind,
    environment: report.environment,
    report: report,
    reportDescription: preview == null
        ? "diagnostics-file-receipt-report-failed"
        : "diagnostics-file-receipt-report",
    files: [
      for (AiAttachment photo in photos.values)
        DiagnosticsFile(
          name: photo.name,
          bytes: photo.bytes,
          description: "diagnostics-file-receipt-photo",
        ),
      DiagnosticsFile.json(
        name: receiptRequestsFileName,
        json: [for (ReceiptScanTurn turn in record.turns) _turnJson(turn)],
        description: categoriesShared
            ? "diagnostics-file-receipt-requests-categories"
            : "diagnostics-file-receipt-requests",
      ),
      if (preview != null)
        DiagnosticsFile.json(
          name: receiptPreviewFileName,
          json: preview,
          description: "diagnostics-file-receipt-preview",
        ),
    ],
  );
}

Map<String, Object?> _modelJson(String model) => {
      "provider": aiProviderOf(model).name,
      "model": aiModelId(model),
    };

String? _errorText(Object? error) => switch (error) {
      null => null,
      AiException e => [
          e.kind.name,
          if (e.statusCode != null) "HTTP ${e.statusCode}",
          if (e.detail != null) e.detail!,
        ].join(": "),
      _ => error.toString(),
    };

// One request with its answer. The photos are files of the bundle, so the request only names them.
Map<String, Object?> _turnJson(ReceiptScanTurn turn) {
  AiRequest request = turn.request;
  bool openRouter = aiProviderOf(request.model) == AiProvider.openRouter;
  return {
    "at": turn.at.toUtc().toIso8601String(),
    "elapsedMs": turn.elapsed.inMilliseconds,
    ..._modelJson(request.model),
    // OpenRouter gets a temperature only for a model that takes one.
    "temperature": !openRouter || openRouterModelTakesTemperature(aiModelId(request.model))
        ? request.temperature
        : null,
    if (openRouter) "trainingAllowed": openRouterTrainingAllowed(),
    "ownInstructions": isAiPromptCustom(request.purpose),
    "instructions": request.instructions,
    "data": request.data,
    "attachments": [for (AiAttachment photo in request.attachments) photo.name],
    // What a second look at the receipt added to the first request.
    if (request.followUps.isNotEmpty)
      "followUps": [
        for (AiFollowUp followUp in request.followUps)
          {"answer": followUp.answer, "message": followUp.message},
      ],
    "responseSchema": request.responseSchema,
    "answer": turn.answer,
    "finishReason": turn.finishReason,
    "error": _errorText(turn.error),
  };
}

// What the review made of the answer: the lines as they were read, the items they became, whether these add up, and the
// user's changes. `read` holds the items before the user changed any, and `shown` as they are now. `categoryName`
// returns the name of a category.
//
// An edited item can carry the user's own note, tags, people, goal, budgets or another account. Only the names of these
// fields go in.
Map<String, Object?> receiptPreviewJson({
  required ReceiptScanResult result,
  required List<ReceiptItemLine> read,
  required List<ReceiptItemLine> shown,
  required Set<int> removed,
  required String? Function(String? categoryPk, String? subCategoryPk) categoryName,
  required Map<String, Object?> settings,
  required Map<String, Object?> check,
  required Map<String, Object?> receipt,
}) {
  Map<String, Object?> itemJson(ReceiptItemLine row) => {
        "name": row.item.name,
        // Left out for the printed name and for one that the user typed in the review.
        if (row.namedByRule) "nameFrom": ReceiptCategorySource.itemRule.name,
        "amount": row.item.amount,
        "kind": row.item.kind.name,
        "category": categoryName(row.item.categoryPk, row.item.subCategoryPk),
        "categoryFrom": row.categorySource?.name,
        "quantity": ?row.item.quantity,
        "unit": ?row.item.quantityUnit,
        "unitPrice": ?row.item.unitPrice,
      };
  // What the user changed in a row, or nothing for one that is as it was read.
  Map<String, Object?> changesJson(ReceiptItemLine? old, ReceiptItemLine row) {
    if (old == null) return const {};
    Map<String, Object?> before = itemJson(old);
    List<String> others = _otherChanges(old.item, row.item);
    return {
      if (!mapEquals(before, itemJson(row))) "beforeChange": before,
      if (others.isNotEmpty) "otherFieldsChanged": others,
    };
  }

  Map<String, Object?> lineJson(ReceiptLine line) => {
        "text": line.text,
        "kind": line.kind.name,
        if (line.kind == ReceiptLineKind.discount) "discountScope": line.discountScope.name,
        "amount": line.amount,
        "quantity": ?line.quantity,
        "unit": ?line.unit,
        "unitPrice": ?line.unitPrice,
        "categoryKey": ?line.categoryKey,
        if (line.lowConfidence) "lowConfidence": true,
      };

  Map<int, ReceiptItemLine> before = {for (ReceiptItemLine row in read) row.sourceIndex: row};
  return {
    "receipt": receipt,
    "settings": settings,
    "check": check,
    "lines": [
      for (var (int i, ReceiptLine line) in result.lines.indexed)
        {
          "line": i,
          ...lineJson(line),
          if (removed.contains(i)) "removedByUser": true,
        },
    ],
    // Lines of the answer that repeat earlier ones, which the app left out because the rest adds up.
    if (result.repeated.isNotEmpty)
      "repeatedLines": [for (ReceiptLine line in result.repeated) lineJson(line)],
    "items": [
      for (ReceiptItemLine row in shown)
        {
          // Negative for the discount of a category, which has no line of its own.
          "line": row.sourceIndex,
          ...itemJson(row),
          if (row.flagged) "flagged": true,
          "printedAmount": ?row.grossAmount,
          "discount": ?row.discount,
          ...changesJson(before[row.sourceIndex], row),
        },
    ],
  };
}

// Names the fields that the user changed and that the preview's items leave out.
List<String> _otherChanges(CompositeItemDraft old, CompositeItemDraft now) => [
      if (old.note != now.note) "note",
      if (old.tagPks.join(",") != now.tagPks.join(",")) "tags",
      if (old.personPks.join(",") != now.personPks.join(",")) "people",
      if (old.objectiveFk != now.objectiveFk) "goal",
      if (old.manualBudgetFk != now.manualBudgetFk ||
          old.budgetFksExclude?.join(",") != now.budgetFksExclude?.join(","))
        "budgets",
      if (old.transferWalletPk != now.transferWalletPk) "otherAccount",
    ];
