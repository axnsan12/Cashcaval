import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/receiptDiagnostics.dart';
import 'package:budget/struct/receiptScanRecord.dart';
import 'package:budget/widgets/diagnosticsSheet.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/widgets.dart';

// Opens the page that sends a receipt scan to the developers (docs/diagnostics.md). `preview` is what
// receiptPreviewJson returned, or null for a scan that failed. Only the page holds the files.
Future<void> sendReceiptScan(
  BuildContext context,
  ReceiptScanRecord record, {
  Map<String, Object?>? preview,
}) async {
  await openSendToDevelopers(
    context,
    bundle: receiptDiagnosticsBundle(record, preview: preview),
    warning: switch ((failed: preview == null, categories: receiptCategoriesShared(record))) {
      (failed: false, categories: false) => "diagnostics-warning-receipt",
      (failed: false, categories: true) => "diagnostics-warning-receipt-categories",
      (failed: true, categories: false) => "diagnostics-warning-receipt-failed",
      (failed: true, categories: true) => "diagnostics-warning-receipt-failed-categories",
    }
        .tr(),
    acknowledgement: "diagnostics-understood-receipt".tr(),
    neverIncluded: "diagnostics-never-included-receipt".tr(),
  );
}

// Whether the developers can look into a scan that failed with `error`: the model's answer holds no receipt or can't be
// read, or the provider refused the request itself. The other errors are about the key, the quota or the connection.
bool receiptErrorForDevelopers(Object error) =>
    error is! AiException ||
    const {
      AiErrorKind.malformedAnswer,
      AiErrorKind.blocked,
      AiErrorKind.rejected,
    }.contains(error.kind);
