import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/cleanSlates.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/slateActions.dart' hide setSlate;
import 'package:budget/struct/external/slateActions.dart' as actions show setSlate;
import 'package:budget/struct/external/slateKeys.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/sync_harness.dart';

// Clean slates in the database (docs/features/external-accounts.md §6.8 and §7.9.5): the balance
// corrections that the match run writes, what the review leaves out, and deleting from either side and
// across a sync. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  DateTime dec(int d, [int hour = 12, int minute = 0]) => DateTime(2026, 12, d, hour, minute);

  group("on one device", () {
    late MatchingFixture f;
    setUp(() async {
      f = MatchingFixture();
      await f.setUp(matchFrom: DateTime(2026, 11, 1));
      await f.db.externalAccountsDao.updateAccount(
          f.account.copyWith(shownBalanceMode: ExternalShownBalanceMode.balance));
      f.account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
    });
    tearDown(() => f.db.close());

    Future<String> setSlate(double amount, DateTime at,
            {String? pk, ExternalBalanceType type = ExternalBalanceType.reading}) =>
        f.db.externalAccountsDao.saveSlate(
            balancePk: pk, accountPk: f.accountPk, type: type, amount: amount, referenceDate: at);
    BalanceRowInput typed(String key, double amount, DateTime at,
            [ExternalBalanceType type = ExternalBalanceType.reading]) =>
        BalanceRowInput(
            key: key, type: type, amount: amount, referenceDate: at, enteredByUser: true, cleanSlate: true);
    // Sets one as the user does.
    Future<String> setSlateOf(BalanceCheckData data, double amount, DateTime at, ExternalBalanceType type,
            {String? editing}) =>
        actions.setSlate(f.db, data, typed("new", amount, at, type), editing: editing);
    Future<Transaction?> correction(String slate) =>
        f.db.tryGetTransactionFromPk(correctionKey(slate));
    Future<double> account() async => [
          for (Transaction t in await f.db.select(f.db.transactions).get())
            if (t.walletFk == "card") t.amount,
        ].fold<double>(0, (sum, a) => sum + a);
    Future<List<String?>> unmatched() async =>
        [for (ReviewRow r in (await loadReviewQueue(f.db, f.account)).unmatched) r.x.displayName];

    test("a new account starts without a balance, and nothing is corrected", () async {
      ExternalBalance start = (await f.db.select(f.db.externalBalances).get()).single;
      expect(start.externalBalancePk, firstSlateKey(f.accountPk));
      expect([start.type, start.cleanSlate, start.enteredByUser, start.referenceDate],
          [ExternalBalanceType.other, true, true, DateTime(2026, 11, 1)]);
      await f.cashcaval("a", "Shop", -30, dec(1));
      await f.run();
      expect(await f.db.select(f.db.transactions).get(), hasLength(1));
    });

    test("the match run writes the correction once, and it follows what changes before it", () async {
      await f.cashcaval("opening", "Opening", 500, dec(1));
      String slate = await setSlate(450, dec(5, 9));
      // Only the user corrects the account, by setting the clean slate.
      expect((await f.run()).writes, 0);
      expect((await f.run(correcting: {slate})).writes, 1);
      Transaction c = (await correction(slate))!;
      // Without the app's texts loaded, the name is its key.
      expect([c.amount, c.income, c.categoryFk, c.walletFk, c.dateCreated, c.paid, c.name],
          [-50, false, "0", "card", dec(5, 9), true, "clean-slate"]);
      expect(await account(), 450);
      // Nothing changed, so nothing is written, and the row keeps its time.
      expect((await f.run()).writes, 0);
      expect((await correction(slate))!.dateTimeModified, c.dateTimeModified);

      // A transaction from before it: the correction takes it up, and the account stays.
      await f.cashcaval("forgotten", "Forgotten", -20, dec(3));
      await f.run();
      expect((await correction(slate))!.amount, -30);
      expect(await account(), 450);
      // One from after it counts.
      await f.cashcaval("later", "Later", -5, dec(6));
      await f.run();
      expect(await account(), 445);
      // The last of the backlog leaves nothing to correct.
      await f.cashcaval("rest", "Rest", -30, dec(2));
      await f.run();
      expect(await correction(slate), isNull);
      expect(await f.db.externalAccountsDao.getBalance(slate), isNotNull);
      expect(await account(), 445);
      // From here on nothing brings it back, and the balance tells that the account no longer agrees.
      await f.cashcaval("fee", "Fee", -2, dec(2));
      expect((await f.run()).writes, 0);
      expect([await correction(slate), await account()], [null, 443]);
      BalanceCheckData data = await loadBalanceCheck(f.db, f.account, now: dec(20));
      expect(data.offFromSlate(slate), 2);
      await correctToSlate(f.db, data, slate);
      expect([(await correction(slate))!.amount, await account()], [2, 445]);
      // The way from the bug report: the fee goes again, and so does its correction.
      await f.db.deleteTransaction("fee");
      await f.run();
      expect([await correction(slate), await account()], [null, 445]);
    });

    test("a clean slate in Cashcaval's balance goes with the account, until the next balance corrects it", () async {
      await f.cashcaval("opening", "Opening", 500, dec(1));
      BalanceCheckData load = await loadBalanceCheck(f.db, f.account, now: dec(20));
      String slate = await setSlateOf(load, 500, dec(5, 9), ExternalBalanceType.cashcaval);
      await f.cashcaval("fee", "Fee", -2, dec(2));
      await f.run();
      expect([await correction(slate), await account()], [null, 498]);
      BalanceCheckData data = await loadBalanceCheck(f.db, f.account, now: dec(20));
      expect([data.reconciler.lines.slate!.balance, data.check.kind], [498, BalanceCheckKind.ok]);

      // The bank shows 10 less, and nothing is missing since.
      await f.db.externalAccountsDao.saveReading(accountPk: f.accountPk, amount: 488, referenceDate: dec(10));
      data = await loadBalanceCheck(f.db, f.account, now: dec(20));
      expect(data.reconciler.lines.last!.gap, 10);
      await moveSlateBalance(f.db, data, data.reconciler.lines.slate!, -10);
      expect([(await correction(slate))!.amount, await account()], [-10, 488]);
      data = await loadBalanceCheck(f.db, f.account, now: dec(20));
      expect([data.reconciler.lines.slate!.balance, data.check.allMatch], [488, true]);

      // Taking Cashcaval's balance again gives the correction up.
      await setSlateOf(data, 498, dec(5, 9), ExternalBalanceType.cashcaval, editing: slate);
      expect([await correction(slate), await account()], [null, 498]);
    });

    test("setting or removing a clean slate keeps the newer ones agreeing", () async {
      await f.cashcaval("opening", "Opening", 500, dec(1));
      Future<BalanceCheckData> load() => loadBalanceCheck(f.db, f.account, now: dec(20));
      String newer = await setSlateOf(await load(), 500, dec(10, 9), ExternalBalanceType.reading);
      expect(await correction(newer), isNull);
      SlateOutcome outcome = previewSlate(await load(), typed("new", 460, dec(5, 9)));
      expect([outcome.correction, outcome.accountAfter], [-40, 500]);
      String older = await setSlateOf(await load(), 460, dec(5, 9), ExternalBalanceType.reading);
      expect([(await correction(older))!.amount, (await correction(newer))!.amount], [-40, 40]);
      expect([await account(), (await load()).check.kind], [500, BalanceCheckKind.ok]);

      outcome = previewSlateRemoval(await load(), older);
      expect([outcome.correction, outcome.accountAfter], [-40, 500]);
      await removeSlateOf(f.db, await load(), older);
      expect([await correction(older), await correction(newer), await account()], [null, null, 500]);
    });

    test("a clean slate with a balance removes the later starts without one, and keeps the earlier",
        () async {
      await setSlate(100, dec(5));
      expect(await f.db.externalAccountsDao.getBalance(firstSlateKey(f.accountPk)), isNotNull);
      await setSlate(100, DateTime(2026, 10, 1));
      expect(await f.db.externalAccountsDao.getBalance(firstSlateKey(f.accountPk)), isNull);
      expect(
        [for (DeleteLog l in await f.db.select(f.db.deleteLogs).get()) (l.type, l.entryPk)],
        [(DeleteLogType.ExternalBalance, firstSlateKey(f.accountPk))],
      );
    });

    test("the review leaves out what the clean slate holds, and gets it back without it", () async {
      await f.notify([
        MatchingFixture.row(dec(2), -400, "OLD ONE"),
        MatchingFixture.row(dec(3), -30, "LINKED ONE"),
        MatchingFixture.row(dec(8), -7, "NEW ONE"),
      ]);
      await f.cashcaval("linked", "Linked one", -30, dec(3));
      await f.run();
      expect((await f.matchOf("LINKED ONE"))!.kind, ExternalMatchKind.autoLinked);
      expect(await unmatched(), ["New One", "Old One"]);

      String slate = await setSlate(1000, dec(5));
      await f.run();
      expect(await unmatched(), ["New One"]);
      expect(await rowsBeforeSlate(f.db, f.account), hasLength(2));
      // Its automatic link stays, and the entry goes to nothing else.
      expect((await f.matchOf("LINKED ONE"))!.kind, ExternalMatchKind.autoLinked);
      await f.notify([MatchingFixture.row(dec(6), -30, "LINKED ONE AGAIN")]);
      await f.run();
      expect((await f.matchOf("LINKED ONE AGAIN"))?.kind, isNot(ExternalMatchKind.autoLinked));

      await f.db.externalAccountsDao.deleteSlate(slate);
      await f.run();
      expect(await unmatched(), ["New One", "Linked One Again", "Old One"]);
      expect(await correction(slate), isNull);
    });

    test("the correction goes without its clean slate, from a list and from the sheet", () async {
      await f.cashcaval("opening", "Opening", 500, dec(1));
      Future<BalanceCheckData> load() => loadBalanceCheck(f.db, f.account, now: dec(20));
      for (ExternalBalanceType type in [ExternalBalanceType.reading, ExternalBalanceType.cashcaval]) {
        for (Future<Object?> Function(String slate) remove in [
          (slate) => f.db.deleteTransaction(correctionKey(slate)),
          (slate) => f.db.deleteTransactions([correctionKey(slate)]),
          (slate) async => removeCorrection(f.db, await load(), slate),
        ]) {
          String slate = await setSlate(450, dec(5), type: type);
          await f.run(correcting: {slate});
          expect([(await correction(slate))!.amount, await account()], [-50, 450]);
          await remove(slate);
          await f.run();
          expect([await correction(slate), await account()], [null, 500], reason: type.name);
          ExternalBalance left = (await f.db.externalAccountsDao.getBalance(slate))!;
          expect((left.type, left.amount, left.cleanSlate), (type, 450, true));
          // The bank's balance tells what is off, and Cashcaval's own goes with the account.
          BalanceCheckData data = await load();
          expect(data.offFromSlate(slate), type == ExternalBalanceType.reading ? -50 : null);
          expect(data.reconciler.lines.slate!.balance, type == ExternalBalanceType.reading ? 450 : 500);
          await f.db.externalAccountsDao.deleteSlate(slate);
        }
      }

      String slate = await setSlate(450, dec(5));
      await f.run(correcting: {slate});
      await f.db.externalAccountsDao.deleteSlate(slate);
      expect(await correction(slate), isNull);
    });

    group("removed with its balance kept,", () {
      Future<void> remove(String slate) async {
        await removeSlate(f.db, await loadBalanceCheck(f.db, f.account, now: dec(20)), slate);
        await f.run();
        expect(await correction(slate), isNull);
      }

      // The balances but the start of the account: key, type, amount, time, source and whether the user entered it.
      Future<List<Object?>> stored() async => [
            for (ExternalBalance b in await f.db.select(f.db.externalBalances).get())
              if (b.externalBalancePk != firstSlateKey(f.accountPk))
                [
                  b.externalBalancePk,
                  b.type,
                  b.amount,
                  b.referenceDate,
                  b.externalSourceFk,
                  b.enteredByUser,
                  b.cleanSlate,
                ],
          ];

      test("a clean slate that the user typed becomes a reading of theirs", () async {
        await f.cashcaval("opening", "Opening", 500, dec(1));
        String slate = await setSlate(450, dec(5, 9));
        await f.run(correcting: {slate});
        expect(await account(), 450);
        await remove(slate);
        expect(await stored(), [
          [slate, ExternalBalanceType.reading, 450, dec(5, 9), null, true, false],
        ]);
        // The account is what its transactions come to, and the balance tells the difference.
        expect(await account(), 500);
        expect((await loadBalanceCheck(f.db, f.account, now: dec(20))).check.difference, -50);
      });

      test("the balance that it was made from shows again, with its source", () async {
        await f.db.externalAccountsDao.saveSourceBalance(
          accountPk: f.accountPk,
          sourcePk: f.notifications.externalSourcePk,
          type: ExternalBalanceType.interimAvailable,
          amount: 450,
          referenceDate: dec(5, 9),
        );
        List<Object?> before = await stored();
        // As "Clean slate from here" on the line of that balance saves it.
        String slate =
            await setSlate(450, dec(5, 9), type: ExternalBalanceType.interimAvailable);
        await f.run();
        expect(await stored(), hasLength(2));
        await remove(slate);
        expect(await stored(), before);
      });

      test("a balance for the end of a day stays one, also where the app shows available credit", () async {
        // The bank's own amount has no limit in it, unlike what the app shows.
        await f.db.externalAccountsDao.updateAccount(
            f.account.copyWith(shownBalanceMode: ExternalShownBalanceMode.availableCredit));
        await f.db.externalAccountsDao.saveOffset(
            accountPk: f.accountPk, effectiveFrom: DateTime(2026, 10, 1), amount: 5000);
        f.account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
        DateTime end = DateTime(2026, 12, 5, 23, 59, 59);
        String slate = await setSlate(-1284.60, end, type: ExternalBalanceType.closingBooked);
        await remove(slate);
        expect(await stored(), [
          [slate, ExternalBalanceType.closingBooked, -1284.60, end, null, true, false],
        ]);
        BalanceCheckData data = await loadBalanceCheck(f.db, f.account, now: dec(20));
        expect(data.reconciler.lines.last!.balance, closeTo(-1284.60, 1e-9));
      });

      // The bank books a payment of Dec 4 on Dec 7, so its balance for the end of Dec 5 doesn't have it. What
      // the app shows may.
      for (bool appHoldsPending in [true, false]) {
        test("the other lines stay, with a payment booked later (app holds pending: $appHoldsPending)", () async {
          await f.db.externalAccountsDao
              .updateAccount(f.account.copyWith(shownIncludesPending: appHoldsPending));
          f.account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
          await f.cashcaval("opening", "Opening", 1000, DateTime(2026, 11, 1));
          await f.cashcaval("shop", "Freshmart", -50, dec(2));
          await f.cashcaval("late", "Booknook", -30, dec(4));
          await f.statement([
            MatchingFixture.row(dec(2, 0), -50, "FRESHMART", booked: dec(3, 0)),
            MatchingFixture.row(dec(4, 0), -30, "BOOKNOOK", booked: dec(7, 0)),
          ], DateTime(2026, 11, 20), dec(10, 0));
          await setSlate(1000, dec(1, 9));
          String slate = await setSlate(950, DateTime(2026, 12, 5, 23, 59, 59),
              type: ExternalBalanceType.closingBooked);
          await f.db.externalAccountsDao
              .saveReading(accountPk: f.accountPk, amount: 920, referenceDate: dec(12, 9));
          await f.run();
          Future<List<(DateTime, double)>> lines() async => [
                for (BalanceLine line
                    in (await loadBalanceCheck(f.db, f.account, now: dec(20))).reconciler.lines.lines)
                  (dayOfTime(line.time), line.gap),
              ];
          List<(DateTime, double)> before = await lines();
          expect(before.map((l) => l.$2), everyElement(0));
          await remove(slate);
          expect(await lines(), before);
          expect(await account(), 920);
        });
      }

      test("one that took Cashcaval's own balance goes, because the bank never gave it", () async {
        await f.cashcaval("opening", "Opening", 500, dec(1));
        String slate = await setSlate(500, dec(5, 9), type: ExternalBalanceType.cashcaval);
        await remove(slate);
        expect(await stored(), isEmpty);
      });
    });

    group("where the bank reports what the app shows, 200 less than the balance", () {
      // Whether the amount applies to the bank's balances. The account's own setting stays the same.
      Future<void> applyToBank(bool on) async {
        await f.db.externalAccountsDao.updateAccount(f.account.copyWith(
          shownBalanceMode: ExternalShownBalanceMode.balancePlusAmount,
          offsetAppliesTo: on ? cardOffsetAppliesTo : balanceTypeBit(ExternalBalanceType.reading),
        ));
        f.account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      }

      setUp(() async {
        await f.db.externalAccountsDao
            .saveOffset(accountPk: f.accountPk, effectiveFrom: DateTime(2026, 11, 1), amount: -200);
        await applyToBank(false);
        await f.cashcaval("opening", "Opening", 500, dec(1));
      });

      Future<ExternalSource> bank() =>
          f.db.externalAccountsDao.sourceOfKind(f.accountPk, ExternalSourceKind.psd2, label: "Bank");
      Future<void> reported(ExternalBalanceType type, double amount, DateTime at) async =>
          f.db.externalAccountsDao.saveSourceBalance(
            accountPk: f.accountPk,
            sourcePk: (await bank()).externalSourcePk,
            type: type,
            amount: amount,
            referenceDate: at,
          );
      Future<BalanceCheckData> load() => loadBalanceCheck(f.db, f.account, now: dec(20));
      Future<Map<ExternalBalanceType, double>> balances() async {
        BalanceCheckData data = await load();
        return {
          for (BalanceRowInput b in data.input.balances)
            if (!b.enteredByUser) b.type: data.reconciler.balanceOf(b),
        };
      }

      for (ExternalBalanceType type in [ExternalBalanceType.expected, ExternalBalanceType.closingBooked]) {
        // 7.4.0 stored the amount in the clean slate as the bank reported it.
        test("a clean slate that 7.4.0 made from the ${type.name} balance keeps its amount and correction", () async {
          await reported(type, 250, dec(5, 0));
          String slate = await setSlate(250, slateEndOf(dec(5)), type: type);
          await f.run(correcting: {slate});
          Transaction c = (await correction(slate))!;
          expect([c.amount, await account()], [-250, 250]);
          await reported(type, 250, dec(8, 0));
          await applyToBank(true);
          expect((await f.run()).writes, 0);
          expect([await correction(slate), await account()], [c, 250]);
          // The bank's next balance is converted, and tells the difference.
          expect(await balances(), {type: 450});
          expect((await load()).check.difference, 200);
        });

        test("without a correction, the ${type.name} balance makes none", () async {
          await reported(type, 250, dec(5, 0));
          String slate = await setSlate(250, slateEndOf(dec(5)), type: type);
          await applyToBank(true);
          expect((await f.run()).writes, 0);
          expect([await correction(slate), await account()], [null, 500]);
        });

        test("a bank that also reports an available balance gives the balance itself as ${type.name}, and a clean "
            "slate from it outlives the connection", () async {
          await reported(type, 450, dec(5, 0));
          await reported(ExternalBalanceType.interimAvailable, 250, dec(6, 9));
          String slate = await setSlate(450, slateEndOf(dec(5)), type: type);
          await f.run(correcting: {slate});
          Transaction c = (await correction(slate))!;
          expect(c.amount, -50);
          Future<void> expectUntouched() async {
            expect((await f.run()).writes, 0);
            expect([await correction(slate), await account()], [c, 450]);
            expect((await load()).check.kind, BalanceCheckKind.ok);
          }

          await applyToBank(true);
          expect(await balances(), {type: 450, ExternalBalanceType.interimAvailable: 450});
          await expectUntouched();
          // The balances of the bank go with its connection, and come back with a new one.
          await f.db.externalAccountsDao.removeSource((await bank()).externalSourcePk);
          expect(await balances(), isEmpty);
          await expectUntouched();
          await reported(ExternalBalanceType.interimAvailable, 250, dec(9, 9));
          await expectUntouched();
        });

        test("removing a clean slate that 7.4.0 made from the ${type.name} balance leaves the bank's own", () async {
          await reported(type, 250, dec(5, 0));
          String slate = await setSlate(250, slateEndOf(dec(5)), type: type);
          await applyToBank(true);
          await f.run(correcting: {slate});
          await removeSlateOf(f.db, await load(), slate);
          List<ExternalBalance> left = await f.db.externalAccountsDao.watchBalances(f.accountPk).first;
          expect([for (ExternalBalance b in left) if (b.type == type) b.enteredByUser], [false]);
          expect(await correction(slate), isNull);
          expect(await balances(), {type: 450});
        });
      }

      test("an available balance in a clean slate of the user's says nothing about the bank", () async {
        await reported(ExternalBalanceType.expected, 300, dec(6, 9));
        await setSlate(300, dec(5, 9), type: ExternalBalanceType.interimAvailable);
        await applyToBank(true);
        expect(await balances(), {ExternalBalanceType.expected: 500});
      });
    });

    test("one that loses its balance loses its correction", () async {
      await f.cashcaval("opening", "Opening", 500, dec(1));
      String slate = await setSlate(450, dec(5));
      await f.run(correcting: {slate});
      await setSlate(0, dec(5), pk: slate, type: ExternalBalanceType.other);
      await f.run();
      expect(await correction(slate), isNull);
      expect(await account(), 500);
    });

    test("unlinking the account keeps its balance and the correction", () async {
      await f.cashcaval("opening", "Opening", 500, dec(1));
      String slate = await setSlate(450, dec(5));
      await f.run(correcting: {slate});
      await f.db.externalAccountsDao.unlinkAccount(f.accountPk);
      expect(await account(), 450);
      expect(await correction(slate), isNotNull);
      // A match run of another account leaves it alone.
      ExternalAccount other = await f.db.externalAccountsDao.createAccount(
          walletPk: "savings",
          currency: "ron",
          name: "Savings",
          kind: ExternalAccountKind.bankAccount,
          matchFrom: dec(1));
      await runMatchingForAccount(f.db, other.externalAccountPk);
      expect(await correction(slate), isNotNull);
    });

    test("a correction that an unlinked account left behind counts like any other transaction", () async {
      await f.cashcaval("opening", "Opening", 500, dec(1));
      String old = await setSlate(450, dec(5));
      await f.run(correcting: {old});
      await f.db.externalAccountsDao.unlinkAccount(f.accountPk);
      ExternalAccount again = await f.db.externalAccountsDao.createAccount(
          walletPk: "card",
          currency: "ron",
          name: "Card",
          kind: ExternalAccountKind.bankAccount,
          matchFrom: DateTime(2026, 11, 1));
      String slate = await f.db.externalAccountsDao.saveSlate(
          accountPk: again.externalAccountPk,
          type: ExternalBalanceType.reading,
          amount: 430,
          referenceDate: dec(10));
      await runMatchingForAccount(f.db, again.externalAccountPk, correcting: {slate});
      expect((await correction(old))!.amount, -50);
      expect((await correction(slate))!.amount, -20);
      expect(await account(), 430);
      expect((await loadBalanceCheck(f.db, again)).check.kind, BalanceCheckKind.ok);
    });

    test("clean slates set on two accounts in one minute are no transfer", () async {
      await f.notify([MatchingFixture.row(dec(5), -50, "TO SAVINGS", kindHint: "transfer")]);
      ExternalAccount other = await f.db.externalAccountsDao.createAccount(
          walletPk: "savings",
          currency: "ron",
          name: "Savings",
          kind: ExternalAccountKind.bankAccount,
          matchFrom: DateTime(2026, 11, 1));
      await f.cashcaval("opening", "Opening", 500, dec(1));
      await f.run(correcting: {await setSlate(450, dec(4))});
      String savings = await f.db.externalAccountsDao.saveSlate(
          accountPk: other.externalAccountPk,
          type: ExternalBalanceType.reading,
          amount: 50,
          referenceDate: dec(4));
      await runMatchingForAccount(f.db, other.externalAccountPk, correcting: {savings});
      await runMatchingForAll(f.db);
      expect((await f.db.select(f.db.transactions).get()).where((t) => t.categoryFk == "0"),
          hasLength(2));
      ExternalMatch? match = await f.matchOf("TO SAVINGS");
      expect(match?.entryRef, isNull);
    });

    test("a scan has to go back to the clean slate until a source reaches it", () async {
      Future<DateTime?> back() => dayToScanBackTo(f.db, f.accountPk);
      // A start without a balance has nothing to check.
      expect(await back(), isNull);
      String slate = await setSlate(100, slateEndOf(dec(12)), type: ExternalBalanceType.cashcaval);
      expect(await back(), DateTime(2026, 12, 12));
      // One set during a day doesn't hold all of it.
      await setSlate(100, dec(12, 9), pk: slate);
      expect(await back(), DateTime(2026, 12, 11));
      // Notifications say nothing about the days before them.
      await f.notify([MatchingFixture.row(dec(2), -5, "KIOSK")]);
      expect(await back(), DateTime(2026, 12, 11));
      await f.statement([MatchingFixture.row(dec(13), -6, "KIOSK")], dec(13), dec(20));
      expect(await back(), DateTime(2026, 12, 11));
      await f.statement([MatchingFixture.row(dec(11), -7, "KIOSK")], dec(11), dec(12));
      expect(await back(), isNull);
    });

    test("the previews say what follows", () async {
      await f.notify([MatchingFixture.row(dec(2), -12.50, "CARD FEE")]);
      await f.cashcaval("opening", "Opening", 500, dec(1));
      await f.run();
      Future<BalanceCheckData> load() => loadBalanceCheck(f.db, f.account, now: dec(20));
      SlateOutcome outcome = previewSlate(
        await load(),
        BalanceRowInput(
            key: "new",
            type: ExternalBalanceType.reading,
            amount: 487.50,
            referenceDate: dec(5),
            enteredByUser: true,
            cleanSlate: true),
      );
      expect([outcome.correction, outcome.accountBefore, outcome.accountAfter],
          [-12.50, 500, 487.50]);
      expect([outcome.leftAlone.toReview, outcome.checkedRows, outcome.slate!.row.key], [1, 0, "new"]);

      String slate = await setSlate(487.50, dec(5));
      await f.run(correcting: {slate});
      outcome = previewSlateDelete(await load(), slate);
      expect([outcome.correction, outcome.accountBefore, outcome.accountAfter],
          [-12.50, 487.50, 500]);
      expect([outcome.leftAlone.toReview, outcome.back.toReview], [0, 1]);
      expect(outcome.slate!.row.startOnly, isTrue);
    });

    test("a preview tells what is left alone from what comes back and what won't match", () async {
      await f.notify([MatchingFixture.row(dec(2), -12.50, "CARD FEE")]);
      await f.cashcaval("opening", "Opening", 500, dec(1));
      await f.db.externalAccountsDao.saveReading(
          balancePk: "r", accountPk: f.account.externalAccountPk, amount: 487.50, referenceDate: dec(5));
      await f.run();
      BalanceRowInput slate(ExternalBalanceType type, double amount, DateTime at) => BalanceRowInput(
          key: "new", type: type, amount: amount, referenceDate: at, enteredByUser: true, cleanSlate: true);
      // Cashcaval lacks the fee by then, so the reading after it doesn't match.
      SlateOutcome outcome = previewSlate(await loadBalanceCheck(f.db, f.account, now: dec(20)),
          slate(ExternalBalanceType.cashcaval, 500, slateEndOf(dec(3))));
      expect([outcome.leftAlone.toReview, outcome.leftAlone.differing, outcome.back.isEmpty], [1, 0, true]);
      expect([outcome.checkedBalances, outcome.checkedDiffering], [1, 1]);

      // One that is dated before a start without a balance removes it, and the fee waits for a review again.
      await f.db.externalAccountsDao.saveSlate(
          balancePk: firstSlateKey(f.account.externalAccountPk),
          accountPk: f.account.externalAccountPk,
          type: ExternalBalanceType.other,
          referenceDate: dec(4));
      outcome = previewSlate(await loadBalanceCheck(f.db, f.account, now: dec(20)),
          slate(ExternalBalanceType.closingBooked, 500, slateEndOf(dec(1))));
      expect([outcome.leftAlone.isEmpty, outcome.back.toReview, outcome.checkedDiffering], [true, 1, 0]);
    });
  });

  test("a clean slate deleted on one device goes with its correction on the other", () async {
    Directory folder = Directory.systemTemp.createTempSync("cashcaval-slate");
    addTearDown(() {
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException catch (e) {
        print("Could not remove ${folder.path}: $e");
      }
    });
    DateTime now = DateTime(2026, 12, 14, 10);
    DateTime clock() => now;
    FakeRemote remote = FakeRemote(clock);
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    Future<void> sync(Device device) async {
      global.database = device.db;
      await device.sync(remote, clock: clock);
      now = now.add(const Duration(minutes: 1));
    }

    Future<void> add(Device device, String pk, double amount, DateTime date) =>
        device.db.into(device.db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value(pk),
              name: pk,
              amount: amount,
              note: "",
              categoryFk: "1",
              walletFk: const Value("0"),
              dateCreated: Value(date),
              paid: const Value(true),
              dateTimeModified: Value(DateTime.now()),
            ));
    Future<Map<String, double>> amounts(Device device) async => {
          for (Transaction t in await device.db.select(device.db.transactions).get())
            t.transactionPk: t.amount,
        };

    global.database = a.db;
    await a.db.into(a.db.wallets).insertOnConflictUpdate(WalletsCompanion.insert(
          walletPk: const Value("0"),
          name: "Current",
          order: 0,
          currency: const Value("ron"),
          dateTimeModified: Value(DateTime.now()),
        ));
    ExternalAccount account = await a.db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank",
      kind: ExternalAccountKind.bankAccount,
      matchFrom: DateTime(2026, 11, 1),
    );
    await add(a, "opening", 500, dec(1));
    String slate = await a.db.externalAccountsDao.saveSlate(
        accountPk: account.externalAccountPk,
        type: ExternalBalanceType.reading,
        amount: 450,
        referenceDate: dec(5));
    await runMatchingForAccount(a.db, account.externalAccountPk, correcting: {slate});
    await sync(a);
    await sync(b);
    expect(await amounts(b), {"opening": 500, correctionKey(slate): -50});

    // Both add to the backlog before they sync: they come to one correction.
    await add(a, "on-a", -10, dec(2));
    global.database = b.db;
    await add(b, "on-b", -15, dec(3));
    await runMatchingForAll(b.db);
    global.database = a.db;
    await runMatchingForAll(a.db);
    for (Device device in [a, b, a, b]) {
      await sync(device);
    }
    for (Device device in [a, b]) {
      global.database = device.db;
      await runMatchingForAll(device.db);
      expect((await amounts(device))[correctionKey(slate)], -25, reason: device.name);
    }

    // One deletes the clean slate while the other changes the backlog again.
    global.database = a.db;
    await a.db.externalAccountsDao.deleteSlate(slate);
    global.database = b.db;
    await add(b, "again-on-b", -5, dec(4));
    await runMatchingForAll(b.db);
    for (Device device in [a, b, a, b]) {
      await sync(device);
    }
    for (Device device in [a, b]) {
      global.database = device.db;
      await runMatchingForAll(device.db);
      expect(await device.db.externalAccountsDao.getBalance(slate), isNull);
      expect(await amounts(device),
          {"opening": 500, "on-a": -10, "on-b": -15, "again-on-b": -5}, reason: device.name);
    }
    await a.db.close();
    await b.db.close();
  });
}
