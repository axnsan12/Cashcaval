import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/widgets/bulkLabelsSheet.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/setNoteSheet.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The tags and people of several transactions, and Set Note (docs/features/tags-and-people.md §4.9, TP-52 and TP-53).
// Data is invented.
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

  const List<String> all = ["bus", "hotel", "lunch"];

  Future<void> insert(FinanceDatabase db, String pk, String note, {String? receipt}) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: pk,
            amount: -5,
            note: note,
            categoryFk: "food",
            walletFk: Value("card"),
            compositeFk: Value(receipt),
          ));

  // Three transactions: "trip" is in two notes, "work" in all, and "old" in none.
  Future<FinanceDatabase> seed(WidgetTester tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (var (int order, String name) in ["trip", "work", "old"].indexed) {
        await db.into(db.tags).insert(TagsCompanion.insert(tagPk: Value("t-$name"), name: name, order: order));
      }
      await insert(db, "bus", "Line 4 #trip #work");
      await insert(db, "hotel", "#work (#trip)");
      await insert(db, "lunch", "Soup #work");
      await linkNotes(db, all);
    });
    return db;
  }

  Future<List<String>> notes(WidgetTester tester, FinanceDatabase db, [List<String> pks = all]) =>
      dbRun(tester, () async => [for (String pk in pks) (await db.getTransactionFromPk(pk)).note]);

  Finder row(String name) => find.byKey(ValueKey("picker-row-#$name"));
  Finder inRow(String name, Finder finder) => find.descendant(of: row(name), matching: finder);
  // Whether the box of a row is ticked, or null for a dash.
  bool? box(WidgetTester tester, String name) => switch (tester
          .widgetList<Icon>(inRow(name, find.byType(Icon)))
          .first
          .icon) {
        Icons.check_box_rounded => true,
        Icons.check_box_outline_blank_rounded => false,
        Icons.indeterminate_check_box_rounded => null,
        IconData? other => throw StateError("No box in the row $name, but $other"),
      };
  final Finder apply = find.byKey(const ValueKey("bulk-labels-apply"));

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await settle(tester);
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets('tags that a sync merged into others meanwhile are added and taken off as those', (tester) async {
    FinanceDatabase db = await seed(tester);
    await dbRun(tester, () async {
      LabelNames before = await LabelNames.load(db);
      await db.customStatement("UPDATE tags SET tag_pk = 'other-' || tag_pk");
      await db.customStatement("UPDATE transaction_to_tag_links SET tag_pk = 'other-' || tag_pk");
      await applyBulkLabels(LabelKind.tag, all,
          BulkLabels(add: [before.named("#old")!], remove: [before.named("#trip")!]));
      expect(await tagStore.getAll(), hasLength(3));
    });
    expect(await notes(tester, db), ["Line 4 #work #old", "#work #old", "Soup #work #old"]);
  });

  testWidgets('a tag goes on all, off all, or stays as it is (scale $scale)', (tester) async {
      phoneScreen(tester, width: 360, height: 900);
      FinanceDatabase db = await seed(tester);
      await pumpAndOpen(tester, (context) => editSelectedTransactionsLabels(context, "page", all, LabelKind.tag),
          textScale: scale);
      expect(find.text("3 transactions selected"), findsOneWidget);
      expect((box(tester, "work"), box(tester, "trip"), box(tester, "old")), (true, null, false));
      expect(inRow("work", find.text("3 of 3")), findsOneWidget);
      expect(inRow("trip", find.text("2 of 3")), findsOneWidget);
      // From the dash to all, to none, and back to the dash.
      await tap(tester, row("trip"));
      expect(box(tester, "trip"), isTrue);
      expect(inRow("trip", find.text("3 of 3")), findsOneWidget);
      await tap(tester, row("trip"));
      expect(box(tester, "trip"), isFalse);
      await tap(tester, row("trip"));
      expect(box(tester, "trip"), isNull);
      await tap(tester, row("trip"));
      await tap(tester, row("work"));
      expect(box(tester, "work"), isFalse);
      expect(tester.getRect(apply).bottom, lessThanOrEqualTo(900));
      expect(find.text("Apply to 3 Transactions"), findsOneWidget);
      // Nothing is written before the button is tapped.
      expect(await notes(tester, db), ["Line 4 #trip #work", "#work (#trip)", "Soup #work"]);
      await tap(tester, apply);
      expect(find.byType(BulkLabelsSheet), findsNothing);
      expect(await notes(tester, db), ["Line 4 #trip", "(#trip)", "Soup #trip"]);
      expect(await dbRun(tester, tagStore.usageCounts), {"t-trip": 3});
      expect(find.text("Changed Tags"), findsOneWidget);
      expect(find.text("For 3 transactions"), findsOneWidget);
      await dismissSnackbars(tester);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a new tag from the search goes on all, and only once the button is tapped', (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    FinanceDatabase db = await seed(tester);
    await pumpAndOpen(tester, (context) => editSelectedTransactionsLabels(context, "page", all, LabelKind.tag));
    // Without a change, the button does nothing.
    await tap(tester, apply);
    expect(find.byType(BulkLabelsSheet), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey("picker-search")), "city break");
    await settle(tester);
    expect(find.text("Create #city_break"), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey("picker-create")));
    expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(3));
    await tap(tester, apply);
    expect(await notes(tester, db),
        ["Line 4 #trip #work #city_break", "#work (#trip) #city_break", "Soup #work #city_break"]);
    Tag made = (await dbRun(tester, () => db.select(db.tags).get())).firstWhere((tag) => tag.name == "city_break");
    expect((await dbRun(tester, tagStore.usageCounts))[made.tagPk], 3);
    await dismissSnackbars(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('people go into the notes with an @, and full notes are counted', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await seed(tester);
    await dbRun(tester, () async {
      await db.into(db.people).insert(PeopleCompanion.insert(personPk: Value("p-dan"), name: "dan", order: 0));
      await insert(db, "full", "x" * (NOTE_LIMIT - 2));
    });
    await pumpAndOpen(
        tester, (context) => editSelectedTransactionsLabels(context, "page", ["bus", "full"], LabelKind.person));
    await tap(tester, find.byKey(const ValueKey("picker-row-@dan")));
    await tap(tester, apply);
    expect(await notes(tester, db, ["bus", "full"]), ["Line 4 #trip #work @dan", "x" * (NOTE_LIMIT - 2)]);
    expect(await dbRun(tester, personStore.usageCounts), {"p-dan": 1});
    expect(find.text("For 1 transaction\n1 note is full"), findsOneWidget);
    await dismissSnackbars(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('taking a tag of a receipt off one item says that the whole receipt loses it', (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    FinanceDatabase db = await seed(tester);
    await dbRun(tester, () async {
      await db.into(db.compositeTransactions).insert(CompositeTransactionsCompanion.insert(
          compositePk: Value("shop"), name: "Market", note: Value("Weekly #trip")));
      await insert(db, "bread", "", receipt: "shop");
      await insert(db, "soap", "for #work", receipt: "shop");
      await linkNotes(db, ["bread"]);
    });
    await pumpAndOpen(tester, (context) => editSelectedTransactionsLabels(context, "page", ["bread"], LabelKind.tag));
    expect(find.text("1 transaction selected"), findsOneWidget);
    expect(box(tester, "trip"), isTrue);
    Finder line = find.text("#trip is taken off the whole receipt: 2 items");
    expect(line, findsNothing);
    await tap(tester, row("trip"));
    expect(line, findsOneWidget);
    await tap(tester, apply);
    CompositeTransaction receipt = await dbRun(tester, () => db.select(db.compositeTransactions).getSingle());
    expect(receipt.note, "Weekly");
    expect(await dbRun(tester, () => db.getTagPksOfTransaction("bread")), isEmpty);
    expect(await dbRun(tester, () => db.getTagPksOfTransaction("soap")), ["t-work"]);
    await dismissSnackbars(tester);
    expect(tester.takeException(), isNull);
  });

  group('Set Note', () {
    final Finder box = find.descendant(of: find.byType(SetNoteSheet), matching: find.byType(TextField));
    final Finder set = find.descendant(of: find.byType(SetNoteSheet), matching: find.text("Set Note")).last;
    String text(WidgetTester tester) => tester.widget<TextField>(box).controller!.text;

    for (double scale in [1.0, 1.5]) {
      testWidgets('starts with the tags that all have, and replaces the notes (scale $scale)', (tester) async {
        phoneScreen(tester, width: 360, height: 1200);
        FinanceDatabase db = await seed(tester);
        await pumpAndOpen(tester, (context) => editSelectedTransactionsNote(context, "page", all), textScale: scale);
        expect(text(tester), "#work");
        expect(find.text("Replaces 3 different notes, with their tags and people."), findsOneWidget);
        await tester.enterText(box, "Lisbon #work #spring");
        await settle(tester);
        await tap(tester, set);
        expect(await notes(tester, db), ["Lisbon #work #spring", "Lisbon #work #spring", "Lisbon #work #spring"]);
        List<Tag> tags = await dbRun(tester, () => db.select(db.tags).get());
        String spring = tags.firstWhere((tag) => tag.name == "spring").tagPk;
        expect(await dbRun(tester, tagStore.usageCounts), {"t-work": 3, spring: 3});
        await dismissSnackbars(tester);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('two quick taps set the note once and close only the sheet', (tester) async {
      phoneScreen(tester, height: 1200);
      FinanceDatabase db = await seed(tester);
      await pumpAndOpen(tester, (context) => editSelectedTransactionsNote(context, "page", all));
      await tester.enterText(box, "Lisbon");
      await settle(tester);
      await tester.tap(set);
      await tester.tap(set, warnIfMissed: false);
      await settle(tester);
      expect(await notes(tester, db), ["Lisbon", "Lisbon", "Lisbon"]);
      expect(find.byType(SetNoteSheet), findsNothing);
      expect(find.text("open"), findsOneWidget);
      await dismissSnackbars(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a note that all share stays, with its words that are off', (tester) async {
      phoneScreen(tester, height: 1200);
      FinanceDatabase db = await seed(tester);
      await dbRun(tester, () async {
        for (String pk in ["a", "b"]) {
          await insert(db, pk, "We are #winning");
          await db.setDismissedHashtags(pk, HashtagKind.tag, ["winning"]);
        }
      });
      await pumpAndOpen(tester, (context) => editSelectedTransactionsNote(context, "page", ["a", "b"]));
      expect(text(tester), "We are #winning");
      expect(find.byKey(const ValueKey("set-note-replaces")), findsNothing);
      await tester.enterText(box, "We are #winning at #work");
      await settle(tester);
      await tap(tester, set);
      expect(await notes(tester, db, ["a", "b"]), ["We are #winning at #work", "We are #winning at #work"]);
      expect(await dbRun(tester, () => db.getTagPksOfTransaction("a")), ["t-work"]);
      expect(await dbRun(tester, () => db.getDismissedTokens("b", HashtagKind.tag)), {"winning"});
      expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(3));
      await dismissSnackbars(tester);
      expect(tester.takeException(), isNull);
    });
  });
}
