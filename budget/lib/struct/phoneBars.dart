import 'dart:math';
import 'dart:ui' show FlutterView;

import 'package:budget/struct/receiptPhotos.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:image/image.dart' as img;

// Cuts this phone's status bar and navigation bar off a screenshot, so that its clock isn't read as the
// time of a purchase and its notification icons aren't sent anywhere.

// The app's window and the bars around it, in physical pixels.
class PhoneBars {
  const PhoneBars({
    required this.width,
    required this.height,
    required this.top,
    required this.bottom,
    required this.pixelRatio,
  });

  final double width;
  final double height;
  // The height of the status bar.
  final double top;
  // The height of the navigation bar. Zero when the window ends above it, as on Android 14 and older.
  final double bottom;
  // Physical pixels per dp.
  final double pixelRatio;
}

// The tallest navigation bar, in dp.
const double _maxNavigationBar = 56;
// A navigation bar up to this height, in dp, holds the gesture handle instead of buttons.
const double _maxGestureBar = 32;

// Returns the bars of this phone. Returns null where a screenshot can't be recognised by them: in a
// browser, on a desktop, and while the phone is turned on its side.
PhoneBars? phoneBars([FlutterView? view]) {
  if (kIsWeb ||
      (defaultTargetPlatform != TargetPlatform.android &&
          defaultTargetPlatform != TargetPlatform.iOS)) {
    return null;
  }
  view ??= WidgetsBinding.instance.platformDispatcher.implicitView;
  if (view == null) return null;
  if (view.physicalSize.width >= view.physicalSize.height) return null;
  if (view.viewPadding.top <= 0) return null;
  return PhoneBars(
    width: view.physicalSize.width,
    height: view.physicalSize.height,
    top: view.viewPadding.top,
    bottom: view.viewPadding.bottom,
    pixelRatio: view.devicePixelRatio,
  );
}

// Returns the height of the navigation bar in a screenshot of this size, in the phone's pixels. Returns
// null when an image of this size can't be a screenshot of this phone. The image can be a scaled copy, so
// its proportions are compared rather than its size.
double? _navigationBarFor(int width, int height, PhoneBars bars) {
  double scale = width / bars.width;
  double below = height / scale - bars.height;
  // Scaling rounds the size to whole pixels.
  if (below.abs() <= 1.5 / min(scale, 1)) return bars.bottom;
  // The window ends above the navigation bar, and the screenshot shows the bar too.
  bool barBelow = bars.bottom == 0 &&
      below > 0 &&
      below <= _maxNavigationBar * bars.pixelRatio;
  return barBelow ? below : null;
}

// Returns `image` without the bars, or `image` itself when it isn't a screenshot of this phone. Each bar
// goes only when its strip looks like one: a picture shown on the whole screen has the same proportions
// and no bars.
img.Image cropPhoneBars(img.Image image, PhoneBars bars) {
  double? bottom = _navigationBarFor(image.width, image.height, bars);
  if (bottom == null) return image;
  double scale = image.width / bars.width;
  int top = (bars.top * scale).round();
  int end = image.height - (bottom * scale).round();
  if (!_isStatusBar(image, top)) top = 0;
  if (!_isNavigationBar(image, end,
      gestures: bottom <= _maxGestureBar * bars.pixelRatio)) {
    end = image.height;
  }
  if (top == 0 && end == image.height) return image;
  return img.copyCrop(image, x: 0, y: top, width: image.width, height: end - top);
}

// A status bar has the clock on one side, the battery on the other, and nothing in the middle.
bool _isStatusBar(img.Image image, int end) {
  _Strip? strip = _Strip.of(image, 0, end);
  return strip != null &&
      strip.hasInk(0, 0.35) &&
      strip.hasInk(0.65, 1) &&
      !strip.hasInk(0.45, 0.55);
}

// A navigation bar has up to three buttons, or the gesture handle in the middle. Text that shows behind
// the handle reaches further to the sides, and it stays in the picture.
bool _isNavigationBar(img.Image image, int start, {required bool gestures}) {
  _Strip? strip = _Strip.of(image, start, image.height);
  if (strip == null) return false;
  if (gestures) return !strip.hasInk(0, 0.3) && !strip.hasInk(0.7, 1);
  return !strip.hasInk(0, 0.1) &&
      !strip.hasInk(0.36, 0.42) &&
      !strip.hasInk(0.58, 0.64) &&
      !strip.hasInk(0.9, 1);
}

// Rows of an image on a plain background, as the columns that have something drawn on them.
class _Strip {
  _Strip._(this._ink);

  final List<bool> _ink;

  // How far a pixel's brightness must be from the background's to count as drawn.
  static const double _contrast = 0.15;

  // Returns the strip between two rows, or null when it is empty or has no plain background.
  static _Strip? of(img.Image image, int start, int end) {
    if (end <= start) return null;
    List<double> values = [
      for (int y = start; y < end; y++)
        for (int x = 0; x < image.width; x++)
          image.getPixel(x, y).luminanceNormalized.toDouble(),
    ];
    double background = (values.toList()..sort())[values.length ~/ 2];
    List<bool> ink = List.filled(image.width, false);
    int drawn = 0;
    for (int i = 0; i < values.length; i++) {
      if ((values[i] - background).abs() <= _contrast) continue;
      ink[i % image.width] = true;
      drawn++;
    }
    return drawn > values.length / 4 ? null : _Strip._(ink);
  }

  // Whether something is drawn between two positions, given as shares of the width.
  bool hasInk(double from, double to) => _ink
      .sublist((from * _ink.length).floor(), (to * _ink.length).ceil())
      .contains(true);
}

// Returns the screenshot in `bytes` without the bars, as a JPEG, or null when there is nothing to cut.
Uint8List? _withoutBars((Uint8List bytes, PhoneBars bars) args) {
  var (Uint8List bytes, PhoneBars bars) = args;
  try {
    // The size is at the start of the file, so a photo with other proportions isn't decoded.
    img.Decoder? decoder = img.findDecoderForData(bytes);
    img.DecodeInfo? info = decoder?.startDecode(bytes);
    if (info == null || _navigationBarFor(info.width, info.height, bars) == null) {
      return null;
    }
    img.Image? image = decoder!.decode(bytes);
    if (image == null) return null;
    img.Image cropped = cropPhoneBars(image, bars);
    return identical(cropped, image) ? null : img.encodeJpg(cropped, quality: 95);
  } catch (e) {
    // The step that prepares the photos reports a file that can't be read.
    return null;
  }
}

// Returns `files` with the bars cut off each screenshot of this phone. Other files stay as they are.
Future<List<PickedReceiptFile>> cutPhoneBars(List<PickedReceiptFile> files,
    {PhoneBars? bars}) async {
  bars ??= phoneBars();
  if (bars == null) return files;
  List<PickedReceiptFile> cut = [];
  for (PickedReceiptFile file in files) {
    Uint8List? bytes =
        file.isPdf ? null : await compute(_withoutBars, (file.bytes, bars));
    cut.add(bytes == null ? file : PickedReceiptFile(name: file.name, bytes: bytes));
  }
  return cut;
}
