import 'dart:io';

import 'package:budget/struct/diagnostics/diagnosticsDelivery.dart';
import 'package:budget/struct/userFolders.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes/fake_user_folders.dart';

// What the app says to UserFolders.kt when it saves a file, and where a diagnostics file goes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  EasyLocalization.logger.enableBuildModes = [];
  final TestDefaultBinaryMessenger messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final Uint8List bytes = Uint8List.fromList([1, 2, 3]);
  const PlatformUserFolders platform = PlatformUserFolders();

  group('the folders of the phone', () {
    const MethodChannel pathProvider = MethodChannel("plugins.flutter.io/path_provider");
    late Directory temporary;
    late List<MethodCall> calls;
    // The file that Android was told to copy.
    List<int>? copied;
    late Future<Object?> Function(MethodCall call) android;

    setUp(() {
      temporary = Directory.systemTemp.createTempSync("cashcaval-user-folders");
      calls = [];
      copied = null;
      android = (_) async => null;
      messenger.setMockMethodCallHandler(pathProvider, (_) async => temporary.path);
      messenger.setMockMethodCallHandler(PlatformUserFolders.channel, (call) async {
        calls.add(call);
        if (call.method == "write") copied = File(call.arguments["path"] as String).readAsBytesSync();
        return android(call);
      });
    });
    tearDown(() {
      messenger.setMockMethodCallHandler(pathProvider, null);
      messenger.setMockMethodCallHandler(PlatformUserFolders.channel, null);
      temporary.deleteSync(recursive: true);
    });

    test('a file for Downloads names no folder', () async {
      android = (_) async => "export.csv";
      expect(await platform.write(UserFolder.downloads, fileName: "export.csv", bytes: bytes),
          "downloads-folder/export.csv");
      expect(calls.single.arguments["folder"], isNull);
      expect(calls.single.arguments["fileName"], "export.csv");
      expect(copied, bytes);
      expect(temporary.listSync(), isEmpty);
    });

    test('a picked folder gets the file, and the answer names the file as Android numbered it', () async {
      android = (_) async => "export (1).csv";
      UserFolder folder = FakeUserFolders.folder("Documents/Bank");
      expect(await platform.write(folder, fileName: "export.csv", bytes: bytes), "Documents/Bank/export (1).csv");
      expect(calls.single.arguments["folder"], folder.uri.toString());
      expect(copied, bytes);
    });

    test('a folder that cannot be written is an error, and nothing stays in the cache', () async {
      android = (_) async => throw PlatformException(code: "folder", message: "Permission denied");
      await expectLater(platform.write(UserFolder.downloads, fileName: "export.csv", bytes: bytes),
          throwsA(isA<PlatformException>()));
      expect(temporary.listSync(), isEmpty);
    });

    test('Downloads counts as out of reach when Android does not answer', () async {
      android = (_) async => throw PlatformException(code: "x");
      expect(await platform.canWriteToDownloads(), isFalse);
      android = (_) async => true;
      expect(await platform.canWriteToDownloads(), isTrue);
    });

    group('picking', () {
      final FilePickerPlatform realPicker = FilePickerPlatform.instance;
      tearDown(() => FilePickerPlatform.instance = realPicker);

      test('returns the folder with the name that Android gives it', () async {
        Uri uri = Uri.parse("content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FBank");
        FilePickerPlatform.instance = _Picker(uri);
        android = (_) async => {"name": "Documents/Bank", "writable": true};
        UserFolder? folder = await platform.pick();
        expect(folder?.name, "Documents/Bank");
        // The grant holds for this exact address.
        expect(folder?.uri.toString(), uri.toString());
        expect(calls.single.arguments["folder"], uri.toString());
      });

      test('refuses a folder that takes no files', () async {
        FilePickerPlatform.instance = _Picker(Uri.parse("content://cloud/tree/shared"));
        android = (_) async => {"name": "Shared", "writable": false};
        await expectLater(platform.pick(), throwsA(isA<FolderNotWritable>().having((e) => e.name, "name", "Shared")));
      });

      test('returns nothing when the user closes the picker', () async {
        FilePickerPlatform.instance = _Picker(null);
        expect(await platform.pick(), isNull);
        expect(calls, isEmpty);
      });
    });
  });

  group('a diagnostics file', () {
    late FakeUserFolders folders;

    setUp(() {
      userFolders = folders = FakeUserFolders();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
    });
    tearDown(() {
      userFolders = const PlatformUserFolders();
      debugDefaultTargetPlatformOverride = null;
    });

    Future<DiagnosticsDeliveryResult> save(UserFolder? folder) =>
        const PlatformDiagnosticsDelivery().saveFile(fileName: "report.ccdg", bytes: bytes, folder: folder);

    test('goes to the chosen folder without a question', () async {
      DiagnosticsDeliveryResult result = await save(FakeUserFolders.folder("Documents"));
      expect(folders.asked, 0);
      expect(result.ok, isTrue);
      expect(result.savedTo, "Documents/report.ccdg");
      expect(folders.files[result.savedTo], bytes);
    });

    test('goes to the folder that the user picks when none was chosen', () async {
      folders.picks.add(FakeUserFolders.folder("Documents"));
      DiagnosticsDeliveryResult result = await save(null);
      expect(folders.asked, 1);
      expect(result.savedTo, "Documents/report.ccdg");
    });

    test('is not saved when the user closes the picker, without an error', () async {
      DiagnosticsDeliveryResult result = await save(null);
      expect(folders.asked, 1);
      expect(result.cancelled, isTrue);
      expect(result.error, isNull);
      expect(folders.files, isEmpty);
    });

    test('that cannot be written is an error', () async {
      folders.broken.add(UserFolder.downloads.name);
      DiagnosticsDeliveryResult result = await save(UserFolder.downloads);
      expect(result.cancelled, isFalse);
      expect(result.error, isNotNull);
    });
  });
}

class _Picker extends FilePickerPlatform {
  _Picker(this.picked);
  final Uri? picked;

  @override
  Future<Uri?> pickDirectory({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async =>
      picked;
}
