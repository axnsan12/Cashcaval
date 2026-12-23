import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/geminiSettingsPage.dart';
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiPrompts.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/gemini/geminiSettings.dart';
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

// A switch on the Ask Gemini sheet that changes what is sent, such as sharing category names.
class GeminiSendOption {
  const GeminiSendOption({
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

Map<String, bool> _initialOptions(List<GeminiSendOption> options) =>
    {for (GeminiSendOption option in options) option.key: option.initialValue};

// What asking Gemini gave: the request that Gemini answered, as the user left it on the sheet, and what
// `send` made of the answer.
class GeminiAnswer<T> {
  const GeminiAnswer({required this.request, required this.value});

  final GeminiRequest request;
  final T value;
}

// Why a request failed, as the Ask Gemini sheet shows it, with one button at most.
class GeminiSheetError {
  const GeminiSheetError({
    this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  // The sheet's `failedTitle` without it.
  final String? title;
  final String message;
  final String? actionLabel;
  // Runs with the sheet's context, so it can close the sheet or open a page over it.
  final void Function(BuildContext context)? onAction;
}

// Sends a request that the user confirmed. It keeps nothing of an answer once `cancellation` is
// cancelled.
typedef GeminiSend<T> = Future<T> Function(
    GeminiRequest request, GeminiCancellation cancellation);

// Builds a request from the sheet's switches and its model.
typedef GeminiRequestBuilder = GeminiRequest Function(
    Map<String, bool> options, String model);

// How long a request runs before the sheet counts its seconds.
const Duration geminiCountAfter = Duration(seconds: 3);

// How long a request runs before the sheet says that it takes longer than usual.
const Duration geminiSlowAfter = Duration(seconds: 15);

// Shows the Ask Gemini sheet for the request that `buildRequest` returns, and rebuilds the request when
// the user flips an option or picks another model. The model starts from `initialModel`, or else from
// the one in the Gemini settings, and picking one here leaves the settings alone. Send calls `send`
// while the sheet stays open and shows `askingTitle` with a progress bar and Cancel. Returns the answer
// once `send` completes, or null when the user closes the sheet. The first Send of a kind on this
// device records consent for that kind.
//
// When `send` throws, the sheet is back as it was before Send, with the error on it, so nothing the user
// picked is lost. Cancel and Back stop the request and do the same without an error. A swipe or a tap
// outside changes nothing while the request runs. `describeError` returns the error to show, or null
// for Gemini's own message.
//
// When the user earlier chose "Don't ask again" for this kind (only offered with
// `offerDontAskAgain`), the request goes out at once: the button that started the request is then the
// user's go-ahead. The sheet's list shows only when that request fails or is cancelled.
Future<GeminiAnswer<T>?> askGemini<T>(
  BuildContext context, {
  required GeminiRequestBuilder buildRequest,
  required GeminiSend<T> send,
  required String askingTitle,
  required String askingDescription,
  String? failedTitle,
  GeminiSheetError? Function(Object error, GeminiRequest request)? describeError,
  String? subtitle,
  String? instructionsSummary,
  String? questionsSummary,
  String? attachmentsNote,
  List<GeminiSendOption> options = const [],
  bool offerDontAskAgain = false,
  String? initialModel,
  GeminiModelKind modelKind = GeminiModelKind.text,
  Widget Function(BuildContext context, GeminiRequest request)? detailsBuilder,
}) async {
  GeminiPurpose purpose = buildRequest(
          _initialOptions(options), initialModel ?? currentModelOf(modelKind))
      .purpose;
  // The sheet opens at the height of its content, and the content depends on the key.
  bool hasKey = await readGeminiKey() != null;
  bool sendNow = offerDontAskAgain &&
      isGeminiSheetSkipped(purpose) &&
      hasGeminiConsent(purpose) &&
      hasKey;
  if (!context.mounted) return null;
  GlobalKey<_AskGeminiSheetState> sheet = GlobalKey();
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    AskGeminiSheet(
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
      detailsBuilder: detailsBuilder,
    ),
    canDismiss: () => !(sheet.currentState?.asking ?? sendNow),
    onDismissPrevented: ({required bool backButton}) {
      if (backButton) sheet.currentState?.cancelRequest();
    },
  );
  return result is GeminiAnswer
      ? GeminiAnswer<T>(request: result.request, value: result.value as T)
      : null;
}

// Lists what a Gemini request sends, with the terms, a "See prompt" link to the Prompt Preview and
// the Send button. Pops a GeminiAnswer once Gemini answered, and nothing on Cancel.
class AskGeminiSheet extends StatefulWidget {
  const AskGeminiSheet({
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
    this.modelKind = GeminiModelKind.text,
    this.detailsBuilder,
    super.key,
  });

  final GeminiRequestBuilder buildRequest;
  final GeminiSend<Object?> send;
  // What the sheet shows while the request runs.
  final String askingTitle;
  final String askingDescription;
  // The heading over an error.
  final String? failedTitle;
  final GeminiSheetError? Function(Object error, GeminiRequest request)?
      describeError;
  final String? subtitle;
  // What the instructions ask for, in a few words. The row shows their length without it.
  final String? instructionsSummary;
  // What the questions are about, when a decision model answers the request.
  final String? questionsSummary;
  // How the attachments were prepared, such as "Resized to 1600 px, no location data".
  final String? attachmentsNote;
  final List<GeminiSendOption> options;
  final bool offerDontAskAgain;
  // Whether the request goes out as the sheet opens.
  final bool sendNow;
  // Whether a key is saved on this device, or null for the sheet to read it itself.
  final bool? hasKey;
  // The model the sheet starts with, when it is not the one in the Gemini settings.
  final String? initialModel;
  // The kind of model that answers the request.
  final GeminiModelKind modelKind;
  // Shows what the request carries in more detail than its one-line rows, such as the sample rows.
  // Called again when an option changes the request.
  final Widget Function(BuildContext context, GeminiRequest request)? detailsBuilder;

  @override
  State<AskGeminiSheet> createState() => _AskGeminiSheetState();
}

class _AskGeminiSheetState extends State<AskGeminiSheet> {
  late Map<String, bool> optionValues = _initialOptions(widget.options);
  // Whether a key is saved on this device, or null until the first read ends.
  late bool? hasKey = widget.hasKey;
  late final TapGestureRecognizer seePromptRecognizer = TapGestureRecognizer()
    ..onTap = openPreview;

  // The model picked on this sheet, or null for the one in the Gemini settings.
  late String? pickedModel = widget.initialModel;

  // The request as the options and the model stand. It is rebuilt when one of them changes and after a
  // visit to the Gemini settings.
  late GeminiRequest request = buildRequest();

  late bool dontAskAgain =
      widget.offerDontAskAgain && isGeminiSheetSkipped(request.purpose);

  // The request on its way, or null while the sheet waits for the user.
  GeminiCancellation? running;
  // The answer of the running request, until the sheet closes with it.
  GeminiAnswer<Object?>? answer;
  // Why the last request failed.
  GeminiSheetError? error;
  // Counts the seconds of the running request.
  Timer? clock;
  int seconds = 0;
  Timer? fitTimer;

  GeminiRequest buildRequest() =>
      widget.buildRequest(
          optionValues, pickedModel ?? currentModelOf(widget.modelKind));

  bool get asking => running != null;

  bool get consented => hasGeminiConsent(request.purpose);

  String get sendLabel =>
      consented ? "gemini-send".tr() : "gemini-agree-and-send".tr();

  @override
  void initState() {
    super.initState();
    if (hasKey == null) readKey();
    if (widget.sendNow) startAsking(request);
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

  Future<void> readKey() async {
    bool saved = await readGeminiKey() != null;
    if (mounted) setState(() => hasKey = saved);
  }

  void send(GeminiRequest sent) {
    if (asking) return;
    setState(() => startAsking(sent));
    fitSheet();
  }

  // Marks the request as running and sends it.
  void startAsking(GeminiRequest sent) {
    GeminiCancellation cancellation = GeminiCancellation();
    running = cancellation;
    error = null;
    seconds = 0;
    clock = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (mounted && asking) setState(() => seconds = timer.tick);
    });
    waitForAnswer(sent, cancellation);
  }

  Future<void> waitForAnswer(
      GeminiRequest sent, GeminiCancellation cancellation) async {
    // The user cancelled this request, and may have sent another one since.
    bool dropped() => !mounted || cancellation.isCancelled;
    Object? value;
    try {
      if (!hasGeminiConsent(sent.purpose)) {
        await setGeminiConsent(sent.purpose, true);
      }
      value = await widget.send(sent, cancellation);
    } catch (e) {
      if (!dropped()) stopAsking(error: errorFor(e, sent));
      return;
    }
    if (dropped()) return;
    if (widget.offerDontAskAgain &&
        dontAskAgain != isGeminiSheetSkipped(sent.purpose)) {
      await setGeminiSheetSkipped(sent.purpose, dontAskAgain);
      if (dropped()) return;
    }
    clock?.cancel();
    answer = GeminiAnswer<Object?>(request: sent, value: value);
    closeWithAnswer();
  }

  // Closes the sheet with its answer. While another page covers the sheet, such as one that a
  // notification opened, the answer waits: closing would close that page instead, and what follows
  // the answer would open over it.
  void closeWithAnswer() {
    GeminiAnswer<Object?>? answer = this.answer;
    if (answer == null || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    this.answer = null;
    popRoute(context, answer);
  }

  // Brings the sheet back as it was before Send.
  void stopAsking({GeminiSheetError? error}) {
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

  void cancelRequest() {
    if (!asking) return;
    running!.cancel();
    stopAsking();
  }

  // Returns what the sheet shows for a failure. A missing key has a line and a button of its own.
  GeminiSheetError? errorFor(Object error, GeminiRequest sent) {
    if (error is GeminiException && error.kind == GeminiErrorKind.noKey) {
      hasKey = false;
      return null;
    }
    GeminiSheetError? described = widget.describeError?.call(error, sent);
    if (described != null) return described;
    if (error is! GeminiException) {
      return GeminiSheetError(message: error.toString());
    }
    if (error.kind == GeminiErrorKind.modelNotFound) {
      return GeminiSheetError(
        message: error.message(model: sent.model),
        actionLabel: "gemini-pick-model".tr(),
        onAction: (_) => pickModel(),
      );
    }
    return GeminiSheetError(
      message: error.message(model: sent.model),
      actionLabel: error.fixInSettings ? "open-gemini-settings".tr() : null,
      onAction: error.fixInSettings ? (_) => openSettings() : null,
    );
  }

  Future<void> openPreview() async {
    GeminiRequest shown = request;
    if (hasKey == null) await readKey();
    if (!mounted) return;
    dynamic result = await pushRoute(
      context,
      PromptPreviewPage(request: shown, sendLabel: hasKey == true ? sendLabel : null),
    );
    if (result == true && mounted) send(shown);
  }

  // Opens the Gemini settings. The key, the model and the prompt can change there.
  Future<void> openSettings() async {
    await pushRoute(context, GeminiSettingsPage());
    if (!mounted) return;
    setState(() => request = buildRequest());
    await readKey();
  }

  Future<void> pickModel() async {
    if (hasKey == null) await readKey();
    if (!mounted) return;
    dynamic picked = await openBottomSheet(
      context,
      fullSnap: true,
      GeminiModelSheet(
        hasKey: hasKey == true,
        current: request.model,
        kind: widget.modelKind,
        subtitle: "gemini-model-for-request".tr(),
      ),
    );
    if (picked is! String || !mounted) return;
    bool hadError = error != null;
    setState(() {
      pickedModel = picked;
      request = buildRequest();
      // The error was about the model before.
      error = null;
    });
    if (hadError) fitSheet();
  }

  @override
  Widget build(BuildContext context) {
    if (asking) {
      return PopupFramework(
        title: widget.askingTitle,
        icon: seconds >= geminiCountAfter.inSeconds
            ? Padding(
                key: const ValueKey("gemini-elapsed"),
                padding: const EdgeInsetsDirectional.only(start: 10, top: 9),
                child: TextFont(
                  text: "gemini-elapsed-seconds".tr(args: [seconds.toString()]),
                  fontSize: 16,
                  textColor: geminiSecondaryText(context),
                ),
              )
            : null,
        child: _AskingGemini(
          description: widget.askingDescription,
          slow: seconds >= geminiSlowAfter.inSeconds,
          onCancel: cancelRequest,
        ),
      );
    }
    GeminiRequest current = request;
    return PopupFramework(
      title: "ask-gemini".tr(),
      subtitle: widget.subtitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (error != null)
            _GeminiErrorCard(
              error: error!,
              title: error!.title ?? widget.failedTitle,
            ),
          GeminiSendList(
            request: current,
            instructionsSummary: widget.instructionsSummary,
            questionsSummary: widget.questionsSummary,
            attachmentsNote: widget.attachmentsNote,
            onPickModel: pickModel,
          ),
          if (widget.detailsBuilder != null) widget.detailsBuilder!(context, current),
          for (GeminiSendOption option in widget.options)
            _OptionRow(
              option: option,
              value: optionValues[option.key] ?? option.initialValue,
              onChanged: (value) => setState(() {
                optionValues[option.key] = value;
                request = buildRequest();
              }),
            ),
          SizedBox(height: 12),
          TextFont(
            text: "",
            fontSize: 14,
            maxLines: 10,
            richTextSpan: [
              TextSpan(
                text: "gemini-privacy-line".tr() + " ",
                style: TextStyle(
                  color: geminiSecondaryText(context),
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
          if (hasKey == true && !consented) ...[
            SizedBox(height: 8),
            TextFont(
              text: "gemini-consent-once".tr(
                  args: [geminiPurposeName(current.purpose)]),
              fontSize: 13,
              maxLines: 5,
              textColor: geminiSecondaryText(context),
            ),
          ],
          if (hasKey == false) ...[
            SizedBox(height: 10),
            TextFont(
              key: ValueKey("gemini-no-key"),
              text: "gemini-error-no-key".tr(),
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
                            args: [geminiPurposeName(current.purpose)]),
                        fontSize: 14,
                        maxLines: 3,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Button(
                  label: "cancel".tr(),
                  expandedLayout: true,
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  textColor:
                      Theme.of(context).colorScheme.onTertiaryContainer,
                  onTap: () => popRoute(context),
                ),
              ),
              SizedBox(width: 10),
              Expanded(
                child: hasKey != false
                    ? Button(
                        label: sendLabel,
                        expandedLayout: true,
                        disabled: hasKey == null,
                        onTap: () => send(current),
                      )
                    : Button(
                        label: "gemini-add-key".tr(),
                        expandedLayout: true,
                        onTap: openSettings,
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// The sheet while Gemini works: a progress bar, what happens next or that the request is slow, and
// Cancel. Both texts take their space from the start, so the sheet keeps its height.
class _AskingGemini extends StatelessWidget {
  const _AskingGemini({
    required this.description,
    required this.slow,
    required this.onCancel,
  });

  final String description;
  final bool slow;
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
            for (bool forSlow in [false, true])
              Visibility(
                visible: slow == forSlow,
                maintainState: true,
                maintainAnimation: true,
                maintainSize: true,
                child: TextFont(
                  text: forSlow ? "gemini-asking-slow".tr() : description,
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
class _GeminiErrorCard extends StatelessWidget {
  const _GeminiErrorCard({required this.error, this.title});

  final GeminiSheetError error;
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
                  if (error.actionLabel != null)
                    InkWell(
                      key: const ValueKey("gemini-error-action"),
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => error.onAction?.call(context),
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(
                            top: 10, bottom: 6, end: 10),
                        child: TextFont(
                          text: error.actionLabel!,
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
// model.
class GeminiSendList extends StatelessWidget {
  const GeminiSendList({
    required this.request,
    this.instructionsSummary,
    this.questionsSummary,
    this.attachmentsNote,
    this.onPickModel,
    super.key,
  });

  final GeminiRequest request;
  final String? instructionsSummary;
  final String? questionsSummary;
  final String? attachmentsNote;
  // Opens the model sheet. The model's row is a button with it.
  final VoidCallback? onPickModel;

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    List<GeminiAttachment> images =
        request.attachments.where((a) => a.isImage).toList();
    List<GeminiAttachment> files =
        request.attachments.where((a) => !a.isImage).toList();
    String sizeOf(List<GeminiAttachment> list) => "gemini-size-as-sent".tr(
        args: [formatByteSize(list.fold(0, (sum, a) => sum + a.size))]);
    List<Widget> rows = [
      if (images.isNotEmpty)
        GeminiSendRow(
          icon: outlined ? Icons.photo_camera_outlined : Icons.photo_camera_rounded,
          title: geminiImageCount(images.length),
          description: [
            if (attachmentsNote != null) attachmentsNote!,
            sizeOf(images),
          ].join(" · "),
        ),
      if (files.isNotEmpty)
        GeminiSendRow(
          icon: outlined
              ? Icons.insert_drive_file_outlined
              : Icons.insert_drive_file_rounded,
          title: geminiFileCount(files.length),
          description: [
            files.map((file) => file.name).join(", "),
            sizeOf(files),
          ].join(" · "),
        ),
      // A prompt the user changed is named as theirs, with its length, because the summary describes
      // the built-in prompt.
      if (isGeminiPromptCustom(request.purpose))
        GeminiSendRow(
          icon: outlined ? Icons.edit_note_outlined : Icons.edit_note_rounded,
          title: "gemini-your-instructions".tr(),
          description: "gemini-characters"
              .tr(args: [request.instructions.length.toString()]),
        )
      else
        GeminiSendRow(
          icon:
              outlined ? Icons.description_outlined : Icons.description_rounded,
          title: "gemini-cashcaval-instructions".tr(),
          description: instructionsSummary ??
              "gemini-characters"
                  .tr(args: [request.instructions.length.toString()]),
        ),
      for (int i = 0; i < request.data.length; i++)
        GeminiSendRow(
          icon: outlined ? Icons.notes_outlined : Icons.notes_rounded,
          title: request.dataLabel(i) ?? "gemini-text-part".tr(),
          description: request.data[i].split("\n").first,
        ),
      if (request.questions != null)
        GeminiSendRow(
          key: ValueKey("gemini-send-questions"),
          icon: outlined ? Icons.quiz_outlined : Icons.quiz_rounded,
          title: "gemini-questions".tr(),
          description:
              questionsSummary ?? request.questions!.length.toString(),
        ),
      GeminiSendRow(
        icon: outlined ? Icons.auto_awesome_outlined : Icons.auto_awesome_rounded,
        key: ValueKey("gemini-send-model"),
        title: request.modelKind == GeminiModelKind.decision
            ? "gemini-decision-model".tr()
            : "gemini-model".tr(),
        description: request.model,
        onTap: onPickModel,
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

class GeminiSendRow extends StatelessWidget {
  const GeminiSendRow({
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
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textColor: geminiSecondaryText(context),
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

  final GeminiSendOption option;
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
                      textColor: geminiSecondaryText(context),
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
