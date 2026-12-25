import 'dart:math';

import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show localizedMonthNames;
import 'package:budget/pages/external/bankConsentPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/renameRules/renameRulesPage.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/scan/scanScreenTree.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/loansPage.dart';
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

// Every search ignores case and diacritics, and takes what the user types literally. The names are invented.

// One word in the spellings that data holds: Romanian letters with a comma below, with a cedilla, and as a
// letter followed by a combining mark, in capitals, and without diacritics.
const Map<String, String> spellings = {
  "comma": "Operațional",
  "cedilla": "Operaţional",
  "comma mark": "Operat\u0326ional",
  "cedilla mark": "Operat\u0327ional",
  "capitals": "OPERAȚIONAL",
  "plain": "Operational",
};

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group("SearchQuery", () {
    test("finds every spelling from every spelling", () {
      for (String typed in spellings.values) {
        for (String text in spellings.values) {
          expect(SearchQuery(typed).matches("Cost $text 2026"), isTrue, reason: "$typed in $text");
        }
      }
      expect(SearchQuery("operativ").matches("Operațional"), isFalse);
    });

    test("finds ș, ş, ă, â and î in both directions", () {
      for (String typed in ["sedinta inot", "ședință înot", "şedinţă înot", "SEDINTA INOT"]) {
        expect(SearchQuery(typed).matches("Ședință înot"), isTrue, reason: typed);
        expect(SearchQuery(typed).matches("Sedinta inot"), isTrue, reason: typed);
      }
      expect(SearchQuery("mancare").matches("Mâncare"), isTrue);
    });

    test("folds a letter to several", () {
      expect(SearchQuery("strasse").matches("Hauptstraße 5"), isTrue);
      expect(SearchQuery("straße").matches("Hauptstrasse 5"), isTrue);
      expect(SearchQuery("aeble").matches("Æble"), isTrue);
    });

    test("ignores case outside the Latin letters", () {
      expect(SearchQuery("аптека").matches("АПТЕКА №1"), isTrue);
      expect(SearchQuery("ΑΘΗΝΑ").matches("Εκδρομή αθηνα"), isTrue);
    });

    test("ignores the diacritics of Vietnamese, Greek and Cyrillic in both directions", () {
      for (var (String plain, String accented) in [
        ("pho bo", "Phở bò"),
        ("tien dien", "Tiền điện"),
        ("TIEN DIEN", "TIỀN ĐIỆN"),
        ("uong nuoc", "Uống nước"),
        ("αθηνα", "Αθήνα"),
        ("ΑΘΗΝΑ", "Αθήνα"),
        ("καφες", "ΚΑΦΈΣ"),
        ("ελαιολαδο", "Ελαιόλαδο"),
        ("μαιου", "Μαΐου"),
        ("елка", "Ёлка"),
        ("чаи", "Чай"),
        ("киів", "Київ"),
        ("hauptstrasse", "HAUPTSTRAẞE"),
      ]) {
        expect(SearchQuery(plain).matches("1 $accented, 2"), isTrue, reason: "$plain in $accented");
        expect(SearchQuery(accented).matches("1 $plain, 2"), isTrue, reason: "$accented in $plain");
      }
      // The same letters, each followed by its marks.
      expect(SearchQuery("Phở").matches("Pho\u031B\u0309"), isTrue);
      expect(SearchQuery("Чай").matches("Чаи\u0306"), isTrue);
      expect(SearchQuery("pha").matches("Phở"), isFalse);
    });

    test("matches emoji, and text around them", () {
      for (String emoji in ["🚗", "❤\uFE0F", "👩\u200D🚒", "👍🏽", "🇷🇴", "1\uFE0F\u20E3"]) {
        expect(SearchQuery(emoji).matches("Mașina $emoji nouă"), isTrue, reason: emoji);
        expect(SearchQuery("$emoji noua").matches("Mașina $emoji nouă"), isTrue, reason: emoji);
      }
      expect(SearchQuery("🚕").matches("Mașina 🚗"), isFalse);
    });

    test("folds every character on the way as in the whole text", () {
      for (int rune = 0; rune < 0x20000; rune++) {
        if (rune >= 0xD800 && rune <= 0xDFFF) continue;
        String character = String.fromCharCode(rune);
        String query = "a${foldForSearch(character)}b";
        if (!SearchQuery(query).matches("a${character}b")) {
          fail("U+${rune.toRadixString(16)} in '$query'");
        }
      }
    });

    test("doesn't count the spaces around the query", () {
      expect(SearchQuery(" coffee ").matches("Coffee"), isTrue);
      expect(SearchQuery("coffee shop").matches("Coffee  shop"), isFalse);
      expect(SearchQuery("  ").isEmpty, isTrue);
      expect(SearchQuery("").matches(null), isTrue);
      expect(SearchQuery("a").matches(null), isFalse);
    });

    test("agrees with folding the whole text", () {
      const String letters = "aAtTțȚţsȘşß\u0326\u0327 -–’eéÉæαΣςήжйẞẤ茶Ⓐ🚗❤\uFE0F\u200D";
      List<String> characters = [for (int rune in letters.runes) String.fromCharCode(rune)];
      Random random = Random(7);
      String some(int longest) => [
            for (int i = random.nextInt(longest) + 1; i > 0; i--)
              characters[random.nextInt(characters.length)]
          ].join();
      int found = 0;
      for (int i = 0; i < 40000; i++) {
        String text = some(12);
        SearchQuery query = SearchQuery(some(3));
        bool expected = query.isEmpty || foldForSearch(text).contains(query.folded);
        if (expected) found++;
        expect(query.matches(text), expected, reason: "'${query.folded}' in '$text'");
      }
      expect(found, greaterThan(2000));
    });
  });

  group("searches in the database", () {
    late FinanceDatabase db;
    late AllWallets allWallets;

    setUpAll(() => loadTestSettings());

    setUp(() async {
      db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
      global.database = db;
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: const Value("other"), name: "Other", order: 0));
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: const Value("0"), name: "Cash", order: 0, currency: const Value("usd")));
      allWallets = await db.watchAllWalletsIndexed().first;
    });
    tearDown(() => db.close());

    Future<void> transaction(
      String pk, {
      String name = "Payment",
      String note = "",
      String category = "other",
      String? subcategory,
      String? goal,
      String? loan,
      String? composite,
      TransactionSpecialType? type,
      bool paid = true,
      int daysAgo = 1,
    }) =>
        db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value(pk),
              name: name,
              note: note,
              amount: -10,
              categoryFk: category,
              subCategoryFk: Value(subcategory),
              objectiveFk: Value(goal),
              objectiveLoanFk: Value(loan),
              compositeFk: Value(composite),
              type: Value(type),
              paid: Value(paid),
              walletFk: const Value("0"),
              dateCreated: Value(DateTime.now().subtract(Duration(days: daysAgo))),
            ));

    Future<Set<String>> listed(SearchFilters filters) async => {
          for (TransactionWithCategory t in await db
              .getTransactionCategoryWithDay(null, null,
                  searchFilters: filters, budgetTransactionFilters: null, memberTransactionFilters: null)
              .first)
            t.transaction.transactionPk
        };

    test("budgets, accounts, categories, goals and titles", () async {
      int order = 1;
      for (MapEntry<String, String> s in {...spellings, "miss": "Transport"}.entries) {
        await db.into(db.budgets).insert(BudgetsCompanion.insert(
            budgetPk: Value(s.key),
            name: s.value,
            amount: 1,
            startDate: DateTime(2026),
            endDate: DateTime(2026, 12, 31),
            periodLength: 1,
            order: order));
        await db.into(db.wallets).insert(
            WalletsCompanion.insert(walletPk: Value(s.key), name: s.value, order: order));
        await db.into(db.categories).insert(
            CategoriesCompanion.insert(categoryPk: Value(s.key), name: s.value, order: order));
        await db.into(db.objectives).insert(ObjectivesCompanion.insert(
            objectivePk: Value(s.key),
            name: s.value,
            amount: 1,
            order: order,
            type: const Value(ObjectiveType.goal)));
        await db.into(db.associatedTitles).insert(AssociatedTitlesCompanion.insert(
            associatedTitlePk: Value(s.key), categoryFk: "other", title: s.value, order: order));
        order++;
      }
      Set<String> all = spellings.keys.toSet();
      for (String typed in spellings.values) {
        expect({for (Budget b in await db.watchAllBudgets(searchFor: typed).first) b.budgetPk}, all,
            reason: "budgets for $typed");
        expect({for (TransactionWallet w in await db.watchAllWallets(searchFor: typed).first) w.walletPk}, all,
            reason: "accounts for $typed");
        expect({
          for (WalletWithDetails w in await db.watchAllWalletsWithDetails(searchFor: typed).first)
            w.wallet.walletPk
        }, all, reason: "accounts with details for $typed");
        expect(
            {for (TransactionCategory c in await db.watchAllCategories(searchFor: typed).first) c.categoryPk},
            all,
            reason: "categories for $typed");
        expect({
          for (CategoryWithDetails c in await db.watchAllMainCategoriesWithDetails(searchFor: typed).first)
            c.category.categoryPk
        }, all, reason: "categories with details for $typed");
        expect({
          for (Objective o in await db
              .watchAllObjectives(objectiveType: ObjectiveType.goal, searchFor: typed)
              .first)
            o.objectivePk
        }, all, reason: "goals for $typed");
        expect({
          for (TransactionAssociatedTitleWithCategory t
              in await db.watchAllAssociatedTitles(searchFor: typed).first)
            t.title.associatedTitlePk
        }, all, reason: "titles for $typed");
        // The suggestions while a title is typed also offer the first category that matches.
        List<TransactionAssociatedTitleWithCategory> similar =
            await db.getSimilarAssociatedTitles(title: typed);
        expect({
          for (TransactionAssociatedTitleWithCategory t in similar)
            if (t.type == TitleType.TitleExists) t.title.associatedTitlePk
        }, all, reason: "suggested titles for $typed");
        expect([
          for (TransactionAssociatedTitleWithCategory t in similar)
            if (t.type == TitleType.CategoryName) t.category.categoryPk
        ], ["comma"], reason: "suggested category for $typed");
      }
    });

    test("transactions, by every text that the search page reads", () async {
      for (MapEntry<String, String> s in {"accented": "Operațional", "plain": "operational"}.entries) {
        String k = s.key;
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value("c-$k"), name: s.value, order: 1));
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value("s-$k"), name: s.value, order: 1, mainCategoryPk: const Value("other")));
        await db.into(db.objectives).insert(ObjectivesCompanion.insert(
            objectivePk: Value("g-$k"), name: s.value, amount: 1, order: 1, type: const Value(ObjectiveType.goal)));
        await db.into(db.objectives).insert(ObjectivesCompanion.insert(
            objectivePk: Value("l-$k"), name: s.value, amount: 1, order: 1, type: const Value(ObjectiveType.loan)));
        await db.into(db.compositeTransactions).insert(CompositeTransactionsCompanion.insert(
            compositePk: Value("x-$k"), name: s.value));
        await transaction("name $k", name: "Cost ${s.value}");
        await transaction("note $k", note: "Plătit\npentru ${s.value}, în avans");
        await transaction("category $k", category: "c-$k");
        await transaction("subcategory $k", subcategory: "s-$k");
        await transaction("goal $k", goal: "g-$k");
        await transaction("loan $k", loan: "l-$k");
        await transaction("receipt $k", composite: "x-$k");
      }
      await transaction("miss", name: "Lunch", note: "With a friend");
      const List<String> places = ["name", "note", "category", "subcategory", "goal", "loan", "receipt"];
      Set<String> all = {
        for (String place in places) ...["$place accented", "$place plain"]
      };
      for (String typed in ["operational", "operațional", "OPERAŢIONAL", "operat\u0326ional", "operational "]) {
        expect(await listed(SearchFilters(searchQuery: typed)), all, reason: typed);
        expect(await listed(SearchFilters(titleContains: "nothing, $typed")), {"name accented", "name plain"},
            reason: "title filter $typed");
        expect(await listed(SearchFilters(noteContains: typed)), {"note accented", "note plain"},
            reason: "note filter $typed");
        expect({for (Transaction t in await db.watchRecentTransactions(search: typed).first) t.transactionPk},
            {"name accented", "name plain", "note accented", "note plain", "category accented", "category plain"},
            reason: "recent $typed");
      }
    });

    test("upcoming transactions and loans, with their totals", () async {
      for (MapEntry<String, String> s in {"accented": "Operațional", "plain": "operational", "miss": "Rent"}.entries) {
        await transaction("due ${s.key}",
            name: s.value, type: TransactionSpecialType.upcoming, paid: false);
        await transaction("lent ${s.key}", name: s.value, type: TransactionSpecialType.credit);
        await db.into(db.objectives).insert(ObjectivesCompanion.insert(
            objectivePk: Value("l-${s.key}"),
            name: s.value,
            amount: 100,
            order: 1,
            walletFk: const Value("0"),
            type: const Value(ObjectiveType.loan)));
        await transaction("part ${s.key}", loan: "l-${s.key}");
      }
      for (String typed in ["operational", "operațional", "Operaţional"]) {
        expect({
          for (Transaction t in await db.watchAllOverdueUpcomingTransactions(true, searchString: typed).first)
            t.transactionPk
        }, {"due accented", "due plain"}, reason: "overdue $typed");
        TotalWithCount? overdue = await db
            .watchTotalWithCountOfUpcomingOverdue(
                allWallets: allWallets, isOverdueTransactions: true, searchString: typed)
            .first;
        expect(overdue?.count, 2, reason: "overdue total $typed");
        expect(
            {for (Transaction t in await db.watchAllCreditDebtTransactions(true, typed).first) t.transactionPk},
            {"lent accented", "lent plain"},
            reason: "lent $typed");
        // The tab of one-time loans, then the one of long-term loans.
        for (int tab in [0, 1]) {
          TotalWithCount? total = await db
              .watchTotalWithCountOfCreditDebt(
                  allWallets: allWallets, isCredit: null, searchString: typed, selectedTab: tab)
              .first;
          expect(total?.count, 2, reason: "loans total, tab $tab, $typed");
        }
        TotalWithCount? offset = await db
            .watchTotalWithCountOfCreditDebtLongTermLoansOffset(
                allWallets: allWallets, isCredit: null, searchString: typed, selectedTab: 1)
            .first;
        expect(offset?.total.abs(), 200, reason: "loans offset $typed");
        expect({
          for (Objective o in arrangeLongTermLoans(await db.getAllObjectives(objectiveType: ObjectiveType.loan),
              search: typed))
            o.objectivePk
        }, {"l-accented", "l-plain"}, reason: "long-term loans $typed");
      }
    });

    test("typed % and _ stand for themselves", () async {
      await transaction("percent", name: "100% cotton", note: "file_name");
      await transaction("other", name: "100 cotton", note: "file name");
      expect(await listed(SearchFilters(searchQuery: "100%")), {"percent"});
      expect(await listed(SearchFilters(searchQuery: "0% c")), {"percent"});
      expect(await listed(SearchFilters(searchQuery: "file_n")), {"percent"});
      expect(await listed(SearchFilters(searchQuery: "%")), {"percent"});
      expect(await listed(SearchFilters(searchQuery: "_")), {"percent"});
      expect(await listed(SearchFilters(searchQuery: "'\"")), isEmpty);
    });

    test("a limit counts matches only", () async {
      for (int i = 0; i < 40; i++) {
        await transaction("t$i", name: i.isEven ? "Operațional $i" : "Rent $i", daysAgo: i);
      }
      List<Transaction> recent = await db.watchRecentTransactions(search: "operational", limit: 15).first;
      expect([for (Transaction t in recent) t.transactionPk], [for (int i = 0; i < 30; i += 2) "t$i"]);
    });

    test("a word of the typed title completes to a known title", () async {
      await db.into(db.associatedTitles).insert(
          AssociatedTitlesCompanion.insert(categoryFk: "other", title: "Cafenea", order: 0));
      await db.into(db.associatedTitles).insert(
          AssociatedTitlesCompanion.insert(categoryFk: "other", title: "Ședință", order: 1));
      Future<List<String>> completed(String typed) async => [
            for (TransactionAssociatedTitleWithCategory t in await db.getSimilarAssociatedTitles(
                title: typed, tryToCompleteSearch: true, alsoSearchCategories: false))
              if (t.type == TitleType.PartialTitleExists) t.title.title
          ];
      expect(await completed("cafenea de luni"), ["Cafenea de luni"]);
      expect(await completed("taxa sedinta luni"), ["taxa Ședință luni"]);
      // A title with characters that mean something in a regular expression.
      await db.into(db.associatedTitles).insert(
          AssociatedTitlesCompanion.insert(categoryFk: "other", title: "C++", order: 2));
      expect(await completed("c++ course"), ["C++ course"]);
    });

    test("titles that differ only in diacritics stay two titles for the app itself", () async {
      await db.into(db.associatedTitles).insert(
          AssociatedTitlesCompanion.insert(categoryFk: "other", title: "Cafe", order: 0));
      await db.into(db.associatedTitles).insert(
          AssociatedTitlesCompanion.insert(categoryFk: "other", title: "Café", order: 1));
      List<TransactionAssociatedTitleWithCategory> found =
          await db.getSimilarAssociatedTitles(title: "cafe", limit: 1, ignoreDiacritics: false);
      expect([for (TransactionAssociatedTitleWithCategory t in found) t.title.title], ["Cafe"]);
    });

    test("the transactions that a refund can be linked to", () async {
      await db.into(db.compositeTransactions).insert(CompositeTransactionsCompanion.insert(
          compositePk: const Value("shop"), name: "Brutăria Ștefan"));
      await transaction("bought", name: "Încălțăminte", daysAgo: 3);
      await transaction("noted", note: "Pentru înot", daysAgo: 3);
      await transaction("item", composite: "shop", daysAgo: 3);
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: const Value("back"),
          name: "Refund",
          note: "",
          amount: 10,
          income: const Value(true),
          categoryFk: "other",
          walletFk: const Value("0"),
          dateCreated: Value(DateTime.now())));
      Transaction back = await db.getTransactionFromPk("back");
      Future<List<String>> found(String typed) async =>
          [for (LinkCandidate c in await linkCandidates(db, back, search: typed)) c.transaction.transactionPk];
      expect(await found("incaltaminte"), ["bought"]);
      expect(await found("ÎNOT"), ["noted"]);
      expect(await found("brutaria stefan"), ["item"]);
      expect((await found("10.00")).toSet(), {"bought", "noted", "item"});
    });
  });

  group("searches in memory", () {
    test("external transactions", () {
      ExternalTransaction row(String? name, {String? counterparty, String? note}) => ExternalTransaction(
            externalTransactionPk: "x",
            externalAccountFk: "a",
            status: ExternalRowStatus.booked,
            eventDate: DateTime(2026),
            eventTimeKnown: false,
            amount: -12.5,
            displayName: name,
            counterparty: counterparty,
            note: note,
            sourceKinds: 1,
            primaryRowFk: "r",
            sourcesDisagree: false,
            mergeLocked: false,
            dateCreated: DateTime(2026),
          );
      expect(externalSearchMatches(row("Brutăria"), "brutaria"), isTrue);
      expect(externalSearchMatches(row(null, counterparty: "BRUTARIA SRL"), "brutăria"), isTrue);
      expect(externalSearchMatches(row(null, note: "Ședință"), "şedinţă"), isTrue);
      expect(externalSearchMatches(row("Brutăria"), "12,5"), isTrue);
      expect(externalSearchMatches(row("Brutăria"), "taxi"), isFalse);
    });

    test("rename rules", () {
      RenameRule rule = RenameRule(
          pk: "r", pattern: "BRUTARIA*", displayName: "Brutăria Ștefan", dateCreated: DateTime(2026));
      RenameRuleData data = RenameRuleData(rules: [rule], merchants: const [], titles: const [], walletOfAccount: const {});
      for (String typed in ["stefan", "ştefan", "ȘTEFAN", "brutăria", "BRUTARIA*"]) {
        expect(renameRuleMatchesSearch(rule, data, typed), isTrue, reason: typed);
      }
      expect(renameRuleMatchesSearch(rule, data, "taxi"), isFalse);
    });

    test("banks and the tree of a scanned screen", () {
      var banks = bankListSections([EbAspsp(name: "Banca Ștefan", country: "RO")], country: "RO", query: "ştefan");
      expect(banks.local, hasLength(1));
      ScanNode root = ScanNode(cls: "View", children: [ScanNode(cls: "Text", text: "Plată"), ScanNode(cls: "Text", text: "Taxi")]);
      expect([for (ScanTreeLine l in scanTreeLines(root, query: "PLATA")) l.node.text], contains("Plată"));
      expect([for (ScanTreeLine l in scanTreeLines(root, query: "plata")) l.node.text], isNot(contains("Taxi")));
    });

    test("currencies, by country, name and code", () {
      Map<String, dynamic> leu = {"CountryName": "România", "Currency": "Leu românesc", "Code": "RON"};
      for (String typed in ["romania", "ROMÂNIA", "romanesc", "ron"]) {
        expect(currencyMatchesSearch(leu, SearchQuery(typed)), isTrue, reason: typed);
      }
      expect(currencyMatchesSearch(leu, SearchQuery("euro")), isFalse);
      // A custom currency has no entry.
      expect(currencyMatchesSearch(null, SearchQuery("euro")), isFalse);
      expect(currencyMatchesSearch({"Code": "XTS"}, SearchQuery("xts")), isTrue);
    });

    test("month names in the transaction search", () {
      List<String> before = localizedMonthNames;
      addTearDown(() => localizedMonthNames = before);
      localizedMonthNames = ["janvier", "février", "mars", "avril", "mai", "juin", "juillet", "août",
          "septembre", "octobre", "novembre", "décembre"];
      expect(parseSearchQueryForDateTimeText("3 fevrier 2026")?.month, 2);
      expect(parseSearchQueryForDateTimeText("AOUT")?.month, 8);
      expect(parseSearchQueryForDateTimeText("décembre")?.month, 12);
      expect(parseSearchQueryForDateTimeText("lunch"), isNull);
    });
  });
}
