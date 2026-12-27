import 'package:budget/colors.dart';
import 'package:budget/database/generatePreviewData.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/attachedReceipts.dart';
import 'package:budget/struct/cashewAttachments.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/files/fileReader.dart';
import 'package:budget/struct/phoneBars.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openAttachment.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Scanning a receipt that is attached to the transaction: reading the files with a message for
// each way that can fail, and the part of the source sheet that offers them.

IconData _icon(IconData outlined, IconData rounded) =>
    appStateSettings["outlinedIcons"] == true ? outlined : rounded;

// Reads the attachments behind the links and prepares them for a scan, behind a loading popup. The photos
// become the kept photos, as new ones do. Gemini gets a screenshot without this phone's bars, and the kept
// file stays as it is in the storage. When a file can't be read, says why and tries again if the user
// can fix it. Returns null when the user stops.
Future<ReceiptPhotoSet?> loadAttachedReceipts(
    BuildContext context, List<String> links) async {
  if (await checkLockedFeatureIfInDemoMode(context) != true) return null;
  while (context.mounted) {
    Object? failure;
    dynamic loaded = await openLoadingPopupTryCatch(
      () async {
        List<PickedReceiptFile> files = await readAttachedReceipts(
          links,
          kept: keptReceiptPhotos,
          onProgress: (share) =>
              loadingProgressKey.currentState?.setProgressPercentage(share),
        );
        return ReceiptPhotoSet(
          files: files,
          photos: await prepareReceiptFiles(await cutPhoneBars(files)),
          links: links,
        );
      },
      context: context,
      onError: (e) => failure = e,
    );
    loadingProgressKey.currentState?.setProgressPercentage(0);
    if (loaded is ReceiptPhotoSet) return keptReceiptPhotos = loaded;
    if (!context.mounted || !await _solveProblem(context, failure)) return null;
  }
  return null;
}

// Says why the attachments can't be read. Returns whether to try again, after the user signed in or gave
// access to the files.
Future<bool> _solveProblem(BuildContext context, Object? failure) async {
  if (failure is FileProblemException || failure is StorageException) {
    await openFileProblem(context, failure!);
    return false;
  }
  AttachedReceiptException? problem =
      failure is AttachedReceiptException ? failure : null;
  bool canGiveAccess =
      problem?.problem == AttachedReceiptProblem.unavailable &&
          canPickDriveFiles;
  (String, String, IconData) message = switch (problem?.problem) {
    AttachedReceiptProblem.offline => (
        "attachment-offline".tr(),
        "attachment-offline-description".tr(),
        _icon(Icons.wifi_off_outlined, Icons.wifi_off_rounded),
      ),
    AttachedReceiptProblem.signedOut => (
        "attachment-signed-out".tr(),
        "attachment-signed-out-description".tr(),
        _icon(Icons.account_circle_outlined, Icons.account_circle_rounded),
      ),
    AttachedReceiptProblem.unavailable => (
        "attachment-unavailable".tr(),
        (canPickDriveFiles
                ? "attachment-unavailable-description"
                : "attachment-unavailable-description-web")
            .tr(),
        _icon(Icons.link_off_outlined, Icons.link_off_rounded),
      ),
    AttachedReceiptProblem.notReceipt => (
        "attachment-not-receipt".tr(),
        "attachment-not-receipt-description".tr(args: [problem!.name ?? ""]),
        _icon(Icons.insert_drive_file_outlined,
            Icons.insert_drive_file_rounded),
      ),
    AttachedReceiptProblem.failed => (
        "attachment-unavailable".tr(),
        "attachment-failed-description".tr(),
        _icon(Icons.cloud_off_outlined, Icons.cloud_off_rounded),
      ),
    // The file came down, and no decoder can read it.
    null => (
        "couldnt-open-photo".tr(),
        failure is ReceiptPhotoException ? failure.name : failure.toString(),
        _icon(Icons.broken_image_outlined, Icons.broken_image_rounded),
      ),
  };
  bool signIn = problem?.problem == AttachedReceiptProblem.signedOut;
  bool fixable = signIn || canGiveAccess;
  dynamic accepted = await openPopup(
    context,
    title: message.$1,
    description: message.$2,
    icon: message.$3,
    onSubmitLabel:
        (signIn ? "sign-in" : canGiveAccess ? "give-access" : "ok").tr(),
    onSubmit: () => popRoute(context, fixable),
    onCancelLabel: fixable ? "cancel".tr() : null,
    onCancel: fixable ? () => popRoute(context, false) : null,
  );
  if (accepted != true) return false;
  if (canGiveAccess) {
    return (await pickDriveFiles(problem!.fileIds)).isNotEmpty;
  }
  // The next try signs in. An account whose access Google refused has to go first.
  if (googleUser != null) await signOutGoogle(forgetAccount: false);
  return true;
}

// The attachments of the transaction, at the top of the sheet that asks for the photos of a receipt. One
// attachment is a button; several are a list to tick, up to receiptPhotoLimit. Pops the sheet with the
// links that the user picked. Shows the attachments' names once Drive has given them, and pictures of the
// ones that an earlier scan left in memory, which start ticked.
class AttachedReceiptSources extends StatefulWidget {
  const AttachedReceiptSources({required this.links, this.kept, super.key});

