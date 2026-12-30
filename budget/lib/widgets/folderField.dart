import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/userFolders.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/transactionPicker.dart' show PickerFooter;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The folder that a sheet saves its file to. It starts with Downloads. The value is null where the app can't write there,
// until the user picks a folder, and always where files go to no folder.
class FolderChoice extends ValueNotifier<UserFolder?> {
  FolderChoice() : super(savesToFolder ? UserFolder.downloads : null) {
    if (savesToFolder) _checkDownloads();
  }

  bool _hasDownloads = true;
  bool _picking = false;
  bool _disposed = false;

  // Whether the user can go back to Downloads. Android's picker doesn't offer that folder itself.
  bool get canReset => _hasDownloads && value != UserFolder.downloads;

  Future<void> _checkDownloads() async {
    if (await userFolders.canWriteToDownloads() || _disposed) return;
    _hasDownloads = false;
    if (value == UserFolder.downloads) value = null;
  }

  void reset() => value = UserFolder.downloads;

  // Asks for another folder. Keeps the present one when the user closes the picker, and when the new one takes no files.
  Future<void> pick() async {
    if (_picking) return;
    _picking = true;
    try {
      UserFolder? folder = await userFolders.pick();
      if (folder != null && !_disposed) value = folder;
    } catch (e) {
      openSnackbar(SnackbarMessage(
        title: e is FolderNotWritable ? e.toString() : "an-error-occured".tr(),
        description: e is FolderNotWritable ? null : e.toString(),
        icon: appStateSettings["outlinedIcons"] ? Icons.warning_outlined : Icons.warning_rounded,
      ));
    } finally {
      _picking = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

// Shows the folder that a file goes to. A tap picks another one. Takes no room where files go to no folder, such as the
// web.
class FolderField extends StatelessWidget {
  const FolderField({required this.choice, this.padding = const EdgeInsetsDirectional.only(bottom: 12), super.key});
  final FolderChoice choice;
  final EdgeInsetsDirectional padding;

  @override
  Widget build(BuildContext context) {
    if (!savesToFolder) return const SizedBox.shrink();
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return Padding(
      padding: padding,
      child: ValueListenableBuilder<UserFolder?>(
        valueListenable: choice,
        builder: (context, folder, _) => ClipRRect(
          borderRadius: BorderRadiusDirectional.circular(15),
          child: SettingsContainer(
            key: const ValueKey("folder-field"),
            title: "save-to".tr(),
            description: folder?.name ?? "choose-folder".tr(),
            icon: outlined ? Icons.folder_outlined : Icons.folder_rounded,
            backgroundColor: appStateSettings["materialYou"] == true
                ? Theme.of(context).colorScheme.secondaryContainer
                : getColor(context, "canvasContainer"),
            onTap: choice.pick,
            // Both take the same room, so the field keeps its height.
            afterWidget: SizedBox(
              width: 48,
              height: 40,
              child: choice.canReset
                  ? IconButton(
                      key: const ValueKey("folder-field-reset"),
                      tooltip: UserFolder.downloads.name,
                      padding: EdgeInsets.zero,
                      icon: Icon(outlined ? Icons.undo_outlined : Icons.undo_rounded),
                      onPressed: choice.reset,
                    )
                  : Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: MoreChevron(color: Theme.of(context).colorScheme.secondary),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

// Asks before a file is saved, with the folder that it goes to. Calls `onSave` with the folder once the user presses the
// button, under a loading popup. The folder is null when the user has picked none, and on the web and iOS.
Future<void> openSaveSheet(
  BuildContext context, {
  required String title,
  String? subtitle,
  Widget? child,
  required String saveLabel,
  required Future<void> Function(UserFolder? folder) onSave,
}) async {
  FolderChoice choice = FolderChoice();
  dynamic confirmed = await openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(title: title, subtitle: subtitle, child: child ?? const SizedBox(width: double.infinity)),
    footer: (context) => PickerFooter(
      listenable: choice,
      builder: (context) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FolderField(choice: choice),
          Button(
            key: const ValueKey("save-sheet-button"),
            label: saveLabel,
            expandedLayout: true,
            onTap: () => popRoute(context, true),
          ),
        ],
      ),
    ),
  );
  if (confirmed == true) await openLoadingPopupTryCatch(() => onSave(choice.value));
}

// Asks where to save a file that a single tap saves, such as a backup to download. `child` stands under its name. Saves it
// at once where files go to no folder.
Future<void> askToSaveFile(
  BuildContext context, {
  required String fileName,
  Widget? child,
  required Future<void> Function(UserFolder? folder) onSave,
}) async {
  if (!savesToFolder) {
    await openLoadingPopupTryCatch(() => onSave(null));
    return;
  }
  await openSaveSheet(
    context,
    title: "save-file".tr(),
    subtitle: fileName,
    child: child,
    saveLabel: "save".tr(),
    onSave: onSave,
  );
}
