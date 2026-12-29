import 'dart:async' show TimeoutException;
import 'dart:io' show SocketException;

import 'package:budget/struct/diagnostics/diagnosticsKey.dart' show diagnosticsEmail;
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageCopy.dart';
import 'package:budget/struct/tidyLabels.dart' show OldNotesUnreadException;
import 'package:budget/widgets/accountAndBackup.dart' show DriveFileAccessMissing, GoogleGrantMissing;
import 'package:easy_localization/easy_localization.dart';
import 'package:googleapis/drive/v3.dart' show DetailedApiRequestError;
import 'package:http/http.dart' show ClientException;

Object _causeOf(Object error) => error is StorageCopyException ? error.cause : error;

bool _hasReason(DetailedApiRequestError error, Set<String> reasons) =>
    error.errors.any((detail) => reasons.contains(detail.reason));

// Whether Google Drive is overloaded, or has had too many requests for now. It answers some of those with 403.
bool isGoogleBusy(Object error) =>
    error is DetailedApiRequestError &&
    (error.status == 429 ||
        (error.status ?? 0) >= 500 ||
        _hasReason(error, const {"rateLimitExceeded", "userRateLimitExceeded"}));

// Whether only a sign-in to Google helps.
bool needsGoogleSignIn(Object error) => switch (_causeOf(error)) {
      DetailedApiRequestError(:var status) => status == 401,
      GoogleGrantMissing() || DriveFileAccessMissing() || "Error signing in" => true,
      _ => false,
    };

StorageProblem _problemOf(DetailedApiRequestError error) => switch (error.status) {
      403 when _hasReason(error, const {"storageQuotaExceeded"}) => StorageProblem.full,
      403 when !isGoogleBusy(error) => StorageProblem.denied,
      404 => StorageProblem.missing,
      _ => StorageProblem.failed,
    };

// Says why something with a storage failed, without what the user can't use, such as the text of Google's answers.
String storageErrorText(Object error) {
  Object cause = _causeOf(error);
  // Says what the sign-in is for.
  if (cause is DriveFileAccessMissing) return cause.toString();
  if (needsGoogleSignIn(cause)) return "sign-in-again".tr();
  return switch (cause) {
    DetailedApiRequestError() => StorageException(_problemOf(cause), status: cause.status).message,
    SocketException() || ClientException() || TimeoutException() => "storage-unreachable".tr(),
    OldNotesUnreadException() => "old-notes-unread".tr(args: [diagnosticsEmail]),
    _ => cause.toString(),
  };
}
