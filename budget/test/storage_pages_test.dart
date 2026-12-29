import 'dart:async';
import 'dart:io' show InternetAddress;
import 'dart:typed_data';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/accountsPage.dart';
import 'package:budget/pages/storage/pickFolderPage.dart';
import 'package:budget/pages/storage/storageFlow.dart';
import 'package:budget/pages/storage/copyToStorage.dart';
import 'package:budget/pages/storage/webDavPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/driveFolders.dart' show DriveApiFiles;
import 'package:budget/struct/files/fileReader.dart' show attachmentDriveFiles;
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/knownFiles.dart';
import 'package:budget/struct/files/localFiles.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/googleAuthClient.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/localNetwork.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/storage/webDavStorage.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openAttachment.dart' show fileStatusText;
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart' show GoogleSignInPlatform;
import 'package:googleapis/drive/v3.dart' show DriveApi;
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_drive_files.dart';
import 'fakes/fake_file_storage.dart';
import 'fakes/fake_google_server.dart';
import 'fakes/fake_google_sign_in.dart';
import 'fakes/memory_local_files.dart';
import 'fakes/memory_secret_store.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The storage screens (docs/features/storage.md, ST-01 to ST-04) on a 360 dp wide phone. Data is invented.

const StorageConnection nextcloud = StorageConnection.webDav(
  address: "https://cloud.example.org/remote.php/dav/files/mira",
  user: "mira",
  folder: "Cashcaval",
);

// A server with folders, by their path. It answers when the test lets it, and fails while `failure` is set.
class _FolderServer extends Fake implements WebDavStorage {
  _FolderServer(this.folders);

  @override
  final Uri address = Uri.parse("https://cloud.example.org/remote.php/dav/files/mira");
  final Set<String> folders;
  StorageException? failure;
  Completer<void>? wait;
  bool closed = false;

  @override
  Future<WebDavStorage> find() async => failure == null ? this : throw failure!;

  @override
  Future<List<String>?> foldersIn(String path) async {
    await wait?.future;
    if (failure != null) throw failure!;
    if (path != "" && !folders.contains(path)) return null;
    String start = path == "" ? "" : "$path/";
    return [
      for (String folder in folders)
        if (folder.startsWith(start) && !folder.substring(start.length).contains("/")) folder.substring(start.length),
    ];
  }

