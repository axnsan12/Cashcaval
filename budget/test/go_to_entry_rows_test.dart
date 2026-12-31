import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show DateUtils;
import 'package:budget/pages/external/goToTransaction.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/defaultPreferences.dart' show AppAnimations;
import 'package:budget/struct/external/reviewQueue.dart' show ReviewEntry;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart' show loadAllLinks;
import 'package:budget/widgets/dateDivider.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart' hide DateUtils;
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'helpers/external_pages_harness.dart' show pumpExternalApp;
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show loadAppFonts;

// "Go to Candidate" opens Search over all accounts, which draws some entries together with others: the sides of a
// transfer, the parts of a purchase, the items of a receipt and what is linked to a transaction. Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });

  const Size phone = Size(360, 740);

  Finder rowOf(String pk) =>
      find.byWidgetPredicate((w) => w is TransactionEntry && w.transaction.transactionPk == pk);
  final Finder header = find.byType(CompositeHeaderRow);
  Finder payerLine(String wallet) =>
      find.byWidgetPredicate((w) => w is PayerLine && w.payer.walletFk == wallet);

  // Adds two transactions a day to each of two accounts, for `days` days.
  Future<void> everyday(MatchingFixture f, int days) => f.db.batch((b) => b.insertAll(f.db.transactions, [
        for (int day = 0; day < days; day++)
          for (var (int i, String wallet) in ["card", "cash", "card", "cash"].indexed)
            TransactionsCompanion.insert(
              transactionPk: Value("e$day.$i"),
              name: "Lunch",
              amount: -10.0 - i,
              note: "",
              categoryFk: "food",
              walletFk: Value(wallet),
              dateCreated: Value(daysAgo(day).add(Duration(hours: 9 + i))),
              paid: const Value(true),
              skipPaid: const Value(true),
            ),
      ]));

  // Opens Search at the entry `ref` names, as Go to Candidate does.
  Future<void> goTo(
    WidgetTester tester,
    MatchingFixture f,
    CashcavalEntryRef ref, {
    double textScale = 1,
  }) async {
    var (AllComposites composites, links, ResolvedEntry entry) = await dbWork(
      tester,
      () async => (await loadAllComposites(f.db), await loadAllLinks(f.db), (await resolveEntry(f.db, ref))!),
    );
    tester.view.physicalSize = phone;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpExternalApp(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => goToEntry(context, ReviewEntry(ref: ref, resolved: entry)),
            child: const Text("open"),
          ),
        ),
      ),
      textScale: textScale,
      allWallets: reviewWallets,
      composites: composites,
      links: links,
    );
    await tester.tap(find.text("open"));
    for (int i = 0; i < 40 && find.byType(TransactionsSearchPage).evaluate().isEmpty; i++) {
      await settle(tester, rounds: 1, step: const Duration(milliseconds: 20));
    }
  }

  // Pumps until something flashes, and returns its place.
  Future<Rect> flashed(WidgetTester tester) async {
    bool isColored(Element flashing) {
      Color? color;
      void visit(Element e) {
        if (e.widget case Container box) {
          color = box.color ?? (box.decoration as BoxDecoration?)?.color;
        } else {
          e.visitChildElements(visit);
        }
      }

      flashing.visitChildElements(visit);
      return color != null && color!.a > 0.01;
    }

    for (int i = 0; i < 150; i++) {
      for (Element flashing in find.byType(FlashingContainer).evaluate()) {
        if (isColored(flashing)) return tester.getRect(find.byElementPredicate((e) => e == flashing));
      }
      await settle(tester, rounds: 1, step: const Duration(milliseconds: 40));
    }
    fail("Nothing flashes");
  }

  // `part` flashes on the screen, and `other` doesn't.
  Future<void> expectFlash(WidgetTester tester, Finder part, {Finder? other}) async {
    Rect flash = await flashed(tester);
    Rect rect = tester.getRect(part);
    expect(flash.contains(rect.center), true, reason: "$flash is not at $rect");
    expect(flash.top, greaterThan(56));
    expect(flash.bottom, lessThan(phone.height));
    if (other != null) {
      expect(flash.overlaps(tester.getRect(other).deflate(3)), false, reason: "$flash reaches ${tester.getRect(other)}");
    }
    expect(tester.takeException(), isNull);
    await settle(tester, rounds: 8, step: const Duration(milliseconds: 500));
  }

  Future<MatchingFixture> fixture(WidgetTester tester, Future<void> Function(MatchingFixture f) fill) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.db.update(f.db.categories).write(const CategoriesCompanion(iconName: Value("image.png")));
      await everyday(f, 60);
      await fill(f);
    });
    return f;
  }

  DateTime at(int day, int hour) => daysAgo(day).add(Duration(hours: hour));

  group("a transfer:", () {
    Future<MatchingFixture> transfer(WidgetTester tester, {int daysBetween = 0}) => fixture(tester, (f) async {
          await f.cashcaval("in", "To cash", 400, at(40, 11), wallet: "cash", category: "0");
          await f.cashcaval("out", "To cash", -400, at(40 + daysBetween, 11), category: "0", paired: "in");
        });

    for (double textScale in [1.0, 1.5]) {
      testWidgets("the side that is the candidate flashes, at $textScale", (tester) async {
        for (var (String side, String other) in [("in", "out"), ("out", "in")]) {
          MatchingFixture f = await transfer(tester);
          await goTo(tester, f, CashcavalEntryRef(transactionPk: side), textScale: textScale);
          await expectFlash(tester, rowOf(side), other: rowOf(other));
          // The two stand together, the outgoing side first.
          expect(tester.getRect(rowOf("out")).bottom, closeTo(tester.getRect(rowOf("in")).top, 1));
          await tester.pumpWidget(Container());
          await tester.pump(const Duration(seconds: 1));
        }
      });
    }

    testWidgets("the other side can have another date", (tester) async {
      MatchingFixture f = await transfer(tester, daysBetween: 6);
      await goTo(tester, f, const CashcavalEntryRef(transactionPk: "in"));
      await expectFlash(tester, rowOf("in"));
      expect(rowOf("out"), findsNothing);
    });

    testWidgets("its fee flashes under it", (tester) async {
      MatchingFixture f = await fixture(tester, (f) async {
        await f.cashcaval("in", "To cash", 400, at(40, 11), wallet: "cash", category: "0");
        await f.cashcaval("out", "To cash", -400, at(40, 11), category: "0", paired: "in");
        await f.cashcaval("fee", "Transfer fee", -2, at(40, 11), category: "fees");
        await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("fee"))).write(
            const TransactionsCompanion(linkedTransactionFk: Value("out"), linkType: Value(TransactionLinkType.fee)));
      });
      await goTo(tester, f, const CashcavalEntryRef(transactionPk: "fee"));
      await expectFlash(tester, rowOf("fee"), other: rowOf("in"));
      expect(tester.getRect(rowOf("fee")).top, greaterThanOrEqualTo(tester.getRect(rowOf("out")).bottom - 1));
    });
  });

  group("a purchase that several accounts paid:", () {
    // Returns its key, and the key of what the cash account paid.
    Future<(MatchingFixture, String, String)> purchase(WidgetTester tester) async {
      late String compositePk, legPk;
      MatchingFixture f = await fixture(tester, (f) async {
        CompositeDraft draft = CompositeDraft(
          name: "Garden Depot",
          walletPk: "card",
          date: at(40, 11),
          total: -300,
          categoryPk: "food",
          items: [
            CompositeItemDraft(name: "Soil", amount: -90, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(amount: -290, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(amount: 30, kind: CompositeItemKind.transfer, transferWalletPk: "savings"),
            CompositeItemDraft(amount: 50, kind: CompositeItemKind.transfer, transferWalletPk: "cash"),
          ],
        );
        await saveComposite(f.db, draft);
        compositePk = draft.compositePk!;
        legPk = (await (f.db.select(f.db.transactions)
                  ..where((t) => t.walletFk.equals("cash") & t.categoryFk.equals("0")))
                .getSingle())
            .transactionPk;
      });
      return (f, compositePk, legPk);
    }

    for (double textScale in [1.0, 1.5]) {
      testWidgets("the line of the account that paid the candidate flashes, at $textScale", (tester) async {
        var (MatchingFixture f, _, String legPk) = await purchase(tester);
        await goTo(tester, f, CashcavalEntryRef(transactionPk: legPk), textScale: textScale);
        await expectFlash(tester, payerLine("cash"), other: payerLine("savings"));
        // It has no row of its own.
        expect(rowOf(legPk), findsNothing);
        expect(header, findsOneWidget);
        expect(tester.getRect(header).top, greaterThan(56));
      });
    }

    testWidgets("the purchase flashes as a whole", (tester) async {
      var (MatchingFixture f, String compositePk, _) = await purchase(tester);
      await goTo(tester, f, CashcavalEntryRef(compositePk: compositePk));
      await expectFlash(tester, header);
      expect(find.descendant(of: header, matching: find.text("Garden Depot")), findsOneWidget);
    });
  });

  for (bool expanded in [false, true]) {
    testWidgets("the header of a receipt flashes, with its items ${expanded ? "open" : "folded"}", (tester) async {
      late String compositePk;
      MatchingFixture f = await fixture(tester, (f) async {
        CompositeDraft draft = CompositeDraft(name: "FreshMart", walletPk: "card", date: at(40, 11), items: [
          CompositeItemDraft(name: "Milk", amount: -20, kind: CompositeItemKind.expense, categoryPk: "food"),
          CompositeItemDraft(name: "Bus card", amount: -35, kind: CompositeItemKind.expense, categoryPk: "transport"),
          CompositeItemDraft(amount: -45, kind: CompositeItemKind.transfer, transferWalletPk: "pending"),
        ]);
        await saveComposite(f.db, draft);
        compositePk = draft.compositePk!;
      });
      globalExpandedComposites.value = {compositePk: expanded};
      addTearDown(() => globalExpandedComposites.value = {});
      await goTo(tester, f, CashcavalEntryRef(compositePk: compositePk));
      await expectFlash(tester, header);
      expect(find.text("Milk").hitTestable(), expanded ? findsOneWidget : findsNothing);
    });
  }

  testWidgets("a refund flashes under its purchase of another account", (tester) async {
    MatchingFixture f = await fixture(tester, (f) async {
      await f.cashcaval("shoes", "Shoes", -410, at(40, 11), wallet: "cash");
      await f.cashcaval("back", "Shoes", 150, at(40, 18));
      await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("back"))).write(
          const TransactionsCompanion(linkedTransactionFk: Value("shoes"), linkType: Value(TransactionLinkType.refund)));
    });
    await goTo(tester, f, const CashcavalEntryRef(transactionPk: "back"));
    await expectFlash(tester, rowOf("back"), other: rowOf("shoes"));
    expect(tester.getRect(rowOf("back")).top, greaterThanOrEqualTo(tester.getRect(rowOf("shoes")).bottom - 1));
  });

  group("no entry is left out:", () {
    testWidgets("upcoming, among many others", (tester) async {
      MatchingFixture f = await fixture(tester, (f) async {
        for (int i = 1; i <= 30; i++) {
          await f.cashcaval("u$i", "Rent $i", -100.0 - i, at(-i, 10),
              wallet: "cash", paid: false, type: TransactionSpecialType.upcoming);
        }
      });
      await goTo(tester, f, const CashcavalEntryRef(transactionPk: "u4"));
      await expectFlash(tester, rowOf("u4"));
    });

    testWidgets("on the same minute as many others", (tester) async {
      MatchingFixture f = await fixture(tester, (f) async {
        for (int i = 0; i < 150; i++) {
          await f.cashcaval("m$i", "Import $i", -1.0 - i, at(40, 0), wallet: i.isEven ? "card" : "cash");
        }
      });
      await goTo(tester, f, const CashcavalEntryRef(transactionPk: "m70"));
      await expectFlash(tester, rowOf("m70"));
    });

    testWidgets("in an archived account, and in the pending reimbursements account", (tester) async {
      for (String wallet in ["savings", "pending"]) {
        MatchingFixture f = await fixture(tester, (f) async {
          await (f.db.update(f.db.wallets)..where((w) => w.walletPk.equals("savings")))
              .write(const WalletsCompanion(archived: Value(true)));
          await f.cashcaval("old", "Old fee", -7, at(40, 11), wallet: wallet, category: "fees");
        });
        await goTo(tester, f, const CashcavalEntryRef(transactionPk: "old"));
        await expectFlash(tester, rowOf("old"));
        await tester.pumpWidget(Container());
        await tester.pump(const Duration(seconds: 1));
      }
    });
  });

  for (AppAnimations animations in [AppAnimations.all, AppAnimations.minimal]) {
    testWidgets("far back: only the days around the entry are built, with ${animations.name} animations",
        (tester) async {
      MatchingFixture f = await fixture(tester, (f) async {
        await f.db.delete(f.db.transactions).go();
        await everyday(f, 250);
      });
      appStateSettings["appAnimations"] = animations.index;
      addTearDown(() => debugOnRebuildDirtyWidget = null);
      Set<String> built = {};
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget case TransactionEntry row) built.add(row.transaction.transactionPk);
      };
      await goTo(tester, f, const CashcavalEntryRef(transactionPk: "e230.1"));
      await flashed(tester);
      debugOnRebuildDirtyWidget = null;
      // The rows that were built since the page opened, also those that are gone again.
      expect(built, contains("e230.1"));
      expect(built.length, lessThan(100));
      await expectFlash(tester, rowOf("e230.1"));
      SearchPageTarget target = tester.widget<TransactionsSearchPage>(find.byType(TransactionsSearchPage)).scrollTo!;
      // The day is complete, so its total is too.
      expect(target.newerRows, 231 * 4);
      expect([for (int i = 0; i < 4; i++) rowOf("e230.$i").evaluate().length], [1, 1, 1, 1]);

      // The days above it are there, in their order, up to the newest.
      ScrollPosition position = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
      position.jumpTo(position.pixels - 400);
      await settle(tester, rounds: 4);
      List<DateTime> days = [
        for (DateDivider d in tester.widgetList<DateDivider>(find.byType(DateDivider))) d.date,
      ];
      expect(days.length, greaterThan(2));
      expect(days, contains(at(229, 12).justDay()));
      expect(days, [...days]..sort((a, b) => b.compareTo(a)));
      for (int i = 0; i < 400 && position.pixels > 0; i++) {
        position.jumpTo((position.pixels - 600).clamp(0, double.infinity));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await settle(tester, rounds: 3);
      expect(position.pixels, 0);
      expect(rowOf("e0.3"), findsOneWidget);
      expect(tester.getRect(rowOf("e0.3")).top, lessThan(400));
      expect(tester.takeException(), isNull);
    });
  }
}
