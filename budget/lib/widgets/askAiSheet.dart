import 'dart:async';
import 'dart:math' show max;

import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/aiProviderPage.dart';
import 'package:budget/pages/aiSettingsPage.dart';
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiPrompts.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/aiTestedModels.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:sliding_sheet/sliding_sheet.dart';

// A switch on the Ask AI sheet that changes what is sent, such as sharing category names.
class AiSendOption {
  const AiSendOption({
    required this.key,
    required this.title,
    this.description,
    this.initialValue = true,
  });

  final String key;
  final String title;
  final String? description;
  final bool initialValue;
}

Map<String, bool> _initialOptions(List<AiSendOption> options) =>
    {for (AiSendOption option in options) option.key: option.initialValue};

// What asking Gemini gave: the request that Gemini answered, as the user left it on the sheet, and what
// `send` made of the answer.
class AiAnswer<T> {
  const AiAnswer({required this.request, required this.value});

  final AiRequest request;
  final T value;
}

// Why a request failed, as the Ask AI sheet shows it, with what the user can do about it.
class AiSheetError {
  const AiSheetError({
    this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.onSendToDevelopers,
  });

  // The sheet's `failedTitle` without it.
  final String? title;
  final String message;
  final String? actionLabel;
  // Runs with the sheet's context, so it can close the sheet or open a page over it.
  final void Function(BuildContext context)? onAction;
  // Opens the page that sends the failed request to the developers. Null when they can't help with it.
  final void Function(BuildContext context)? onSendToDevelopers;
}

// Sends a request that the user confirmed. It keeps nothing of an answer once `cancellation` is
// cancelled.
typedef AiSend<T> = Future<T> Function(
    AiRequest request, AiCancellation cancellation);

// Builds a request from the sheet's switches and its model.
typedef AiRequestBuilder = AiRequest Function(
    Map<String, bool> options, String model);

// The errors of OpenRouter after which another model can answer.
const Set<AiErrorKind> _anotherModelHelps = {
  AiErrorKind.billing,
  AiErrorKind.quota,
  AiErrorKind.busy,
  AiErrorKind.unavailable,
  AiErrorKind.tooSlow,
  AiErrorKind.imagesNotRead,
};

// How long a request runs before the sheet counts its seconds.
const Duration aiCountAfter = Duration(seconds: 3);

// How long a request runs before the sheet says that it takes longer than usual.
const Duration aiSlowAfter = Duration(seconds: 15);

// Returns the time left until the next try, such as "48 s", or "1:48" from a minute on.
String countdownText(int seconds) => seconds < 60
    ? "gemini-elapsed-seconds".tr(args: [seconds.toString()])
    : "${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, "0")}";

