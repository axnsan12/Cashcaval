import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/cleanSlates.dart' show slateOf;
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/reconcile.dart' show BalanceRowInput;
import 'package:budget/widgets/accountFilterChips.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/widget_harness.dart';

// The filter for transactions with a linked bank row, or without one.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  Future<Set<String>> filtered(FinanceDatabase db, bool? linkedToBank) async => {
        for (Transaction t in await (db.select(db.transactions)
              ..where((t) => db.onlyShowIfFollowsSearchFilters(
                    t,
                    SearchFilters(linkedToBank: linkedToBank),
                    joinedWithSubcategoriesTable: null,
                    joinedWithObjectiveLoans: null,
                    joinedWithCategories: false,
                    joinedWithBudgets: false,
                    joinedWithObjectives: false,
                  )))
            .get())
          t.transactionPk,
      };

  test("the query goes by the rules of the lists and of a transaction's page", () async {
    int linkedSeen = 0;
    int missingSeen = 0;
    for (int seed = 0; seed < 40; seed++) {
      Random random = Random(seed);
      MatchingFixture f = MatchingFixture();
      await f.setUp();
      FinanceDatabase db = f.db;
      T any<T>(List<T> of) => of[random.nextInt(of.length)];
      // Around a few days and their edges, where clean slates differ in what they hold.
      DateTime moment() => any([
            DateTime(2026, 11, 10 + random.nextInt(4)),
            DateTime(2026, 11, 10 + random.nextInt(4), 23, 59, 59),
            DateTime(2026, 11, 10 + random.nextInt(4), random.nextInt(24), random.nextInt(60)),
          ]);
      await db.customStatement("DELETE FROM external_balances");
      for (int i = random.nextInt(4); i > 0; i--) {
        bool cleanSlate = random.nextInt(3) > 0;
        await db.into(db.externalBalances).insert(ExternalBalancesCompanion.insert(
              externalAccountFk: f.accountPk,
              type: any(ExternalBalanceType.values),
              amount: 10,
              referenceDate: moment(),
              // Only the user sets a clean slate.
              enteredByUser: Value(cleanSlate || random.nextBool()),
              cleanSlate: Value(cleanSlate),
            ));
      }
      List<CashcavalEntryRef> entries = [];
      for (int i = 0; i < 30; i++) {
        String? composite = random.nextInt(5) == 0 ? "comp${random.nextInt(3)}" : null;
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value("t$i"),
              name: "Row $i",
              amount: -1,
              note: "",
              categoryFk: "food",
              walletFk: Value(any(["card", "card", "cash"])),
              dateCreated: Value(moment()),
              paid: Value(random.nextInt(4) > 0),
              compositeFk: Value(composite),
            ));
        entries.add(composite == null ? CashcavalEntryRef(transactionPk: "t$i") : CashcavalEntryRef(compositePk: composite));
      }
      for (int i = 0; i < 25; i++) {
        if (random.nextBool()) {
          await db.into(db.externalMatches).insert(ExternalMatchesCompanion.insert(
                externalTransactionFk: "x$i",
                externalAccountFk: f.accountPk,
                kind: any([ExternalMatchKind.autoLinked, ExternalMatchKind.autoLinked, ExternalMatchKind.suggested]),
                entryRef: Value(any([...entries, null])),
              ));
        }
        if (random.nextBool()) {
          await db.into(db.externalMatchDecisions).insert(ExternalMatchDecisionsCompanion.insert(
                externalTransactionFk: "x$i",
                externalAccountFk: f.accountPk,
                kind: any(ExternalDecisionKind.values),
                entryRef: Value(any([...entries, null])),
                rejectedEntryRefs: Value(any([
                  null,
                  <String>[],
                  [for (CashcavalEntryRef e in entries) if (random.nextBool()) entryKey(e)],
                ])),
              ));
        }
      }

      Set<String> links = await linkedEntryKeys(db, checkExisting: false);
      BalanceRowInput? slate = await slateOf(db, f.accountPk);
      Set<String> linked = {};
      Set<String> missing = {};
      for (Transaction t in await db.select(db.transactions).get()) {
        if (links.contains(t.compositeFk == null ? "t:" + t.transactionPk : "c:" + t.compositeFk!)) {
          linked.add(t.transactionPk);
        } else if (t.paid && t.walletFk == "card" && !(slate?.includes(t.dateCreated) ?? false)) {
          missing.add(t.transactionPk);
        }
      }
      expect(await filtered(db, true), linked, reason: "seed $seed");
      expect(await filtered(db, false), missing, reason: "seed $seed");
      expect(await filtered(db, null), hasLength(30));
      linkedSeen += linked.length;
      missingSeen += missing.length;
      await db.close();
    }
    expect([linkedSeen, missingSeen], everyElement(greaterThan(100)));
  });

  test("the choice is stored with the other filters", () {
    for (bool? linked in [null, true, false]) {
      SearchFilters filters = SearchFilters(walletPks: ["card"], linkedToBank: linked);
      SearchFilters loaded = SearchFilters()..loadFilterString(filters.getFilterString());
      expect(loaded.linkedToBank, linked);
      expect(loaded.walletPks, ["card"]);
      expect(filters.copyWith(searchQuery: "a").linkedToBank, linked);
      expect(SearchFilters(linkedToBank: linked).isClear(), linked == null);
      filters.clearSearchFilters();
      expect(filters.linkedToBank, null);
    }
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("the account picker offers it above the accounts, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 900);
      await openTestDatabase(tester);
      Finder box = find.byKey(const ValueKey("browse-box"));
      Finder bankRow = find.byKey(const ValueKey("account-picker-bank-row"));
      bool? linked;
      Widget page({required bool anyAccount}) => Provider<LinkedEntries>.value(
            value: LinkedEntries(const {}, anyAccount: anyAccount),
            child: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) => AccountFilterChips(
                  selectedWalletPks: const [],
                  onChanged: (_) {},
                  linkedToBank: linked,
                  onLinkedToBank: (value) => setState(() => linked = value),
                ),
              ),
            ),
          );
      // Nothing to filter by without an external account.
      await pumpExternalApp(tester, page(anyAccount: false), textScale: scale);
      expect(box, findsNothing);
      await tester.pumpWidget(Container());

      await pumpExternalApp(tester, page(anyAccount: true), textScale: scale);
      await tester.tap(box);
      await settle(tester);
      expect(find.descendant(of: bankRow, matching: find.text("Any")), findsOneWidget);
      double top = tester.getTopLeft(bankRow).dy;
      expect(top, lessThan(tester.getTopLeft(find.text("Card").last).dy));
      Finder search = find.byKey(const ValueKey("picker-search"));
      expect(tester.getRect(bankRow).bottom, lessThanOrEqualTo(tester.getRect(search).top));
      for ((bool?, String) state in [
        (true, "Bank transaction linked"),
        (false, "No bank transaction linked"),
        (null, "Linked bank transaction"),
      ]) {
        await tester.tap(bankRow);
        await settle(tester);
        expect(linked, state.$1);
        expect(find.descendant(of: bankRow, matching: find.text(state.$2)), findsOneWidget);
      }
      expect(tester.takeException(), null);
    });
  }
}
