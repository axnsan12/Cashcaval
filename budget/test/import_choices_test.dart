import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';

// What the user leaves out of an import (EA-08, EA-19) stays as it is in the account. Data is invented.
void main() {
  late MatchingFixture f;
  setUp(() async {
    f = MatchingFixture();
    await f.setUp();
  });
  tearDown(() => f.tearDown());

  DateTime day(int d) => DateTime(2026, 11, d);
  ParsedRow row(int d, double amount, String name) => MatchingFixture.row(day(d), amount, name);

  ExternalImportRequest statement(List<ParsedRow> rows, {ImportChoices choices = ImportChoices.all}) =>
      ExternalImportRequest(
        accountPk: f.accountPk,
        sourcePk: f.statements.externalSourcePk,
        rows: rows,
        periodStart: day(1),
        periodEnd: day(30),
        complete: true,
        choices: choices,
      );

  Future<Map<String, double>> stored() async => {
        for (ExternalTransaction t in await f.db.select(f.db.externalTransactions).get())
          t.counterparty!: t.amount!,
      };

  test("a row that is left out is not added, and the others are", () async {
    List<ParsedRow> rows = [row(3, -23.4, "Zipride"), row(4, -12.5, "Card Fee"), row(5, -10, "Booknook")];
    ImportChoices choices = const ImportChoices(leftOut: {1});
    ImportEffect effect = await ExternalImporter(f.db).tryOut(statement(rows, choices: choices));
    expect(effect.count(ImportChange.added), 2);
    expect([for (ImportedTransaction t in effect.rows) t.leftOut], [false, true, false]);

    await ExternalImporter(f.db).apply(statement(rows, choices: choices));
    expect(await stored(), {"Zipride": -23.4, "Booknook": -10.0});
    expect((await f.db.select(f.db.externalImports).getSingle()).rowCount, 2);

    // It comes back with the next import, and is offered again.
    effect = await ExternalImporter(f.db).tryOut(statement(rows));
    expect([effect.count(ImportChange.added), effect.count(ImportChange.matched)], [1, 2]);
  });

  test("a stored transaction that is kept is neither deleted nor changed", () async {
    await ExternalImporter(f.db).apply(statement([row(3, -23.4, "Zipride"), row(4, -12.5, "Card Fee")]));
    List<ParsedRow> corrected = [row(3, -23.4, "Zipride"), row(6, -7, "Kiosk")];
    ImportEffect effect = await ExternalImporter(f.db).tryOut(statement(corrected));
    ImportedTransaction gone = effect.others.single;
    expect([gone.change, gone.before!.counterparty], [ImportChange.deleted, "Card Fee"]);

    ImportChoices keep = ImportChoices(kept: {gone.before!.externalTransactionPk});
    effect = await ExternalImporter(f.db).tryOut(statement(corrected, choices: keep));
    expect(effect.others, isEmpty);
    await ExternalImporter(f.db).apply(statement(corrected, choices: keep));
    expect(await stored(), {"Zipride": -23.4, "Card Fee": -12.5, "Kiosk": -7.0});

    // The same statement asks again, and one for the next month leaves it alone.
    effect = await ExternalImporter(f.db).tryOut(statement(corrected));
    expect(effect.others.single.before!.counterparty, "Card Fee");
    effect = await ExternalImporter(f.db).tryOut(ExternalImportRequest(
      accountPk: f.accountPk,
      sourcePk: f.statements.externalSourcePk,
      rows: [MatchingFixture.row(DateTime(2026, 12, 4), -5, "Bakery")],
      periodStart: DateTime(2026, 12, 1),
      periodEnd: DateTime(2026, 12, 31),
      complete: true,
    ));
    expect(effect.others, isEmpty);
  });

  test("a row that would change a payment leaves it alone when it is left out", () async {
    await f.notify([MatchingFixture.row(day(12), -61.18, "Booknook Lisboa", status: ExternalRowStatus.pending)]);
    List<ParsedRow> rows = [row(12, -61.18, "Booknook Lisboa")];
    ImportEffect effect = await ExternalImporter(f.db).tryOut(statement(rows));
    ImportedTransaction merged = effect.rows.single;
    expect(merged.change, ImportChange.changed);

    await ExternalImporter(f.db).apply(statement(rows,
        choices: ImportChoices(leftOut: const {0}, kept: {merged.before!.externalTransactionPk})));
    ExternalTransaction t = await f.db.select(f.db.externalTransactions).getSingle();
    expect(t.status, ExternalRowStatus.pending);
  });

  test("the preview says which new rows Cashcaval has already", () async {
    await f.cashcaval("fuel", "Zipride", -23.4, day(3));
    ImportEffect effect = await ExternalImporter(f.db).tryOut(
      statement([row(3, -23.4, "Zipride"), row(4, -12.5, "Card Fee")]),
      linkedAfter: () => linkedAfterMatching(f.db, f.accountPk),
    );
    expect([for (ImportedTransaction t in effect.rows) t.inCashcaval], [true, false]);
    expect(effect.newInCashcaval, 1);
    expect(await f.db.select(f.db.externalMatches).get(), isEmpty);
  });
}