// Shows the Ask AI sheet for the request that `buildRequest` returns, and rebuilds the request when
// the user flips an option or picks another model. The model starts from `initialModel`, or else from
// the one in the AI settings, and picking one here leaves the settings alone. Send calls `send`
// while the sheet stays open and shows `askingTitle` with a progress bar and Cancel. Returns the answer
// once `send` completes, or null when the user closes the sheet. The first Send of a kind on this
// device records consent for that kind.
//
// When `send` throws, the sheet is back as it was before Send, with the error on it, so nothing the user
// picked is lost. Cancel and Back stop the request and do the same without an error. A swipe or a tap
// outside changes nothing while the request runs. `describeError` returns the error to show, or null
// for the provider's own message.
//
// `functionsSummary` says what a model can ask for in
// a conversation.
//
// `onPickDecisionModel` hears which decision model the user picked for the questions that come before the request.
// `buildRequest`, which runs right after, puts it into the request. Only models of the request's provider are offered,
// since the user's consent is for one provider.
//
// When the user earlier chose "Don't ask again" for this kind (only offered with
// `offerDontAskAgain`), the request goes out at once: the button that started the request is then the
// user's go-ahead. The sheet's list shows only when that request fails or is cancelled.
Future<AiAnswer<T>?> askAi<T>(
  BuildContext context, {
  required AiRequestBuilder buildRequest,
  required AiSend<T> send,
  required String askingTitle,
  required String askingDescription,
  String? failedTitle,
  AiSheetError? Function(Object error, AiRequest request)? describeError,
  String? subtitle,
  String? instructionsSummary,
  String? questionsSummary,
  String? attachmentsNote,
  List<AiSendOption> options = const [],
  bool offerDontAskAgain = false,
  String? initialModel,
  AiModelKind modelKind = AiModelKind.text,
  String? functionsSummary,
  void Function(String model)? onPickDecisionModel,
  Widget Function(BuildContext context, AiRequest request)? detailsBuilder,
}) async {
  // The sheet opens at the height of its content, and the content depends on the keys.
  await loadLinkedAiProviders();
  String model = initialModel ?? currentModelOf(modelKind);
  AiProvider provider = aiProviderOf(model);
  AiPurpose purpose = buildRequest(_initialOptions(options), model).purpose;
  bool hasKey = linkedAiProviders.contains(provider);
  bool sendNow = offerDontAskAgain &&
      isAiSheetSkipped(purpose, provider: provider) &&
      hasAiConsent(purpose, provider: provider) &&
      !aiModelNeedsTraining(model) &&
      hasKey;
  if (!context.mounted) return null;
  GlobalKey<_AskAiSheetState> sheet = GlobalKey();
  AskAiFooter footer = AskAiFooter();
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    AskAiSheet(
      key: sheet,
      buildRequest: buildRequest,
      send: send,
      askingTitle: askingTitle,
      askingDescription: askingDescription,
      failedTitle: failedTitle,
      describeError: describeError,
      subtitle: subtitle,
      instructionsSummary: instructionsSummary,
      questionsSummary: questionsSummary,
      attachmentsNote: attachmentsNote,
      options: options,
      offerDontAskAgain: offerDontAskAgain,
      sendNow: sendNow,
      hasKey: hasKey,
      initialModel: initialModel,
      modelKind: modelKind,
      functionsSummary: functionsSummary,
      onPickDecisionModel: onPickDecisionModel,
      detailsBuilder: detailsBuilder,
      footer: footer,
    ),
    footer: footer.build,
    canDismiss: () => !(sheet.currentState?.asking ?? sendNow),
    onDismissPrevented: ({required bool backButton}) {
      if (backButton) sheet.currentState?.cancelRequest();
    },
  );
  return result is AiAnswer
      ? AiAnswer<T>(request: result.request, value: result.value as T)
      : null;
}

// The footer of the Ask AI sheet: Cancel and Send, which stay in sight while a list that is higher than the
// screen scrolls above them. While a request runs, the sheet shows a Cancel of its own and the footer only
// keeps clear of the system navigation bar.
class AskAiFooter extends ChangeNotifier {
  _AskAiSheetState? _sheet;

  // Called by the sheet when what its buttons show may have changed.
  void _update() => notifyListeners();

  Widget build(BuildContext context) => ListenableBuilder(
        listenable: this,
        builder: (context, _) {
          double systemBar = MediaQuery.paddingOf(context).bottom;
          _AskAiSheetState? sheet = _sheet;
          if (sheet == null || sheet.asking) {
            return SizedBox(width: double.infinity, height: systemBar);
          }
          // The column keeps the buttons at their own height; the sheet gives its footer the full height.
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                // The same space under the buttons as in a sheet that ends in them.
                padding: EdgeInsetsDirectional.fromSTEB(
                    18, 8, 18, max(systemBar, 10) + 8),
                child: sheet.buttons(context),
              ),
            ],
          );
        },
      );
}

// Lists what a request sends, with the terms, a "See prompt" link to the Prompt Preview and
// the Send button. Pops an AiAnswer once the model answered, and nothing on Cancel.
class AskAiSheet extends StatefulWidget {
  const AskAiSheet({
    required this.buildRequest,
    required this.send,
    required this.askingTitle,
    required this.askingDescription,
    this.failedTitle,
    this.describeError,
    this.subtitle,
    this.instructionsSummary,
    this.questionsSummary,
    this.attachmentsNote,
    this.options = const [],
    this.offerDontAskAgain = false,
    this.sendNow = false,
    this.hasKey,
    this.initialModel,
    this.modelKind = AiModelKind.text,
    this.functionsSummary,
    this.onPickDecisionModel,
    this.detailsBuilder,
    this.footer,
    super.key,
  });

