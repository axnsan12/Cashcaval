import 'package:budget/pages/settingsPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/widgets.dart' show EditableText;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The sheet that asks for the user's name, which opens from the home page's title and its settings.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() => loadTestSettings({"username": "Ana"}));

  Future<void> openSheet(WidgetTester tester) async {
    phoneScreen(tester, width: 360, height: 800);
    await pumpAndOpen(tester, (context) => enterNameBottomSheet(context));
    expect(find.text("Enter Name"), findsOneWidget);
  }

  testWidgets('closing it without setting a name keeps the name', (tester) async {
    await openSheet(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text("Enter Name"), findsNothing);
    expect(appStateSettings["username"], "Ana");
    expect(tester.takeException(), isNull);
  });

  testWidgets('Set Name saves the typed name', (tester) async {
    await openSheet(tester);
    await tester.enterText(find.byType(EditableText), "Maria ");
    await tester.tap(find.text("Set Name"));
    await settle(tester);
    expect(find.text("Enter Name"), findsNothing);
    expect(appStateSettings["username"], "Maria");
    expect(tester.takeException(), isNull);
  });
}
