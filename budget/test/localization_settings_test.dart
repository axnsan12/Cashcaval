import 'package:budget/pages/settingsPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/dateFormats.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/formatSettings.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  Future<void> pumpTall(
    WidgetTester tester,
    Widget child, {
    double width = 420,
  }) async {
    tester.view.physicalSize = Size(width, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(cashcavalTestApp(child));
  }

  testWidgets('the picker style sheet writes both picker keys', (tester) async {
    await loadTestSettings();
    await pumpTall(tester, DateTimePickerStyleSheet());
    expect(find.text("calendar"), findsOneWidget);
    expect(find.text("clock"), findsOneWidget);
    expect(find.text("scrolling-list"), findsNWidgets(2));
    await tester.tap(find.text("scrolling-list").first);
    await tester.pumpAndSettle();
    expect(datePickerStyleOf(appStateSettings), DatePickerStyle.scrollingList);
    expect(timePickerStyleOf(appStateSettings), TimePickerStyle.clock);
    await tester.tap(find.text("scrolling-list").last);
    await tester.pumpAndSettle();
    expect(timePickerStyleOf(appStateSettings), TimePickerStyle.scrollingList);
    await tester.tap(find.text("calendar"));
    await tester.pumpAndSettle();
    expect(appStateSettings["datePickerType"], 0);
  });

  testWidgets('the date format sheet writes the style and the order', (
    tester,
  ) async {
    await loadTestSettings();
    // The order chips scroll sideways; a wide view builds all three.
    await pumpTall(tester, DateFormatSheet(), width: 1000);
    for (String label in [
      "date-format-full",
      "date-format-date-only",
      "date-format-numeric",
      "date-format-numeric-only",
      "month-day-year",
      "day-month-year",
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    await tester.tap(find.text("date-format-numeric-only"));
    await tester.pumpAndSettle();
    expect(appStateSettings["dateFormat"], "numericOnly");
    await tester.tap(find.text("day-month-year"));
    await tester.pumpAndSettle();
    expect(dateOrderOf(appStateSettings), DateOrder.dayMonthYear);
  });

  testWidgets('the number pad sheet has the automatic decimal switch', (
    tester,
  ) async {
    await loadTestSettings();
    await pumpTall(tester, NumberPadFormatSettingPopup());
    expect(find.text("haptic-feedback"), findsOneWidget);
    expect(find.text("extra-zeros-button"), findsOneWidget);
    await tester.tap(find.text("automatic-decimal"));
    await tester.pumpAndSettle();
    expect(appStateSettings["autoDecimals"], isTrue);
  });
}