  final List<String> links;
  final ReceiptPhotoSet? kept;

  @override
  State<AttachedReceiptSources> createState() => _AttachedReceiptSourcesState();
}

class _AttachedReceiptSourcesState extends State<AttachedReceiptSources> {
  Map<String, AttachedFile> files = {};
  late Set<String> picked = {
    for (String link in widget.kept?.links ?? const <String>[])
      if (widget.links.contains(link)) link
  };

  @override
  void initState() {
    super.initState();
    describeAttachedFiles(widget.links).then((described) {
      if (!mounted) return;
      setState(() {
        files = described;
        picked.removeWhere((link) => !canPick(link));
      });
    });
  }

  bool canPick(String link) => files[link]?.canBeReceipt ?? true;

  AiAttachment? keptPhoto(String link) {
    int index = widget.kept?.links.indexOf(link) ?? -1;
    return index < 0 ? null : widget.kept!.photos[index];
  }

  String nameOf(int index) =>
      files[widget.links[index]]?.name ??
      "attachment-number".tr(args: [(index + 1).toString()]);

  // The day the file was attached, or why it can't be scanned.
  String? detailsOf(String link) {
    AttachedFile? file = files[link];
    if (file == null) return null;
    if (!file.canBeReceipt) return "attachment-not-receipt".tr();
    if (file.uploaded == null) return null;
    return DateFormat.yMMMd(context.locale.toString()).format(file.uploaded!);
  }

  @override
  Widget build(BuildContext context) {
    return widget.links.length == 1 ? single() : several();
  }

  Widget single() {
    String link = widget.links.single;
    AiAttachment? photo = keptPhoto(link);
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 13),
      child: OutlinedButtonStacked(
        key: const ValueKey("receipt-source-attached"),
        filled: false,
        alignStart: true,
        alignBeside: true,
        padding: EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 20),
        text: "use-the-attachment".tr(),
        iconData: _icon(Icons.attachment_outlined, Icons.attachment_rounded),
        afterWidget: photo != null
            ? ReceiptPhotoPreview(photo: photo)
            : files[link] == null
                ? null
                : TextFont(
                    text: [nameOf(0), detailsOf(link)].nonNulls.join(" · "),
                    fontSize: 14,
                    maxLines: 2,
                    textColor: getColor(context, "textLight"),
                  ),
        onTap: () => popRoute(context, [link]),
      ),
    );
  }

  Widget several() {
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 13),
      child: OutlinedContainer(
        key: const ValueKey("receipt-source-attached"),
        borderRadius: 15,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFont(
                text: "attached-to-transaction".tr(),
                fontSize: 17,
                fontWeight: FontWeight.bold,
                maxLines: 2,
              ),
              SizedBox(height: 6),
              for (int i = 0; i < widget.links.length; i++) row(i),
              SizedBox(height: 10),
              Button(
                key: const ValueKey("receipt-use-attached"),
                label: "use-selected".tr(),
                expandedLayout: true,
                disabled: picked.isEmpty,
                onTap: () => popRoute(context, [
                  for (String link in widget.links)
                    if (picked.contains(link)) link
                ]),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget row(int index) {
    String link = widget.links[index];
    bool selected = picked.contains(link);
    bool enabled =
        canPick(link) && (selected || picked.length < receiptPhotoLimit);
    String? details = detailsOf(link);
    AiAttachment? photo = keptPhoto(link);
    void toggle() => setState(
        () => selected ? picked.remove(link) : picked.add(link));
    return InkWell(
      key: ValueKey("receipt-attached-$index"),
      borderRadius: BorderRadius.circular(8),
      onTap: enabled ? toggle : null,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: Checkbox(
                value: selected,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                onChanged: enabled ? (_) => toggle() : null,
              ),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Opacity(
                opacity: enabled ? 1 : 0.5,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(text: nameOf(index), fontSize: 16, maxLines: 2),
                    if (details != null)
                      TextFont(
                        text: details,
                        fontSize: 13,
                        maxLines: 2,
                        textColor: getColor(context, "textLight"),
                      ),
                  ],
                ),
              ),
            ),
            if (photo != null) ReceiptPhotoPreview(photo: photo),
          ],
        ),
      ),
    );
  }
}

// A small picture of a prepared photo, so the user can tell which receipt it shows. A PDF shows an icon.
class ReceiptPhotoPreview extends StatelessWidget {
  const ReceiptPhotoPreview({required this.photo, super.key});

  final AiAttachment photo;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: photo.isImage
          ? Image.memory(
              photo.bytes,
              width: 56,
              height: 72,
              cacheHeight: 300,
              fit: BoxFit.cover,
            )
          : Icon(
              _icon(
                  Icons.picture_as_pdf_outlined, Icons.picture_as_pdf_rounded),
              size: 40,
              color: Theme.of(context).colorScheme.secondary,
            ),
    );
  }
}
