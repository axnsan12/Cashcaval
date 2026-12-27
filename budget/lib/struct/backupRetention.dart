// Which cloud backups to keep. Automatic backups are kept in tiers: the newest of each of the last 7
// days, of each of the last 8 ISO weeks and of each of the last 12 months, about 27 files for a year.
// Manual backups are never deleted automatically.

class BackupEntry {
  const BackupEntry({
    required this.id,
    required this.createdAt,
    this.manual = false,
  });
  final String id;
  final DateTime createdAt;
  final bool manual;
}

// Whether the automatic backup of the day is due: the last one is a day old or missing.
bool automaticBackupIsDue(DateTime? last, DateTime now) =>
    last == null || now.difference(last) >= const Duration(days: 1);

const int keptDailyBackups = 7;
const int keptWeeklyBackups = 8;
const int keptMonthlyBackups = 12;

// The local calendar day of `time`, as a UTC date, so differences count whole days across DST changes.
DateTime _dayOf(DateTime time) {
  DateTime local = time.toLocal();
  return DateTime.utc(local.year, local.month, local.day);
}

DateTime _mondayOf(DateTime day) =>
    day.subtract(Duration(days: day.weekday - 1));

int _monthIndex(DateTime day) => day.year * 12 + day.month - 1;

// Returns the ids of the automatic backups to delete. A backup stays when it is the newest in its day,
// week or month bucket while that bucket is within its tier, when it is manual, or when it is less
// than a day old: another device may have just uploaded it.
Set<String> backupsToDelete(List<BackupEntry> backups, DateTime now) {
  DateTime today = _dayOf(now);
  Map<String, BackupEntry> newestByBucket = {};
  void consider(String bucket, BackupEntry backup) {
    BackupEntry? newest = newestByBucket[bucket];
    if (newest == null || backup.createdAt.isAfter(newest.createdAt)) {
      newestByBucket[bucket] = backup;
    }
  }

  List<BackupEntry> automatic = backups
      .where((backup) => !backup.manual)
      .toList();
  for (BackupEntry backup in automatic) {
    DateTime day = _dayOf(backup.createdAt);
    if (today.difference(day).inDays < keptDailyBackups) {
      consider("day ${day.toIso8601String()}", backup);
    }
    DateTime monday = _mondayOf(day);
    if (_mondayOf(today).difference(monday).inDays ~/ 7 < keptWeeklyBackups) {
      consider("week ${monday.toIso8601String()}", backup);
    }
    if (_monthIndex(today) - _monthIndex(day) < keptMonthlyBackups) {
      consider("month ${_monthIndex(day)}", backup);
    }
  }
  Set<String> kept = {
    for (BackupEntry backup in newestByBucket.values) backup.id,
  };
  return {
    for (BackupEntry backup in automatic)
      if (!kept.contains(backup.id) &&
          now.difference(backup.createdAt) >= const Duration(days: 1))
        backup.id,
  };
}

// What the backup status asks of the user.
enum BackupWarning { none, signIn, backUpNow }

// Whether to warn that cloud backups stopped: automatic backups are on and the last successful one is
// more than `after` old. An expired Drive grant asks the user to sign in again.
BackupWarning backupWarning({
  required bool autoBackups,
  required DateTime? lastSuccess,
  required DateTime now,
  bool grantExpired = false,
  Duration after = const Duration(days: 3),
}) {
  if (!autoBackups || lastSuccess == null) return BackupWarning.none;
  if (now.difference(lastSuccess) <= after) return BackupWarning.none;
  return grantExpired ? BackupWarning.signIn : BackupWarning.backUpNow;
}
