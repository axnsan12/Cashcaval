import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show popRoute;
import 'package:budget/pages/tagsFromNotesPage.dart';
import 'package:budget/struct/csvNoteLabels.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/hashtags.dart';
import 'package:budget/struct/tagsFromNotes.dart';
import 'package:budget/widgets/importCSVNoteLabels.dart';
import 'package:budget/widgets/openPopup.dart' show openPopup;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The pages that add tags from old notes (TP-27 … TP-31, TP-39), and the CSV import switch. Data is
// invented.
// Calls `callback` once, at the first query that reads the notes.
class _OnNotesRead extends QueryInterceptor {
  void Function()? callback;

  @override
  Future<List<Map<String, Object?>>> runSelect(
      QueryExecutor executor, String statement, List<Object?> args) {
    if (statement.contains("note")) {
      void Function()? call = callback;
      callback = null;
      call?.call();
    }
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() {
    loadTestSettings({"selectedWalletPk": "card"});
    lastTagRun = null;
    peopleAddedFromNotes = 0;
  });

  Future<void> seed(FinanceDatabase db, WidgetTester tester) =>
      dbRun(tester, () async {
        await db.into(db.tags).insert(
              TagsCompanion.insert(tagPk: Value("coffee"), name: "coffee", order: 0),
            );
        for (var (String pk, String note) in [
          ("t1", "Lunch #coffee #kfc"),
          ("t2", "Snack #KFC"),
          ("t3", "again #coffee"),
          ("t4", "Order #4821"),
          ("t5", "plain"),
        ]) {
          await db.into(db.transactions).insert(
                TransactionsCompanion.insert(
                  transactionPk: Value(pk),
                  name: "Row $pk",
                  amount: -10,
                  note: note,
                  categoryFk: "food",
                  walletFk: Value("card"),
                  dateCreated: Value(DateTime(2026, 3, 1)),
                  dateTimeModified: Value(DateTime(2025, 1, 1)),
                ),
              );
        }
      });

  Future<void> openPreview(WidgetTester tester, {double textScale = 1}) async {
    phoneScreen(tester, width: 360, height: 1800);
    await pumpAndOpen(tester, openTagsFromNotes, textScale: textScale);
    await settle(tester);
  }

