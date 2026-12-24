import 'dart:async';

import 'package:budget/functions.dart';
import 'package:budget/struct/receiptPhotoUpload.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

IconData _icon(IconData outlined, IconData rounded) =>
    appStateSettings["outlinedIcons"] == true ? outlined : rounded;

// The error without the address of the request, which says nothing to the user and fills the popup.
String _errorText(Object error) =>
    error is http.ClientException ? error.message : error.toString();

// Runs `upload` behind a popup with its progress and Cancel. After a failure, a second popup says that the
// transaction is saved without the photo, and offers to try again. Returns whether every photo is
// uploaded.
Future<bool> uploadReceiptPhotosInPopup(
    BuildContext context, ReceiptPhotoUpload upload) async {
  while (true) {
    unawaited(upload.run());
    await openPopup(
      context,
      icon: _icon(Icons.cloud_upload_outlined, Icons.cloud_upload_rounded),
      title: "uploading-receipt-photo".tr(),
      description: "uploading-receipt-photo-description".tr(),
      descriptionWidget: _UploadProgress(upload: upload),
      barrierDismissible: false,
      onCancelLabel: "cancel".tr(),
      onCancel: () {
        // The popup is already closing after the last photo, an error or a first tap.
        if (upload.finished || upload.cancelled) return;
        upload.cancel();
        popRoute(context);
      },
    );
    if (upload.error == null || !context.mounted) return upload.complete;
    bool? again = await openPopup<bool>(
      context,
      icon: _icon(Icons.cloud_off_outlined, Icons.cloud_off_rounded),
      title: "receipt-photo-upload-failed".tr(),
      description: "receipt-photo-upload-failed-description".tr() +
          "\n\n" +
          _errorText(upload.error!),
      barrierDismissible: false,
      onCancelLabel: "skip".tr(),
      onCancel: () => popRoute(context, false),
      onSubmitLabel: "try-again".tr(),
      onSubmit: () => popRoute(context, true),
    );
    if (again != true || !context.mounted) return false;
  }
}

// The progress bar of the popup, with the percentage and which photo is uploading. Closes the popup when
// the upload ends.
class _UploadProgress extends StatefulWidget {
  const _UploadProgress({required this.upload});

  final ReceiptPhotoUpload upload;

  @override
  State<_UploadProgress> createState() => _UploadProgressState();
}

class _UploadProgressState extends State<_UploadProgress> {
  bool closed = false;

  @override
  void initState() {
    super.initState();
    widget.upload.addListener(uploadChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reading the route here runs this again when the popup comes to the front.
    if (ModalRoute.of(context)?.isCurrent == true && widget.upload.finished) {
      WidgetsBinding.instance.addPostFrameCallback((_) => closeWhenFinished());
    }
  }

  @override
  void dispose() {
    widget.upload.removeListener(uploadChanged);
    super.dispose();
  }

  void uploadChanged() {
    if (!mounted) return;
    setState(() {});
    closeWhenFinished();
  }

  // Closes the popup once the upload has ended. While another page covers it, such as Google's question
  // about a longer session on the web, it waits: closing would close that page instead.
  void closeWhenFinished() {
    if (closed || !mounted || !widget.upload.finished) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    closed = true;
    popRoute(context);
  }

  @override
  Widget build(BuildContext context) {
    double? progress = widget.upload.progress;
    int count = widget.upload.count ?? 1;
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 8, start: 10, end: 10),
      child: Column(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: LinearProgressIndicator(
              key: const ValueKey("receipt-upload-progress"),
              value: progress,
              minHeight: 6,
            ),
          ),
          SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextFont(
                  text: count > 1
                      ? "receipt-photo-of".tr(args: [
                          widget.upload.current.toString(),
                          count.toString(),
                        ])
                      : "",
                  fontSize: 14,
                ),
              ),
              TextFont(
                key: const ValueKey("receipt-upload-percent"),
                text: progress == null
                    ? ""
                    : "${(progress * 100).floor()}%",
                fontSize: 14,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
