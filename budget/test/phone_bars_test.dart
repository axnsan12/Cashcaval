import 'package:budget/struct/phoneBars.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

// A phone with a 1080 x 2400 screen at 2.5 pixels per dp, and three navigation buttons.
const PhoneBars buttons =
    PhoneBars(width: 1080, height: 2400, top: 100, bottom: 120, pixelRatio: 2.5);
const PhoneBars gestures =
    PhoneBars(width: 1080, height: 2400, top: 100, bottom: 60, pixelRatio: 2.5);
// Android 14 and older: the window ends above the navigation bar.
const PhoneBars windowAbove =
    PhoneBars(width: 1080, height: 2280, top: 100, bottom: 0, pixelRatio: 2.5);

const int back = 0xff261c1a, front = 0xfff0f0f0;
img.Color color(int argb) =>
    img.ColorRgb8((argb >> 16) & 255, (argb >> 8) & 255, argb & 255);

void box(img.Image image, int x1, int y1, int x2, int y2, int argb) =>
    img.fillRect(image, x1: x1, y1: y1, x2: x2 - 1, y2: y2 - 1, color: color(argb));

// An invented screenshot. Between the bars it is white, with a black line at the top and at the bottom.
img.Image screenshot({bool statusBar = true, String navigation = "buttons"}) {
  img.Image image = img.Image(width: 1080, height: 2400);
  img.fill(image, color: color(0xffffffff));
  int end = navigation == "buttons" ? 2280 : 2340;
  if (statusBar) {
    box(image, 0, 0, 1080, 100, back);
    // The clock, two notification icons and the battery.
    box(image, 45, 45, 125, 70, front);
    box(image, 140, 45, 165, 70, front);
    box(image, 185, 45, 210, 70, front);
    box(image, 960, 45, 1015, 70, front);
  }
  box(image, 0, 100, 1080, 110, 0xff000000);
  box(image, 0, end - 10, 1080, end, 0xff000000);
  box(image, 0, end, 1080, 2400, back);
  if (navigation == "buttons") {
    for (int x in [260, 540, 820]) {
      box(image, x - 22, 2318, x + 22, 2362, front);
    }
  } else {
    box(image, 400, 2365, 680, 2375, front);
    if (navigation == "text") box(image, 60, 2350, 900, 2380, 0xffc0c0c0);
  }
  return image;
}

bool isBlack(img.Image image, int y) => image.getPixel(500, y).luminanceNormalized < 0.2;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('cropPhoneBars', () {
    test('cuts both bars off a screenshot and keeps everything between them', () {
      for (var (PhoneBars bars, String navigation, int height) in [
        (buttons, "buttons", 2180),
        (windowAbove, "buttons", 2180),
        (gestures, "gestures", 2240),
      ]) {
        img.Image cut = cropPhoneBars(screenshot(navigation: navigation), bars);
        expect([cut.width, cut.height], [1080, height], reason: navigation);
        expect(isBlack(cut, 0), isTrue);
        expect(isBlack(cut, 11), isFalse);
        expect(isBlack(cut, height - 1), isTrue);
        expect(isBlack(cut, height - 12), isFalse);
      }
    });

    test('recognises a copy that was scaled down', () {
      for (int width in [720, 607]) {
        img.Image copy = img.copyResize(screenshot(),
            width: width, interpolation: img.Interpolation.average);
        img.Image cut = cropPhoneBars(copy, buttons);
        expect(cut.width, width);
        expect(cut.height, closeTo(2180 * width / 1080, 1.5));
      }
    });

    test('leaves pictures that are no screenshot of this phone alone', () {
      img.Image photo = img.Image(width: 1080, height: 1920);
      expect(identical(cropPhoneBars(photo, buttons), photo), isTrue);
      // The screen of a taller phone.
      img.Image taller = img.copyResize(screenshot(), width: 1080, height: 2520);
      expect(identical(cropPhoneBars(taller, buttons), taller), isTrue);
      // A scrolling screenshot.
      img.Image long = img.copyResize(screenshot(), width: 1080, height: 5200);
      expect(identical(cropPhoneBars(long, windowAbove), long), isTrue);
    });

    test('leaves a picture that fills the whole screen alone', () {
      // A receipt on paper: a centred shop name at the top, a total across the bottom.
      img.Image receipt = img.Image(width: 1080, height: 2400);
      img.fill(receipt, color: color(0xfff4f4f4));
      box(receipt, 300, 40, 780, 80, 0xff202020);
      box(receipt, 60, 2320, 300, 2350, 0xff202020);
      box(receipt, 850, 2320, 1040, 2350, 0xff202020);
      for (PhoneBars bars in [buttons, gestures]) {
        expect(identical(cropPhoneBars(receipt, bars), receipt), isTrue);
      }
      // A photo has no plain background.
      img.Image photo = img.Image(width: 1080, height: 2400);
      for (img.Pixel p in photo) {
        p.setRgb((p.x * 7 + p.y * 13) % 256, (p.x * 7 + p.y * 13) % 256, (p.x * 7) % 256);
      }
      expect(identical(cropPhoneBars(photo, buttons), photo), isTrue);
    });

    test('keeps text that shows behind the gesture handle', () {
      img.Image cut = cropPhoneBars(screenshot(navigation: "text"), gestures);
      expect(cut.height, 2300, reason: "only the status bar goes");
    });
  });

  group('cutPhoneBars', () {
    test('changes only the screenshots among the picked files', () async {
      Uint8List shot = img.encodePng(screenshot());
      Uint8List photo = img.encodeJpg(img.Image(width: 900, height: 1200));
      Uint8List pdf = Uint8List.fromList("%PDF-1.7 invented receipt".codeUnits);
      Uint8List broken = Uint8List.fromList([1, 2, 3]);
      List<PickedReceiptFile> files = [
        PickedReceiptFile(name: "Screenshot.png", bytes: shot),
        PickedReceiptFile(name: "IMG_7.jpg", bytes: photo),
        PickedReceiptFile(name: "invoice.pdf", bytes: pdf),
        PickedReceiptFile(name: "broken.jpg", bytes: broken),
      ];
      List<PickedReceiptFile> cut = await cutPhoneBars(files, bars: buttons);
      expect(cut.map((f) => f.name), files.map((f) => f.name));
      img.Image image = img.decodeImage(cut[0].bytes)!;
      expect([image.width, image.height], [1080, 2180]);
      for (int i = 1; i < files.length; i++) {
        expect(identical(cut[i], files[i]), isTrue);
      }
      // The copy for Gemini starts from the cut screenshot.
      expect((await prepareReceiptFiles(cut.sublist(0, 1))).single.height, 1600);
      expect(identical(await cutPhoneBars(files), files), isTrue,
          reason: "this test window has no bars");
    });
  });

  testWidgets('phoneBars reads the window, and is null on its side or without a status bar',
      (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 2.5;
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.viewPadding = const FakeViewPadding(top: 100, bottom: 60);
    PhoneBars bars = phoneBars()!;
    expect([bars.width, bars.height, bars.top, bars.bottom, bars.pixelRatio],
        [1080, 2400, 100, 60, 2.5]);
    tester.view.viewPadding = FakeViewPadding.zero;
    expect(phoneBars(), isNull);
    tester.view.viewPadding = const FakeViewPadding(top: 100);
    tester.view.physicalSize = const Size(2400, 1080);
    expect(phoneBars(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
