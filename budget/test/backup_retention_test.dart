import 'package:budget/struct/backupRetention.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DateTime now = DateTime(2026, 12, 17, 20);

  // One automatic backup a day from each device, at 9:00 and 21:00, for two years.
  List<BackupEntry> dailyBackups({int devices = 2}) => [
    for (int day = 0; day < 730; day++)
      for (int device = 0; device < devices; device++)
        BackupEntry(
          id: "d$device-$day",
          createdAt: DateTime(2026, 12, 17 - day, 9 + 12 * device),
        ),
  ];

  test('daily backups over two years come down to the tiers', () {
    List<BackupEntry> backups = dailyBackups(devices: 1);
    Set<String> deleted = backupsToDelete(backups, now);
    List<BackupEntry> kept = backups
        .where((b) => !deleted.contains(b.id))
        .toList();
    // 7 days, then the weeks and months that reach further back.
    expect(kept.length, inInclusiveRange(24, 27));
    expect(kept.map((b) => b.id), containsAll(["d0-0", "d0-1", "d0-6"]));
    // Nothing older than the monthly tier survives.
    expect(kept.every((b) => now.difference(b.createdAt).inDays < 366), isTrue);
  });

  test('the buckets span devices and keep the newest backup', () {
    Set<String> deleted = backupsToDelete(dailyBackups(), now);
    // Yesterday: the 21:00 backup of the second device stays, the 9:00 one goes.
    expect(deleted, contains("d0-1"));
    expect(deleted, isNot(contains("d1-1")));
  });

  test('manual backups and backups younger than a day are never deleted', () {
    List<BackupEntry> backups = [
      BackupEntry(
        id: "manual-old",
        createdAt: DateTime(2023, 1, 1),
        manual: true,
      ),
      BackupEntry(id: "today-1", createdAt: DateTime(2026, 12, 17, 8)),
      BackupEntry(id: "today-2", createdAt: DateTime(2026, 12, 17, 9)),
      BackupEntry(id: "old", createdAt: DateTime(2023, 1, 1)),
    ];
    expect(backupsToDelete(backups, now), {"old"});
  });

  test(
    'the warning appears only past three days with automatic backups on',
    () {
      DateTime fourDaysAgo = now.subtract(const Duration(days: 4));
      expect(
        backupWarning(autoBackups: true, lastSuccess: fourDaysAgo, now: now),
        BackupWarning.backUpNow,
      );
      expect(
        backupWarning(
          autoBackups: true,
          lastSuccess: fourDaysAgo,
          now: now,
          grantExpired: true,
        ),
        BackupWarning.signIn,
      );
      expect(
        backupWarning(
          autoBackups: true,
          lastSuccess: now.subtract(const Duration(days: 2)),
          now: now,
        ),
        BackupWarning.none,
      );
      expect(
        backupWarning(autoBackups: false, lastSuccess: fourDaysAgo, now: now),
        BackupWarning.none,
      );
      expect(
        backupWarning(autoBackups: true, lastSuccess: null, now: now),
        BackupWarning.none,
      );
    },
  );
}
