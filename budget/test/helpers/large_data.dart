import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:drift/drift.dart';

/// Fills an empty database with the invented data of somebody who has used the app for years: every kind of row
/// that a list can show, in numbers that no screen can hold.
///
/// Rows are counted back from now, so that lists of upcoming, overdue and recent rows have content.
class LargeData {
  LargeData({
    this.wallets = 35,
    this.mainCategories = 44,
    this.subCategories = 20,
    this.transactions = 6000,
    this.names = 700,
    this.titles = 900,
    this.tags = 80,
    this.people = 60,
    this.budgets = 30,
    this.objectives = 60,
    this.scheduled = 120,
    this.loans = 120,
    this.receipts = 80,
    this.deleted = 1500,
    this.externalRows = 700,
    this.renameRules = 150,
    this.itemRules = 400,
    this.imports = 60,
    this.balances = 200,
    this.pinned = 80,
  });

  final int wallets;
  final int mainCategories;
  final int subCategories;
  final int transactions;
  final int names;
  final int titles;
  final int tags;
  final int people;
  final int budgets;

  /// The number of goals, and of long-term loans.
  final int objectives;

  /// The number of transactions of each scheduled type: upcoming, subscription and repeating.
  final int scheduled;
  final int loans;
  final int receipts;
  final int deleted;

  /// The number of bank transactions of [externalAccountPk]. Four more accounts have none.
  final int externalRows;
  final int renameRules;
  final int itemRules;
  final int imports;
  final int balances;
  final int pinned;

  static const String externalAccountPk = "x0";
  static const String statementSourcePk = "s0";
  static const String busyWalletPk = "0";
  static const String busyCategoryPk = "c0";

  final DateTime now = DateTime.now();

  DateTime daysAgo(num days) => now.subtract(Duration(minutes: (days * 24 * 60).round()));

  static String currencyOf(int wallet) => const ["ron", "ron", "ron", "eur", "usd"][wallet % 5];

  static const List<String> _first = [
    "Maple",
    "Harbor",
    "Cedar",
    "Sunrise",
    "Copper",
    "Willow",
    "Granite",
    "Amber",
    "Juniper",
    "Silver",
    "Orchard",
    "Falcon",
    "Meadow",
    "Lantern",
    "Pepper",
    "Anchor",
    "Violet",
    "Summit",
    "Clover",
    "Marble",
  ];
  static const List<String> _second = [
    "Market",
    "Bakery",
    "Books",
    "Garden",
    "Garage",
    "Pharmacy",
    "Cinema",
    "Diner",
    "Outfitters",
    "Hardware",
    "Studio",
    "Grocers",
    "Cafe",
    "Travel",
    "Records",
    "Optics",
    "Florist",
    "Gym",
    "Laundry",
    "Toys",
    "Tea House",
    "Post",
    "Deli",
    "Taxi",
    "Hostel",
    "Clinic",
    "Press",
    "Tools",
    "Farm",
    "Ferry",
    "Kiosk",
    "Tailor",
    "Museum",
    "Pizza",
    "Motors",
  ];

  static String nameOf(int i) {
    int n = _first.length * _second.length;
    return _first[i % _first.length] +
        " " +
        _second[(i ~/ _first.length) % _second.length] +
        (i < n ? "" : " ${i ~/ n + 1}");
  }

