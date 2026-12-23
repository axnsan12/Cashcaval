import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart' show globalSelectedID;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart' show loadTestSettings;

// Back on the main pages. Android sends it to the app only after the app said that it handles Back;
// otherwise Android leaves the app. These tests record what the app says.

void main() {
  // The last value sent to Android, and whether the app asked Android to leave it.
  late bool handlesBack;
  late bool left;

  setUp(() {
    globalSelectedID.value = {};
    currentMainPage.value = 0;
    handlesBack = false;
    left = false;
  });

  Future<void> openApp(WidgetTester tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == "SystemNavigator.setFrameworkHandlesBack")
          handlesBack = call.arguments as bool;
        if (call.method == "SystemNavigator.pop") left = true;
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(
      MaterialApp(
        home: HandleWillPopScope(
          child: Navigator(
            key: navigatorKey,
            onGenerateRoute: (_) => MaterialPageRoute(builder: (_) => const Text("main page")),
          ),
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
  }

  Future<void> openPage(WidgetTester tester, Widget page) async {
    navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => page));
    await tester.pumpAndSettle();
  }

  // Presses Back as Android does: the app gets it, or Android leaves the app.
  Future<void> back(WidgetTester tester) async {
    if (handlesBack) {
      await tester.binding.handlePopRoute();
    } else {
      left = true;
    }
    await tester.pumpAndSettle();
  }

  void select(List<String> pks) => globalSelectedID.value = {"Transactions": pks};

  testWidgets('Back clears a selection on a main page, also after another page was open',
      (tester) async {
    await openApp(tester);
    await openPage(tester, const Text("another page"));
    expect(handlesBack, isTrue);
    await back(tester);
    expect(find.text("main page"), findsOneWidget);
    expect(left, isFalse);

    select(["a", "b"]);
    await tester.pumpAndSettle();
    await back(tester);
    expect(left, isFalse);
    expect(globalSelectedID.value["Transactions"], isEmpty);
    expect(find.text("main page"), findsOneWidget);

    await back(tester);
    expect(left, isTrue);
  });

  testWidgets('clearing a selection on a page over the main pages keeps Back in the app',
      (tester) async {
    await openApp(tester);
    await openPage(tester, const Text("another page"));
    select(["a"]);
    await tester.pumpAndSettle();
    select([]);
    await tester.pumpAndSettle();
    await back(tester);
    expect(find.text("main page"), findsOneWidget);
    expect(left, isFalse);
  });

  testWidgets('Back stays in the app on a main page other than Home', (tester) async {
    await openApp(tester);
    await openPage(tester, const Text("another page"));
    currentMainPage.value = 1;
    await tester.pumpAndSettle();
    await back(tester);
    expect(find.text("main page"), findsOneWidget);
    await back(tester);
    expect(left, isFalse);
    currentMainPage.value = 0;
    await tester.pumpAndSettle();
    await back(tester);
    expect(left, isTrue);
  });

  testWidgets('Back leaves from the page the app starts on, also when it isn\'t Home', (tester) async {
    await loadTestSettings({"customNavBarShortcut0": "transactions"});
    addTearDown(() => loadTestSettings());
    // Narrow enough for the navigation bar.
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    currentMainPage.value = 1;
    await openApp(tester);
    await openPage(tester, const Text("another page"));
    await back(tester);
    expect(find.text("main page"), findsOneWidget);
    await back(tester);
    expect(left, isTrue);

    left = false;
    currentMainPage.value = 0;
    await tester.pumpAndSettle();
    await back(tester);
    expect(left, isFalse);
  });

  testWidgets('a main page that only might take Back does not hold the app open', (tester) async {
    await openApp(tester);
    ValueNotifier<bool> asks = ValueNotifier(false);
    navigatorKey.currentState!.pushReplacement(
      MaterialPageRoute(
        builder: (_) => ValueListenableBuilder(
          valueListenable: asks,
          builder: (_, value, __) => value
              ? WillPopScope(onWillPop: () async => true, child: const Text("asks first"))
              : const Text("main page"),
        ),
      ),
    );
    await tester.pumpAndSettle();
    asks.value = true;
    await tester.pumpAndSettle();
    expect(handlesBack, isTrue);
    await back(tester);
    expect(left, isTrue);
  });
}
