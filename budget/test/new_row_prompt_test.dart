import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart' show AddTransactionPage;
import 'package:budget/pages/external/newRowPrompt.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/sharedFiles/sharedFilesFlow.dart' show sharedFilesInbox;
import 'package:budget/pages/tagsFromNotesPage.dart' show offerNotesAfterUpgrade;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart' show ignoreExternal, quickAddExternal;
import 'package:budget/struct/external/newRowAsks.dart';
import 'package:budget/struct/external/notificationRuntime.dart';
import 'package:budget/struct/initializeBiometrics.dart' show appIsLocked;
import 'package:budget/struct/settings.dart'
    show appStateSettings, askBeforeSyncPreference;
import 'package:budget/struct/sharedFiles/sharedFilesInbox.dart';
import 'package:budget/struct/syncClient.dart' show confirmSyncAfterRestore;
import 'package:budget/struct/tagsFromNotes.dart'
    show peopleFromNotesPendingKey, tagsFromNotesOfferPendingKey;
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/tappable.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes/fake_shared_files.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show dismissSnackbars;

// The sheet that asks about new bank rows on the home screen (EA-47): picking a category adds the
// payment, closing the sheet leaves it under Unmatched, and either answer takes the notification
// away. Data is invented.

class RecordingNotifier implements NewRowNotifier {
  List<String> posted = [];
  List<String> withdrawn = [];

  @override
  Future<void> post(
    ExternalAccount account,
    ExternalTransaction row, {
    required bool candidate,
  }) async => posted.add(row.externalTransactionPk);
  @override
  Future<void> withdraw(String externalTransactionPk) async =>
      withdrawn.add(externalTransactionPk);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late RecordingNotifier notifier;

  setUpAll(setUpStatementTests);
  setUp(() async {
    await global.sharedPreferences.clear();
    newRowNotifier = notifier = RecordingNotifier();
    newRowPrompts = NewRowPrompts();
  });

  // Notifies of a payment at each merchant and asks about it.
  Future<List<String>> askAbout(
    WidgetTester tester,
    MatchingFixture f,
    List<(String, double)> payments,
  ) =>
      dbWork(tester, () async {
        int minute = 0;
        await f.notify([
          for ((String, double) p in payments)
            MatchingFixture.row(daysAgo(1).add(Duration(hours: 9, minutes: minute++)), p.$2, p.$1)
              ..eventTimeKnown = true,
        ]);
        List<String> pks = [];
        for ((String, double) p in payments) {
          ExternalTransaction x = await f.external(p.$1);
          await newRowAsks.ask(f.account, x);
          pks.add(x.externalTransactionPk);
        }
        return pks;
      });

  Future<List<Transaction>> transactions(WidgetTester tester, MatchingFixture f) =>
      dbWork(tester, () => f.db.select(f.db.transactions).get());

  Future<List<String>> waiting(WidgetTester tester) => dbWork(tester, () => newRowAsks.waiting());

  Finder sheet(String pk) => find.byKey(ValueKey("external-ask-$pk"));
  Finder candidateSheet(String pk) => find.byKey(ValueKey("external-ask-candidate-$pk"));

  // What tapping a notification did: the rows whose add page opened, the settled rows that opened,
  // and the messages.
  List<String> opened = [];
  List<(String, String?)> settled = [];
  List<String> shown = [];
  setUp(() {
    opened = [];
    settled = [];
    shown = [];
  });

  Future<void> tapNotification(String pk, {String? action}) => runExternalNotificationPayload(
        "externalRow?pk=${Uri.encodeQueryComponent(pk)}${action == null ? "" : "&action=$action"}",
        openAdd: (pk) async => opened.add(pk),
        openSettled: (pk, row) async => settled.add((pk, row.entry?.transactionPk)),
        show: shown.add,
      );

  Future<void> openPrompts(
    WidgetTester tester, {
    double textScale = 1,
    Size size = const Size(400, 1400),
  }) async {
    appStateSettings["hasOnboarded"] = true;
    await pumpAndRun(
      tester,
      (_) async => newRowPrompts.homeIsReady(),
      textScale: textScale,
      size: size,
      observers: [NewRowPromptObserver()],
    );
    await settleLong(tester, rounds: 24);
  }

