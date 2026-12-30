import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/aiReconcileFlow.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/aiReconcileDiagnostics.dart';
import 'package:budget/struct/external/aiSuggestionActions.dart';
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/reconcileConversation.dart';
import 'package:budget/struct/external/reconcileFits.dart';
import 'package:budget/struct/external/reconcileLookup.dart';
import 'package:budget/struct/external/reconcilePairs.dart' show ReconcileBreakdown;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/reconcile_case.dart';
import 'helpers/review_harness.dart' show daysAgo;
import 'helpers/statement_harness.dart' show setUpStatementTests;

// The conversation with Gemini about unlinked rows (EA10, docs/features/external-accounts.md §7.8): what the first
// message and the fetched rows hold, how the device checks a report, the rounds, and what a confirmation writes.
// Data is invented, and a script stands in for Gemini.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpAll(setUpStatementTests);

  AiRequest requestOf(ReconcileScribe scribe) => buildReconcileConversation(scribe, model: "gemini-flash-lite-latest");

  Future<ReconcileAnswer> holdWhole(ReconcileCase subject, ScriptedModel model,
          {List<(AiTurn, AiFunctionResults)>? turns, bool hidden = true}) {
    ReconcileScribe scribe = ReconcileScribe(subject, hidden: hidden);
    ReconcileConversation conversation = ReconcileConversation(requestOf(scribe), scribe);
    return conversation.run(converse: model.converse).whenComplete(() => turns?.addAll(conversation.turns));
  }

  Future<List<ReconcileFinding>> hold(ReconcileCase subject, ScriptedModel model,
          {List<(AiTurn, AiFunctionResults)>? turns, bool hidden = true}) async =>
      (await holdWhole(subject, model, turns: turns, hidden: hidden)).findings;

  group('the first message', () {
    test('sums up both sides, lists the unlinked rows and what fits', () {
      CaseBuilder c = CaseBuilder();
      c.link(c.bank(1, -10.00, "KIOSK"), c.entry(1, -10.00, "Gum"));
      c.bank(20, -45.30, "FRESHMART, CENTRU");
      c.entry(20, -43.50, "Groceries");
      ReconcileScribe scribe = ReconcileScribe(c.build(difference: -1.80));
      expect(scribe.firstMessage[0], """
Account Card (RON), 2026-10-21 to 2026-11-30: the bank has 1 rows, sum -45.30. The app has 1 transactions, sum -43.50. The bank's balance minus the app's: -1.80.
Rows since 2025-12-01 can be fetched.

Unlinked bank rows, 1, sum -45.30:
id,date,amount,text
b2,2026-10-21,-45.30,"FRESHMART, CENTRU\"""");
      expect(scribe.firstMessage[1], contains("a2,2026-10-21,-43.50,Groceries"));
      expect(scribe.firstMessage[2], endsWith("b2 and a2: same digits in another order, 0 days apart"));
      expect(requestOf(scribe).functions.map((f) => f.name), [getTransactionsFunction, reportFunction, judgeFunction]);
    });

    test('shows an item with its receipt and what the bank printed for it', () {
      CaseBuilder c = CaseBuilder();
      LookupRow order = c.receipt(-70, "Autumn order", {"Jacket": -219.20, "Sneakers": -173.06});
      c.link(c.bank(-70, order.amount, "PAYLINE*MODASTORE"), order);
      c.bank(12, 173.06, "PAYLINE REFUND");
      String fits = ReconcileScribe(c.build()).firstMessage[2];
      expect(fits, contains("b2 gives back i2, bought 2026-07-23"));
      expect(fits, contains("a1,Card,2026-07-23,-392.26,Autumn order,b1,PAYLINE*MODASTORE,"));
      expect(fits, contains("i2,Card,2026-07-23,-173.06,Sneakers,,,a1"));
      expect(fits, isNot(contains("Jacket")), reason: "only what fits goes out");
    });

    test('hides names and long numbers, unless the user turned that off', () {
      CaseBuilder c = CaseBuilder(people: ["Tudor Sava"]);
      c.bank(10, -60.00, "Tudor Sava 0722123456");
      c.entry(10, -60.00, "Tudor pizza");
      String hidden = ReconcileScribe(c.build()).firstMessage.join("\n");
      expect(hidden, isNot(contains("Tudor")));
      expect(hidden, isNot(contains("0722123456")));
      expect(hidden, contains("Person 1 pizza"));
      String shown = ReconcileScribe(c.build(), hidden: false).firstMessage.join("\n");
      expect(shown, contains("Tudor Sava 0722123456"));
      expect(requestOf(ReconcileScribe(c.build())).instructions, contains("Names of people are hidden"));
      expect(requestOf(ReconcileScribe(c.build(), hidden: false)).instructions,
          isNot(contains("Names of people are hidden")));
    });

    test('leaves out what the user rejected before', () {
      CaseBuilder c = CaseBuilder();
      LookupRow bank = c.bank(10, -24.03, "GYM TITAN");
      LookupRow entry = c.entry(10, -24.03, "Haircut");
      expect(c.build().fits, hasLength(1));
      Set<String> rejected = {reconcileFingerprint(ReconcileKind.link, [bank.key, entry.key])};
      ReconcileCase subject = c.build(rejected: rejected);
      expect(subject.fits, isEmpty);
      expect(ReconcileScribe(subject).firstMessage, hasLength(2));
      expect(subject.problemsOf(ReconcileFinding.listFrom([finding("same_payment", ["b1"], ["a1"])])),
          {0: "the user turned this down before"});
    });
  });

  group('the check of a report', () {
    late CaseBuilder c;
    setUp(() {
      c = CaseBuilder();
      c.link(c.bank(1, -30.00, "HOUSE DEPOT"), c.entry(1, -30.00, "Lamp")); // b1 a1
      c.bank(10, -100.00, "FRESHMART"); // b2
      c.bank(11, 40.00, "PAYLINE REFUND"); // b3
      c.entry(10, -60.00, "Groceries"); // a2
      c.entry(10, -40.00, "Soap"); // a3
      c.entry(2, -30.00, "Lamp"); // a4
      c.receipt(-20, "Order", {"Pan": -40.00, "Towels": -20.00}); // a5: i1, i2
      c.receipt(-30, "Order", {"Cup": -25.00, "Bowl": -5.00}); // a6: i3, i4
      c.other(10, -100.00, "Food"); // o1
    });

    String? problem(String kind, List<String> banks, List<String> entries) => c
        .build(known: (row) => !row.id.startsWith(RegExp("a[56]")))
        .problemsOf(ReconcileFinding.listFrom([finding(kind, banks, entries)]))[0];

    test('accepts what the rows allow', () {
      expect(problem("same_payment", ["b2"], ["a2", "a3"]), isNull);
      expect(problem("same_payment", ["b2"], ["a2"]), isNull, reason: "one row on each side can have another amount");
      expect(problem("duplicate", [], ["a1", "a4"]), isNull);
      expect(problem("other_account", ["b2"], ["o1"]), isNull);
      expect(problem("refund", ["b3"], ["i1"]), isNull);
      expect(problem("refund", ["b3"], ["i1", "i2"]), isNull, reason: "less can come back than was paid");
      expect(problem("refund", ["b3"], ["a5"]), isNull);
    });

    test('names what is wrong', () {
      expect(problem("same_payment", ["b9"], ["a2"]), "no row has the ID b9");
      expect(problem("same_payment", ["b1"], ["a2"]), "b1 isn't an unlinked row of an account in question");
      expect(problem("same_payment", ["b2"], ["a1"]), "a1 isn't an unlinked row of an account in question");
      expect(problem("same_payment", ["b2"], ["a2", "a4"]),
          "the bank rows add up to -100.00 and the app transactions to -90.00");
      expect(problem("same_payment", ["b2"], []), contains("needs one row on one side"));
      expect(problem("same_payment", ["a2"], ["a3"]), "bank_ids can hold only bank rows");
      expect(problem("duplicate", [], ["a2", "a3"]), "the two amounts differ");
      expect(problem("duplicate", ["b2"], ["a1", "a4"]), "the bank row isn't the one of this payment");
      expect(problem("other_account", ["b2"], ["a2"]), contains("needs one bank row and one transaction"));
      expect(problem("refund", ["b2"], ["a5"]), contains("needs one bank row with a positive amount"));
      expect(problem("refund", ["b3"], ["i2"]), "40.00 came back, but this cost 20.00");
      expect(problem("refund", ["b3"], ["i1", "i3"]), contains("items of one receipt"));
      expect(problem("swap", ["b2"], ["a2"]), "unknown kind");
    });

    test('a row belongs to one finding, and an unsure finding takes none', () {
      ReconcileCase subject = c.build();
      expect(
        subject.problemsOf(ReconcileFinding.listFrom([
          finding("same_payment", ["b2"], ["a2"], confidence: 20),
          finding("same_payment", ["b2"], ["a3"], textFit: "unrelated"),
          finding("same_payment", ["b2"], ["a2", "a3"]),
          finding("other_account", ["b2"], ["o1"]),
        ])),
        {3: "b2 is already in the same_payment of b2 + a2 + a3, which the app keeps, so leave this one out"},
      );
    });

    test('an answer in another shape gives no findings', () {
      expect(ReconcileFinding.listFrom(null), isEmpty);
      expect(ReconcileFinding.listFrom(["b1", 3]), isEmpty);
      ReconcileFinding odd = ReconcileFinding.listFrom([{"kind": 3, "confidence": "high"}]).single;
      expect(odd.kind, isNull);
      expect(odd.sure, isFalse);
    });
  });

  group('links whose amounts differ', () {
    late CaseBuilder c;
    late LookupRow b1, a1;
    setUp(() {
      c = CaseBuilder();
      b1 = c.bank(10, -50.00, "FRESHMART");
      a1 = c.entry(10, -30.00, "Groceries");
      c.link(b1, a1);
    });

    List<String> lines(ReconcileCase subject) => ReconcileScribe(subject).firstMessage[2].split("\n");
    String? problem(ReconcileCase subject, String kind, List<String> banks, List<String> entries) =>
        subject.problemsOf(ReconcileFinding.listFrom([finding(kind, banks, entries)]))[0];

    test('the first message has them, with what would settle them', () {
      c.entry(11, -20.00, "Soap"); // a2
      c.entry(12, -50.00, "Weekly shopping"); // a3
      List<String> shown = lines(c.build(gaps: [a1]));
      expect(shown, containsAllInOrder([
        "b1 is linked to a1, but the amounts differ",
        "b1 = a1 + a2",
        "b1 and a3: same amount, 2 days apart",
      ]));
      expect(shown, contains("a1,Card,2026-10-11,-30.00,Groceries,b1,FRESHMART,"));
      expect(shown, contains("b1,Card,2026-10-11,-50.00,FRESHMART,a1,,"));
    });

    test('one that the user accepted is not asked about, and still counts in the difference', () {
      ReconcileCase subject = c.build(gaps: [a1], settledGaps: {a1.key});
      expect(subject.fits, isEmpty);
      expect(subject.isEmpty, isTrue);
      expect(problem(subject, "same_payment", ["b1"], ["a1"]), contains("isn't an unlinked row"));
      ReconcileBreakdown breakdown = subject.outcomeOf(const []).breakdown;
      expect((breakdown.gaps.count, breakdown.gaps.amount), (1, -20.00));
    });

    test('a finding corrects one, completes it, or gives the bank row another entry', () {
      c.entry(11, -20.00, "Soap"); // a2
      c.entry(12, -50.00, "Weekly shopping"); // a3
      ReconcileCase subject = c.build(gaps: [a1]);
      ReconcileOutcome of(List<String> entries) {
        expect(problem(subject, "same_payment", ["b1"], entries), isNull);
        return subject.outcomeOf(ReconcileFinding.listFrom([finding("same_payment", ["b1"], entries)]));
      }

      // What the shares add up to never changes: the bank's rows less Cashcaval's entries.
      double difference = -50.00 - (-30.00 - 20.00 - 50.00);
      for ((List<String>, ReconcileKind, double, double) expected in [
        (["a1"], ReconcileKind.link, -20.00, 70.00),
        (["a1", "a2"], ReconcileKind.split, 0, 50.00),
        (["a3"], ReconcileKind.link, 0, 50.00),
      ]) {
        ReconcileOutcome outcome = of(expected.$1);
        expect(outcome.suggestions.single.kind, expected.$2);
        expect(outcome.breakdown.corrected.amount, closeTo(expected.$3, 0.001));
        expect(outcome.breakdown.extra.amount, closeTo(expected.$4, 0.001));
        expect(outcome.breakdown.gaps.count, 0);
        expect(outcome.breakdown.unexplained(difference), closeTo(0, 0.001));
      }
      expect(subject.outcomeOf(const []).breakdown.unexplained(difference), closeTo(0, 0.001));
    });

    test('rows that do not add up to their entry are completed by another row', () {
      LookupRow b2 = c.bank(11, -10.00, "FRESHMART");
      LookupRow a2 = c.entry(11, -100.00, "Two visits");
      LookupRow b3 = c.bank(12, -60.00, "FRESHMART");
      c.link(b2, a2);
      c.link(b3, a2);
      c.bank(13, -30.00, "FRESHMART"); // b4
      ReconcileCase subject = c.build(gaps: [a2]);
      expect(lines(subject), containsAllInOrder([
        "a2 is linked to b2 + b3, which add up to -70.00",
        "a2 = b2 + b3 + b4",
      ]));
      expect(problem(subject, "same_payment", ["b2", "b3", "b4"], ["a2"]), isNull);
      expect(problem(subject, "same_payment", ["b4"], ["a2"]),
          "a2 is linked to b2 + b3, which has to be in the finding too");
      expect(problem(subject, "refund", ["b2"], ["a1"]), "a linked bank row can only be in a same_payment");
      expect(subject.unused(const []).map((fit) => fit.banks.length), [3],
          reason: "rows that don't add up are no finding by themselves");
    });

    test('other open questions go along, and alone they are enough to ask', () {
      c.link(c.bank(20, -12.00, "CAFE"), c.entry(20, -12.00, "Coffee"));
      ReconcileCase subject = c.build(questions: [
        (conflict: ExternalConflict.notConfirmed, bank: c.banks.last, entries: [c.entries.last]),
        (conflict: ExternalConflict.sourcesDisagree, bank: b1, entries: [a1]),
      ]);
      expect(subject.isEmpty, isFalse);
      expect(lines(subject), containsAllInOrder([
        "What the app asks the user about other rows:",
        "b2: the bank's complete lists don't have it",
        "b1: its sources report different data",
      ]));
      expect(lines(subject), contains("b2,Card,2026-10-21,-12.00,CAFE,a2,,"));
    });
  });

  group('several accounts', () {
    // Money that went from Savings through Card to Cash, which the user entered as one transfer past Card.
    CaseBuilder passing() {
      CaseBuilder c = CaseBuilder(people: ["Tudor Sava"]);
      c.link(c.bank(10, -300.00, "Tudor Sava", account: "Savings"),
          c.entry(10, -300.00, "To cash", account: "Savings", route: "Savings → Cash")); // b1 a1
      c.bank(10, 300.00, "Tudor Sava"); // b2
      c.bank(10, -200.00, "ATM CENTRU"); // b3
      c.bank(11, -100.00, "ATM CENTRU"); // b4
      c.other(10, 300.00, "To cash", route: "Savings → Cash"); // o1
      return c;
    }

    test('money that passed through an account is found with the transfer that proves it', () {
      ReconcileCase subject = passing().build(asked: {"Card"});
      expect(subject.fits.map((fit) => fit.reason), contains(FitReason.cancelsOut));
      String message = ReconcileScribe(subject).firstMessage.join("\n");
      expect(message, contains("b2 + b3 + b4 cancel out, 1 day apart, and the app has a1 between other accounts"));
      expect(message, contains("a1,Savings,2026-10-11,-300.00,To cash [Savings → Cash],b1,"));
      expect(message, contains("also those of Savings"));
      // No title has to fit, and the transfer that it names stays as it is.
      List<ReconcileFinding> found = ReconcileFinding.listFrom(
          [finding("pass_through", ["b2", "b3", "b4"], ["a1"], textFit: "unrelated")]);
      expect(subject.problemsOf(found), isEmpty);
      ReconcileOutcome outcome = subject.outcomeOf(found);
      expect(outcome.suggestions.single.kind, ReconcileKind.passThrough);
      expect(outcome.suggestions.single.entryKeys, isEmpty);
      expect(outcome.missing, isEmpty);
      expect(outcome.breakdown.missing.count, 0);
    });

    test('a transfer past an account leaves no hint that takes one half of it for a whole', () {
      CaseBuilder c = CaseBuilder();
      LookupRow out = c.bank(10, -700.00, "Move", account: "Savings"); // b1
      LookupRow into = c.bank(10, 700.00, "Move"); // b2
      LookupRow on = c.bank(11, -600.00, "Move"); // b3
      c.bank(10, -100.00, "Move"); // b4
      c.bank(10, 100.00, "Move", account: "Savings"); // b5
      c.entry(11, -600.00, "To cash", account: "Savings", route: "Savings → Cash"); // a1
      LookupRow cash = c.other(11, -600.00, "To cash", route: "Savings → Cash"); // o1
      ReconcileCase subject = c.build(guesses: [
        (kind: ExternalMatchKind.transferSuggested, bank: into, rows: [out]),
        (kind: ExternalMatchKind.otherAccountSuggested, bank: on, rows: [cash]),
      ]);
      Set<FitReason> reasons = {for (ReconcileFit fit in subject.fits) fit.reason};
      expect(reasons, containsAll([FitReason.cancelsOut, FitReason.sum]));
      expect(reasons, isNot(contains(FitReason.betweenAccounts)));
      expect(reasons, isNot(contains(FitReason.otherAccount)));
      String message = ReconcileScribe(subject).firstMessage.join("\n");
      expect(message, contains("cancel out, 1 day apart, and the app has a1 between other accounts"));
      expect(message, isNot(contains("one transfer")));
      expect(message, isNot(contains("of another account")));
    });

    test('rows that cancel out are a cancelled payment, unless another account has the other side', () {
      CaseBuilder c = CaseBuilder();
      c.bank(10, -33.72, "Zipride"); // b1
      c.bank(10, 33.72, "Zipride"); // b2
      c.bank(20, 140.00, "Tudor Sava"); // b3
      c.bank(20, -140.00, "ATM CENTRU"); // b4
      c.bank(15, -500.00, "Own account", account: "Savings"); // b5
      c.bank(15, 500.00, "Own account"); // b6
      c.bank(16, -500.00, "ATM CENTRU"); // b7
      ReconcileCase subject = c.build();
      expect({
        for (ReconcileFit fit in subject.fits)
          if (fit.reason == FitReason.cancelsOut)
            fit.banks.map((r) => r.id).join(" "): fit.evidence.map((r) => r.id).join(" "),
      }, {"b1 b2": "", "b3 b4": "", "b6 b7": "b5"});
      List<String> lines = ReconcileScribe(subject).firstMessage[2].split("\n");
      expect(lines, contains("b1 + b2 cancel out, 0 days apart"));
      expect(lines, contains("b6 + b7 cancel out, 1 day apart, and b5 of another account fits one of them"));
      List<ReconcileFinding> found = ReconcileFinding.listFrom([
        finding("pass_through", ["b1", "b2"], []),
        finding("pass_through", ["b3", "b4"], []),
        finding("pass_through", ["b6", "b7"], []),
      ]);
      expect(subject.problemsOf(found), {1: startsWith("no other account has the other side")});
      expect(subject.outcomesOf(found)["acc"]!.suggestions.map((s) => s.kind),
          [ReconcileKind.cancelled, ReconcileKind.passThrough]);
      // The user's Reject holds under either name.
      ReconcileCase turnedDown = c.build(rejected: {
        reconcileFingerprint(ReconcileKind.passThrough, [for (LookupRow r in subject.banks.take(2)) r.key]),
      });
      expect(turnedDown.problemsOf(ReconcileFinding.listFrom([finding("pass_through", ["b1", "b2"], [])])),
          {0: "the user turned this down before"});
    });

    test('money does not come back for a transfer', () {
      CaseBuilder c = CaseBuilder();
      c.link(c.bank(50, -300.00, "Own account"), c.entry(50, -300.00, "Move", route: "Card → Cash")); // b1 a1
      c.bank(5, 300.00, "Own account"); // b2
      ReconcileCase subject = c.build();
      expect(subject.fits.map((fit) => fit.reason), isNot(contains(FitReason.refund)));
      expect(subject.problemsOf(ReconcileFinding.listFrom([finding("refund", ["b2"], ["a1"])])),
          {0: "a transfer is no purchase that money can come back for"});
    });

    test('a pass-through has to come to nothing in one account', () {
      ReconcileCase subject = passing().build();
      String? problem(String kind, List<String> banks) =>
          subject.problemsOf(ReconcileFinding.listFrom([finding(kind, banks, [])]))[0];
      expect(problem("pass_through", ["b2", "b3"]), "these rows add up to 100.00, not to zero");
      expect(problem("pass_through", ["b2"]), "needs two or more bank rows of one account");
      expect(problem("transfer", ["b2", "b3"]), contains("needs a bank row of one account"));
    });

    test('a transfer between two accounts counts in both of them, and one that the app has is a payment', () {
      CaseBuilder c = CaseBuilder();
      c.bank(10, -500.00, "Tudor Sava"); // b1
      c.bank(11, 500.00, "Tudor Sava", account: "Savings"); // b2
      c.bank(20, -70.00, "Tudor Sava"); // b3
      c.bank(20, 70.00, "Tudor Sava", account: "Savings"); // b4
      c.entry(21, -70.00, "Move", route: "Card → Savings"); // a1
      ReconcileCase subject = c.build();
      expect(ReconcileScribe(subject).firstMessage[2], contains("b1 + b2: a transfer between two accounts? 1 day apart"));
      List<ReconcileFinding> found = ReconcileFinding.listFrom([
        finding("transfer", ["b1", "b2"], []),
        finding("transfer", ["b3", "b4"], []),
      ]);
      expect(subject.problemsOf(found),
          {1: "the app has this transfer already: report b3 and a1 as a same_payment"});
      Map<String, ReconcileOutcome> outcomes = subject.outcomesOf(found);
      expect(outcomes["acc"]!.suggestions.single.externalPks, ["e1", "e2"]);
      expect(outcomes["acc-Savings"]!.suggestions, isEmpty, reason: "a card for it stands once");
      expect(outcomes["acc"]!.breakdown.transfers.amount, -500.00);
      expect(outcomes["acc-Savings"]!.breakdown.transfers.amount, 500.00);
      expect(outcomes["acc-Savings"]!.missing, ["e4"]);
    });

    test('a finding has to be about an account in question, and the rows of others are only shown', () {
      ReconcileCase subject = passing().build(asked: {"Savings"});
      expect(subject.isEmpty, isTrue);
      expect(subject.problemsOf(ReconcileFinding.listFrom([finding("pass_through", ["b2", "b3", "b4"], [])])),
          {0: "none of these rows is of an account in question"});
      ReconcileCase both = passing().build();
      expect(ReconcileScribe(both).firstMessage[0], allOf(contains("Account Savings (RON)"), contains("id,account,date")));
      expect(both.problemsOf(ReconcileFinding.listFrom([finding("same_payment", ["b2"], ["a1"])]))[0], isNotNull);
    });

    test("the user's own name reads as the user, and what a bank prints for itself is no name", () async {
      CaseBuilder c = passing();
      String hidden = ReconcileScribe(c.build(ownNames: {"Tudor Sava"})).firstMessage.join("\n");
      expect(hidden, contains("carries their name: the user."));
      expect(hidden, contains("b2,Card,2026-10-11,300.00,the user"));
      expect(hidden, isNot(contains("Tudor")));
      expect(ReconcileScribe(c.build(ownNames: {"Tudor Sava"}), hidden: false).firstMessage.first,
          contains("carries their name: Tudor Sava."));
      expect(ReconcileScribe(c.build()).firstMessage.join("\n"), contains("Person 1"));
    });

    test("the matcher's guesses go along once", () {
      CaseBuilder c = CaseBuilder();
      LookupRow paid = c.bank(10, -33.72, "UBER"), back = c.bank(10, 33.72, "UBER");
      ReconcileCase subject = c.build(guesses: [
        (kind: ExternalMatchKind.pairSuggested, bank: paid, rows: [back]),
        (kind: ExternalMatchKind.pairSuggested, bank: back, rows: [paid]),
        (kind: ExternalMatchKind.markPaidSuggested, bank: paid, rows: const []),
      ]);
      List<String> lines = ReconcileScribe(subject).firstMessage[2].split("\n");
      expect(lines.where((line) => line.endsWith("cancel out")), ["b1 and b2 cancel out"]);
      expect(lines, contains("b1 pays a planned transaction"));
    });

    test('rows that the bank left out of its list explain a part of the difference', () {
      CaseBuilder c = CaseBuilder()..bank(10, 3000.00, "Deposit closing");
      ReconcileCase subject = c.build(difference: -2000.00, rowsOffBy: 5000.00);
      expect(ReconcileScribe(subject).firstMessage.first,
          contains("add up to 5000.00 more than its balances moved, so its list lacks rows"));
      ReconcileBreakdown breakdown = subject.outcomeOf(const []).breakdown;
      expect((breakdown.missing.amount, breakdown.lacking.amount), (3000.00, -5000.00));
      expect(breakdown.unexplained(-2000.00), 0);
    });
  });

  group('the rounds', () {
    test('Gemini fetches rows, corrects a report, and is asked once about the lines it left out', () async {
      CaseBuilder c = CaseBuilder();
      c.link(c.bank(-100, -500.00, "PAYLINE*MODASTORE"), c.entry(-100, -500.00, "Coat"));
      c.bank(10, 80.00, "PAYLINE PARTIAL REFUND"); // b2
      c.bank(20, -50.00, "FRESHMART"); // b3
      c.entry(20, -30.00, "Bread"); // a2
      c.entry(20, -20.00, "Soap"); // a3
      c.bank(25, -98.76, "PETROMAX"); // b4
      c.entry(25, 98.76, "Fuel"); // a4
      ScriptedModel model = ScriptedModel([
        [fetch({"source": "app", "text": "payline"})],
        [
          report([
            finding("refund", ["b2"], ["a1"]),
            finding("same_payment", ["b3"], ["a2", "a4"]),
          ])
        ],
        [report([finding("same_payment", ["b3"], ["a2", "a3"])])],
        [judge({1: 90})],
      ]);
      List<(AiTurn, AiFunctionResults)> turns = [];
      List<ReconcileFinding> found = await hold(c.build(), model, turns: turns);

      expect(model.only, [null, null, null, judgeFunction]);
      expect(turns[0].$2.single.$2, {
        "count": 1,
        "rows": "id,account,date,amount,text,linked_to,bank_text,item_of\n"
            "a1,Card,2026-06-23,-500.00,Coat,b1,PAYLINE*MODASTORE,",
      });
      expect(turns[1].$2.single.$2["problems"],
          ["Finding 2: the bank rows add up to -50.00 and the app transactions to 68.76"]);
      Map<String, Object?> line = (turns[2].$2.single.$2["not_used"]! as List).single;
      expect((line["line"], line["fit"]), (1, "b4 and a4: opposite sign, 0 days apart"));
      expect(line["rows"], [startsWith("b4 Card "), startsWith("a4 Card ")]);
      expect(turns[3].$2.single.$2, {"ok": true});
      expect([for (ReconcileFinding f in found) f.ids.join(" ")], ["b2 a1", "b3 a2 a3", "b4 a4"]);

      ReconcileOutcome outcome = c.build(difference: 0).outcomeOf(found);
      expect(outcome.suggestions.map((s) => s.kind), [ReconcileKind.refund, ReconcileKind.split, ReconcileKind.link]);
      expect(outcome.suggestions.first.purchaseKeys, ["1"]);
      expect(outcome.breakdown.refunds.amount, closeTo(80, 0.001));
      expect(outcome.breakdown.corrected.amount, closeTo(-197.52, 0.001));
      expect(outcome.missing, isEmpty);
    });

    test('a refusal counts the findings of the report that it answers', () async {
      CaseBuilder c = CaseBuilder();
      c.bank(10, -44.10, "FRESHMART"); // b1
      c.bank(20, -50.00, "PHARMA"); // b2
      c.entry(10, -44.10, "Groceries"); // a1
      c.entry(20, -30.00, "Medicine"); // a2
      c.entry(20, -15.00, "Vitamins"); // a3
      Map<String, Object?> right = finding("same_payment", ["b1"], ["a1"]);
      Map<String, Object?> wrong = finding("same_payment", ["b2"], ["a2", "a3"]);
      List<(AiTurn, AiFunctionResults)> turns = [];
      await hold(c.build(), ScriptedModel([
        [report([right, wrong])],
        // The first finding is one that the app has kept.
        [report([right, wrong])],
        [report(const [])],
      ]), turns: turns);
      expect([for (int i in [0, 1]) (turns[i].$2.single.$2["problems"]! as List).single],
          everyElement(startsWith("Finding 2: the bank rows add up to -50.00")));
    });

    test('amounts compare in the smallest unit of the account', () {
      CaseBuilder c = CaseBuilder();
      c.link(c.bank(9, -0.00012345, "COINHOUSE"), c.entry(9, -0.00012345, "Fee")); // b1 a1
      c.entry(10, -0.00012399, "Fee"); // a2
      List<ReconcileFinding> twice = ReconcileFinding.listFrom([finding("duplicate", [], ["a1", "a2"])]);
      expect(c.build(decimals: 8).problemsOf(twice), {0: "the two amounts differ"});
      expect(ReconcileScribe(c.build(decimals: 8)).firstMessage[1], contains("-0.00012399,Fee"));
    });

    test('a decision model judges the fits, and the text model adds what no fit covers', () async {
      CaseBuilder c = CaseBuilder();
      c.bank(10, -44.10, "FRESHMART"); // b1
      c.bank(20, -9.00, "KIOSK"); // b2
      c.bank(30, -70.00, "BOOKNOOK"); // b3
      c.entry(10, -44.10, "Groceries"); // a1
      c.entry(20, -9.00, "Haircut"); // a2
      c.entry(28, -95.00, "Three books"); // a3
      ReconcileCase subject = c.build();
      ScriptedModel model = ScriptedModel([
        [
          report([
            // It agrees on b1, is wrong about b2, and names a pair whose numbers say nothing.
            finding("same_payment", ["b1"], ["a1"], confidence: 70),
            finding("same_payment", ["b2"], ["a2"]),
            finding("same_payment", ["b3"], ["a3"]),
          ], advice: "Look at b2."),
        ],
      ]);
      ScriptedDecider decider = ScriptedDecider(
          (q) => q.contains("Groceries") ? 0.93 : q.contains("Three books") ? 0.81 : 0.04);
      ReconcileConversation conversation = ReconcileConversation(
          buildReconcileConversation(ReconcileScribe(subject), model: "text", decisionModel: "decision"),
          ReconcileScribe(subject));
      ReconcileAnswer answer = await conversation.run(converse: model.converse, decide: decider.decide);
      expect([for (ReconcileFinding f in answer.findings) (f.ids.join(" "), f.certainty)],
          [("b1 a1", 0.93), ("b3 a3", 0.81)]);
      expect(answer.advice, contains("KIOSK"));
      // The first questions are about the fits, the second about what the text model found besides.
      expect(decider.requests.map((r) => (r.model, r.questions!.length)), [("decision", 2), ("decision", 1)]);
      expect(decider.requests.first.questions!.first.text, allOf(
          startsWith("b1 and a1: same amount, 0 days apart\nb1 Card "), endsWith("the same payment?")));
      expect(model.only, [null], reason: "nothing is left to judge");
      expect(conversation.transcript, contains('"decisions"'));
    });

    test('two payments at one shop are neither asked about nor taken from a report', () async {
      CaseBuilder c = CaseBuilder();
      c.bank(10, -44.10, "ZIPRIDE"); // b1
      c.entry(11, -41.37, "ZipRide"); // a1
      c.bank(20, -31.25, "ZIPRIDE"); // b2
      c.entry(20, -31.00, "ZipRide"); // a2
      ReconcileCase subject = c.build();
      Map<String, Object?> two = finding("same_payment", ["b1"], ["a1"]);
      for (bool decides in [true, false]) {
        ScriptedModel model = ScriptedModel([[report([two, finding("same_payment", ["b2"], ["a2"])])]]);
        ScriptedDecider decider = ScriptedDecider((_) => 0.9);
        ReconcileConversation conversation = ReconcileConversation(
            buildReconcileConversation(ReconcileScribe(subject), model: "text", decisionModel: decides ? "decision" : null),
            ReconcileScribe(subject));
        ReconcileAnswer answer = await conversation.run(converse: model.converse, decide: decider.decide);
        expect([for (ReconcileFinding f in answer.findings) f.ids.join(" ")], ["b2 a2"]);
        expect(decider.requests.map((r) => r.questions!.length), [if (decides) 1]);
        expect(model.only, hasLength(1), reason: "the model doesn't have to correct it");
      }
      // The amounts of a linked pair are a question of their own.
      c.link(c.banks.first, c.entries.first);
      ReconcileCase linked = c.build(gaps: [c.entries.first]);
      expect(linked.joinsTwoPayments(ReconcileFinding.listFrom([two]).single), isFalse);
      expect(linked.fits.map((fit) => fit.reason), contains(FitReason.linkedGap));
    });

    test('without the decision model the text model judges, and without the text model there is no result', () async {
      CaseBuilder c = CaseBuilder();
      c.bank(10, -44.10, "FRESHMART");
      c.entry(10, -44.10, "Groceries");
      ReconcileConversation open() => ReconcileConversation(
          buildReconcileConversation(ReconcileScribe(c.build()), model: "text", decisionModel: "decision"),
          ReconcileScribe(c.build()));
      ScriptedModel model = ScriptedModel([
        [report(const [])],
        [judge({1: 80})],
      ]);
      ReconcileConversation conversation = open();
      ReconcileAnswer answer = await conversation.run(
          converse: model.converse, decide: (ScriptedDecider((_) => 1)..failsFrom = 0).decide);
      expect((answer.findings.single.certainty, conversation.isDecided), (0.8, false));
      expect(model.only, [null, judgeFunction]);

      for (int? decisionsFailFrom in [null, 0]) {
        await expectLater(
            open().run(
                converse: (ScriptedModel([])..failure = const AiException(AiErrorKind.unavailable)).converse,
                decide: (ScriptedDecider((_) => 1)..failsFrom = decisionsFailFrom).decide),
            throwsA(isA<AiException>().having((e) => e.kind, "kind", AiErrorKind.unavailable)));
      }
    });

    test('a report in which everything is wrong is none, and one with a right finding counts', () async {
      CaseBuilder c = CaseBuilder();
      c.bank(10, -44.10, "FRESHMART");
      c.entry(10, -44.10, "Groceries");
      c.bank(20, -9.00, "KIOSK");
      c.entry(20, -30.00, "Magazines");
      Future<ReconcileAnswer> held(List<List<AiFunctionCall>> rounds) => ReconcileConversation(
              buildReconcileConversation(ReconcileScribe(c.build()), model: "text", decisionModel: "decision"),
              ReconcileScribe(c.build()))
          .run(
              converse: (ScriptedModel(rounds)..failure = const AiException(AiErrorKind.quota)).converse,
              decide: ScriptedDecider((_) => 0.9).decide);
      Map<String, Object?> wrong = finding("same_payment", ["b1", "b2"], ["a2"]);
      await expectLater(held([[report([wrong], advice: "Look at the kiosk.")]]),
          throwsA(isA<AiException>().having((e) => e.kind, "kind", AiErrorKind.quota)));
      await expectLater(held(List.filled(reconcileRounds, [report([wrong])])),
          throwsA(isA<AiException>().having((e) => e.kind, "kind", AiErrorKind.malformedAnswer)));
      ReconcileAnswer answer = await held([[report([finding("same_payment", ["b2"], ["a2"]), wrong])]]);
      expect([for (ReconcileFinding f in answer.findings) f.ids.join(" ")], ["b1 a1", "b2 a2"]);
    });

    test('asking again keeps what the models answered, as far as it is the same question', () async {
      CaseBuilder c = CaseBuilder(people: ["Tudor Sava"]);
      c.bank(10, -44.10, "Tudor Sava");
      c.entry(10, -44.10, "Pizza");
      ReconcileCase subject = c.build();
      ReconcileConversation open({String model = "text", String decider = "decision", bool hidden = true}) {
        ReconcileScribe scribe = ReconcileScribe(subject, hidden: hidden);
        return ReconcileConversation(buildReconcileConversation(scribe, model: model, decisionModel: decider), scribe);
      }

      ScriptedDecider decider = ScriptedDecider((_) => 0.9);
      ReconcileConversation first = open();
      await expectLater(
          first.run(
              converse: (ScriptedModel([[fetch({"source": "bank"})]])..failure = const AiException(AiErrorKind.quota))
                  .converse,
              decide: decider.decide),
          throwsA(isA<AiException>()));
      expect(open().after(first), same(first), reason: "it goes on with the rows that it fetched");
      for (var (ReconcileConversation other, int turns, bool decided) in [
        (open(model: "text 2").after(first), 0, true),
        // The text model goes on where it stopped, with the rows that it fetched.
        (open(decider: "decision 2").after(first), 1, false),
        (open(hidden: false).after(first), 0, false),
      ]) {
        expect((other.turns.length, other.scribe.fetched, other.isDecided), (turns, turns, decided));
      }
      ScriptedModel model = ScriptedModel([[report(const [])]]);
      ReconcileAnswer answer =
          await open(model: "text 2").after(first).run(converse: model.converse, decide: decider.decide);
      expect((answer.findings.single.certainty, decider.requests.length), (0.9, 1));

      // Once the rounds are used up, the next conversation starts over with the same answers.
      ReconcileConversation used = open();
      await expectLater(
          used.run(
              converse: ScriptedModel(List.filled(reconcileRounds, [fetch({"source": "bank"})])).converse,
              decide: decider.decide),
          throwsA(isA<AiException>()));
      ReconcileConversation again = open().after(used);
      expect((again == used, again.turns.length, again.isDecided), (false, 0, true));
    });

    test('of two likely fits with one row, the exact one counts, then the one with the closer days', () async {
      CaseBuilder c = CaseBuilder();
      c.bank(10, -1500.00, "Own account"); // b1
      c.bank(40, -1500.00, "Own account"); // b2
      c.entry(11, -1500.00, "Move", route: "Card → Savings"); // a1
      c.entry(41, -1500.00, "Move", route: "Card → Savings"); // a2
      c.bank(50, -7000.00, "Own account"); // b3
      c.bank(50, 1000.00, "Own account"); // b4
      c.entry(51, -6000.00, "Move", route: "Card → Cash"); // a3 = b3 + b4, and close to b3
      ReconcileCase subject = c.build(ownNames: {"Own account"});
      ReconcileConversation conversation = ReconcileConversation(
          buildReconcileConversation(ReconcileScribe(subject), model: "text", decisionModel: "decision"),
          ReconcileScribe(subject));
      ScriptedDecider decider = ScriptedDecider((q) => q.contains("29 days")
          ? 0.94
          : q.contains("% apart")
              ? 0.99
              : 0.91);
      ReconcileAnswer answer =
          await conversation.run(converse: ScriptedModel([[report(const [])]]).converse, decide: decider.decide);
      expect([for (ReconcileFinding f in answer.findings) f.ids.join(" ")],
          unorderedEquals(["b1 a1", "b2 a2", "b3 b4 a3"]));
      expect(decider.requests.single.instructions, contains("between their own accounts: the user."));
    });

    test('the questions hide names as the conversation does', () {
      CaseBuilder c = CaseBuilder(people: ["Tudor Sava"]);
      c.bank(10, -40.00, "Tudor Sava");
      c.entry(10, -40.00, "Pizza Tudor");
      AiRequest of(bool hidden) => buildReconcileConversation(ReconcileScribe(c.build(), hidden: hidden),
              model: "text", decisionModel: "decision")
          .first!;
      expect(of(true).questions!.single.text, allOf(contains("Person 1"), isNot(contains("Tudor"))));
      expect(of(false).questions!.single.text, contains("Tudor Sava"));
      expect(of(true).instructions, isNot(contains("own name when")), reason: "no bank row has the user's name");
    });

    test('of two lines with one row, the surer one counts, and a no or an unknown line gives nothing', () async {
      CaseBuilder c = CaseBuilder();
      c.bank(10, -500.00, "To savings"); // b1
      c.bank(10, 500.00, "From card", account: "Savings"); // b2
      c.bank(11, 500.00, "Term deposit", account: "Savings"); // b3
      c.bank(20, -9.00, "Kiosk"); // b4
      c.entry(20, -9.00, "Haircut"); // a1
      ReconcileCase subject = c.build();
      ScriptedModel model = ScriptedModel([
        [report(const [])],
        [judge({1: null, 2: 90, 3: 60, 7: 99})],
      ]);
      List<(AiTurn, AiFunctionResults)> turns = [];
      List<ReconcileFinding> found = await hold(subject, model, turns: turns);
      expect([for (Map line in turns.first.$2.single.$2["not_used"]! as List) (line["fit"] as String).split(":").first],
          ["b4 and a1", "b1 + b2", "b1 + b3"]);
      expect([for (ReconcileFinding f in found) (f.kind, f.ids.join(" "), f.certainty)],
          [(FindingKind.transfer, "b1 b2", 0.9)]);
      expect(model.only, [null, judgeFunction]);
    });

    test('a finding that Gemini is unsure of settles its line but gives no suggestion', () async {
      CaseBuilder c = CaseBuilder();
      c.bank(10, -24.03, "GYM TITAN");
      c.entry(10, -24.03, "Haircut");
      ScriptedModel model = ScriptedModel([
        [report([finding("same_payment", ["b1"], ["a1"], textFit: "unrelated")])],
      ]);
      List<ReconcileFinding> found = await hold(c.build(), model);
      expect(model.only, hasLength(1));
      expect(c.build().outcomeOf(found).suggestions, isEmpty);
    });

    test('the last two rounds can only report, and what was right by then is kept', () async {
      CaseBuilder c = CaseBuilder();
      c.bank(10, -10.00, "KIOSK");
      c.entry(10, -10.00, "Gum");
      List<AiFunctionCall> search = [fetch({"source": "bank"})];
      ScriptedModel model = ScriptedModel([
        search, search, search, search,
        [report([finding("same_payment", ["b1"], ["a1"]), finding("same_payment", ["b7"], ["a1"])])],
        [report([finding("same_payment", ["b8"], ["a1"])])],
      ]);
      List<ReconcileFinding> found = await hold(c.build(), model);
      expect(model.only, [null, null, null, null, reportFunction, reportFunction]);
      expect(found.single.ids, ["b1", "a1"]);
    });

    test('an answer in words is followed by a round that has to report', () async {
      CaseBuilder c = CaseBuilder()..bank(10, -10.00, "KIOSK");
      ScriptedModel model = ScriptedModel([[], [report([])]]);
      expect(await hold(c.build(), model), isEmpty);
      expect(model.only, [null, reportFunction]);
    });

    test('without any report, the answer can not be read', () async {
      CaseBuilder c = CaseBuilder()..bank(10, -10.00, "KIOSK");
      ScriptedModel model = ScriptedModel(List.filled(reconcileRounds, [fetch({"source": "bank"})]));
      await expectLater(
        hold(c.build(), model),
        throwsA(isA<AiException>()
            .having((e) => e.kind, "kind", AiErrorKind.malformedAnswer)
            .having((e) => jsonDecode(e.answer!), "answer", hasLength(reconcileRounds))),
      );
    });

    test('advice comes back with the names and the texts of the rows, whatever language it is in', () async {
      CaseBuilder c = CaseBuilder(people: ["Tudor Sava"]);
      c.bank(10, -60.00, "Tudor Sava · transfer");
      ScriptedModel model = ScriptedModel([
        [report(const [], advice: " Ask Person 1 about b1. Person 7 and b99 are unknown. ")],
      ]);
      ReconcileAnswer answer = await holdWhole(c.build(), model);
      expect(answer.advice, "Ask Tudor Sava about Tudor Sava · transfer. Person 7 and b99 are unknown.");
      expect(buildReconcileConversation(ReconcileScribe(c.build()), model: "m", language: "ro").instructions,
          contains("language with the code ro"));
      // Without any, there is nothing to show.
      expect((await holdWhole(c.build(), ScriptedModel([[report(const [], advice: "  ")]]))).advice, isNull);
    });

    test('what was found before a call fails is kept, and a call that fails first is an error', () async {
      CaseBuilder c = CaseBuilder();
      c.bank(10, -10.00, "KIOSK");
      c.entry(10, -10.00, "Gum");
      c.bank(20, -20.00, "CAFE");
      c.entry(20, -20.00, "Coffee");
      ScriptedModel model = ScriptedModel([
        [report([finding("same_payment", ["b1"], ["a1"])], advice: "Look at the cafe.")],
      ])..failure = const AiException(AiErrorKind.quota);
      ReconcileAnswer answer = await holdWhole(c.build(), model);
      expect(answer.findings.single.ids, ["b1", "a1"]);
      expect(answer.advice, "Look at the cafe.");
      await expectLater(holdWhole(c.build(), ScriptedModel(const [])..failure = const AiException(AiErrorKind.quota)),
          throwsA(isA<AiException>()));
    });

    test('a conversation that was cut off before a report goes on where it stopped', () async {
      CaseBuilder c = CaseBuilder()..bank(10, -10.00, "KIOSK");
      ReconcileScribe scribe = ReconcileScribe(c.build());
      ReconcileConversation conversation = ReconcileConversation(requestOf(scribe), scribe);
      ScriptedModel cutOff = ScriptedModel([
        [fetch({"source": "bank"})],
      ])..failure = const AiException(AiErrorKind.unavailable);
      await expectLater(conversation.run(converse: cutOff.converse), throwsA(isA<AiException>()));
      expect((conversation.turns.length, conversation.isOver), (1, false));
      ScriptedModel later = ScriptedModel([[report(const [])]]);
      expect((await conversation.run(converse: later.converse)).findings, isEmpty);
      expect((conversation.turns.length, scribe.fetched, conversation.isOver), (2, 1, true));
    });

    test('a report without a list of findings is asked for again', () async {
      CaseBuilder c = CaseBuilder()..bank(10, -10.00, "KIOSK");
      List<(AiTurn, AiFunctionResults)> turns = [];
      ScriptedModel model = ScriptedModel([
        [const AiFunctionCall(id: "r", name: reportFunction, arguments: {})],
        [report(const [])],
      ]);
      expect(await hold(c.build(), model, turns: turns), isEmpty);
      expect(turns.first.$2.single.$2["error"], isNotNull);
      expect(model.only, hasLength(2));
    });

    test('the rows that can be fetched have a limit over the whole conversation', () {
      CaseBuilder c = CaseBuilder();
      for (int i = 0; i < 450; i++) {
        c.bank(-10, -1.00 - i, "KIOSK");
      }
      ReconcileScribe scribe = ReconcileScribe(c.build(known: (_) => false));
      for (int i = 0; i < 4; i++) {
        expect(scribe.getTransactions({"source": "bank"})["note"], isNotNull);
      }
      expect(scribe.fetched, reconcileFetchLimit);
      Map<String, Object?> refused = scribe.getTransactions({"source": "bank", "min_amount": 5, "max_amount": 5});
      expect(refused["rows"], isNull);
      expect(refused["note"], contains("No more rows"));
      expect(scribe.getTransactions({"source": "savings"})["error"], isNotNull);
    });

    test('fetched rows hide names too, and are found by the placeholder', () {
      CaseBuilder c = CaseBuilder(people: ["Tudor Sava"]);
      c.bank(-10, -60.00, "Tudor Sava · transfer");
      Map<String, Object?> answer =
          ReconcileScribe(c.build(known: (_) => false)).getTransactions({"source": "bank", "text": "person 1"});
      expect(answer["count"], 1);
      expect(answer["rows"], contains("Person 1 · transfer"));
      expect(jsonEncode(answer), isNot(contains("Tudor")));
    });
  });

  group('in the database', () {
    late MatchingFixture f;
    setUp(() async {
      f = MatchingFixture();
      await f.setUp(matchFrom: daysAgo(400));
    });
    tearDown(() => f.tearDown());

    Future<ExternalAccount> account() async => (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
    Future<ReconcileCase> load() async => loadReconcileCase(f.db, [await account()]);
    String idOf(ReconcileCase subject, String text) =>
        subject.rows.byId.values.firstWhere((row) => row.text.toLowerCase().contains(text.toLowerCase())).id;

    // Asks about the account, with `findings` as the only report, and returns the stored suggestions.
    Future<List<AiSuggestion>> ask(
        ReconcileCase subject, List<Map<String, Object?>> findings) async {
      AiSuggestionStore store = AiSuggestionStore(storage: MemorySuggestionStorage());
      ReconcileScribe scribe = ReconcileScribe(subject);
      ScriptedModel model = ScriptedModel([[report(findings)], [report(const [])]]);
      await sendReconcileConversation(ReconcileConversation(requestOf(scribe), scribe),
          converse: model.converse, store: store);
      List<AiSuggestion> stored = await store.pending(f.accountPk);
      expect(await applicableSuggestions(f.db, await account(), stored), hasLength(stored.length));
      return stored;
    }

    test('a wrong amount: linking gives the entry the amount of the bank', () async {
      await f.notify([MatchingFixture.row(daysAgo(5), -45.30, "FRESHMART")]);
      await f.cashcaval("food", "Groceries", -43.50, daysAgo(5));
      await f.run();
      ReconcileCase subject = await load();
      expect(subject.banks, hasLength(1), reason: "a row that the matcher has a proposal for is in question too");
      AiSuggestion s = (await ask(subject, [
        finding("same_payment", [idOf(subject, "FRESHMART")], [idOf(subject, "Groceries")])
      ]))
          .single;
      await confirmLinkSuggestion(f.db, s);
      Transaction corrected = await f.db.getTransactionFromPk("food");
      expect(corrected.amount, -45.30);
      expect((await f.decisionOf("FRESHMART"))!.entryRef!.transactionPk, "food");
    });

    test('at a shop where the user pays often, only a payment in another currency can have any close amount', () async {
      await f.notify([
        MatchingFixture.row(daysAgo(5), -45.30, "ZIPRIDE"),
        MatchingFixture.row(daysAgo(12), -83.20, "ZIPRIDE", originalAmount: -16.40, originalCurrency: "eur"),
        MatchingFixture.row(daysAgo(20), -12.00, "ZIPRIDE"),
      ]);
      await f.cashcaval("home", "ZipRide", -42.17, daysAgo(4));
      await f.cashcaval("airport", "ZipRide", -80.05, daysAgo(11));
      await f.run();
      ReconcileCase subject = await load();
      expect([
        for (ReconcileFit fit in subject.fits)
          if (fit.reason == FitReason.closeAmount) (fit.banks.single.amount, fit.entries.single.amount),
      ], [(-83.20, -80.05)]);
    });

    test('a wrong sign: the income becomes an expense', () async {
      await f.notify([MatchingFixture.row(daysAgo(5), -98.76, "PETROMAX")]);
      await f.cashcaval("fuel", "Fuel", 98.76, daysAgo(5));
      ReconcileCase subject = await load();
      AiSuggestion s = (await ask(subject, [
        finding("same_payment", [idOf(subject, "PETROMAX")], [idOf(subject, "Fuel")])
      ]))
          .single;
      await confirmLinkSuggestion(f.db, s);
      Transaction corrected = await f.db.getTransactionFromPk("fuel");
      expect((corrected.amount, corrected.income), (-98.76, false));
    });

    test('a payment entered in parts becomes one receipt that the bank row links', () async {
      await f.notify([MatchingFixture.row(daysAgo(5), -50.00, "FRESHMART")]);
      await f.cashcaval("bread", "Bread", -30.00, daysAgo(5));
      await f.cashcaval("soap", "Soap", -20.00, daysAgo(5));
      ReconcileCase subject = await load();
      AiSuggestion s = (await ask(subject, [
        finding("same_payment", [idOf(subject, "FRESHMART")], [idOf(subject, "Bread"), idOf(subject, "Soap")])
      ]))
          .single;
      expect(s.kind, ReconcileKind.split);
      await confirmSplitSuggestion(f.db, s);
      CashcavalEntryRef linked = (await f.decisionOf("FRESHMART"))!.entryRef!;
      expect((await resolveEntry(f.db, linked))!.total, -50.00);
      expect((await itemsOf(f.db, linked.compositePk!)).map((t) => t.name), unorderedEquals(["Bread", "Soap"]));
    });

    test('a refund for an item of an old receipt is linked to that item', () async {
      await f.cashcaval("jacket", "Jacket", -219.20, daysAgo(200));
      await f.cashcaval("sneakers", "Sneakers", -173.06, daysAgo(200));
      await combineIntoComposite(f.db, ["jacket", "sneakers"], name: "Autumn order");
      await f.notify([MatchingFixture.row(daysAgo(5), 173.06, "PAYLINE REFUND")]);
      ReconcileCase subject = await load();
      LookupRow order = subject.rows.byId[idOf(subject, "Autumn order")]!;
      expect([for (LookupRow item in order.items) item.text], unorderedEquals(["Jacket", "Sneakers"]));
      expect(ReconcileScribe(subject).firstMessage.last, contains("gives back ${idOf(subject, "Sneakers")}"));

      AiSuggestion s = (await ask(subject, [
        finding("refund", [idOf(subject, "PAYLINE")], [idOf(subject, "Sneakers")], textFit: "unclear")
      ]))
          .single;
      expect(s.purchaseKeys, ["sneakers"]);
      expect(AiSuggestion.fromJson(jsonDecode(jsonEncode(s.toJson())))!.fingerprint, s.fingerprint);
      String? added = await addRefundAndLink(f.db, s.externalPks.single, s.purchaseKeys.single);
      Transaction refund = await f.db.getTransactionFromPk(added!);
      expect((refund.linkedTransactionFk, refund.amount), ("sneakers", 173.06));
      expect(await applicableSuggestions(f.db, await account(), [s]), isEmpty, reason: "the bank row is settled");
    });

    test('a link whose amounts differ can be corrected, completed or moved', () async {
      for (String way in ["correct", "complete", "move"]) {
        String shop = "SHOP$way";
        await f.notify([MatchingFixture.row(daysAgo(5), -50.00, shop)]);
        await f.cashcaval("$way-1", "$way first", -30.00, daysAgo(5));
        if (way != "correct") {
          await f.cashcaval("$way-2", "$way second", way == "move" ? -50.00 : -20.00, daysAgo(5));
        }
        await linkExternal(
            f.db, (await f.external(shop)).externalTransactionPk, CashcavalEntryRef(transactionPk: "$way-1"));
      }
      ReconcileCase subject = await load();
      expect(subject.gaps, hasLength(3));
      List<AiSuggestion> stored = await ask(subject, [
        finding("same_payment", [idOf(subject, "shopcorrect")], [idOf(subject, "correct first")]),
        finding("same_payment", [idOf(subject, "shopcomplete")],
            [idOf(subject, "complete first"), idOf(subject, "complete second")]),
        finding("same_payment", [idOf(subject, "shopmove")], [idOf(subject, "move second")]),
      ]);
      expect(stored, hasLength(3));

      AiSuggestion of(ReconcileKind kind, String entry) =>
          stored.singleWhere((s) => s.kind == kind && s.entryKeys.contains("t:$entry"));
      await confirmLinkSuggestion(f.db, of(ReconcileKind.link, "correct-1"));
      expect((await f.db.getTransactionFromPk("correct-1")).amount, -50.00);

      await confirmSplitSuggestion(f.db, of(ReconcileKind.split, "complete-1"));
      CashcavalEntryRef receipt = (await f.decisionOf("shopcomplete"))!.entryRef!;
      expect((await resolveEntry(f.db, receipt))!.total, -50.00);

      await confirmLinkSuggestion(f.db, of(ReconcileKind.link, "move-2"));
      ExternalMatchDecision moved = (await f.decisionOf("shopmove"))!;
      expect(moved.entryRef!.transactionPk, "move-2");
      expect(moved.rejectedEntryRefs, contains("t:move-1"), reason: "the old link doesn't come back");
      expect((await f.db.getTransactionFromPk("move-1")).amount, -30.00);
      expect((await load()).gaps, isEmpty);
    });

    test('a difference that the user accepted is neither asked about nor changed', () async {
      await f.notify([MatchingFixture.row(daysAgo(5), -50.00, "FRESHMART")]);
      await f.cashcaval("food", "Groceries", -30.00, daysAgo(5));
      String bank = (await f.external("FRESHMART")).externalTransactionPk;
      await linkExternal(f.db, bank, CashcavalEntryRef(transactionPk: "food"));
      ReconcileCase asked = await load();
      List<AiSuggestion> stored = await ask(
          asked, [finding("same_payment", [idOf(asked, "freshmart")], [idOf(asked, "groceries")])]);
      await acceptDifference(f.db, bank);
      expect(await applicableSuggestions(f.db, await account(), stored), isEmpty);
      ReconcileCase subject = await load();
      expect(subject.gaps, isEmpty);
      expect(subject.isEmpty, isTrue);
      expect(subject.accounts.first.input.gaps, hasLength(1));
    });

    test('a pass-through is ignored, a cancelled payment is paired, and a transfer is created', () async {
      ExternalAccount savings = await f.db.externalAccountsDao.createAccount(
          walletPk: "savings", currency: "ron", name: "Northbank savings", kind: ExternalAccountKind.bankAccount,
          matchFrom: daysAgo(400));
      ExternalSource source = await f.db.externalAccountsDao
          .sourceOfKind(savings.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
      await f.notify([
        MatchingFixture.row(daysAgo(9), 140.00, "From savings"),
        MatchingFixture.row(daysAgo(9), -140.00, "ATM CENTRU"),
        MatchingFixture.row(daysAgo(7), -33.72, "ZIPRIDE"),
        MatchingFixture.row(daysAgo(7), 33.72, "ZIPRIDE"),
        MatchingFixture.row(daysAgo(5), -500.00, "To savings"),
      ]);
      await ExternalImporter(f.db).apply(ExternalImportRequest(
        accountPk: savings.externalAccountPk,
        sourcePk: source.externalSourcePk,
        rows: [
          MatchingFixture.row(daysAgo(5), 500.00, "From card"),
          MatchingFixture.row(daysAgo(9), -140.00, "To card"),
        ],
      ));
      ReconcileCase subject = await loadReconcileCase(f.db, [await account(), savings]);
      String id(double amount, String text) => subject.banks
          .firstWhere((r) => r.amount == amount && r.text.toLowerCase().contains(text)).id;
      List<AiSuggestion> stored = await ask(subject, [
        finding("pass_through", [id(140, "savings"), id(-140, "atm")], []),
        finding("pass_through", [id(-33.72, "zipride"), id(33.72, "zipride")], []),
        finding("transfer", [id(-500, "savings"), id(500, "card")], []),
      ]);
      expect(stored, hasLength(3));
      AiSuggestion of(ReconcileKind kind, String text) => stored.singleWhere((s) =>
          s.kind == kind && s.externalPks.any((pk) => pk == subject.rows.byId[id(text == "atm" ? -140 : -33.72, text)]!.key));

      await confirmPassThroughSuggestion(f.db, of(ReconcileKind.passThrough, "atm"));
      ExternalMatchDecision ignored = (await f.decisionOf("ATM CENTRU"))!;
      expect((ignored.kind, ignored.note), (ExternalDecisionKind.ignored, "Suggested by AI"));
      expect(await confirmCancelledSuggestion(f.db, of(ReconcileKind.cancelled, "zipride")), isTrue);
      expect((await loadLinkState(f.db, await account())).pairs, hasLength(2));
      expect(
          await confirmTransferSuggestion(f.db, stored.singleWhere((s) => s.kind == ReconcileKind.transfer),
              title: "Moved"),
          isTrue);
      expect([
        for (Transaction t in await f.db.select(f.db.transactions).get()) (t.walletFk, t.amount),
      ], unorderedEquals([("card", -500.00), ("savings", 500.00)]));
      ReconcileCase left = await loadReconcileCase(f.db, [await account(), savings]);
      expect(left.banks.map((r) => r.amount), [-140.00], reason: "the start of the way still needs its transaction");
      expect(await applicableSuggestions(f.db, await account(), stored), isEmpty);
    });

    test('a deleted purchase and a receipt among the parts no longer fit', () async {
      await f.notify([
        MatchingFixture.row(daysAgo(5), 40.00, "PAYLINE REFUND"),
        MatchingFixture.row(daysAgo(5), -50.00, "FRESHMART"),
      ]);
      await f.cashcaval("pan", "Pan", -40.00, daysAgo(50));
      await f.cashcaval("bread", "Bread", -30.00, daysAgo(5));
      await f.cashcaval("soap", "Soap", -20.00, daysAgo(5));
      ReconcileCase subject = await load();
      List<AiSuggestion> stored = await ask(subject, [
        finding("refund", [idOf(subject, "PAYLINE")], [idOf(subject, "Pan")]),
        finding("same_payment", [idOf(subject, "FRESHMART")], [idOf(subject, "Bread"), idOf(subject, "Soap")]),
      ]);
      expect(stored, hasLength(2));
      await (f.db.delete(f.db.transactions)..where((t) => t.transactionPk.equals("pan"))).go();
      await combineIntoComposite(f.db, ["bread", "soap"]);
      expect(await applicableSuggestions(f.db, await account(), stored), isEmpty);
    });

    test('a failed conversation keeps the earlier suggestions, and its turns can go to the developers', () async {
      await f.notify([MatchingFixture.row(daysAgo(5), -10.00, "KIOSK")]);
      ReconcileScribe scribe = ReconcileScribe(await load());
      AiSuggestionStore store = AiSuggestionStore(storage: MemorySuggestionStorage());
      ScriptedModel model = ScriptedModel(List.filled(reconcileRounds, [fetch({"source": "bank"})]));
      await expectLater(
        sendReconcileConversation(ReconcileConversation(requestOf(scribe), scribe),
          converse: model.converse, store: store),
        throwsA(isA<AiException>()),
      );
      expect(await store.runOf(f.accountPk), isNull);
      ReconcileAttempt attempt = reconcileAttempts.of(f.accountPk)!;
      expect(attempt.hasProblem, isTrue);
      expect(attempt.answerText, contains(getTransactionsFunction));
      expect(reconcileRequestText(attempt.request), contains("Kiosk"));
    });
  });
}
