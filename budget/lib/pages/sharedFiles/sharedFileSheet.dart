import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart'
    show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart'
    show externalCardFill, externalCount, externalIcon;
import 'package:budget/pages/promptPreviewPage.dart' show formatByteSize;
import 'package:budget/pages/sharedFiles/sharedChoiceRow.dart';
import 'package:budget/struct/receiptPhotos.dart' show receiptPhotoLimit;
import 'package:budget/struct/sharedFiles/sharedFile.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

enum SharedFileChoice { importStatement, scanReceipt, newTransaction }

// Asks what to do with shared photos (SH-01) or PDFs that no statement format reads (SH-02), and shows the
// files. Pops a SharedFileChoice.
class SharedFileSheet extends StatelessWidget {
  const SharedFileSheet({
    required this.files,
    required this.hasAiKey,
    this.offersScan = true,
    this.pages,
    super.key,
  });

  final List<SharedFile> files;
  final bool hasAiKey;
  // Whether a receipt scan is offered.
  final bool offersScan;
  // The number of pages of a single PDF.
  final int? pages;

  bool get onlyPhotos => files.every((f) => f.kind == SharedFileKind.image);

  // A photo is never a statement, so a share with one among its files isn't offered to the import.
  static bool canImportAll(List<SharedFile> files) => files.every((f) => f.kind == SharedFileKind.pdf);
  bool get canImport => canImportAll(files);

  @override
  Widget build(BuildContext context) {
    bool many = files.length > 1;
    bool canScan = files.length <= receiptPhotoLimit;
    return PopupFramework(
      title: (onlyPhotos
              ? (many ? "shared-photos" : "shared-photo")
              : (many ? "shared-files" : "shared-file"))
          .tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SharedFilesCard(files: files, pages: pages),
          const SizedBox(height: 12),
          if (canImport)
            SharedChoiceRow(
              key: const ValueKey("shared-import-statement"),
              icon: externalIcon(
                Icons.description_outlined,
                Icons.description_rounded,
              ),
              title: "shared-import-statement".tr(),
              description: "shared-import-statement-description".tr(),
              onTap: () => popRoute(context, SharedFileChoice.importStatement),
            ),
          if (offersScan)
            SharedChoiceRow(
              key: const ValueKey("shared-scan-receipt"),
              icon: externalIcon(
                Icons.document_scanner_outlined,
                Icons.document_scanner_rounded,
              ),
              title: "scan-receipt".tr(),
              description: !canScan
                  ? "shared-scan-limit".tr(args: [receiptPhotoLimit.toString()])
                  : hasAiKey
                  ? "shared-scan-description".tr()
                  : "shared-scan-no-key".tr(),
              onTap: canScan
                  ? () => popRoute(context, SharedFileChoice.scanReceipt)
                  : null,
            ),
          SharedChoiceRow(
            key: const ValueKey("shared-new-transaction"),
            icon: externalIcon(
              Icons.attachment_outlined,
              Icons.attachment_rounded,
            ),
            title: "shared-new-transaction".tr(),
            description: (many
                    ? "shared-new-transaction-files"
                    : "shared-new-transaction-file")
                .tr(),
            onTap: () => popRoute(context, SharedFileChoice.newTransaction),
          ),
        ],
      ),
    );
  }
}

// The shared files: one with its name, several as small pictures side by side with their count.
class SharedFilesCard extends StatelessWidget {
  const SharedFilesCard({required this.files, this.pages, super.key});

  final List<SharedFile> files;
  final int? pages;

  @override
  Widget build(BuildContext context) {
    int size = files.fold(0, (sum, file) => sum + file.bytes.length);
    bool many = files.length > 1;
    Widget text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextFont(
          text: many
              ? "gemini-files".tr(args: [files.length.toString()])
              : files.single.name,
          fontSize: 15,
          fontWeight: FontWeight.bold,
          maxLines: 2,
        ),
        const SizedBox(height: 2),
        TextFont(
          text: [
            formatByteSize(size),
            if (pages != null) externalCount("shared-file-pages", pages!),
          ].join(" · "),
          fontSize: 13,
          maxLines: 2,
          textColor: externalSecondaryText(context),
        ),
      ],
    );
    return Container(
      padding: const EdgeInsetsDirectional.all(12),
      decoration: BoxDecoration(
        color: externalCardFill(context),
        borderRadius: BorderRadiusDirectional.circular(15),
      ),
      child: many
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (SharedFile file in files) SharedFilePicture(file: file),
                  ],
                ),
                const SizedBox(height: 10),
                text,
              ],
            )
          : Row(
              children: [
                SharedFilePicture(file: files.single),
                const SizedBox(width: 13),
                Expanded(child: text),
              ],
            ),
    );
  }
}

// A small picture of a shared photo, or the icon of a file. A photo that this device can't show gets the
// icon too.
class SharedFilePicture extends StatelessWidget {
  const SharedFilePicture({
    required this.file,
    this.width = 48,
    this.height = 60,
    super.key,
  });

  final SharedFile file;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    Widget icon(IconData outlined, IconData rounded) => SizedBox(
      width: width,
      height: height,
      child: Icon(
        externalIcon(outlined, rounded),
        size: width * 0.7,
        color: Theme.of(context).colorScheme.secondary,
      ),
    );
    if (file.kind != SharedFileKind.image) {
      return icon(Icons.picture_as_pdf_outlined, Icons.picture_as_pdf_rounded);
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.memory(
        file.bytes,
        width: width,
        height: height,
        cacheHeight: (height * 4).round(),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) =>
            icon(Icons.image_outlined, Icons.image_rounded),
      ),
    );
  }
}