  Future<void> fill(FinanceDatabase db) async {
    Random random = Random(7);
    String wallet(int i) => i.toString();
    String category(int i) => "c$i";
    int amountCents() => 100 + random.nextInt(20000);

    await db.batch((b) {
      b.insertAll(db.wallets, [
        for (int i = 0; i < wallets; i++)
          WalletsCompanion.insert(
            walletPk: Value(wallet(i)),
            name: "Account ${nameOf(i * 7)}",
            order: i,
            currency: Value(currencyOf(i)),
            dateCreated: Value(daysAgo(1500)),
          ),
      ]);
      b.insertAll(db.categories, [
        for (int i = 0; i < mainCategories + subCategories; i++)
          CategoriesCompanion.insert(
            categoryPk: Value(category(i)),
            name: "Category ${_second[i % _second.length]} $i",
            order: i,
            iconName: const Value("groceries.png"),
            income: Value(i % 9 == 8 && i < mainCategories),
            mainCategoryPk: Value(i < mainCategories ? null : category(i % 5)),
            dateCreated: Value(daysAgo(1500)),
          ),
      ]);
      b.insertAll(db.associatedTitles, [
        for (int i = 0; i < titles; i++)
          AssociatedTitlesCompanion.insert(
            associatedTitlePk: Value("title$i"),
            title: nameOf(i),
            categoryFk: category(i % mainCategories),
            order: i,
          ),
      ]);
      b.insertAll(db.tags, [
        for (int i = 0; i < tags; i++)
          TagsCompanion.insert(tagPk: Value("tag$i"), name: "tag ${nameOf(i * 3)}", order: i),
      ]);
      b.insertAll(db.people, [
        for (int i = 0; i < people; i++)
          PeopleCompanion.insert(personPk: Value("person$i"), name: "Person ${nameOf(i * 5)}", order: i),
      ]);
      b.insertAll(db.objectives, [
        for (ObjectiveType type in ObjectiveType.values)
          for (int i = 0; i < objectives; i++)
            ObjectivesCompanion.insert(
              objectivePk: Value("${type.name}$i"),
              type: Value(type),
              name: "${type.name} ${nameOf(i * 11)}",
              amount: 1000.0 + i * 50,
              order: i,
              colour: const Value("0xff3a86ff"),
              iconName: const Value("groceries.png"),
              income: Value(i.isEven),
              dateCreated: Value(daysAgo(300 + i)),
            ),
      ]);
      b.insertAll(db.budgets, [
        for (int i = 0; i < budgets; i++)
          BudgetsCompanion.insert(
            budgetPk: Value("budget$i"),
            name: "Budget ${nameOf(i * 13)}",
            amount: 500.0 + i * 100,
            colour: const Value("0xff3a86ff"),
            startDate: DateTime(now.year - 3, 1, 1),
            endDate: DateTime(now.year - 3, 2, 1),
            periodLength: 1,
            reoccurrence: const Value(BudgetReoccurence.monthly),
            categoryFks: Value(i == 0 ? null : [category(i % mainCategories), category((i + 3) % mainCategories)]),
            pinned: Value(i < 12),
            // Half of them count only the transactions that were added to them.
            addedTransactionsOnly: Value(i.isOdd),
            order: i,
            dateCreated: Value(daysAgo(900)),
          ),
      ]);
      b.insertAll(db.categoryBudgetLimits, [
        for (int i = 0; i < mainCategories; i++)
          CategoryBudgetLimitsCompanion.insert(
            categoryLimitPk: Value("limit$i"),
            categoryFk: category(i),
            budgetFk: "budget0",
            amount: 50.0 + i,
          ),
      ]);
      b.insertAll(db.compositeTransactions, [
        for (int i = 0; i < receipts; i++)
          CompositeTransactionsCompanion.insert(
            compositePk: Value("receipt$i"),
            name: "Receipt ${nameOf(i)}",
            total: const Value(-50),
            dateCreated: Value(daysAgo(i * 2 + 0.5)),
          ),
      ]);
    });

    // Every transaction that the lists of past transactions show: a third of them in the busiest account.
    double span = 1400 / transactions;
    await db.batch(
      (b) => b.insertAll(db.transactions, [
        for (int i = 0; i < transactions; i++)
          () {
            int main = i % 3 == 0 ? 0 : random.nextInt(mainCategories);
            bool income = main % 9 == 8;
            return TransactionsCompanion.insert(
              transactionPk: Value("t$i"),
              name: nameOf(random.nextInt(names)),
              amount: amountCents() / (income ? 100 : -100),
              note: i % 17 == 0 ? "paid with #tag$i" : "",
              categoryFk: category(main),
              subCategoryFk: Value(
                main < 5 && subCategories > 0 && i.isOdd
                    ? category(mainCategories + (5 - mainCategories % 5 + main) % 5)
                    : null,
              ),
              walletFk: Value(wallet(i % 3 == 0 ? 0 : i % wallets)),
              dateCreated: Value(daysAgo(i * span + 0.01)),
              income: Value(income),
              paid: const Value(true),
              // Some rows are what came back for the row before them.
              linkedTransactionFk: Value(i % 50 == 6 ? "t${i + 1}" : null),
              linkType: Value(i % 50 == 6 ? TransactionLinkType.refund : null),
              objectiveFk: Value(i % 40 == 1 ? "goal${i ~/ 40 % objectives}" : null),
              objectiveLoanFk: Value(i % 40 == 2 ? "loan${i ~/ 40 % objectives}" : null),
            );
          }(),
        for (int i = 0; i < receipts; i++)
          for (int item = 0; item < 5; item++)
            TransactionsCompanion.insert(
              transactionPk: Value("item$i-$item"),
              name: nameOf(i * 5 + item),
              amount: -10,
              note: "",
              categoryFk: category(item),
              walletFk: Value(wallet(i % wallets)),
              dateCreated: Value(daysAgo(i * 2 + 0.5)),
              paid: const Value(true),
              compositeFk: Value("receipt$i"),
              compositeOrder: Value(item),
            ),
        for (TransactionSpecialType type in [
          TransactionSpecialType.upcoming,
          TransactionSpecialType.subscription,
          TransactionSpecialType.repetitive,
        ])
          for (int i = 0; i < scheduled; i++)
            TransactionsCompanion.insert(
              transactionPk: Value("${type.name}$i"),
              name: nameOf(i),
              amount: -amountCents() / 100,
              note: "",
              categoryFk: category(i % mainCategories),
              walletFk: Value(wallet(i % wallets)),
              // One in three is overdue.
              dateCreated: Value(daysAgo(i % 3 == 0 ? i / 6 + 0.5 : -i / 3 - 0.5)),
              originalDateDue: Value(daysAgo(i % 3 == 0 ? i / 6 + 0.5 : -i / 3 - 0.5)),
              type: Value(type),
              periodLength: Value(type == TransactionSpecialType.upcoming ? null : 1),
              reoccurrence: Value(type == TransactionSpecialType.upcoming ? null : BudgetReoccurence.monthly),
              paid: const Value(false),
            ),
        for (TransactionSpecialType type in [TransactionSpecialType.credit, TransactionSpecialType.debt])
          for (int i = 0; i < loans; i++)
            TransactionsCompanion.insert(
              transactionPk: Value("${type.name}$i"),
              name: nameOf(i * 2),
              amount: type == TransactionSpecialType.debt ? 25.0 + i : -25.0 - i,
              note: "",
              categoryFk: category(i % mainCategories),
              walletFk: Value(wallet(i % wallets)),
              dateCreated: Value(daysAgo(i * 3 + 0.2)),
              income: Value(type == TransactionSpecialType.debt),
              type: Value(type),
              paid: const Value(true),
            ),
      ]),
    );
    await db.batch((b) {
      b.insertAll(db.transactionToTagLinks, [
        for (int i = 0; i < transactions; i += 5)
          TransactionToTagLinksCompanion.insert(transactionPk: Value("t$i"), tagPk: Value("tag${i ~/ 5 % tags}")),
      ]);
      b.insertAll(db.transactionToPersonLinks, [
        for (int i = 0; i < transactions; i += 11)
          TransactionToPersonLinksCompanion.insert(
            transactionPk: Value("t$i"),
            personPk: Value("person${i ~/ 11 % people}"),
          ),
      ]);
      b.insertAll(db.pinnedTransactions, [
        for (int i = 0; i < pinned; i++) PinnedTransactionsCompanion.insert(transactionPk: "t$i", order: i),
      ]);
      b.insertAll(db.deleteLogs, [
        for (int i = 0; i < deleted; i++)
          DeleteLogsCompanion.insert(
            entryPk: "gone$i",
            type: DeleteLogType.Transaction,
            dateTimeModified: Value(daysAgo(i / 4)),
          ),
      ]);
    });
    await _fillExternal(db);
  }

