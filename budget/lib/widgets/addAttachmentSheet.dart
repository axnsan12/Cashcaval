import 'package:budget/functions.dart';
import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/widgets/attachmentCompressionWidgets.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

enum AttachmentSource { camera, gallery, file }

// What the user picked in the Add attachment sheet.
class AttachmentChoice {
  const AttachmentChoice({required this.source, required this.compress});

  final AttachmentSource source;
  final bool compress;
}

// The Add attachment sheet: the Compress box, then the camera, the gallery and the file picker. The
// camera and the gallery are not offered on the web. Pops with an AttachmentChoice.
class AddAttachmentSheet extends StatefulWidget {
  const AddAttachmentSheet({super.key});

  @override
  State<AddAttachmentSheet> createState() => _AddAttachmentSheetState();
}

class _AddAttachmentSheetState extends State<AddAttachmentSheet> {
  // Starts from the setting and applies to this upload only.
  bool compress = compressAttachmentsByDefault();

  IconData icon(IconData outlined, IconData rounded) =>
      appStateSettings["outlinedIcons"] == true ? outlined : rounded;

  Widget sourceButton(String label, IconData iconData, AttachmentSource source) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 13),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButtonStacked(
              key: ValueKey("attachment-source-" + source.name),
              filled: false,
              alignStart: true,
              alignBeside: true,
              padding:
                  EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 20),
              text: label,
              iconData: iconData,
              onTap: () => popRoute(context,
                  AttachmentChoice(source: source, compress: compress)),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "add-attachment".tr().capitalizeFirstofEach,
      subtitle: "files-saved-to".tr(args: [storageConnection?.place ?? ""]),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(bottom: 9),
            child: CompressPhotosCheckbox(
              value: compress,
              onChanged: (value) => setState(() => compress = value),
            ),
          ),
          if (!kIsWeb)
            sourceButton(
                "take-photo".tr(),
                icon(Icons.camera_alt_outlined, Icons.camera_alt_rounded),
                AttachmentSource.camera),
          if (!kIsWeb)
            sourceButton(
                "select-photo".tr(),
                icon(Icons.photo_library_outlined, Icons.photo_library_rounded),
                AttachmentSource.gallery),
          sourceButton(
              "select-file".tr(),
              icon(Icons.file_open_outlined, Icons.file_open_rounded),
              AttachmentSource.file),
        ],
      ),
    );
  }
}
