import 'dart:async';
import 'dart:typed_data';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart' show FinanceDatabase;
import 'package:budget/pages/addTransactionPage.dart' show RenderImageData;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/photoPixels.dart';
import 'package:budget/struct/platformPhotoDecoder.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openAttachment.dart';
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/file_storage.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The sheet of an opened photo (docs/features/storage.md §8, ST-17). Data is invented.

void main() {
  // The start of an AVIF file, which only the decoder of the platform reads.
  final Uint8List photo = Uint8List.fromList([0, 0, 0, 28, ..."ftypavif".codeUnits, 1, 2, 3, 4]);
  final String filePk = fileKeyOf(photo);
  late Completer<PhotoPixels> decoded;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await loadTestSettings();
    await loadAppFonts();
    global.database = FinanceDatabase(NativeDatabase.memory());
    await connectTestFiles();
    await addFile(global.database, bytes: photo, path: "2026-12-27-093000receipt.avif");
    decoded = Completer();
    Future<PhotoPixels> Function(Uint8List bytes) decoder = platformPhotoDecoder;
    platformPhotoDecoder = (_) => decoded.future;
    addTearDown(() => platformPhotoDecoder = decoder);
  });
  tearDown(() => global.database.close());

  Future<void> openApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(EasyLocalization(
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
          home: const Scaffold(),
        ),
      ),
    ));
    await settle(tester);
  }

  void openPhoto() => unawaited(openNamedFile(navigatorKey.currentContext!, filePk));

  testWidgets('the sheet grows when the photo takes long to decode', (tester) async {
    await openApp(tester);
    openPhoto();
    await settle(tester);
    await tester.pump(const Duration(seconds: 2));
    double before = tester.getTopLeft(find.text("receipt.avif")).dy;
    decoded.complete(PhotoPixels(rgba: Uint8List(200 * 500 * 4), width: 200, height: 500));
    await settleIo(tester, until: () async => find.byType(RawImage).evaluate().isNotEmpty);
    await settle(tester);
    expect(tester.getTopLeft(find.text("receipt.avif")).dy, lessThan(before - 100));
  });

  testWidgets('a photo that is open already does not open a second time', (tester) async {
    await openApp(tester);
    // Android can hand over a link twice.
    openPhoto();
    openPhoto();
    await settle(tester);
    openPhoto();
    await settle(tester);
    expect(find.byType(RenderImageData, skipOffstage: false), findsOneWidget);
    navigatorKey.currentState!.pop();
    await settle(tester);
    expect(find.byType(RenderImageData, skipOffstage: false), findsNothing);
    openPhoto();
    await settle(tester);
    expect(find.byType(RenderImageData), findsOneWidget);
  });
}
