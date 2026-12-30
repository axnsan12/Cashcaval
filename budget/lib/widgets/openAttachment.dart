import 'dart:io' show Directory, File;

import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart' show RenderImageData;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/files/fileReader.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/knownFiles.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/storage/storageErrorText.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/widgets/folderField.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/saveFile.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

// Opening the files that notes and imports name (docs/features/storage.md §8), and what the app says about them.

IconData _icon(IconData outlined, IconData rounded) => appStateSettings["outlinedIcons"] == true ? outlined : rounded;

IconData fileIcon(String name, String? mimeType) => isImageFile(name, mimeType)
    ? _icon(Icons.image_outlined, Icons.image_rounded)
    : isPdfFile(name, mimeType)
        ? _icon(Icons.picture_as_pdf_outlined, Icons.picture_as_pdf_rounded)
        : _icon(Icons.insert_drive_file_outlined, Icons.insert_drive_file_rounded);

// Returns where the file behind a link is. A file that waits goes to the storage in use.
String placeOfAttachment(String link) {
  if (fileKeyOfLink(link) == null && knownFiles.behind(link) == null) return "google-drive".tr();
  String provider = knownFiles.behind(link)?.provider ?? "";
  return provider == "" ? storageConnection?.place ?? "storage".tr() : provider;
}

// Returns what a file on this device still waits for, or null once it is uploaded.
String? fileStatusText(String filePk) {
  if (!fileUploads.waiting.contains(filePk)) return null;
  if (fileUploads.current == filePk) return uploadingText();
  Object? problem = fileUploads.problem;
  return problem == null ? "file-waits".tr() : "file-waits".tr() + " · " + uploadProblemText(problem);
}

// How far the upload is. A browser doesn't tell.
String uploadingText() =>
    "file-uploading".tr() + (fileUploads.share == 0 ? "" : " · ${(fileUploads.share * 100).floor()}%");

// The reason why the files wait, without what the user can't use, such as the address of a request.
String uploadProblemText(Object problem) => problem is StorageException
    ? problem.problem == StorageProblem.localNetworkDenied
        ? "no-local-network-access".tr()
        : problem.message
    : storageConnection == null
        ? "file-waits-no-storage".tr()
        : needsGoogleSignIn(problem)
            ? "attachment-signed-out".tr()
            : "file-waits-storage-failed".tr(args: [storageConnection!.label]);

// Says why a file can't be opened.
Future<void> openFileProblem(BuildContext context, Object problem) => openPopup(
      context,
      icon: _icon(Icons.link_off_outlined, Icons.link_off_rounded),
      title: problem is FileProblemException ? problem.title : "attachment-unavailable".tr(),
      subtitle: problem is StorageException ? storageConnection?.place : null,
      description: problem is FileProblemException ? problem.description : storageErrorText(problem),
      onSubmit: () => popRoute(context),
      onSubmitLabel: "ok".tr(),
    );

// The files that are on their way to the screen.
final Set<String> _opening = {};

// Opens a file: an image in a sheet of the app, and any other in the app that the user has for it. Does nothing for a
// file that is being opened or an image that is open, because Android can hand over a link twice.
Future<void> openNamedFile(BuildContext context, String filePk) async {
  if (_OpenImageState.shown.contains(filePk) || !_opening.add(filePk)) return;
  try {
    await _openNamedFile(context, filePk);
  } finally {
    _opening.remove(filePk);
  }
}

