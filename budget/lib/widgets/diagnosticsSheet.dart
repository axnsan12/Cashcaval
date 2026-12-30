import 'dart:typed_data';

import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/promptPreviewPage.dart' show formatByteSize;
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/diagnostics/diagnosticsDelivery.dart';
import 'package:budget/struct/diagnostics/diagnosticsKey.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/userFolders.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/folderField.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart' show LowKeyButton;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The confirmation before a diagnostics bundle leaves the app (docs/diagnostics.md). It says in plain
// words what is sent, lists the files, and sends nothing until the user ticks the acknowledgement
// and presses a button. Statements, the accessibility scan, the reconciliation, the notification
// log and the receipt scan all use it.

// The words a bundle's mail carries. They hold no data from the bundle: the developers read them
// before they open the file.
String diagnosticsMailSubject(DiagnosticsBundle bundle) =>
    "Cashcaval ${bundle.kind} diagnostics ${bundle.environment.appVersion}";

String diagnosticsMailBody(
  DiagnosticsBundle bundle, {
  required bool attached,
}) => attached
    ? "The encrypted diagnostics file ${bundle.encryptedFileName} is attached. Only the developers can open it."
    : "Please attach the encrypted diagnostics file ${bundle.encryptedFileName} before sending. Only the developers can open it.";

// Opens the sheet for `bundle`. `warning` says what the files hold and that people and automated tools
// may read them, and `acknowledgement` is the line to tick. `neverIncluded` replaces the sentence on
// what the files never hold, for a bundle that the usual one doesn't fit. Returns the delivery result
// when the user sent or saved the file, and null when the user closed the sheet.
Future<DiagnosticsDeliveryResult?> openSendToDevelopers(
  BuildContext context, {
  required DiagnosticsBundle bundle,
  required String warning,
  required String acknowledgement,
  String? neverIncluded,
  List<int>? recipientPublicKey,
}) async {
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    SendToDevelopersSheet(
      bundle: bundle,
      warning: warning,
      acknowledgement: acknowledgement,
      neverIncluded: neverIncluded,
      recipientPublicKey: recipientPublicKey,
    ),
  );
  return result is DiagnosticsDeliveryResult ? result : null;
}

// What the buttons of the sheet do with a bundle.
enum _Delivery {
  mail,
  encryptedFile,
  // The bundle's files in a plain zip, for the user's own inspection.
  plainFile,
}

class SendToDevelopersSheet extends StatefulWidget {
  const SendToDevelopersSheet({
    required this.bundle,
    required this.warning,
    required this.acknowledgement,
    this.neverIncluded,
    this.recipientPublicKey,
    super.key,
  });

  final DiagnosticsBundle bundle;
  final String warning;
  final String acknowledgement;
  final String? neverIncluded;
  // Replaces the developers' key, for tests.
  final List<int>? recipientPublicKey;

  @override
  State<SendToDevelopersSheet> createState() => _SendToDevelopersSheetState();
}

class _SendToDevelopersSheetState extends State<SendToDevelopersSheet> {
  bool understood = false;
  // What a button is doing now or did last.
  _Delivery? delivery;
  bool working = false;
  DiagnosticsDeliveryResult? result;
  // Where both files that the user can save go.
  final FolderChoice folder = FolderChoice();

  @override
  void dispose() {
    folder.dispose();
    super.dispose();
  }

  Color get secondary => getColor(context, "black").withValues(alpha: 0.7);

  // Whether `delivery` can go ahead. The acknowledgement is about who reads what the user sends, and nobody else gets
  // the plain file.
  bool allows(_Delivery delivery) => !working && (understood || delivery == _Delivery.plainFile);

