import 'dart:convert';
import 'dart:io';

import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_notification_failures.dart';

// The notifications that a template couldn't read (EA-35) stay in a file that Android's backup leaves out. Every
// notification is invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final DateTime now = DateTime(2026, 12, 20, 12);
  late MemoryNotificationFailuresFile file;
  late NotificationFailures failures;
  late SharedPreferences prefs;

  CapturedNotification note(int minute, {DateTime? at}) => CapturedNotification(
        id: "k$minute",
        key: "k$minute",
        package: "com.northbank.app",
        postTime: at ?? DateTime(2026, 12, 19, 10).add(Duration(minutes: minute)),
        title: "Northbank",
        text: "Card ••4821 paid at SHOP $minute",
      );

  String stored(Map<String, List<CapturedNotification>> all) =>
      jsonEncode({for (var e in all.entries) e.key: [for (CapturedNotification n in e.value) n.toMap()]});

  Future<List<String>> idsOf(String source) async => [for (CapturedNotification n in await failures.of(source)) n.id];

  Future<void> startWith(Map<String, List<CapturedNotification>> old) async {
    SharedPreferences.setMockInitialValues({NotificationFailures.oldPreference: stored(old), "clientID": "phone-1"});
    prefs = await SharedPreferences.getInstance();
  }

  setUp(() {
    file = MemoryNotificationFailuresFile();
    failures = NotificationFailures(file: file, clock: () => now);
  });

  test('keeps the newest 50 of each source for 30 days, each once', () async {
    await Future.wait([for (int i = 0; i < 60; i++) failures.add("a", note(i))]);
    await failures.add("a", note(59));
    await failures.add("b", note(1, at: now.subtract(const Duration(days: 31))));
    expect(await idsOf("a"), [for (int i = 59; i >= 10; i--) "k$i"]);
    expect(await idsOf("b"), isEmpty);
    expect((await failures.all()).length, 50);
    await failures.keepWhere((n) => n.id == "k30");
    expect(await idsOf("a"), ["k30"]);
    await failures.keepWhere((n) => false);
    expect(await idsOf("a"), isEmpty);
  });

  test('takes over what an older version kept in the preferences, and leaves nothing there', () async {
    await startWith({
      "a": [note(3), note(2), note(1, at: now.subtract(const Duration(days: 31)))],
      "b": [note(7)],
    });
    // The background job can add one before the app starts for the first time.
    await failures.add("a", note(3));
    await failures.add("a", note(4));
    await failures.moveOutOfPreferences(prefs);
    expect(await idsOf("a"), ["k4", "k3", "k2"]);
    expect(await idsOf("b"), ["k7"]);
    expect((await failures.of("b")).single.text, "Card ••4821 paid at SHOP 7");
    expect(prefs.getKeys(), {"clientID"});
    String json = file.json!;
    await failures.moveOutOfPreferences(prefs);
    expect(file.json, json);
  });

  test('keeps the preferences until the file is written, and a full disk stops nothing', () async {
    await startWith({"a": [note(1)]});
    file.failure = const FileSystemException("No space left on device");
    await failures.moveOutOfPreferences(prefs);
    await failures.add("a", note(2));
    expect(prefs.containsKey(NotificationFailures.oldPreference), isTrue);
    file.failure = null;
    await failures.moveOutOfPreferences(prefs);
    expect(await idsOf("a"), ["k1"]);
    expect(prefs.containsKey(NotificationFailures.oldPreference), isFalse);
  });

  test('a damaged file or preference holds nothing', () async {
    file.json = "{damaged";
    expect(await idsOf("a"), isEmpty);
    SharedPreferences.setMockInitialValues({NotificationFailures.oldPreference: "[1, 2"});
    prefs = await SharedPreferences.getInstance();
    await failures.moveOutOfPreferences(prefs);
    expect(prefs.getKeys(), isEmpty);
    await failures.add("a", note(1));
    expect(await idsOf("a"), ["k1"]);
  });

  test('the file on the device is written, read again and deleted', () async {
    const MethodChannel paths = MethodChannel('plugins.flutter.io/path_provider');
    Directory folder = Directory.systemTemp.createTempSync('cashcaval-failures');
    TestDefaultBinaryMessenger messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (call) async => folder.path);
    addTearDown(() {
      messenger.setMockMethodCallHandler(paths, null);
      folder.deleteSync(recursive: true);
    });
    File onDisk = File("${folder.path}/${NotificationFailuresFile.fileName}");
    await NotificationFailures(clock: () => now).add("a", note(1));
    expect(onDisk.existsSync(), isTrue);
    failures = NotificationFailures(clock: () => now);
    expect(await idsOf("a"), ["k1"]);
    await failures.deleteAll();
    expect(onDisk.existsSync(), isFalse);
    await failures.deleteAll();
    expect(await idsOf("a"), isEmpty);
  });
}
