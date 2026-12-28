import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/notificationSourcePage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/diagnostics/diagnosticsDelivery.dart';
import 'package:budget/struct/diagnostics/diagnosticsEnvelope.dart';
import 'package:budget/struct/external/notificationDiagnosticsBundle.dart';
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostics_envelope_test.dart' show testPrivateKey, testPublicKey;
import 'fakes/memory_notification_failures.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/fake_notification_bridge.dart';
import 'helpers/settle_io.dart' show appears, settleIo;
import 'helpers/widget_harness.dart';

// The log of the phone's notification sources (docs/diagnostics.md): the source page sends it
// encrypted through the confirmation sheet, and shares it as plain JSON. Every notification is
// invented.

const String _code = "Your login code is 448210";

class _Delivery extends DiagnosticsDelivery {
  String? fileName;
  Uint8List? bytes;

  @override
  Future<DiagnosticsDeliveryResult> sendByMail({
    required String fileName,
    required Uint8List bytes,
    required String subject,
    required String body,
  }) => saveFile(fileName: fileName, bytes: bytes);

  @override
  Future<DiagnosticsDeliveryResult> saveFile({required String fileName, required Uint8List bytes}) async {
    this.fileName = fileName;
    this.bytes = bytes;
    return DiagnosticsDeliveryResult(savedTo: "/Downloads/$fileName");
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  test('the bundle holds the log and a report with counts only, and opens with the key', () async {
    Map<String, Object?> log = {
      "generated": "2026-12-04T10:00:00.000",
      "device": "test-device",
      "listener": [
        {"event": "posted", "text": _code},
        {"event": "removed"},
      ],
      "rows": [],
    };
    DiagnosticsBundle bundle = notificationDiagnosticsBundle(
      log,
      environment: const DiagnosticsEnvironment(appVersion: "7.2.0", buildNumber: "70200", platform: "android"),
    );
    expect(bundle.encryptedFileName, startsWith("cashcaval-notifications-"));

    Uint8List encrypted = await bundle.encrypt(recipientPublicKey: await testPublicKey());
    Archive opened = ZipDecoder().decodeBytes(await decryptDiagnostics(encrypted, privateKey: testPrivateKey));
    String text(String name) => utf8.decode(opened.findFile(name)!.content as List<int>);
    expect([for (ArchiveFile f in opened) f.name], ["report.json", "notifications.json"]);
    expect(jsonDecode(text("notifications.json")), log);
    expect(jsonDecode(text("report.json"))["facts"], {"listener": 2, "rows": 0});
    expect(text("report.json"), isNot(contains("448210")));
  });

  testWidgets('the source page sends the log encrypted, only after the confirmation', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    await loadTestSettings({"selectedWalletPk": "card"});
    notificationBridge = FakeBridge();
    notificationFailures = NotificationFailures(file: MemoryNotificationFailuresFile());
    _Delivery delivery = _Delivery();
    diagnosticsDelivery = delivery;
    addTearDown(() => diagnosticsDelivery = const PlatformDiagnosticsDelivery());

    // The drain's log on the phone holds a notification that is no payment.
    Directory folder = Directory.systemTemp.createTempSync("cashcaval-notification-log");
    const MethodChannel paths = MethodChannel("plugins.flutter.io/path_provider");
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(paths, (call) async => folder.path);
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(paths, null);
      folder.deleteSync(recursive: true);
    });
    File("${folder.path}/diagnostics/drain.jsonl")
      ..createSync(recursive: true)
      ..writeAsStringSync("${jsonEncode({"event": "drained", "text": _code})}\n");

    FinanceDatabase db = await openTestDatabase(tester);
    late ExternalSource source;
    await dbRun(tester, () async {
      ExternalAccount account = await db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      source = await db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.notification,
        label: "Notifications",
      );
      await db.externalAccountsDao.updateSource(source.copyWith(
        deviceId: const Value("test-device"),
        config: jsonEncode({"package": "com.northbank.app", "templatePk": "t1", "appLabel": "Northbank"}),
      ));
    });
    await pumpExternalApp(
      tester,
      NotificationSourcePage(externalSourcePk: source.externalSourcePk),
      textScale: 1.3,
    );
    await settle(tester);

    // The plain file is a choice of its own, and says that it isn't encrypted.
    expect(find.text("Share plain JSON"), findsOneWidget);
    expect(find.textContaining("Not encrypted."), findsOneWidget);

    Finder send = find.byKey(const ValueKey("notification-source-send"));
    await tester.ensureVisible(send);
    await tester.tap(send);
    Finder save = find.byKey(const ValueKey("diagnostics-save-file"));
    await settleIo(tester, until: appears(save));
    await settle(tester);
    expect(find.textContaining("such as sign-in codes"), findsOneWidget);
    expect(find.textContaining("or notifications from other apps"), findsOneWidget);
    expect(find.textContaining("the statement's password"), findsNothing);
    expect(find.text("notifications.json"), findsOneWidget);

    await tester.ensureVisible(save);
    await tester.tap(save);
    await settle(tester);
    expect(delivery.bytes, isNull);

    await tester.tap(find.byKey(const ValueKey("diagnostics-understood")));
    await settle(tester);
    await tester.ensureVisible(save);
    await tester.tap(save);
    await settleIo(tester, until: () async => delivery.bytes != null);
    await settle(tester);
    expect(delivery.fileName, endsWith(".ccdg"));
    expect(latin1.decode(delivery.bytes!.sublist(0, 4)), "CCDG");
    expect(latin1.decode(delivery.bytes!), isNot(contains("448210")));
    expect(find.textContaining("Saved to /Downloads/cashcaval-notifications-"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
