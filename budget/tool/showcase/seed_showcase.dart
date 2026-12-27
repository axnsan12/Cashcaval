import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/balanceTransfer.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test/helpers/widget_harness.dart';

// Writes the showcase databases from the files of showcase/dataset.py and showcase/documents.py: showcase.sqlite,
// unlinked.sqlite, which knows nothing of the bank yet, itemized.sqlite, with a receipt on the last day, typed.sqlite, whose last transactions differ a little from the
// bank's, and review.sqlite, which has the statement with those differences too. It runs as a test, because the app's
// code needs Flutter's bindings:
//
//     SHOWCASE_DIR=<folder with dataset.json> flutter test tool/showcase/seed_showcase.dart
//
// The rows go through the app's own functions wherever one exists, so a new schema version changes nothing
// here unless a function that is called does.

typedef Json = Map<String, dynamic>;

String colour(Object? hex) => "0xff$hex";

class Seed {
  Seed(this.db, this.data, this.folder);
  final FinanceDatabase db;
  final Json data;
  final String folder;

  List<Json> list(String key) => (data[key] as List).cast<Json>();
  late final DateTime today = DateTime.parse(data["date"]);
  late final DateTime start = DateTime.parse(data["start"]);

  // `typed` makes some transactions differ from this month's statement, and `imported` imports that statement too.
  // `itemized` adds a supermarket receipt with its items.
  Future<void> run({
    required bool linked,
    required bool typed,
    required bool imported,
    required bool itemized,
  }) async {
    if (typed) typeByHand();
    if (itemized) addReceipt();
    await db.transaction(() async {
      await accountsAndCategories();
      await labels();
      await rates();
      await goalsAndBudgets();
      for (Json row in list("transactions")) {
        await transaction(row);
      }
      for (Json row in list("transfers")) {
        await transfer(row);
      }
      for (Json row in list("composites")) {
        await composite(row);
      }
      await titles();
    });
    if (linked) await bank(thisMonth: imported);
    if (imported) await readings();
  }

  // The receipt that documents.py draws, by category.
  void addReceipt() {
    data["composites"] = [
      ...list("composites"),
      {
        "key": "crossroads-receipt",
        "when": DateTime(today.year, today.month, today.day, 10, 47).toIso8601String(),
        "name": "Crossroads",
        "total": -31.72,
        "category": "groceries",
        "tags": [],
        "people": [],
        "account": "attract",
        "items": [
          {"name": "Food and drinks", "amount": -20.13, "category": "groceries"},
          {"name": "Cat food", "amount": -8.66, "category": "cat"},
          {"name": "Shower gel", "amount": -2.93, "category": "shopping"},
        ],
      },
    ];
  }

  // Changes some of this month's transactions the way a person enters them: a rounded amount, a name of their own a
  // day later, the wrong account, and a bill that is still unpaid.
  void typeByHand() {
    List<Json> rows = list("transactions");
    String month = data["date"].toString().substring(0, 7);
    Json thisMonth(String name) =>
        rows.lastWhere((t) => t["name"] == name && (t["when"] as String).startsWith(month));
    Json groceries = thisMonth("Crossroads");
    groceries["amount"] = (groceries["amount"] as num).roundToDouble();
    Json flowers = thisMonth("Petal Pushers");
    flowers["name"] = "Flowers";
    flowers["when"] = DateTime.parse(flowers["when"]).add(const Duration(days: 1)).toIso8601String();
    thisMonth("Unter")["account"] = "cash";
    Json bill = thisMonth("Fibre Optimist");
    bill["paid"] = false;
    rows.removeWhere((t) => t["name"] == bill["name"] && (t["when"] as String).compareTo(bill["when"]) > 0);
    data["transactions"] = rows;
  }

