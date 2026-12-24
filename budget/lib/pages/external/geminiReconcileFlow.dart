import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/geminiSuggestionsPage.dart';
import 'package:budget/pages/external/reviewActions.dart' show ReviewOption, reviewSnackbar;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/external/geminiReconcile.dart';
import 'package:budget/struct/external/geminiReconcileDiagnostics.dart';
import 'package:budget/struct/external/geminiSuggestionStore.dart';
import 'package:budget/struct/external/reconcilePairs.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/widgets/askGeminiSheet.dart';
import 'package:budget/widgets/diagnosticsSheet.dart' show openSendToDevelopers;
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Asking Gemini which of the rows that Cashcaval could not pair belong together (EA-46,
// docs/features/external-accounts.md §5.6, §7.8, §11.2). Every request starts from the user's tap on
// "Ask Gemini" in the review queue's row actions or in the balance check, and goes through the Ask Gemini
// sheet that lists what is sent.

// Thrown when a request still holds the name of a person. Nothing is sent.
class ReconcileLeakException implements Exception {
  const ReconcileLeakException(this.names);
  final List<String> names;

  @override
  String toString() => "ReconcileLeakException(${names.length} names)";
}

// Sends the questions of `request`, which ask about `candidates`, and stores the suggestions that follow
// from the answers on the device. The leak check runs here again, so no path sends a request that holds a
// person's name, unless the user turned hiding off for this request (`hidden` false). Throws a
// ReconcileLeakException for a leak and a GeminiException for a failed call or an unreadable answer.
// Once `cancellation` is cancelled, nothing of the answer is kept, so the suggestions and the attempt of
// an earlier request stay.
Future<ReconcileOutcome> sendReconcileRequest(
  GeminiRequest request,
  List<ReconcileCandidate> candidates,
  ReconcileInput input, {
  GeminiClient? client,
  GeminiSuggestionStore? store,
  DateTime? now,
  GeminiCancellation? cancellation,
  bool hidden = true,
}) async {
  bool cancelled() => cancellation?.isCancelled ?? false;
  if (hidden) {
    List<String> leaks = reconcileRequestLeaks(request, input.knownNames);
    if (leaks.isNotEmpty) throw ReconcileLeakException(leaks);
  }
  DateTime at = now ?? DateTime.now();
  GeminiDecisions decisions;
  try {
    decisions = await (client ?? geminiClient).decide(request, cancellation: cancellation);
  } catch (error) {
    String? answer = error is GeminiException ? error.answer : null;
    if (!cancelled()) _recordAttempt(request, input, at, answer, null, error, hidden);
    rethrow;
  }
  ReconcileOutcome outcome = reconcileOutcome(candidates, decisions.yes, input, now: at);
  if (cancelled()) return outcome;
  _recordAttempt(request, input, at, decisions.text, outcome, null, hidden);
  await _keep(outcome, input, decisions.yes.length, store ?? geminiSuggestionStore, at);
  return outcome;
}

// Stores `outcome` in place of the account's earlier suggestions.
Future<void> _keep(
  ReconcileOutcome outcome,
  ReconcileInput input,
  int asked,
  GeminiSuggestionStore store,
  DateTime at,
) =>
    store.replacePending(
      input.accountPk,
      outcome.suggestions,
      ReconcileRun(
        at: at,
        bankRows: input.banks.length,
        cashcavalRows: input.cashcaval.length,
        asked: asked,
        missing: outcome.missing,
        breakdown: outcome.breakdown,
        difference: outcome.difference,
      ),
    );

// Keeps the request and its answer in memory, so that a problem with the answer can be sent to the
// developers.
void _recordAttempt(GeminiRequest request, ReconcileInput input, DateTime at, String? answerText,
    ReconcileOutcome? outcome, Object? error, bool hidden) {
  reconcileAttempts.record(
    input.accountPk,
    ReconcileAttempt(
      request: request,
      bankRows: input.banks.length,
      cashcavalRows: input.cashcaval.length,
      otherRows: input.others.length,
      hadDifference: input.difference != null,
      hidden: hidden,
      at: at,
      answerText: answerText,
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
    warning: attempt.hidden
        ? "diagnostics-warning-reconcile".tr()
        : "diagnostics-warning-reconcile-shown".tr(),
    acknowledgement: "diagnostics-understood-reconcile".tr(),
  );
}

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

// Describes the questions of a request, for the Ask Gemini sheet.
String _questionsSummary(int candidates) => candidates > reconcileQuestionLimit
    ? "gemini-reconcile-questions-limited".tr(namedArgs: {
        "asked": reconcileQuestionLimit.toString(),
        "all": candidates.toString(),
      })
    : externalCount("gemini-reconcile-questions", candidates);

const String _hideOption = "hide-names-and-numbers";

// Asks Gemini about the unmatched rows of `account` and opens its suggestions. `focusPk` puts one
// bank row first. With `showSuggestions` false, the flow returns after storing the answer, for a
// page that already shows them. Returns whether there is something new to show.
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
  List<ReconcileCandidate> candidates =
      reconcileCandidates(input, rejected: await geminiSuggestionStore.rejected());
  if (!context.mounted) return false;
  if (candidates.isEmpty) {
    // No amounts fit, so there is nothing to ask. The page still says what explains the difference.
    await _keep(reconcileOutcome(candidates, const {}, input), input, 0, geminiSuggestionStore, DateTime.now());
    if (showSuggestions && context.mounted) {
      await pushRoute(context, GeminiSuggestionsPage(externalAccountPk: account.externalAccountPk));
    }
    return true;
  }
  GeminiRequest built = buildReconcileRequest(candidates, input, model: "");
  if (reconcileRequestLeaks(built, input.knownNames).isNotEmpty) {
    await _showLeak(context);
    return false;
  }
  // The sheet builds the request again on every change of the switch, so this is the choice that the
  // request it sends was built with.
  bool hidden = true;
  GeminiAnswer<ReconcileOutcome>? answer = await askGemini(
    context,
    subtitle: account.name,
    askingTitle: "gemini-reconcile-asking".tr(),
    askingDescription: "gemini-reconcile-asking-description".tr(),
    failedTitle: "gemini-reconcile-failed".tr(),
    instructionsSummary: "gemini-reconcile-instructions-summary".tr(),
    questionsSummary: _questionsSummary(candidates.length),
    modelKind: GeminiModelKind.decision,
    options: [
      GeminiSendOption(
        key: _hideOption,
        title: "gemini-reconcile-hide".tr(),
        description: "gemini-reconcile-hide-description".tr(),
      ),
    ],
    buildRequest: (options, model) {
      hidden = options[_hideOption] ?? true;
      return buildReconcileRequest(candidates, input, model: model, hidden: hidden);
    },
    send: (request, cancellation) =>
        sendReconcileRequest(request, candidates, input, cancellation: cancellation, hidden: hidden),
    describeError: (error, request) => _describeFailure(error, request, input.accountPk),
  );
  if (answer == null || !context.mounted) return false;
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

// Returns the error for the Ask Gemini sheet, or null for Gemini's own message. An answer that can't be
// read can go to the developers from there.
GeminiSheetError? _describeFailure(Object error, GeminiRequest request, String accountPk) {
  if (error is ReconcileLeakException) {
    return GeminiSheetError(
      title: "gemini-reconcile-leak-title".tr(),
      message: "gemini-reconcile-leak".tr(),
    );
  }
  bool gemini = error is GeminiException;
  if (gemini && error.fixInSettings) return null;
  if (!(reconcileAttempts.of(accountPk)?.hasProblem ?? false)) return null;
  return GeminiSheetError(
    message: gemini ? error.message(model: request.model) : error.toString(),
    actionLabel: "diagnostics-send-to-developers".tr(),
    onAction: (context) => sendReconcileToDevelopers(context, accountPk),
  );
}
