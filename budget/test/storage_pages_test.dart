import 'dart:async';
import 'dart:typed_data';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart' show FinanceDatabase;
import 'package:budget/functions.dart';
import 'package:budget/pages/accountsPage.dart';
import 'package:budget/pages/storage/storageFlow.dart';
import 'package:budget/pages/storage/webDavPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_file_storage.dart';
import 'fakes/memory_secret_store.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The storage screens (docs/features/storage.md, ST-01 to ST-04) on a 360 dp wide phone. Data is invented.

const StorageConnection nextcloud = StorageConnection.webDav(
  address: "https://cloud.example.org/remote.php/dav/files/mira",
  user: "mira",
  folder: "Cashcaval",
);

void main() {
  late MemorySecretStore secrets;
  late FakeFileStorage storage;
  late Future<FileStorage> Function(StorageConnection connection, {String? password, bool byUser}) openStorage;
  // For each time that the storage was opened, whether the user had asked for it.
  late List<bool> openedByUser;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadAppFonts();
    openStorage = openFileStorage;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    secretStore = secrets = MemorySecretStore();
    storage = FakeFileStorage();
    openedByUser = [];
    openFileStorage = (_, {password, byUser = false}) async {
      openedByUser.add(byUser);
      return storage;
    };
    storageRefused = false;
    entireAppLoaded = true;
    await loadTestSettings();
    loadStorageConnection();
  });

  tearDown(() async {
    openFileStorage = openStorage;
    googleUser = null;
    await global.sharedPreferences.remove(storageConnectionPreference);
    loadStorageConnection();
  });

  Future<void> open(WidgetTester tester, Widget page, {double textScale = 1}) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      EasyLocalization(
        supportedLocales: const [Locale("en")],
        startLocale: const Locale("en"),
        fallbackLocale: const Locale("en"),
        saveLocale: false,
        path: "unused",
        assetLoader: const EnglishTranslations(),
        child: Builder(
          builder: (context) => MaterialApp(
            navigatorKey: navigatorKey,
            theme: getLightTheme(),
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
              child: Stack(children: [child!, GlobalSnackbar(key: snackbarKey)]),
            ),
            home: page,
          ),
        ),
      ),
    );
    await settle(tester);
  }

  // Expects that no text of the page is cut off.
  void expectWholeTexts(WidgetTester tester) {
    expect(tester.takeException(), isNull);
    for (RenderParagraph text in tester.renderObjectList<RenderParagraph>(
      find.descendant(of: find.byType(TextFont), matching: find.byType(RichText)),
    )) {
      expect(text.didExceedMaxLines, isFalse, reason: text.text.toPlainText());
    }
  }

  Finder field(String name) => find.descendant(
        of: find.byKey(ValueKey("webdav-$name")),
        matching: find.byType(TextFormField),
      );

  Button connectButton(WidgetTester tester) =>
      tester.widget<Button>(find.byWidgetPredicate((widget) => widget is Button && widget.label.startsWith("Connect")));

  Future<void> fill(WidgetTester tester, {String address = "https://cloud.example.org/dav"}) async {
    await tester.enterText(field("address"), address);
    await tester.enterText(field("user"), "mira");
    await tester.enterText(field("password"), "invented-password");
    await tester.pump();
  }

  for (double textScale in [1.0, 1.5]) {
    testWidgets('Data Backup lists the storages at text scale $textScale', (tester) async {
      await open(tester, const AccountsPage(), textScale: textScale);
      expect(find.text("Google Drive"), findsOneWidget);
      expect(find.text("WebDAV"), findsOneWidget);
      expect(find.text("Nextcloud, ownCloud, NAS"), findsOneWidget);
      expect(find.text("Restore"), findsNothing);
      expectWholeTexts(tester);
    });

    testWidgets('Data Backup shows the connected server at text scale $textScale', (tester) async {
      await saveWebDavConnection(nextcloud, "x");
      await open(tester, const AccountsPage(), textScale: textScale);
      expect(find.text("cloud.example.org / Cashcaval"), findsOneWidget);
      expect(find.text("mira"), findsOneWidget);
      for (String button in ["Disconnect", "Backup", "Restore", "Sync", "Backups"]) {
        expect(find.text(button), findsOneWidget, reason: button);
      }
      expect(find.text("Google Drive"), findsNothing);
      expectWholeTexts(tester);
    });

    testWidgets('the form fits with every message at text scale $textScale', (tester) async {
      await open(
        tester,
        WebDavPage(check: (_, _, _, _) async => throw const StorageException(StorageProblem.refused, status: 401)),
        textScale: textScale,
      );
      expect(connectButton(tester).disabled, isTrue);
      await fill(tester, address: "http://192.168.1.20:8080/dav");
      expect(connectButton(tester).disabled, isFalse);
      await tester.tap(find.text("Connect"));
      await settle(tester);
      double top(String text) => tester.getTopLeft(find.textContaining(text)).dy;
      // Each message stands under its field.
      expect(top("No HTTPS"), greaterThan(tester.getBottomLeft(field("address")).dy));
      expect(top("No HTTPS"), lessThan(tester.getTopLeft(field("user")).dy));
      expect(find.text("Username or password refused · 401"), findsOneWidget);
      expect(top("password refused"), greaterThan(tester.getBottomLeft(field("password")).dy));
      expect(top("password refused"), lessThan(tester.getTopLeft(field("folder")).dy));
      expectWholeTexts(tester);
      expect(storageConnection, isNull);

      // An edit takes the message away.
      await tester.enterText(field("password"), "other");
      await tester.pump();
      expect(find.textContaining("password refused"), findsNothing);
    });
  }

  testWidgets('a problem with the address or the folder stands under its field', (tester) async {
    StorageProblem problem = StorageProblem.wrongAddress;
    await open(tester, WebDavPage(check: (_, _, _, _) async => throw StorageException(problem)));
    await fill(tester);
    await tester.tap(find.text("Connect"));
    await settle(tester);
    expect(
      tester.getTopLeft(find.text("No WebDAV at this address")).dy,
      lessThan(tester.getTopLeft(field("user")).dy),
    );
    problem = StorageProblem.readOnly;
    await tester.tap(find.text("Connect"));
    await settle(tester);
    expect(find.text("No WebDAV at this address"), findsNothing);
    expect(
      tester.getTopLeft(find.text("Folder is read-only")).dy,
      greaterThan(tester.getBottomLeft(field("folder")).dy),
    );
  });

  testWidgets('Connect stores the address that the server sent the request on to', (tester) async {
    List<Object> asked = [];
    dynamic result;
    await open(tester, const Scaffold());
    pushRoute(
      navigatorKey.currentContext!,
      WebDavPage(
        check: (address, user, password, folder) async {
          asked = [address.toString(), user, password, folder];
          return (Uri.parse("https://cloud.example.org/remote.php/dav/files/mira"), null);
        },
      ),
    ).then((value) => result = value);
    await settle(tester);
    await fill(tester, address: "cloud.example.org/files/");
    await tester.enterText(field("folder"), "/Apps/Cashcaval/");
    await tester.pump();
    await tester.tap(find.text("Connect"));
    await settle(tester);
    expect(asked, ["https://cloud.example.org/files", "mira", "invented-password", "Apps/Cashcaval"]);
    expect(result, isTrue);
    expect(storageConnection!.address, "https://cloud.example.org/remote.php/dav/files/mira");
    expect(storageConnection!.place, "cloud.example.org / Apps/Cashcaval");
    expect(secrets.values.values, ["invented-password"]);
  });

  testWidgets('Disconnect asks first, and brings the storages back', (tester) async {
    await saveWebDavConnection(nextcloud, "x");
    storage.files["Backups/a.sqlite"] = content;
    await open(tester, const AccountsPage());
    await tester.tap(find.text("Disconnect"));
    await settle(tester);
    expect(find.text("Disconnect WebDAV?"), findsOneWidget);
    await tester.tap(find.text("Cancel"));
    await settle(tester);
    expect(storageConnection, isNotNull);

    await tester.tap(find.text("Disconnect"));
    await settle(tester);
    await tester.tap(find.text("Disconnect").last);
    await settle(tester);
    expect(storageConnection, isNull);
    expect(secrets.values, isEmpty);
    expect(storage.files, hasLength(1));
    expect(find.text("Nextcloud, ownCloud, NAS"), findsOneWidget);
  });

  testWidgets('the Google account of the attachments can be logged out next to WebDAV', (tester) async {
    await saveWebDavConnection(nextcloud, "x");
    appStateSettings["hasSignedIn"] = true;
    appStateSettings["currentUserEmail"] = "mira@example.org";
    await open(tester, const AccountsPage());
    expect(find.text("cloud.example.org / Cashcaval"), findsOneWidget);
    expect(find.text("Attachments · mira@example.org"), findsOneWidget);
    expectWholeTexts(tester);
  });

  testWidgets('the backups of the server are listed, and one can be deleted', (tester) async {
    await saveWebDavConnection(nextcloud, "x");
    storage.files["Backups/cashcaval-2026-12-20-090000-Pixel-v1012.sqlite"] = content;
    storage.files["Backups/cashcaval-2026-12-24-090000-Pixel-v1012-manual.sqlite"] = content;
    await open(tester, const AccountsPage());
    await tester.tap(find.text("Backups"));
    await settle(tester);
    expect(find.text("cloud.example.org / Cashcaval / Backups"), findsOneWidget);
    double top(String text) => tester.getTopLeft(find.textContaining(text)).dy;
    expect(top("2026-12-24"), lessThan(top("2026-12-20")));
    expect(find.textContaining("My Drive"), findsNothing);
    await tester.tap(find.byIcon(Icons.close_rounded).last);
    await settle(tester);
    await tester.tap(find.text("Delete"));
    await settle(tester);
    expect(storage.files.keys.single, contains("2026-12-24"));
    expect(openedByUser, everyElement(isTrue));
    await dismissSnackbars(tester);
  });

  group('a change of the storage', () {
    late _LoggedStorage old;
    late FakeFileStorage next;
    String? passwordOfNext;
    const List<String> names = [
      "Backups/cashcaval-2026-12-24-090000-Pixel-v1016.sqlite",
      "Backups/cashcaval-2026-12-20-090000-Pixel-v1016.sqlite",
    ];

    setUp(() async {
      old = _LoggedStorage();
      next = FakeFileStorage();
      for (String name in names) {
        old.files[name] = content;
      }
      openFileStorage = (connection, {password, byUser = false}) async {
        openedByUser.add(byUser);
        if (connection.place == nextcloud.place) return old;
        passwordOfNext = password;
        return next;
      };
      await saveWebDavConnection(nextcloud, "x");
      global.database = FinanceDatabase(NativeDatabase.memory());
    });

    tearDown(() => global.database.close());

    // Connects a second server in the form, up to the first question.
    Future<void> connectNext(WidgetTester tester, {double textScale = 1}) async {
      await open(tester, const Scaffold(), textScale: textScale);
      pushRoute(
        navigatorKey.currentContext!,
        WebDavPage(current: nextcloud, check: (address, _, _, _) async => (address, null)),
      );
      await settle(tester);
      await fill(tester, address: "https://nas.example.org/dav");
      await tester.tap(find.text("Connect"));
      await settle(tester);
    }

    Future<void> tap(WidgetTester tester, String label) async {
      await tester.tap(find.text(label));
      await settle(tester);
    }

    bool isChanged() => storageConnection!.place == "nas.example.org / Cashcaval";

    for (double textScale in [1.0, 1.5]) {
      testWidgets('starts on Data Backup at text scale $textScale', (tester) async {
        await open(tester, const AccountsPage(), textScale: textScale);
        expect(find.text("Disconnect"), findsOneWidget);
        await tap(tester, "Change Storage");
        expect(find.text("Google Drive"), findsOneWidget);
        expect(find.text("Nextcloud, ownCloud, NAS"), findsOneWidget);
        expectWholeTexts(tester);
        await tap(tester, "Nextcloud, ownCloud, NAS");
        expect(find.byType(WebDavPage), findsOneWidget);
        expect(storageConnection!.place, nextcloud.place);
      });

      testWidgets('copies the backups before the new storage is used at text scale $textScale', (tester) async {
        await connectNext(tester, textScale: textScale);
        // What the other devices wrote to the old storage comes first.
        expect(old.listed, ["Backups", "Sync"]);
        expect(find.text("Copy Backups to WebDAV?"), findsOneWidget);
        expect(find.text("2 backups · 4.0 MB"), findsOneWidget);
        expect(find.text("The originals stay in cloud.example.org / Cashcaval."), findsOneWidget);
        expectWholeTexts(tester);
        expect(isChanged(), isFalse);
        expect(next.files, isEmpty);

        next.waitBeforeWrite = Completer();
        await tester.tap(find.text("Copy"));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text("Copying Backups"), findsOneWidget);
        expect(find.text("0 of 2 · 4.0 MB"), findsOneWidget);
        expectWholeTexts(tester);
        expect(isChanged(), isFalse);

        next.waitBeforeWrite!.complete();
        await settle(tester);
        expect(next.files.keys, names);
        expect(old.files.keys, unorderedEquals(names));
        expect(isChanged(), isTrue);
        expect(passwordOfNext, "invented-password");
        expect(secrets.values.values, ["invented-password"]);
        expect(openedByUser, everyElement(isTrue), reason: "the last sync with the old storage is part of the change");
        expect(find.byType(WebDavPage), findsNothing);
      });

      testWidgets('tells which storage failed, and tries again at text scale $textScale', (tester) async {
        await connectNext(tester, textScale: textScale);
        next.failure = const StorageException(StorageProblem.full, status: 507);
        await tap(tester, "Copy");
        expect(find.text("Backups Not Copied"), findsOneWidget);
        expect(find.text("nas.example.org / Cashcaval"), findsOneWidget);
        expect(find.text("Storage full · 507"), findsOneWidget);
        expectWholeTexts(tester);
        expect(isChanged(), isFalse);
        next.failure = null;
        await tap(tester, "Try Again");
        expect(next.files.keys, names);
        expect(isChanged(), isTrue);
      });
    }

    testWidgets('shows the Google account of the attachments once another storage is used', (tester) async {
      await saveGoogleDriveConnection();
      appStateSettings["hasSignedIn"] = true;
      appStateSettings["currentUserEmail"] = "mira@example.org";
      googleUser = GoogleUser.fromStoredAccount();
      await open(tester, const AccountsPage());
      expect(find.text("Logout"), findsOneWidget);
      expect(find.textContaining("Attachments"), findsNothing);
      await useWebDavStorage(nextcloud, "x");
      await settle(tester);
      expect(find.text("Disconnect"), findsOneWidget);
      expect(find.text("Attachments · mira@example.org"), findsOneWidget);
      await useGoogleDriveStorage();
      await settle(tester);
      expect(find.textContaining("Attachments"), findsNothing);
    });

    testWidgets('leaves the backups where they are when the user says so', (tester) async {
      await connectNext(tester);
      await tap(tester, "Don't Copy");
      expect(isChanged(), isTrue);
      expect(next.files, isEmpty);
      expect(old.files, hasLength(2));
    });

    testWidgets('does not happen when the question is closed or the copy is cancelled', (tester) async {
      await connectNext(tester);
      await tester.tapAt(const Offset(5, 5));
      await settle(tester);
      expect(find.text("Copy Backups to WebDAV?"), findsNothing);
      expect(find.byType(WebDavPage), findsOneWidget);
      expect(isChanged(), isFalse);

      await tap(tester, "Connect");
      next.waitBeforeWrite = Completer();
      await tester.tap(find.text("Copy"));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text("Cancel"));
      next.waitBeforeWrite!.complete();
      await settle(tester);
      expect(find.text("Copying Backups"), findsNothing);
      expect(find.byType(WebDavPage), findsOneWidget);
      expect(isChanged(), isFalse);
      expect(secrets.values.values, ["x"]);
      expect(connectButton(tester).disabled, isFalse);
    });

    testWidgets('goes on without the backups when the old server is gone', (tester) async {
      old.failure = const StorageException(StorageProblem.unreachable);
      await connectNext(tester);
      expect(find.text("Backups Not Copied"), findsOneWidget);
      expect(find.text("cloud.example.org / Cashcaval"), findsOneWidget);
      expect(find.text("Server not reachable"), findsOneWidget);
      expect(isChanged(), isFalse);
      await tap(tester, "Change Without Copying");
      expect(isChanged(), isTrue);
    });

    testWidgets('asks nothing when the new storage has the backups', (tester) async {
      next.files.addAll(old.files);
      await connectNext(tester);
      expect(isChanged(), isTrue);
      expect(find.byType(WebDavPage), findsNothing);
    });

    testWidgets('is none with a new password for the same server', (tester) async {
      await open(tester, WebDavPage(current: nextcloud, check: (address, _, _, _) async => (address, null)));
      await fill(tester, address: nextcloud.address);
      await tap(tester, "Connect");
      expect(old.listed, isEmpty);
      expect(secrets.values.values, ["invented-password"]);
    });
  });

  group('a sync', () {
    // The storage fails before the sync reads the database.
    setUp(() => global.database = FinanceDatabase(NativeDatabase.memory()));
    tearDown(() => global.database.close());

    Future<bool> sync(WidgetTester tester, {bool quiet = false}) async {
      await saveWebDavConnection(nextcloud, "x");
      await open(tester, const Scaffold());
      bool? result;
      syncData(navigatorKey.currentContext!, quiet: quiet).then((value) => result = value);
      await settle(tester);
      if (result == null) {
        // The popup waits for the user.
        expect(find.text("Syncing Failed"), findsOneWidget);
        return false;
      }
      return result!;
    }

    testWidgets('that the user started says that the server is not reachable', (tester) async {
      storage.failure = const StorageException(StorageProblem.unreachable);
      expect(await sync(tester), isFalse);
      expect(tester.widget<CodeBlock>(find.byType(CodeBlock)).text, "Server not reachable");
      expect(storageSignInFailed, isFalse);
      expect(openedByUser, [true]);
      await tester.tap(find.text("OK"));
      await settle(tester);
      expect(storage.closed, isTrue);
    });

    testWidgets('that the app started stays quiet about it', (tester) async {
      storage.failure = const StorageException(StorageProblem.unreachable);
      expect(await sync(tester, quiet: true), isFalse);
      expect(find.text("Syncing Failed"), findsNothing);
      expect(canSyncData, isTrue);
      expect(openedByUser, [false]);
    });

    testWidgets('with a refused password offers to connect again, and asks the server no more', (tester) async {
      storage.failure = const StorageException(StorageProblem.refused, status: 401);
      expect(await sync(tester, quiet: true), isFalse);
      expect(storageSignInFailed, isTrue);
      await tester.tap(find.text("Reconnect"));
      await settle(tester);
      expect(find.byType(WebDavPage), findsOneWidget);
      expect(tester.widget<TextFormField>(field("user")).controller!.text, "mira");
      expect(tester.widget<TextFormField>(field("password")).controller!.text, "");
      int calls = storage.calls;
      expect(await syncData(navigatorKey.currentContext!, quiet: true), isFalse);
      await createBackupInBackground(navigatorKey.currentContext!);
      expect(storage.calls, calls);
    });
  });
}

final Uint8List content = Uint8List(2 * 1024 * 1024);

// Notes the folders that are listed. A sync ends at its first request.
class _LoggedStorage extends FakeFileStorage {
  final List<String> listed = [];

  @override
  Future<StorageListing> list(String folder) {
    listed.add(folder);
    if (folder == "Sync") throw const StorageException(StorageProblem.unreachable);
    return super.list(folder);
  }
}