  // Balances that the user read in the bank's app on some evenings.
  Future<void> readings() async {
    ExternalAccount external = (await db.select(db.externalAccounts).get()).single;
    Json bank = data["bank"];
    for (int days in [9, 5, 1]) {
      DateTime evening = DateTime(today.year, today.month, today.day - days, 21, 30);
      double balance = (bank["opening"] as num).toDouble();
      for (Json row in (bank["rows"] as List).cast<Json>()) {
        if (!DateTime.parse(row["when"]).isAfter(evening)) balance += (row["amount"] as num).toDouble();
      }
      await db.externalAccountsDao.saveReading(
        accountPk: external.externalAccountPk,
        amount: double.parse(balance.toStringAsFixed(2)),
        referenceDate: evening,
      );
    }
  }

  Future<void> accountsAndCategories() async {
    int order = 0;
    for (Json c in list("categories")) {
      await db.into(db.categories).insert(
        CategoriesCompanion.insert(
          categoryPk: Value(c["key"]),
          name: c["name"],
          order: order++,
          iconName: Value(c["icon"]),
          colour: Value(colour(c["colour"])),
          income: Value(c["income"]),
          dateCreated: Value(start),
        ),
      );
    }
    order = 0;
    for (Json a in list("accounts")) {
      await db.into(db.wallets).insert(
        WalletsCompanion.insert(
          walletPk: Value(a["key"]),
          name: a["name"],
          order: order++,
          currency: Value(a["currency"]),
          iconName: Value(a["icon"]),
          colour: Value(colour(a["colour"])),
          dateCreated: Value(start),
          homePageWidgetDisplay: const Value(
            [HomePageWidgetDisplay.WalletSwitcher, HomePageWidgetDisplay.WalletList],
          ),
        ),
      );
      double? opening = (a["opening"] as num?)?.toDouble();
      if (opening == null) continue;
      await db.into(db.transactions).insert(
        TransactionsCompanion.insert(
          transactionPk: Value("opening-${a["key"]}"),
          name: "Starting balance",
          amount: opening,
          note: "",
          categoryFk: "0",
          walletFk: Value(a["key"]),
          dateCreated: Value(start),
          income: Value(opening > 0),
          paid: const Value(true),
        ),
      );
    }
  }

  Future<void> labels() async {
    int order = 0;
    for (Json t in list("tags")) {
      await db.into(db.tags).insert(
        TagsCompanion.insert(
          tagPk: Value(t["key"]),
          name: t["name"],
          order: order++,
          colour: Value(colour(t["colour"])),
          emojiIconName: Value(t["emoji"]),
        ),
      );
    }
    order = 0;
    for (Json p in list("people")) {
      await db.into(db.people).insert(
        PeopleCompanion.insert(
          personPk: Value(p["key"]),
          name: p["name"],
          order: order++,
          colour: Value(colour(p["colour"])),
        ),
      );
    }
  }

  // Invented rates that drift a little around the one the payments in pounds use.
  Future<void> rates() async {
    double gbpPerEur = (data["gbp_per_eur"] as num).toDouble();
    int n = 0;
    for (DateTime d = start; !d.isAfter(today); d = DateTime(d.year, d.month, d.day + 1)) {
      double eur = 0.86 + 0.012 * sin(n / 40);
      double gbp = eur * gbpPerEur * (1 + 0.004 * sin(n / 17));
      n++;
      String day = d.toIso8601String().substring(0, 10);
      for (var (String currency, double value) in [("eur", eur), ("gbp", gbp)]) {
        await db.into(db.exchangeRates).insert(
          ExchangeRatesCompanion.insert(
            currency: currency,
            day: day,
            unitsPerUsd: value,
            source: ExchangeRateSource.snapshot,
          ),
        );
      }
    }
  }

  // What the app stores for a new budget.
  static const List<BudgetTransactionFilters> filters = [
    BudgetTransactionFilters.defaultBudgetTransactionFilters,
  ];