  Future<void> deliver(_Delivery delivery) async {
    if (!allows(delivery)) return;
    setState(() {
      this.delivery = delivery;
      working = true;
    });
    DiagnosticsBundle bundle = widget.bundle;
    Future<Uint8List> encrypted() => bundle.encrypt(recipientPublicKey: widget.recipientPublicKey);
    DiagnosticsDeliveryResult delivered;
    try {
      delivered = await switch (delivery) {
        _Delivery.mail => diagnosticsDelivery.sendByMail(
            fileName: bundle.encryptedFileName,
            bytes: await encrypted(),
            subject: diagnosticsMailSubject(bundle),
            body: diagnosticsMailBody(
              bundle,
              attached: diagnosticsDelivery.attachesToMail,
            ),
          ),
        _Delivery.encryptedFile => diagnosticsDelivery.saveFile(
            fileName: bundle.encryptedFileName,
            bytes: await encrypted(),
            folder: folder.value,
          ),
        _Delivery.plainFile => diagnosticsDelivery.saveFile(
            fileName: bundle.plainFileName,
            bytes: bundle.toZip(),
            folder: folder.value,
          ),
      };
    } catch (e) {
      delivered = DiagnosticsDeliveryResult(error: e.runtimeType.toString());
    }
    if (!mounted) return;
    setState(() {
      working = false;
      // The form stays when the user closed the folder picker.
      if (!delivered.cancelled) result = delivered;
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "diagnostics-send-to-developers".tr(),
      child: result == null ? form(context) : outcome(context, result!),
    );
  }

  Widget card(BuildContext context, {required Widget child, Color? color}) =>
      Container(
        width: double.infinity,
        padding: const EdgeInsetsDirectional.all(14),
        decoration: BoxDecoration(
          color: color ?? getColor(context, "lightDarkAccentHeavyLight"),
          borderRadius: BorderRadius.circular(14),
        ),
        child: child,
      );

  Widget form(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    Color warningColor = getColor(context, "warningOrange");
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        card(
          context,
          color: warningColor.withValues(alpha: 0.16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                outlined
                    ? Icons.warning_amber_outlined
                    : Icons.warning_amber_rounded,
                color: warningColor,
                size: 24,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextFont(
                  key: const ValueKey("diagnostics-warning"),
                  text: widget.warning,
                  fontSize: 15,
                  // Who may read the files comes last, so the text must never be cut off.
                  maxLines: 60,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        TextFont(
          key: const ValueKey("diagnostics-nothing-automatic"),
          text: diagnosticsDelivery.attachesToMail
              ? "diagnostics-nothing-automatic".tr()
              : "diagnostics-nothing-automatic-save".tr(),
          fontSize: 14,
          maxLines: 12,
          textColor: secondary,
        ),
        const SizedBox(height: 14),
        TextFont(
          text: "diagnostics-files-title".tr(),
          fontSize: 15,
          fontWeight: FontWeight.bold,
        ),
        const SizedBox(height: 6),
        card(
          context,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (int i = 0; i < widget.bundle.files.length; i++) ...[
                if (i > 0) const SizedBox(height: 10),
                fileRow(widget.bundle.files[i]),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
        FolderField(choice: folder, padding: const EdgeInsetsDirectional.only(bottom: 10)),
        // For a look at the files, so it stands with them and not with the buttons that are for the developers.
        Center(
          child: LowKeyButton(
            key: const ValueKey("diagnostics-save-plain-file"),
            text: "diagnostics-save-plain-file".tr(),
            color: Theme.of(context).colorScheme.secondaryContainer,
            textColor: Theme.of(context).colorScheme.onSecondaryContainer,
            onTap: () => deliver(_Delivery.plainFile),
          ),
        ),
        const SizedBox(height: 6),
        TextFont(
          key: const ValueKey("diagnostics-plain-file-note"),
          text: "diagnostics-plain-file-note".tr(),
          fontSize: 13,
          maxLines: 6,
          textColor: secondary,
        ),
        const SizedBox(height: 10),
        TextFont(
          key: const ValueKey("diagnostics-never-included"),
          text: widget.neverIncluded ?? "diagnostics-never-included".tr(),
          fontSize: 13,
          maxLines: 8,
          textColor: secondary,
        ),
        const SizedBox(height: 6),
        TextFont(
          text: "diagnostics-encrypted".tr(
            args: [shortFingerprint(diagnosticsPublicKeyFingerprint)],
          ),
          fontSize: 13,
          maxLines: 8,
          textColor: secondary,
        ),
        const SizedBox(height: 8),
        InkWell(
          key: const ValueKey("diagnostics-understood"),
          borderRadius: BorderRadius.circular(8),
          onTap: working
              ? null
              : () => setState(() => understood = !understood),
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(vertical: 4),
            child: Row(
              children: [
                SizedBox(
                  width: 24,
                  height: 40,
                  child: Checkbox(
                    value: understood,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                    onChanged: working
                        ? null
                        : (value) =>
                              setState(() => understood = value ?? false),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextFont(
                    key: const ValueKey("diagnostics-acknowledgement"),
                    text: widget.acknowledgement,
                    fontSize: 14,
                    maxLines: 20,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Button(
          key: const ValueKey("diagnostics-send-by-mail"),
          label: "diagnostics-send-by-mail".tr(),
          expandedLayout: true,
          disabled: !allows(_Delivery.mail),
          loading: working && delivery == _Delivery.mail,
          onTap: () => deliver(_Delivery.mail),
        ),
        const SizedBox(height: 8),
        Button(
          key: const ValueKey("diagnostics-save-file"),
          label: "diagnostics-save-file".tr(),
          expandedLayout: true,
          disabled: !allows(_Delivery.encryptedFile),
          loading: working && delivery == _Delivery.encryptedFile,
          color: Theme.of(context).colorScheme.secondaryContainer,
          textColor: Theme.of(context).colorScheme.onSecondaryContainer,
          onTap: () => deliver(_Delivery.encryptedFile),
        ),
        const SizedBox(height: 8),
        Button(
          key: const ValueKey("diagnostics-cancel"),
          label: "cancel".tr(),
          expandedLayout: true,
          color: Theme.of(context).colorScheme.tertiaryContainer,
          textColor: Theme.of(context).colorScheme.onTertiaryContainer,
          onTap: () => popRoute(context),
        ),
      ],
    );
  }

  Widget fileRow(DiagnosticsFile file) {
    // A description that is a translation key is translated; a producer may also pass plain text.
    String description = file.description.contains(" ")
        ? file.description
        : file.description.tr();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: TextFont(
                text: file.name,
                fontSize: 14,
                fontWeight: FontWeight.bold,
                maxLines: 2,
              ),
            ),
            const SizedBox(width: 8),
            TextFont(
              text: formatByteSize(file.size),
              fontSize: 13,
              textColor: secondary,
            ),
          ],
        ),
        TextFont(
          text: description,
          fontSize: 13,
          maxLines: 5,
          textColor: secondary,
        ),
      ],
    );
  }

  // What happened after the user pressed a button, and what is left for the user to do.
  Widget outcome(BuildContext context, DiagnosticsDeliveryResult delivered) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    bool plain = delivery == _Delivery.plainFile;
    String where = switch (delivered.savedTo) {
      diagnosticsSavedInBrowser => "diagnostics-saved-browser".tr(),
      diagnosticsSavedShared => "diagnostics-saved-shared".tr(),
      String path => path,
      null => "",
    };
    String message;
    if (!delivered.ok) {
      UserFolder? folder = this.folder.value;
      message = delivery == _Delivery.mail || folder == null
          ? "diagnostics-failed".tr()
          : FolderNotWritable(folder.name).toString();
    } else if (delivered.mailOpened && delivered.attached) {
      message = "diagnostics-mail-opened-attached".tr();
    } else if (delivered.mailOpened) {
      message = "diagnostics-mail-opened-save".tr(
        args: [where, diagnosticsEmail],
      );
    } else {
      message = plain
          ? "diagnostics-saved-plain".tr(args: [where])
          : "diagnostics-saved".tr(args: [where, diagnosticsEmail]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        card(
          context,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                delivered.ok
                    ? (outlined
                          ? Icons.check_circle_outline
                          : Icons.check_circle_rounded)
                    : (outlined ? Icons.error_outline : Icons.error_rounded),
                color: delivered.ok
                    ? Theme.of(context).colorScheme.primary
                    : getColor(context, "warningOrange"),
                size: 24,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextFont(
                  key: const ValueKey("diagnostics-outcome"),
                  text: message,
                  fontSize: 15,
                  maxLines: 12,
                ),
              ),
            ],
          ),
        ),
        if (delivered.ok) ...[
          const SizedBox(height: 10),
          TextFont(
            key: const ValueKey("diagnostics-outcome-note"),
            text: (plain ? "diagnostics-outcome-note-plain" : "diagnostics-outcome-note").tr(),
            fontSize: 13,
            maxLines: 6,
            textColor: secondary,
          ),
        ],
        const SizedBox(height: 14),
        if (!delivered.ok) ...[
          Button(
            key: const ValueKey("diagnostics-try-again"),
            label: "diagnostics-try-again".tr(),
            expandedLayout: true,
            onTap: () => setState(() => result = null),
          ),
          const SizedBox(height: 8),
        ],
        Button(
          key: const ValueKey("diagnostics-done"),
          label: "done".tr(),
          expandedLayout: true,
          onTap: () => popRoute(context, delivered),
        ),
      ],
    );
  }
}
