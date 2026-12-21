import 'package:budget/struct/gemini/geminiRequest.dart';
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

Future<String?> getPhotoAndUpload({required ImageSource source}) async {
  dynamic result = await openLoadingPopupTryCatch(() async {
    final ImagePicker picker = ImagePicker();
    final XFile? photo = await picker.pickImage(source: source);
    if (photo == null) {
      if (source == ImageSource.camera) throw ("no-photo-taken".tr());
      if (source == ImageSource.gallery) throw ("no-file-selected".tr());
      throw ("error-getting-photo");
    }

    var fileBytes;
    late Stream<List<int>> mediaStream;
    fileBytes = await photo.readAsBytes();
    mediaStream = Stream.value(List<int>.from(fileBytes));

    try {
      return await uploadFileToDrive(
          fileBytes: fileBytes, fileName: photo.name, mediaStream: mediaStream);
    } catch (e) {
      print(
          "Error uploading file, trying again and requesting new permissions " +
              e.toString());
      await signOutGoogle(forgetAccount: false);
      await signInGoogle(drivePermissionsAttachments: true);
      return await uploadFileToDrive(
          fileBytes: fileBytes, fileName: photo.name, mediaStream: mediaStream);
    }
  }, onError: (e) {
    openSnackbar(
      SnackbarMessage(
        title: "error-attaching-file".tr(),
        description: e.toString(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.error_outlined
            : Icons.error_rounded,
      ),
    );
  });
  if (result is String) return result;
  return null;
}

Future<String?> getFileAndUpload() async {
  dynamic result = await openLoadingPopupTryCatch(() async {
    PlatformFile? pickedFile = await FilePicker.pickFile();
    if (pickedFile == null) throw ("no-file-selected".tr());

    Uint8List fileBytes = await pickedFile.readAsBytes();

    late Stream<List<int>> mediaStream;
    mediaStream = Stream.value(fileBytes);

    try {
      return await uploadFileToDrive(
        fileBytes: fileBytes,
        fileName: pickedFile.name,
        mediaStream: mediaStream,
      );
    } catch (e) {
      print(
          "Error uploading file, trying again and requesting new permissions " +
              e.toString());
      await signOutGoogle(forgetAccount: false);
      await signInGoogle(drivePermissionsAttachments: true);
      return await uploadFileToDrive(
        fileBytes: fileBytes,
        fileName: pickedFile.name,
        mediaStream: mediaStream,
      );
    }
  }, onError: (e) {
    openSnackbar(
      SnackbarMessage(
        title: "error-attaching-file".tr(),
        description: e.toString(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.error_outlined
            : Icons.error_rounded,
      ),
    );
  });
  if (result is String) return result;
  return null;
}

// Uploads prepared receipt photos to the user's Drive and returns their links, in order. When the
// first upload is refused, signs in again with Drive access and retries once.
Future<List<String>> uploadReceiptPhotos(List<GeminiAttachment> photos) async {
  List<String> links = [];
  for (GeminiAttachment photo in photos) {
    Future<String?> upload() => uploadFileToDrive(
          fileBytes: photo.bytes,
          fileName: photo.name,
          mediaStream: Stream.value(photo.bytes),
        );
    String? link;
    try {
      link = await upload();
    } catch (e) {
      if (links.isNotEmpty) rethrow;
      await signOutGoogle(forgetAccount: false);
      await signInGoogle(drivePermissionsAttachments: true);
      link = await upload();
    }
    if (link != null) links.add(link);
  }
  return links;
}

// Cashcaval: signs in with Drive access when the user hasn't granted it yet, and returns a Drive client
// for the files Cashcaval creates (the drive.file scope).
Future<drive.DriveApi> driveFileApi() async {
  if (googleUser == null ||
      !googleScopes.contains(drive.DriveApi.driveFileScope)) {
    await signInGoogle(drivePermissionsAttachments: true);
  }

  final authHeaders = await googleAuthHeaders();
  final authenticateClient = GoogleAuthClient(authHeaders);
  return drive.DriveApi(authenticateClient);
}

Future<String?> uploadFileToDrive({
  required Stream<List<int>> mediaStream,
  required Uint8List fileBytes,
  required String fileName,
  // Cashcaval: the chain of folders under My Drive that holds the file, created when missing.
  List<String> folderPath = const [cashcavalDriveFolderName],
}) async {
  final driveApi = await driveFileApi();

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
