import 'package:budget/colors.dart';
import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The Compress box of each upload and the Photo Compression settings.

IconData _icon(IconData outlined, IconData rounded) =>
    appStateSettings["outlinedIcons"] == true ? outlined : rounded;

String attachmentSizeLabel(int maxSide) => maxSide.toString() + "p";

// The format this device saves for the format setting: JPEG in place of AVIF where AVIF can't be
// encoded. Resolves to the setting's format until the check finishes.
class _EffectiveFormat extends StatefulWidget {
  const _EffectiveFormat({required this.builder});

  final Widget Function(BuildContext context, AttachmentFormat format) builder;

  @override
  State<_EffectiveFormat> createState() => _EffectiveFormatState();
}

class _EffectiveFormatState extends State<_EffectiveFormat> {
  bool avifAvailable = true;

  @override
  void initState() {
    super.initState();
    avifEncodingAvailable().then((value) {
      if (mounted && value != avifAvailable) {
        setState(() => avifAvailable = value);
      }
    }, onError: (_) {
      if (mounted) setState(() => avifAvailable = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    AttachmentFormat format = AttachmentCompression.fromSettings().format;
    if (!avifAvailable) format = AttachmentFormat.jpeg;
    return widget.builder(context, format);
  }
}

// The Compress box of one upload. It starts from the setting and changes this upload only. The line
// under it says what compression does with the current settings; withOtherFiles adds that other files
// go up as they are.
class CompressPhotosCheckbox extends StatelessWidget {
  const CompressPhotosCheckbox({
    required this.value,
    required this.onChanged,
    this.withOtherFiles = true,
    this.summaryColor,
    super.key,
  });

  final bool value;
  final ValueChanged<bool> onChanged;
  final bool withOtherFiles;
  // The colour of the line under the box, for a background on which the usual grey is too faint.
  final Color? summaryColor;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      key: const ValueKey("compress-photos"),
      borderRadius: BorderRadius.circular(8),
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: Checkbox(
                value: value,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                onChanged: (checked) => onChanged(checked ?? false),
              ),
            ),
            SizedBox(width: 12),
            Expanded(
              child: _EffectiveFormat(
                builder: (context, format) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(
                      text: "compress-photos".tr(),
                      fontSize: 15,
                      maxLines: 2,
                    ),
                    SizedBox(height: 2),
                    TextFont(
                      key: const ValueKey("compress-photos-summary"),
                      text: (withOtherFiles
                              ? "compress-photos-summary"
                              : "compress-photo-summary")
                          .tr(args: [
                        AttachmentCompression.fromSettings().maxSide.toString(),
                        format.label,
                      ]),
                      fontSize: 13,
                      maxLines: 4,
                      textColor: summaryColor ?? getColor(context, "textLight"),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// The settings row: whether the Compress box starts ticked, the size and the format. Tapping it opens
// the three settings in a sheet.
class PhotoCompressionSetting extends StatefulWidget {
  const PhotoCompressionSetting({super.key});

  @override
  State<PhotoCompressionSetting> createState() =>
      _PhotoCompressionSettingState();
}

class _PhotoCompressionSettingState extends State<PhotoCompressionSetting> {
  @override
  Widget build(BuildContext context) {
    return _EffectiveFormat(builder: (context, format) {
      AttachmentCompression options = AttachmentCompression.fromSettings();
      return SettingsContainer(
        key: const ValueKey("photo-compression-setting"),
        title: "photo-compression".tr(),
        description: (compressAttachmentsByDefault()
                ? "photo-compression-on"
                : "photo-compression-off")
            .tr(args: [attachmentSizeLabel(options.maxSide), format.label]),
        icon: _icon(Icons.photo_size_select_large_outlined,
            Icons.photo_size_select_large_rounded),
        onTap: () async {
          await openBottomSheet(
            context,
            // Opens tall enough to show all three settings.
            fullSnap: true,
            PopupFramework(
              title: "photo-compression".tr(),
              subtitle: "photo-compression-sheet-description".tr(),
              hasPadding: false,
              child: PhotoCompressionSettings(),
            ),
          );
          if (mounted) setState(() {});
        },
      );
    });
  }
}

// The three compression settings.
class PhotoCompressionSettings extends StatelessWidget {
  const PhotoCompressionSettings({super.key});

  @override
  Widget build(BuildContext context) {
    AttachmentCompression options = AttachmentCompression.fromSettings();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsContainerSwitch(
          key: const ValueKey("compress-by-default"),
          title: "compress-by-default".tr(),
          description: "compress-by-default-description".tr(),
          initialValue: compressAttachmentsByDefault(),
          icon: _icon(Icons.compress_outlined, Icons.compress_rounded),
          onSwitched: (value) => updateSettings(
              attachmentCompressSetting, value,
              updateGlobalState: false),
        ),
        SettingsContainerDropdown(
          key: const ValueKey("photo-size"),
          title: "photo-size".tr(),
          description: "photo-size-description".tr(),
          icon: _icon(Icons.aspect_ratio_outlined, Icons.aspect_ratio_rounded),
          initial: options.maxSide.toString(),
          items: [for (int size in attachmentCompressSizes) size.toString()],
          getLabel: (value) => attachmentSizeLabel(int.parse(value)),
          onChanged: (value) => updateSettings(
              attachmentCompressMaxSideSetting, int.parse(value),
              updateGlobalState: false),
        ),
        SettingsContainerDropdown(
          key: const ValueKey("photo-format"),
          title: "photo-format".tr(),
          description: "photo-format-description".tr(),
          icon: _icon(Icons.image_outlined, Icons.image_rounded),
          initial: options.format.settingValue,
          items: [for (AttachmentFormat f in AttachmentFormat.values) f.settingValue],
          getLabel: (value) => attachmentFormatFromSetting(value).label,
          onChanged: (value) => updateSettings(
              attachmentCompressFormatSetting, value,
              updateGlobalState: false),
        ),
      ],
    );
  }
}