Future<void> _openNamedFile(BuildContext context, String filePk) async {
  Object? problem;
  dynamic bytes = await openLoadingPopupTryCatch(
    () => readNamedFile(
      database,
      filePk,
      onProgress: (share) => loadingProgressKey.currentState?.setProgressPercentage(share),
    ),
    onError: (error) => problem = error,
  );
  loadingProgressKey.currentState?.setProgressPercentage(0);
  if (!context.mounted) return;
  if (bytes is! Uint8List) {
    // A sign-in that the user closed has said so.
    if (problem != null && problem.toString() != "Error signing in") await openFileProblem(context, problem!);
    return;
  }
  NamedFileName file = await nameOfFile(filePk);
  if (!context.mounted) return;
  if (!isImageFile(file.name, file.mimeType)) return openInOtherApp(context, bytes, file);
  openBottomSheet(
    context,
    Builder(
      builder: (context) => PopupFramework(
        // A title would get upper-case letters.
        heading: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 18, 20, 12),
          child: TextFont(text: file.name, fontSize: 18, fontWeight: FontWeight.bold, maxLines: 2),
        ),
        child: Column(
          children: [
            _OpenImage(
              filePk: filePk,
              child: RenderImageData(
                imageData: bytes,
                openLinkOnError: () => openInOtherApp(context, bytes, file),
                openLinkLabel: _otherAppLabel,
              ),
            ),
            const SizedBox(height: 12),
            LowKeyButton(onTap: () => openInOtherApp(context, bytes, file), text: _otherAppLabel),
          ],
        ),
      ),
    ),
  );
  // The sheet doesn't grow while it still slides in, so it gets its size once more after that.
  Future.delayed(const Duration(milliseconds: 300), _fitSheet);
  await WidgetsBinding.instance.endOfFrame;
}

void _fitSheet() => bottomSheetControllerGlobal.snapToExtent(0);

// The image in the sheet. The sheet gets its height once the image is decoded, which can take a while.
class _OpenImage extends StatefulWidget {
  const _OpenImage({required this.filePk, required this.child});
  final String filePk;
  final Widget child;

  @override
  State<_OpenImage> createState() => _OpenImageState();
}

class _OpenImageState extends State<_OpenImage> {
  // The keys of the images on the screen.
  static final Set<String> shown = {};

  @override
  void initState() {
    super.initState();
    shown.add(widget.filePk);
  }

  @override
  void dispose() {
    shown.remove(widget.filePk);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => NotificationListener<SizeChangedLayoutNotification>(
        onNotification: (_) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _fitSheet());
          return true;
        },
        child: SizeChangedLayoutNotifier(
          child: ClipRRect(
            borderRadius: BorderRadiusDirectional.circular(getPlatform() == PlatformOS.isIOS ? 10 : 15),
            child: widget.child,
          ),
        ),
      );
}

class NamedFileName {
  const NamedFileName(this.name, this.mimeType);
  final String name;
  final String mimeType;
}

Future<NamedFileName> nameOfFile(String filePk) async {
  var file = await namedFileOf(database, filePk);
  String name = file == null ? filePk : pickedNameOf(nameOf(file.path));
  return NamedFileName(name, file?.mimeType ?? mimeTypeOf(name));
}

bool get _hasOtherApps => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

String get _otherAppLabel => (_hasOtherApps ? "open-with" : "download-file").tr();

const MethodChannel openFileChannel = MethodChannel("me.cvjd.cashcaval/open_file");

// Hands a file to another app. Without one for its type, and outside Android, saves the file for the user.
Future<void> openInOtherApp(BuildContext context, Uint8List bytes, NamedFileName file) async {
  if (_hasOtherApps) {
    try {
      // OpenFile.kt lets other apps read this folder. It holds only the last file.
      Directory folder = Directory("${(await getTemporaryDirectory()).path}/open");
      if (await folder.exists()) await folder.delete(recursive: true);
      await folder.create(recursive: true);
      File copy = File("${folder.path}/${safeFileName(file.name)}");
      await copy.writeAsBytes(bytes);
      if (await openFileChannel.invokeMethod<bool>("open", {"path": copy.path, "mimeType": file.mimeType}) == true) {
        return;
      }
    } catch (e) {
      print("Error opening a file in another app: " + errorForLog(e));
    }
  }
  if (!context.mounted) return;
  await askToSaveFile(
    context,
    fileName: file.name,
    child: TextFont(text: "no-app-opens-file".tr(), fontSize: 15, maxLines: 5),
    onSave: (folder) => saveFile(
      boxContext: context,
      dataStore: bytes,
      dataString: null,
      fileName: file.name,
      successMessage: "file-saved".tr(),
      errorMessage: "error-saving".tr(),
      folder: folder,
    ),
  );
}
