import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/aiSuggestionsPage.dart';
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/struct/compositeTransactions.dart' show combineIntoComposite;
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/aiSuggestionActions.dart' show applicableSuggestions;
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:budget/struct/external/decisions.dart' show ignoreSeveral, linkExternal;
import 'package:budget/struct/external/links.dart' show entryRefOfKey;
import 'package:budget/struct/external/notificationRuntime.dart' show newRowNotifier;
import 'package:budget/struct/external/reconcilePairs.dart' show ReconcileBreakdown, ReconcileShare;
import 'package:budget/widgets/button.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show dismissSnackbars, loadAppFonts;

// "Go to Transaction" and "Go to Candidate" of the AI suggestions (EA-46), and what the page shows after the user comes
// back from there. Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });

  late AiSuggestionStore store;
  setUp(() {
    newRowNotifier = SilentNewRowNotifier();
    aiSuggestionStore = store = AiSuggestionStore(storage: MemorySuggestionStorage());
  });

  AiSuggestion suggestion(
    MatchingFixture f,
    ReconcileKind kind,
    List<ExternalTransaction> banks, {
    List<String> entries = const [],
    List<String> others = const [],
    List<String> purchases = const [],
    String? linked,
    String? accountPk,
  }) =>
      AiSuggestion(
        kind: kind,
        accountPk: accountPk ?? f.accountPk,
        certainty: 0.9,
        daysApart: 0,
        createdAt: DateTime.now(),
        externalPks: [for (ExternalTransaction x in banks) x.externalTransactionPk],
        entryKeys: entries,
        otherKeys: others,
        purchaseKeys: purchases,
        linkedKey: linked,
      );

  Future<void> answer(String accountPk, List<AiSuggestion> suggestions) => store.replacePending(
        accountPk,
        suggestions,
        ReconcileRun(
          at: DateTime.now(),
          bankRows: 1,
          cashcavalRows: 1,
          asked: 1,
          missing: const [],
          breakdown: const ReconcileBreakdown(
            duplicates: ReconcileShare(0, 0),
            wrongAccount: ReconcileShare(0, 0),
            missing: ReconcileShare(0, 0),
            extra: ReconcileShare(0, 0),
          ),
        ),
      );

  Future<void> edit(MatchingFixture f, String pk, TransactionsCompanion change) =>
      (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals(pk))).write(change);

  // Opens the page with the suggestions that `make` returns after it filled the database.
  Future<(MatchingFixture, List<AiSuggestion>)> open(
    WidgetTester tester,
    Future<List<AiSuggestion>> Function(MatchingFixture f) make, {
    Size size = const Size(360, 740),
    double textScale = 1,
  }) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<AiSuggestion> made = await dbWork(tester, () async {
      List<AiSuggestion> made = await make(f);
      await answer(f.accountPk, made);
      return made;
    });
    await pumpAndPush(tester, AiSuggestionsPage(externalAccountPk: f.accountPk), size: size, textScale: textScale);
    return (f, made);
  }

  // The bank row and the entry of one payment.
  Future<AiSuggestion> payment(MatchingFixture f, {double entered = -49.90}) async {
    await f.notify([MatchingFixture.row(daysAgo(20), -49.90, "GADGETHUB")]);
    await f.cashcaval("headphones", "Headphones", entered, daysAgo(14));
    return suggestion(f, ReconcileKind.link, [await f.external("GADGETHUB")], entries: ["t:headphones"]);
  }

  Finder inCard(AiSuggestion s, Finder finder) =>
      find.descendant(of: find.byKey(ValueKey("gemini-card-" + s.fingerprint)), matching: finder);

  Future<void> openMore(WidgetTester tester, AiSuggestion s) async {
    Finder more = inCard(s, find.byKey(const ValueKey("review-card-more")));
    await tester.ensureVisible(more);
    await settleLong(tester, rounds: 2);
    await tester.tap(more);
    await settleLong(tester);
  }

  Future<void> back(WidgetTester tester, Type page) async {
    Navigator.of(tester.element(find.byType(page))).pop();
    await settleLong(tester);
  }

  ExternalTransactionsPage bankList(WidgetTester tester) =>
      tester.widget<ExternalTransactionsPage>(find.byType(ExternalTransactionsPage));
  TransactionsSearchPage search(WidgetTester tester) =>
      tester.widget<TransactionsSearchPage>(find.byType(TransactionsSearchPage));

  testWidgets('Go to Transaction and Go to Candidate open the lists that hold the rows', (tester) async {
    var (MatchingFixture f, List<AiSuggestion> made) = await open(tester, (f) async => [await payment(f)]);
    await openMore(tester, made.single);
    expect(find.textContaining("Gadgethub · "), findsOneWidget);
    await tapKey(tester, "review-go-to-transaction");
    expect(bankList(tester).account.externalAccountPk, f.accountPk);
    expect(bankList(tester).scrollTo!.externalTransactionPk, made.single.externalPks.single);
    expect(find.byKey(ValueKey("external-row-" + made.single.externalPks.single)), findsOneWidget);
    await back(tester, ExternalTransactionsPage);

    await openMore(tester, made.single);
    await tapKey(tester, "review-go-to-candidate");
    expect(search(tester).initialFilters!.isClear(), true);
    expect(search(tester).scrollTo!.transactionPks, ["headphones"]);
    await back(tester, TransactionsSearchPage);
    expect(find.byKey(ValueKey("gemini-confirm-" + made.single.fingerprint)), findsOneWidget);
    expect(await dbWork(tester, () => f.db.select(f.db.externalMatchDecisions).get()), isEmpty);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('of several bank rows, the user picks the one to go to', (tester) async {
    var (_, List<AiSuggestion> made) = await open(tester, (f) async {
      await f.notify([
        MatchingFixture.row(daysAgo(5), -10.00, "INTEREST"),
        MatchingFixture.row(daysAgo(3), -1.50, "TAX ON IT"),
      ]);
      await f.cashcaval("interest", "Interest", -11.50, daysAgo(4));
      return [
        suggestion(f, ReconcileKind.group, [await f.external("INTEREST"), await f.external("TAX")],
            entries: ["t:interest"]),
      ];
    });
    await openMore(tester, made.single);
    expect(find.textContaining("2 Bank Transactions · "), findsOneWidget);
    await tapKey(tester, "review-go-to-transaction");
    expect(find.text("Which Bank Transaction?"), findsOneWidget);
    String tax = made.single.externalPks.last;
    // Equal rows differ by their day.
    for ((String, int) row in [(made.single.externalPks.first, 5), (tax, 3)]) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey("gemini-go-to-" + row.$1)),
          matching: find.text(externalDateText(daysAgo(row.$2))),
        ),
        findsOneWidget,
      );
    }
    await tapKey(tester, "gemini-go-to-" + tax);
    expect(bankList(tester).scrollTo!.externalTransactionPk, tax);
    await back(tester, ExternalTransactionsPage);

    // The only entry opens without a question.
    await openMore(tester, made.single);
    await tapKey(tester, "review-go-to-candidate");
    expect(search(tester).scrollTo!.transactionPks, ["interest"]);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('of several transactions, the user picks the one to go to', (tester) async {
    var (_, List<AiSuggestion> made) = await open(tester, (f) async {
      await f.notify([MatchingFixture.row(daysAgo(6), -19.30, "CITY PARKING")]);
      await f.cashcaval("parking-a", "Parking", -19.30, daysAgo(6));
      await f.cashcaval("parking-b", "Parking", -19.30, daysAgo(4));
      return [
        suggestion(f, ReconcileKind.duplicate, [await f.external("CITY PARKING")],
            entries: ["t:parking-a", "t:parking-b"]),
      ];
    });
    await openMore(tester, made.single);
    await tapKey(tester, "review-go-to-candidate");
    expect(find.text("Which Transaction?"), findsOneWidget);
    await tapKey(tester, "gemini-go-to-t:parking-a");
    expect(search(tester).scrollTo!.transactionPks, ["parking-a"]);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('two items of one receipt open the receipt without a question', (tester) async {
    var (_, List<AiSuggestion> made) = await open(tester, (f) async {
      await f.cashcaval("jacket", "Rain jacket", -219.20, daysAgo(30));
      await f.cashcaval("sneakers", "Sneakers", -173.06, daysAgo(30));
      await combineIntoComposite(f.db, ["jacket", "sneakers"], name: "Autumn order");
      await f.notify([MatchingFixture.row(daysAgo(9), 392.26, "PAYLINE REFUND")]);
      return [
        suggestion(f, ReconcileKind.refund, [await f.external("PAYLINE")], purchases: ["jacket", "sneakers"]),
      ];
    });
    await openMore(tester, made.single);
    await tapKey(tester, "review-go-to-candidate");
    expect(find.text("Which Transaction?"), findsNothing);
    expect(search(tester).scrollTo!.transactionPks, unorderedEquals(["jacket", "sneakers"]));
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('the candidate of a transfer is the bank row of the other account', (tester) async {
    late ExternalAccount savings;
    var (MatchingFixture f, List<AiSuggestion> made) = await open(tester, (f) async {
      savings = await f.db.externalAccountsDao.createAccount(
        walletPk: "savings",
        currency: "ron",
        name: "Northbank savings",
        kind: ExternalAccountKind.card,
        matchFrom: daysAgo(60),
      );
      ExternalSource source = await f.db.externalAccountsDao
          .sourceOfKind(savings.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
      await f.notify([MatchingFixture.row(daysAgo(3), -500, "TO SAVINGS")]);
      f.notifications = source;
      await f.notify([MatchingFixture.row(daysAgo(3), 500, "FROM CARD")], accountPk: savings.externalAccountPk);
      ExternalTransaction arrived = await (f.db.select(f.db.externalTransactions)
            ..where((x) => x.externalAccountFk.equals(savings.externalAccountPk)))
          .getSingle();
      // The leg of the other account comes first, as in an answer that starts from there.
      return [suggestion(f, ReconcileKind.transfer, [arrived, await f.external("TO SAVINGS")])];
    });
    await openMore(tester, made.single);
    await tapKey(tester, "review-go-to-transaction");
    expect(bankList(tester).account.externalAccountPk, f.accountPk);
    expect(bankList(tester).scrollTo!.externalTransactionPk, made.single.externalPks.last);
    await back(tester, ExternalTransactionsPage);

    await openMore(tester, made.single);
    await tapKey(tester, "review-go-to-candidate");
    expect(bankList(tester).account.externalAccountPk, savings.externalAccountPk);
    expect(bankList(tester).scrollTo!.externalTransactionPk, made.single.externalPks.first);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a cancelled payment without a transaction has no candidate', (tester) async {
    var (_, List<AiSuggestion> made) = await open(tester, (f) async {
      await f.notify([
        MatchingFixture.row(daysAgo(3), -75, "TICKETS"),
        MatchingFixture.row(daysAgo(3), 75, "REVERSAL"),
      ]);
      return [
        suggestion(f, ReconcileKind.cancelled, [await f.external("TICKETS"), await f.external("REVERSAL")]),
      ];
    });
    await openMore(tester, made.single);
    expect(find.byKey(const ValueKey("review-go-to-transaction")), findsOneWidget);
    expect(find.byKey(const ValueKey("review-go-to-candidate")), findsNothing);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a duplicate without a bank row has only its transactions to go to', (tester) async {
    var (_, List<AiSuggestion> made) = await open(tester, (f) async {
      await f.cashcaval("parking-a", "Parking", -19.30, daysAgo(6));
      await f.cashcaval("parking-b", "Parking", -19.30, daysAgo(6));
      return [
        suggestion(f, ReconcileKind.duplicate, const [], entries: ["t:parking-a", "t:parking-b"]),
      ];
    });
    await openMore(tester, made.single);
    expect(find.text("Entered Twice In Cashcaval"), findsOneWidget);
    expect(find.byKey(const ValueKey("review-go-to-transaction")), findsNothing);
    expect(find.byKey(const ValueKey("review-go-to-candidate")), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('of two equal transactions, the question marks the one that is linked', (tester) async {
    var (_, List<AiSuggestion> made) = await open(tester, (f) async {
      await f.notify([MatchingFixture.row(daysAgo(6), -19.30, "CITY PARKING")]);
      await f.cashcaval("parking-a", "Parking", -19.30, daysAgo(6));
      await f.cashcaval("parking-b", "Parking", -19.30, daysAgo(6));
      await linkExternal(f.db, (await f.external("CITY PARKING")).externalTransactionPk, entryRefOfKey("t:parking-a"));
      return [
        suggestion(f, ReconcileKind.duplicate, const [], entries: ["t:parking-b"], linked: "t:parking-a"),
      ];
    });
    await openMore(tester, made.single);
    await tapKey(tester, "review-go-to-candidate");
    Finder mark(String pk) => find.descendant(
        of: find.byKey(ValueKey("gemini-go-to-t:" + pk)), matching: find.textContaining("Linked"));
    expect(mark("parking-a"), findsOneWidget);
    expect(mark("parking-b"), findsNothing);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a transaction that is linked already is named as linked', (tester) async {
    var (_, List<AiSuggestion> made) = await open(tester, (f) async {
      AiSuggestion s = await payment(f, entered: -45);
      await linkExternal(f.db, s.externalPks.single, entryRefOfKey("t:headphones"));
      return [s];
    });
    await openMore(tester, made.single);
    expect(find.text("Go to Linked Transaction"), findsOneWidget);
    expect(find.text("Go to Candidate"), findsNothing);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a transaction edited on the way shows its new amount and day', (tester) async {
    var (MatchingFixture f, List<AiSuggestion> made) = await open(tester, (f) async => [await payment(f)]);
    expect(find.text("Same amount · 6 days apart"), findsOneWidget);
    await openMore(tester, made.single);
    await tapKey(tester, "review-go-to-candidate");
    await dbWork(
      tester,
      () => edit(f, "headphones", TransactionsCompanion(amount: const Value(-40), dateCreated: Value(daysAgo(20)))),
    );
    await back(tester, TransactionsSearchPage);
    expect(find.textContaining("Same amount"), findsNothing);
    expect(find.textContaining("Amount differs by "), findsOneWidget);
    expect(find.textContaining(" · same day"), findsOneWidget);
    expect(find.text("Link and correct"), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a card whose row was settled on the way goes, and one that was acted on stays', (tester) async {
    var (MatchingFixture f, List<AiSuggestion> made) = await open(
      tester,
      size: const Size(400, 2400),
      (f) async {
        AiSuggestion first = await payment(f);
        await f.notify([MatchingFixture.row(daysAgo(6), -19.30, "CITY PARKING")]);
        await f.cashcaval("parking", "Parking", -19.30, daysAgo(6));
        return [
          first,
          suggestion(f, ReconcileKind.link, [await f.external("CITY PARKING")], entries: ["t:parking"]),
        ];
      },
    );
    await tapKey(tester, "gemini-reject-" + made.last.fingerprint);
    expect(inCard(made.last, find.byKey(const ValueKey("review-card-more"))), findsNothing);
    await openMore(tester, made.first);
    await tapKey(tester, "review-go-to-transaction");
    await dbWork(tester, () => ignoreSeveral(f.db, made.first.externalPks));
    await back(tester, ExternalTransactionsPage);
    expect(find.byKey(ValueKey("gemini-card-" + made.first.fingerprint)), findsNothing);
    expect(find.byKey(ValueKey("gemini-outcome-" + made.last.fingerprint)), findsOneWidget);
    expect(tester.takeException(), isNull);

    // The user can still undo what they did, so the store forgets the suggestion only when the page opens again.
    expect((await store.pending(f.accountPk)).single.fingerprint, made.first.fingerprint);
    await back(tester, AiSuggestionsPage);
    await tester.tap(find.text("open"));
    await settleLong(tester);
    expect(find.byKey(ValueKey("gemini-card-" + made.first.fingerprint)), findsNothing);
    expect(await store.pending(f.accountPk), isEmpty);
    await dismissSnackbars(tester);
  });

  testWidgets('a duplicate whose amounts no longer agree goes', (tester) async {
    var (MatchingFixture f, List<AiSuggestion> made) = await open(tester, (f) async {
      await f.cashcaval("parking-a", "Parking", -19.30, daysAgo(6));
      await f.cashcaval("parking-b", "Parking", -19.30, daysAgo(6));
      return [
        suggestion(f, ReconcileKind.duplicate, const [], entries: ["t:parking-a", "t:parking-b"]),
      ];
    });
    await openMore(tester, made.single);
    await tapKey(tester, "review-go-to-candidate");
    await tapKey(tester, "gemini-go-to-t:parking-b");
    await dbWork(tester, () => edit(f, "parking-b", const TransactionsCompanion(amount: Value(-21.30))));
    await back(tester, TransactionsSearchPage);
    expect(find.byKey(ValueKey("gemini-card-" + made.single.fingerprint)), findsNothing);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  test('a suggestion of several rows fits only while their amounts agree', () async {
    MatchingFixture f = MatchingFixture();
    await f.setUp(matchFrom: daysAgo(60));
    addTearDown(f.tearDown);
    await f.notify([
      MatchingFixture.row(daysAgo(5), -10, "INTEREST"),
      MatchingFixture.row(daysAgo(5), -1.50, "TAX ON IT"),
      MatchingFixture.row(daysAgo(4), -50, "FRESHMART"),
      MatchingFixture.row(daysAgo(3), -84, "GREEN MARKET"),
    ]);
    await f.cashcaval("interest", "Interest", -11.50, daysAgo(4));
    await f.cashcaval("bread", "Bread", -30, daysAgo(4));
    await f.cashcaval("soap", "Soap", -20, daysAgo(4));
    await f.cashcaval("market", "Market", -84, daysAgo(3), wallet: "cash");
    Map<String, AiSuggestion> made = {
      "interest": suggestion(f, ReconcileKind.group, [await f.external("INTEREST"), await f.external("TAX")],
          entries: ["t:interest"]),
      "soap": suggestion(f, ReconcileKind.split, [await f.external("FRESHMART")], entries: ["t:bread", "t:soap"]),
      "market": suggestion(f, ReconcileKind.wrongAccount, [await f.external("GREEN MARKET")], others: ["t:market"]),
    };
    for (MapEntry<String, AiSuggestion> s in made.entries) {
      expect(await applicableSuggestions(f.db, f.account, [s.value]), [s.value], reason: s.key);
      await edit(f, s.key, const TransactionsCompanion(amount: Value(-1)));
      expect(await applicableSuggestions(f.db, f.account, [s.value]), isEmpty, reason: s.key);
    }
  });

  testWidgets('a card that another page rejected goes, and a cleared answer too', (tester) async {
    var (MatchingFixture f, List<AiSuggestion> made) = await open(tester, (f) async {
      AiSuggestion first = await payment(f);
      await f.notify([MatchingFixture.row(daysAgo(6), -19.30, "CITY PARKING")]);
      await f.cashcaval("parking", "Parking", -19.30, daysAgo(6));
      return [
        first,
        suggestion(f, ReconcileKind.link, [await f.external("CITY PARKING")], entries: ["t:parking"]),
      ];
    }, size: const Size(400, 2400));
    await openMore(tester, made.first);
    await tapKey(tester, "review-go-to-transaction");
    await store.reject(made.last);
    await back(tester, ExternalTransactionsPage);
    expect(find.byKey(ValueKey("gemini-card-" + made.last.fingerprint)), findsNothing);

    await openMore(tester, made.first);
    await tapKey(tester, "review-go-to-transaction");
    await store.clear(f.accountPk);
    await back(tester, ExternalTransactionsPage);
    expect(find.byKey(ValueKey("gemini-card-" + made.first.fingerprint)), findsNothing);
    expect(find.byKey(const ValueKey("ai-suggestions-clear")), findsNothing);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('the page of all accounts reads the cards of each one again', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    late AiSuggestion card, savings;
    await dbWork(tester, () async {
      ExternalAccount other = await f.db.externalAccountsDao.createAccount(
        walletPk: "savings",
        currency: "ron",
        name: "Northbank savings",
        kind: ExternalAccountKind.card,
        matchFrom: daysAgo(60),
      );
      card = await payment(f);
      await answer(f.accountPk, [card]);
      f.notifications = await f.db.externalAccountsDao
          .sourceOfKind(other.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
      await f.notify([MatchingFixture.row(daysAgo(3), 12.40, "INTEREST")], accountPk: other.externalAccountPk);
      await f.cashcaval("saved", "Savings interest", 12.40, daysAgo(3), wallet: "savings");
      ExternalTransaction row = await (f.db.select(f.db.externalTransactions)
            ..where((x) => x.externalAccountFk.equals(other.externalAccountPk)))
          .getSingle();
      savings =
          suggestion(f, ReconcileKind.link, [row], entries: ["t:saved"], accountPk: other.externalAccountPk);
      await answer(other.externalAccountPk, [savings]);
    });
    await pumpAndPush(tester, const AiSuggestionsPage(externalAccountPk: null), size: const Size(400, 2400));
    expect(find.textContaining("Same amount"), findsNWidgets(2));
    await openMore(tester, savings);
    await tapKey(tester, "review-go-to-candidate");
    expect(search(tester).initialFilters!.isClear(), true);
    expect(search(tester).scrollTo!.transactionPks, ["saved"]);
    // The open page reads again after each write, which needs a frame in between.
    await dbWork(tester, () => edit(f, "headphones", const TransactionsCompanion(amount: Value(-40))));
    await settleLong(tester, rounds: 2);
    await dbWork(tester, () => edit(f, "saved", const TransactionsCompanion(amount: Value(12))));
    await back(tester, TransactionsSearchPage);
    expect(find.textContaining("Amount differs by "), findsNWidgets(2));
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a transaction without a name goes by its category in the question', (tester) async {
    var (_, List<AiSuggestion> made) = await open(tester, (f) async {
      await f.notify([MatchingFixture.row(daysAgo(3), -50, "FRESHMART")]);
      await f.cashcaval("food", "", -30, daysAgo(3));
      await f.cashcaval("ride", "", -20, daysAgo(3), category: "transport");
      return [
        suggestion(f, ReconcileKind.split, [await f.external("FRESHMART")], entries: ["t:food", "t:ride"]),
      ];
    });
    await openMore(tester, made.single);
    await tapKey(tester, "review-go-to-candidate");
    for ((String, String) row in [("food", "Food"), ("ride", "Transport")]) {
      expect(
        find.descendant(of: find.byKey(ValueKey("gemini-go-to-t:" + row.$1)), matching: find.text(row.$2)),
        findsOneWidget,
      );
    }
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('the buttons share a row with ⋮ at its end, 360 dp wide at text scale $scale', (tester) async {
      var (_, List<AiSuggestion> made) = await open(
        tester,
        (f) async => [await payment(f, entered: -45)],
        size: const Size(360, 1600),
        textScale: scale,
      );
      AiSuggestion s = made.single;
      Rect card = tester.getRect(find.byKey(ValueKey("gemini-card-" + s.fingerprint)));
      Finder buttons = inCard(s, find.byType(Button));
      expect(buttons, findsNWidgets(2));
      expect([for (Button b in tester.widgetList<Button>(buttons)) b.fontSize], [14, 14]);
      Rect link = tester.getRect(buttons.first);
      Rect reject = tester.getRect(buttons.last);
      Rect more = tester.getRect(inCard(s, find.byKey(const ValueKey("review-card-more"))));
      expect(link.width, closeTo(reject.width, 0.1));
      expect(reject.left, greaterThan(link.right));
      expect(more.left, greaterThanOrEqualTo(reject.right));
      expect(more.right, lessThanOrEqualTo(card.right));
      expect(more.center.dy, closeTo(reject.center.dy, 1));
      expect(tester.takeException(), isNull);
      await openMore(tester, s);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  }
}
