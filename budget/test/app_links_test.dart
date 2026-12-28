import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/appLinkRoutes.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/throttler.dart';
import 'package:budget/widgets/util/appLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

AppLink? link(String text) => parseCashcavalLink(Uri.parse(text));

String cashcaval(String pathAndQuery) => "https://cashcaval.cvjd.me/" + pathAndQuery;

String jsonLink(Object transactions) => cashcaval(
  "addTransaction?JSON=" +
      Uri.encodeComponent(json.encode({"transactions": transactions})),
);

class _CountingThrottler extends Throttler {
  _CountingThrottler(this.onCall) : super(duration: Duration.zero);
  final VoidCallback onCall;

  @override
  bool canProceed() {
    onCall();
    return true;
  }
}

void main() {
  group('parseCashcavalLink', () {
    test('parses every route Cashcaval answers', () {
      for (AppLinkRoute route in AppLinkRoute.values) {
        expect(link(cashcaval(route.name))?.route, route, reason: route.name);
      }
    });

    test('ignores other hosts, schemes and unknown routes', () {
      expect(link("https://cashewapp.web.app/addTransaction?amount=1"), null);
      expect(link("http://cashcaval.cvjd.me/addTransaction?amount=1"), null);
      expect(link("cashcaval://addTransaction?amount=1"), null);
      expect(link(cashcaval("upgradeToPro")), null);
      expect(link(cashcaval("eb/callback?code=1")), null);
      expect(link(cashcaval("")), null);
      // Home-screen widget taps arrive as relative URIs.
      expect(parseCashcavalLink(Uri.parse("budgetWidget?budgetPk=3")), null);
    });

    test('matches the route case-sensitively, like the manifest', () {
      expect(link(cashcaval("addtransaction?amount=1")), null);
    });

    test('the link of a file gives its key, also in the web app', () {
      String filePk = "4oymiquy7qobjgx36tejs35zeq";
      String? key(String url, {bool web = false}) =>
          fileKeyOfAppLink(Uri.parse(url), anyHost: web, basePath: web ? "/app/" : "/");
      expect(key("https://cashcaval.cvjd.me/file#$filePk"), filePk);
      expect(key("https://cashcaval.cvjd.me/app/file#$filePk", web: true), filePk);
      expect(key("http://localhost:5555/file#$filePk", web: true), filePk);
      expect(key("https://example.com/file#$filePk"), null);
      expect(key("https://cashcaval.cvjd.me/file"), null);
      expect(key("https://cashcaval.cvjd.me/file#/"), null);
      expect(link("https://cashcaval.cvjd.me/file#$filePk"), null);
    });

    test('accepts any host on the web', () {
      AppLink? parsed = parseCashcavalLink(
        Uri.parse("http://localhost:5555/budgetPage?budgetPk=2"),
        anyHost: true,
      );
      expect(parsed?.route, AppLinkRoute.budgetPage);
      expect(parsed?.params["budgetpk"], "2");
    });

    test('reads the route after the web build\'s base path', () {
      AppLink? parsed = parseCashcavalLink(
        Uri.parse("https://cashcaval.cvjd.me/app/budgetPage?budgetPk=2"),
        anyHost: true,
        basePath: "/app/",
      );
      expect(parsed?.route, AppLinkRoute.budgetPage);
      expect(parsed?.params["budgetpk"], "2");
      expect(
        parseCashcavalLink(Uri.parse("https://cashcaval.cvjd.me/app/"), anyHost: true, basePath: "/app/"),
        null,
      );
      // A link outside the base path still names its route first.
      expect(
        parseCashcavalLink(Uri.parse("https://cashcaval.cvjd.me/walletPage"), anyHost: true, basePath: "/app/")
            ?.route,
        AppLinkRoute.walletPage,
      );
      expect(link(cashcaval("app/budgetPage")), null);
    });

    test('the site redirects every route to the web app', () {
      // The nginx config sends a route opened at the site's root to /app/. Its list must name
      // every route.
      String config =
          File("../server/cashcaval-site/conf.d/default.conf").readAsStringSync();
      Match? match = RegExp(r"location ~ \^/\(([^)]*)\)").firstMatch(config);
      expect(match, isNotNull);
      expect(
        match!.group(1)!.split("|").toSet(),
        AppLinkRoute.values.map((route) => route.name).toSet(),
      );
    });

    test('accepts the host in any case and a trailing slash', () {
      expect(
        link("https://CASHCAVAL.cvjd.me/walletPage/?walletPk=1")?.route,
        AppLinkRoute.walletPage,
      );
    });

    test('keys parameters in lower case and keeps extra path segments', () {
      AppLink parsed = link(
        cashcaval(
          "addTransaction/intelligence?Category=Food&FallbackCategory=Dining",
        ),
      )!;
      expect(parsed.params, {"category": "Food", "fallbackcategory": "Dining"});
      expect(parsed.extraPath, ["intelligence"]);
    });

    test('decodes values twice and keeps a stray percent sign', () {
      expect(
        link(cashcaval("addTransaction?title=Coffee%2520shop"))!.params["title"],
        "Coffee shop",
      );
      expect(
        link(cashcaval("addTransaction?title=50%25%20off"))!.params["title"],
        "50% off",
      );
      expect(link(cashcaval("addTransaction?title=a+b"))!.params["title"], "a b");
    });

    test('text and name skip blank values; name trims', () {
      AppLink parsed = link(
        cashcaval("addTransaction?title=%20%20&name=%20Lunch%20"),
      )!;
      expect(parsed.text(["title", "name"]), " Lunch ");
      expect(parsed.name(["title", "name"]), "Lunch");
      expect(parsed.name(["missing"]), null);
    });
  });

  group('parseLinkAmount', () {
    test('reads signed decimals', () {
      expect(parseLinkAmount("12.5"), 12.5);
      expect(parseLinkAmount(" -4 "), -4);
      expect(parseLinkAmount("0"), 0);
    });

    test('rejects missing, unreadable, infinite and huge values', () {
      expect(parseLinkAmount(null), null);
      expect(parseLinkAmount(""), null);
      expect(parseLinkAmount("abc"), null);
      expect(parseLinkAmount("12,5"), null);
      expect(parseLinkAmount("NaN"), null);
      expect(parseLinkAmount("Infinity"), null);
      expect(parseLinkAmount("-Infinity"), null);
      expect(parseLinkAmount("1e13"), null);
      expect(parseLinkAmount("999999999999"), 999999999999);
    });
  });

  test('parseLinkBool reads true and false spellings only', () {
    expect(parseLinkBool("true"), true);
    expect(parseLinkBool("TRUE"), true);
    expect(parseLinkBool("1"), true);
    expect(parseLinkBool("yes"), true);
    expect(parseLinkBool("false"), false);
    expect(parseLinkBool("0"), false);
    expect(parseLinkBool("no"), false);
    expect(parseLinkBool("maybe"), null);
    expect(parseLinkBool(null), null);
  });

  group('parseLinkDate', () {
    test('reads ISO 8601 and keeps the written time', () {
      expect(parseLinkDate("2026-12-14"), DateTime(2026, 12, 14));
      expect(parseLinkDate("2026-12-14T10:30"), DateTime(2026, 12, 14, 10, 30));
      expect(
        parseLinkDate("2026-12-14T10:30:00Z"),
        DateTime(2026, 12, 14, 10, 30),
      );
    });

    test('reads common formats strictly', () {
      expect(parseLinkDate("14/12/2026"), DateTime(2026, 12, 14));
      expect(parseLinkDate("12/14/2026"), DateTime(2026, 12, 14));
      expect(parseLinkDate("14.12.2026"), DateTime(2026, 12, 14));
      expect(parseLinkDate("Dec 14, 2026"), DateTime(2026, 12, 14));
    });

    test('returns null for blank or unreadable dates', () {
      expect(parseLinkDate(null), null);
      expect(parseLinkDate(" "), null);
      expect(parseLinkDate("yesterday"), null);
      expect(parseLinkDate("31/31/2026"), null);
    });
  });

  group('LinkTransactionFields', () {
    LinkTransactionFields fields(String query) =>
        LinkTransactionFields.fromParams(
          link(cashcaval("addTransaction?" + query))!.params,
        );

    test('reads every parameter', () {
      LinkTransactionFields f = fields(
        "amount=-12.5&title=Lunch&note=With%20team"
        "&category=Food&categoryPk=7&subcategory=Restaurants&subcategoryPk=8"
        "&FallbackCategory=Other&account=Cash&walletPk=2&budget=Trip"
        "&budgetPk=b&goal=Bike&goalPk=g&date=2026-12-01&categoryPolarity=true"
        "&prompt=false",
      );
      expect(f.amount, -12.5);
      expect(f.title, "Lunch");
      expect(f.note, "With team");
      expect(f.category, "Food");
      expect(f.categoryPk, "7");
      expect(f.subcategory, "Restaurants");
      expect(f.subcategoryPk, "8");
      expect(f.noSubcategory, false);
      expect(f.fallbackCategory, "Other");
      expect(f.account, "Cash");
      expect(f.walletPk, "2");
      expect(f.budget, "Trip");
      expect(f.budgetPk, "b");
      expect(f.goal, "Bike");
      expect(f.goalPk, "g");
      expect(f.date, DateTime(2026, 12, 1));
      expect(f.categoryPolarity, true);
      expect(f.prompt, false);
    });

    test('reads the aliases', () {
      LinkTransactionFields f = fields(
        "name=Bus&notes=Ticket&wallet=Card&dateCreated=2026-01-02",
      );
      expect(f.title, "Bus");
      expect(f.note, "Ticket");
      expect(f.account, "Card");
      expect(f.date, DateTime(2026, 1, 2));
    });

    test('has defaults for a bare link', () {
      LinkTransactionFields f = fields("");
      expect(f.amount, null);
      expect(f.title, null);
      expect(f.categoryPolarity, false);
      expect(f.prompt, true);
      expect(f.date, null);
    });

    test('reads none and - as no subcategory', () {
      for (String value in ["none", "None", "-"]) {
        LinkTransactionFields f = fields(
          "category=Food&subcategory=$value&subcategoryPk=8",
        );
        expect(f.noSubcategory, true, reason: value);
        expect(f.subcategory, null);
        expect(f.subcategoryPk, null);
        expect(f.category, "Food");
      }
    });

    test('drops bad values instead of guessing', () {
      LinkTransactionFields f = fields(
        "amount=abc&date=soon&categoryPolarity=maybe&prompt=maybe",
      );
      expect(f.amount, null);
      expect(f.date, null);
      expect(f.categoryPolarity, false);
      expect(f.prompt, true);
    });
  });

  group('transfer links', () {
    LinkTransferFields fields(String query) => LinkTransferFields.fromParams(
      link(cashcaval("addTransferRoute?" + query))!.params,
    );

    test('reads accounts, amounts, title and date', () {
      LinkTransferFields f = fields(
        "accountFrom=Euros&accountTo=Bitcoin"
        "&amountFrom=-50&amountTo=25&title=Transfer%20test"
        "&dateCreated=2026-12-14",
      );
      expect(f.accountFrom, "Euros");
      expect(f.accountTo, "Bitcoin");
      expect(f.amountFrom, 50);
      expect(f.amountTo, 25);
      expect(f.title, "Transfer test");
      expect(f.date, DateTime(2026, 12, 14));
    });

    test('reads the wallet aliases and amount', () {
      LinkTransferFields f = fields(
        "walletFrom=A&walletTo=B&walletFromPk=1&walletToPk=2&amount=5",
      );
      expect(f.accountFrom, "A");
      expect(f.accountTo, "B");
      expect(f.walletFromPk, "1");
      expect(f.walletToPk, "2");
      expect(f.amountFrom, 5);
    });

    test('linkTransferAmounts', () {
      expect(linkTransferAmounts(amountFrom: 50), (amount: 50.0, rate: null));
      expect(linkTransferAmounts(amountFrom: 50, amountTo: 25), (
        amount: 50.0,
        rate: null,
      ));
      expect(
        linkTransferAmounts(
          amountFrom: 50,
          amountTo: 25,
          differentCurrencies: true,
        ),
        (amount: 50.0, rate: 0.5),
      );
      expect(linkTransferAmounts(amountTo: 25, defaultRate: 1), (
        amount: 25.0,
        rate: null,
      ));
      expect(
        linkTransferAmounts(
          amountTo: 10,
          defaultRate: 3,
          differentCurrencies: true,
        ),
        (amount: 3.33, rate: null),
      );
      expect(linkTransferAmounts(amountTo: 25), (amount: 25.0, rate: null));
      expect(linkTransferAmounts(), (amount: null, rate: null));
      expect(linkTransferAmounts(amountFrom: 0, amountTo: 0), (
        amount: null,
        rate: null,
      ));
    });
  });

  group('correction links', () {
    test('read the account, new total, title and date', () {
      LinkCorrectionFields f = LinkCorrectionFields.fromParams(
        link(
          cashcaval(
            "correctTotalBalance?amount=-25&account=Euro&title=Negative"
            "&date=2026-12-14",
          ),
        )!.params,
      );
      expect(f.account, "Euro");
      expect(f.newTotal, -25);
      expect(f.title, "Negative");
      expect(f.date, DateTime(2026, 12, 14));
      expect(f.namesAccount, true);
      expect(
        LinkCorrectionFields.fromParams(
          link(cashcaval("correctTotalBalance?amount=1"))!.params,
        ).namesAccount,
        false,
      );
    });

    test('linkCorrectionDifference rounds and skips no change', () {
      expect(linkCorrectionDifference(10, 25.5, 2), 15.5);
      expect(linkCorrectionDifference(0.1, 0.4, 2), 0.3);
      expect(linkCorrectionDifference(100, -20, 0), -120);
      expect(linkCorrectionDifference(12.341, 12.34, 2), null);
    });
  });

  group('parseLinkJsonTransactions', () {
    test('reads transactions with lower-case keys and text values', () {
      expect(
        parseLinkJsonTransactions(
          json.encode({
            "transactions": [
              {"amount": 100, "Notes": "Note", "category": "Shopping"},
              {"amount": "150", "title": null},
            ],
          }),
        ),
        [
          {"amount": "100", "notes": "Note", "category": "Shopping"},
          {"amount": "150"},
        ],
      );
    });

    test('rejects other shapes', () {
      expect(parseLinkJsonTransactions("not json"), null);
      expect(parseLinkJsonTransactions("[]"), null);
      expect(parseLinkJsonTransactions('{"transactions": {}}'), null);
      expect(parseLinkJsonTransactions('{"transactions": [1]}'), null);
      expect(
        parseLinkJsonTransactions(
          '{"transactions": [{"amount": {"nested": 1}}]}',
        ),
        null,
      );
      expect(parseLinkJsonTransactions('{"transactions": []}'), []);
    });
  });

  test('findLinkEntry prefers the key, then exact, then case-blind names', () {
    List<(String, String)> items = [
      ("1", "Cash"),
      ("2", "cash "),
      ("3", "Card"),
    ];
    String? find({String? key, String? name}) => findLinkEntry(
      items,
      key: key,
      name: name,
      keyOf: ((String, String) item) => item.$1,
      nameOf: ((String, String) item) => item.$2,
    )?.$1;
    expect(find(key: "3", name: "Cash"), "3");
    expect(find(key: "9", name: "Cash"), "1");
    expect(find(name: "cash "), "2");
    expect(find(name: "CARD"), "3");
    expect(find(name: "Ca"), null);
    expect(find(), null);
  });

  group('checkAutomationLink', () {
    String? reason(String? raw) => checkAutomationLink(raw).reason;

    test('accepts transactions and corrections', () {
      AutomationLinkCheck check = checkAutomationLink(
        cashcaval(
          "addTransaction?amount=-4.5&title=Coffee&category=Dining"
          "&date=2026-12-14T08:30&categoryPolarity=false",
        ),
      );
      expect(check.isAccepted, true);
      expect(check.link!.route, AppLinkRoute.addTransaction);
      expect(check.reason, null);
      expect(
        checkAutomationLink(
          cashcaval("correctTotalBalance?amount=1200&account=Cash&title=Sync"),
        ).isAccepted,
        true,
      );
      expect(
        checkAutomationLink(cashcaval("addTransaction?AMOUNT=1&Title=x"))
            .isAccepted,
        true,
      );
    });

    test('rejects links that are not Cashcaval links', () {
      expect(reason(null), "missing link");
      expect(reason("  "), "missing link");
      expect(
        reason("https://cashewapp.web.app/addTransaction?amount=1"),
        "not a Cashcaval link",
      );
      expect(
        reason("http://cashcaval.cvjd.me/addTransaction?amount=1"),
        "not a Cashcaval link",
      );
      expect(
        reason("https://user@cashcaval.cvjd.me/addTransaction?amount=1"),
        "not a Cashcaval link",
      );
      expect(
        reason("https://cashcaval.cvjd.me:8443/addTransaction?amount=1"),
        "not a Cashcaval link",
      );
      expect(reason("https://cashcaval.cvjd.me:443/addTransaction?amount=1"), null);
      expect(
        reason("cashcaval.cvjd.me/addTransaction?amount=1"),
        "not a Cashcaval link",
      );
    });

    test('rejects links that open pages or are unknown', () {
      for (String path in [
        "addTransactionRoute?amount=1",
        "addTransactionPage",
        "addTransferRoute?amountFrom=1",
        "correctTotalBalanceRoute?amount=1",
        "transactionPage?transactionPk=1",
        "walletPage?walletPk=1",
        "upgradeToPro",
        "addTransaction/intelligence?prompt=x",
        "addTransaction/parseMessageForTransaction?message=x",
      ]) {
        expect(reason(cashcaval(path)), "unsupported action", reason: path);
      }
    });

    test('rejects oversized links and values', () {
      expect(
        reason(
          cashcaval(
            "addTransaction?amount=1&title=" + "a" * maxAutomationLinkLength,
          ),
        ),
        "link too long",
      );
      expect(
        reason(
          cashcaval(
            "addTransaction?amount=1&note=" + "a" * (maxLinkValueLength + 1),
          ),
        ),
        "value too long: note",
      );
      expect(
        reason(
          cashcaval("addTransaction?amount=1&note=" + "a" * maxLinkValueLength),
        ),
        null,
      );
    });

    test('rejects unknown parameters, including the debug parser', () {
      expect(
        reason(cashcaval("addTransaction?amount=1&amout=2")),
        "unknown parameter: amout",
      );
      expect(
        reason(cashcaval("addTransaction?amount=1&messageToParse=hi")),
        "unknown parameter: messagetoparse",
      );
      expect(
        reason(cashcaval("addTransaction?amount=1&prompt=false")),
        "unknown parameter: prompt",
      );
      expect(
        reason(cashcaval("correctTotalBalance?amount=1&category=Food")),
        "unknown parameter: category",
      );
      expect(
        reason(cashcaval("addTransaction?amount=1&" + "k" * 60 + "=1")),
        "unknown parameter: " + "k" * 40 + "…",
      );
    });

    test('needs a valid amount', () {
      expect(
        reason(cashcaval("addTransaction?title=Coffee")),
        "missing or invalid amount",
      );
      expect(
        reason(cashcaval("addTransaction?amount=")),
        "missing or invalid amount",
      );
      expect(
        reason(cashcaval("addTransaction?amount=NaN")),
        "missing or invalid amount",
      );
      expect(
        reason(cashcaval("addTransaction?amount=1e20")),
        "missing or invalid amount",
      );
      expect(
        reason(cashcaval("correctTotalBalance?account=Cash")),
        "missing or invalid amount",
      );
    });

    test('rejects unreadable dates and flags', () {
      expect(
        reason(cashcaval("addTransaction?amount=1&date=tomorrow")),
        "invalid date",
      );
      expect(
        reason(cashcaval("correctTotalBalance?amount=1&dateCreated=13/13/13")),
        "invalid date",
      );
      expect(
        reason(cashcaval("addTransaction?amount=1&categoryPolarity=sometimes")),
        "invalid categoryPolarity",
      );
    });

    test('checks JSON lists', () {
      expect(
        checkAutomationLink(
          jsonLink([
            {"amount": "100", "notes": "A note", "category": "Shopping"},
            {"amount": -150},
          ]),
        ).isAccepted,
        true,
      );
      expect(
        reason(jsonLink([]) + "&amount=1"),
        "JSON cannot be combined with other parameters",
      );
      expect(reason(cashcaval("addTransaction?JSON=%7Bbroken")), "invalid JSON");
      expect(reason(jsonLink([])), "JSON holds no transactions");
      expect(
        reason(
          jsonLink(
            List.generate(maxLinkJsonTransactions + 1, (_) => {"amount": 1}),
          ),
        ),
        "too many transactions",
      );
      expect(
        reason(
          jsonLink([
            {"amount": 1},
            {"title": "No amount"},
          ]),
        ),
        "transaction 2: missing or invalid amount",
      );
      expect(
        reason(
          jsonLink([
            {"amount": 1, "json": "{}"},
          ]),
        ),
        "transaction 1: unknown parameter: json",
      );
    });
  });

  group('runAutomationLinks', () {
    test(
      'runs accepted links, keeps deferred ones and drops the rest',
      () async {
        String deferred = cashcaval("addTransaction?amount=-1&title=Later");
        String done = cashcaval("addTransaction?amount=-2&title=Now");
        String failed = cashcaval("correctTotalBalance?amount=3&account=Missing");
        String throws = cashcaval("addTransaction?amount=-4&title=Boom");
        String rejected = cashcaval("addTransactionRoute?amount=1");
        List<String> ran = [];
        List<String> reasons = [];
        List<String> keep = await runAutomationLinks(
          [deferred, rejected, done, failed, throws],
          (AppLink link) async {
            String title = link.params["title"] ?? link.params["account"]!;
            ran.add(title);
            switch (title) {
              case "Later":
                return AppLinkOutcome.deferred;
              case "Boom":
                throw "boom";
              case "Missing":
                return AppLinkOutcome.failed;
              default:
                return AppLinkOutcome.done;
            }
          },
          onRejected: reasons.add,
        );
        expect(keep, [deferred]);
        expect(ran, ["Later", "Now", "Missing", "Boom"]);
        expect(reasons, ["unsupported action", "failed: boom"]);
      },
    );
  });

  group('resolving links in the database', () {
    late FinanceDatabase db;

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      global.sharedPreferences = await SharedPreferences.getInstance();
    });

    setUp(() async {
      await loadTestSettings({"selectedWalletPk": "0"});
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      Future<void> category(
        String pk,
        String name, {
        String? main,
        bool income = false,
      }) => db
          .into(db.categories)
          .insert(
            CategoriesCompanion.insert(
              categoryPk: Value(pk),
              name: name,
              order: int.parse(pk),
              income: Value(income),
              mainCategoryPk: Value(main),
            ),
          );
      await category("1", "Food");
      await category("2", "Restaurants", main: "1");
      await category("3", "Groceries", main: "1");
      await category("4", "Salary", income: true);
      await category("5", "Dining");
      await category("6", "Restaurants", main: "5");
      Future<void> wallet(String pk, String name) => db
          .into(db.wallets)
          .insert(
            WalletsCompanion.insert(
              walletPk: Value(pk),
              name: name,
              order: int.parse(pk),
              dateCreated: Value(DateTime(2026)),
            ),
          );
      await wallet("0", "Main");
      await wallet("1", "Cash");
      await wallet("2", "Cash Savings");
      Future<void> budget(
        String pk,
        String name, {
        bool manual = true,
        bool archived = false,
      }) => db
          .into(db.budgets)
          .insert(
            BudgetsCompanion.insert(
              budgetPk: Value(pk),
              name: name,
              amount: 100,
              startDate: DateTime(2026, 12, 1),
              endDate: DateTime(2026, 12, 31),
              periodLength: 1,
              order: 0,
              addedTransactionsOnly: Value(manual),
              archived: Value(archived),
            ),
          );
      await budget("b1", "Trip");
      await budget("b2", "Monthly", manual: false);
      await budget("b3", "Old Trip", archived: true);
      await db
          .into(db.objectives)
          .insert(
            ObjectivesCompanion.insert(
              objectivePk: Value("g1"),
              name: "Bike",
              amount: 500,
              order: 0,
              type: Value(ObjectiveType.goal),
            ),
          );
      await db
          .into(db.objectives)
          .insert(
            ObjectivesCompanion.insert(
              objectivePk: Value("l1"),
              name: "Bike loan",
              amount: 500,
              order: 1,
              type: Value(ObjectiveType.loan),
            ),
          );
    });
    tearDown(() => db.close());

    Future<MainAndSubcategory> category(String query) => resolveLinkCategory(
      LinkTransactionFields.fromParams(
        link(cashcaval("addTransaction?" + query))!.params,
      ),
    );

    test('finds categories by name, key and subcategory', () async {
      expect((await category("category=food")).main?.categoryPk, "1");
      expect((await category("categoryPk=4")).main?.categoryPk, "4");
      MainAndSubcategory sub = await category("subcategory=Groceries");
      expect(sub.main?.categoryPk, "1");
      expect(sub.sub?.categoryPk, "3");
      MainAndSubcategory pair = await category(
        "category=Dining&subcategory=Restaurants",
      );
      expect(pair.main?.categoryPk, "5");
      expect(pair.sub?.categoryPk, "6");
      MainAndSubcategory subPk = await category("subcategoryPk=2");
      expect(subPk.main?.categoryPk, "1");
      expect(subPk.sub?.categoryPk, "2");
    });

    test('honours no subcategory and FallbackCategory', () async {
      MainAndSubcategory none = await category(
        "category=Food&subcategory=none",
      );
      expect(none.main?.categoryPk, "1");
      expect(none.sub, null);
      expect(
        (await category("Category=1234&FallbackCategory=Dining"))
            .main
            ?.categoryPk,
        "5",
      );
      expect((await category("FallbackCategory=Missing")).main, null);
      expect((await category("title=Nothing")).main, null);
    });

    test('a subcategory key never stands in for a main category', () async {
      MainAndSubcategory result = await category("subcategoryPk=4");
      expect(result.sub, null);
      expect(result.main, null);
    });

    test('finds accounts loosely or strictly', () async {
      expect((await resolveLinkWallet(name: "cash"))?.walletPk, "1");
      expect((await resolveLinkWallet(name: "Savings"))?.walletPk, "2");
      expect(await resolveLinkWallet(name: "Savings", strict: true), null);
      expect(
        (await resolveLinkWallet(name: "CASH", strict: true))?.walletPk,
        "1",
      );
      expect(
        (await resolveLinkWallet(walletPk: "2", name: "Cash"))?.walletPk,
        "2",
      );
      expect(await resolveLinkWallet(), null);
    });

    test('finds manual budgets and goals', () async {
      expect((await resolveLinkBudget(name: "trip"))?.budgetPk, "b1");
      expect(await resolveLinkBudget(name: "Monthly"), null);
      expect(
        (await resolveLinkBudget(
          name: "Monthly",
          addableOnly: false,
        ))?.budgetPk,
        "b2",
      );
      expect((await resolveLinkBudget(budgetPk: "b3"))?.budgetPk, "b3");
      expect((await resolveLinkGoal(name: "bike"))?.objectivePk, "g1");
      expect(await resolveLinkGoal(name: "Bike loan"), null);
    });

    test('builds and saves the transaction a link describes', () async {
      ResolvedLinkTransaction resolved = await resolveLinkTransaction(
        LinkTransactionFields.fromParams(
          link(
            cashcaval(
              "addTransaction?amount=-12.5&title=Lunch&note=Team"
              "&category=Dining&subcategory=Restaurants&account=Cash"
              "&budget=Trip&goal=Bike&date=2026-12-14T12:15",
            ),
          )!.params,
        ),
      );
      expect(resolved.hasCategory, true);
      Transaction? saved = await saveLinkTransaction(resolved);
      expect(saved, isNotNull);
      expect(saved!.amount, -12.5);
      expect(saved.income, false);
      expect(saved.name, "Lunch");
      expect(saved.note, "Team");
      expect(saved.categoryFk, "5");
      expect(saved.subCategoryFk, "6");
      expect(saved.walletFk, "1");
      expect(saved.sharedReferenceBudgetPk, "b1");
      expect(saved.objectiveFk, "g1");
      expect(saved.dateCreated, DateTime(2026, 12, 14, 12, 15));
      expect(saved.methodAdded, MethodAdded.appLink);
      expect(saved.paid, true);
    });

    test('categoryPolarity takes income from the category', () async {
      Future<Transaction> build(String query) async =>
          (await resolveLinkTransaction(
            LinkTransactionFields.fromParams(
              link(cashcaval("addTransaction?" + query))!.params,
            ),
          )).toTransaction(defaultWalletPk: "0");
      Transaction income = await build(
        "amount=-123&category=Salary&categoryPolarity=true",
      );
      expect(income.amount, 123);
      expect(income.income, true);
      expect(income.walletFk, "0");
      Transaction bySign = await build(
        "amount=-123&category=Salary&categoryPolarity=false",
      );
      expect(bySign.amount, -123);
      expect(bySign.income, false);
      Transaction expense = await build(
        "amount=40&category=Food&categoryPolarity=true",
      );
      expect(expense.amount, -40);
      expect(expense.income, false);
    });

    test('a link without a category resolves to none', () async {
      ResolvedLinkTransaction resolved = await resolveLinkTransaction(
        LinkTransactionFields.fromParams(
          link(cashcaval("addTransaction?amount=-3&account=Nowhere"))!.params,
        ),
      );
      expect(resolved.hasCategory, false);
      expect(resolved.wallet, null);
      expect(resolved.toTransaction(defaultWalletPk: "0").walletFk, "0");
    });
  });

  test("Flutter doesn't open the app's links as pages of its own", () {
    String manifest = File("android/app/src/main/AndroidManifest.xml").readAsStringSync();
    String activity = RegExp(r'<activity\s+android:exported="true"\s+android:name="\.MainActivity".*?</activity>', dotAll: true)
        .firstMatch(manifest)![0]!;
    expect(activity, matches(RegExp(r'android:name="flutter_deeplinking_enabled"\s+android:value="false"')));
  });

  testWidgets('a link that starts the app runs once', (tester) async {
    await loadTestSettings({"hasOnboarded": true});
    // Android keeps the link that started the app as the initial link, and the stream delivers it too.
    const String started = "https://example.com/addTransaction?amount=1";
    TestDefaultBinaryMessenger android = tester.binding.defaultBinaryMessenger;
    android.setMockMethodCallHandler(
        const MethodChannel("com.llfbandit.app_links/messages"), (call) async => started);
    android.setMockStreamHandler(const EventChannel("com.llfbandit.app_links/events"),
        MockStreamHandler.inline(onListen: (_, events) => events.success(started)));
    List<Uri> run = [];
    // Lets every link through, however fast it follows the one before.
    Throttler before = appLinksThrottler;
    appLinksThrottler = _CountingThrottler(() => run.add(Uri()));
    addTearDown(() => appLinksThrottler = before);
    await tester.pumpWidget(const InitializeAppLinks(child: SizedBox()));
    await settle(tester);
    expect(run, hasLength(1));
  });

  test('the automation switch is off by default and kept per device', () async {
    await loadTestSettings();
    expect(appStateSettings["allowAutomationBroadcasts"], false);
    Map<String, dynamic> restored = settingsAfterRestore(
      {"allowAutomationBroadcasts": false},
      {"allowAutomationBroadcasts": true, "username": "x"},
    );
    expect(restored["allowAutomationBroadcasts"], false);
    expect(restored["username"], "x");
    expect(deviceSettingsKeys, contains("allowAutomationBroadcasts"));
  });
}