  final AiRequestBuilder buildRequest;
  final AiSend<Object?> send;
  // What the sheet shows while the request runs.
  final String askingTitle;
  final String askingDescription;
  // The heading over an error.
  final String? failedTitle;
  final AiSheetError? Function(Object error, AiRequest request)?
      describeError;
  final String? subtitle;
  // What the instructions ask for, in a few words. The row shows their length without it.
  final String? instructionsSummary;
  // What the questions are about, when a decision model answers the request.
  final String? questionsSummary;
  // How the attachments were prepared, such as "Resized to 1600 px, no location data".
  final String? attachmentsNote;
  final List<AiSendOption> options;
  final bool offerDontAskAgain;
  // Whether the request goes out as the sheet opens.
  final bool sendNow;
  // Whether a key is saved on this device, or null for the sheet to read it itself.
  final bool? hasKey;
  // The model the sheet starts with, when it is not the one in the AI settings.
  final String? initialModel;
  // The kind of model that answers the request.
  final AiModelKind modelKind;
  // What the model can ask for in a conversation.
  final String? functionsSummary;
  // Hears which decision model answers the questions before the request, just before the request is built again.
  final void Function(String model)? onPickDecisionModel;
  // Shows what the request carries in more detail than its one-line rows, such as the sample rows.
  // Called again when an option changes the request.
  final Widget Function(BuildContext context, AiRequest request)? detailsBuilder;
  // Shows the buttons of the sheet. Without it, they stand at the end of the content.
  final AskAiFooter? footer;

  @override
  State<AskAiSheet> createState() => _AskAiSheetState();
}

class _AskAiSheetState extends State<AskAiSheet> {
  late Map<String, bool> optionValues = _initialOptions(widget.options);
  // Whether the provider of the request's model is linked on this device, or null until the first read ends.
  late bool? hasKey = widget.hasKey;
  late final TapGestureRecognizer seePromptRecognizer = TapGestureRecognizer()
    ..onTap = openPreview;

  // The model picked on this sheet, or null for the one in the AI settings.
  late String? pickedModel = widget.initialModel;

  // The request as the options and the model stand. It is rebuilt when one of them changes and after a
  // visit to the AI settings.
  late AiRequest request = buildRequest();

  late bool dontAskAgain = skipped;

  // The request on its way, or null while the sheet waits for the user.
  AiCancellation? running;
  // The answer of the running request, until the sheet closes with it.
  AiAnswer<Object?>? answer;
  // Why the last request failed.
  AiSheetError? error;
  // Counts the seconds of the running request.
  Timer? clock;
  int seconds = 0;
  // The pause before the next try, with the second it began, or null while a try runs.
  (AiWait, int)? pause;
  // What the running conversation is doing, or null for the sheet's own description.
  String? progress;
  Timer? fitTimer;

  AiRequest buildRequest() =>
      widget.buildRequest(
          optionValues, pickedModel ?? currentModelOf(widget.modelKind));

  bool get asking => running != null;

  AiProvider get provider => aiProviderOf(request.model);

  bool get consented => hasAiConsent(request.purpose, provider: provider);

  // Whether the user chose "Don't ask again" for this kind of request to this provider.
  bool get skipped =>
      widget.offerDontAskAgain && isAiSheetSkipped(request.purpose, provider: provider);

  // Whether the model is off because the user doesn't allow training on what is sent.
  bool get blocked => hasKey == true && aiModelNeedsTraining(request.model);

  String get sendLabel =>
      consented ? "gemini-send".tr() : "gemini-agree-and-send".tr();

