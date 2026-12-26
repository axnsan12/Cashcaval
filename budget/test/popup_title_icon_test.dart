import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

// The icon beside a sheet's title, such as the category of a limit. On a wide screen the sheet has a close button
// in the same corner.

const Key iconKey = ValueKey("icon");

void main() {
  setUpAll(loadAppFonts);
  setUp(loadTestSettings);

  Future<void> show(
    WidgetTester tester, {
    required double width,
    double textScale = 1,
    TextDirection direction = TextDirection.ltr,
    bool hideCloseButton = false,
  }) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: Directionality(textDirection: direction, child: child!),
      ),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: width < 500 ? width : 500,
            child: PopupFramework(
              title: "Reading Receipt",
              hideCloseButton: hideCloseButton,
              icon: const SizedBox(key: iconKey, width: 35, height: 35),
              child: const SizedBox(height: 50, width: double.infinity),
            ),
          ),
        ),
      ),
    ));
  }

  final Finder close = find.byType(IconButton);
  final Finder icon = find.byKey(iconKey);
  final Finder title = find.text("Reading Receipt");

  for (double scale in [1.0, 1.5]) {
    testWidgets('leaves room for the close button at text scale $scale', (tester) async {
      await show(tester, width: 1280, textScale: scale);
      expect(tester.getRect(icon).right, lessThanOrEqualTo(tester.getRect(close).left));
      expect(tester.getRect(icon).left, greaterThanOrEqualTo(tester.getRect(title).right));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('leaves room for the close button from right to left', (tester) async {
    await show(tester, width: 1280, direction: TextDirection.rtl);
    expect(tester.getRect(icon).left, greaterThanOrEqualTo(tester.getRect(close).right));
  });

  testWidgets('ends with the content when the close button is hidden', (tester) async {
    await show(tester, width: 1280, hideCloseButton: true);
    expect(close, findsNothing);
    expect(tester.getRect(icon).right, 1280 / 2 + 500 / 2 - 18);
  });

  testWidgets('ends with the content on a phone, which has no close button', (tester) async {
    await show(tester, width: 360);
    expect(close, findsNothing);
    expect(tester.getRect(icon).right, 360 - 18);
  });
}
