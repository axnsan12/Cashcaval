import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/linkHighlighter.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/linked_edits_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/widget_harness.dart';

// What a fee or a refund that waits for the save of its main transaction does when a tag or a person in its notes is
// renamed or deleted meanwhile (docs/features/repeating-receipts-and-fees.md §4.10). Data is invented.
enum _Later { nothing, renamed, deleted }

enum _Then { saved, openedAndLeft, openedAndEdited }

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpLinkedEdits();

  // The field of the note that the open page or sheet edits.
  Finder note() => find.byWidgetPredicate((widget) => widget is EditableText && widget.controller is LinkHighlighter).last;

  // The row of the only thing that is linked, on the card.
  Finder linkedRow() => find.byWidgetPredicate(
      (widget) => switch (widget.key) { ValueKey<String>(:String value) => value.startsWith("refund-row-"), _ => false }).first;

  Future<void> write(WidgetTester tester, String text) async {
    await tester.ensureVisible(note());
    await tester.enterText(note(), text);
    await settle(tester);
  }

  // Adds a fee or an itemized refund to a bill, with the label "work" and a new one in its notes, up to its Done button.
  Future<FinanceDatabase> enterLinked(WidgetTester tester, LabelKind kind, {required bool itemized}) async {
    String sigil = labelSpecOf(kind).sigil;
    late String bill;
    FinanceDatabase db = await openPage(tester, (context, db) => openCompositeEditor(context, bill), seed: (db) async {
      bill = await addBill(db,
          repeats: false, date: DateTime.now(), items: [billItem("Plan", -45, "phone"), billItem("TV", -20, "tv")]);
      await saveLabel(db, kind, labelSpecOf(kind).store.draft("work", pk: "work"));
    });
    if (itemized) {
      await tap(tester, find.byIcon(Icons.more_vert_rounded));
      await tap(tester, find.text("Refund Items"));
      for (Transaction t in await dbRun(tester, () => itemsOf(db, bill))) {
        await tap(tester, key("link-candidate-" + t.transactionPk));
      }
      await tap(tester, key("refund-items-confirm"));
      await tap(tester, find.text("Plan"));
      await write(tester, "Own ${sigil}work");
      await tap(tester, find.descendant(of: find.byType(CompositeItemSheet), matching: find.text("Done")));
    } else {
      await tap(tester, find.text("More Options"));
      await tap(tester, key("linked-add-fee"));
      await enterAmount(tester, button("Enter Amount"), "2");
    }
    await write(tester, "Card ${sigil}work ${sigil}trip");
    return db;
  }

  void check(LabelKind kind, {required bool itemized, required _Later later, required _Then then}) {
    String sigil = labelSpecOf(kind).sigil;
    testWidgets(
        '${itemized ? "an itemized refund" : "a fee"} with a ${kind.name} waits: ${later.name}, then ${then.name}',
        (tester) async {
      FinanceDatabase db = await enterLinked(tester, kind, itemized: itemized);
      await tap(tester, button("Done"));

      Future<List<Label>> stored() => dbRun(tester, labelSpecOf(kind).store.getAll);
      Label work = (await stored()).single;
      await dbRun(tester, () async => switch (later) {
        _Later.nothing => null,
        _Later.renamed => updateLabel(db, kind, work, const LabelChanges(name: "office")),
        _Later.deleted => deleteLabel(db, kind, work),
      });
      await settle(tester);

      String word = sigil + (later == _Later.renamed ? "office" : "work");
      String text = "Card $word ${sigil}trip";
      if (then != _Then.saved) {
        await tap(tester, linkedRow());
        expect(find.byType(AddTransactionPage, skipOffstage: false), findsNWidgets(2));
        expect(tester.widget<EditableText>(note()).controller.text, text);
        if (then == _Then.openedAndEdited) {
          await write(tester, text += " again");
          await tap(tester, button("Done"));
        } else {
          await tester.binding.handlePopRoute();
          await settle(tester);
          expect(find.text("Discard"), findsNothing);
        }
        expect(find.byType(AddTransactionPage, skipOffstage: false), findsOneWidget);
      }
      await tap(tester, button("Save Changes"));

      List<Transaction> linked = (await rows(tester, db)).where(isLinked).toList();
      expect(linked, hasLength(itemized ? 2 : 1));
      Set<String> off = {if (later == _Later.deleted) "${sigil}work"};
      if (itemized) {
        CompositeDraft saved = (await dbRun(tester, () => loadCompositeDraft(db, linked.first.compositeFk!)))!;
        expect(saved.note, text);
        expect(saved.offWords, off);
        expect({for (CompositeItemDraft item in saved.items) (item.note, item.offWords.join())},
            {("Own $word", off.join()), ("", "")});
      } else {
        expect(linked.single.note, text);
        expect(await dbRun(tester, () => offWordsOfRow(db, linked.single.transactionPk)), off);
      }
      Map<String, String> names = {for (Label label in await stored()) label.pk: label.name};
      expect(names.values, unorderedEquals(["trip", if (later != _Later.deleted) word.substring(1)]));
      Map<String, List<String>> links = await dbRun(
          tester, () => labelSpecOf(kind).store.pksOfTransactions([for (Transaction t in linked) t.transactionPk]));
      for (Transaction t in linked) {
        expect(links[t.transactionPk]!.map((pk) => names[pk]), unorderedEquals(names.values));
      }
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  }

  for (bool itemized in [false, true]) {
    for (_Later later in _Later.values) {
      for (_Then then in _Then.values) {
        check(LabelKind.tag, itemized: itemized, later: later, then: then);
      }
    }
    check(LabelKind.person, itemized: itemized, later: _Later.renamed, then: _Then.saved);
    check(LabelKind.person, itemized: itemized, later: _Later.deleted, then: _Then.openedAndEdited);
  }

  for (bool itemized in [false, true]) {
    testWidgets('a tag that is renamed while the page of ${itemized ? "a refund" : "a fee"} closes', (tester) async {
      FinanceDatabase db = await enterLinked(tester, LabelKind.tag, itemized: itemized);
      Label work = (await dbRun(tester, tagStore.getAll)).single;
      await tester.ensureVisible(button("Done"));
      await tester.tap(button("Done"));
      while (find.byType(AddTransactionPage).evaluate().length < 2) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      await dbRun(tester, () => updateLabel(db, LabelKind.tag, work, const LabelChanges(name: "office")));
      expect(find.byType(AddTransactionPage), findsNWidgets(2), reason: "the page is still on its way out");
      await settle(tester);
      await tap(tester, button("Save Changes"));
      Transaction linked = (await rows(tester, db)).firstWhere(isLinked);
      String note = itemized
          ? (await dbRun(tester, () => loadCompositeDraft(db, linked.compositeFk!)))!.note
          : linked.note;
      expect(note, "Card #office #trip");
      expect([for (Label label in await dbRun(tester, tagStore.getAll)) label.name], unorderedEquals(["office", "trip"]));
      await dismissSnackbars(tester);
    });
  }
}