  Future<void> finish(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  }

  testWidgets('a share comes first, also while it finishes after its last page', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<String> pks = await askAbout(tester, f, [("PETRO PLUS", -41.90)]);
    SharedFilesInbox app = sharedFilesInbox;
    addTearDown(() => sharedFilesInbox = app);
    Completer<void> cleanUp = Completer<void>();
    sharedFilesInbox = SharedFilesInbox(
      bridge: FakeSharedFiles()..ready = [shareOf("nov.csv")],
      open: (context, share) async {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text("nov.csv"))),
        );
        await cleanUp.future;
      },
      onIdle: app.onIdle,
    );
    expect(await sharedFilesInbox.startedApp(), isTrue);
    await openPrompts(tester);
    expect(sheet(pks.single), findsNothing);

    sharedFilesInbox.homeIsReady();
    await settleLong(tester);
    expect(find.text("nov.csv"), findsOneWidget);
    navigatorKey.currentState!.pop();
    await settleLong(tester);
    expect(find.text("nov.csv"), findsNothing);
    expect(sheet(pks.single), findsNothing);

    cleanUp.complete();
    await settleIo(tester, until: appears(sheet(pks.single)));
    expect(sheet(pks.single), findsOneWidget);
    await finish(tester);
  });

  testWidgets('picking a category adds the payment and remembers it for the merchant', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<String> pks = await askAbout(tester, f, [("PETRO PLUS", -41.90)]);
    await openPrompts(tester);
    expect(sheet(pks.single), findsOneWidget);
    expect(find.text("Select Category"), findsOneWidget);
    expect(find.text("New transaction from Northbank card"), findsOneWidget);
    expect(find.byKey(const ValueKey("external-ask-add")), findsNothing);
    expect(await transactions(tester, f), isEmpty);

    // The category's name sits under its icon; the icon takes the tap.
    await tester.tap(
      find
          .descendant(
            of: find
                .ancestor(of: find.text("Transport").last, matching: find.byType(CategoryIcon))
                .first,
            matching: find.byType(Tappable),
          )
          .first,
    );
    await settleLong(tester, rounds: 24);
    expect(sheet(pks.single), findsNothing);
    Transaction added = (await transactions(tester, f)).single;
    expect((added.name, added.amount, added.categoryFk), ("Petro Plus", -41.90, "transport"));
    expect((await dbWork(tester, () => f.decisionOf("PETRO")))?.kind, ExternalDecisionKind.created);
    expect(await waiting(tester), isEmpty);
    expect(notifier.withdrawn, pks);
    TransactionAssociatedTitle title =
        await dbWork(tester, () => f.db.select(f.db.associatedTitles).getSingle());
    expect((title.title, title.categoryFk), ("Petro Plus", "transport"));
    await finish(tester);
  });

  testWidgets('closing the sheet leaves the payment under Unmatched and asks no more', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<String> pks = await askAbout(tester, f, [("PETRO PLUS", -41.90)]);
    await openPrompts(tester);
    navigatorKey.currentState!.pop();
    await settleLong(tester, rounds: 24);
    expect(sheet(pks.single), findsNothing);
    expect(find.text("Not Added"), findsOneWidget);
    expect(find.text("Petro Plus waits under Unmatched"), findsOneWidget);
    expect(await transactions(tester, f), isEmpty);
    expect(await dbWork(tester, () => f.decisionOf("PETRO")), isNull);
    expect(await waiting(tester), isEmpty);
    expect(notifier.withdrawn, pks);
    newRowPrompts.schedule();
    await settleLong(tester, rounds: 24);
    expect(sheet(pks.single), findsNothing);
    await finish(tester);
  });

  testWidgets('rows are asked about one after another, with the known category one tap away',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(
      tester,
      () => f.db.into(f.db.associatedTitles).insert(
            AssociatedTitlesCompanion.insert(title: "Cafe Luna", categoryFk: "food", order: 0),
          ),
    );
    List<String> pks = await askAbout(tester, f, [("CAFE LUNA", -9.50), ("PETRO PLUS", -41.90)]);
    await openPrompts(tester);
    expect(sheet(pks[0]), findsOneWidget);
    expect(find.text("New transaction from Northbank card · 1 of 2"), findsOneWidget);
    await tester.tap(find.text("Add to Food"));
    await settleLong(tester, rounds: 24);
    expect((await transactions(tester, f)).single.categoryFk, "food");
    expect(sheet(pks[1]), findsOneWidget);
    expect(find.text("New transaction from Northbank card · 2 of 2"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("external-ask-later")));
    await settleLong(tester, rounds: 24);
    expect(await transactions(tester, f), hasLength(1));
    expect(notifier.withdrawn, pks);
    await finish(tester);
  });

  testWidgets('Edit opens the add page on the payment', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<String> pks = await askAbout(tester, f, [("PETRO PLUS", -41.90)]);
    await openPrompts(tester);
    await tester.tap(find.byKey(const ValueKey("external-ask-edit")));
    await settleLong(tester, rounds: 24);
    expect(find.byType(AddTransactionPage), findsOneWidget);
    expect(find.byKey(const ValueKey("external-add-banner")), findsOneWidget);
    expect(notifier.withdrawn, pks);
    await finish(tester);
  });

  testWidgets('the sheet waits until the pages over the home screen are closed', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await openPrompts(tester);
    navigatorKey.currentState!.push(
      MaterialPageRoute(builder: (_) => const Scaffold(body: Text("another page"))),
    );
    await settleLong(tester, rounds: 24);
    List<String> pks = await askAbout(tester, f, [("PETRO PLUS", -41.90)]);
    newRowPrompts.schedule();
    await settleLong(tester, rounds: 24);
    expect(sheet(pks.single), findsNothing);
    navigatorKey.currentState!.pop();
    await settleLong(tester, rounds: 24);
    expect(sheet(pks.single), findsOneWidget);
    await finish(tester);
  });

  testWidgets('the sheet waits until the app is unlocked', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<String> pks = await askAbout(tester, f, [("PETRO PLUS", -41.90)]);
    appStateSettings["requireAuth"] = true;
    await openPrompts(tester);
    expect(appIsLocked, isTrue);
    expect(sheet(pks.single), findsNothing);
    expect(await waiting(tester), pks);
    appStateSettings["requireAuth"] = false;
    newRowPrompts.schedule();
    await settleLong(tester, rounds: 24);
    expect(sheet(pks.single), findsOneWidget);
    await finish(tester);
  });

  testWidgets('many waiting rows get one popup, which opens the review queue', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<String> pks = await askAbout(tester, f, [
      ("PETRO PLUS", -41.90),
      ("CAFE LUNA", -9.50),
      ("BOOKNOOK", -61.18),
      ("FRESHMART", -84),
    ]);
    await openPrompts(tester);
    expect(find.text("4 New Transactions"), findsOneWidget);
    expect(find.text("Select Category"), findsNothing);
    await tester.tap(find.text("Review Now"));
    await settleLong(tester, rounds: 24);
    expect(find.byType(ReviewQueuePage), findsOneWidget);
    expect(find.text("Petro Plus"), findsOneWidget);
    expect(await waiting(tester), isEmpty);
    expect(notifier.withdrawn, unorderedEquals(pks));
    expect(await transactions(tester, f), isEmpty);
    await finish(tester);
  });

  testWidgets('the sheets and the offer of tags at one start never open over each other',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      // A new tag is offered once two transactions name it.
      await f.cashcaval("lunch", "Lunch", -30, daysAgo(5), note: "with #coffee");
      await f.cashcaval("snack", "Snack", -12, daysAgo(6), note: "more #coffee");
      await global.sharedPreferences.setBool(tagsFromNotesOfferPendingKey, true);
      await global.sharedPreferences.setBool(peopleFromNotesPendingKey, false);
    });
    List<String> pks = await askAbout(tester, f, [("PETRO PLUS", -41.90), ("BOOKNOOK", -61.18)]);
    Finder offer = find.text("Add tags from your notes?");
    appStateSettings["hasOnboarded"] = true;
    await pumpAndRun(
      tester,
      (context) async {
        newRowPrompts.homeIsReady();
        offerNotesAfterUpgrade(context);
      },
      size: const Size(400, 1400),
      observers: [NewRowPromptObserver()],
    );
    await settleLong(tester);
    for (String pk in pks) {
      expect(sheet(pk), findsOneWidget);
      expect(offer, findsNothing);
      await tester.tap(find.byKey(const ValueKey("external-ask-later")));
      await settleLong(tester, rounds: 24);
    }
    expect(offer, findsOneWidget);

    // A payment that arrives while the offer is open waits for it.
    List<String> late = await askAbout(tester, f, [("FRESHMART", -84)]);
    newRowPrompts.schedule();
    await settleLong(tester, rounds: 24);
    expect(sheet(late.single), findsNothing);
    await tester.tap(find.text("Not Now"));
    await settleLong(tester, rounds: 24);
    expect(offer, findsNothing);
    expect(sheet(late.single), findsOneWidget);
    await finish(tester);
  });

  testWidgets('the question about syncing a restored backup waits until the sheets are answered',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () => global.sharedPreferences.setBool(askBeforeSyncPreference, true));
    appStateSettings["backupSync"] = true;
    appStateSettings["hasSignedIn"] = true;
    List<String> pks = await askAbout(tester, f, [("PETRO PLUS", -41.90)]);
    Finder question = find.text("Sync this backup?");
    appStateSettings["hasOnboarded"] = true;
    // The order of a start: the main page is ready, then the cloud functions run.
    await pumpAndRun(
      tester,
      (context) async {
        newRowPrompts.homeIsReady();
        await confirmSyncAfterRestore(context, atStart: true);
      },
      size: const Size(400, 1400),
      observers: [NewRowPromptObserver()],
    );
    await settleLong(tester, rounds: 10);
    expect(sheet(pks.single), findsOneWidget);
    expect(question, findsNothing);
    await tapKey(tester, "external-ask-later");
    await settleLong(tester, rounds: 24);
    expect(sheet(pks.single), findsNothing);
    expect(question, findsOneWidget);

    // A payment that arrives meanwhile waits for the question.
    List<String> late = await askAbout(tester, f, [("FRESHMART", -84)]);
    newRowPrompts.schedule();
    await settleLong(tester, rounds: 24);
    expect(question, findsOneWidget);
    expect(sheet(late.single), findsNothing);
    navigatorKey.currentState!.pop();
    await settleLong(tester, rounds: 24);
    expect(sheet(late.single), findsOneWidget);
    await finish(tester);
  });

  testWidgets('no sheet opens once the data is closed for a restart', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<String> pks = await askAbout(tester, f, [("PETRO PLUS", -41.90)]);
    global.appDataClosed = true;
    addTearDown(() => global.appDataClosed = false);
    await openPrompts(tester);
    expect(sheet(pks.single), findsNothing);
    expect(await waiting(tester), pks);
    await finish(tester);
  });

  testWidgets('an answer from the notification closes the open sheet', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<String> pks = await askAbout(tester, f, [("PETRO PLUS", -41.90)]);
    await openPrompts(tester);
    expect(sheet(pks.single), findsOneWidget);
    // The tap waits until the sheet has closed, which takes frames.
    await dbWork(tester, () async => unawaited(tapNotification(pks.single)));
    await settleLong(tester, rounds: 24);
    expect(opened, pks);
    expect(sheet(pks.single), findsNothing);
    expect(find.text("Not Added"), findsNothing);
    expect(await waiting(tester), isEmpty);
    await finish(tester);
  });

  testWidgets('a payment that the user has just typed is linked and not asked about', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await askAbout(tester, f, [("CAFE LUNA", -9.50)]);
    // The matching engine hasn't run since.
    await dbWork(
      tester,
      () => f.cashcaval("typed", "Cafe Luna", -9.50, daysAgo(1).add(const Duration(hours: 9))),
    );
    await openPrompts(tester);
    expect(find.text("Select Category"), findsNothing);
    expect(await waiting(tester), isEmpty);
    expect(notifier.withdrawn, hasLength(1));
    expect(await transactions(tester, f), hasLength(1));
    await finish(tester);
  });

  group('a payment with a candidate', () {
    // "ZIPRIDE" was typed as "Taxi home", so the engine only suggests it.
    Future<String> askWithCandidate(WidgetTester tester, MatchingFixture f) async {
      List<String> pks = await askAbout(tester, f, [("ZIPRIDE", -23.40)]);
      await dbWork(tester, () => f.cashcaval("taxi", "Taxi home", -23.40, daysAgo(1)));
      return pks.single;
    }

    testWidgets('shows the suggestion, and Link settles it', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      String pk = await askWithCandidate(tester, f);
      await openPrompts(tester);
      expect(candidateSheet(pk), findsOneWidget);
      expect(find.text("Already In Cashcaval?"), findsOneWidget);
      expect(find.text("Taxi home"), findsOneWidget);
      expect(find.text("Select Category"), findsNothing);
      await tapKey(tester, "review-card-primary");
      await settleLong(tester, rounds: 20);
      expect(candidateSheet(pk), findsNothing);
      expect(find.text("Select Category"), findsNothing);
      expect((await dbWork(tester, () => f.decisionOf("ZIPRIDE")))?.entryRef?.transactionPk, "taxi");
      expect(await transactions(tester, f), hasLength(1));
      expect(await waiting(tester), isEmpty);
      await finish(tester);
    });

    testWidgets('Add as New goes on to the category, and Review Later skips', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      String pk = await askWithCandidate(tester, f);
      await openPrompts(tester, textScale: 1.5, size: const Size(360, 780));
      expect(tester.takeException(), isNull);
      await tapKey(tester, "external-ask-add-as-new");
      await settleLong(tester);
      expect(sheet(pk), findsOneWidget);
      await tapKey(tester, "external-ask-later");
      await settleLong(tester, rounds: 20);
      expect(sheet(pk), findsNothing);
      expect(candidateSheet(pk), findsNothing);
      expect(find.text("Zipride waits under Suggested"), findsOneWidget);
      expect(await transactions(tester, f), hasLength(1));
      expect(await waiting(tester), isEmpty);
      await finish(tester);
    });

    testWidgets('closing its sheet leaves it under Suggested', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      String pk = await askWithCandidate(tester, f);
      await openPrompts(tester);
      navigatorKey.currentState!.pop();
      await settleLong(tester, rounds: 24);
      expect(candidateSheet(pk), findsNothing);
      expect(find.text("Zipride waits under Suggested"), findsOneWidget);
      expect(await transactions(tester, f), hasLength(1));
      await finish(tester);
    });

    testWidgets('among many waiting ones opens the review queue on Suggested', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await askWithCandidate(tester, f);
      await askAbout(tester, f, [("PETRO PLUS", -41.90), ("BOOKNOOK", -61.18), ("FRESHMART", -84)]);
      await openPrompts(tester);
      expect(find.text("4 New Transactions"), findsOneWidget);
      await tester.tap(find.text("Review Now"));
      await settleLong(tester, rounds: 24);
      expect(find.byType(ReviewQueuePage), findsOneWidget);
      expect(find.text("Taxi home"), findsOneWidget);
      expect(find.text("Petro Plus"), findsNothing);
      expect(await waiting(tester), isEmpty);
      await finish(tester);
    });

    test('has a notification that says so', () {
      expect(newRowNotificationText("Transport", candidate: true), "May already be in Cashcaval");
      expect(newRowNotificationText("Transport", candidate: false), "Transport · not in Cashcaval yet");
      expect(newRowNotificationText(null, candidate: false), "Not in Cashcaval yet");
    });

    testWidgets('a tap on its notification asks', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      String pk = await askWithCandidate(tester, f);
      await dbWork(tester, () => newRowAsks.answered(pk));
      await pumpAndRun(tester, (_) => tapNotification(pk), size: const Size(400, 1400));
      await settleLong(tester, rounds: 20);
      expect(candidateSheet(pk), findsOneWidget);
      expect(opened, isEmpty);
      expect(await transactions(tester, f), hasLength(1));
      await finish(tester);
    });

    testWidgets('Edit on its notification opens the add page', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      String pk = await askWithCandidate(tester, f);
      await dbWork(tester, () => newRowAsks.answered(pk));
      await pumpAndRun(tester, (_) => tapNotification(pk, action: "edit"), size: const Size(400, 1400));
      await settleLong(tester, rounds: 20);
      expect(candidateSheet(pk), findsNothing);
      expect(opened, [pk]);
      expect(await transactions(tester, f), hasLength(1));
      await finish(tester);
    });

    testWidgets('Add on its notification asks instead of adding it again', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(
        tester,
        () => f.db.into(f.db.associatedTitles).insert(
              AssociatedTitlesCompanion.insert(title: "Zipride", categoryFk: "transport", order: 0),
            ),
      );
      String pk = await askWithCandidate(tester, f);
      // A notification of 7.1.0 isn't among the waiting rows.
      await dbWork(tester, () => newRowAsks.answered(pk));
      await pumpAndRun(tester, (_) => tapNotification(pk, action: "add"), size: const Size(400, 1400));
      await settleLong(tester, rounds: 20);
      expect(candidateSheet(pk), findsOneWidget);
      expect(opened, isEmpty);
      expect(await transactions(tester, f), hasLength(1));
      await tapKey(tester, "review-card-primary");
      await settleLong(tester, rounds: 20);
      expect(candidateSheet(pk), findsNothing);
      expect(await transactions(tester, f), hasLength(1));
      await finish(tester);
    });
  });

  group('the notification of a payment that was settled meanwhile', () {
    testWidgets('opens the transaction and adds nothing', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(
        tester,
        () => f.db.into(f.db.associatedTitles).insert(
              AssociatedTitlesCompanion.insert(title: "Zipride", categoryFk: "transport", order: 0),
            ),
      );
      String pk = (await askAbout(tester, f, [("ZIPRIDE", -23.40)])).single;
      String added = (await dbWork(tester, () => quickAddExternal(f.db, pk)))!;
      for (String? action in ["add", "edit", null]) {
        await dbWork(tester, () => tapNotification(pk, action: action));
      }
      expect(settled, [(pk, added), (pk, added), (pk, added)]);
      expect(opened, isEmpty);
      expect(shown, hasLength(3));
      expect(await transactions(tester, f), hasLength(1));
      expect((await dbWork(tester, () => f.decisionOf("ZIPRIDE")))?.entryRef?.transactionPk, added);
    });

    testWidgets('opens the row when the payment is ignored', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      String pk = (await askAbout(tester, f, [("ZIPRIDE", -23.40)])).single;
      await dbWork(tester, () => ignoreExternal(f.db, pk));
      await dbWork(tester, () => tapNotification(pk, action: "add"));
      expect(settled, [(pk, null)]);
      expect(await transactions(tester, f), isEmpty);
    });

    testWidgets('goes away when the payment is settled in the app', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      List<String> pks = await askAbout(tester, f, [("ZIPRIDE", -23.40), ("CAFE LUNA", -9.50)]);
      await dbWork(tester, () async {
        StreamSubscription<Object?> watch = withdrawSettledRows(f.db, delay: Duration.zero);
        await ignoreExternal(f.db, pks.first);
        await waitUntil(() => notifier.withdrawn.isNotEmpty);
        await watch.cancel();
      });
      expect(notifier.withdrawn, [pks.first]);
      expect(await waiting(tester), [pks.last]);
    });
  });

  for (double textScale in [1.0, 1.5]) {
    testWidgets('the sheet fits a 360 dp wide phone at text scale $textScale', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(
        tester,
        () => f.db.into(f.db.associatedTitles).insert(
              AssociatedTitlesCompanion.insert(
                  title: "Petro Plus", categoryFk: "transport", order: 0),
            ),
      );
      List<String> pks = await askAbout(tester, f, [("PETRO PLUS", -41.90)]);
      await openPrompts(tester, textScale: textScale, size: const Size(360, 780));
      expect(sheet(pks.single), findsOneWidget);
      Rect edit = tester.getRect(find.byKey(const ValueKey("external-ask-edit")));
      Rect later = tester.getRect(find.byKey(const ValueKey("external-ask-later")));
      expect(edit.left, greaterThanOrEqualTo(8));
      expect(later.right, lessThanOrEqualTo(352));
      expect(edit.right, lessThan(later.left));
      await finish(tester);
    });
  }
}
