import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The rows of suggestions under a title that is being typed. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  // Stores the title, opens `sheet`, and types into its field.
  Future<void> type(WidgetTester tester,
      {required String title, required String typed, required Widget sheet}) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(
        tester,
        () => db.into(db.associatedTitles).insert(
            AssociatedTitlesCompanion.insert(categoryFk: "food", title: title, order: 0)));
    phoneScreen(tester);
    await pumpAndOpen(tester, (context) => openBottomSheet(context, sheet));
    await tester.enterText(find.byType(EditableText).first, typed);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(EditableText), findsWidgets, reason: "the field stays");
  }

  // Returns the text in bold of the one row that shows `text`.
  String boldIn(WidgetTester tester, String text) {
    RichText row = tester.widget<RichText>(
        find.byWidgetPredicate((widget) => widget is RichText && widget.text.toPlainText() == text));
    StringBuffer bold = StringBuffer();
    row.text.visitChildren((span) {
      if (span is TextSpan && span.style?.fontWeight == FontWeight.bold) bold.write(span.text ?? "");
      return true;
    });
    return bold.toString();
  }

  for (var (String title, String typed, String shown) in [
    ("C++", "c++ course", "C++ course"),
    ("Disney+", "disney+ course", "Disney+ course"),
    (":)", ":) course", ":) course"),
    ("(", "( course", "( course"),
    ("Ședință", "taxa sedinta", "taxa Ședință"),
    ("Pizza🍕", "pizza🍕 course", "Pizza🍕 course"),
  ]) {
    testWidgets("the field of the page completes a word to $title", (tester) async {
      String picked = "";
      Widget sheet = PopupFramework(
        child: TitleInput(
          tryToCompleteSearch: true,
          resizePopupWhenChanged: true,
          setSelectedTitle: (title) => picked = title,
          setSelectedCategory: (_) {},
          setSelectedSubCategory: (_) {},
        ),
      );
      await type(tester, title: title, typed: typed, sheet: sheet);
      expect(boldIn(tester, shown), title);
      await tester.tap(find.text(shown, findRichText: true).last);
      await settle(tester);
      expect(picked, shown);
    });
  }

  for (String title in ["C++ course", ":) course", "Pizza 🍕 course"]) {
    testWidgets("the title sheet suggests $title", (tester) async {
      TextEditingController note = TextEditingController();
      addTearDown(note.dispose);
      Widget sheet = SelectTitle(
        setSelectedTitle: (_) {},
        setSelectedNote: (_) {},
        setSelectedCategory: (_) {},
        setSelectedSubCategory: (_) {},
        setSelectedDateTime: (_) {},
        noteInputController: note,
        setSelectedNoteController: (_, {bool setInput = true}) {},
      );
      await type(tester,
          title: title, typed: title.substring(0, title.length - 2).toLowerCase(), sheet: sheet);
      expect(find.text(title, findRichText: true), findsWidgets);
    });
  }
}
