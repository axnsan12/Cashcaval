import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show getWordedDateShort;
import 'package:budget/pages/addButton.dart';
import 'package:budget/pages/editHomePage.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/linkExternalAccountSheet.dart';
import 'package:budget/pages/homePage/homeExternalData.dart';
import 'package:budget/pages/homePage/homePageExternalAccounts.dart';
import 'package:budget/pages/homePage/homePageReviewQueue.dart';
import 'package:budget/pages/homePage/homePageWalletList.dart';
import 'package:budget/pages/homePage/homePageWalletSwitcher.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/accountCard.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show BalanceWarningIcon;
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/walletEntry.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph, RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/slate_fixture.dart' show bankListsSince;
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// The external accounts as a home section (EA-58, docs/features/external-accounts.md §5.1), on the
// fixture's shadow account of Card and accounts linked next to it. Data is invented.

const Key linkKey = ValueKey("home-external-account-link");

Finder cardOf(String accountPk) => find.byKey(ValueKey("home-external-account-" + accountPk));

// The balance text of a card, with the no-break spaces of money formats turned into plain ones.
Finder textIn(Finder card, String text) => find.descendant(
      of: card,
      matching: find.byWidgetPredicate((w) =>
          w is Text && (w.data ?? "").replaceAll("\u00a0", " ").contains(text)),
    );

// The warning signs of a card, and what their tooltip says.
Finder warningsIn(Finder card) =>
    find.descendant(of: card, matching: find.byType(BalanceWarningIcon));

String warningOf(WidgetTester tester, Finder card) =>
    tester.widget<BalanceWarningIcon>(warningsIn(card)).message.replaceAll("\u00a0", " ");

// The data that a home section of `type` shows.
HomeExternalData? dataOf(WidgetTester tester, Type type) =>
    (tester.state(find.byType(type)) as HomeExternalDataState).externalData;