  @override
  void close() => closed = true;
}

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
      return storage..closed = false;
    };
    localFiles = MemoryLocalFiles();
    fileUploads.reset();
    resetSync();
    knownFiles.show(const []);
    global.database = FinanceDatabase(NativeDatabase.memory());
    storageRefused = false;
    entireAppLoaded = true;
    await loadTestSettings();
    loadStorageConnection();
  });

  tearDown(() async {
    await global.database.close();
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

  testWidgets('the Next key of the keyboard goes from box to box on Android', (tester) async {
    debugPlatform = PlatformOS.isAndroid;
    addTearDown(() => debugPlatform = null);
    await open(tester, const WebDavPage());
    await tester.tap(field("address"));
    await settle(tester);
    for (String next in ["user", "password", "folder"]) {
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await settle(tester);
      EditableText box = tester.widget(find.descendant(of: field(next), matching: find.byType(EditableText)));
      expect(box.focusNode.hasPrimaryFocus, isTrue, reason: next);
    }
  });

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

  group('the folder picker', () {
    late _FolderServer server;
    setUp(() => server = _FolderServer({"Documents", "Documents/Apps", "Documents/Apps/Old", "Photos"}));

    Finder button = find.byKey(const ValueKey("webdav-pick-folder"));
    String folderText(WidgetTester tester) => tester.widget<TextFormField>(field("folder")).controller!.text;
    String place(WidgetTester tester) => tester.widget<TextFont>(find.byKey(const ValueKey("folder-place"))).text;

    Future<void> openForm(WidgetTester tester, {double textScale = 1}) async {
      await open(tester, WebDavPage(open: (_, _, _) => server), textScale: textScale);
      await fill(tester);
    }

    Future<void> tap(WidgetTester tester, Finder target) async {
      await tester.ensureVisible(target);
      await settle(tester);
      await tester.tap(target);
      await settle(tester);
    }

    for (double textScale in [1.0, 1.5]) {
      testWidgets('opens from the button in the box and fills it in at text scale $textScale', (tester) async {
        await openForm(tester, textScale: textScale);
        // The button is inside the box, at its end and in the middle of its height.
        Rect box = tester.getRect(find.byKey(const ValueKey("webdav-folder")));
        Rect icon = tester.getRect(button);
        expect(box.contains(icon.centerRight - const Offset(1, 0)), isTrue);
        expect(icon.right, greaterThan(box.right - 40));
        expect(icon.center.dy, moreOrLessEquals(box.center.dy, epsilon: 1));

        await tap(tester, button);
        expect(place(tester), "cloud.example.org");
        expect(find.byKey(const ValueKey("parent-folder")), findsNothing);
        expectWholeTexts(tester);
        await tap(tester, find.text("Documents"));
        await tap(tester, find.text("Apps"));
        expect(place(tester), "cloud.example.org / Documents / Apps");
        expectWholeTexts(tester);
        await tap(tester, find.text("Old"));
        expect(find.text("No folders"), findsOneWidget);
        await tap(tester, find.text("Parent Folder"));
        await tap(tester, find.text("Use This Folder"));
        expect(find.byType(PickFolderPage), findsNothing);
        expect(folderText(tester), "Documents/Apps");
        expect(connectButton(tester).disabled, isFalse);
        expect(server.closed, isTrue);
      });
    }

    testWidgets('has no button to tap before the server is known', (tester) async {
      await open(tester, WebDavPage(open: (_, _, _) => server));
      expect(tester.widget<IconButton>(button).onPressed, isNull);
      await fill(tester);
      expect(tester.widget<IconButton>(button).onPressed, isNotNull);
      // It helps with an empty box, too.
      await tester.enterText(field("folder"), "");
      await tester.pump();
      expect(tester.widget<IconButton>(button).onPressed, isNotNull);
    });

    testWidgets('offers a new folder, and none next to one with the name', (tester) async {
      await openForm(tester);
      await tap(tester, button);
      // The files of the user are no folder to use.
      expect(
        tester.widget<SaveBottomButton>(find.widgetWithText(SaveBottomButton, "Use This Folder")).disabled,
        isTrue,
      );
      await tap(tester, find.text("Documents"));
      await tap(tester, find.text("New folder"));
      expect(folderText(tester), "Documents/Cashcaval");
      server.folders.addAll(["cashcaval", "Documents/Cashcaval", "Documents/Cashcaval/Sync"]);
      await tap(tester, button);
      // The picker starts in the folder of the box.
      expect(place(tester), "cloud.example.org / Documents / Cashcaval");
      expect(find.text("New folder"), findsNothing);
      await tap(tester, find.text("Parent Folder"));
      expect(find.text("New folder"), findsNothing);
    });

    testWidgets('starts in the closest folder that exists, and changes nothing when it is closed', (tester) async {
      await openForm(tester);
      await tester.enterText(field("folder"), "Documents/Missing/Deeper");
      await tap(tester, button);
      expect(place(tester), "cloud.example.org / Documents");
      popRoute(navigatorKey.currentContext!);
      await settle(tester);
      expect(folderText(tester), "Documents/Missing/Deeper");
      expect(server.closed, isTrue);
    });

    testWidgets('stays closed when the server refuses, and the reason stands under its field', (tester) async {
      server.failure = const StorageException(StorageProblem.refused, status: 401);
      await openForm(tester);
      await tap(tester, button);
      expect(find.byType(PickFolderPage), findsNothing);
      double top = tester.getTopLeft(find.text("Username or password refused · 401")).dy;
      expect(top, greaterThan(tester.getBottomLeft(field("password")).dy));
      expect(top, lessThan(tester.getTopLeft(field("folder")).dy));
      expect(server.closed, isTrue);
    });

    testWidgets('stays in its folder when another one fails, and shows the way up when one is gone', (tester) async {
      await openForm(tester);
      await tap(tester, button);
      await tap(tester, find.text("Documents"));
      server.failure = const StorageException(StorageProblem.denied, status: 403);
      await tap(tester, find.text("Apps"));
      expect(find.text("No access to the folder · 403"), findsOneWidget);
      expect(place(tester), "cloud.example.org / Documents");
      await dismissSnackbars(tester);
      server.failure = null;
      server.folders.removeWhere((folder) => folder.startsWith("Documents"));
      await tap(tester, find.text("Apps"));
      expect(place(tester), "cloud.example.org");
      expect(find.text("Documents"), findsNothing);
    });

    testWidgets('does not open after the user has left the form', (tester) async {
      server.wait = Completer();
      await open(tester, const Scaffold());
      pushRoute(navigatorKey.currentContext!, WebDavPage(open: (_, _, _) => server));
      await settle(tester);
      await fill(tester);
      await tester.tap(button);
      await tester.pump();
      expect(connectButton(tester).disabled, isTrue);
      popRoute(navigatorKey.currentContext!);
      await settle(tester);
      server.wait!.complete();
      await settle(tester);
      expect(find.byType(PickFolderPage), findsNothing);
      expect(server.closed, isTrue);
      expect(tester.takeException(), isNull);
    });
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

  testWidgets('a Google account without files can be logged out next to WebDAV', (tester) async {
    await saveWebDavConnection(nextcloud, "x");
    appStateSettings["hasSignedIn"] = true;
    appStateSettings["currentUserEmail"] = "mira@example.org";
    await open(tester, const AccountsPage());
    expect(find.text("cloud.example.org / Cashcaval"), findsOneWidget);
    expect(find.text("mira@example.org"), findsOneWidget);
    expectWholeTexts(tester);
    await tester.ensureVisible(find.byKey(const ValueKey("drive-files")));
    await tester.tap(find.byKey(const ValueKey("drive-files")));
    await settle(tester);
    expect(find.text("Logout"), findsOneWidget);
    expect(find.text("Copy to WebDAV"), findsNothing);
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
        if (connection.place == nextcloud.place) return old..closed = false;
        passwordOfNext = password;
        return next..closed = false;
      };
      await saveWebDavConnection(nextcloud, "x");
    });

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
        expect(find.text("Copy to WebDAV?"), findsOneWidget);
        expect(find.text("2 backups · 4.0 MB"), findsOneWidget);
        expect(find.text("The originals stay in cloud.example.org / Cashcaval."), findsOneWidget);
        expectWholeTexts(tester);
        expect(isChanged(), isFalse);
        expect(next.files, isEmpty);

        next.waitBeforeWrite = Completer();
        await tester.tap(find.text("Copy"));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text("Copying"), findsOneWidget);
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
        expect(find.text("Nothing Copied"), findsOneWidget);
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

    testWidgets('shows the Google account below the storage once another one is used', (tester) async {
      await saveGoogleDriveConnection();
      appStateSettings["hasSignedIn"] = true;
      appStateSettings["currentUserEmail"] = "mira@example.org";
      googleUser = GoogleUser.fromStoredAccount();
      await open(tester, const AccountsPage());
      expect(find.text("Logout"), findsOneWidget);
      expect(find.byKey(const ValueKey("drive-files")), findsNothing);
      await useWebDavStorage(nextcloud, "x");
      await settle(tester);
      expect(find.text("Disconnect"), findsOneWidget);
      expect(find.byKey(const ValueKey("drive-files")), findsOneWidget);
      expect(find.text("mira@example.org"), findsOneWidget);
      await useGoogleDriveStorage();
      await settle(tester);
      expect(find.byKey(const ValueKey("drive-files")), findsNothing);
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
      expect(find.text("Copy to WebDAV?"), findsNothing);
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
      expect(find.text("Copying"), findsNothing);
      expect(find.byType(WebDavPage), findsOneWidget);
      expect(isChanged(), isFalse);
      expect(secrets.values.values, ["x"]);
      expect(connectButton(tester).disabled, isFalse);
    });

    testWidgets('goes on without the backups when the old server is gone', (tester) async {
      old.failure = const StorageException(StorageProblem.unreachable);
      await connectNext(tester);
      expect(find.text("Nothing Copied"), findsOneWidget);
      expect(find.text("cloud.example.org / Cashcaval"), findsOneWidget);
      expect(find.text("Server not reachable"), findsOneWidget);
      expect(isChanged(), isFalse);
      await tap(tester, "Change Without Copying");
      expect(isChanged(), isTrue);
    });

    group('takes the files along', () {
      final Uint8List receipt = Uint8List(1024 * 1024);
      const String path = "2026-12-26-093000receipt.jpg";

      Future<NamedFile> row() async => (await namedFileOf(global.database, fileKeyOf(receipt)))!;

      setUp(() async {
        await global.database.into(global.database.namedFiles).insert(NamedFilesCompanion.insert(
              filePk: fileKeyOf(receipt),
              provider: nextcloud.place,
              path: path,
              size: receipt.length,
            ));
        old.files[path] = receipt;
      });

      testWidgets('before the backups, and names the new storage after the change', (tester) async {
        await connectNext(tester);
        expect(find.text("1 file · 2 backups · 5.0 MB"), findsOneWidget);
        expectWholeTexts(tester);
        next.beforeWrite = (_) => expect(isChanged(), isFalse);
        await tap(tester, "Copy");
        expect(next.writes, [path, ...names]);
        expect(isChanged(), isTrue);
        expect((await row()).provider, "nas.example.org / Cashcaval");
      });

      testWidgets('and leaves the rows alone when the user cancels in the middle', (tester) async {
        await connectNext(tester);
        next.waitBeforeWrite = Completer();
        await tester.tap(find.text("Copy"));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(find.text("Cancel"));
        next.waitBeforeWrite!.complete();
        await settle(tester);
        expect(isChanged(), isFalse);
        expect((await row()).provider, nextcloud.place);
      });

      testWidgets('and says how far it came when the storage is full, before going on without the rest', (tester) async {
        await connectNext(tester);
        next.beforeWrite = (written) {
          if (written != path) throw const StorageException(StorageProblem.full, status: 507);
        };
        await tap(tester, "Copy");
        expect(find.text("1 of 3 Copied"), findsOneWidget);
        await tap(tester, "Change Without Copying");
        expect(isChanged(), isTrue);
        expect((await row()).provider, "nas.example.org / Cashcaval");
      });

      testWidgets('and a file that waits goes to the new storage alone', (tester) async {
        Uint8List waits = Uint8List(10);
        await addFile(global.database, bytes: waits, path: "waits.txt");
        old.failure = null;
        await connectNext(tester);
        // The question is open, and nothing uploads to the old storage meanwhile.
        await tester.runAsync(() => fileUploads.run());
        expect(old.files.keys, isNot(contains("waits.txt")));
        await tap(tester, "Copy");
        await settle(tester);
        expect(next.files["waits.txt"], waits);
        expect(old.files.keys, isNot(contains("waits.txt")));
        expect(fileUploads.waiting, isEmpty);
      });
    });

    testWidgets('asks nothing when the new storage has the backups', (tester) async {
      next.files.addAll(old.files);
      await connectNext(tester);
      expect(isChanged(), isTrue);
      expect(find.byType(WebDavPage), findsNothing);
    });

    group('does not happen when the user goes back', () {
      // Goes back while the last sync with the old storage runs, and lets that sync end.
      Future<void> goBackDuringSync(WidgetTester tester, {void Function()? meanwhile}) async {
        old.waitBeforeSync = Completer();
        await connectNext(tester);
        expect(old.listed, contains("Sync"));
        expect(connectButton(tester).disabled, isTrue);
        popRoute(navigatorKey.currentContext!);
        await tester.pump();
        meanwhile?.call();
        old.waitBeforeSync!.complete();
        await settle(tester);
        expect(find.byType(WebDavPage), findsNothing);
        expect(isChanged(), isFalse);
        expect(secrets.values.values, ["x"]);
      }

      testWidgets('during the last sync with the old storage', (tester) async {
        await goBackDuringSync(tester);
        expect(find.text("Copy to WebDAV?"), findsNothing);
        expect(next.files, isEmpty);
        // The next try is a new one.
        await connectNext(tester);
        await tap(tester, "Don't Copy");
        expect(isChanged(), isTrue);
      });

      testWidgets('and there is nothing to copy', (tester) async {
        next.files.addAll(old.files);
        // Another device has copied this file already.
        Uint8List receipt = Uint8List(1024);
        const String path = "2026-12-26-093000receipt.jpg";
        await global.database.into(global.database.namedFiles).insert(NamedFilesCompanion.insert(
              filePk: fileKeyOf(receipt),
              provider: nextcloud.place,
              path: path,
              size: receipt.length,
            ));
        old.files[path] = next.files[path] = receipt;
        await goBackDuringSync(tester);
        expect((await namedFileOf(global.database, fileKeyOf(receipt)))!.provider, nextcloud.place);
      });

      testWidgets('and the old storage fails after that', (tester) async {
        await goBackDuringSync(tester, meanwhile: () {
          openFileStorage = (_, {password, byUser = false}) => throw const StorageException(StorageProblem.unreachable);
        });
        expect(find.text("Nothing Copied"), findsNothing);
      });

      testWidgets('while the app still tries the new server', (tester) async {
        Completer<void> answer = Completer();
        await open(tester, const Scaffold());
        pushRoute(
          navigatorKey.currentContext!,
          WebDavPage(
            check: (address, _, _, _) async {
              await answer.future;
              return (address, null);
            },
          ),
        );
        await settle(tester);
        await fill(tester, address: "https://nas.example.org/dav");
        await tester.tap(find.text("Connect"));
        await tester.pump();
        popRoute(navigatorKey.currentContext!);
        await tester.pump();
        answer.complete();
        await settle(tester);
        expect(old.listed, isEmpty);
        expect(isChanged(), isFalse);
      });
    });

    testWidgets('is none with a new password for the same server', (tester) async {
      await open(tester, WebDavPage(current: nextcloud, check: (address, _, _, _) async => (address, null)));
      await fill(tester, address: nextcloud.address);
      await tap(tester, "Connect");
      expect(old.listed, isEmpty);
      expect(secrets.values.values, ["invented-password"]);
    });
  });

  group('files on Data Backup', () {
    late FakeDriveFiles drive;
    late List<String> scopes;

    setUp(() async {
      drive = FakeDriveFiles();
      scopes = googleScopes;
      attachmentDriveFiles = openDriveFiles = () async => drive;
      await saveWebDavConnection(nextcloud, "x");
    });
    tearDown(() => googleScopes = scopes);

    // Signs in to Google with access to the files.
    void signIn() {
      googleUser = GoogleUser(email: "mira@example.com", displayName: "Mira");
      googleScopes = [...googleBaseScopes, DriveApi.driveFileScope];
      appStateSettings["hasSignedIn"] = true;
      appStateSettings["currentUserEmail"] = "mira@example.com";
    }

    Future<void> addReceipts(int count) async {
      await global.database.into(global.database.wallets).insert(
          WalletsCompanion.insert(walletPk: const Value("card"), name: "Card", order: 0));
      for (int i = 0; i < count; i++) {
        String id = drive.addContent("receipt-$i.jpg", Uint8List.fromList([i, 1, 2]));
        await global.database.into(global.database.transactions).insert(TransactionsCompanion.insert(
            name: "Shop", amount: -1, note: driveLinkOf(id), categoryFk: "0", walletFk: const Value("card")));
      }
    }

    Finder row = find.byKey(const ValueKey("drive-files"));

    for (double textScale in [1.0, 1.5]) {
      testWidgets('count what is still in Google Drive, and copy it at text scale $textScale', (tester) async {
        await addReceipts(3);
        signIn();
        await open(tester, const AccountsPage(), textScale: textScale);
        expect(find.descendant(of: row, matching: find.text("3 files · mira@example.com")), findsOneWidget);
        await tester.ensureVisible(row);
        await settle(tester);
        await tester.tap(row);
        await settle(tester);
        expect(find.text("Logout"), findsOneWidget);
        expectWholeTexts(tester);
        await tester.tap(find.text("Copy to WebDAV"));
        await settle(tester);
        expect(storage.files, hasLength(3));
        expect(storageConnection!.place, nextcloud.place);
        expect(find.text("3 files copied"), findsOneWidget);
        // The account stays, because the user is still signed in.
        expect(find.descendant(of: row, matching: find.text("mira@example.com")), findsOneWidget);
        await dismissSnackbars(tester);
      });

      testWidgets('say how many wait and why at text scale $textScale', (tester) async {
        storage.failure = const StorageException(StorageProblem.unreachable);
        await addFile(global.database, bytes: Uint8List(3), path: "a.txt");
        await addFile(global.database, bytes: Uint8List(4), path: "b.txt");
        await tester.runAsync(() => fileUploads.run());
        await open(tester, const AccountsPage(), textScale: textScale);
        expect(find.text("2 files waiting to upload"), findsOneWidget);
        expect(find.text("Server not reachable"), findsOneWidget);
        expect(row, findsNothing);
        expectWholeTexts(tester);
        storage.failure = null;
        await tester.ensureVisible(find.byKey(const ValueKey("waiting-files")));
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey("waiting-files")));
        await settle(tester);
        expect(storage.files, hasLength(2));
        expect(find.byKey(const ValueKey("waiting-files")), findsNothing);
      });
    }

    testWidgets('lead to the password when the server refuses it', (tester) async {
      storage.failure = const StorageException(StorageProblem.refused, status: 401);
      await addFile(global.database, bytes: Uint8List(3), path: "a.txt");
      await tester.runAsync(() => fileUploads.run());
      await open(tester, const AccountsPage());
      await tester.ensureVisible(find.byKey(const ValueKey("waiting-files")));
      await settle(tester);
      int calls = storage.calls;
      await tester.tap(find.byKey(const ValueKey("waiting-files")));
      await settle(tester);
      expect(find.byType(WebDavPage), findsOneWidget);
      expect(storage.calls, calls, reason: "the refused password isn't sent again");
    });

    for (double textScale in [1.0, 1.5]) {
      testWidgets('ask for the local network when Android blocks it at text scale $textScale', (tester) async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(localNetworkChannel, (_) async => false);
        addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(localNetworkChannel, null));
        var lookUp = lookUpHost;
        lookUpHost = (host) async => [InternetAddress(host)];
        addTearDown(() => lookUpHost = lookUp);
        await saveWebDavConnection(
            const StorageConnection.webDav(address: "https://192.168.1.20/dav", user: "mira", folder: "Cashcaval"), "x");
        storage.failure = const StorageException(StorageProblem.localNetworkDenied);
        String filePk = await addFile(global.database, bytes: Uint8List(3), path: "a.txt");
        await tester.runAsync(() => fileUploads.run());
        await open(tester, const AccountsPage(), textScale: textScale);
        expect(fileStatusText(filePk), "Waiting to upload · No access to the local network");
        expectWholeTexts(tester);
        await tester.ensureVisible(find.byKey(const ValueKey("waiting-files")));
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey("waiting-files")));
        await settle(tester);
        expect(find.text("Local Network Access"), findsOneWidget);
      });
    }

    testWidgets('that the server takes only from the user say so, and go with a sync of the user', (tester) async {
      storage.failure = const StorageException(StorageProblem.needsUser);
      String filePk = await addFile(global.database, bytes: Uint8List(3), path: "a.txt");
      await tester.runAsync(() => fileUploads.run());
      expect(openedByUser, [false]);
      await open(tester, const AccountsPage());
      expect(find.text("Tap to upload"), findsOneWidget);
      expect(fileStatusText(filePk), "Waiting to upload · Start it on Data Backup");
      storage.failure = null;
      appStateSettings["backupSync"] = appStateSettings["autoBackups"] = false;
      await tester.runAsync(() => runAllCloudFunctions(navigatorKey.currentContext!));
      await settle(tester);
      expect(openedByUser, [false, true]);
      expect(storage.files.keys, ["a.txt"]);
      await tester.pump(const Duration(seconds: 3));
    });

    // A file that the user has deleted in Google Drive.
    Future<void> addGoneFile() => global.database.into(global.database.namedFiles).insert(NamedFilesCompanion.insert(
        filePk: fileKeyOf([9]), provider: googleDrivePlace, path: "gone.jpg", size: 1, driveFileId: const Value("gone")));

    testWidgets('are missing from the offer when they are gone from Google Drive, and it says so', (tester) async {
      await saveGoogleDriveConnection();
      await addReceipts(2);
      await addGoneFile();
      signIn();
      // The last sync with Google Drive would ask the real one.
      appStateSettings["backupSync"] = false;
      await open(tester, const Scaffold());
      unawaited(offerToCopy(navigatorKey.currentContext!, to: nextcloud, open: () async => storage));
      await settle(tester);
      expect(find.text("2 files · 0.0 MB"), findsOneWidget);
      expect(find.textContaining("No access to 1 file in Google Drive."), findsOneWidget);
      await tester.tap(find.text("Don't Copy"));
      await settle(tester);
      // The storage changes now, and the answer still counts.
      await saveWebDavConnection(nextcloud, "x");
      offerFilesInDrive(navigatorKey.currentContext!);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(find.text("Copy to WebDAV?"), findsNothing);
    });

    testWidgets('say after a copy which of them Cashcaval could not read', (tester) async {
      await addReceipts(2);
      await addGoneFile();
      signIn();
      await open(tester, const AccountsPage());
      expect(find.descendant(of: row, matching: find.text("3 files · mira@example.com")), findsOneWidget);
      await tester.ensureVisible(row);
      await settle(tester);
      await tester.tap(row);
      await settle(tester);
      await tester.tap(find.text("Copy to WebDAV"));
      await settle(tester);
      expect(find.text("2 files copied"), findsOneWidget);
      expect(find.text("No access to 1 file in Google Drive"), findsOneWidget);
      expect(find.descendant(of: row, matching: find.text("1 file · mira@example.com")), findsOneWidget);
      await dismissSnackbars(tester);
    });

    group('behind a token of Google', () {
      late FakeGoogleSignIn google;
      late FakeGoogleServer server;
      late GoogleSignInPlatform platform;

      setUp(() async {
        platform = GoogleSignInPlatform.instance;
        GoogleSignInPlatform.instance = google = FakeGoogleSignIn()
          ..ticked = {...googleBaseScopes, DriveApi.driveFileScope}
          ..granted = {...googleBaseScopes, DriveApi.driveFileScope};
        await initializeGoogleSignIn();
        server = FakeGoogleServer(drive, token: () => google.token);
        openDriveFiles = () async => DriveApiFiles(DriveApi(await GoogleAuthClient.open(client: server.client)));
      });
      tearDown(() => GoogleSignInPlatform.instance = platform);

      Future<void> startCopy(WidgetTester tester, {double textScale = 1}) async {
        await addReceipts(3);
        signIn();
        await open(tester, const AccountsPage(), textScale: textScale);
        await tester.ensureVisible(row);
        await settle(tester);
        await tester.tap(row);
        await settle(tester);
        await tester.tap(find.text("Copy to WebDAV"));
        await settle(tester);
      }

      testWidgets('are copied to the end when it runs out on the way', (tester) async {
        // After the list and the first file.
        server.before[2] = google.replaceToken;
        await startCopy(tester);
        expect(find.text("3 files copied"), findsOneWidget);
        expect(storage.files, hasLength(3));
        expect((server.refused, google.prompts), (1, 0));
        await dismissSnackbars(tester);
      });

      for (double textScale in [1.0, 1.5]) {
        testWidgets('lead to a sign-in when Google wants the user, and then go on at text scale $textScale', (tester) async {
          server.before[2] = () => google
            ..replaceToken()
            ..granted = {};
          await startCopy(tester, textScale: textScale);
          expect(find.text("Sign in to Google again"), findsOneWidget);
          expect(find.textContaining("DetailedApiRequestError"), findsNothing);
          expect(find.text("Try Again"), findsNothing);
          expectWholeTexts(tester);
          expect(storage.files, hasLength(1));

          await tester.tap(find.text("Sign In"));
          await settle(tester);
          await settle(tester);
          expect(google.prompts, 1);
          expect(storage.files, hasLength(3));
          expect(storage.writes.toSet(), hasLength(storage.writes.length), reason: "no file went twice");
          await dismissSnackbars(tester);
        });
      }
    });

    testWidgets('are offered for a copy once, to a user who changed the storage before', (tester) async {
      await addReceipts(1);
      signIn();
      await open(tester, const Scaffold());
      offerFilesInDrive(navigatorKey.currentContext!);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(find.text("Copy to WebDAV?"), findsOneWidget);
      expect(find.text("1 file · Google Drive"), findsOneWidget);
      await tester.tap(find.text("Not Now"));
      await settle(tester);
      expect(storage.files, isEmpty);
      expect(await offerFilesInDrive(navigatorKey.currentContext!), isFalse);
      expect(find.text("Copy to WebDAV?"), findsNothing);
    });

    testWidgets('are not offered without any, or with Google Drive as the storage', (tester) async {
      await open(tester, const Scaffold());
      expect(await offerFilesInDrive(navigatorKey.currentContext!), isFalse);
      await addReceipts(1);
      await saveGoogleDriveConnection();
      signIn();
      expect(await offerFilesInDrive(navigatorKey.currentContext!), isFalse);
    });
  });

  group('a sync', () {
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
      expect(global.sharedPreferences.getInt("storageRefusedAt"), isNull);
    });

    testWidgets('with a refused password offers to connect again, and asks the server no more', (tester) async {
      storage.failure = const StorageException(StorageProblem.refused, status: 401);
      expect(await sync(tester, quiet: true), isFalse);
      expect(storageSignInFailed, isTrue);
      expect(global.sharedPreferences.getInt("storageRefusedAt"), isNotNull, reason: "the hourly job waits, too");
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
  // Holds back every sync until it completes.
  Completer<void>? waitBeforeSync;

  @override
  Future<StorageListing> list(String folder) async {
    listed.add(folder);
    if (folder == "Sync") {
      await waitBeforeSync?.future;
      throw const StorageException(StorageProblem.unreachable);
    }
    return super.list(folder);
  }
}