  @override
  void initState() {
    super.initState();
    widget.footer?._sheet = this;
    if (hasKey == null) readKey();
    if (widget.sendNow) startAsking(request);
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    widget.footer?._update();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reading the route here runs this again when the sheet comes to the front.
    if (ModalRoute.of(context)?.isCurrent == true && answer != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => closeWithAnswer());
    }
  }

  @override
  void dispose() {
    running?.cancel();
    clock?.cancel();
    fitTimer?.cancel();
    seePromptRecognizer.dispose();
    super.dispose();
  }

  // Reads which providers are linked. The default model depends on it, so the request is built again.
  Future<void> readKey() async {
    await loadLinkedAiProviders();
    if (mounted) setState(updateModel);
  }

  // Builds the request again after its model may have changed. "Don't ask again" counts for one provider, so
  // the box shows the stored choice when the provider changed, and keeps the user's tick when it didn't.
  void updateModel() {
    AiProvider before = provider;
    request = buildRequest();
    hasKey = linkedAiProviders.contains(provider);
    if (provider != before) dontAskAgain = skipped;
  }

  void send(AiRequest sent) {
    if (asking) return;
    setState(() => startAsking(sent));
    fitSheet();
  }

  // Marks the request as running and sends it.
  void startAsking(AiRequest sent) {
    AiCancellation cancellation = AiCancellation();
    running = cancellation;
    error = null;
    seconds = 0;
    pause = null;
    progress = null;
    cancellation.progress.addListener(() {
      if (!mounted || running != cancellation) return;
      setState(() => progress = cancellation.progress.value);
    });
    cancellation.waiting.addListener(() {
      if (!mounted || running != cancellation) return;
      AiWait? wait = cancellation.waiting.value;
      setState(() => pause = wait == null ? null : (wait, seconds));
    });
    clock = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (mounted && asking) setState(() => seconds = timer.tick);
    });
    waitForAnswer(sent, cancellation);
  }

  Future<void> waitForAnswer(
      AiRequest sent, AiCancellation cancellation) async {
    // The user cancelled this request, and may have sent another one since.
    bool dropped() => !mounted || cancellation.isCancelled;
    Object? value;
    try {
      AiProvider provider = aiProviderOf(sent.model);
      if (!hasAiConsent(sent.purpose, provider: provider)) {
        await setAiConsent(sent.purpose, true, provider: provider);
      }
      value = await widget.send(sent, cancellation);
    } catch (e) {
      if (!dropped()) stopAsking(error: errorFor(e, sent));
      return;
    }
    if (dropped()) return;
    if (widget.offerDontAskAgain &&
        dontAskAgain != isAiSheetSkipped(sent.purpose, provider: aiProviderOf(sent.model))) {
      await setAiSheetSkipped(sent.purpose, dontAskAgain, provider: aiProviderOf(sent.model));
      if (dropped()) return;
    }
    clock?.cancel();
    answer = AiAnswer<Object?>(request: sent, value: value);
    closeWithAnswer();
  }

  // Closes the sheet with its answer. While another page covers the sheet, such as one that a
  // notification opened, the answer waits: closing would close that page instead, and what follows
  // the answer would open over it.
  void closeWithAnswer() {
    AiAnswer<Object?>? answer = this.answer;
    if (answer == null || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    this.answer = null;
    popRoute(context, answer);
  }

  // Brings the sheet back as it was before Send.
  void stopAsking({AiSheetError? error}) {
    clock?.cancel();
    setState(() {
      running = null;
      answer = null;
      this.error = error;
    });
    fitSheet();
  }

  // Fits the sheet to its new content. Checks once more after the animation, because one that was already
  // running can end last, at the old height.
  void fitSheet() {
    updateBottomSheet(context);
    fitTimer?.cancel();
    fitTimer = Timer(const Duration(milliseconds: 700), () {
      if (!mounted || ModalRoute.of(context)?.isActive != true) return;
      if (SheetController.of(context)?.state?.isExpanded == false) {
        updateBottomSheet(context);
      }
    });
  }

  // Returns that the model is busy and when the next try starts, or null while a try runs.
  String? get pauseText {
    if (pause == null) return null;
    var (AiWait wait, int since) = pause!;
    int left = (wait.length.inMilliseconds / 1000).ceil() - (seconds - since);
    String model = request.model;
    return "ai-model-busy".tr(args: [
          aiProviderOf(model) == AiProvider.gemini
              ? AiProvider.gemini.label
              : testedAiModel(model)?.name ?? aiModelId(model),
        ]) +
        "\n" +
        "ai-next-try".tr(args: [
          countdownText(left < 1 ? 1 : left),
          wait.nextTry.toString(),
          wait.tries.toString(),
        ]);
  }

  void cancelRequest() {
    if (!asking) return;
    running!.cancel();
    stopAsking();
  }

  // Returns what the sheet shows for a failure. A missing key has a line and a button of its own.
  AiSheetError? errorFor(Object error, AiRequest sent) {
    if (error is AiException && error.kind == AiErrorKind.noKey) {
      hasKey = false;
      return null;
    }
    AiSheetError? described = widget.describeError?.call(error, sent);
    if (described != null) return described;
    if (error is! AiException) {
      return AiSheetError(message: error.toString());
    }
    if (error.kind == AiErrorKind.trainingNotAllowed) {
      // The user's account at OpenRouter can deny training too, and the app can't change that.
      bool byAccount = openRouterTrainingAllowed();
      return AiSheetError(
        message: byAccount
            ? "ai-error-training-not-allowed-by-account".tr()
            : error.message(model: sent.model),
        actionLabel: (byAccount ? "open-openrouter" : "open-openrouter-settings").tr(),
        onAction: (_) => byAccount
            ? openUrl("https://openrouter.ai/settings/privacy")
            : openSettings(AiProviderPage(provider: AiProvider.openRouter)),
      );
    }
    if (error.kind == AiErrorKind.modelNotFound ||
        // Each model has a limit per day of its own.
        error.limitEnds != null ||
        (error.provider == AiProvider.openRouter && _anotherModelHelps.contains(error.kind))) {
      return AiSheetError(
        message: error.message(model: sent.model),
        actionLabel: "gemini-pick-model".tr(),
        onAction: (_) => pickModel(),
      );
    }
    return AiSheetError(
      message: error.message(model: sent.model),
      actionLabel: error.fixInSettings ? "open-gemini-settings".tr() : null,
      onAction: error.fixInSettings ? (_) => openSettings() : null,
    );
  }

  Future<void> openPreview() async {
    AiRequest shown = request;
    if (hasKey == null) await readKey();
    if (!mounted) return;
    dynamic result = await pushRoute(
      context,
      PromptPreviewPage(request: shown, sendLabel: hasKey == true ? sendLabel : null),
    );
    if (result == true && mounted) send(shown);
  }

  // Opens the AI settings, or another page of them. The keys, the model and the prompt can change there.
  Future<void> openSettings([Widget page = const AiSettingsPage()]) async {
    await pushRoute(context, page);
    if (mounted) await readKey();
  }

  Future<void> pickModel() async {
    if (hasKey == null) await readKey();
    if (!mounted) return;
    dynamic picked = await openBottomSheet(
      context,
      fullSnap: true,
      AiModelSheet(
        hasKey: linkedAiProviders.contains(AiProvider.gemini),
        hasOpenRouterKey: linkedAiProviders.contains(AiProvider.openRouter),
        current: request.model,
        kind: widget.modelKind,
        subtitle: "gemini-model-for-request".tr(),
      ),
    );
    if (picked is! String || !mounted) return;
    bool hadError = error != null;
    setState(() {
      pickedModel = picked;
      updateModel();
      // The error was about the model before.
      error = null;
    });
    if (hadError) fitSheet();
  }

  // Lets the user pick the decision model for the questions before the request, among those of the request's provider.
  Future<void> pickDecisionModel() async {
    dynamic picked = await openBottomSheet(
      context,
      fullSnap: true,
      AiModelSheet(
        hasKey: provider == AiProvider.gemini && hasKey == true,
        hasOpenRouterKey: provider == AiProvider.openRouter,
        current: request.first!.model,
        kind: AiModelKind.decision,
        subtitle: "gemini-model-for-request".tr(),
      ),
    );
    if (picked is! String || !mounted) return;
    setState(() {
      widget.onPickDecisionModel!(picked);
      updateModel();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (asking) {
      return PopupFramework(
        title: widget.askingTitle,
        // It would drop what the user picked. Cancel brings the sheet back with it.
        hideCloseButton: true,
        icon: seconds >= aiCountAfter.inSeconds
            ? Padding(
                key: const ValueKey("gemini-elapsed"),
                padding: const EdgeInsetsDirectional.only(start: 10, top: 9),
                child: TextFont(
                  text: "gemini-elapsed-seconds".tr(args: [seconds.toString()]),
                  fontSize: 16,
                  textColor: aiSecondaryText(context),
                ),
              )
            : null,
        child: _AskingAi(
          description: progress ?? widget.askingDescription,
          slow: progress == null && seconds >= aiSlowAfter.inSeconds,
          pause: pauseText,
          onCancel: cancelRequest,
        ),
      );
    }
    AiRequest current = request;
    return PopupFramework(
      title: "ask-gemini".tr(),
      subtitle: widget.subtitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (error != null)
            _AiErrorCard(
              error: error!,
              title: error!.title ?? widget.failedTitle,
            )
          else if (blocked)
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 10),
              child: AiNeedsTrainingCard(
                title: "ai-model-needs-permission".tr(),
                message: "ai-model-needs-permission-description"
                    .tr(args: [testedAiModel(current.model)!.name]),
                onAllowed: () {
                  setState(() {});
                  fitSheet();
                },
              ),
            ),
          AiSendList(
            request: current,
            instructionsSummary: widget.instructionsSummary,
            questionsSummary: widget.questionsSummary,
            functionsSummary: widget.functionsSummary,
            attachmentsNote: widget.attachmentsNote,
            onPickModel: pickModel,
            onPickDecisionModel: widget.onPickDecisionModel == null ? null : pickDecisionModel,
          ),
          if (widget.detailsBuilder != null) widget.detailsBuilder!(context, current),
          for (AiSendOption option in widget.options)
            _OptionRow(
              option: option,
              value: optionValues[option.key] ?? option.initialValue,
              onChanged: (value) => setState(() {
                optionValues[option.key] = value;
                request = buildRequest();
              }),
            ),
          // A model that is off gets nothing, so what happens to the data comes back once it can answer.
          if (!blocked) ...[
            SizedBox(height: 12),
            TextFont(
              text: "",
              fontSize: 14,
              maxLines: 10,
              richTextSpan: [
                TextSpan(
                  text: switch (provider) {
                        AiProvider.gemini => "gemini-privacy-line",
                        AiProvider.openRouter => openRouterTrainingAllowed()
                            ? "openrouter-privacy-line-training"
                            : "openrouter-privacy-line",
                      }
                          .tr() +
                      " ",
                  style: TextStyle(
                    color: aiSecondaryText(context),
                    fontFamily: textFontFamily(),
                    fontFamilyFallback: ['Inter'],
                  ),
                ),
                TextSpan(
                  text: "gemini-see-prompt".tr(),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.bold,
                    fontFamily: textFontFamily(),
                    fontFamilyFallback: ['Inter'],
                  ),
                  recognizer: seePromptRecognizer,
                ),
              ],
            ),
          ],
          if (hasKey == true && !consented && !blocked) ...[
            SizedBox(height: 8),
            TextFont(
              text: "gemini-consent-once".tr(
                  args: [aiPurposeName(current.purpose), provider.label]),
              fontSize: 13,
              maxLines: 5,
              textColor: aiSecondaryText(context),
            ),
          ],
          if (hasKey == false) ...[
            SizedBox(height: 10),
            TextFont(
              key: ValueKey("gemini-no-key"),
              text: AiException(AiErrorKind.noKey, provider: provider).message(),
              fontSize: 14,
              maxLines: 5,
              textColor: getColor(context, "warningOrange"),
            ),
          ],
          if (widget.offerDontAskAgain && hasKey == true)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 6),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => setState(() => dontAskAgain = !dontAskAgain),
                child: Row(
                  children: [
                    SizedBox(
                      width: 24,
                      height: 40,
                      child: Checkbox(
                        value: dontAskAgain,
                        materialTapTargetSize:
                            MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                        onChanged: (value) =>
                            setState(() => dontAskAgain = value ?? false),
                      ),
                    ),
                    SizedBox(width: 10),
                    Expanded(
                      child: TextFont(
                        text: "gemini-dont-ask-again".tr(
                            args: [aiPurposeName(current.purpose)]),
                        fontSize: 14,
                        maxLines: 3,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (widget.footer == null) ...[
            SizedBox(height: 14),
            buttons(context),
          ],
        ],
      ),
    );
  }

  // Cancel, and Send or Add Key.
  Widget buttons(BuildContext context) => Row(
        children: [
          Expanded(
            child: Button(
              label: "cancel".tr(),
              expandedLayout: true,
              color: Theme.of(context).colorScheme.tertiaryContainer,
              textColor: Theme.of(context).colorScheme.onTertiaryContainer,
              onTap: () => popRoute(this.context),
            ),
          ),
          SizedBox(width: 10),
          Expanded(
            child: hasKey != false
                ? Button(
                    label: sendLabel,
                    expandedLayout: true,
                    disabled: hasKey == null || blocked,
                    onTap: () => send(request),
                  )
                : Button(
                    label: "gemini-add-key".tr(),
                    expandedLayout: true,
                    onTap: openSettings,
                  ),
          ),
        ],
      );
}

