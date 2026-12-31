import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/unlinkSheets.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show AccountColorDot;
import 'package:budget/widgets/externalMatchCard.dart' show ReviewPairLine, reviewCashcavalTag;
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart' show TransactionTag;
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/account_text.dart';
import 'helpers/external_pages_harness.dart' show testWallet;
import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart' show loadAppFonts;

// The circle in the color of a Cashcaval account before its name.
void main() {
  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  TransactionWallet wallet = testWallet("card", "Card", 0).copyWith(colour: const Value("0xff123456"));
  Finder dots = find.byType(AccountColorDot);
  RenderParagraph paragraphOf(WidgetTester tester, Finder text) =>
      tester.renderObject(find.descendant(of: text, matching: find.byType(RichText)).first);

  for (double scale in [1.0, 1.5]) {
    testWidgets("stands before each name, level with it, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 800);
      await openStatementDatabase(tester);
      await pumpAndOpen(
        tester,
        (context) => openBottomSheet(
          context,
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AccountText(text: "Into ${accountName(wallet)}", fontSize: 14),
              const AccountText(text: "No account", fontSize: 14),
              AccountText(
                text: "In ${accountName(wallet)}, not ${accountName(wallet.copyWith(name: "Savings"))}. "
                    "Wrong account? A long text takes more than one line.",
                fontSize: 14,
              ),
              AccountText(text: accountName(wallet.copyWith(name: "Edge")), fontSize: 14),
              reviewCashcavalTag(context, wallet),
            ],
          ),
        ),
        textScale: scale,
      );
      expect(dots, findsNWidgets(5));
      expectCircles(find.byType(AccountText));
      expect(tester.widget<AccountColorDot>(dots.first).colour, "0xff123456");
      Rect line = tester.getRect(findAccountText("Into ● Card"));
      Rect plain = tester.getRect(findAccountText("No account"));
      // The circle doesn't make the line higher, and its middle is near the middle of the line.
      expect(line.height, plain.height);
      expect(tester.getRect(dots.first).center.dy, closeTo(line.center.dy, 3 * scale));
      // The circle is clearly nearer to its name than to the word before it.
      RenderParagraph into = paragraphOf(tester, findAccountText("Into ● Card"));
      double wordEnd = into.localToGlobal(Offset(
          into.getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 4)).last.right, 0)).dx;
      Rect dot = tester.getRect(dots.first);
      double after = tester.getRect(find.text("Card").first).left - dot.right;
      expect(dot.left - wordEnd, inInclusiveRange(1.5 * after, 1.8 * after));
      // Without a word before it, it starts at the edge.
      expect(tester.getRect(dots.at(3)).left, tester.getRect(findAccountText("● Edge")).left);
      expect(tester.takeException(), isNull);
    });

    testWidgets("stays on the line of the name in a narrow text, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 800);
      await openStatementDatabase(tester);
      await pumpAndOpen(
        tester,
        (context) => openBottomSheet(
          context,
          Wrap(
            children: [
              for (double width = 60; width < 130; width += 10)
                SizedBox(
                  width: width * scale,
                  child: AccountText(
                    text: "Out of ${accountName(wallet.copyWith(name: "Savings account"))}",
                    fontSize: 14,
                    maxLines: 2,
                  ),
                ),
            ],
          ),
        ),
        textScale: scale,
      );
      Finder words = find.text("Savings");
      expect(words, findsNWidgets(7));
      int wrapped = 0;
      for (int i = 0; i < 7; i++) {
        Rect dot = tester.getRect(dots.at(i));
        Rect word = tester.getRect(words.at(i));
        expect(dot.center.dy, closeTo(word.center.dy, 3 * scale));
        expect(dot.right, lessThan(word.left));
        // The rest of the name is there too, on whatever line.
        RenderParagraph text = paragraphOf(tester, find.byType(AccountText).at(i));
        Rect box = tester.getRect(find.byType(AccountText).at(i));
        // On a line of its own, the circle starts at the edge.
        if (dot.top > box.top + 14 * scale) {
          expect(dot.left, box.left);
          wrapped++;
        }
        expect(text.didExceedMaxLines, isFalse);
        // As large as beside text of the same size elsewhere, and scaled once.
        expect(dot.width, closeTo(9 * scale, 0.1));
      }
      expect(wrapped, inExclusiveRange(0, 7));
      expect(tester.takeException(), isNull);
    });

    testWidgets("the tags of a review card name the account of each entry, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 1600);
      await openStatementDatabase(tester);
      TransactionWallet long = wallet.copyWith(name: "Household account for everything shared");
      await pumpAndOpen(
        tester,
        (context) => openBottomSheet(
          context,
          Column(
            children: [
              for (TransactionWallet w in [wallet, long])
                ReviewPairLine(
                  badge: reviewCashcavalTag(context, w, isOther: w == long),
                  name: "Factura gaz",
                  date: "Dec 25",
                  amount: -139.69,
                  amountText: "−139.69 RON",
                ),
            ],
          ),
        ),
        textScale: scale,
      );
      expect(find.text("Card"), findsOneWidget);
      expect(dots, findsNWidgets(2));
      // The name of a line has room for itself at any text size.
      for (Element name in find.text("Factura gaz").evaluate()) {
        expect(tester.renderObject<RenderParagraph>(find.descendant(
              of: find.byElementPredicate((e) => e == name), matching: find.byType(RichText))).didExceedMaxLines,
            isFalse);
      }
      // A long name keeps its circle and leaves the row its room.
      expect(tester.getRect(find.byType(TransactionTag).last).width, lessThanOrEqualTo(90));
      expect(tester.getRect(dots.last).width, closeTo(7 * scale, 0.1));
      List<TransactionTag> tags = tester.widgetList<TransactionTag>(find.byType(TransactionTag)).toList();
      expect(tags.first.color, isNot(tags.last.color));
      expect(tester.takeException(), isNull);
    });

    testWidgets("the question which shadow account to keep has it, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 1200);
      var (_, ExternalAccount account) = await openStatementDatabase(tester);
      await pumpAndOpen(
        tester,
        (context) => openBottomSheet(
          context,
          KeepExternalAccountSheet(
            moved: account.copyWith(externalAccountPk: "other"),
            target: account,
            targetWallet: wallet,
          ),
        ),
        textScale: scale,
      );
      // In the subtitle, and before the name of each.
      expect(dots, findsNWidgets(3));
      expectCircles(find.byType(AccountText));
      expect(tester.takeException(), isNull);
    });
  }
}
