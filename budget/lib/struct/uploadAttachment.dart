import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/driveFolders.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'dart:async';
import 'package:image_picker/image_picker.dart';
import 'package:googleapis/drive/v3.dart' as drive;

// Takes a photo with the camera or picks one from the gallery, and uploads it. With compress set, the
// photo is compressed by the settings first.
Future<String?> getPhotoAndUpload(
    {required ImageSource source, required bool compress}) async {
  dynamic result = await openLoadingPopupTryCatch(() async {
    final ImagePicker picker = ImagePicker();
    final XFile? photo = await picker.pickImage(source: source);
    if (photo == null) {
      if (source == ImageSource.camera) throw ("no-photo-taken".tr());
      if (source == ImageSource.gallery) throw ("no-file-selected".tr());
      throw ("error-getting-photo");
    }
    return await _prepareAndUpload(await photo.readAsBytes(),
        name: photo.name, compress: compress);
  }, onError: _showAttachError);
  if (result is String) return result;
  return null;
}

// Picks a file and uploads it. With compress set, a photo is compressed by the settings first; other
// files go up as they are.
Future<String?> getFileAndUpload({required bool compress}) async {
  dynamic result = await openLoadingPopupTryCatch(() async {
    PlatformFile? pickedFile = await FilePicker.pickFile();
    if (pickedFile == null) throw ("no-file-selected".tr());
    return await _prepareAndUpload(await pickedFile.readAsBytes(),
        name: pickedFile.name, compress: compress);
  }, onError: _showAttachError);
  if (result is String) return result;
  return null;
}

void _showAttachError(dynamic e) {
  openSnackbar(
    SnackbarMessage(
      title: "error-attaching-file".tr(),
      description: e.toString(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.error_outlined
          : Icons.error_rounded,
    ),
  );
}

// Uploads a picked file, compressed when asked. When the upload is refused, signs in again with Drive
// access and retries once.
Future<String?> _prepareAndUpload(Uint8List bytes,
    {required String name, required bool compress}) async {
  PreparedAttachment file =
      await prepareAttachment(bytes, name: name, compress: compress);
  Future<String?> upload() => uploadFileToDrive(
        fileBytes: file.bytes,
        fileName: file.name,
        mediaStream: Stream.value(file.bytes),
      );
  try {
    return await upload();
  } catch (e) {
    print("Error uploading file, trying again and requesting new permissions " +
        e.toString());
    await signOutGoogle(forgetAccount: false);
    await signInGoogle(drivePermissionsAttachments: true);
    return await upload();
  }
}

// Thrown by an upload that the user cancelled.
class UploadCancelledException implements Exception {
  const UploadCancelledException();

  @override
  String toString() => "UploadCancelledException";
}

// Lets the user stop an upload that is running.
class UploadCancellation {
  final Completer<void> _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;

  void cancel() {
    if (!isCancelled) _cancelled.complete();
  }

  void throwIfCancelled() {
    if (isCancelled) throw const UploadCancelledException();
  }
}

// Cashcaval: signs in with Drive access when the user hasn't granted it yet, and returns a Drive client
// for the files Cashcaval creates (the drive.file scope). A cancellation closes the client's connections.
Future<drive.DriveApi> driveFileApi({UploadCancellation? cancellation}) async {
  if (googleUser == null ||
      !googleScopes.contains(drive.DriveApi.driveFileScope)) {
    await signInGoogle(drivePermissionsAttachments: true);
  }

  final authHeaders = await googleAuthHeaders();
  cancellation?.throwIfCancelled();
  final authenticateClient = GoogleAuthClient(authHeaders);
  cancellation?.whenCancelled.then((_) => authenticateClient.close());
  return drive.DriveApi(authenticateClient);
}

Future<String?> uploadFileToDrive({
  required Stream<List<int>> mediaStream,
  required Uint8List fileBytes,
  required String fileName,
  // Cashcaval: the chain of folders under My Drive that holds the file, created when missing.
  List<String> folderPath = const [cashcavalDriveFolderName],
  UploadCancellation? cancellation,
}) async {
  final driveApi = await driveFileApi(cancellation: cancellation);

  String folderId =
      await findOrCreateDriveFolderPath(DriveApiFiles(driveApi), folderPath);


  drive.Media media = new drive.Media(mediaStream, fileBytes.length);

  drive.File driveFile = new drive.File();
  String timestamp = DateFormat("yyyy-MM-dd-hhmmss").format(DateTime.now());
  driveFile.name = timestamp + fileName;
  driveFile.modifiedTime = DateTime.now().toUtc();
  driveFile.parents = [folderId];

  drive.File driveFileCreated =
      await driveApi.files.create(driveFile, uploadMedia: media);

  // Only if we want attachments to be publicly available
  // drive.Permission permission = drive.Permission();
  // permission.role = "reader";
  // await driveApi.permissions.create(
  //   permission,
  //   driveFileCreated.id!,
  //   sendNotificationEmail: false,
  // );

  // Retrieve the updated metadata for the file with permissions
  drive.File fileOnDrive = await driveApi.files.get(driveFileCreated.id!,
      $fields: "id, name, webViewLink, permissions") as drive.File;

  return fileOnDrive.webViewLink;
}