// The sheet while a request runs: a progress bar, a text and Cancel. The text says what happens next, that
// the request is slow, or that the model is busy and when the next try starts. All of them take their space
// from the start, so the sheet keeps its height.
class _AskingAi extends StatelessWidget {
  const _AskingAi({
    required this.description,
    required this.slow,
    required this.pause,
    required this.onCancel,
  });

  final String description;
  final bool slow;
  // The two lines to show while the request waits for its next try, or null while a try runs.
  final String? pause;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: LinearProgressIndicator(minHeight: 6),
        ),
        SizedBox(height: 12),
        Stack(
          alignment: AlignmentDirectional.center,
          children: [
            for (var (String text, bool visible) in [
              (description, pause == null && !slow),
              ("gemini-asking-slow".tr(), pause == null && slow),
              (pause ?? "\n", pause != null),
            ])
              Visibility(
                visible: visible,
                maintainState: true,
                maintainAnimation: true,
                maintainSize: true,
                child: TextFont(
                  text: text,
                  fontSize: 14,
                  maxLines: 6,
                  textAlign: TextAlign.center,
                ),
              ),
          ],
        ),
        SizedBox(height: 15),
        Button(
          key: const ValueKey("gemini-cancel-asking"),
          label: "cancel".tr(),
          expandedLayout: true,
          color: Theme.of(context).colorScheme.tertiaryContainer,
          textColor: Theme.of(context).colorScheme.onTertiaryContainer,
          onTap: onCancel,
        ),
      ],
    );
  }
}

