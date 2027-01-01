import 'package:budget/colors.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(loadTestSettings);

  const Key top = ValueKey("top");
  const Key send = ValueKey("send");
  final ValueNotifier<double> contentHeight = ValueNotifier(0);

  // Opens a sheet whose content is `height` high and ends in a button. On this phone 60 % of the screen
  // is 480, 95 % is 760, the status bar ends at 24 and the navigation bar starts at 752.
  Future<void> open(
    WidgetTester tester,
    double height, {
    required bool fullSnap,
    bool settle = true,
    double keyboard = 0,
    VoidCallback? onDismissPrevented,
  }) async {
    contentHeight.value = height;
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 48);
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
    addTearDown(tester.view.reset);
    late BuildContext page;
    await tester.pumpWidget(
      MaterialApp(
        theme: getLightTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              page = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    openBottomSheet(
      page,
      fullSnap: fullSnap,
      canDismiss: onDismissPrevented == null ? null : () => false,
      onDismissPrevented: ({required bool backButton}) => onDismissPrevented?.call(),
      ValueListenableBuilder(
        valueListenable: contentHeight,
        builder: (context, height, child) =>
            SizedBox(height: height, child: child),
        child: Column(
          children: [
            const SizedBox(key: top, height: 1),
            const Spacer(),
            Button(key: send, label: "Send", onTap: () {}),
            // PopupFramework leaves this much under its content.
            const SizedBox(height: 48 + 8),
          ],
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  double topOf(WidgetTester tester) => tester.getRect(find.byKey(top)).top;

  double bottomOfButton(WidgetTester tester) =>
      tester.getRect(find.byKey(send)).bottom;

  // The frames that the keyboard is still there for after the sheet has opened.
  for (int frames in [0, 1, 2, 5]) {
    testWidgets('a sheet that opens while the keyboard closes is as high as its content, $frames frames later',
        (tester) async {
      await open(tester, 400, fullSnap: true, settle: false, keyboard: 300);
      for (int i = 0; i < frames; i++) await tester.pump(const Duration(milliseconds: 16));
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byKey(top)).dy, closeTo(400, 2));
    });
  }

  testWidgets('a sheet that may not close asks on a drag, and not on a tap while its content grows', (
    tester,
  ) async {
    int asked = 0;
    await open(tester, 300, fullSnap: true, onDismissPrevented: () => asked++);
    contentHeight.value = 500;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.tapAt(const Offset(180, 700));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(asked, 0);
    expect(topOf(tester), closeTo(300, 0.01));

    // Lets go of the sheet below its place, without speed. Each drag begins with 20 of touch slop.
    for ((double, int) drag in [(50, 0), (200, 1)]) {
      await tester.timedDragFrom(const Offset(180, 350), Offset(0, drag.$1), const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(asked, drag.$2);
      expect(topOf(tester), closeTo(300, 0.01));
    }
    await tester.tapAt(const Offset(180, 100));
    await tester.pumpAndSettle();
    expect(asked, 2);
    expect(tester.takeException(), isNull);
  });

  for (double height in [300, 500, 700, 765, 776]) {
    testWidgets('fullSnap opens content of $height at its full height', (
      tester,
    ) async {
      await open(tester, height, fullSnap: true);
      expect(topOf(tester), closeTo(800 - height, 0.01));
      expect(bottomOfButton(tester), closeTo(744, 0.01));
    });
  }

  testWidgets(
    'fullSnap leaves a part of the page above content that is too high',
    (tester) async {
      await open(tester, 900, fullSnap: true);
      expect(topOf(tester), closeTo(40, 0.01));
      // The first drag opens the sheet fully, and the second one scrolls its content.
      for (int i = 0; i < 2; i++) {
        await tester.dragFrom(const Offset(180, 600), const Offset(0, -500));
        await tester.pumpAndSettle();
      }
      expect(bottomOfButton(tester), closeTo(744, 0.01));
    },
  );

  testWidgets('fullSnap follows content that loads after the sheet opened', (
    tester,
  ) async {
    await open(tester, 300, fullSnap: true);
    expect(topOf(tester), closeTo(500, 0.01));
    for ((double, double) step in [(700, 100), (760, 40), (900, 40)]) {
      contentHeight.value = step.$1;
      await tester.pumpAndSettle();
      expect(topOf(tester), closeTo(step.$2, 0.01));
    }
  });

  testWidgets('content that loads while the sheet opens shows whole', (
    tester,
  ) async {
    await open(tester, 300, fullSnap: true, settle: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    contentHeight.value = 700;
    await tester.pumpAndSettle();
    expect(topOf(tester), closeTo(100, 0.01));
    expect(bottomOfButton(tester), closeTo(744, 0.01));
  });

  testWidgets('a sheet opens at 60 % of a tall phone at most', (tester) async {
    await open(tester, 700, fullSnap: false);
    expect(topOf(tester), closeTo(320, 0.01));
  });
}
