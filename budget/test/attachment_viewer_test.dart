import 'dart:typed_data';

import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/photoPixels.dart';
import 'package:budget/struct/platformPhotoDecoder.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The photo that the photo button of an attachment opens. The test engine can't decode AVIF, as Flutter on
// the web can't, so these tests replace the platform decoder.
void main() {
  // Bytes that start like an AVIF photo.
  final Uint8List avif = Uint8List.fromList(
      [0, 0, 0, 32, ..."ftypavif".codeUnits, ...List.filled(20, 0)]);
  late List<Uint8List> decoded;
  late int opened;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() async {
    await loadTestSettings();
    decoded = [];
    opened = 0;
    platformPhotoDecoder = (bytes) async {
      decoded.add(bytes);
      return PhotoPixels(
        width: 40,
        height: 80,
        rgba: Uint8List(40 * 80 * 4)..fillRange(0, 40 * 80 * 4, 200),
      );
    };
  });
  tearDown(() => platformPhotoDecoder = decodePhotoOnPlatform);

  Future<void> show(WidgetTester tester, List<int>? data,
      {required Future<bool> Function() until}) async {
    phoneScreen(tester, width: 360);
    await pumpExternalApp(
      tester,
      Scaffold(
        body: Center(
          child: RenderImageData(
              imageData: data, openLinkOnError: () => opened++),
        ),
      ),
    );
    await settleIo(tester, until: until);
  }

  final Finder message = find.text("Failed to Preview Image");
  bool shows(Finder finder, int width, int height) =>
      finder.evaluate().any((element) {
        RawImage raw = element.widget as RawImage;
        return raw.image?.width == width && raw.image?.height == height;
      });

  testWidgets('an AVIF photo that Flutter cannot decode still shows', (tester) async {
    await show(tester, avif, until: () async => shows(find.byType(RawImage), 40, 80));
    expect(shows(find.byType(RawImage), 40, 80), isTrue);
    expect(message, findsNothing);
    expect(decoded.single, avif);
    expect(tester.getSize(find.byType(RawImage)), const Size(40, 80));
  });

  testWidgets('a photo that no decoder can read offers the link', (tester) async {
    platformPhotoDecoder = (_) async => throw Exception("Invalid image data");
    await show(tester, avif, until: appears(message));
    expect(message, findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.tap(find.text("Open Link"));
    await tester.pump();
    expect(opened, 1);
  });

  testWidgets('a file that is no photo offers the link without the decoder', (tester) async {
    await show(tester, "%PDF-1.7 invented receipt".codeUnits, until: appears(message));
    expect(message, findsOneWidget);
    expect(decoded, isEmpty);
  });

  testWidgets('a JPEG shows without the decoder', (tester) async {
    await show(tester, img.encodeJpg(img.Image(width: 30, height: 60)),
        until: () async => shows(find.byType(RawImage), 30, 60));
    expect(shows(find.byType(RawImage), 30, 60), isTrue);
    expect(message, findsNothing);
    expect(decoded, isEmpty);
  });
}