  Future<void> goalsAndBudgets() async {
    int order = 0;
    for (Json g in list("goals")) {
      await db.into(db.objectives).insert(
        ObjectivesCompanion.insert(
          objectivePk: Value(g["key"]),
          type: Value(g["loan"] == true ? ObjectiveType.loan : ObjectiveType.goal),
          name: g["name"],
          amount: (g["amount"] as num).toDouble(),
          order: order++,
          colour: Value(colour(g["colour"])),
          iconName: Value(g["icon"]),
          income: Value(g["income"]),
          dateCreated: Value(start),
          endDate: Value(g["end"] == null ? null : DateTime.parse(g["end"])),
          walletFk: const Value("attract"),
        ),
      );
    }
    order = 0;
    for (Json b in list("budgets")) {
      DateTime from = DateTime.parse(b["start"]);
      bool repeats = b["every"] == "monthly";
      List<String>? categories = (b["categories"] as List?)?.cast<String>();
      await db.into(db.budgets).insert(
        BudgetsCompanion.insert(
          budgetPk: Value(b["key"]),
          name: b["name"],
          amount: (b["amount"] as num).toDouble(),
          colour: Value(colour(b["colour"])),
          startDate: from,
          endDate: repeats ? from : DateTime.parse(b["end"]),
          categoryFks: Value(categories),
          periodLength: 1,
          reoccurrence: Value(repeats ? BudgetReoccurence.monthly : BudgetReoccurence.custom),
          pinned: Value(b["pinned"] ?? true),
          order: order++,
          walletFk: const Value("attract"),
          dateCreated: Value(from),
          isAbsoluteSpendingLimit: const Value(true),
          budgetTransactionFilters: const Value(filters),
        ),
      );
      for (MapEntry<String, dynamic> limit in (b["limits"] as Json).entries) {
        await db.into(db.categoryBudgetLimits).insert(
          CategoryBudgetLimitsCompanion.insert(
            categoryLimitPk: Value("${b["key"]}-${limit.key}"),
            categoryFk: limit.key,
            budgetFk: b["key"],
            amount: (limit.value as num).toDouble(),
            walletFk: const Value("attract"),
          ),
        );
      }
      for (List<dynamic> earlier in (b["earlier"] as List? ?? const []).cast<List<dynamic>>()) {
        await db.into(db.budgetSpans).insert(
          BudgetSpansCompanion.insert(
            budgetSpanPk: "${b["key"]}:${earlier[0]}",
            budgetFk: b["key"],
            untilDay: earlier[0],
            amount: (earlier[1] as num).toDouble(),
            walletFk: "attract",
            income: false,
            startDate: from,
            periodLength: 1,
            reoccurrence: const Value(BudgetReoccurence.monthly),
            categoryFks: Value(categories),
            isAbsoluteSpendingLimit: true,
            budgetTransactionFilters: const Value(filters),
            categoryLimits: const [],
          ),
        );
      }
    }
  }

  Future<void> transaction(Json row) async {
    double amount = (row["amount"] as num).toDouble();
    bool repeats = row["repeats"] != null;
    bool upcoming = row["upcoming"] == true;
    bool paid = row["paid"] ?? true;
    DateTime when = DateTime.parse(row["when"]);
    await db.into(db.transactions).insert(
      TransactionsCompanion.insert(
        transactionPk: Value(row["key"]),
        name: row["name"],
        amount: amount,
        note: row["note"],
        categoryFk: row["category"],
        walletFk: Value(row["account"]),
        dateCreated: Value(when),
        originalDateDue: Value(when),
        income: Value(amount > 0),
        paid: Value(paid),
        type: Value(repeats
            ? TransactionSpecialType.subscription
            : upcoming
                ? TransactionSpecialType.upcoming
                : null),
        reoccurrence: Value(repeats ? BudgetReoccurence.monthly : null),
        periodLength: Value(repeats ? 1 : null),
        createdAnotherFutureTransaction: Value(repeats ? paid : false),
        objectiveLoanFk: Value(row["loan"]),
        linkedTransactionFk: Value(row["links"]),
        linkType: Value(row["link_type"] == "refund" ? TransactionLinkType.refund : null),
      ),
    );
    List<dynamic>? original = row["original"];
    if (original != null) {
      Transaction saved = await db.getTransactionFromPk(row["key"]);
      await db.update(db.transactions).replace(
        withTransactionCurrency(
          saved,
          TransactionCurrency.withAmounts(
            originalAmount: (original[0] as num).toDouble(),
            originalCurrency: original[1],
            accountAmount: amount,
            source: AccountAmountSource.bankBooked,
          ),
        ),
      );
    }
    await label(row["key"], row);
  }

