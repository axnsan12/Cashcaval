import 'package:budget/colors.dart';
import 'package:budget/pages/external/externalAccountCards.dart'
    show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart'
    show externalIcon;
import 'package:budget/pages/sharedFiles/sharedFileSheet.dart'
    show SharedFilePicture;
import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/receiptPhotoUpload.dart';
import 'package:budget/struct/receiptPhotos.dart'
    show PickedReceiptFile, receiptPhotoLimit;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/sharedFiles/sharedFile.dart';
import 'package:budget/widgets/attachmentCompressionWidgets.dart';
import 'package:budget/widgets/iconButtonScaled.dart';
import 'package:budget/widgets/receiptUploadPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Shared files that a new transaction attaches (SH-05). They stay in memory until the transaction is saved,
// so one that is discarded leaves no file in Drive. They move along when the add page turns into a composite.
class FilesToAttach {
  FilesToAttach(List<SharedFile> files) : files = [...files];

  final List<SharedFile> files;
  bool compress = compressAttachmentsByDefault();

  bool get hasPhotos => files.any((file) => file.kind == SharedFileKind.image);

  bool get tooManyToScan => files.length > receiptPhotoLimit;

  // Takes off the files that a scan read. Its review has decided whether they are attached.
  void removeRead(List<PickedReceiptFile> read) => files.removeWhere(
    (file) => read.any((picked) => identical(picked.bytes, file.bytes)),
  );

  // Uploads the files behind the popup with its progress and puts their links in the note of the saved
  // entry. Returns whether every file is uploaded.
  Future<bool> uploadTo(BuildContext context, CashcavalEntryRef entry) async {
    if (files.isEmpty) return true;
    List<SharedFile> sent = [...files];
    bool compressed = compress;
    return uploadReceiptPhotosInPopup(
      context,
      ReceiptPhotoUpload(
        prepare: () async => [
          for (SharedFile file in sent)
            await prepareAttachment(
              file.bytes,
              name: file.name,
              compress: compressed && file.kind == SharedFileKind.image,
            ),
        ],
        onUploaded: (link) => addLinkToEntryNote(database, entry, link),
      ),
      texts: const UploadPopupTexts.attachments(),
    );
  }
}

// The rows of the files under the note of a new transaction, and the Compress box when a photo is among them.
class FilesToAttachRows extends StatelessWidget {
  const FilesToAttachRows({
    required this.attach,
    required this.onChanged,
    super.key,
  });

  final FilesToAttach attach;
  // Called after a file was taken out or the box was tapped.
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    Color color = appStateSettings["materialYou"]
        ? Theme.of(context).colorScheme.secondaryContainer
        : getColor(context, "canvasContainer");
    return Column(
      children: [
        for (SharedFile file in attach.files)
          Container(
            color: darkenPastel(color, amount: 0.25),
            padding: const EdgeInsetsDirectional.only(
              start: 12,
              top: 6,
              bottom: 6,
            ),
            child: Row(
              children: [
                SharedFilePicture(file: file, width: 30, height: 38),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextFont(text: file.name, fontSize: 15, maxLines: 1),
                      TextFont(
                        text: "shared-upload-on-save".tr(),
                        fontSize: 12,
                        maxLines: 1,
                        textColor: externalSecondaryText(context),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 5, end: 11),
                  child: IconButtonScaled(
                    key: ValueKey("shared-file-remove-" + file.name),
                    tooltip: "remove".tr(),
                    iconData: externalIcon(
                      Icons.remove_outlined,
                      Icons.remove_rounded,
                    ),
                    iconSize: 16,
                    scale: 1.6,
                    onTap: () {
                      attach.files.remove(file);
                      onChanged();
                    },
                  ),
                ),
              ],
            ),
          ),
        if (attach.hasPhotos)
          Container(
            color: darkenPastel(color, amount: 0.25),
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 14),
            child: CompressPhotosCheckbox(
              value: attach.compress,
              summaryColor: externalSecondaryText(context),
              withOtherFiles: attach.files.any(
                (file) => file.kind != SharedFileKind.image,
              ),
              onChanged: (value) {
                attach.compress = value;
                onChanged();
              },
            ),
          ),
      ],
    );
  }
}
