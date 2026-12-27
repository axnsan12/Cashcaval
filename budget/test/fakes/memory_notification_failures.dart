import 'package:budget/struct/external/notificationFailures.dart';

// Keeps the notifications that the app couldn't read in memory. Fails to write while `failure` is set.
class MemoryNotificationFailuresFile implements NotificationFailuresFile {
  String? json;
  Object? failure;

  @override
  Future<String?> read() async => json;

  @override
  Future<void> write(String text) async => failure == null ? json = text : throw failure!;

  @override
  Future<void> delete() async => json = null;
}
