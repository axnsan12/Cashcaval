import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The bar of tags under the note stays above the keyboard on a short screen, with the line that is being
// typed (docs/features/tags-and-people.md §4.3). Data is invented.

const Size phone = Size(360, 640);
const double keyboard = 270;

final Finder bar = find.byKey(const ValueKey("hashtag-suggestion-bar"));

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  Finder noteField() => find.descendant(
        of: find.byType(TransactionNotesTextInput),
        matching: find.byType(TextField),
      );

  // Opens the page of a transaction with `note`, taps the note and opens the keyboard step by step.
  Future<void> openNote(WidgetTester tester,
      {String note = "", double textScale = 1}) async {
    tester.view.physicalSize = phone;
    tester.view.devicePixelRatio = 1;
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 48);
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
    addTearDown(tester.view.reset);
    FinanceDatabase db = await openTestDatabase(tester);
    Transaction transaction = await dbRun(tester, () async {
      await db.into(db.tags).insert(TagsCompanion.insert(
          tagPk: const Value("road"), name: "road trip", order: 0));
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: const Value("lunch"),
            name: "Lunch",
            amount: -25,
            note: note,
            categoryFk: "food",
            walletFk: const Value("card"),
            dateCreated: Value(DateTime(2026, 3, 1, 12)),
            paid: const Value(true),
          ));
      return db.getTransactionFromPk("lunch");
    });
    await pumpAndOpen(
      tester,
      (context) async => pushRoute(
        context,
        AddTransactionPage(
          transaction: transaction,
          routesToPopAfterDelete: RoutesToPopAfterDelete.One,
        ),
      ),
      textScale: textScale,
    );
    await settle(tester);
    await tester.ensureVisible(noteField());
    await settle(tester);
    await tester.showKeyboard(noteField());
    for (int i = 1; i <= 10; i++) {
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard * i / 10);
      tester.view.padding = const FakeViewPadding(top: 24);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await settle(tester);
  }

  // Types `text` in place of the note, with the caret at its end or at `caret`.
  Future<void> type(WidgetTester tester, String text, {int? caret}) async {
    tester.testTextInput.updateEditingValue(TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: caret ?? text.length),
    ));
    await settle(tester);
  }

  // Returns the line of the caret on the screen.
  Rect caretLine(WidgetTester tester) {
    RenderEditable field = tester
        .state<EditableTextState>(find.descendant(
            of: noteField(), matching: find.byType(EditableText)))
        .renderEditable;
    return MatrixUtils.transformRect(field.getTransformTo(null),
        field.getLocalRectForCaret(field.selection!.extent));
  }

  void expectInSight(WidgetTester tester) {
    expect(tester.getRect(bar).bottom,
        lessThanOrEqualTo(phone.height - keyboard));
    // The button that closes the keyboard covers none of the chips.
    Finder close = find.descendant(
        of: find.byType(MinimizeKeyboardFABOverlay),
        matching: find.byIcon(Icons.check_rounded));
    expect(tester.getRect(close).top,
        greaterThanOrEqualTo(tester.getRect(bar).bottom));
    expect(caretLine(tester).top, greaterThanOrEqualTo(56 + 24));
  }

  for (double textScale in [1, 1.3]) {
    testWidgets('the chips show above the keyboard at text size $textScale',
        (tester) async {
      await openNote(tester, textScale: textScale);
      await type(tester, "#ro");
      expect(bar, findsOneWidget);
      expectInSight(tester);
    });
  }

  testWidgets('the chips show when the word is on a later line',
      (tester) async {
    await openNote(tester);
    for (String text in ["One", "One\nTwo", "One\nTwo\nThree\n", "One\nTwo\nThree\n#r"]) {
      await type(tester, text);
    }
    expect(bar, findsOneWidget);
    expectInSight(tester);
  });

  testWidgets('the line of the caret stays when there is no room for both',
      (tester) async {
    String lines = [for (int i = 0; i < 30; i++) "Line $i"].join("\n");
    await openNote(tester, note: "Lunch\n" + lines);
    await type(tester, "Lunch #ro\n" + lines, caret: "Lunch #ro".length);
    expect(bar, findsOneWidget);
    Rect line = caretLine(tester);
    expect(line.top, greaterThanOrEqualTo(56 + 24 - 1));
    expect(line.bottom, lessThanOrEqualTo(phone.height - keyboard));
  });
}
