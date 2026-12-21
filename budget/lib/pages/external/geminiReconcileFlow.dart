import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/geminiSuggestionsPage.dart';
import 'package:budget/pages/external/reviewActions.dart' show ReviewOption, reviewSnackbar;
import 'package:budget/pages/geminiSettingsPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/external/geminiReconcile.dart';
import 'package:budget/struct/external/geminiReconcileDiagnostics.dart';
import 'package:budget/struct/external/geminiSuggestionStore.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/gemini/geminiSettings.dart';
import 'package:budget/widgets/askGeminiSheet.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/diagnosticsSheet.dart' show openSendToDevelopers;
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Asking Gemini to pair the rows that Cashcaval could not (EA-46, docs/features/external-accounts.md
// §5.6, §7.8, §11.2). Every request starts from the user's tap on "Ask Gemini" in the review queue's
// row actions or in the balance check, and goes through the Ask Gemini sheet that lists what is sent.

// Thrown when a request still holds the name of a person. Nothing is sent.
class ReconcileLeakException implements Exception {
  const ReconcileLeakException(this.names);
  final List<String> names;

  @override
  String toString() => "ReconcileLeakException(${names.length} names)";
}

// Sends `request`, checks the answer against `input` and stores what passes on the device. The leak
// check runs here again, so no path sends a request that holds a person's name. Throws a
// ReconcileLeakException for a leak and a GeminiException for a failed call or an unreadable answer.
// When `isCancelled` returns true once the answer is there, nothing of it is kept, so the suggestions
// and the attempt of an earlier request stay.
Future<ReconcileOutcome> sendReconcileRequest(
  GeminiRequest request,
  ReconcileInput input, {
  GeminiClient? client,
  GeminiSuggestionStore? store,
  DateTime? now,
  bool Function()? isCancelled,
}) async {
  bool cancelled() => isCancelled?.call() ?? false;
  List<String> leaks = reconcileRequestLeaks(request, input.knownNames);
  if (leaks.isNotEmpty) throw ReconcileLeakException(leaks);
  store ??= geminiSuggestionStore;
  DateTime at = now ?? DateTime.now();
  GeminiResponse? response;
  ReconcileOutcome? outcome;
  try {
    response = await (client ?? geminiClient).send(request);
    outcome = validateReconcileAnswer(
      response.json,
      input,
      rejected: await store.rejected(),
      now: now,
    );
  } catch (error) {
    if (!cancelled()) _recordAttempt(request, input, at, response, null, error);
    rethrow;
  }
  if (cancelled()) return outcome;
  _recordAttempt(request, input, at, response, outcome, null);
  await store.replacePending(
    input.accountPk,
    outcome.suggestions,
    ReconcileRun(
      at: now ?? DateTime.now(),
      bankRows: input.banks.length,
      cashcavalRows: input.cashcaval.length,
      dropped: outcome.dropped,
      difference: input.difference,
      summary: outcome.summary,
    ),
  );
  return outcome;
}

// Keeps the request and its answer in memory, so that a problem with the answer can be sent to the
// developers.
void _recordAttempt(GeminiRequest request, ReconcileInput input, DateTime at, GeminiResponse? response,
    ReconcileOutcome? outcome, Object? error) {
  reconcileAttempts.record(
    input.accountPk,
    ReconcileAttempt(
      request: request,
      bankRows: input.banks.length,
      cashcavalRows: input.cashcaval.length,
      otherRows: input.others.length,
      hadDifference: input.difference != null,
      at: at,
      answerText: response?.text,
      outcome: outcome,
      error: error,
    ),
  );
}

// Opens the "Send to the Developers" sheet for the latest request of `accountPk`, when there is one.
// The sheet shows the request and the answer that would be sent, and nothing leaves before the user
// ticks the acknowledgement and presses a button.
Future<void> sendReconcileToDevelopers(BuildContext context, String accountPk) async {
  ReconcileAttempt? attempt = reconcileAttempts.of(accountPk);
  if (attempt == null) return;
  DiagnosticsBundle bundle;
  try {
    bundle = buildReconcileDiagnostics(attempt);
  } catch (_) {
    if (!context.mounted) return;
    await openPopup(
      context,
      icon: externalIcon(Icons.error_outline, Icons.error_rounded),
      title: "diagnostics-prepare-failed".tr(),
      description: "diagnostics-prepare-failed-reconcile".tr(),
      onSubmitLabel: "ok".tr(),
      onSubmit: () => popRoute(context),
    );
    return;
  }
  if (!context.mounted) return;
  await openSendToDevelopers(
    context,
    bundle: bundle,
    warning: "diagnostics-warning-reconcile".tr(),
    acknowledgement: "diagnostics-understood-reconcile".tr(),
  );
}

ReconcileLabels _labels() => ReconcileLabels(
      context: "gemini-reconcile-part-difference".tr(),
      bank: "gemini-reconcile-part-bank".tr(),
      cashcaval: "gemini-reconcile-part-cashcaval".tr(),
      other: "gemini-reconcile-part-other".tr(),
    );

// Opens the sheet that offers the suggestions kept on the device, or to ask again. Returns true to open
// them, false to ask again, and null when the user closes it.
Future<bool?> _savedOrAsk(BuildContext context, int saved) async {
  dynamic picked = await openBottomSheet(
    context,
    PopupFramework(
      title: "gemini-reconcile-saved".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ReviewOption(
            key: const ValueKey("gemini-open-saved"),
            icon: externalIcon(Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
            title: externalCount("gemini-reconcile-open-saved", saved),
            onTap: () => popRoute(context, true),
          ),
          ReviewOption(
            key: const ValueKey("gemini-ask-new"),
            icon: externalIcon(Icons.refresh_outlined, Icons.refresh_rounded),
            title: "gemini-ask-again".tr(),
            onTap: () => popRoute(context, false),
          ),
          SizedBox(height: 6),
        ],
      ),
    ),
  );
  return picked is bool ? picked : null;
}

