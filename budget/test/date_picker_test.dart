import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/dateFormats.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The date picker's typed entry keeps a full-height field when Cashcaval's Text Size is below 100 %.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  setUp(() async {
    await loadTestSettings({});
  });

  for (double scale in [0.8, 1.0, 1.3]) {
    testWidgets('the typed date field keeps its height at text size $scale', (tester) async {
      phoneScreen(tester, width: 400, height: 900);
      await pumpAndOpen(
        tester,
        (context) => showCustomDatePicker(
          context,
          DateTime(2026, 11, 21),
          initialEntryMode: DatePickerEntryMode.input,
          style: DatePickerStyle.calendar,
        ),
        textScale: scale,
      );
      Finder field = find.byType(TextField);
      expect(field, findsOneWidget);
      expect(tester.getSize(field).height, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
    });
  }
}