// The error of the last request, at the top of the sheet.
class _AiErrorCard extends StatelessWidget {
  const _AiErrorCard({required this.error, this.title});

  final AiSheetError error;
  final String? title;

  @override
  Widget build(BuildContext context) {
    Color color = getColor(context, "warningOrange");
    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey("gemini-error"),
        margin: const EdgeInsetsDirectional.only(bottom: 10),
        padding:
            const EdgeInsetsDirectional.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.13),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 28,
              child: Icon(
                appStateSettings["outlinedIcons"] == true
                    ? Icons.error_outline
                    : Icons.error_rounded,
                size: 21,
                color: color,
              ),
            ),
            SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (title != null) ...[
                    TextFont(
                      text: title!,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      maxLines: 3,
                    ),
                    SizedBox(height: 2),
                  ],
                  TextFont(text: error.message, fontSize: 14, maxLines: 10),
                  for (var (String key, String? label, action) in [
                    ("gemini-error-action", error.actionLabel, error.onAction),
                    (
                      "gemini-error-send",
                      error.onSendToDevelopers == null
                          ? null
                          : "diagnostics-send-to-developers".tr(),
                      error.onSendToDevelopers,
                    ),
                  ])
                    if (label != null)
                      InkWell(
                        key: ValueKey(key),
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => action?.call(context),
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(
                              top: 10, bottom: 6, end: 10),
                          child: TextFont(
                            text: label,
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            maxLines: 2,
                            textColor: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// The parts of a request, one row each: attachments, instructions, each data part, the questions and the
// models.
class AiSendList extends StatelessWidget {
  const AiSendList({
    required this.request,
    this.instructionsSummary,
    this.questionsSummary,
    this.functionsSummary,
    this.attachmentsNote,
    this.onPickModel,
    this.onPickDecisionModel,
    super.key,
  });

  final AiRequest request;
  final String? instructionsSummary;
  final String? questionsSummary;
  final String? functionsSummary;
  final String? attachmentsNote;
  // Opens the model sheet. The model's row is a button with it.
  final VoidCallback? onPickModel;
  // The same for the row of the decision model that answers the questions before the request.
  final VoidCallback? onPickDecisionModel;

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    List<AiAttachment> images =
        request.attachments.where((a) => a.isImage).toList();
    List<AiAttachment> files =
        request.attachments.where((a) => !a.isImage).toList();
    String sizeOf(List<AiAttachment> list) => "gemini-size-as-sent".tr(
        args: [formatByteSize(list.fold(0, (sum, a) => sum + a.size))]);
    List<Widget> rows = [
      if (images.isNotEmpty)
        AiSendRow(
          icon: outlined ? Icons.photo_camera_outlined : Icons.photo_camera_rounded,
          title: aiImageCount(images.length),
          description: [
            if (attachmentsNote != null) attachmentsNote!,
            sizeOf(images),
          ].join(" · "),
        ),
      if (files.isNotEmpty)
        AiSendRow(
          icon: outlined
              ? Icons.insert_drive_file_outlined
              : Icons.insert_drive_file_rounded,
          title: aiFileCount(files.length),
          description: [
            files.map((file) => file.name).join(", "),
            sizeOf(files),
          ].join(" · "),
        ),
      // A prompt the user changed is named as theirs, with its length, because the summary describes
      // the built-in prompt.
      if (isAiPromptCustom(request.purpose))
        AiSendRow(
          icon: outlined ? Icons.edit_note_outlined : Icons.edit_note_rounded,
          title: "gemini-your-instructions".tr(),
          description: "gemini-characters"
              .tr(args: [request.instructions.length.toString()]),
        )
      else
        AiSendRow(
          icon:
              outlined ? Icons.description_outlined : Icons.description_rounded,
          title: "gemini-cashcaval-instructions".tr(),
          description: instructionsSummary ??
              "gemini-characters"
                  .tr(args: [request.instructions.length.toString()]),
        ),
      for (int i = 0; i < request.data.length; i++)
        AiSendRow(
          icon: outlined ? Icons.notes_outlined : Icons.notes_rounded,
          title: request.dataLabel(i) ?? "gemini-text-part".tr(),
          description: request.dataNote(i) ?? request.data[i].split("\n").first,
        ),
      if (request.functions.isNotEmpty)
        AiSendRow(
          key: ValueKey("gemini-send-functions"),
          icon: outlined ? Icons.manage_search_outlined : Icons.manage_search_rounded,
          title: "gemini-more-rows".tr(),
          description: functionsSummary ?? request.functions.map((f) => f.name).join(", "),
        ),
      if (request.questions != null)
        AiSendRow(
          key: ValueKey("gemini-send-questions"),
          icon: outlined ? Icons.quiz_outlined : Icons.quiz_rounded,
          title: "gemini-questions".tr(),
          description:
              questionsSummary ?? request.questions!.length.toString(),
        ),
      AiSendRow(
        icon: outlined ? Icons.auto_awesome_outlined : Icons.auto_awesome_rounded,
        key: ValueKey("gemini-send-model"),
        title: request.modelKind == AiModelKind.decision
            ? "gemini-decision-model".tr()
            : "gemini-model".tr(),
        description: aiModelLabel(request.model),
        onTap: onPickModel,
      ),
      if (request.first case AiRequest first when first.questions != null)
        AiSendRow(
          icon: outlined ? Icons.rule_outlined : Icons.rule_rounded,
          key: ValueKey("gemini-send-decision-model"),
          title: "gemini-decision-model".tr(),
          description: [aiModelLabel(first.model), aiQuestionCount(first.questions!.length)].join(" · "),
          onTap: onPickDecisionModel,
        ),
    ];
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: getColor(context, "lightDarkAccentHeavyLight"),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: [
          for (int i = 0; i < rows.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 1,
                color: Theme.of(context)
                    .colorScheme
                    .secondary
                    .withValues(alpha: 0.12),
              ),
            rows[i],
          ],
        ],
      ),
    );
  }
}

