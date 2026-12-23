import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

// Records the schedule and cancel calls Cashcaval makes, in place of the Android plugin, and keeps what
// is pending after them.
class RecordingNotifications extends AndroidFlutterLocalNotificationsPlugin {
  final List<int> scheduled = [];
  final List<int> cancelled = [];
  final Map<int, String?> bodies = {};
  final Map<int, tz.TZDateTime> times = {};
  final Map<int, PendingNotificationRequest> pending = {};

  // Forgets the recorded calls. What is pending stays.
  void clear() {
    scheduled.clear();
    cancelled.clear();
    bodies.clear();
    times.clear();
  }

  @override
  Future<void> zonedSchedule({
    required int id,
    String? title,
    String? body,
    required tz.TZDateTime scheduledDate,
    String? payload,
    DateTimeComponents? matchDateTimeComponents,
    AndroidNotificationDetails? notificationDetails,
    AndroidScheduleMode scheduleMode = AndroidScheduleMode.exact,
  }) async {
    scheduled.add(id);
    bodies[id] = body;
    times[id] = scheduledDate;
    pending[id] = PendingNotificationRequest(id, title, body, payload);
  }

  @override
  Future<void> cancel({required int id, String? tag}) async {
    cancelled.add(id);
    pending.remove(id);
  }

  @override
  Future<List<PendingNotificationRequest>> pendingNotificationRequests() async =>
      pending.values.toList();
}
