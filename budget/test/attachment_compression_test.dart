import 'dart:typed_data';

import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'helpers/widget_harness.dart';

// Photos for these tests are drawn here: a grey page with a red block in its stored top-left corner
// and a blue block in its stored bottom-right corner.
img.Image drawnPhoto(int width, int height) {
  img.Image photo = img.Image(width: width, height: height);
  img.fill(photo, color: img.ColorRgb8(200, 200, 200));
  int block = (width < height ? width : height) ~/ 5;
  img.fillRect(photo,
      x1: 0, y1: 0, x2: block, y2: block, color: img.ColorRgb8(255, 0, 0));
  img.fillRect(photo,
      x1: width - block,
      y1: height - block,
      x2: width - 1,
      y2: height - 1,
      color: img.ColorRgb8(0, 0, 255));
  return photo;
}

// A JPEG as a phone camera writes it: the orientation in EXIF, and the place it was taken.
Uint8List cameraJpeg(int width, int height, {int orientation = 1}) {
  img.Image photo = drawnPhoto(width, height);
  photo.exif.imageIfd.orientation = orientation;
  photo.exif.gpsIfd.gpsLatitudeRef = "N";
  photo.exif.gpsIfd.gpsLatitude = 46.5;
  photo.exif.gpsIfd.gpsLongitudeRef = "E";
  photo.exif.gpsIfd.gpsLongitude = 23.5;
  return img.encodeJpg(photo, quality: 95);
}

bool isRed(img.Pixel p) => p.r > 180 && p.g < 90 && p.b < 90;
bool isBlue(img.Pixel p) => p.b > 180 && p.r < 90 && p.g < 90;

// An AVIF file starts with an ftyp box whose brand is "avif".
Uint8List fakeAvif(int payload) => Uint8List.fromList([
      0, 0, 0, 0x1c, ...'ftypavif'.codeUnits, ...List.filled(payload, 7)
    ]);