  Future<void> label(String transactionPk, Json row) async {
    for (String tag in (row["tags"] as List? ?? const []).cast<String>()) {
      await db.into(db.transactionToTagLinks).insert(
        TransactionToTagLinksCompanion.insert(
          transactionPk: Value(transactionPk),
          tagPk: Value(tag),
        ),
      );
    }
    for (String person in (row["people"] as List? ?? const []).cast<String>()) {
      await db.into(db.transactionToPersonLinks).insert(
        TransactionToPersonLinksCompanion.insert(
          transactionPk: Value(transactionPk),
          personPk: Value(person),
        ),
      );
    }
  }

  Future<TransactionWallet> account(String key) =>
      (db.select(db.wallets)..where((w) => w.walletPk.equals(key))).getSingle();

  Future<void> transfer(Json row) async {
    DateTime when = DateTime.parse(row["when"]);
    await saveBalanceTransfer(
      legs: buildBalanceTransferLegs(amount: (row["amount"] as num).toDouble(), rate: 1),
      source: await account(row["source"]),
      destination: await account(row["target"]),
      dateTime: when,
      note: "",
      sourceTitle: row["title"],
      destinationTitle: row["title"],
    );
    if (row["goal"] == null) return;
    await (db.update(db.transactions)..where(
          (t) =>
              t.walletFk.equals(row["target"]) &
              t.name.equals(row["title"]) &
              t.dateCreated.isBetweenValues(when, when.add(const Duration(minutes: 1))),
        ))
        .write(TransactionsCompanion(objectiveFk: Value(row["goal"])));
  }

  Future<void> composite(Json row) async {
    List<String> tags = (row["tags"] as List).cast<String>();
    await saveComposite(
      db,
      CompositeDraft(
        name: row["name"],
        note: row["note"] ?? "",
        walletPk: row["account"],
        date: DateTime.parse(row["when"]),
        total: (row["total"] as num).toDouble(),
        categoryPk: row["category"],
        items: [
          for (Json item in (row["items"] as List).cast<Json>())
            CompositeItemDraft(
              name: item["name"],
              amount: (item["amount"] as num).toDouble(),
              kind: item["transfer"] == null
                  ? CompositeItemKind.expense
                  : CompositeItemKind.transfer,
              categoryPk: item["category"],
              transferWalletPk: item["transfer"],
              tagPks: tags,
              personPks: (item["people"] as List? ?? row["people"] as List).cast<String>(),
            ),
        ],
      ),
    );
  }

  // The titles that suggest a category while the user types.
  Future<void> titles() async {
    Map<String, String> categoryOf = {
      for (Json t in list("transactions"))
        if (t["category"] != "0") t["name"]: t["category"],
    };
    int order = 0;
    for (MapEntry<String, String> title in categoryOf.entries) {
      await db.into(db.associatedTitles).insert(
        AssociatedTitlesCompanion.insert(
          categoryFk: title.value,
          title: title.key,
          order: order++,
          isExactMatch: const Value(true),
        ),
      );
    }
  }

