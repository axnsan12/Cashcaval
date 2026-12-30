import 'dart:convert';
import 'dart:io' show Directory, File, Platform;

import 'package:budget/struct/diagnostics/diagnosticsKey.dart';
import 'package:budget/struct/userFolders.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:universal_html/html.dart' show AnchorElement;
import 'package:url_launcher/url_launcher.dart';

// How an encrypted bundle leaves the app (docs/diagnostics.md): in an email to the developers, or as
// a saved file the user sends another way. Both start from a button the user pressed.

const MethodChannel _diagnosticsChannel = MethodChannel(
  "me.cvjd.cashcaval/diagnostics",
);

// `savedTo` for a file that went to the browser's downloads, and for one handed to the share sheet.
// The sheet words them; a file saved on disk has its path instead.
const String diagnosticsSavedInBrowser = "browser";
const String diagnosticsSavedShared = "share";

// What happened to a delivery.
class DiagnosticsDeliveryResult {
  const DiagnosticsDeliveryResult({
    this.mailOpened = false,
    this.attached = false,
    this.savedTo,
    this.error,
  }) : cancelled = false;

  // The user closed the folder picker, and nothing was sent or saved.
  const DiagnosticsDeliveryResult.cancelled()
    : mailOpened = false,
      attached = false,
      savedTo = null,
      error = null,
      cancelled = true;

  // The system took the draft to the developers: Android opened an email app or its list of them, or the
  // mailto: link opened. The app can't tell which email app has the draft, or whether the user sends it.
  final bool mailOpened;
  // The draft holds the file. False when the user has to attach `savedTo` themselves.
  final bool attached;
  // Where the file was saved, as a path or a place's name. Null when no file was saved.
  final String? savedTo;
  final String? error;
  final bool cancelled;

  bool get ok => error == null && (mailOpened || savedTo != null);
}

abstract class DiagnosticsDelivery {
  const DiagnosticsDelivery();

  // Whether the draft of `sendByMail` holds the file on this platform.
  bool get attachesToMail =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  // Starts an email to `diagnosticsEmail`. On Android the draft holds the file, and the user picks the
  // app when there are several email apps. Elsewhere a mailto: link cannot carry an attachment, so the
  // file is saved and the result says where.
  Future<DiagnosticsDeliveryResult> sendByMail({
    required String fileName,
    required Uint8List bytes,
    required String subject,
    required String body,
  });

  // Saves the file for the user: to `folder` on Android, or to one that the user picks when it is null, to the
  // Downloads folder on desktop, as a download in the browser, or through the share sheet on iOS.
  Future<DiagnosticsDeliveryResult> saveFile({
    required String fileName,
    required Uint8List bytes,
    required UserFolder? folder,
  });
}

// Returns a mailto: link to the developers. The body is plain text without any statement data.
Uri diagnosticsMailtoUri({required String subject, required String body}) =>
    Uri(
      scheme: "mailto",
      path: diagnosticsEmail,
      query: [
        "subject=${Uri.encodeComponent(subject)}",
        "body=${Uri.encodeComponent(body)}",
      ].join("&"),
    );

class PlatformDiagnosticsDelivery extends DiagnosticsDelivery {
  const PlatformDiagnosticsDelivery();

  bool get _ios => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  @override
  Future<DiagnosticsDeliveryResult> sendByMail({
    required String fileName,
    required Uint8List bytes,
    required String subject,
    required String body,
  }) async {
    if (attachesToMail) {
      try {
        Directory directory = Directory(
          "${(await getTemporaryDirectory()).path}${Platform.pathSeparator}diagnostics",
        );
        await directory.create(recursive: true);
        File file = File("${directory.path}${Platform.pathSeparator}$fileName");
        await file.writeAsBytes(bytes, flush: true);
        bool opened =
            await _diagnosticsChannel.invokeMethod<bool>("sendMail", {
              "path": file.path,
              "email": diagnosticsEmail,
              "subject": subject,
              "body": body,
            }) ??
            false;
        return DiagnosticsDeliveryResult(mailOpened: opened, attached: opened);
      } catch (e) {
        return DiagnosticsDeliveryResult(error: e.runtimeType.toString());
      }
    }
    // A mailto: link can't carry a file: save it first so the user can attach it.
    DiagnosticsDeliveryResult saved = await saveFile(
      fileName: fileName,
      bytes: bytes,
      folder: null,
    );
    if (!saved.ok) return saved;
    bool opened = false;
    try {
      opened = await launchUrl(
        diagnosticsMailtoUri(subject: subject, body: body),
      );
    } catch (_) {}
    return DiagnosticsDeliveryResult(
      mailOpened: opened,
      savedTo: saved.savedTo,
    );
  }

  @override
  Future<DiagnosticsDeliveryResult> saveFile({
    required String fileName,
    required Uint8List bytes,
    required UserFolder? folder,
  }) async {
    try {
      if (kIsWeb) {
        AnchorElement(
            href: "data:application/octet-stream;base64,${base64Encode(bytes)}",
          )
          ..download = fileName
          ..style.display = "none"
          ..click();
        return const DiagnosticsDeliveryResult(
          savedTo: diagnosticsSavedInBrowser,
        );
      }
      if (_ios) {
        ShareResult result = await SharePlus.instance.share(
          ShareParams(
            files: [XFile.fromData(bytes, name: fileName)],
            fileNameOverrides: [fileName],
          ),
        );
        return result.status == ShareResultStatus.success
            ? const DiagnosticsDeliveryResult(savedTo: diagnosticsSavedShared)
            : const DiagnosticsDeliveryResult(error: "share");
      }
      if (savesToFolder) {
        UserFolder? target = folder ?? await userFolders.pick();
        if (target == null) return const DiagnosticsDeliveryResult.cancelled();
        return DiagnosticsDeliveryResult(
          savedTo: await userFolders.write(target, fileName: fileName, bytes: bytes),
        );
      }
      Directory downloads = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
      File file = File("${downloads.path}${Platform.pathSeparator}$fileName");
      await file.writeAsBytes(bytes, flush: true);
      return DiagnosticsDeliveryResult(savedTo: file.path);
    } catch (e) {
      return DiagnosticsDeliveryResult(error: e.runtimeType.toString());
    }
  }
}

// The delivery the app uses. Tests replace it with a fake.
DiagnosticsDelivery diagnosticsDelivery = const PlatformDiagnosticsDelivery();
