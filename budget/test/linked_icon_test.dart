import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/entryCallbacks.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart' show AllLinks;
import 'package:budget/widgets/transactionEntry/chipLine.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The link in the account chip of a list row (docs/features/external-accounts.md §5.5): where it shows,
// that it follows the links, and that the row keeps its layout. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late MatchingFixture opened;
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
    registerExternalEntryCallbacks(() => opened.db);
  });

  Finder icon = find.byKey(const ValueKey("account-tag-link"));
  Finder iconIn(String name) =>
      find.descendant(of: find.widgetWithText(TransactionTag, name), matching: icon);

  Future<void> show(WidgetTester tester, Widget rows, {double textScale = 1}) => pumpAndPush(
        tester,
        WatchLinkedEntries(child: Scaffold(body: rows)),
        textScale: textScale,
        size: const Size(360, 800),
      );

  // Waits for database work while the list is open. The list's queries run on the fake clock, so frames have to
  // go on until the work is done.
  Future<void> change(WidgetTester tester, Future<void> work) async {
    bool done = false;
    work.whenComplete(() => done = true);
    await settleIo(tester, until: () async => done);
    await settleLong(tester, rounds: 3);
  }

  Future<Transaction> stored(MatchingFixture f, String pk) => f.db.getTransactionFromPk(pk);

  testWidgets("the link follows a link that is made and removed while the list is open", (tester) async {
    MatchingFixture f = opened = await openReviewFixture(tester);
    appStateSettings["showAccountLabelTagInTransactionEntry"] = true;
    late List<Transaction> rows;
    await dbWork(tester, () async {
      await f.cashcaval("zip", "ZipRide", -23.40, daysAgo(2));
      await f.cashcaval("cash", "Lunch", -8, daysAgo(2), wallet: "cash");
      await f.notify([MatchingFixture.row(daysAgo(2), -23.40, "PAYPOINT")]);
      rows = [await stored(f, "zip"), await stored(f, "cash")];
    });
    await show(tester, Column(children: [for (Transaction t in rows) TransactionEntryTag(transaction: t)]));
    expect(icon, findsNothing);
    ExternalTransaction x = await dbWork(tester, () => f.external("PAYPOINT"));
    await change(
        tester,
        linkExternal(
            f.db, x.externalTransactionPk, const CashcavalEntryRef(transactionPk: "zip")));
    expect(iconIn("Card"), findsOneWidget);
    expect(iconIn("Cash"), findsNothing);
    expect(tester.getSemantics(icon).label, contains("Linked to a bank transaction"));
    await change(tester, unlinkExternal(f.db, x.externalTransactionPk));
    expect(icon, findsNothing);
  });

  testWidgets("a composite shows the link on its header, not on its items", (tester) async {
    MatchingFixture f = opened = await openReviewFixture(tester);
    appStateSettings["showAccountLabelTagInTransactionEntry"] = true;
    late List<Transaction> items;
    late String compositePk;
    late TransactionCategory food;
    await dbWork(tester, () async {
      await f.cashcaval("p1", "Pizza", -30, daysAgo(2));
      await f.cashcaval("p2", "Drinks", -60, daysAgo(2));
      compositePk = (await combineIntoComposite(f.db, ["p1", "p2"], name: "Pizzeria")).compositePk!;
      await f.notify([MatchingFixture.row(daysAgo(2), -90, "PAYPOINT")]);
      await linkExternal(f.db, (await f.external("PAYPOINT")).externalTransactionPk,
          CashcavalEntryRef(compositePk: compositePk));
      items = await itemsOf(f.db, compositePk);
      food = await f.db.getCategoryInstance("food");
    });
    List<TransactionWithCategory> listed = [
      for (Transaction t in items) TransactionWithCategory(category: food, transaction: t, objectiveLoan: null),
    ];
    await show(
      tester,
      Column(children: [
        CompositeHeaderRow(
          compositePk: compositePk,
          name: "Pizzeria",
          category: food,
          listedItems: listed,
          shownItems: listed,
          itemCount: 2,
          composites: const AllComposites.empty(),
          expanded: true,
          onToggle: () {},
        ),
        for (Transaction t in items) TransactionEntryTag(transaction: t),
      ]),
    );
    expect(icon, findsOneWidget);
    expect(find.descendant(of: find.byType(CompositeHeaderRow), matching: icon), findsOneWidget);
  });

  for (int layout in [0, 1, 2]) {
    for (double scale in [1.0, 1.5]) {
      testWidgets("the chips keep their height and place in layout $layout at text scale $scale",
          (tester) async {
        MatchingFixture f = opened = await openReviewFixture(tester);
        appStateSettings["showAccountLabelTagInTransactionEntry"] = true;
        late Transaction row;
        await dbWork(tester, () async {
          await f.cashcaval("zip", "ZipRide", -23.40, daysAgo(2));
          row = await stored(f, "zip");
        });
        Tag tag = Tag(
          tagPk: "t",
          name: "Trip",
          order: 0,
          archived: false,
          dateCreated: DateTime(2026),
        );
        Widget tags(Set<String> linked) => MultiProvider(
              providers: [
                Provider<LinkedEntries>.value(value: LinkedEntries(linked)),
                Provider<AllLinks>.value(value: const AllLinks.empty()),
                Provider<AllTags>.value(
                  value: AllTags(list: [tag], byTransactionPk: {
                    "zip": [tag],
                  }),
                ),
              ],
              child: TransactionEntryTag(
                transaction: row,
                receiptChip: "Receipt",
                layoutTypeOverride: layout,
              ),
            );
        await show(
          tester,
          Column(children: [
            KeyedSubtree(key: const ValueKey("plain"), child: tags({})),
            KeyedSubtree(key: const ValueKey("linked"), child: tags({"t:zip"})),
          ]),
          textScale: scale,
        );
        expect(tester.takeException(), isNull);
        expect(icon, findsOneWidget);
        Finder within(String key, Finder finder) =>
            find.descendant(of: find.byKey(ValueKey(key)), matching: finder);
        Rect chip(String key) =>
            tester.getRect(within(key, find.widgetWithText(TransactionTag, "Card")));
        Rect plain = chip("plain");
        Rect linked = chip("linked");
        expect(linked.size.height, closeTo(plain.size.height, 0.001));
        expect(linked.left, plain.left);
        expect(tester.getSize(find.byKey(const ValueKey("linked"))).height,
            closeTo(tester.getSize(find.byKey(const ValueKey("plain"))).height, 0.001));
        // The link follows the name, inside the chip.
        Rect link = tester.getRect(icon);
        expect(link.left, greaterThan(tester.getRect(within("linked", find.text("Card"))).right));
        expect(link.right, lessThan(linked.right));
        expect(within("linked", find.byType(ChipLine)), findsNWidgets(layout == 2 ? 2 : 1));
      });
    }
  }

  // Returns the middle of what is drawn in some columns of an image, from its first to its last row that
  // differs from the chip's background. The image is transparent behind the chip, so letters and icon stand
  // out by their opacity.
  double drawnMiddle(ByteData pixels, int width, int height, int from, int to) {
    int opacity(int x, int y) => pixels.getUint8((y * width + x) * 4 + 3);
    List<int> rows = [
      for (int y = 0; y < height; y++)
        if ([for (int x = from; x < to; x++) opacity(x, y)].any((value) => value > 0x80)) y,
    ];
    return (rows.first + rows.last + 1) / 2;
  }

  for (String font in ["NunitoSans", "Inter", "Mulish"]) {
    testWidgets("the link is between the middle of the capitals and of the lowercase letters in $font",
        (tester) async {
      MatchingFixture f = opened = await openReviewFixture(tester);
      if (font != "NunitoSans") appStateSettings["font"] = font;
      TransactionWallet wallet = await dbWork(tester, () => f.db.getWalletInstance("card"));
      Finder chip = find.byKey(const ValueKey("chip"));
      // Draws the chip of an account called `name` and returns the middle of the name and of the link.
      Future<(double, double)> middles(String name, double scale) async {
        await tester.pumpWidget(Container());
        await show(
          tester,
          Provider<LinkedEntries>.value(
            value: const LinkedEntries({"t:zip"}),
            child: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: const ValueKey("chip"),
                child: AccountTag(
                  account: wallet,
                  name: name,
                  entry: const CashcavalEntryRef(transactionPk: "zip"),
                ),
              ),
            ),
          ),
          textScale: scale,
        );
        const double ratio = 10;
        double left = tester.getRect(chip).left;
        (ByteData, int, int) image = await dbWork(tester, () async {
          var drawn = await tester.renderObject<RenderRepaintBoundary>(chip).toImage(pixelRatio: ratio);
          return ((await drawn.toByteData())!, drawn.width, drawn.height);
        });
        double middle(Finder finder) {
          Rect rect = tester.getRect(finder);
          return drawnMiddle(image.$1, image.$2, image.$3, ((rect.left - left) * ratio).ceil(),
                  ((rect.right - left) * ratio).floor()) /
              ratio;
        }

        return (middle(find.text(name)), middle(icon));
      }

      for (double scale in [1.0, 1.3, 1.5]) {
        var (double lowercase, double link) = await middles("xxzxx", scale);
        var (double capitals, double sameLink) = await middles("HHEHH", scale);
        expect(sameLink, link);
        expect(link, closeTo((lowercase + capitals) / 2, 0.35), reason: "$font at text scale $scale");
      }
    });
  }

  testWidgets("a long account name makes room for the link", (tester) async {
    MatchingFixture f = opened = await openReviewFixture(tester);
    TransactionWallet wallet = await dbWork(tester, () => f.db.getWalletInstance("card"));
    await show(
      tester,
      Provider<LinkedEntries>.value(
        value: const LinkedEntries({"t:zip"}),
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 90,
            child: ChipLine(chips: [
              AccountTag(
                account: wallet,
                name: "Northbank current account",
                entry: const CashcavalEntryRef(transactionPk: "zip"),
              ),
            ]),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(tester.getRect(icon).right, lessThan(tester.getRect(find.byType(ChipLine)).right));
  });
}
