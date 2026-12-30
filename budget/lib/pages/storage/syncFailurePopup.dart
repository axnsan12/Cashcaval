import 'package:budget/functions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/sync/syncState.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// What went wrong in the last sync (docs/features/storage.md §5.4). When a step failed and this device sent its changes all
// the same, the app says so once. The sync sheet shows it until a sync comes through, and so it does with an error that
// ended the sync.

// SharedPreferences key of the failure that the user has seen.
const String _shownFailurePreference = "shownSyncFailure";

// Opens the popup for a failure that the last syncs didn't have. Null after a sync without one, so that the same failure
// opens it again when it comes back.
Future<void> tellSyncFailure(SyncFailure? failure) async {
  String? shown = sharedPreferences.getString(_shownFailurePreference);
  if (shown == failure?.key) return;
  if (failure == null) {
    await sharedPreferences.remove(_shownFailurePreference);
    return;
  }
  BuildContext? context = navigatorKey.currentContext;
  if (context == null) return;
  await sharedPreferences.setString(_shownFailurePreference, failure.key);
  await openSyncFailure(liveContext(context), failure);
}

String syncFailureTitle(SyncFailure failure) => (failure.endedSync ? "syncing-failed" : "sync-incomplete").tr();

Future<void> openSyncFailure(BuildContext context, SyncFailure failure) => openPopup(
      context,
      title: syncFailureTitle(failure),
      icon: appStateSettings["outlinedIcons"] ? Icons.sync_problem_outlined : Icons.sync_problem_rounded,
      descriptionWidget: Padding(
        padding: const EdgeInsetsDirectional.only(top: 8, bottom: 12),
        child: Column(
          children: [
            if (!failure.endedSync) ...[
              TextFont(
                text: "sync-incomplete-description".tr(),
                fontSize: 16,
                maxLines: 10,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
            ],
            CodeBlock(text: failure.endedSync ? failure.text : failure.step + "\n" + failure.text),
          ],
        ),
      ),
      onSubmit: () => popRoute(context),
      onSubmitLabel: "ok".tr(),
    );
