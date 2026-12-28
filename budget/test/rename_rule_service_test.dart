import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/renameRules/renameRuleWidgets.dart' show RenameRuleScreenData, loadRenameRuleScreenData;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// Rename rules against the user's data (R3, R5): the merchants and past titles a rule matches,
// display names refreshed after a rule change, and renaming past transactions with Undo. Data is
// invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    for ((String, String, int) w in [("card", "Card", 0), ("cash", "Cash", 1)]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(w.$1), name: w.$2, order: w.$3, currency: Value("ron")));
    }
    for ((String, String) c in [("other", "Other"), ("transport", "Transport")]) {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value(c.$1), name: c.$2, order: 0));
    }
    account = await db.externalAccountsDao.createAccount(
      walletPk: "card",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
    ExternalSource source = await db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk, ExternalSourceKind.notification,
        label: "Notifications");
    ParsedRow row(int day, double amount, String text) => ParsedRow(
          eventDate: DateTime(2026, 11, day, 12),
          eventTimeKnown: true,
          amount: amount,
          counterparty: text,
          sourceId: "n:$day:$text",
        );
    await ExternalImporter(db).apply(ExternalImportRequest(
      accountPk: account.externalAccountPk,
      sourcePk: source.externalSourcePk,
      rows: [
        row(3, -23.4, "ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL"),
        row(10, -19.8, "ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL"),
        row(4, -84, "FRESHMART 0423 LAKESIDE"),
      ],
    ));
  });
  tearDown(() => db.close());

  Future<void> transaction(String pk, String title, {String wallet = "card"}) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: title,
            amount: -10,
            note: "",
            categoryFk: "other",
            walletFk: Value(wallet),
            dateCreated: Value(DateTime(2026, 9, 1)),
          ));

  Future<Map<String, String?>> displayNames() async => {
        for (ExternalTransaction t in await db.select(db.externalTransactions).get())
          t.counterparty!: t.displayName,
      };

  MerchantRenameRulesCompanion zipRide({String? category}) =>
      MerchantRenameRulesCompanion.insert(
        merchantRenameRulePk: const Value("r1"),
        pattern: "ZIPRIDE*",
        displayName: "ZipRide",
        categoryFk: Value(category),
        origin: RenameRuleOrigin.manual,
      );

  test('the data lists each merchant once with its rows, and past titles without items', () async {
    await transaction("t1", "Zipride*trip");
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: const Value("item"),
          name: "ZIPRIDE*TRIP",
          amount: -1,
          note: "",
          categoryFk: "other",
          compositeFk: const Value("c1"),
        ));
    RenameRuleData data = await loadRenameRuleData(db);
    expect(
      {for (RenameMerchant m in data.merchants) m.key: m.rows},
      {"ZIPRIDE *TRIP": 2, "FRESHMART 0423 LAKESIDE": 1},
    );
    expect(data.titles.map((t) => t.pk), ["t1"]);
    expect(data.walletOfAccount, {account.externalAccountPk: "card"});
  });

  test('saving a rule renames the external transactions it matches and nothing else', () async {
    expect((await displayNames())["FRESHMART 0423 LAKESIDE"], "Freshmart 0423 Lakeside");
    int written = await saveRenameRule(db, zipRide());
    expect(written, 2);
    Map<String, String?> names = await displayNames();
    expect(names["ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL"], "ZipRide");
    expect(names["FRESHMART 0423 LAKESIDE"], "Freshmart 0423 Lakeside");
    expect(
      (await db.select(db.externalTransactions).get())
          .where((t) => t.renameRuleFk == "r1"),
      hasLength(2),
    );

    // Changing the pattern so it no longer matches gives the fallback name back.
    MerchantRenameRule stored = (await db.externalAccountsDao.getRules()).single;
    await saveRenameRule(
      db,
      stored.toCompanion(false).copyWith(pattern: const Value("SCOOTERLY*")),
      previous: stored,
    );
    expect((await displayNames())["ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL"], "Zipride");

    // Deleting a rule does the same.
    await saveRenameRule(db, zipRide());
    await deleteRenameRule(db, (await db.externalAccountsDao.getRules()).single);
    expect((await displayNames())["ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL"], "Zipride");
    expect(await db.externalAccountsDao.getRules(), isEmpty);
  });

  test('a rule\'s changes, guards and past titles', () async {
    await transaction("t1", "Zipride*trip");
    await transaction("t2", "ZipRide to the airport");
    await transaction("t3", "zipride", wallet: "cash");
    RenameRuleData data = await loadRenameRuleData(db);
    RenameRule rule = RenameRule(
      pk: "new",
      pattern: "ZIPRIDE*",
      displayName: "ZipRide",
      dateCreated: DateTime(2026, 12, 1),
    );
    expect(data.rowCount(rule), 2);
    List<RenameMerchantChange> changes = data.changes(rule);
    expect(changes.single.now, "Zipride");
    expect(changes.single.willBe, "ZipRide");
    expect(changes.single.renamedByRule, isTrue);
    expect(data.check("ZI*").tooShort, isTrue);
    expect(data.check("ZIPRIDE*").matchedKeys, ["ZIPRIDE *TRIP"]);
    // "zipride" is the fallback name, and "Zipride*trip" still looks like merchant text.
    expect(data.pastTitles(rule).map((t) => t.pk).toSet(), {"t1", "t3"});
    // A rule limited to the card's external account sees only the card's transactions.
    RenameRule cardOnly = RenameRule(
      pk: "new",
      pattern: "ZIPRIDE*",
      displayName: "ZipRide",
      externalAccountFk: account.externalAccountPk,
      dateCreated: DateTime(2026, 12, 1),
    );
    expect(data.pastTitles(cardOnly).map((t) => t.pk), ["t1"]);
  });

  test('the words of a pattern come from its examples, then from the merchants it matches', () async {
    RenameRuleData data = await loadRenameRuleData(db);
    List<RenameMerchant> matched = [
      for (RenameMerchant m in data.merchants)
        if (m.key.startsWith("FRESHMART")) m,
    ];
    expect(
      data.wordKeys(["ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL", "Café Luna 0911", "*"], matched),
      ["ZIPRIDE *TRIP", "CAFE LUNA", "FRESHMART 0423 LAKESIDE"],
    );
  });

  test('a rename edits the active rule of the same pattern that names the account\'s rows', () async {
    MerchantRenameRule? found(List<MerchantRenameRule> rows, [String pattern = "ZIPRIDE*"]) =>
        activeRuleWithPattern(rows, pattern, account.externalAccountPk);
    Future<List<MerchantRenameRule>> add(
      String pk, {
      String? accountPk,
      bool enabled = true,
      int appliesTo = renameRuleAppliesToExternalRows | renameRuleAppliesToCsvImport,
    }) async {
      await saveRenameRule(
        db,
        zipRide().copyWith(
          merchantRenameRulePk: Value(pk),
          externalAccountFk: Value(accountPk),
          enabled: Value(enabled),
          appliesTo: Value(appliesTo),
        ),
      );
      return db.externalAccountsDao.getRules();
    }

    await add("off", enabled: false);
    await add("csv", appliesTo: renameRuleAppliesToCsvImport);
    expect(found(await add("other", accountPk: "another-account")), isNull);
    List<MerchantRenameRule> rows = await add("global");
    expect(found(rows)?.merchantRenameRulePk, "global");
    expect(found(rows, "ZIP*"), isNull);
    // A rule for this account wins over one for every account.
    rows = await add("limited", accountPk: account.externalAccountPk);
    expect(found(rows)?.merchantRenameRulePk, "limited");
  });

  test('renaming past transactions changes only the ticked ones, and Undo restores them', () async {
    await transaction("t1", "Zipride*trip");
    await transaction("t2", "Zipride*trip");
    RenameRule withCategory = RenameRule(
      pk: "r1",
      pattern: "ZIPRIDE*",
      displayName: "ZipRide",
      categoryFk: "transport",
      dateCreated: DateTime(2026, 12, 1),
    );
    PastRename renamed = await renamePastTransactions(db, withCategory, ["t1"]);
    expect(renamed.count, 1);
    Map<String, Transaction> byPk = {
      for (Transaction t in await db.select(db.transactions).get()) t.transactionPk: t,
    };
    expect([byPk["t1"]!.name, byPk["t1"]!.categoryFk], ["ZipRide", "transport"]);
    expect([byPk["t2"]!.name, byPk["t2"]!.categoryFk], ["Zipride*trip", "other"]);

    await undoPastRename(db, renamed);
    Transaction restored = (await db.select(db.transactions).get())
        .firstWhere((t) => t.transactionPk == "t1");
    expect([restored.name, restored.categoryFk], ["Zipride*trip", "other"]);

    // A rule without a category leaves the category alone.
    RenameRule nameOnly = RenameRule(
      pk: "r2",
      pattern: "ZIPRIDE*",
      displayName: "ZipRide",
      dateCreated: DateTime(2026, 12, 1),
    );
    await renamePastTransactions(db, nameOnly, ["t2"]);
    Transaction t2 = (await db.select(db.transactions).get())
        .firstWhere((t) => t.transactionPk == "t2");
    expect([t2.name, t2.categoryFk], ["ZipRide", "other"]);
  });

  test('picking a conflict winner raises its priority and renames where both match', () async {
    ParsedRow express = ParsedRow(
      eventDate: DateTime(2026, 11, 20, 9),
      eventTimeKnown: true,
      amount: -54,
      counterparty: "FRESHMART EXPRESS 0412",
      sourceId: "n:express",
    );
    ExternalSource source = (await db.externalAccountsDao.getSources(account.externalAccountPk)).single;
    await ExternalImporter(db).apply(ExternalImportRequest(
      accountPk: account.externalAccountPk,
      sourcePk: source.externalSourcePk,
      rows: [express],
    ));
    await saveRenameRule(db, MerchantRenameRulesCompanion.insert(
      merchantRenameRulePk: const Value("fresh"),
      pattern: "FRESHMART*",
      displayName: "FreshMart",
      origin: RenameRuleOrigin.manual,
    ));
    await saveRenameRule(db, MerchantRenameRulesCompanion.insert(
      merchantRenameRulePk: const Value("express"),
      pattern: "*EXPRESS*",
      displayName: "Express Fuel",
      origin: RenameRuleOrigin.manual,
    ));
    RenameRuleData data = await loadRenameRuleData(db);
    RenameRuleConflict conflict = data.allConflicts().single;
    expect(conflict.winner.pk, "fresh");
    expect((await displayNames())["FRESHMART EXPRESS 0412"], "FreshMart");

    await pickConflictWinner(db, conflict, conflict.loser);
    expect(
      (await db.externalAccountsDao.getRules())
          .firstWhere((r) => r.merchantRenameRulePk == "express")
          .priority,
      1,
    );
    expect((await displayNames())["FRESHMART EXPRESS 0412"], "Express Fuel");
    expect((await displayNames())["FRESHMART 0423 LAKESIDE"], "FreshMart");
    expect((await loadRenameRuleData(db)).allConflicts().single.winner.pk, "express");
  });
  test('the screens load from another isolate what they load in place', () async {
    await transaction("t1", "ZIPRIDE *TRIP");
    await db.into(db.merchantRenameRules).insert(zipRide(category: "transport"));
    await db.into(db.merchantRenameRules).insert(MerchantRenameRulesCompanion.insert(
      merchantRenameRulePk: const Value("trip"),
      pattern: "*TRIP*",
      displayName: "Trip",
      origin: RenameRuleOrigin.manual,
    ));
    Directory folder = Directory.systemTemp.createTempSync("rename-rules");
    addTearDown(() => folder.deleteSync(recursive: true));
    File file = File("${folder.path}/db.sqlite");
    await db.customStatement("VACUUM INTO ?", [file.path]);
    FinanceDatabase opened = FinanceDatabase(NativeDatabase.createInBackground(file, readPool: 1));
    global.database = opened;
    List<Object> of(RenameRuleScreenData screen) => [
          screen.rows.keys.toList(),
          screen.categories.keys.toList(),
          [for (PastTitle t in screen.data.titles) t.pk],
          {for (RenameMerchant m in screen.data.merchants) m.key: m.rows},
          [for (RenameRuleConflict c in screen.conflicts) (c.winner.pk, c.loser.pk)],
        ];
    try {
      expect(await canReadInBackground(opened), true);
      List<Object> loaded = of(await loadRenameRuleScreenData(opened));
      expect(loaded, of(await loadRenameRuleScreenData(db)));
      expect(loaded.last, hasLength(1));
      expect(await loadHistorySuggestions(opened), isEmpty);
    } finally {
      await opened.close();
    }
  });
}
