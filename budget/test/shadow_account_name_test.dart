import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalAccountsPage.dart';
import 'package:budget/struct/external/balanceDue.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/account_text.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// A shadow account shows the name of its Cashcaval account. The name that the table stores, "Northbank card" in the
// fixture, shows only when that account is missing. All data is invented.

const String stored = "Northbank card";

void main() {
  setUpAll(loadAppFonts);

  group("the name", () {
    late MatchingFixture f;
    setUp(() async {
      f = MatchingFixture();
      await f.setUp();
    });
    tearDown(() => f.tearDown());

    Future<Set<String>> names() async => {
          await f.db.externalAccountsDao.nameOf(f.account),
          (await f.db.externalAccountsDao.accountNames())[f.accountPk]!,
          (await loadBalanceDues(f.db)).single.name,
        };

    test("is the one that the Cashcaval account has now", () async {
      expect(await names(), {"Card"});
      TransactionWallet wallet = await f.db.getWalletInstance("card");
      await f.db.createOrUpdateWallet(wallet.copyWith(name: "Everyday"));
      expect(await names(), {"Everyday"});
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      expect(account.storedName, stored);
      expect(account.dateTimeModified, f.account.dateTimeModified, reason: "a rename doesn't write the shadow account");
    });

    test("is the stored one while the Cashcaval account is missing", () async {
      await f.db.customStatement("PRAGMA foreign_keys = OFF");
      await (f.db.delete(f.db.wallets)..where((w) => w.walletPk.equals("card"))).go();
      expect(await f.db.externalAccountsDao.nameOf(f.account), stored);
      expect((await f.db.externalAccountsDao.accountNames())[f.accountPk], stored);
      expect(f.account.nameIn(reviewWallets.indexedByPk), "Card");
      expect(f.account.nameIn(const {}), stored);
    });
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("the list and the account's page show it with the institution, at text scale $scale", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        ExternalAccountsDao dao = f.db.externalAccountsDao;
        await dao.updateAccount(f.account.copyWith(institution: const Value("Northbank International")));
        await dao.createAccount(walletPk: "savings", currency: "ron", name: "Old", kind: ExternalAccountKind.other);
      });
      await pumpAndPush(tester, const ExternalAccountsPage(), textScale: scale, size: const Size(360, 1200));
      Finder card = find.byKey(ValueKey("external-account-card-" + f.accountPk));
      await settleIo(tester, until: appears(card));
      expect(find.textContaining(stored), findsNothing);
      expect(find.textContaining("Old"), findsNothing);
      Finder titles = find.byType(ShadowAccountTitle);
      expect(titles, findsNWidgets(2));
      Finder name = find.descendant(of: card, matching: findAccountText("● Card"));
      expect(name, findsOneWidget);
      expectCircles(find.descendant(of: titles, matching: find.byType(AccountText)));
      Finder institution = find.descendant(of: card, matching: find.text("Northbank International"));
      expect(tester.getRect(institution).right, lessThanOrEqualTo(tester.getRect(card).right));
      expect(tester.getRect(institution).overlaps(tester.getRect(name)), isFalse);
      expect(tester.takeException(), isNull);

      await tester.tap(card);
      Finder header = find.byKey(const ValueKey("external-account-header"));
      await settleIo(tester, until: appears(header));
      Finder page = find.byType(ExternalAccountPage);
      expect(find.descendant(of: page, matching: find.text("Card")), findsWidgets);
      expect(find.descendant(of: header, matching: find.text("Shadow Account · Card · Northbank International")),
          findsOneWidget);
      expect(find.textContaining(stored), findsNothing);
      expect(find.byKey(const ValueKey("external-account-name")), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
