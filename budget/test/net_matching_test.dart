import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/links.dart' show entryKey;
import 'package:budget/struct/external/matching.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef, combineIntoComposite;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';

// Pass 12 of the matching engine (docs/features/external-accounts.md §7.4.2): a bank row that has the amount of a payment
// together with its fee and what came back that day. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group("the engine", () {
    const MatchAccount account = MatchAccount(pk: "a", walletPk: "w", currency: "ron", autoLink: true, decimals: 2);

    MatchExternal x(String pk, int day, double amount, String name, {Set<String> rejected = const {}}) =>
        MatchExternal(pk: pk, eventDate: DateTime(2026, 12, day), amount: amount, displayName: name, rejected: rejected);

    MatchEntry t(String pk, int day, double total, String name, {List<(String, double)> linked = const []}) =>
        MatchEntry(
            key: "t:" + pk, walletPk: "w", date: DateTime(2026, 12, day, 12), total: total, name: name, linked: linked);

    MatchEntry transfer({int day = 6}) => t("out", day, -1200, "To savings", linked: [("t:fee", -1.50)]);
    MatchEntry fee({int day = 6}) => t("fee", day, -1.50, "Transfer fee");

    Map<String, MatchOutcome> run(List<MatchExternal> externals, List<MatchEntry> entries,
            {List<MatchDue> dues = const []}) =>
        runMatching(MatchInput(account: account, externals: externals, entries: entries, dues: dues));

    void expectNet(MatchOutcome? outcome, String key, double net) {
      expect((outcome!.kind, outcome.entryKey, outcome.pass), (ExternalMatchKind.suggested, key, netPass));
      MatchReason reason = MatchReason.decode(outcome.reason);
      expect((reason.net, reason.amountDifference), (net, null));
    }

    test("suggests the payment, not a combination with its fee, and never links it", () {
      expectNet(run([x("X", 6, -1201.50, "To savings")], [transfer(), fee()])["X"], "t:out", -1201.50);
    });

    test("counts what came back, in place of an amount that differs", () {
      MatchEntry main = t("out", 6, -1200, "To savings", linked: [("t:fee", -1.50), ("t:points", 2.10)]);
      List<MatchEntry> entries = [main, fee(), t("points", 6, 2.10, "Loyalty points")];
      expectNet(run([x("X", 6, -1199.40, "EASYPAY")], entries)["X"], "t:out", -1199.40);
    });

    test("an entry of exactly the amount goes first", () {
      Map<String, MatchOutcome> result =
          run([x("X", 6, -1201.50, "EASYPAY")], [transfer(), fee(), t("tv", 8, -1201.50, "Television")]);
      expect((result["X"]!.entryKey, result["X"]!.pass), ("t:tv", 1));
    });

    test("a fee that has a row of its own doesn't count", () {
      Map<String, MatchOutcome> result = run(
        [x("X", 6, -1200, "To savings"), x("F", 6, -1.50, "Transfer fee")],
        [transfer(), fee()],
      );
      expect([result["X"]!.kind, result["X"]!.entryKey], [ExternalMatchKind.autoLinked, "t:out"]);
      expect([result["F"]!.kind, result["F"]!.entryKey], [ExternalMatchKind.autoLinked, "t:fee"]);

      result = run(
        [x("X", 6, -1201.50, "EASYPAY"), x("F", 6, -1.50, "Transfer fee")],
        [transfer(), fee()],
      );
      expect(result["F"]!.entryKey, "t:fee");
      expect((result["X"]!.entryKey, result["X"]!.pass), ("t:out", amountDiffersPass));
    });

    test("the fee goes to no other row", () {
      Map<String, MatchOutcome> result =
          run([x("X", 6, -1201.50, "EASYPAY"), x("F", 14, -1.50, "SMS alerts")], [transfer(), fee()]);
      expectNet(result["X"], "t:out", -1201.50);
      expect(result["F"]!.kind, ExternalMatchKind.none);
      // Without the first row, the fee is free.
      expect(run([x("F", 14, -1.50, "SMS alerts")], [transfer(), fee()])["F"]!.entryKey, "t:fee");
    });

    test("a receipt that has the fee among other items can still have a row", () {
      MatchEntry main = t("out", 6, -1200, "To savings", linked: [("c:bank", -1.50)]);
      MatchEntry receipt = MatchEntry(
          key: "c:bank", walletPk: "w", date: DateTime(2026, 12, 6, 12), total: -9, name: "Bank fees", composite: true);
      Map<String, MatchOutcome> result =
          run([x("X", 6, -1201.50, "EASYPAY"), x("R", 14, -9, "MONTHLY")], [main, receipt]);
      expectNet(result["X"], "t:out", -1201.50);
      expect(result["R"]!.entryKey, "c:bank");
    });

    test("a turned down payment, one too far away and one that came back whole don't fit", () {
      expect(run([x("X", 6, -1201.50, "EASYPAY", rejected: {"t:out"})], [transfer(), fee()])["X"]!.kind,
          ExternalMatchKind.none);
      expect(run([x("X", 6, -1201.50, "EASYPAY")], [transfer(day: 11), fee(day: 11)])["X"]!.kind,
          ExternalMatchKind.none);
      MatchEntry whole = t("shoes", 6, -90, "Shoes", linked: [("t:back", 90)]);
      MatchEntry more = t("bag", 6, -10, "Bag", linked: [("t:bonus", 15)]);
      expect(run([x("X", 6, 0, "SHOP"), x("Y", 6, 5, "SHOP")], [whole, more]).values.map((o) => o.kind),
          everyElement(ExternalMatchKind.none));
    });

    test("each of two equal payments gets the nearest row", () {
      List<MatchEntry> entries = [
        for ((String, int) e in [("1", 6), ("2", 8)]) ...[
          t("out" + e.$1, e.$2, -1200, "To savings", linked: [("t:fee" + e.$1, -1.50)]),
          t("fee" + e.$1, e.$2, -1.50, "Transfer fee"),
        ],
      ];
      Map<String, MatchOutcome> result =
          run([x("X", 6, -1201.50, "EASYPAY"), x("Y", 8, -1201.50, "EASYPAY")], entries);
      expectNet(result["X"], "t:out1", -1201.50);
      expectNet(result["Y"], "t:out2", -1201.50);
    });

    test("a pending bill of a close amount doesn't take its place, one of the exact amount and name does", () {
      MatchDue due(double amount, String name) =>
          MatchDue(key: "t:due", date: DateTime(2026, 12, 6, 12), amount: amount, name: name);
      List<MatchExternal> row = [x("X", 7, -1201.50, "Rent Elm Street")];
      expectNet(run(row, [transfer(), fee()], dues: [due(-1190, "Card")])["X"], "t:out", -1201.50);
      expect(run(row, [transfer(), fee()], dues: [due(-1201.50, "Rent Elm Street")])["X"]!.kind,
          ExternalMatchKind.markPaidSuggested);
    });
  });

  group("a run", () {
    late MatchingFixture f;
    setUp(() async {
      f = MatchingFixture();
      await f.setUp();
    });
    tearDown(() => f.tearDown());

    DateTime day(int day) => DateTime(2026, 12, day, 12);
    const CashcavalEntryRef out = CashcavalEntryRef(transactionPk: "out");

    Future<void> linkTo(String pk, String main, TransactionLinkType type) =>
        (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals(pk)))
            .write(TransactionsCompanion(linkedTransactionFk: Value(main), linkType: Value(type)));

    Future<void> transferWithFee({DateTime? feeDay, String feeWallet = "card"}) async {
      await f.cashcaval("in", "To savings", 1200, day(6), wallet: "savings", category: "0");
      await f.cashcaval("out", "To savings", -1200, day(6), category: "0", paired: "in");
      await f.cashcaval("fee", "Transfer fee", -1.50, feeDay ?? day(6), category: "fees", wallet: feeWallet);
      await linkTo("fee", "out", TransactionLinkType.fee);
    }

    test("suggests the payment by its net, and the queue has no conflict once it is linked", () async {
      await transferWithFee();
      await f.notify([MatchingFixture.row(day(6), -1201.50, "EASYPAY TRANSFER")]);
      await f.run();
      ExternalMatch m = (await f.matchOf("EASYPAY"))!;
      expect((m.kind, entryKey(m.entryRef!), m.pass), (ExternalMatchKind.suggested, "t:out", netPass));
      expect(MatchReason.decode(m.reason).net, -1201.50);
      expect((await f.run()).writes, 0);
      await linkExternal(f.db, m.externalTransactionFk, out);
      await f.run();
      ReviewQueue queue = await loadReviewQueue(f.db, f.account);
      expect([queue.suggested, queue.unmatched, queue.conflicts], [isEmpty, isEmpty, isEmpty]);
    });

    test("a fee of another day or account counts apart, as in the pickers", () async {
      await transferWithFee(feeDay: day(7));
      await f.notify([MatchingFixture.row(day(6), -1201.50, "EASYPAY TRANSFER")]);
      await f.run();
      expect((await f.matchOf("EASYPAY"))!.kind, ExternalMatchKind.splitSuggested);
      await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("fee")))
          .write(TransactionsCompanion(dateCreated: Value(day(6)), walletFk: const Value("cash")));
      await f.run();
      expect((await f.matchOf("EASYPAY"))!.pass, amountDiffersPass);
    });

    test("a later row of the fee's name and amount doesn't take the fee out of the linked row", () async {
      await transferWithFee();
      await f.notify([MatchingFixture.row(day(6), -1201.50, "EASYPAY TRANSFER")]);
      await linkExternal(f.db, (await f.external("EASYPAY")).externalTransactionPk, out);
      await f.notify([MatchingFixture.row(day(8), -1.50, "Transfer fee")]);
      await f.run();
      expect((await f.matchOf("Transfer fee"))?.kind ?? ExternalMatchKind.none, ExternalMatchKind.none);
      ReviewQueue queue = await loadReviewQueue(f.db, f.account);
      expect(queue.conflicts, isEmpty);
      expect(queue.unmatched.single.x.amount, -1.50);
    });

    test("a payment that is linked by its total leaves its fee free", () async {
      await transferWithFee();
      await f.notify([
        MatchingFixture.row(day(6), -1200, "EASYPAY TRANSFER"),
        MatchingFixture.row(day(6), -1.50, "Transfer fee"),
      ]);
      await linkExternal(f.db, (await f.external("EASYPAY")).externalTransactionPk, out);
      await f.run();
      expect((await f.matchOf("Transfer fee"))!.kind, ExternalMatchKind.autoLinked);
      expect((await loadReviewQueue(f.db, f.account)).conflicts, isEmpty);
    });

    test("a receipt that has the fee among its items counts it once", () async {
      await f.cashcaval("card", "Card payment", -1200, day(6));
      await f.cashcaval("fee", "Transfer fee", -1.50, day(6), category: "fees");
      await linkTo("fee", "card", TransactionLinkType.fee);
      await combineIntoComposite(f.db, ["card", "fee"], name: "Card payment");
      await f.notify([MatchingFixture.row(day(6), -1203, "EASYPAY TRANSFER")]);
      await f.run();
      expect((await f.matchOf("EASYPAY"))!.pass, amountDiffersPass);
    });
  });
}