  Future<void> _fillExternal(FinanceDatabase db) async {
    await db.batch((b) {
      b.insertAll(db.externalAccounts, [
        for (int i = 0; i < 5; i++)
          ExternalAccountsCompanion.insert(
            externalAccountPk: Value("x$i"),
            storedName: "Bank ${nameOf(i * 9)}",
            kind: ExternalAccountKind.card,
            currency: currencyOf(i),
            walletFk: i.toString(),
            matchFrom: daysAgo(1200),
            order: i,
          ),
      ]);
      b.insertAll(db.externalSources, [
        for (int i = 0; i < 5; i++)
          ExternalSourcesCompanion.insert(
            externalSourcePk: Value("s$i"),
            externalAccountFk: "x$i",
            kind: ExternalSourceKind.statement,
            label: "Statements",
          ),
      ]);
      b.insertAll(db.externalImports, [
        for (int i = 0; i < imports; i++)
          ExternalImportsCompanion.insert(
            externalImportPk: Value("import$i"),
            externalSourceFk: statementSourcePk,
            externalAccountFk: externalAccountPk,
            periodStart: daysAgo(i * 30 + 30),
            periodEnd: daysAgo(i * 30),
            complete: true,
            status: ExternalImportStatus.applied,
            totalsCheck: ExternalTotalsCheck.passed,
            fileName: Value("statement-$i.csv"),
            rowCount: 12,
          ),
      ]);
      b.insertAll(db.merchantRenameRules, [
        for (int i = 0; i < renameRules; i++)
          MerchantRenameRulesCompanion.insert(
            merchantRenameRulePk: Value("rule$i"),
            pattern: "${nameOf(i).toUpperCase()} *",
            displayName: nameOf(i),
            categoryFk: Value("c${i % mainCategories}"),
            origin: RenameRuleOrigin.values.first,
          ),
        for (int i = 0; i < itemRules; i++)
          MerchantRenameRulesCompanion.insert(
            merchantRenameRulePk: Value("item-rule$i"),
            pattern: "${nameOf(i).toUpperCase()} ${i}G",
            displayName: nameOf(i),
            categoryFk: Value("c${i % mainCategories}"),
            origin: RenameRuleOrigin.learned,
            appliesTo: const Value(itemRenameRuleBits),
            enabled: const Value(false),
          ),
      ]);
    });
    // The bank's rows mirror the newest transactions of the busiest account. One in eight waits for review.
    List<Transaction> mirrored =
        await (db.select(db.transactions)
              ..where(
                (t) => t.walletFk.equals(busyWalletPk) & t.paid.equals(true) & t.compositeFk.isNull() & t.type.isNull(),
              )
              ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)])
              ..limit(externalRows))
            .get();
    await db.batch((b) {
      for (int i = 0; i < mirrored.length; i++) {
        Transaction t = mirrored[i];
        bool waits = i % 8 == 3;
        b.insert(
          db.externalTransactions,
          ExternalTransactionsCompanion.insert(
            externalTransactionPk: "e$i",
            externalAccountFk: externalAccountPk,
            status: ExternalRowStatus.booked,
            eventDate: t.dateCreated,
            amount: Value(waits ? t.amount - 1000 : t.amount),
            counterparty: Value(t.name.toUpperCase()),
            sourceKinds: 1 << ExternalSourceKind.statement.index,
            primaryRowFk: "r$i",
            dateCreated: t.dateCreated,
          ),
        );
        b.insert(
          db.externalSourceRows,
          ExternalSourceRowsCompanion.insert(
            externalSourceRowPk: Value("r$i"),
            externalSourceFk: statementSourcePk,
            externalAccountFk: externalAccountPk,
            externalImportFk: Value("import${i ~/ 12 % imports}"),
            sourceRef: "ref$i",
            status: ExternalRowStatus.booked,
            eventDate: t.dateCreated,
            amount: Value(waits ? t.amount - 1000 : t.amount),
            counterparty: Value(t.name.toUpperCase()),
            externalTransactionFk: Value("e$i"),
          ),
        );
        b.insert(
          db.externalMatches,
          ExternalMatchesCompanion.insert(
            externalTransactionFk: "e$i",
            externalAccountFk: externalAccountPk,
            kind: waits ? ExternalMatchKind.none : ExternalMatchKind.autoLinked,
            entryRef: Value(waits ? null : CashcavalEntryRef(transactionPk: t.transactionPk)),
          ),
        );
      }
      b.insertAll(db.externalBalances, [
        for (int i = 0; i < balances; i++)
          ExternalBalancesCompanion.insert(
            externalBalancePk: Value("balance$i"),
            externalAccountFk: externalAccountPk,
            type: ExternalBalanceType.values.last,
            amount: 1000.0 + i,
            referenceDate: daysAgo(i * 3 + 0.3),
            enteredByUser: const Value(true),
          ),
      ]);
    });
  }
}