  // Links the bank's account and imports its statements of the last whole months, the way the app does.
  Future<void> bank({required bool thisMonth}) async {
    List<Json> statements = (jsonDecode(File("$folder/statements/index.json").readAsStringSync()) as List)
        .cast<Json>();
    String month = data["date"].toString().substring(0, 7);
    List<Json> past = [
      for (Json s in statements)
        if ((s["month"] as String).compareTo(month) < (thisMonth ? 1 : 0)) s,
    ];
    past = past.sublist(max(0, past.length - (thisMonth ? 4 : 3)));
    ExternalAccount external = await db.externalAccountsDao.createAccount(
      walletPk: "attract",
      currency: "eur",
      name: "Attract",
      kind: ExternalAccountKind.bankAccount,
      institution: "Attract",
      matchFrom: DateTime.parse(past.first["start"]),
    );
    await db.externalAccountsDao.updateAccount(
      external.copyWith(iban: Value(data["iban"]), maskedNumber: const Value("•• 4821")),
    );
    external = (await db.externalAccountsDao.getAccount(external.externalAccountPk))!;
    await rules();
    ExternalSource source = await db.externalAccountsDao.sourceOfKind(
      external.externalAccountPk,
      ExternalSourceKind.statement,
      label: "Statements",
      config: {"keepFiles": "none"},
    );
    for (Json s in past) {
      String name = "attract-${s["month"]}.csv";
      StatementFile file = StatementFile(
        name: name,
        bytes: File("$folder/statements/$name").readAsBytesSync(),
      );
      StatementSetup setup = await setupStatement(db, source, readStatementTables(file));
      StatementPreview preview = await previewStatement(
        db,
        account: external,
        source: source,
        file: file,
        setup: setup,
      );
      expect(preview.hasRows, isTrue, reason: name);
      await importStatement(
        db,
        account: external,
        source: source,
        file: file,
        setup: setup,
        preview: preview,
        saveTemplate: true,
        totalsAccepted: true,
      );
    }
    await runMatchingForAccount(db, external.externalAccountPk);
    Map<String, int> kinds = {};
    for (ExternalMatch match in await db.select(db.externalMatches).get()) {
      kinds[match.kind.name] = (kinds[match.kind.name] ?? 0) + 1;
    }
    print("bank rows by match: $kinds");
  }

  // Names for the bank's texts.
  Future<void> rules() async {
    Map<String, Json> byText = {};
    for (Json row in ((data["bank"] as Json)["rows"] as List).cast<Json>()) {
      byText.putIfAbsent(row["text"], () => row);
    }
    Map<String, String> categoryOf = {
      for (Json t in list("transactions")) t["name"]: t["category"],
    };
    for (Json row in byText.values) {
      await db.externalAccountsDao.saveRule(
        MerchantRenameRulesCompanion.insert(
          // Leaves out store numbers, which change from one branch to the next.
          pattern: "${(row["text"] as String).replaceAll(RegExp(r"[ *]+[0-9A-Z]*\d+[0-9A-Z]*$"), "")}*",
          displayName: row["name"],
          categoryFk: Value(categoryOf[row["name"]] == "0" ? null : categoryOf[row["name"]]),
          origin: RenameRuleOrigin.manual,
        ),
      );
    }
  }
}

Future<void> write(String folder, String name, {
  required bool linked,
  bool typed = false,
  bool imported = false,
  bool itemized = false,
}) async {
  File file = File("$folder/$name");
  if (file.existsSync()) file.deleteSync();
  FinanceDatabase db = FinanceDatabase(NativeDatabase(file, setup: registerSearchFunctions));
  global.database = db;
  Json data = jsonDecode(File("$folder/dataset.json").readAsStringSync());
  await Seed(db, data, folder).run(linked: linked, typed: typed, imported: imported, itemized: itemized);
  await db.customStatement("PRAGMA wal_checkpoint(TRUNCATE)");
  await db.close();
  print("${file.path}: ${file.lengthSync() ~/ 1024} KB");
}

void main() {
  test("seed the showcase databases", () async {
    String folder = Platform.environment["SHOWCASE_DIR"]!;
    TestWidgetsFlutterBinding.ensureInitialized();
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await initializeDateFormatting("en");
    await loadTestSettings({
      "selectedWalletPk": "attract",
      "cachedCurrencyExchange": {"usd": 1.0, "eur": 0.86, "gbp": 0.7482},
    });
    await write(folder, "showcase.sqlite", linked: true);
    await write(folder, "unlinked.sqlite", linked: false);
    await write(folder, "itemized.sqlite", linked: true, itemized: true);
    await write(folder, "typed.sqlite", linked: true, typed: true);
    await write(folder, "review.sqlite", linked: true, typed: true, imported: true);
  });
}
