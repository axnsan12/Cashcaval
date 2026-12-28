import 'package:budget/functions.dart' show extractLinks, withSpaceAfterLastLink;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/linkHighlighter.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The links that the notes box lists under a note. The links are invented.
void main() {
  const String first = "https://drive.google.com/file/d/abcdefghij12/view?usp=drivesdk";
  const String second = "https://drive.google.com/file/d/klmnopqrst34/view?usp=drivesdk";

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  test('a Drive link at the end of a note is listed, a link being typed is not', () {
    expect(extractLinks("Lunch\n$first"), [first]);
    expect(extractLinks("$first "), [first]);
    expect(extractLinks("$first\n$second"), [first, second]);
    expect(extractLinks("https://example.com/men"), isEmpty);
    expect(extractLinks("https://example.com/menu "), ["https://example.com/menu"]);
  });

  test('a link counts in any case, as a keyboard that starts a sentence writes it', () {
    expect(extractLinks("Https://example.com/Menu and HTTP://EXAMPLE.COM "),
        ["Https://example.com/Menu", "HTTP://EXAMPLE.COM"]);
    expect(extractLinks("Https://example.com/men"), isEmpty);
    expect(withSpaceAfterLastLink("Lunch. Https://example.com/Menu"), "Lunch. Https://example.com/Menu ");
  });

  test('a Drive link ends where Drive ends it', () {
    expect(extractLinks("${first}Warranty"), [first]);
    expect(extractLinks("${first}Warranty until May"), [first]);
    expect(extractLinks("$first$second"), [first, second]);
    // Any other address runs up to the next whitespace, also one of Drive's with more parameters.
    for (String usp in ["sharing&resourcekey=0-abc", "sharing_eil_m&ts=6777aa00"]) {
      String shared = first.replaceFirst("drivesdk", usp);
      expect(extractLinks("$shared and more"), [shared]);
    }
    expect(extractLinks("https://example.com/menuWarranty "), ["https://example.com/menuWarranty"]);
  });

  // Shows the notes box on a note and returns the note's controller.
  Future<TextEditingController> showNote(WidgetTester tester, String text) async {
    await loadTestSettings({"hideAddAttachmentButton": true});
    TextEditingController note = LinkHighlighter(initialText: text);
    addTearDown(note.dispose);
    phoneScreen(tester);
    await pumpExternalApp(
      tester,
      Scaffold(
        body: TransactionNotesTextInput(
          noteInputController: note,
          setNotesInputFocused: (_) {},
          setSelectedNoteController: (text, {setInput = true}) => note.text = text,
        ),
      ),
    );
    await settle(tester);
    return note;
  }

  // The note as the box draws it: each link by its site, padded so the cursor keeps its place.
  String drawn(WidgetTester tester) => tester
      .widget<EditableText>(find.byType(EditableText))
      .controller
      .buildTextSpan(
        context: tester.element(find.byType(EditableText)),
        withComposing: false,
      )
      .toPlainText();

  Future<void> removeLastLink(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.remove_rounded).last);
    await settle(tester);
    await tester.tap(find.text("Remove"));
    await settle(tester);
  }

  // A receipt scan joins the links of its photos with line breaks, so nothing follows the last one.
  testWidgets('the last link of a scanned note shows and can be removed', (tester) async {
    TextEditingController note = await showNote(tester, "Lunch\n$first\n$second");
    expect(find.byType(LinkInNotes), findsNWidgets(2));
    String shown = drawn(tester);
    expect("drive.google.com".allMatches(shown), hasLength(2));
    expect(shown, isNot(contains("https://")));
    expect(shown.length, note.text.length);

    await removeLastLink(tester);
    expect(note.text.trim(), "Lunch\n$first");
    expect(find.byType(LinkInNotes), findsOneWidget);
  });

  testWidgets('a link that starts with a capital shows and can be removed', (tester) async {
    TextEditingController note = await showNote(tester, "Lunch");
    await tester.enterText(find.byType(EditableText), "Lunch. Https://example.com/Menu ");
    await settle(tester);
    expect(find.widgetWithText(LinkInNotes, "example.com"), findsOneWidget);
    expect(drawn(tester), isNot(contains("ttps://")));
    await removeLastLink(tester);
    expect(note.text.trim(), "Lunch.");
    expect(find.byType(LinkInNotes), findsNothing);
  });

  for (String typed in ["Warranty", "Warranty until May"]) {
    testWidgets('"$typed" typed right after a link shows, and stays when the link goes',
        (tester) async {
      TextEditingController note = await showNote(tester, "Shopping\n$first");
      await tester.enterText(find.byType(EditableText), "Shopping\n$first$typed");
      await settle(tester);
      expect(find.byType(LinkInNotes), findsOneWidget);
      expect(drawn(tester), endsWith(typed));
      expect(drawn(tester), isNot(contains("https://")));

      await removeLastLink(tester);
      expect(note.text, "Shopping\n$typed");
      expect(find.byType(LinkInNotes), findsNothing);
    });
  }
}