// Asks Gemini about the unmatched rows of `account` and opens its suggestions. `focusPk` puts one
// bank row first. With `showSuggestions` false, the flow returns after storing the answer, for a
// page that already shows them. Returns whether a request went out and was answered.
Future<bool> askGeminiToReconcile(
  BuildContext context,
  ExternalAccount account, {
  String? focusPk,
  bool showSuggestions = true,
}) async {
  if (showSuggestions) {
    int saved = (await geminiSuggestionStore.pending(account.externalAccountPk)).length;
    if (saved > 0 && context.mounted) {
      bool? open = await _savedOrAsk(context, saved);
      if (open == null || !context.mounted) return false;
      if (open) {
        await pushRoute(context, GeminiSuggestionsPage(externalAccountPk: account.externalAccountPk));
        return false;
      }
    }
  }
  ReconcileInput input = await loadReconcileInput(database, account, focusPk: focusPk);
  if (!context.mounted) return false;
  if (input.isEmpty) {
    reviewSnackbar(
      "gemini-reconcile-nothing".tr(),
      icon: externalIcon(Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
    );
    return false;
  }
  GeminiRequest built = buildReconcileRequest(input, model: currentGeminiModel(), labels: _labels());
  if (reconcileRequestLeaks(built, input.knownNames).isNotEmpty) {
    await _showLeak(context);
    return false;
  }
  GeminiRequest? request = await confirmGeminiRequest(
    context,
    subtitle: account.name,
    instructionsSummary: "gemini-reconcile-instructions-summary".tr(),
    buildRequest: (_) => buildReconcileRequest(input, model: currentGeminiModel(), labels: _labels()),
  );
  if (request == null || !context.mounted) return false;

  bool cancelled = false;
  _AskOutcome? outcome = await openBottomSheet(
    context,
    _AskingSheet(answer: sendReconcileRequest(request, input, isCancelled: () => cancelled)),
  );
  if (outcome == null) cancelled = true;
  if (outcome == null || !context.mounted) return false;
  Object? error = outcome.error;
  if (error is ReconcileLeakException) {
    await _showLeak(context);
    return false;
  }
  if (error != null) {
    await _showFailure(context, error, request, input.accountPk);
    return false;
  }
  if (showSuggestions) {
    await pushRoute(context, GeminiSuggestionsPage(externalAccountPk: account.externalAccountPk));
  }
  return true;
}

Future<void> _showLeak(BuildContext context) => openPopup(
      context,
      icon: externalIcon(Icons.privacy_tip_outlined, Icons.privacy_tip_rounded),
      title: "gemini-reconcile-leak-title".tr(),
      description: "gemini-reconcile-leak".tr(),
      onSubmitLabel: "ok".tr(),
      onSubmit: () => popRoute(context),
    );

Future<void> _showFailure(BuildContext context, Object error, GeminiRequest request, String accountPk) {
  bool gemini = error is GeminiException;
  bool fixInSettings = gemini && error.fixInSettings;
  bool sendable = reconcileAttempts.of(accountPk)?.hasProblem ?? false;
  return openPopup(
    context,
    icon: externalIcon(Icons.error_outline, Icons.error_rounded),
    title: "gemini-reconcile-failed".tr(),
    description: gemini ? error.message(model: request.model) : error.toString(),
    onSubmitLabel: fixInSettings ? "open-gemini-settings".tr() : "ok".tr(),
    onSubmit: () {
      popRoute(context);
      if (fixInSettings) pushRoute(context, GeminiSettingsPage());
    },
    onCancelLabel: fixInSettings
        ? "cancel".tr()
        : sendable
            ? "diagnostics-send-to-developers".tr()
            : null,
    onCancel: fixInSettings
        ? () => popRoute(context)
        : sendable
            ? () {
                popRoute(context);
                sendReconcileToDevelopers(context, accountPk);
              }
            : null,
  );
}

class _AskOutcome {
  const _AskOutcome({this.outcome, this.error});
  final ReconcileOutcome? outcome;
  final Object? error;
}

// "Asking Gemini…" while the answer comes. Pops the outcome or the error. Cancel, Back or a tap outside
// pops nothing, and the caller then drops an answer that arrives later.
class _AskingSheet extends StatefulWidget {
  const _AskingSheet({required this.answer});

  final Future<ReconcileOutcome> answer;

  @override
  State<_AskingSheet> createState() => _AskingSheetState();
}

class _AskingSheetState extends State<_AskingSheet> {
  @override
  void initState() {
    super.initState();
    widget.answer.then(
      (outcome) => finish(_AskOutcome(outcome: outcome)),
      onError: (Object error) => finish(_AskOutcome(error: error)),
    );
  }

  // Closes the sheet with the outcome. A sheet that is already closing is still mounted while it
  // slides out, and a pop would then close the page below it.
  void finish(_AskOutcome outcome) {
    if (mounted && (ModalRoute.of(context)?.isActive ?? false)) popRoute(context, outcome);
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "gemini-reconcile-asking".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: LinearProgressIndicator(minHeight: 6),
          ),
          SizedBox(height: 12),
          TextFont(
            text: "gemini-reconcile-asking-description".tr(),
            fontSize: 14,
            maxLines: 4,
            textAlign: TextAlign.center,
          ),
          SizedBox(height: 15),
          Button(
            key: const ValueKey("gemini-cancel-asking"),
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
