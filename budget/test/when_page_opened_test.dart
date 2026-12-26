import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/util/whenPageOpened.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Slow loading that waits until its page has opened, so that it doesn't stop the opening animation.

class _LoadingPage extends StatefulWidget {
  const _LoadingPage(this.load);
  final VoidCallback load;

  @override
  State<_LoadingPage> createState() => _LoadingPageState();
}

class _LoadingPageState extends State<_LoadingPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) whenPageOpened(context, widget.load);
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: Text("Loading page"));
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() => loadTestSettings());

  group("slow loading waits for the page", () {
    late int loads;

    // A page that starts to load when it is built, and a button that opens it.
    Future<void> pumpButton(WidgetTester tester) async {
      phoneScreen(tester, height: 800);
      loads = 0;
      await pumpExternalApp(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => pushRoute(context, _LoadingPage(() => loads++)),
              child: const Text("open"),
            ),
          ),
        ),
      );
      await tester.tap(find.text("open"));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(_LoadingPage), findsOneWidget);
      expect(loads, 0);
    }

    testWidgets("until it has opened", (tester) async {
      await pumpButton(tester);
      await settle(tester);
      expect(loads, 1);
    });

    testWidgets("and doesn't start when the page closes before that", (tester) async {
      await pumpButton(tester);
      Navigator.of(tester.element(find.byType(_LoadingPage))).pop();
      await settle(tester);
      expect(find.byType(_LoadingPage), findsNothing);
      expect(loads, 0);
    });

    testWidgets("but not on a page that is open already", (tester) async {
      loads = 0;
      await pumpExternalApp(tester, _LoadingPage(() => loads++));
      expect(loads, 1);
    });
  });
}