  // Lets a snackbar time out and slide away, so no timer or ticker outlives the test.
  Future<void> drainSnackbars(WidgetTester tester) async {
    for (int i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 10));
    }
  }

  Future<List<String>> tagLinks(FinanceDatabase db, WidgetTester tester, String label) =>
      dbRun(tester, () async {
        List<TransactionToTagLink> rows = await db.select(db.transactionToTagLinks).get();
        Tag tag = await (db.select(db.tags)..where((t) => t.name.equals(label))).getSingle();
        return [
          for (TransactionToTagLink l in rows)
            if (l.tagPk == tag.tagPk) l.transactionPk!,
        ]..sort();
      });

  testWidgets('the preview shows what links, what is offered, and the effect', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(db, tester);
    await openPreview(tester);
    expect(find.byKey(const ValueKey("tags-from-notes-page")), findsOneWidget);
    expect(find.text("Found in 4 of 5 transactions"), findsOneWidget);
    expect(find.byKey(const ValueKey("tags-from-notes-existing")), findsOneWidget);
    expect(find.byKey(const ValueKey("create-row-kfc")), findsOneWidget);
    expect(find.textContaining("Links added: 4"), findsOneWidget);
    expect(find.textContaining("Transactions changed: 3"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the effect card has 20% more padding at the sides than above and below', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(db, tester);
    await openPreview(tester);
    Finder card = find.ancestor(
      of: find.textContaining("Links added: 4"),
      matching: find.byType(Container),
    ).first;
    EdgeInsetsDirectional inner =
        tester.widget<Container>(card).padding! as EdgeInsetsDirectional;
    expect(inner.start, inner.end);
    expect(inner.start / inner.top, closeTo(1.2, 0.001));
  });

  testWidgets('one transaction and one tag read in the singular', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      await db.into(db.tags).insert(
            TagsCompanion.insert(tagPk: Value("coffee"), name: "coffee", order: 0),
          );
      await db.into(db.transactions).insert(
            TransactionsCompanion.insert(
              transactionPk: Value("only"),
              name: "Row only",
              amount: -10,
              note: "Lunch #coffee",
              categoryFk: "food",
              walletFk: Value("card"),
              dateCreated: Value(DateTime(2026, 3, 1)),
              dateTimeModified: Value(DateTime(2025, 1, 1)),
            ),
          );
    });
    await openPreview(tester);
    expect(find.text("Found in 1 of 1 transaction"), findsOneWidget);
    expect(find.text("1 transaction · 1 tag"), findsOneWidget);
    expect(find.text("Apply to 1 transaction"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("tags-from-notes-apply")));
    await settle(tester);
    await settle(tester);
    await settle(tester);
    expect(find.text("Added 1 link to 1 transaction"), findsOneWidget);
    await tester.tap(find.text("Tap to undo"));
    await settle(tester);
    expect(find.text("Removed 1 link"), findsOneWidget);
    await drainSnackbars(tester);
  });

  testWidgets('unticking a new tag lowers the effect', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(db, tester);
    await openPreview(tester);
    await tester.tap(find.byKey(const ValueKey("create-row-kfc")));
    await settle(tester);
    expect(find.textContaining("Links added: 2"), findsOneWidget);
    expect(find.textContaining("Transactions changed: 2"), findsOneWidget);
  });

  testWidgets('the count of a new tag sits at the right end of its row, next to a short name', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(db, tester);
    await openPreview(tester);
    Finder row = find.byKey(const ValueKey("create-row-kfc"));
    Finder count = find.descendant(of: row, matching: find.text("2"));
    expect(count, findsOneWidget);
    expect(tester.getTopRight(row).dx - tester.getTopRight(count).dx, lessThan(24));
  });

  testWidgets('the preview fits 360 dp at a larger text size', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(db, tester);
    for (double scale in [1.3, 1.5]) {
      await openPreview(tester, textScale: scale);
      expect(find.byKey(const ValueKey("create-row-kfc")), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(Container());
    }
  });

  testWidgets('the review list searches, expands and unticks a transaction', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(db, tester);
    await openPreview(tester);
    await tester.tap(find.byKey(const ValueKey("tags-from-notes-review")));
    await settle(tester);
    expect(find.byKey(const ValueKey("tags-from-notes-review-page")), findsOneWidget);
    expect(find.byKey(const ValueKey("review-group-coffee")), findsOneWidget);
    expect(find.byKey(const ValueKey("review-group-kfc")), findsOneWidget);
    expect(find.text("Use these (3)"), findsOneWidget);

    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey("tags-from-notes-search")),
        matching: find.byType(TextField),
      ),
      "kfc",
    );
    await settle(tester);
    expect(find.byKey(const ValueKey("review-group-coffee")), findsNothing);
    expect(find.byKey(const ValueKey("review-hit-kfc-t1")), findsOneWidget);

    // t1 also names #coffee, so unticking its #kfc leaves it counted; t2 has only #kfc.
    await tester.tap(find.byKey(const ValueKey("review-hit-kfc-t1")));
    await settle(tester);
    expect(find.text("Use these (3)"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("review-hit-kfc-t2")));
    await settle(tester);
    expect(find.text("Use these (2)"), findsOneWidget);
  });

  testWidgets('Apply links the ticked rows, closes the page and offers Undo', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(db, tester);
    await openPreview(tester);
    await tester.tap(find.byKey(const ValueKey("tags-from-notes-apply")));
    await settle(tester);
    await settle(tester);
    await settle(tester);
    expect(find.byKey(const ValueKey("tags-from-notes-page")), findsNothing);
    expect(find.text("Added 4 links to 3 transactions"), findsOneWidget);
    expect(await tagLinks(db, tester, "coffee"), ["t1", "t3"]);
    expect(await tagLinks(db, tester, "KFC"), ["t1", "t2"]);
    expect(lastTagRun, isNotNull);

    await tester.tap(find.text("Tap to undo"));
    await settle(tester);
    expect(await tagLinks(db, tester, "coffee"), isEmpty);
    expect(lastTagRun, isNull);
    expect(
      await dbRun(tester, () async => (await db.select(db.tags).get()).map((t) => t.name).toList()),
      ["coffee"],
    );
    await drainSnackbars(tester);
  });

  Future<List<String>> tagNames(FinanceDatabase db, WidgetTester tester) => dbRun(
        tester,
        () async => [for (Tag tag in await db.select(db.tags).get()) tag.name]..sort(),
      );

  Future<void> tapApply(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey("tags-from-notes-apply")));
    await tester.pump();
  }

  // Starts a run of two chunks and taps Cancel while the first one is being written.
  Future<FinanceDatabase> cancelAfterOneChunk(WidgetTester tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(
      tester,
      () => db.batch(
        (batch) => batch.insertAll(db.transactions, [
          for (int i = 0; i < scanPageSize + 100; i++)
            TransactionsCompanion.insert(
              transactionPk: Value("t$i"),
              name: "Row $i",
              amount: -10,
              note: "#kfc",
              categoryFk: "food",
              walletFk: Value("card"),
            ),
        ]),
      ),
    );
    await openPreview(tester);
    await tapApply(tester);
    Finder cancel = find.descendant(
      of: find.byKey(const ValueKey("tags-from-notes-progress")),
      matching: find.text("Cancel"),
    );
    for (int i = 0; i < 100 && cancel.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
    }
    await tester.tap(cancel);
    await settle(tester);
    await settle(tester);
    expect(find.byKey(const ValueKey("tags-from-notes-progress")), findsNothing);
    expect(find.byKey(const ValueKey("tags-from-notes-page")), findsOneWidget);
    expect(await tagLinks(db, tester, "kfc"), hasLength(scanPageSize));
    return db;
  }

  testWidgets('after Cancel, Apply links the rest to the tag that the run created', (tester) async {
    FinanceDatabase db = await cancelAfterOneChunk(tester);
    expect(find.textContaining("Links added: 100"), findsOneWidget);
    await tapApply(tester);
    await settle(tester);
    await settle(tester);
    expect(find.byKey(const ValueKey("tags-from-notes-page")), findsNothing);
    expect(await tagNames(db, tester), ["kfc"]);
    expect(await tagLinks(db, tester, "kfc"), hasLength(scanPageSize + 100));
    await drainSnackbars(tester);
  });

  testWidgets('undoing a cancelled run offers its new tag again', (tester) async {
    FinanceDatabase db = await cancelAfterOneChunk(tester);
    await tester.tap(find.text("Tap to undo"));
    await settle(tester);
    await settle(tester);
    expect(await tagNames(db, tester), isEmpty);
    expect(find.byKey(const ValueKey("create-row-kfc")), findsOneWidget);
    expect(find.textContaining("Links added: ${scanPageSize + 100}"), findsOneWidget);
    await drainSnackbars(tester);
  });

  testWidgets('a run that fails closes its dialog, says so, and can be repeated', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(db, tester);
    await dbRun(
      tester,
      () => db.customStatement("CREATE TRIGGER refuse BEFORE INSERT ON transaction_to_tag_links "
          "BEGIN SELECT RAISE(ABORT, 'refused'); END"),
    );
    await openPreview(tester);
    await tapApply(tester);
    await settle(tester);
    await settle(tester);
    expect(find.byKey(const ValueKey("tags-from-notes-progress")), findsNothing);
    expect(find.byKey(const ValueKey("tags-from-notes-page")), findsOneWidget);
    expect(find.textContaining("refused"), findsOneWidget);
    expect(lastTagRun, isNull);

    await dbRun(tester, () => db.customStatement("DROP TRIGGER refuse"));
    await drainSnackbars(tester);
    await tapApply(tester);
    await settle(tester);
    await settle(tester);
    expect(find.byKey(const ValueKey("tags-from-notes-page")), findsNothing);
    expect(await tagNames(db, tester), ["KFC", "coffee"]);
    expect(await tagLinks(db, tester, "KFC"), ["t1", "t2"]);
    await drainSnackbars(tester);
  });

  // Lets the offer see that nothing is over the page, scan the notes and open.
  Future<void> waitForOffer(WidgetTester tester) async {
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    await settle(tester);
  }

  Future<void> setOfferPending(WidgetTester tester) => dbRun(tester, () async {
        await global.sharedPreferences.setBool(tagsFromNotesOfferPendingKey, true);
        await global.sharedPreferences.setBool(peopleFromNotesPendingKey, false);
      });

  testWidgets('the upgrade offer shows once, and Not Now clears it', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(db, tester);
    await setOfferPending(tester);
    late bool shown;
    phoneScreen(tester, width: 360, height: 1800);
    await pumpAndOpen(tester, (context) async {
      shown = await offerNotesAfterUpgrade(context);
    });
    await waitForOffer(tester);
    expect(find.text("Add tags from your notes?"), findsOneWidget);
    await tester.tap(find.text("Not Now"));
    await settle(tester);
    expect(find.text("Add tags from your notes?"), findsNothing);
    expect(shown, isTrue);
    expect(tagsFromNotesOfferPending, isFalse);
  });

  testWidgets('the upgrade offer waits for the dialog before it to close', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(db, tester);
    await setOfferPending(tester);
    phoneScreen(tester, width: 360, height: 1800);
    await pumpAndOpen(tester, (context) async {
      openPopup(context, title: "Another dialog", onSubmitLabel: "Close it",
          onSubmit: () => popRoute(context));
      offerNotesAfterUpgrade(context);
    });
    await waitForOffer(tester);
    await waitForOffer(tester);
    expect(find.text("Another dialog"), findsOneWidget);
    expect(find.text("Add tags from your notes?"), findsNothing);
    await tester.tap(find.text("Close it"));
    await waitForOffer(tester);
    expect(find.text("Another dialog"), findsNothing);
    expect(find.text("Add tags from your notes?"), findsOneWidget);
    await tester.tap(find.text("Not Now"));
    await settle(tester);
    expect(tagsFromNotesOfferPending, isFalse);
  });

  testWidgets('a dialog that opens while the notes are read comes before the offer', (tester) async {
    _OnNotesRead reads = _OnNotesRead();
    FinanceDatabase db = await openTestDatabase(tester, interceptor: reads);
    await seed(db, tester);
    await setOfferPending(tester);
    phoneScreen(tester, width: 360, height: 1800);
    await pumpAndOpen(tester, (context) async {
      reads.callback = () => openPopup(context, title: "Another dialog",
          onSubmitLabel: "Close it", onSubmit: () => popRoute(context));
      offerNotesAfterUpgrade(context);
    });
    await waitForOffer(tester);
    await waitForOffer(tester);
    expect(reads.callback, isNull);
    expect(find.text("Another dialog"), findsOneWidget);
    expect(find.text("Add tags from your notes?"), findsNothing);
    await tester.tap(find.text("Close it"));
    await waitForOffer(tester);
    expect(find.text("Add tags from your notes?"), findsOneWidget);
    await tester.tap(find.text("Not Now"));
    await settle(tester);
  });

  testWidgets('the upgrade offer comes back until a button answers it', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(db, tester);
    await setOfferPending(tester);
    phoneScreen(tester, width: 360, height: 1800);
    await pumpAndOpen(tester, (context) async {
      await offerNotesAfterUpgrade(context);
      // The next start.
      await offerNotesAfterUpgrade(context);
    });
    await waitForOffer(tester);
    expect(find.text("Add tags from your notes?"), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tagsFromNotesOfferPending, isTrue);
    await waitForOffer(tester);
    expect(find.text("Add tags from your notes?"), findsOneWidget);
    await tester.tap(find.text("Not Now"));
    await settle(tester);
    expect(tagsFromNotesOfferPending, isFalse);
  });

  testWidgets('the upgrade offer stays quiet when no note names a tag', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      await db.into(db.transactions).insert(
            TransactionsCompanion.insert(
              transactionPk: Value("t1"),
              name: "Row",
              amount: -10,
              note: "plain note",
              categoryFk: "food",
              walletFk: Value("card"),
              dateCreated: Value(DateTime(2026, 3, 1)),
            ),
          );
      await global.sharedPreferences.setBool(tagsFromNotesOfferPendingKey, true);
      await global.sharedPreferences.setBool(peopleFromNotesPendingKey, false);
    });
    late bool shown;
    await pumpAndOpen(tester, (context) async {
      shown = await offerNotesAfterUpgrade(context);
    });
    await waitForOffer(tester);
    expect(shown, isFalse);
    expect(find.text("Add tags from your notes?"), findsNothing);
    expect(tagsFromNotesOfferPending, isFalse);
  });

  testWidgets('the people the upgrade added are announced once', (tester) async {
    await openTestDatabase(tester);
    peopleAddedFromNotes = 3;
    await pumpAndOpen(tester, (context) => offerNotesAfterUpgrade(context));
    await settle(tester);
    expect(find.text("Added 3 people from your notes"), findsOneWidget);
    expect(peopleAddedFromNotes, 0);
    await drainSnackbars(tester);
  });

  group('the CSV notes switch', () {
    CsvNoteLabelMatcher matcher() => CsvNoteLabelMatcher(
          tags: [const HashtagLabel(id: "coffee", name: "coffee")],
          people: [
            const HashtagLabel(id: "dan", name: "Dan"),
            const HashtagLabel(id: "old", name: "Old", archived: true),
          ],
        );

    test('plans the rows that name something that exists', () {
      CsvNotePlan plan = planCsvNoteLabels([
        "Lunch with @dan #coffee",
        "#kfc",
        "plain",
        "@Old again",
        "#coffee #Coffee",
      ], matcher());
      expect(plan.rowCount, 2);
      expect(plan.rows.first.labels.map((l) => l.shown), ["#coffee", "@Dan"]);
      expect(plan.rows.last.labels.map((l) => l.shown), ["#coffee"]);
    });

    test('shows at most three rows', () {
      CsvNotePlan plan = planCsvNoteLabels(List.filled(10, "#coffee"), matcher());
      expect(plan.rowCount, 10);
      expect(plan.preview().length, csvNotePreviewRows);
    });

    test('the controller hands the matcher over only while the switch is on', () {
      CsvNoteLabelsController controller = CsvNoteLabelsController(
        matcher: matcher(),
        notes: ["a #coffee", "b"],
      );
      expect(controller.visible, isTrue);
      expect(controller.matcherForImport, isNotNull);
      controller.setOn(false);
      expect(controller.matcherForImport, isNull);
      controller.setOn(true);
      controller.setNotes(["nothing here"]);
      expect(controller.visible, isFalse);
      expect(controller.matcherForImport, isNull);
    });

    testWidgets('the card shows the count and the preview, and hides without a match',
        (tester) async {
      CsvNoteLabelsController controller = CsvNoteLabelsController(
        matcher: matcher(),
        notes: ["Lunch with @dan", "again @dan", "none"],
      );
      await pumpExternalApp(
        tester,
        Scaffold(
          body: CsvNoteLabelsCard(controller: controller, color: Colors.grey.shade200),
        ),
      );
      expect(find.text("Link #tags and @people from notes"), findsOneWidget);
      expect(find.text("2 rows match tags or people you already have"), findsOneWidget);
      expect(find.text("→ @Dan"), findsNWidgets(2));
      controller.setNotes(["none"]);
      await tester.pump();
      expect(find.byKey(const ValueKey("csv-note-labels")), findsNothing);
    });

    testWidgets('the card fits 360 dp at a larger text size', (tester) async {
      phoneScreen(tester, width: 360, height: 900);
      CsvNoteLabelsController controller = CsvNoteLabelsController(
        matcher: matcher(),
        notes: ["Lunch with @dan and a long note about #coffee at the corner shop"],
      );
      await pumpExternalApp(
        tester,
        Scaffold(
          body: CsvNoteLabelsCard(controller: controller, color: Colors.grey.shade200),
        ),
        textScale: 1.5,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('the import links existing labels and creates nothing', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seed(db, tester);
      await dbRun(tester, () => db.into(db.people).insert(
            PeopleCompanion.insert(personPk: Value("dan"), name: "Dan", order: 0),
          ));
      int written = await dbRun(tester, () async {
        CsvNoteLabelMatcher m = await CsvNoteLabelMatcher.load();
        return linkImportedNotes(db, m, [
          ("t1", "with @dan #coffee #kfc"),
          ("t2", "#coffee"),
          ("t3", "nothing"),
        ]);
      });
      expect(written, 3);
      expect(await tagLinks(db, tester, "coffee"), ["t1", "t2"]);
      List<Person> people = await dbRun(tester, () => db.select(db.people).get());
      expect(people.map((p) => p.name), ["Dan"]);
      List<Tag> tags = await dbRun(tester, () => db.select(db.tags).get());
      expect(tags.map((t) => t.name), ["coffee"]);
      List<TransactionToPersonLink> pl =
          await dbRun(tester, () => db.select(db.transactionToPersonLinks).get());
      expect(pl.map((l) => l.transactionPk), ["t1"]);
      // A second run adds nothing new.
      await dbRun(tester, () async => linkImportedNotes(db, await CsvNoteLabelMatcher.load(), [("t1", "#coffee")]));
      expect(await tagLinks(db, tester, "coffee"), ["t1", "t2"]);
    });
  });
}
