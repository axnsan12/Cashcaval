import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/aiSuggestionsPage.dart';
import 'package:budget/pages/external/reviewActions.dart' show ReviewOption, reviewSnackbar;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/aiReconcileDiagnostics.dart';
import 'package:budget/struct/external/aiSuggestionActions.dart' show suggestionsAbout;
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:budget/struct/external/reconcileConversation.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProviders.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature, aiModelNeedsTraining, decisionModelBeside;
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/aiFeatureGate.dart';
import 'package:budget/widgets/askAiSheet.dart';
import 'package:budget/widgets/diagnosticsSheet.dart' show openSendToDevelopers;
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Asking AI which of the rows that Cashcaval could not pair belong together (EA-46,
// docs/features/external-accounts.md §5.6, §7.8, §11.2). Every request starts from the user's tap on
// "Ask AI" in the review queue's row actions or in the balance check, and goes through the Ask AI
// sheet that lists what is sent. A text model gets the rows and can ask for more of them
// (reconcileConversation.dart). Its suggestions stay on the device until the user clears them.

// Runs `conversation`, or goes on with it, and stores what follows from it for each account that it asks about. Throws an
// AiException for a failed call or when no findings come, and a ReconcileLeakException before a person's name would go
// out in the rows that the model asks for. Once `cancellation` is cancelled, nothing of the answer is kept, so the
// suggestions and the attempt of an earlier question stay.
Future<Map<String, ReconcileOutcome>> sendReconcileConversation(
  ReconcileConversation conversation, {
  ReconcileConverse converse = converseAi,
  ReconcileDecide decide = decideAi,
  AiSuggestionStore? store,
  DateTime? now,
  AiCancellation? cancellation,
}) async {
  bool cancelled() => cancellation?.isCancelled ?? false;
  DateTime at = now ?? DateTime.now();
  ReconcileCase subject = conversation.scribe.subject;
  void record(Map<String, ReconcileOutcome>? outcomes, Object? error) {
    String? said = conversation.transcript;
    if (said == null && error is AiException) said = error.answer;
    for (ReconcileAccount account in subject.askedAccounts) {
      _recordAttempt(conversation.request, account.input, at, said, outcomes?[account.pk], error,
          conversation.scribe.hidden);
    }
  }

  ReconcileAnswer answer;
  try {
    answer = await conversation.run(
      converse: converse,
      decide: decide,
      cancellation: cancellation,
      onFetched: (rows) =>
          cancellation?.progress.value = externalCount("gemini-reconcile-more-sent", rows),
    );
  } catch (error) {
    if (!cancelled()) record(null, error);
    rethrow;
  }
  Map<String, ReconcileOutcome> outcomes = subject.outcomesOf(answer.findings, now: at);
  if (cancelled()) return outcomes;
  record(outcomes, null);
  for (ReconcileAccount account in subject.askedAccounts) {
    ReconcileOutcome outcome = outcomes[account.pk]!;
    // The earlier suggestions of the account give way.
    await (store ?? aiSuggestionStore).replacePending(
      account.pk,
      outcome.suggestions,
      ReconcileRun(
        at: at,
        bankRows: account.input.banks.length,
        cashcavalRows: account.input.cashcaval.length,
        asked: subject.fits.where((fit) => fit.rows.any((row) => row.accountPk == account.pk)).length,
        missing: outcome.missing,
        breakdown: outcome.breakdown,
        difference: outcome.difference,
        found: outcome.suggestions.length,
        model: conversation.request.model,
        advice: answer.advice,
      ),
    );
  }
  return outcomes;
}

// Keeps the request and its answer in memory, so that a problem with the answer can be sent to the
// developers.
void _recordAttempt(AiRequest request, ReconcileInput input, DateTime at, String? answerText,
    ReconcileOutcome? outcome, Object? error, bool hidden) {
  reconcileAttempts.record(
    input.accountPk,
    ReconcileAttempt(
      request: request,
      bankRows: input.banks.length,
      cashcavalRows: input.cashcaval.length,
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

// What a tap on "Ask AI" for one account opens or asks about.
enum _AskScope { saved, account, everyAccount }

// Lets the user pick between the suggestions of `account` kept on the device, a question about it, and one about it and
// the other accounts of `queues`, the queues with rows to review. Returns null when the user closes the sheet.
Future<_AskScope?> _pickScope(
  BuildContext context,
  ExternalAccount account, {
  required int saved,
  required List<ReviewAccountQueue> queues,
}) async {
  int rowsOf(Iterable<ReviewAccountQueue> of) => ReviewQueues(queues: of.toList(), accounts: const {}).badgeCount;
  int own = rowsOf(queues.where((q) => q.account.externalAccountPk == account.externalAccountPk));
  int others = queues.where((q) => q.account.externalAccountPk != account.externalAccountPk).length;
  dynamic picked = await openBottomSheet(
    context,
    PopupFramework(
      title: (others > 0 ? "ask-gemini" : "gemini-reconcile-saved").tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (saved > 0)
            ReviewOption(
              key: const ValueKey("gemini-open-saved"),
              icon: externalIcon(Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
              title: externalCount("gemini-reconcile-open-saved", saved),
              onTap: () => popRoute(context, _AskScope.saved),
            ),
          if (others == 0)
            ReviewOption(
              key: const ValueKey("gemini-ask-new"),
              icon: externalIcon(Icons.refresh_outlined, Icons.refresh_rounded),
              title: "gemini-ask-again".tr(),
              onTap: () => popRoute(context, _AskScope.account),
            )
          else ...[
            ReviewOption(
              key: const ValueKey("gemini-ask-account"),
              icon: externalIcon(Icons.account_balance_outlined, Icons.account_balance_rounded),
              title: "gemini-ask-this-account".tr(),
              description: [
                shadowAccountText(context, account, listen: false),
                if (own > 0) externalCount("review-count", own),
              ].join(" · "),
              onTap: () => popRoute(context, _AskScope.account),
            ),
            ReviewOption(
              key: const ValueKey("gemini-ask-every-account"),
              icon: externalIcon(Icons.account_tree_outlined, Icons.account_tree_rounded),
              title: "gemini-ask-every-account".tr(),
              description: [
                "gemini-reconcile-accounts".tr(args: [(others + 1).toString()]),
                externalCount("review-count", rowsOf(queues)),
              ].join(" · "),
              onTap: () => popRoute(context, _AskScope.everyAccount),
            ),
          ],
          SizedBox(height: 6),
        ],
      ),
    ),
  );
  return picked is _AskScope ? picked : null;
}

const String _hideOption = "hide-names-and-numbers";

// Asks AI about the unmatched rows of `account`, or of every account with rows to review when the user picks that, and
// shows the suggestions. `focusPk` puts one bank row first. `onAnswer` shows them in place of a new page, for a page
// of suggestions that is open already: it gets the account, or null for every one.
Future<void> askAiToReconcile(
  BuildContext context,
  ExternalAccount account, {
  String? focusPk,
  void Function(String? externalAccountPk)? onAnswer,
}) async {
  if (!await checkAiFeature(context, AiFeature.reconcile)) return;
  String pk = account.externalAccountPk;
  // The page with the suggestions doesn't offer to open them.
  int saved = onAnswer == null ? (await suggestionsAbout(database, pk)).length : 0;
  List<ReviewAccountQueue> queues = [
    for (ReviewAccountQueue q in (await ReviewStore.of(database).load()).queues)
      if (q.queue.badgeCount > 0) q,
  ];
  List<ExternalAccount> others = [
    for (ReviewAccountQueue q in queues)
      if (q.account.externalAccountPk != pk) q.account,
  ];
  if (!context.mounted) return;
  _AskScope? scope = saved > 0 || others.isNotEmpty
      ? await _pickScope(context, account, saved: saved, queues: queues)
      : _AskScope.account;
  if (scope == null || !context.mounted) return;
  bool every = scope == _AskScope.everyAccount;
  if (scope != _AskScope.saved &&
      !await askAiAboutAccounts(context, [account, if (every) ...others], focusPk: focusPk)) {
    return;
  }
  if (onAnswer != null) return onAnswer(every ? null : pk);
  if (context.mounted) await pushRoute(context, AiSuggestionsPage(externalAccountPk: every ? null : pk));
}

// Asks AI about the unmatched rows of `accounts` in one conversation, since money that moves between them only makes
// sense with all of them in view. Stores an answer for each. Returns whether there is one.
Future<bool> askAiAboutAccounts(
  BuildContext context,
  List<ExternalAccount> accounts, {
  String? focusPk,
}) async {
  if (!await checkAiFeature(context, AiFeature.reconcile)) return false;
  ReconcileCase subject = await loadReconcileCase(database, accounts,
      focusPk: focusPk, rejected: await aiSuggestionStore.rejected());
  if (!context.mounted) return false;
  if (subject.isEmpty) {
    _nothingToAsk();
    return false;
  }
  String language = context.locale.languageCode;
  int conflicts = subject.gaps.length + subject.questions.length;
  DateTime first = subject.askedAccounts.map(subject.startOf).reduce((a, b) => a.isBefore(b) ? a : b);
  String since = "gemini-reconcile-since".tr(args: [externalDateText(first)]);
  // The conversation of the request that the sheet shows. One that failed goes on where it stopped when the same request
  // is sent again, also after a visit to the AI settings.
  ReconcileConversation? conversation;
  // The decision model that the user picked on the sheet.
  String? pickedDecisionModel;
  ReconcileConversation open(String model, bool hidden) {
    ReconcileScribe scribe = ReconcileScribe(subject, hidden: hidden);
    String decisionModel = decisionModelBeside(model, picked: pickedDecisionModel);
    ReconcileConversation opened = ReconcileConversation(
      buildReconcileConversation(
        scribe,
        model: model,
        decisionModel: aiModelNeedsTraining(decisionModel) ? null : decisionModel,
        language: language,
        labels: [
          "gemini-reconcile-send-bank".tr(),
          "gemini-reconcile-send-transactions".tr(),
          "gemini-reconcile-send-fits".tr(),
        ],
        notes: [
          externalCount("gemini-suggestions-bank-rows", subject.banks.length) + " · " + since,
          externalCount("gemini-suggestions-transactions", subject.entries.length) + " · " + since,
          [
            "gemini-reconcile-by-amount".tr(args: [subject.fits.length.toString()]),
            if (conflicts > 0) externalCount("gemini-reconcile-conflicts", conflicts),
          ].join(" · "),
        ],
      ),
      scribe,
    );
    return conversation = conversation == null ? opened : opened.after(conversation!);
  }

  try {
    open("", true);
  } on ReconcileLeakException {
    await _showLeak(context);
    return false;
  }
  AiAnswer<Map<String, ReconcileOutcome>>? answer = await askAi(
    context,
    subtitle: accounts.length == 1
        ? shadowAccountName(context, accounts.single, listen: false)
        : "gemini-reconcile-accounts".tr(args: [accounts.length.toString()]),
    askingTitle: "gemini-reconcile-asking".tr(),
    askingDescription: "gemini-reconcile-conversing".tr(),
    failedTitle: "gemini-reconcile-failed".tr(),
    instructionsSummary: "gemini-reconcile-rows-instructions-summary".tr(),
    functionsSummary: "gemini-more-rows-description".tr(namedArgs: {
      "count": reconcileFetchLimit.toString(),
      "currency": {for (ExternalAccount a in accounts) a.currency.toUpperCase()}.join(", "),
    }),
    options: [
      AiSendOption(
        key: _hideOption,
        title: "gemini-reconcile-hide".tr(),
        description: "gemini-reconcile-hide-description".tr(),
      ),
    ],
    onPickDecisionModel: (model) => pickedDecisionModel = model,
    buildRequest: (options, model) => open(model, options[_hideOption] ?? true).request,
    send: (request, cancellation) {
      ReconcileConversation held = conversation!;
      if (held.isOver) held = open(request.model, held.scribe.hidden);
      return sendReconcileConversation(held, cancellation: cancellation);
    },
    describeError: (error, request) =>
        _describeFailure(error, request, accounts.first.externalAccountPk),
  );
  return answer != null;
}

void _nothingToAsk() => reviewSnackbar(
      "gemini-reconcile-nothing".tr(),
      icon: externalIcon(Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
    );

Future<void> _showLeak(BuildContext context) => openPopup(
      context,
      icon: externalIcon(Icons.privacy_tip_outlined, Icons.privacy_tip_rounded),
      title: "gemini-reconcile-leak-title".tr(),
      description: "gemini-reconcile-leak".tr(),
      onSubmitLabel: "ok".tr(),
      onSubmit: () => popRoute(context),
    );

// Returns the error for the Ask AI sheet, or null for the provider's own message. An answer that can't be
// read can go to the developers from there.
AiSheetError? _describeFailure(Object error, AiRequest request, String accountPk) {
  if (error is ReconcileLeakException) {
    return AiSheetError(
      title: "gemini-reconcile-leak-title".tr(),
      message: "gemini-reconcile-leak".tr(),
    );
  }
  bool gemini = error is AiException;
  if (gemini && error.fixInSettings) return null;
  if (!(reconcileAttempts.of(accountPk)?.hasProblem ?? false)) return null;
  return AiSheetError(
    message: gemini ? error.message(model: request.model) : error.toString(),
    onSendToDevelopers: (context) => sendReconcileToDevelopers(context, accountPk),
  );
}
