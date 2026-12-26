import 'dart:async';
import 'dart:io';

import 'package:budget/pages/external/newRowPrompt.dart' show NewRowPromptObserver;
import 'package:budget/pages/sharedFiles/sharedFilesFlow.dart';
import 'package:budget/struct/initializeBiometrics.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/sharedFiles/sharedFile.dart';
import 'package:budget/struct/sharedFiles/sharedFilesBridge.dart' show readShare;
import 'package:budget/struct/sharedFiles/sharedFilesInbox.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/util/onAppResume.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes/fake_shared_files.dart';
import 'helpers/widget_harness.dart';

// When a shared file opens (docs/features/share-target.md §5), and what happens to its copy in the cache
// (§8). Data is invented.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('when a share opens', () {
    late FakeSharedFiles files;
    late List<String> opened;
    late Map<String, Completer<void>> open;
    late int idle;

    setUp(() async {
      await loadTestSettings({"hasOnboarded": true, "requireAuth": false});
      appLifecycleState = AppLifecycleState.resumed;
      files = FakeSharedFiles();
      opened = [];
      open = {};
      idle = 0;
      sharedFilesInbox = SharedFilesInbox(
        bridge: files,
        open: (context, share) {
          String name = share.files.single.name;
          opened.add(name);
          return (open[name] = Completer<void>()).future;
        },
        onIdle: () => idle++,
      );
    });
    tearDown(() => appLifecycleState = AppLifecycleState.resumed);

    Future<void> pumpApp(WidgetTester tester) => tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        navigatorObservers: [NewRowPromptObserver()],
        home: const Scaffold(body: Text("home")),
      ),
    );

    // Lets the inbox look for shares: its timer, and the answers of the bridge.
    Future<void> look(WidgetTester tester) async {
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
    }

    testWidgets('a share that started the app opens once Home shows', (tester) async {
      files.ready = [shareOf("nov.csv")];
      expect(await sharedFilesInbox.startedApp(), isTrue);
      expect(sharedFilesInbox.busy, isTrue);
      await pumpApp(tester);
      await look(tester);
      expect(opened, isEmpty);

      sharedFilesInbox.homeIsReady();
      await look(tester);
      expect(opened, ["nov.csv"]);
      expect(sharedFilesInbox.busy, isTrue);
      open["nov.csv"]!.complete();
      await look(tester);
      expect(sharedFilesInbox.busy, isFalse);
    });

    testWidgets('a start whose files are still being copied waits for them', (tester) async {
      files.copying = 1;
      expect(await sharedFilesInbox.startedApp(), isTrue);
      await pumpApp(tester);
      sharedFilesInbox.homeIsReady();
      await look(tester);
      expect(opened, isEmpty);
      // Questions about new bank rows stay behind the share.
      expect((sharedFilesInbox.busy, idle), (true, 0));

      files.copying = 0;
      files.share(shareOf("nov.csv"));
      await look(tester);
      expect(opened, ["nov.csv"]);
    });

    testWidgets('a start whose files never came lets the questions go on', (tester) async {
      files.copying = 1;
      await sharedFilesInbox.startedApp();
      await pumpApp(tester);
      sharedFilesInbox.homeIsReady();
      await look(tester);
      files.copying = 0;
      sharedFilesInbox.schedule();
      await look(tester);
      expect((sharedFilesInbox.busy, idle), (false, 1));
    });

    testWidgets('a start without a share is an ordinary one', (tester) async {
      expect(await sharedFilesInbox.startedApp(), isFalse);
      await pumpApp(tester);
      sharedFilesInbox.homeIsReady();
      await look(tester);
      expect(opened, isEmpty);
      expect(sharedFilesInbox.busy, isFalse);
    });

    testWidgets('a share waits for the introduction', (tester) async {
      appStateSettings["hasOnboarded"] = false;
      await pumpApp(tester);
      sharedFilesInbox.homeIsReady();
      files.share(shareOf("nov.csv"));
      await look(tester);
      expect(opened, isEmpty);
      expect(files.ready, hasLength(1));

      appStateSettings["hasOnboarded"] = true;
      sharedFilesInbox.homeIsReady();
      await look(tester);
      expect(opened, ["nov.csv"]);
    });

    testWidgets('a share waits behind the app lock', (tester) async {
      appStateSettings["requireAuth"] = true;
      expect(appIsLocked, isTrue);
      await pumpApp(tester);
      sharedFilesInbox.homeIsReady();
      files.share(shareOf("nov.csv"));
      await look(tester);
      expect(opened, isEmpty);

      appStateSettings["requireAuth"] = false;
      sharedFilesInbox.schedule();
      await look(tester);
      expect(opened, ["nov.csv"]);
    });

    testWidgets('a share waits until the app is in front', (tester) async {
      await pumpApp(tester);
      sharedFilesInbox.homeIsReady();
      appLifecycleState = AppLifecycleState.paused;
      files.share(shareOf("nov.csv"));
      await look(tester);
      expect(opened, isEmpty);

      appLifecycleState = AppLifecycleState.resumed;
      sharedFilesInbox.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await look(tester);
      expect(opened, ["nov.csv"]);
    });

    testWidgets('a share waits until a loading popup closes', (tester) async {
      await pumpApp(tester);
      sharedFilesInbox.homeIsReady();
      Completer<void> work = Completer<void>();
      unawaited(openLoadingPopupTryCatch(() => work.future));
      await tester.pump(const Duration(milliseconds: 300));
      expect(loadingPopupInFront(navigatorKey.currentState!), isTrue);
      files.share(shareOf("nov.csv"));
      await look(tester);
      expect(opened, isEmpty);

      work.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await look(tester);
      expect(opened, ["nov.csv"]);
    });

    testWidgets('a share opens over an open page, and a second share over the first', (tester) async {
      await pumpApp(tester);
      sharedFilesInbox.homeIsReady();
      unawaited(
        navigatorKey.currentState!.push(
          MaterialPageRoute(builder: (_) => const Scaffold(body: Text("editing"))),
        ),
      );
      await tester.pumpAndSettle();
      files.share(shareOf("one.csv"));
      await look(tester);
      files.share(shareOf("two.csv"));
      await look(tester);
      expect(opened, ["one.csv", "two.csv"]);
      expect(navigatorKey.currentState!.canPop(), isTrue);

      // What waits for the shares goes on after the last one.
      idle = 0;
      open["two.csv"]!.complete();
      await look(tester);
      expect((sharedFilesInbox.busy, idle), (true, 0));
      open["one.csv"]!.complete();
      await look(tester);
      expect((sharedFilesInbox.busy, idle), (false, 1));
    });

    testWidgets('shares that waited together open one after another', (tester) async {
      files.ready = [shareOf("one.csv"), shareOf("two.csv")];
      await pumpApp(tester);
      sharedFilesInbox.homeIsReady();
      await look(tester);
      expect(opened, ["one.csv"]);
      open["one.csv"]!.complete();
      await look(tester);
      expect(opened, ["one.csv", "two.csv"]);
    });
  });

  group('the copies in the cache', () {
    late Directory cache;
    late List<String> printed;

    setUp(() => cache = Directory.systemTemp.createTempSync("shared-files"));
    tearDown(() => cache.deleteSync(recursive: true));

    // Reads a share as SharedFiles.kt describes it, and records what is printed.
    Future<Share> read(List<Map<String, Object?>> entries, {int unreadable = 0}) {
      printed = [];
      return runZoned(
        () => readShare({
          "files": entries,
          "unreadable": unreadable,
          "tooLarge": 2,
          "left": 3,
        }),
        zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => printed.add(line),
        ),
      );
    }

    test('are deleted once their files are in memory', () async {
      Directory folder = Directory("${cache.path}/one")..createSync();
      File("${folder.path}/0").writeAsStringSync("a;b");
      File("${folder.path}/1").writeAsStringSync("%PDF-1.4");
      Share share = await read([
        {"path": "${folder.path}/0", "name": "nov.csv", "type": "text/csv"},
        {"path": "${folder.path}/1", "name": null, "type": null},
      ], unreadable: 1);
      expect([for (SharedFile f in share.files) (f.name, f.kind)], [
        ("nov.csv", SharedFileKind.table),
        ("shared.pdf", SharedFileKind.pdf),
      ]);
      expect((share.unreadable, share.tooLarge, share.left, share.missing), (1, 2, 3, 6));
      expect(folder.existsSync(), isFalse);
      expect(printed, isEmpty);
    });

    test('that are gone count as unreadable, and the log gets no name or path', () async {
      Share share = await read([
        {"path": "${cache.path}/gone/0", "name": "secret-salary.pdf", "type": "application/pdf"},
      ]);
      expect(share.files, isEmpty);
      expect(share.unreadable, 1);
      expect(printed, isNotEmpty);
      expect(printed.join(), isNot(contains("secret-salary")));
      expect(printed.join(), isNot(contains("gone")));
    });
  });

  test('the manifest offers Cashcaval for the same types with one file and with several', () {
    String manifest = File("android/app/src/main/AndroidManifest.xml").readAsStringSync();
    Set<String> typesOf(String action) {
      String filter = RegExp(
        '<intent-filter>\\s*<action android:name="android.intent.action.$action" />.*?</intent-filter>',
        dotAll: true,
      ).allMatches(manifest).map((m) => m[0]!).singleWhere((f) => f.contains("category.DEFAULT"));
      return {
        for (RegExpMatch m in RegExp('mimeType="([^"]+)"').allMatches(filter)) m[1]!,
      };
    }

    Set<String> one = typesOf("SEND");
    expect(one, typesOf("SEND_MULTIPLE"));
    expect(one, containsAll(["image/*", "application/pdf", "text/csv"]));
    // Cashcaval would otherwise show up whenever the user shares a web address.
    expect(one, isNot(contains("text/plain")));
    expect(one, isNot(contains("*/*")));
  });
}