void main() {
  setUp(() async {
    await loadTestSettings();
    avifEncodingAvailable = () async => true;
    avifEncoder = (rgba, width, height) async => fakeAvif(100);
  });

  tearDown(() {
    avifEncodingAvailable = deviceEncodesAvif;
    avifEncoder = encodeAvifWithLibavif;
  });

  group('settings', () {
    test('default to compressing, 1080 px and AVIF', () {
      expect(compressAttachmentsByDefault(), isTrue);
      AttachmentCompression options = AttachmentCompression.fromSettings();
      expect(options.maxSide, 1080);
      expect(options.format, AttachmentFormat.avif);
    });

    test('read the stored values, and fall back on unknown ones', () {
      AttachmentCompression jpeg = AttachmentCompression.fromSettings({
        attachmentCompressMaxSideSetting: 1440,
        attachmentCompressFormatSetting: "jpeg",
      });
      expect(jpeg.maxSide, 1440);
      expect(jpeg.format, AttachmentFormat.jpeg);

      AttachmentCompression broken = AttachmentCompression.fromSettings({
        attachmentCompressMaxSideSetting: "big",
        attachmentCompressFormatSetting: "webp",
      });
      expect(broken.maxSide, 1080);
      expect(broken.format, AttachmentFormat.avif);
    });

    test('the Compress box starts unticked when the setting is off', () async {
      await loadTestSettings({attachmentCompressSetting: false});
      expect(compressAttachmentsByDefault(), isFalse);
    });
  });

  group('scaling', () {
    test('caps the shorter side, keeps the aspect, and drops the EXIF data',
        () {
      ScaledPhoto scaled = scalePhoto(cameraJpeg(1200, 1600),
          maxSide: 600, format: AttachmentFormat.jpeg)!;
      expect((scaled.width, scaled.height), (600, 800));
      expect(scaled.resized, isTrue);
      expect(scaled.hadMetadata, isTrue);

      img.Image decoded = img.decodeJpg(scaled.bytes)!;
      expect((decoded.width, decoded.height), (600, 800));
      expect(decoded.exif.isEmpty, isTrue);
      expect(decoded.exif.gpsIfd.hasGPSLatitude, isFalse);
    });

    test('keeps a long receipt readable: the long side follows the short one',
        () {
      ScaledPhoto scaled = scalePhoto(cameraJpeg(800, 3200),
          maxSide: 600, format: AttachmentFormat.jpeg)!;
      expect((scaled.width, scaled.height), (600, 2400));
    });

    test('turns the photo upright by its EXIF orientation', () {
      // Orientation 6: the camera stored the photo turned left, so it shows turned right by 90°.
      ScaledPhoto scaled = scalePhoto(cameraJpeg(800, 600, orientation: 6),
          maxSide: 300, format: AttachmentFormat.jpeg)!;
      expect((scaled.width, scaled.height), (300, 400));
      img.Image decoded = img.decodeJpg(scaled.bytes)!;
      expect(decoded.exif.imageIfd.hasOrientation, isFalse);
      // The stored top-left corner is now the top-right one, and the bottom-right the bottom-left.
      expect(isRed(decoded.getPixel(decoded.width - 10, 10)), isTrue);
      expect(isBlue(decoded.getPixel(10, decoded.height - 10)), isTrue);
      expect(isRed(decoded.getPixel(10, 10)), isFalse);
    });

    test('leaves a photo below the cap at its size', () {
      ScaledPhoto scaled = scalePhoto(cameraJpeg(500, 400),
          maxSide: 1080, format: AttachmentFormat.jpeg)!;
      expect((scaled.width, scaled.height), (500, 400));
      expect(scaled.resized, isFalse);
    });

    test('gives AVIF the upright RGBA pixels', () {
      ScaledPhoto scaled = scalePhoto(cameraJpeg(1200, 900),
          maxSide: 450, format: AttachmentFormat.avif)!;
      expect((scaled.width, scaled.height), (600, 450));
      expect(scaled.bytes.length, 600 * 450 * 4);
      // The red block, opaque.
      Uint8List corner = scaled.bytes.sublist(0, 4);
      expect(corner[0], greaterThan(240));
      expect(corner[1], lessThan(15));
      expect(corner[2], lessThan(15));
      expect(corner[3], 255);
    });

    test('puts a transparent PNG on white', () {
      img.Image clear = img.Image(width: 40, height: 40, numChannels: 4);
      img.fillRect(clear,
          x1: 20, y1: 0, x2: 39, y2: 39, color: img.ColorRgba8(0, 0, 0, 255));
      ScaledPhoto scaled = scalePhoto(img.encodePng(clear),
          maxSide: 1080, format: AttachmentFormat.avif)!;
      expect(scaled.bytes.sublist(0, 4), [255, 255, 255, 255]);
      int right = (20 * 40 + 30) * 4;
      expect(scaled.bytes.sublist(right, right + 4), [0, 0, 0, 255]);
    });

    test('decodes a large JPEG at a smaller scale that still covers the cap',
        () {
      expect(jpegDecodeScale(4000, 3000, 1080), 2);
      expect(jpegDecodeScale(8000, 6000, 720), 8);
      expect(jpegDecodeScale(2000, 1500, 1080), 1);
      expect(jpegDecodeScale(4320, 2160, 1080), 2);
      expect(jpegDecodeScale(1000, 800, 1080), 1);
    });
  });

  group('prepareAttachment', () {
    test('writes JPEG when the settings ask for it', () async {
      PreparedAttachment file = await prepareAttachment(
        cameraJpeg(1600, 1200),
        name: "IMG_0042.JPG",
        compress: true,
        options: AttachmentCompression(maxSide: 600, format: AttachmentFormat.jpeg),
      );
      expect(file.format, AttachmentFormat.jpeg);
      expect(file.name, "IMG_0042.jpg");
      expect(file.bytes.sublist(0, 2), [0xff, 0xd8]);
      img.Image decoded = img.decodeJpg(file.bytes)!;
      expect((decoded.width, decoded.height), (800, 600));
    });

    test('writes AVIF from the capped pixels', () async {
      List<(int, int, int)> calls = [];
      avifEncoder = (rgba, width, height) async {
        calls.add((rgba.length, width, height));
        return fakeAvif(100);
      };
      PreparedAttachment file = await prepareAttachment(
        cameraJpeg(1200, 1600),
        name: "receipt.jpeg",
        compress: true,
        options: AttachmentCompression(maxSide: 300, format: AttachmentFormat.avif),
      );
      expect(calls, [(300 * 400 * 4, 300, 400)]);
      expect(file.format, AttachmentFormat.avif);
      expect(file.name, "receipt.avif");
      expect(String.fromCharCodes(file.bytes.sublist(4, 12)), "ftypavif");
    });

    test('uses the size and format from settings', () async {
      await loadTestSettings({
        attachmentCompressMaxSideSetting: 720,
        attachmentCompressFormatSetting: "jpeg",
      });
      PreparedAttachment file = await prepareAttachment(cameraJpeg(1440, 960),
          name: "a.jpg", compress: true);
      img.Image decoded = img.decodeJpg(file.bytes)!;
      expect((decoded.width, decoded.height), (1080, 720));
    });

    test('saves JPEG where AVIF can\'t be encoded', () async {
      avifEncodingAvailable = () async => false;
      PreparedAttachment file = await prepareAttachment(cameraJpeg(800, 600),
          name: "a.png", compress: true);
      expect(file.format, AttachmentFormat.jpeg);
      expect(file.name, "a.jpg");
    });

    test('saves JPEG when the AVIF encoder fails', () async {
      avifEncoder = (rgba, width, height) async => throw StateError("no libavif");
      PreparedAttachment file = await prepareAttachment(cameraJpeg(800, 600),
          name: "a.jpg", compress: true);
      expect(file.format, AttachmentFormat.jpeg);
      expect(file.bytes.sublist(0, 2), [0xff, 0xd8]);
      expect(img.decodeJpg(file.bytes)!.exif.isEmpty, isTrue);
    });

    test('passes other files through unchanged', () async {
      Map<String, Uint8List> files = {
        "statement.pdf":
            Uint8List.fromList("%PDF-1.7\ninvented statement".codeUnits),
        "rows.csv": Uint8List.fromList("date,amount\n2026-01-02,-4.20\n".codeUnits),
        "noise.bin": Uint8List.fromList(List.generate(512, (i) => (i * 37) % 256)),
        "anim.gif": img.encodeGif(img.Image(width: 8, height: 8)
          ..addFrame(img.Image(width: 8, height: 8))),
      };
      for (MapEntry<String, Uint8List> entry in files.entries) {
        PreparedAttachment file = await prepareAttachment(entry.value,
            name: entry.key, compress: true);
        expect(file.compressed, isFalse, reason: entry.key);
        expect(file.name, entry.key);
        expect(identical(file.bytes, entry.value), isTrue, reason: entry.key);
      }
    });

    test('leaves a photo as it is when Compress is unticked', () async {
      Uint8List photo = cameraJpeg(1600, 1200);
      PreparedAttachment file =
          await prepareAttachment(photo, name: "a.jpg", compress: false);
      expect(file.compressed, isFalse);
      expect(identical(file.bytes, photo), isTrue);
    });

    test('keeps a small photo without metadata that compression would grow',
        () async {
      img.Image tiny = img.Image(width: 12, height: 12);
      img.fill(tiny, color: img.ColorRgb8(10, 120, 200));
      Uint8List png = img.encodePng(tiny);
      avifEncoder = (rgba, width, height) async => fakeAvif(png.length + 50);
      PreparedAttachment file =
          await prepareAttachment(png, name: "dot.png", compress: true);
      expect(file.compressed, isFalse);
      expect(file.name, "dot.png");
    });

    test('names the file after its new format', () {
      expect(nameWithExtension("IMG_1.HEIC.png", "avif"), "IMG_1.HEIC.avif");
      expect(nameWithExtension("scan", "jpg"), "scan.jpg");
      expect(nameWithExtension(".png", "jpg"), "photo.jpg");
      expect(nameWithExtension("photos\\b.png", "jpg"), "b.jpg");
    });
  });

  group('receipt photos', () {
    PickedReceiptFile picked(String name, Uint8List bytes) =>
        PickedReceiptFile(name: name, bytes: bytes);
    GeminiAttachment sent(String name, Uint8List bytes, String mime) =>
        GeminiAttachment(name: name, mimeType: mime, bytes: bytes);

    test('compressed, photos start again from the picked file; a PDF goes up as it is',
        () async {
      Uint8List photo = cameraJpeg(1600, 1200);
      Uint8List pdf = Uint8List.fromList("%PDF-1.7 invented receipt".codeUnits);
      Uint8List geminiCopy = Uint8List.fromList([1, 2, 3]);
      List<PreparedAttachment> files = await receiptAttachments(
        [
          sent("receipt-1.jpg", geminiCopy, "image/jpeg"),
          sent("receipt-2.pdf", pdf, "application/pdf"),
        ],
        [picked("IMG_7.jpg", photo), picked("e-receipt.pdf", pdf)],
        compress: true,
      );
      expect(files.map((f) => f.name), ["receipt-1.avif", "receipt-2.pdf"]);
      expect(files[0].format, AttachmentFormat.avif);
      expect(identical(files[1].bytes, pdf), isTrue);
    });

    test('unticked, the copies sent to Gemini go up', () async {
      Uint8List geminiCopy = Uint8List.fromList([1, 2, 3]);
      List<PreparedAttachment> files = await receiptAttachments(
        [sent("receipt-1.jpg", geminiCopy, "image/jpeg")],
        [picked("IMG_7.jpg", cameraJpeg(800, 600))],
        compress: false,
      );
      expect(files.single.name, "receipt-1.jpg");
      expect(identical(files.single.bytes, geminiCopy), isTrue);
      expect(files.single.compressed, isFalse);
    });
  });
}
