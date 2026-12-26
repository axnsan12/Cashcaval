import 'package:budget/pages/homePage/homePageOverdueBanner.dart';
import 'package:budget/pages/storage/storageFlow.dart';
import 'package:budget/struct/backupRetention.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Whether Home warns that cloud backups stopped, from the settings that record the last backup.
BackupWarning currentBackupWarning({DateTime? now}) {
  if (storageConnection == null) return BackupWarning.none;
  return backupWarning(
    autoBackups: appStateSettings["autoBackups"] == true,
    lastSuccess: DateTime.tryParse(appStateSettings["lastBackup"] ?? ""),
    now: now ?? DateTime.now(),
    grantExpired: appStateSettings["cloudBackupNeedsSignIn"] == true,
  );
}

// Whether launches cannot reach the Google account or its Drive grant, and wait for the user to sign
// in.
bool googleSignInNeeded() =>
    isGoogleDriveStorage && appStateSettings["googleSignInNeeded"] == true;

String backupBannerText(BackupWarning warning, int days) =>
    warning == BackupWarning.signIn
    ? "cloud-backups-stopped-sign-in".tr(args: [days.toString()])
    : "cloud-backups-stopped-back-up".tr(args: [days.toString()]);

// A bar at the top of Home when Google needs the user to sign in again, or when automatic cloud backups
// have not succeeded for more than three days. Tapping it signs in again, syncs and backs up.
class HomePageBackupBanner extends StatelessWidget {
  const HomePageBackupBanner({super.key});

  @override
  Widget build(BuildContext context) {
    if (googleSignInNeeded()) {
      return HomePageBannerBar(
        text: "google-sign-in-needed".tr(),
        onTap: () => signInAndSync(context, next: () {}),
      );
    }
    BackupWarning warning = currentBackupWarning();
    if (warning == BackupWarning.none) return SizedBox.shrink();
    DateTime last = DateTime.parse(appStateSettings["lastBackup"]);
    int days = DateTime.now().difference(last).inDays;
    return HomePageBannerBar(
      text: backupBannerText(warning, days),
      onTap: () async {
        if (warning == BackupWarning.signIn) {
          if (!isGoogleDriveStorage) return reconnectStorage(context);
          if (!await ensureDriveFileAccess(interactive: true)) return;
        }
        await createBackup(context, deleteOldBackups: true);
      },
    );
  }
}