class AiSendRow extends StatelessWidget {
  const AiSendRow({
    required this.icon,
    required this.title,
    required this.description,
    this.onTap,
    super.key,
  });

  final IconData icon;
  final String title;
  final String description;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    Widget row = Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 10),
      child: Row(
        children: [
          SizedBox(
            width: 28,
            child: Icon(icon,
                size: 21, color: Theme.of(context).colorScheme.secondary),
          ),
          SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(text: title, fontSize: 15, maxLines: 3),
                SizedBox(height: 2),
                TextFont(
                  text: description,
                  fontSize: 13,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  textColor: aiSecondaryText(context),
                ),
              ],
            ),
          ),
          if (onTap != null) ...[
            SizedBox(width: 10),
            Icon(
              appStateSettings["outlinedIcons"] == true
                  ? Icons.expand_more_outlined
                  : Icons.expand_more_rounded,
              size: 24,
              color: Theme.of(context).colorScheme.secondary,
            ),
          ],
        ],
      ),
    );
    if (onTap == null) return row;
    return Semantics(
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: row,
      ),
    );
  }
}

class _OptionRow extends StatelessWidget {
  const _OptionRow({
    required this.option,
    required this.value,
    required this.onChanged,
  });

  final AiSendOption option;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 4, top: 8, bottom: 4),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: option.title, fontSize: 15, maxLines: 3),
                  if (option.description != null)
                    TextFont(
                      text: option.description!,
                      fontSize: 13,
                      maxLines: 8,
                      textColor: aiSecondaryText(context),
                    ),
                ],
              ),
            ),
            SizedBox(width: 10),
            PlatformSwitch(value: value, onTap: () => onChanged(!value)),
          ],
        ),
      ),
    );
  }
}