// Counts how often the home sections load their data: each load lists the external accounts once.
class HomeLoads extends QueryInterceptor {
  int count = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
      QueryExecutor executor, String statement, List<Object?> args) {
    if (statement.contains('FROM "external_accounts" ORDER BY')) count++;
    return executor.runSelect(statement, args);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  Future<void> pumpSection(
    WidgetTester tester, {
    double textScale = 1,
    Size size = const Size(400, 1200),
    Widget section = const HomePageExternalAccounts(),
    Finder? until,
  }) async {
    await pumpAndPush(
      tester,
      Scaffold(body: ListView(children: [section])),
      textScale: textScale,
      size: size,
    );
    await settleIo(tester, until: appears(until ?? find.byKey(linkKey)));
  }

  // Links a second external account, to the Savings account.
  Future<ExternalAccount> linkSavings(MatchingFixture f) =>
      f.db.externalAccountsDao.createAccount(
        walletPk: "savings",
        currency: "ron",
        name: "Meridian Savings",
        kind: ExternalAccountKind.bankAccount,
        matchFrom: daysAgo(60),
      );

  // The fixture's accounts, where the account `pk` has another name.
  AllWallets renamed(String pk, String name) {
    List<TransactionWallet> list = [
      for (TransactionWallet w in reviewWallets.list) w.walletPk == pk ? w.copyWith(name: name) : w,
    ];
    return AllWallets(list: list, indexedByPk: {for (TransactionWallet w in list) w.walletPk: w});
  }

  Future<void> read(MatchingFixture f, String accountPk, double amount, {int minutesAgo = 5}) =>
      f.db.externalAccountsDao.saveReading(
        accountPk: accountPk,
        amount: amount,
        referenceDate: DateTime.now().subtract(Duration(minutes: minutesAgo)),
      );

  testWidgets('a matching account shows its balance and that it matches', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalAccount savings = await dbWork(tester, () async {
      ExternalAccount a = await linkSavings(f);
      await f.cashcaval("salary", "Salary", 1250.50, daysAgo(3), wallet: "savings");
      await read(f, a.externalAccountPk, 1250.50);
      return a;
    });
    await pumpSection(tester);
    Finder card = cardOf(savings.externalAccountPk);
    expect(textIn(card, "Savings"), findsOneWidget);
    expect(textIn(card, "Meridian"), findsNothing);
    expect(textIn(card, "1,250.50"), findsOneWidget);
    expect(textIn(card, "Balance matches"), findsOneWidget);
    expect(warningsIn(card), findsNothing);
    // External accounts have no color of their own, so a bank icon stands in its place.
    AccountCard shown = tester
        .widget(find.descendant(of: card, matching: find.byType(AccountCard)));
    expect(shown.color, isNull);
    expect(find.descendant(of: card, matching: find.byIcon(Icons.account_balance_rounded)),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a balance that differs shows by how much', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalAccount savings = await dbWork(tester, () async {
      ExternalAccount a = await linkSavings(f);
      await f.cashcaval("salary", "Salary", 1250.50, daysAgo(3), wallet: "savings");
      await read(f, a.externalAccountPk, 1200.50);
      return a;
    });
    await pumpSection(tester);
    Finder card = cardOf(savings.externalAccountPk);
    expect(textIn(card, "1,200.50"), findsOneWidget);
    expect(textIn(card, "Balance differs by"), findsOneWidget);
    expect(textIn(card, "50.00"), findsOneWidget);
    expect(warningsIn(card), findsOneWidget);
  });

  for (double textScale in [1.0, 1.5]) {
    testWidgets('a balance that differs gets a warning sign while rows wait for review, at text scale $textScale',
        (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        // The amount is wider than the name, so the sign needs room of its own.
        await f.cashcaval("salary", "Salary", 12345.50, daysAgo(3));
        await f.notify([MatchingFixture.row(daysAgo(2), -77.77, "NO SUCH SHOP")]);
        await f.run();
        await read(f, f.accountPk, 12300.25);
      });
      await pumpSection(tester, textScale: textScale, size: const Size(360, 1200));
      Finder card = cardOf(f.accountPk);
      Finder amount = textIn(card, "12,300.25");
      await settleIo(tester, until: appears(amount));
      expect(textIn(card, "1 to review"), findsOneWidget);
      expect(textIn(card, "Balance differs"), findsNothing);
      expect(warningsIn(card), findsOneWidget);
      expect(warningOf(tester, card), contains("Balance differs by 45.25"));

      expect(tester.takeException(), isNull);
      Rect sign = tester.getRect(find.descendant(of: warningsIn(card), matching: find.byType(Icon)));
      Rect shown = tester.getRect(amount);
      Rect box = tester.getRect(card);
      expect(sign.left, greaterThan(shown.right));
      expect(sign.left, lessThan(shown.right + 10));
      expect(sign.center.dy, closeTo(shown.center.dy, 3 * textScale));
      expect(sign.right, lessThanOrEqualTo(box.right - 26 + 0.5));
      expect(box.right, lessThan(360));
      expect(sign.overlaps(tester.getRect(find.descendant(
          of: card, matching: find.byIcon(Icons.account_balance_rounded)))), isFalse);
      for (Finder text in [amount, textIn(card, "1 to review")]) {
        RenderParagraph paragraph =
            tester.renderObject(find.descendant(of: text, matching: find.byType(RichText)));
        expect(paragraph.didExceedMaxLines, isFalse);
      }
    });
  }

  testWidgets('rows to review come before the balance check', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([
        MatchingFixture.row(daysAgo(3), -31.00, "BAKERY ROSE"),
        MatchingFixture.row(daysAgo(2), -77.77, "NO SUCH SHOP"),
      ]);
      await f.run();
      await read(f, f.accountPk, -108.77);
    });
    await pumpSection(tester);
    Finder card = cardOf(f.accountPk);
    expect(textIn(card, "2 to review"), findsOneWidget);
    expect(textIn(card, "108.77"), findsOneWidget);
    expect(textIn(card, "Balance"), findsNothing);
  });

  testWidgets('transactions that do not add up to the balance get a warning sign', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalAccount savings = await dbWork(tester, () async {
      ExternalAccount a = await linkSavings(f);
      await bankListsSince(f.db, a.externalAccountPk, daysAgo(90));
      await bankListsSince(f.db, f.accountPk, daysAgo(90));
      await read(f, a.externalAccountPk, 500);
      await read(f, f.accountPk, 100, minutesAgo: 5 * 24 * 60);
      await f.cashcaval("salary", "Salary", 500, daysAgo(20), wallet: "savings");
      await f.cashcaval("opening", "Opening", 64, daysAgo(20));
      await f.notify([MatchingFixture.row(daysAgo(2), -31.00, "BAKERY ROSE")]);
      await f.run();
      // 100 - 31 is 69.
      await read(f, f.accountPk, 64);
      return a;
    });
    await pumpSection(tester);
    Finder card = cardOf(f.accountPk);
    expect(warningsIn(card), findsOneWidget);
    // The status is about the review, and the sign says what else is wrong.
    expect(textIn(card, "1 to review"), findsOneWidget);
    expect(warningOf(tester, card), "1 balance doesn't match");
    Rect amount = tester.getRect(textIn(card, "64"));
    expect(tester.getRect(warningsIn(card)).left, greaterThan(amount.right));
    // The balance of the other account has no transactions to check it.
    expect(textIn(cardOf(savings.externalAccountPk), "500 RON"), findsOneWidget);
    expect(warningsIn(cardOf(savings.externalAccountPk)), findsNothing);

    // With a difference on top, the one sign tells of the difference.
    await dbWorkBehind(tester, () => f.cashcaval("gift", "Gift", 25, daysAgo(19)));
    await settleIo(tester, until: () async => warningOf(tester, card).contains("differs"));
    expect(warningOf(tester, card), contains("Balance differs by 25"));
    expect(warningsIn(card), findsOneWidget);
  });

  testWidgets('an account without a balance says so instead of showing 0', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    // Without checks, the line says something about the account.
    await dbWork(tester, () => f.db.externalAccountsDao.setCheckDays(f.accountPk, 0));
    await pumpSection(tester);
    Finder card = cardOf(f.accountPk);
    expect(textIn(card, "No balance yet"), findsOneWidget);
    expect(textIn(card, "No transactions yet"), findsOneWidget);
    expect(find.descendant(of: card, matching: find.byType(AmountAccount)), findsNothing);
    expect(textIn(card, "0"), findsNothing);
  });

  testWidgets('a balance that only waits for a newer one shows its day', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    DateTime end = daysAgo(40);
    ExternalAccount savings = await dbWork(tester, () async {
      ExternalAccount a = await linkSavings(f);
      await f.db.externalAccountsDao.setCheckDays(a.externalAccountPk, 90);
      await bankListsSince(f.db, a.externalAccountPk, daysAgo(90));
      await f.db.into(f.db.externalBalances).insert(ExternalBalancesCompanion.insert(
            externalAccountFk: a.externalAccountPk,
            type: ExternalBalanceType.closingBooked,
            amount: 640,
            referenceDate: end,
          ));
      await f.cashcaval("salary", "Salary", 640, daysAgo(45), wallet: "savings");
      await f.cashcaval("book", "Book", -40, daysAgo(3), wallet: "savings");
      return a;
    });
    await pumpSection(tester);
    Finder card = cardOf(savings.externalAccountPk);
    expect(textIn(card, "640"), findsOneWidget);
    expect(
        textIn(
            card,
            "Balance from " +
                getWordedDateShort(end,
                    includeYear: end.year != DateTime.now().year, showTodayTomorrow: false)),
        findsOneWidget);
    expect(warningsIn(card), findsNothing);
  });

  testWidgets('a tap opens the page of that external account', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalAccount savings = await dbWork(tester, () => linkSavings(f));
    await pumpSection(tester);
    await tester.tap(cardOf(savings.externalAccountPk));
    await settleIo(tester, until: appears(find.byType(ExternalAccountPage)));
    expect(tester.widget<ExternalAccountPage>(find.byType(ExternalAccountPage)).externalAccountPk,
        savings.externalAccountPk);
  });

  testWidgets('without an external account, the section takes no space', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () => f.db.externalAccountsDao.unlinkAccount(f.accountPk));
    Finder section = find.byType(HomePageExternalAccounts);
    // Something above it, as on the home page: the test finders skip a list item without height.
    await pumpSection(
      tester,
      until: section,
      section: const Column(children: [Text("Accounts"), HomePageExternalAccounts()]),
    );
    await settleIo(tester, until: () async => dataOf(tester, HomePageExternalAccounts) != null);
    expect(dataOf(tester, HomePageExternalAccounts), isNotNull);
    expect(find.byKey(linkKey), findsNothing);
    expect(tester.getSize(section).height, 0);
    // The first link brings the row, and unlinking takes it away again.
    ExternalAccount savings = await dbWorkBehind(tester, () => linkSavings(f));
    await settleIo(tester, until: appears(cardOf(savings.externalAccountPk)));
    expect(find.byKey(linkKey), findsOneWidget);
    expect(tester.getSize(section).height, greaterThan(0));
    await dbWorkBehind(
        tester, () => f.db.externalAccountsDao.unlinkAccount(savings.externalAccountPk));
    await settleIo(tester, until: disappears(find.byKey(linkKey)));
    expect(tester.getSize(section).height, 0);
  });

  testWidgets('the last card links another account', (tester) async {
    await openReviewFixture(tester);
    await pumpSection(tester);
    await tester.ensureVisible(find.byKey(linkKey));
    await tester.tap(find.byType(AddButton));
    await settleIo(tester, until: appears(find.text("Savings")));
    // The account that has an external account already isn't offered.
    expect(find.descendant(of: find.byType(PopupFramework), matching: find.text("Card")), findsNothing);
    await tester.tap(find.text("Savings"));
    await settleIo(tester, until: appears(find.byType(LinkExternalAccountSheet)));
    expect(find.byType(LinkExternalAccountSheet), findsOneWidget);
  });

  testWidgets('the row follows links, renames and unlinks', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    AllWallets wallets = reviewWallets;
    late StateSetter update;
    await pumpSection(
      tester,
      section: StatefulBuilder(builder: (context, setState) {
        update = setState;
        return Provider<AllWallets>.value(value: wallets, child: const HomePageExternalAccounts());
      }),
    );
    expect(find.byType(HomeExternalAccountCard), findsOneWidget);
    ExternalAccount savings = await dbWorkBehind(tester, () => linkSavings(f));
    await settleIo(tester, until: appears(cardOf(savings.externalAccountPk)));
    expect(find.byType(HomeExternalAccountCard), findsNWidgets(2));
    // The link card stays last.
    expect(tester.getRect(find.byKey(linkKey)).left,
        greaterThanOrEqualTo(tester.getRect(cardOf(savings.externalAccountPk)).right));
    expect(textIn(cardOf(savings.externalAccountPk), "Savings"), findsOneWidget);
    // The card has the name that its Cashcaval account has now.
    update(() => wallets = renamed("savings", "Joint"));
    await tester.pump();
    expect(textIn(cardOf(savings.externalAccountPk), "Joint"), findsOneWidget);
    expect(find.text("Savings"), findsNothing);
    await dbWorkBehind(tester, () => f.db.externalAccountsDao.unlinkAccount(f.accountPk));
    await settleIo(tester, until: disappears(cardOf(f.accountPk)));
    expect(find.byType(HomeExternalAccountCard), findsOneWidget);
  });

  testWidgets('an archived account keeps its external account off the home page', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalAccount savings = await dbWork(tester, () => linkSavings(f));
    AllWallets archived = AllWallets(list: reviewWallets.list, indexedByPk: {
      ...reviewWallets.indexedByPk,
      "card": reviewWallets.indexedByPk["card"]!.copyWith(archived: true),
    });
    await pumpSection(
      tester,
      section: Provider<AllWallets>.value(value: archived, child: const HomePageExternalAccounts()),
    );
    expect(cardOf(f.accountPk), findsNothing);
    expect(cardOf(savings.externalAccountPk), findsOneWidget);
  });

  testWidgets('rebuilding the home page does not load the accounts again', (tester) async {
    await openReviewFixture(tester);
    late StateSetter rebuild;
    await pumpSection(
      tester,
      section: StatefulBuilder(builder: (context, setState) {
        rebuild = setState;
        // The home page builds a new widget each time, so this one isn't const either.
        return HomePageExternalAccounts(key: ValueKey("section"));
      }),
    );
    HomeExternalData? before = dataOf(tester, HomePageExternalAccounts);
    for (int i = 0; i < 5; i++) {
      rebuild(() {});
      await settleIo(tester, rounds: 3);
    }
    expect(before, isNotNull);
    expect(dataOf(tester, HomePageExternalAccounts), same(before));
  });

  const Map<String, List<Widget>> sectionOrders = {
    'the review queue above the external accounts': [
      HomePageReviewQueue(),
      HomePageExternalAccounts(),
    ],
    'the external accounts above the review queue': [
      HomePageExternalAccounts(),
      HomePageReviewQueue(),
    ],
    'only the external accounts': [HomePageExternalAccounts()],
    'only the review queue': [HomePageReviewQueue()],
  };
  for (MapEntry<String, List<Widget>> order in sectionOrders.entries) {
    testWidgets('opening the home page loads once with ${order.key}', (tester) async {
      HomeLoads loads = HomeLoads();
      MatchingFixture f = await openReviewFixture(tester, interceptor: loads);
      await dbWork(tester, () async {
        await f.notify([MatchingFixture.row(daysAgo(2), -77.77, "NO SUCH SHOP")]);
        await f.run();
        await read(f, f.accountPk, -77.77);
      });
      loads.count = 0;
      await pumpSection(
        tester,
        until: find.textContaining("1 to review"),
        section: Column(children: order.value),
      );
      // A second load would follow the first one at once.
      await settleIo(tester, rounds: 10);
      expect(loads.count, 1);
      if (order.value.any((section) => section is HomePageExternalAccounts)) {
        expect(textIn(cardOf(f.accountPk), "77.77"), findsOneWidget);
      }
    });
  }

  testWidgets('shares one load with the review queue section', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(2), -77.77, "NO SUCH SHOP")]);
      await f.run();
      await read(f, f.accountPk, -77.77);
    });
    bool showCards = false;
    late StateSetter update;
    await pumpSection(
      tester,
      until: find.byKey(const ValueKey("home-review-queue")),
      section: StatefulBuilder(builder: (context, setState) {
        update = setState;
        return Column(children: [
          HomePageReviewQueue(),
          if (showCards) HomePageExternalAccounts(),
        ]);
      }),
    );
    update(() => showCards = true);
    // The amount counts up to its value.
    await settleIo(tester, until: appears(textIn(cardOf(f.accountPk), "77.77")));
    expect(textIn(cardOf(f.accountPk), "1 to review"), findsOneWidget);
    expect(dataOf(tester, HomePageExternalAccounts)!.queues,
        same(dataOf(tester, HomePageReviewQueue)!.queues));

    // A change reaches both.
    await dbWorkBehind(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(1), -12, "CORNER KIOSK")]);
      await f.run();
    });
    await settleIo(tester, until: appears(textIn(cardOf(f.accountPk), "2 to review")));
    expect(find.text("2 to review"), findsNWidgets(2));
    expect(dataOf(tester, HomePageExternalAccounts)!.queues,
        same(dataOf(tester, HomePageReviewQueue)!.queues));

    // The review queue goes on by itself after the cards are switched off.
    update(() => showCards = false);
    await dbWorkBehind(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(1), -13, "CORNER BAKERY")]);
      await f.run();
    });
    await settleIo(tester, until: appears(find.text("3 to review")));
    expect(find.text("3 to review"), findsOneWidget);
  });

  for (double textScale in [0.72, 1.0, 1.3, 1.5, 2.0]) {
    testWidgets('the cards match the account cards at text scale $textScale', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      // The card of Card comes first, as it was added first.
      appStateSettings["externalAccountsOrder"] = "custom";
      ExternalAccount savings = await dbWork(tester, () async {
        ExternalAccount a = await linkSavings(f);
        await f.db.update(f.db.wallets).write(const WalletsCompanion(
            homePageWidgetDisplay: Value([HomePageWidgetDisplay.WalletSwitcher])));
        await f.cashcaval("salary", "Salary", 1234567.89, daysAgo(3), wallet: "savings");
        await read(f, a.externalAccountPk, 1234000.12);
        return a;
      });
      await pumpSection(
        tester,
        textScale: textScale,
        size: const Size(360, 1200),
        section: ListenableProvider<SelectedWalletPk>.value(
          value: SelectedWalletPk(selectedWalletPk: "cash"),
          child: Provider<AllWallets>.value(
            value: renamed("savings", "Meridian International Premium Savings Account for the Whole Family"),
            child: Column(children: [HomePageWalletSwitcher(), HomePageExternalAccounts()]),
          ),
        ),
      );
      await settleIo(tester, until: appears(find.byType(WalletEntry)));
      expect(tester.takeException(), isNull);

      Rect wallet = tester.getRect(find.byType(WalletEntry).first);
      Rect external = tester.getRect(cardOf(f.accountPk));
      Rect long = tester.getRect(cardOf(savings.externalAccountPk));
      Rect link = tester.getRect(find.byKey(linkKey));
      Color? colorOf(Finder card) => tester
          .widget<AccountCard>(find.descendant(of: card, matching: find.byType(AccountCard)))
          .color;
      expect(colorOf(find.byType(WalletEntry).first), isNotNull);
      expect(colorOf(cardOf(f.accountPk)), isNull);
      expect(external.left, wallet.left);
      expect(external.height, wallet.height);
      expect(long.height, wallet.height);
      expect(link.height, wallet.height);
      expect(long.top, external.top);
      // A name is never cut off, as on the card of an account. A long status shrinks.
      Finder status = textIn(cardOf(savings.externalAccountPk), "Balance differs by");
      expect(tester.getRect(status).width, lessThanOrEqualTo(360 - 48 - AccountCard.extraWidth));
      RenderParagraph name = tester.renderObject(find.descendant(
          of: textIn(cardOf(savings.externalAccountPk), "Meridian International"),
          matching: find.byType(RichText)));
      expect(name.didExceedMaxLines, isFalse);
      for (Finder line in [
        find.descendant(
            of: cardOf(savings.externalAccountPk), matching: find.byType(AmountAccount)),
        status,
      ]) {
        Rect shown = tester.getRect(line);
        expect(shown.left, closeTo(long.left + 26, 0.5));
        expect(shown.right, lessThanOrEqualTo(long.right - 26 + 0.5));
      }
      RenderParagraph paragraph = tester.renderObject(
          find.descendant(of: status, matching: find.byType(RichText)));
      expect(paragraph.didExceedMaxLines, isFalse);
      // At the normal text size, everything keeps its full size.
      if (textScale <= 1) {
        expect(tester.getRect(status).width, closeTo(tester.getSize(status).width, 0.01));
      }
      // The link card's label fits inside it.
      Rect label = tester.getRect(find.text("Add Shadow Account"));
      expect(label.left, greaterThanOrEqualTo(link.left + 6));
      expect(label.right, lessThanOrEqualTo(link.right - 6));
      expect(label.bottom, lessThanOrEqualTo(link.bottom));
    });
  }

  for (double textScale in [0.72, 1.0, 1.3, 1.5, 2.0]) {
    testWidgets('a linked account has a chain, and a card of the same size, at text scale $textScale',
        (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        // The name is the widest line of both cards.
        await f.db.update(f.db.wallets).write(const WalletsCompanion(
            name: Value("Everyday Spending"),
            homePageWidgetDisplay: Value([HomePageWidgetDisplay.WalletSwitcher])));
        await f.cashcaval("salary", "Salary", 45, daysAgo(3));
        await read(f, f.accountPk, 45);
      });
      await pumpSection(
        tester,
        textScale: textScale,
        size: const Size(360, 1200),
        section: ListenableProvider<SelectedWalletPk>.value(
          value: SelectedWalletPk(selectedWalletPk: "cash"),
          child: Provider<AllWallets>.value(
            value: renamed("card", "Everyday Spending"),
            child: Column(children: [HomePageWalletSwitcher(), HomePageExternalAccounts()]),
          ),
        ),
      );
      await settleIo(tester, until: appears(find.byType(WalletEntry)));
      await settleIo(tester, until: appears(textIn(cardOf(f.accountPk), "45")));
      Finder walletOf(String pk) => find.byWidgetPredicate(
          (w) => w is WalletEntry && w.walletWithDetails.wallet.walletPk == pk);
      Finder iconIn(Finder card, IconData icon) =>
          find.descendant(of: card, matching: find.byIcon(icon));
      Finder card = walletOf("card");
      Finder external = cardOf(f.accountPk);
      expect(tester.getSize(external), tester.getSize(card));

      // Only the account with an external one has the chain.
      expect(iconIn(card, Icons.link_rounded), findsOneWidget);
      expect(find.byIcon(Icons.link_rounded), findsOneWidget);
      expect(iconIn(external, Icons.account_balance_rounded), findsOneWidget);
      // The bank icon is where the dot is, and the chain is below it, clear of the line beside it.
      Rect box = tester.getRect(card);
      Rect chain = tester.getRect(iconIn(card, Icons.link_rounded));
      Rect bank = tester.getRect(iconIn(external, Icons.account_balance_rounded));
      Rect externalBox = tester.getRect(external);
      Rect dot = tester.getRect(find.descendant(
          of: card,
          matching: find.byWidgetPredicate((w) =>
              w is Container &&
              w.constraints == BoxConstraints.tightFor(width: 20, height: 20))));
      expect(bank.shift(box.topLeft - externalBox.topLeft), dot);
      expect(chain.center.dx, dot.center.dx);
      expect(box.bottom - chain.bottom, closeTo(dot.top - box.top, 0.01));
      expect(chain.top, greaterThan(dot.bottom));
      expect(tester.getRect(textIn(card, "transaction")).right, lessThanOrEqualTo(chain.left));

      await dbWorkBehind(tester, () => f.db.externalAccountsDao.unlinkAccount(f.accountPk));
      await settleIo(tester, until: disappears(find.byIcon(Icons.link_rounded)));
      expect(card, findsOneWidget);
    });
  }

  // 0.72 is 85 % in the app on top of 85 % in the system.
  for (double textScale in [0.72, 0.85, 1.0, 1.3, 1.5]) {
    testWidgets('the mark of a wrong balance lines up with the amount at text scale $textScale',
        (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        await f.db.update(f.db.wallets).write(const WalletsCompanion(
            homePageWidgetDisplay: Value([
          HomePageWidgetDisplay.WalletSwitcher,
          HomePageWidgetDisplay.WalletList,
        ])));
        await f.cashcaval("salary", "Salary", 450, daysAgo(3));
        await read(f, f.accountPk, 400);
      });
      GlobalKey picture = GlobalKey();
      await pumpSection(
        tester,
        textScale: textScale,
        size: const Size(500, 1200),
        until: find.byKey(const ValueKey("balance-mismatch-mark-card")),
        section: ListenableProvider<SelectedWalletPk>.value(
          value: SelectedWalletPk(selectedWalletPk: "cash"),
          child: RepaintBoundary(
            key: picture,
            child: Column(children: [HomePageWalletSwitcher(), HomePageWalletList()]),
          ),
        ),
      );
      Finder amounts = find.byWidgetPredicate(
          (w) => w is Text && (w.data ?? "").replaceAll("\u00a0", " ").endsWith("450 RON"));
      Finder marks = find.byKey(const ValueKey("balance-mismatch-mark-card"));
      await settleIo(tester,
          until: () async => amounts.evaluate().length == 2 && marks.evaluate().length == 2);

      const double scale = 4;
      RenderRepaintBoundary boundary =
          picture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      Offset origin = boundary.localToGlobal(Offset.zero);
      (ByteData, int) pixels = await dbWorkBehind(tester, () async {
        ui.Image image = await boundary.toImage(pixelRatio: scale);
        return ((await image.toByteData())!, image.width);
      });
      // Returns the first and last row inside `area` that hold a pixel much darker than the card.
      (double, double) inkRows(Rect area) {
        Rect r = area.shift(-origin);
        List<int> rows = [
          for (int y = (r.top * scale).round(); y < (r.bottom * scale).round(); y++)
            if ([
              for (int x = (r.left * scale).round(); x < (r.right * scale).round(); x++)
                pixels.$1.getUint8((y * pixels.$2 + x) * 4 + 2),
            ].any((blue) => blue < 150))
              y,
        ];
        return (rows.first / scale, (rows.last + 1) / scale);
      }

      // The card first, then the row of the accounts list.
      for (int i = 0; i < 2; i++) {
        Rect amount = tester.getRect(amounts.at(i));
        // The end of the amount holds only the capitals of the currency.
        var (double top, double bottom) =
            inkRows(Rect.fromLTRB(amount.right - amount.width / 4, amount.top, amount.right, amount.bottom));
        var (double markTop, double markBottom) = inkRows(tester.getRect(marks.at(i)).inflate(2));
        // The mark has the height of the capitals at any text size, and stands on their baseline.
        expect(markTop, closeTo(top, 0.5), reason: "top, place $i");
        expect(markBottom, closeTo(bottom, 0.5), reason: "base, place $i");
      }
    });
  }

  group('Edit Home', () {
    Future<void> pumpEditHome(WidgetTester tester, Size size) async {
      await pumpAndPush(tester, EditHomePage(), size: size);
      await settleIo(tester, until: appears(find.text("Shadow Accounts")));
    }

    Finder row() => find.ancestor(
        of: find.text("Shadow Accounts"), matching: find.byType(HomePageEditRowEntry));
    Finder toggle(String tooltip) =>
        find.descendant(of: row(), matching: find.byTooltip(tooltip));

    testWidgets('switches the section off and on', (tester) async {
      await openReviewFixture(tester);
      await pumpEditHome(tester, const Size(400, 2400));
      await tester.ensureVisible(row());
      await tester.tap(toggle("Hide from Home"));
      await tester.pump(const Duration(milliseconds: 500));
      expect(appStateSettings["showExternalAccounts"], isFalse);
      expect(appStateSettings["showExternalAccountsFullScreen"], isTrue);
      await tester.ensureVisible(row());
      await tester.tap(toggle("Show on Home"));
      await tester.pump(const Duration(milliseconds: 500));
      expect(appStateSettings["showExternalAccounts"], isTrue);
      await tester.tap(find.text("Shadow Accounts"));
      await settleIo(tester, until: appears(find.text("Issues First")));
      expect(find.text("Custom Order"), findsOneWidget);
    });

    testWidgets('switches the double column layout by itself', (tester) async {
      await openReviewFixture(tester);
      await pumpEditHome(tester, const Size(1400, 2400));
      await tester.ensureVisible(row());
      await tester.tap(toggle("Hide from Home"));
      await tester.pump(const Duration(milliseconds: 500));
      expect(appStateSettings["showExternalAccountsFullScreen"], isFalse);
      expect(appStateSettings["showExternalAccounts"], isTrue);
    });

    testWidgets('an order with a section this version does not know still opens', (tester) async {
      await openReviewFixture(tester);
      appStateSettings["homePageOrder"] = [
        "wallets",
        "somethingNew",
        ...List<String>.from(appStateSettings["homePageOrder"]).skip(1),
      ];
      await pumpEditHome(tester, const Size(400, 2400));
      expect(row(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
