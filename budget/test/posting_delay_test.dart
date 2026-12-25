import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/postingDelay.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/external/statementTableParser.dart' show StatementParseResult;
import 'package:budget/struct/external/statementTotals.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// The posting delay and the posting states of docs/features/external-accounts.md §7.7: D learned,
// clamped and overridden; example 9's payments that wait for the next statement; and statement
// imports that never delete notification rows. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group("D", () {
    List<(DateTime, DateTime)> pairs(List<int> gaps) => [
          for (int i = 0; i < gaps.length; i++)
            (DateTime(2026, 10, 1 + i), DateTime(2026, 10, 1 + i + gaps[i])),
        ];

    test("is learned from 95 % of the rows", () {
      expect(postingDelay(pairs: pairs([...List.filled(46, 3), 7, 9])), 3);
    });

    test("is clamped to 2–14", () {
      expect(postingDelay(pairs: pairs(List.filled(30, 0))), 2);
      expect(postingDelay(pairs: pairs(List.filled(30, 20))), 14);
    });

    test("is 5 with fewer than 20 rows, and the user's value wins", () {
      expect(postingDelay(pairs: pairs(List.filled(19, 1))), defaultPostingDelay);
      expect(postingDelay(userDays: 4, pairs: pairs(List.filled(30, 1))), 4);
    });
  });

  group("states", () {
    CompletePeriod statement(DateTime start, DateTime end) =>
        CompletePeriod(start, end, ExternalSourceKind.statement);

    test("awaiting while the statement ends before the payment could post", () {
      PostingStatus status = postingStatus(
        eventDate: DateTime(2026, 11, 5),
        delay: 3,
        confirmed: false,
        periods: [statement(DateTime(2026, 10, 6), DateTime(2026, 11, 5))],
      );
      expect(status.state, PostingState.awaiting);
      expect(status.expectedBy, DateTime(2026, 12, 5));
    });

    test("not confirmed once statements cover the posting window without a gap", () {
      List<CompletePeriod> periods = [
        statement(DateTime(2026, 10, 6), DateTime(2026, 11, 5)),
        statement(DateTime(2026, 11, 6), DateTime(2026, 12, 5)),
      ];
      PostingStatus status = postingStatus(
          eventDate: DateTime(2026, 11, 5), delay: 3, confirmed: false, periods: periods);
      expect(status.state, PostingState.notConfirmed);
      expect(status.coveredBy, ExternalSourceKind.statement);
      expect(
          postingStatus(
                  eventDate: DateTime(2026, 11, 5),
                  delay: 3,
                  confirmed: false,
                  periods: [periods.first, statement(DateTime(2026, 11, 8), DateTime(2026, 12, 7))])
              .state,
          PostingState.awaiting);
    });

    test("bank imports alone make it Not confirmed by the bank", () {
      expect(
          postingStatus(
            eventDate: DateTime(2026, 11, 5),
            delay: 3,
            confirmed: false,
            periods: [CompletePeriod(DateTime(2026, 11, 1), DateTime(2026, 11, 30), ExternalSourceKind.psd2)],
          ).coveredBy,
          ExternalSourceKind.psd2);
    });

    test("nothing before a complete source covers the day, or once confirmed", () {
      expect(postingStatus(eventDate: DateTime(2026, 11, 5), delay: 3, confirmed: false, periods: []).state,
          PostingState.none);
      expect(
          postingStatus(
            eventDate: DateTime(2026, 11, 5),
            delay: 3,
            confirmed: true,
            periods: [statement(DateTime(2026, 10, 6), DateTime(2026, 12, 5))],
          ).state,
          PostingState.none);
    });
  });

  group("example 9", () {
    MatchingFixture f = MatchingFixture();
    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      global.sharedPreferences = await SharedPreferences.getInstance();
    });
    setUp(() => f.setUp());
    tearDown(() => f.tearDown());

    test("payments after the statement's end wait, join the next one, or become a conflict",
        () async {
      ExternalAccount account = f.account.copyWith(postingDelayDays: const Value(3));
      await f.db.externalAccountsDao.updateAccount(account);
      DateTime nov(int d) => DateTime(2026, 11, d, 12);
      await f.notify([
        MatchingFixture.row(nov(5), -12, "CAFE LUNA"),
        MatchingFixture.row(nov(4), -18.2, "ZIPRIDE *TRIP"),
        MatchingFixture.row(nov(3), -41.3, "BOOKNOOK"),
      ]);
      await f.cashcaval("luna", "Café Luna", -12, nov(5));
      await f.cashcaval("zip", "ZipRide", -18.2, nov(4));
      await f.cashcaval("book", "BookNook", -41.3, nov(3));
      await f.run();
      const int notificationRows = 3;
      List<ParsedRow> october = [
        MatchingFixture.row(DateTime(2026, 10, 20), -100, "GROCER", booked: DateTime(2026, 10, 21)),
      ];
      ExternalAccount withDelay = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      Future<StatementEffect> trial(List<ParsedRow> rows, DateTime start, DateTime end) => tryStatement(
            f.db,
            account: withDelay,
            source: f.statements,
            preview: StatementPreview(
              parse: StatementParseResult(rows: rows),
              totals: checkStatementTotals(rows, periodStart: start, periodEnd: end, decimals: 2),
              periodStart: start,
              periodEnd: end,
            ),
          );
      StatementEffect preview =
          await trial(october, DateTime(2026, 10, 6), DateTime(2026, 11, 5));
      expect(preview.effect.rows.single.change, ImportChange.added);
      expect(preview.awaiting, hasLength(3));
      expect(totalOfRows(preview.awaiting), closeTo(-71.5, 1e-9));
      await f.statement(october, DateTime(2026, 10, 6), DateTime(2026, 11, 5));

      AccountLinkState state = await loadLinkState(f.db, (await f.db.externalAccountsDao.getAccount(f.accountPk))!);
      List<String> awaiting = [
        for (MapEntry<String, PostingStatus> e in state.posting.entries)
          if (e.value.state == PostingState.awaiting) state.transactions[e.key]!.counterparty!,
      ]..sort();
      expect(awaiting, ["BOOKNOOK", "CAFE LUNA", "ZIPRIDE *TRIP"]);
      expect(state.links, hasLength(3));
      expect(
          await (f.db.select(f.db.externalSourceRows)
                ..where((r) => r.externalSourceFk.equals(f.notifications.externalSourcePk)))
              .get(),
          hasLength(notificationRows));

      List<ParsedRow> november = [
        MatchingFixture.row(nov(4), -18.2, "ZIPRIDE *TRIP", booked: nov(6)),
        MatchingFixture.row(nov(3), -41.3, "BOOKNOOK", booked: nov(6)),
      ];
      preview = await trial(november, DateTime(2026, 11, 6), DateTime(2026, 12, 5));
      expect(preview.effect.rows.map((t) => t.before?.counterparty), ["ZIPRIDE *TRIP", "BOOKNOOK"]);
      expect(preview.awaiting, isEmpty);
      await f.statement(november, DateTime(2026, 11, 6), DateTime(2026, 12, 5));
      await f.run();
      ExternalAccount current = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      state = await loadLinkState(f.db, current);
      ExternalTransaction luna = await f.external("CAFE LUNA");
      expect(state.posting[luna.externalTransactionPk]!.state, PostingState.notConfirmed);
      expect(state.posting.keys.toSet(), {luna.externalTransactionPk});
      expect(state.links, hasLength(3));
      ReviewQueue queue = await loadReviewQueue(f.db, current);
      expect(queue.conflicts.map((c) => (c.kind, c.row.x.counterparty)),
          [(ExternalConflict.notConfirmed, "CAFE LUNA")]);
      expect(
          await (f.db.select(f.db.externalSourceRows)
                ..where((r) => r.externalSourceFk.equals(f.notifications.externalSourcePk)))
              .get(),
          hasLength(notificationRows));
    });
  });
}
