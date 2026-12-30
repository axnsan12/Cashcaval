import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart' show openStoredTransaction;
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/pages/budgetPage.dart';
import 'package:budget/pages/budgetsListPage.dart';
import 'package:budget/pages/external/bankConsentPage.dart' show openBankCallback;
import 'package:budget/pages/correctBalancePage.dart';
import 'package:budget/pages/homePage/homePageAllSpendingSummary.dart';
import 'package:budget/pages/notificationsPage.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/pages/walletDetailsPage.dart';
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/appLinkRoutes.dart';
import 'package:budget/struct/automationReceiver.dart';
import 'package:budget/struct/balanceTransfer.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show fetchMissingRatesOn, loadDatedRates;
import 'package:budget/struct/external/notificationDiagnostics.dart';
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/homeScreenWidgets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/throttler.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart' show lastFeeCategory;
import 'package:budget/struct/webBasePath.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openAttachment.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionLabel.dart';
import 'package:budget/widgets/util/onAppResume.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:budget/widgets/tableEntry.dart';
import 'package:budget/struct/ai/categoryQuestion.dart' show CategoryAsk;
import 'package:budget/widgets/pickWithSuggestion.dart';
import 'package:provider/provider.dart';

/// The address with which the web app was opened. Flutter takes the part after
/// the # out of the address once the app runs, and the link of a file has its
/// key there.
Uri webStartAddress = Uri.base;

Throttler appLinksThrottler = Throttler(duration: Duration(milliseconds: 350));

class InitializeAppLinks extends StatelessWidget {
  const InitializeAppLinks({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) {
      return AppLinksWeb(child: child);
    } else {
      return AppLinksNative(child: child);
    }
  }
}

class AppLinksWeb extends StatefulWidget {
  const AppLinksWeb({required this.child, super.key});
  final Widget child;

  @override
  State<AppLinksWeb> createState() => _AppLinksWebState();
}

class _AppLinksWebState extends State<AppLinksWeb> {
  @override
  void initState() {
    super.initState();
    // This delay is required by the web app
    Future.delayed(Duration(milliseconds: 0), () {
      executeAppLink(navigatorKey.currentContext, webStartAddress);
    });
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}

/// Runs the links Android opens Cashcaval with, and the links automation apps send
/// to the receiver: at start, when the receiver queues one, and on resume.
class AppLinksNative extends StatefulWidget {
  const AppLinksNative({required this.child, super.key});
  final Widget child;

  @override
  State<AppLinksNative> createState() => _AppLinksNativeState();
}

class _AppLinksNativeState extends State<AppLinksNative>
    with WidgetsBindingObserver {
  AppLinks _appLinks = AppLinks();
  StreamSubscription<Uri>? _linkSubscription;

  @override
  void initState() {
    super.initState();
    initAppLinks();
    if (automationReceiverSupported) {
      WidgetsBinding.instance.addObserver(this);
      listenForAutomationLinks(processAutomationQueue);
      Future.delayed(Duration(milliseconds: 0), () async {
        await setAutomationReceiverEnabled(
          appStateSettings[automationReceiverSettingKey] == true,
        );
        // Waits for a built frame, so the navigator's context exists.
        await WidgetsBinding.instance.endOfFrame;
        await processAutomationQueue();
      });
    }
  }

  @override
  void dispose() {
    _linkSubscription?.cancel();
    // The channel handler stays: it calls a top-level function, and a new
    // state built in this one's place registers the same handler before this
    // dispose runs.
    if (automationReceiverSupported) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) processAutomationQueue();
  }

  // The stream also delivers the link that started the app. Asking for getInitialLink too would run that link twice.
  Future<void> initAppLinks() async {
    // Waits for a built frame, so the navigator's context exists.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    _linkSubscription = _appLinks.uriLinkStream.listen((uri) {
      executeAppLink(navigatorKey.currentContext, uri);
    });
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}

/// Runs a link Cashcaval was opened with. Only https links on cashcaval.cvjd.me count
/// (any host on the web, which reads its own address); other URIs, such as
/// home-screen widget taps, are ignored.
Future executeAppLink(
  BuildContext? context,
  Uri uri, {
  Function(dynamic)? onDebug,
}) async {
  if (appStateSettings["hasOnboarded"] != true) return;
  if (!appLinksThrottler.canProceed()) return;
  if (context == null) return;
  if (isCashcavalLinkHost(uri) && uri.path == "/eb/callback") {
    await openBankCallback(context, uri.queryParameters);
    return;
  }
  String? filePk = fileKeyOfAppLink(uri, anyHost: kIsWeb, basePath: kIsWeb ? webBasePath() : "/");
  if (filePk != null) {
    await openNamedFile(context, filePk);
    return;
  }
  AppLink? link = parseCashcavalLink(
    uri,
    anyHost: kIsWeb,
    basePath: kIsWeb ? webBasePath() : "/",
  );
  if (link == null) return;
  await runAppLink(context, link, onDebug: onDebug);
}

bool _automationQueueRunning = false;
bool _automationQueueAgain = false;

/// Takes the links the automation receiver holds and runs them. A transaction
/// whose category no parameter decides waits in the queue while Cashcaval is in
/// the background, and asks for its category once Cashcaval is in front.
Future<void> processAutomationQueue() async {
  if (!automationReceiverSupported || appDataClosed) return;
  if (appStateSettings["hasOnboarded"] != true) return;
  if (appStateSettings[automationReceiverSettingKey] != true) return;
  if (_automationQueueRunning) {
    _automationQueueAgain = true;
    return;
  }
  _automationQueueRunning = true;
  List<String> keep = [];
  try {
    do {
      _automationQueueAgain = false;
      List<String> links = await takeQueuedAutomationLinks();
      if (links.isEmpty) continue;
      bool interactive = appLifecycleState == AppLifecycleState.resumed;
      keep.addAll(
        await runAutomationLinks(
          links,
          (AppLink link) async {
            BuildContext? context = navigatorKey.currentContext;
            if (context == null) return AppLinkOutcome.deferred;
            return runAppLink(
              context,
              link,
              interactive: interactive,
              fromAutomation: true,
            );
          },
          onRejected: (reason) {
            print("Automation link not run: " + reason);
          },
        ),
      );
    } while (_automationQueueAgain);
  } finally {
    if (keep.isNotEmpty) await requeueAutomationLinks(keep);
    _automationQueueRunning = false;
  }
}

/// Runs a parsed link. With [interactive] off, a transaction that needs the
/// category picker is deferred instead. Links from the automation receiver
/// ([fromAutomation]) only add transactions or correct a balance; they never
/// open a page.
Future<AppLinkOutcome> runAppLink(
  BuildContext context,
  AppLink link, {
  bool interactive = true,
  bool fromAutomation = false,
  Function(dynamic)? onDebug,
}) async {
  if (fromAutomation && !automationRoutes.contains(link.route)) {
    return AppLinkOutcome.failed;
  }
  switch (link.route) {
    case AppLinkRoute.addTransaction:
      if (!fromAutomation && _isMessageLink(link)) {
        await processMessageToParse(context, link.params);
        return AppLinkOutcome.done;
      }
      String? jsonText = link.params["json"];
      if (jsonText != null) {
        return _addJsonTransactions(
          context,
          jsonText,
          interactive: interactive,
          onDebug: onDebug,
        );
      }
      return (await _addTransactionNow(
        context,
        LinkTransactionFields.fromParams(link.params),
        interactive: interactive,
        onDebug: onDebug,
      )).$1;
    case AppLinkRoute.addTransactionRoute:
    case AppLinkRoute.addTransactionPage:
      if (!fromAutomation && _isMessageLink(link)) {
        await processMessageToParse(context, link.params);
        return AppLinkOutcome.done;
      }
      String? jsonText = link.params["json"];
      if (jsonText != null) {
        List<Map<String, String>>? entries = parseLinkJsonTransactions(
          jsonText,
        );
        if (entries == null) {
          _showJsonError();
          return AppLinkOutcome.failed;
        }
        for (Map<String, String> entry in entries) {
          await _openAddTransactionPage(
            context,
            LinkTransactionFields.fromParams(entry),
          );
          if (onDebug != null) onDebug(entry);
        }
        return AppLinkOutcome.done;
      }
      await _openAddTransactionPage(
        context,
        LinkTransactionFields.fromParams(link.params),
      );
      return AppLinkOutcome.done;
    case AppLinkRoute.addTransferRoute:
    case AppLinkRoute.addTransferPage:
      return _openTransferPage(
        context,
        LinkTransferFields.fromParams(link.params),
      );
    case AppLinkRoute.correctTotalBalance:
      return _correctBalanceNow(
        context,
        LinkCorrectionFields.fromParams(link.params),
        fromAutomation: fromAutomation,
        onDebug: onDebug,
      );
    case AppLinkRoute.correctTotalBalanceRoute:
      return _openCorrectBalancePage(
        context,
        LinkCorrectionFields.fromParams(link.params),
      );
    case AppLinkRoute.addBudgetPage:
      pushRoute(
        context,
        AddBudgetPage(routesToPopAfterDelete: RoutesToPopAfterDelete.None),
      );
      return AppLinkOutcome.done;
    case AppLinkRoute.searchTransactionsPage:
      pushRoute(
        context,
        TransactionsSearchPage(initialSearchQuery: link.name(["query"])),
      );
      return AppLinkOutcome.done;
    case AppLinkRoute.notificationSettingsPage:
      pushRoute(context, NotificationsPage());
      return AppLinkOutcome.done;
    case AppLinkRoute.allSpendingPage:
      pushRoute(context, WalletDetailsPage(wallet: null));
      if (parseLinkBool(link.params["showwidgetconfig"]) == true) {
        Future.delayed(Duration(milliseconds: 400), () {
          BuildContext? current = navigatorKey.currentContext;
          if (current != null) openAllSpendingSettings(current);
        });
      }
      return AppLinkOutcome.done;
    case AppLinkRoute.allSpendingPageNetWorthFiltered:
      List<TransactionWallet> pinned = await database
          .getAllPinnedWallets(HomePageWidgetDisplay.NetWorth)
          .$2;
      if (!context.mounted) return AppLinkOutcome.failed;
      pushRoute(
        context,
        WalletDetailsPage(
          wallet: null,
          initialSearchFilters: SearchFilters(
            dateTimeRange: getDateTimeRangeForPassedSearchFilters(
              cycleSettingsExtension: "NetWorth",
            ),
            walletPks:
                selectedWalletPksForSection(pinned, "netWorthAllWallets") ?? [],
          ),
        ),
      );
      return AppLinkOutcome.done;
    case AppLinkRoute.budgetPage:
      Budget? budget = await resolveLinkBudget(
        name: link.name(["budget"]),
        budgetPk: link.name(["budgetpk"]),
        addableOnly: false,
      );
      if (!context.mounted) return AppLinkOutcome.failed;
      pushRoute(
        context,
        budget == null
            ? BudgetsListPage(enableBackButton: true)
            : BudgetPage(budgetPk: budget.budgetPk),
      );
      return AppLinkOutcome.done;
    case AppLinkRoute.transactionPage:
      String? transactionPk = link.name(["transactionpk"]);
      Transaction? transaction = transactionPk == null
          ? null
          : await database.tryGetTransactionFromPk(transactionPk);
      if (transaction == null) {
        _showNotFound("transaction-not-found".tr(), transactionPk);
        return AppLinkOutcome.failed;
      }
      if (!context.mounted) return AppLinkOutcome.failed;
      openStoredTransaction(context, transaction);
      return AppLinkOutcome.done;
    case AppLinkRoute.upcomingOverdueTransactionsPage:
      String? transactionPk = link.name(["transactionpk"]);
      Transaction? transaction = transactionPk == null
          ? null
          : await database.tryGetTransactionFromPk(transactionPk);
      if (!context.mounted) return AppLinkOutcome.failed;
      pushRoute(
        context,
        UpcomingOverdueTransactions(
          overdueTransactions: transaction == null
              ? null
              : transaction.dateCreated.isBefore(DateTime.now()),
        ),
      );
      if (transaction != null) {
        Future.delayed(Duration(milliseconds: 500), () {
          flashTransaction(transaction.transactionPk);
        });
      }
      return AppLinkOutcome.done;
    case AppLinkRoute.walletPage:
      String? name = link.name(["account", "wallet"]);
      String? walletPk = link.name(["walletpk"]);
      TransactionWallet? wallet = await resolveLinkWallet(
        name: name,
        walletPk: walletPk,
      );
      if (wallet == null) {
        _showNotFound("account-not-found".tr(), name ?? walletPk);
        return AppLinkOutcome.failed;
      }
      if (!context.mounted) return AppLinkOutcome.failed;
      pushRoute(context, WalletDetailsPage(wallet: wallet));
      return AppLinkOutcome.done;
  }
}

// A link that hands Cashcaval a notification's text, which the notification templates read.
bool _isMessageLink(AppLink link) => link.params["messagetoparse"] != null;

void _showJsonError([String? description]) {
  openSnackbar(
    SnackbarMessage(
      title: "error-parsing-json".tr(),
      description: description,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.warning_outlined
          : Icons.warning_rounded,
    ),
  );
}

void _showNotFound(String title, String? searchedFor) {
  openSnackbar(
    SnackbarMessage(
      title: title,
      description: searchedFor,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.warning_amber_outlined
          : Icons.warning_amber_rounded,
    ),
  );
}

/// The records a link's transaction fields name, found in the database.
class ResolvedLinkTransaction {
  ResolvedLinkTransaction({
    required this.fields,
    required this.category,
    this.wallet,
    this.budget,
    this.goal,
  });

  final LinkTransactionFields fields;
  MainAndSubcategory category;
  final TransactionWallet? wallet;
  final Budget? budget;
  final Objective? goal;

  bool get hasCategory => category.main != null;

  /// Builds the transaction to insert, in [wallet] or else [defaultWalletPk].
  /// The amount's sign decides income, unless the link asks for the
  /// category's type (`categoryPolarity`).
  Transaction toTransaction({required String defaultWalletPk}) {
    double amount = fields.amount ?? 0;
    bool income = amount > 0;
    TransactionCategory? main = category.main;
    if (fields.categoryPolarity && main != null) {
      income = main.income;
      amount = income ? amount.abs() : -amount.abs();
    }
    return Transaction(
      transactionPk: "-1",
      name: fields.title ?? "",
      amount: amount,
      note: fields.note ?? "",
      categoryFk: main?.categoryPk ?? "",
      subCategoryFk: category.sub?.categoryPk,
      walletFk: wallet?.walletPk ?? defaultWalletPk,
      dateCreated: fields.date ?? DateTime.now(),
      income: income,
      paid: true,
      skipPaid: false,
      methodAdded: MethodAdded.appLink,
      sharedReferenceBudgetPk: budget?.budgetPk,
      objectiveFk: goal?.objectivePk,
    );
  }
}

/// Finds the category, account, budget and goal a link's transaction names.
Future<ResolvedLinkTransaction> resolveLinkTransaction(
  LinkTransactionFields fields,
) async {
  return ResolvedLinkTransaction(
    fields: fields,
    category: await resolveLinkCategory(fields),
    wallet: await resolveLinkWallet(
      name: fields.account,
      walletPk: fields.walletPk,
    ),
    budget: await resolveLinkBudget(
      name: fields.budget,
      budgetPk: fields.budgetPk,
    ),
    goal: await resolveLinkGoal(name: fields.goal, goalPk: fields.goalPk),
  );
}

/// Finds a link's category. In order: a category with a subcategory of its
/// own, a subcategory alone (which brings its main category), the category, a
/// main category remembered with the title, then `FallbackCategory`.
/// Category names match exactly, then ignoring case, then as part of a name.
Future<MainAndSubcategory> resolveLinkCategory(
  LinkTransactionFields fields,
) async {
  MainAndSubcategory result = MainAndSubcategory();
  bool namesMain = fields.category != null || fields.categoryPk != null;
  bool namesSub = fields.subcategory != null || fields.subcategoryPk != null;

  Future<TransactionCategory?> findMain() async {
    TransactionCategory? main;
    if (fields.categoryPk != null) {
      main = await database.getCategoryInstanceOrNull(fields.categoryPk!);
    }
    if (main == null && fields.category != null) {
      main = await database.getRelatingCategory(
        fields.category!,
        onlySubCategories: false,
      );
    }
    return main;
  }

  if (namesMain && namesSub) {
    TransactionCategory? main = await findMain();
    if (main != null) {
      TransactionCategory? sub;
      if (fields.subcategoryPk != null) {
        sub = await database.getCategoryInstanceOrNull(fields.subcategoryPk!);
        if (sub?.mainCategoryPk != main.categoryPk) sub = null;
      }
      if (sub == null && fields.subcategory != null) {
        sub = await database.getRelatingCategory(
          fields.subcategory!,
          onlySubCategories: true,
          mainCategoryPkMustBe: main.categoryPk,
        );
      }
      if (sub != null) return MainAndSubcategory(main: main, sub: sub);
    }
  }

  TransactionCategory? sub;
  if (fields.subcategoryPk != null) {
    sub = await database.getCategoryInstanceOrNull(fields.subcategoryPk!);
  }
  if (sub == null && fields.subcategory != null) {
    sub = await database.getRelatingCategory(
      fields.subcategory!,
      onlySubCategories: true,
    );
  }
  if (sub?.mainCategoryPk != null) {
    TransactionCategory? main = await database.getCategoryInstanceOrNull(
      sub!.mainCategoryPk!,
    );
    if (main != null) return MainAndSubcategory(main: main, sub: sub);
  }

  result.main = await findMain();
  if (result.main == null && fields.title != null) {
    TransactionAssociatedTitleWithCategory? foundTitle =
        (await database.getSimilarAssociatedTitles(
          title: fields.title!,
          limit: 1,
          ignoreDiacritics: false,
        )).firstOrNull;
    result.main = foundTitle?.category;
  }
  if (result.main == null && fields.fallbackCategory != null) {
    result.main = await database.getRelatingCategory(
      fields.fallbackCategory!,
      onlySubCategories: false,
    );
  }
  return result;
}

/// Finds an account by key, else by name. Names match exactly, then ignoring
/// case; without [strict], also as part of a name.
Future<TransactionWallet?> resolveLinkWallet({
  String? name,
  String? walletPk,
  bool strict = false,
}) async {
  if (name == null && walletPk == null) return null;
  if (strict) {
    return findLinkEntry(
      await database.getAllWallets(),
      key: walletPk,
      name: name,
      keyOf: (TransactionWallet wallet) => wallet.walletPk,
      nameOf: (TransactionWallet wallet) => wallet.name,
    );
  }
  TransactionWallet? wallet;
  if (walletPk != null) {
    wallet = await database.getWalletInstanceOrNull(walletPk);
  }
  if (wallet == null && name != null) {
    wallet = await database.getRelatingWallet(name);
  }
  return wallet;
}

/// Finds a budget by key, else by name, archived budgets last. With
/// [addableOnly] only manual budgets that are not shared count: the ones a
/// transaction can be added to.
Future<Budget?> resolveLinkBudget({
  String? name,
  String? budgetPk,
  bool addableOnly = true,
}) async {
  if (name == null && budgetPk == null) return null;
  List<Budget> budgets = await database.getAllBudgets();
  if (addableOnly) {
    budgets = budgets
        .where(
          (budget) => budget.addedTransactionsOnly && budget.sharedKey == null,
        )
        .toList();
  }
  return findLinkEntry(
    [...budgets.where((b) => !b.archived), ...budgets.where((b) => b.archived)],
    key: budgetPk,
    name: name,
    keyOf: (Budget budget) => budget.budgetPk,
    nameOf: (Budget budget) => budget.name,
  );
}

/// Finds a goal by key, else by name, archived goals last.
Future<Objective?> resolveLinkGoal({String? name, String? goalPk}) async {
  if (name == null && goalPk == null) return null;
  List<Objective> goals = await database.getAllObjectives(
    objectiveType: ObjectiveType.goal,
  );
  return findLinkEntry(
    [...goals.where((g) => !g.archived), ...goals.where((g) => g.archived)],
    key: goalPk,
    name: name,
    keyOf: (Objective goal) => goal.objectivePk,
    nameOf: (Objective goal) => goal.name,
  );
}

/// Whether a link's currency is one that Cashcaval has, or the user added.
bool isKnownLinkCurrency(String currency) =>
    currenciesJSON.containsKey(currency) ||
    (appStateSettings["customCurrencies"] as List? ?? const []).contains(currency);

/// Returns whether a link's currency can be used, and says so when it can't.
bool _checkLinkCurrency(LinkTransactionFields fields) {
  String? currency = fields.currency;
  if (currency == null || isKnownLinkCurrency(currency)) return true;
  _showNotFound("currency-not-found".tr(), currency.toUpperCase());
  return false;
}

/// Returns the transaction of a link with a `currency`: its amount is what was
/// paid, and the account's is `accountAmount`, or follows from the rate of the
/// day. Returns null when no rate is known.
Future<Transaction?> withLinkCurrency(
  Transaction transaction,
  LinkTransactionFields fields,
) async {
  TransactionWallet? account =
      await database.getWalletInstanceOrNull(transaction.walletFk);
  String? currency = fields.currency;
  String? accountCurrency = account?.currency;
  if (currency == null || accountCurrency == null || currency == accountCurrency) {
    return transaction;
  }
  if (fields.accountAmount != null) {
    return withTransactionCurrency(
      transaction,
      TransactionCurrency.withAmounts(
        originalAmount: transaction.amount,
        originalCurrency: currency,
        accountAmount: roundAmount(fields.accountAmount!, account!.decimals),
        source: AccountAmountSource.userAmount,
        decimals: account.decimals,
      ),
    );
  }
  try {
    if (await fetchMissingRatesOn(
        database, transaction.dateCreated, {currency, accountCurrency})) {
      currentDatedRates = await loadDatedRates(database);
    }
  } catch (e) {
    print("Error downloading the rate of a link's day: " + e.toString());
  }
  double? rate = accountRateOn(transaction.dateCreated,
      currency: currency, accountCurrency: accountCurrency);
  if (rate == null) return null;
  return withTransactionCurrency(
    transaction,
    TransactionCurrency.atRate(
      originalAmount: transaction.amount,
      originalCurrency: currency,
      rate: rate,
      decimals: account!.decimals,
    ),
  );
}

/// Inserts a resolved transaction, remembers its title with its category, and
/// returns the inserted row. Returns null, with a message, when its currency
/// has no known rate.
Future<Transaction?> saveLinkTransaction(
  ResolvedLinkTransaction resolved,
) async {
  Transaction? transaction = await withLinkCurrency(
    resolved.toTransaction(
      defaultWalletPk: appStateSettings["selectedWalletPk"] ?? "0",
    ),
    resolved.fields,
  );
  if (transaction == null) {
    _showNotFound(
      "payment-no-rate".tr(args: [resolved.fields.currency!.toUpperCase()]),
      null,
    );
    return null;
  }
  final int? rowId = await database.createOrUpdateTransaction(
    transaction,
    insert: true,
  );
  String title = resolved.fields.title ?? "";
  if (title != "" && resolved.category.main != null) {
    await addAssociatedTitles(title, resolved.category.main!);
  }
  if (rowId == null) return null;
  Transaction saved = await database.getTransactionFromRowId(rowId);
  // Cashcaval: the `#words` and `@words` of the note make tags and people.
  await database.transaction(() => linkNotes(database, [saved.transactionPk]));
  return saved;
}

// Supported parameters, in lower case (links may use any case): amount
// (positive is income), currency and accountAmount, title or name, note or notes, date or dateCreated,
// category, categoryPk, subcategory, subcategoryPk (none or - for no
// subcategory), FallbackCategory, account, wallet, walletPk, budget, budgetPk,
// goal, goalPk, categoryPolarity, JSON (a list of transactions) and
// messageToParse (debug). docs/automation-links.md lists them for users.

/// Adds the transaction [params] describe, asking for a category when no
/// parameter decides it. Returns the added transaction.
Future<Transaction?> processAddTransactionFromParams(
  BuildContext context,
  Map<String, String?> params,
) async {
  return (await _addTransactionNow(
    context,
    LinkTransactionFields.fromParams(normalizeLinkParams(params)),
    interactive: true,
  )).$2;
}

Future<(AppLinkOutcome, Transaction?)> _addTransactionNow(
  BuildContext context,
  LinkTransactionFields fields, {
  required bool interactive,
  Function(dynamic)? onDebug,
}) async {
  if (!_checkLinkCurrency(fields)) return (AppLinkOutcome.failed, null);
  ResolvedLinkTransaction resolved = await resolveLinkTransaction(fields);
  return _saveWithCategory(
    context,
    resolved,
    interactive: interactive,
    onDebug: onDebug,
  );
}

Future<(AppLinkOutcome, Transaction?)> _saveWithCategory(
  BuildContext context,
  ResolvedLinkTransaction resolved, {
  required bool interactive,
  Function(dynamic)? onDebug,
}) async {
  if (!resolved.hasCategory) {
    if (!interactive) return (AppLinkOutcome.deferred, null);
    if (!context.mounted) return (AppLinkOutcome.failed, null);
    resolved.category = await _pickCategoryForLink(context, resolved);
  }
  if (!resolved.hasCategory) {
    openSnackbar(
      SnackbarMessage(
        title: "category-not-selected".tr(),
        description: "all-transactions-require-a-category".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.warning_amber_outlined
            : Icons.warning_amber_rounded,
      ),
    );
    return (AppLinkOutcome.failed, null);
  }
  Transaction? added = await saveLinkTransaction(resolved);
  if (onDebug != null) onDebug(added);
  if (added == null) return (AppLinkOutcome.failed, null);
  flashTransaction(added.transactionPk);
  openSnackbar(
    SnackbarMessage(
      title: "added-transaction".tr(),
      description: await getTransactionLabel(added),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.post_add_outlined
          : Icons.post_add_rounded,
    ),
  );
  return (AppLinkOutcome.done, added);
}

// Adds each transaction of a JSON list. Without [interactive], a list in which
// any transaction needs the category picker waits whole, so none is added
// twice.
Future<AppLinkOutcome> _addJsonTransactions(
  BuildContext context,
  String jsonText, {
  required bool interactive,
  Function(dynamic)? onDebug,
}) async {
  List<Map<String, String>>? entries = parseLinkJsonTransactions(jsonText);
  if (entries == null) {
    _showJsonError();
    return AppLinkOutcome.failed;
  }
  List<ResolvedLinkTransaction> resolved = [
    for (Map<String, String> entry in entries)
      await resolveLinkTransaction(LinkTransactionFields.fromParams(entry)),
  ];
  if (!resolved.every((item) => _checkLinkCurrency(item.fields))) {
    return AppLinkOutcome.failed;
  }
  if (!interactive && resolved.any((item) => !item.hasCategory)) {
    return AppLinkOutcome.deferred;
  }
  for (ResolvedLinkTransaction item in resolved) {
    if (!context.mounted) return AppLinkOutcome.failed;
    await _saveWithCategory(
      context,
      item,
      interactive: interactive,
      onDebug: onDebug,
    );
  }
  return AppLinkOutcome.done;
}

Future<MainAndSubcategory> _pickCategoryForLink(
  BuildContext context,
  ResolvedLinkTransaction resolved,
) async {
  LinkTransactionFields fields = resolved.fields;
  AllWallets allWallets = Provider.of<AllWallets>(context, listen: false);
  String walletPk =
      resolved.wallet?.walletPk ?? appStateSettings["selectedWalletPk"];
  String title = fields.title ?? "";
  String note = fields.note ?? "";
  Future.delayed(Duration(milliseconds: 100), () {
    bottomSheetControllerGlobal.snapToExtent(0);
  });
  // Cashcaval: suggests a category for the link's title.
  CategoryAsk ask = CategoryAsk(
    title: title,
    amount: fields.amount,
    currency: fields.currency ?? allWallets.indexedByPk[walletPk]?.currency,
  );
  return pickWithSuggestion(ask, (suggester) => selectCategorySequence(
    context,
    suggester: suggester,
    selectedCategory: null,
    setSelectedCategory: (_) {},
    selectedSubCategory: null,
    setSelectedSubCategory: (_) {},
    selectedIncomeInitial: null,
    allowReorder: false,
    extraWidgetBefore: Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 18),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.start,
        children: [
          Expanded(
            child: TableEntry(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
              firstEntry: [
                convertToMoney(
                  // The link names the amount of a new transaction.
                  allWallets.unhidden,
                  fields.amount ?? 0,
                  currencyKey: fields.currency ??
                      allWallets.indexedByPk[walletPk]?.currency,
                  decimals: fields.currency != null
                      ? 2
                      : allWallets.indexedByPk[walletPk]?.decimals,
                ),
                if (fields.date != null) getWordedDate(fields.date!),
                if (title != "") title,
                if (note != "") note,
                if (resolved.wallet != null) resolved.wallet!.name,
              ],
              headers: [
                "amount".tr(),
                if (fields.date != null) "date".tr(),
                if (title != "") "title".tr(),
                if (note != "") "note".tr(),
                if (resolved.wallet != null) "account".tr(),
              ],
            ),
          ),
        ],
      ),
    ),
  ));
}

Future<void> _openAddTransactionPage(
  BuildContext context,
  LinkTransactionFields fields,
) async {
  if (!_checkLinkCurrency(fields)) return;
  ResolvedLinkTransaction resolved = await resolveLinkTransaction(fields);
  // Add a delay so the keyboard can focus
  await Future.delayed(Duration(milliseconds: 50), () async {
    if (!context.mounted) return;
    await pushRoute(
      context,
      AddTransactionPage(
        routesToPopAfterDelete: RoutesToPopAfterDelete.None,
        selectedAmount: fields.amount,
        selectedOriginalCurrency: fields.currency,
        selectedAccountAmount: fields.accountAmount,
        useCategorySelectedIncome: fields.categoryPolarity,
        selectedCategory: resolved.category.main,
        selectedSubCategory: resolved.category.sub,
        selectedWallet: resolved.wallet,
        selectedDate: fields.date,
        dateFromLink: fields.date != null,
        selectedTitle: fields.title,
        selectedNotes: fields.note,
        selectedBudget: resolved.budget,
        selectedObjective: resolved.goal,
        startInitialAddTransactionSequence: fields.prompt,
      ),
    );
  });
}

Future<AppLinkOutcome> _openTransferPage(
  BuildContext context,
  LinkTransferFields fields,
) async {
  TransactionWallet? from = await resolveLinkWallet(
    name: fields.accountFrom,
    walletPk: fields.walletFromPk,
  );
  TransactionWallet? to = await resolveLinkWallet(
    name: fields.accountTo,
    walletPk: fields.walletToPk,
  );
  TransactionWallet? source =
      from ??
      (context.mounted
          ? Provider.of<AllWallets>(
              context,
              listen: false,
            ).indexedByPk[appStateSettings["selectedWalletPk"]]
          : null);
  ({double? amount, double? rate}) amounts = linkTransferAmounts(
    amountFrom: fields.amountFrom,
    amountTo: fields.amountTo,
    defaultRate: source == null || to == null
        ? null
        : defaultTransferRate(source.currency, to.currency),
    differentCurrencies:
        source != null && to != null && source.currency != to.currency,
    sourceDecimals: source?.decimals ?? 2,
  );
  List<TransferFee> fees = [];
  if ((fields.fee ?? 0) != 0) {
    MainAndSubcategory category = await resolveLinkCategory(
      LinkTransactionFields(
        category: fields.feeCategory,
        categoryPk: fields.feeCategory,
      ),
    );
    (String, String?)? last =
        category.main == null ? await lastFeeCategory(database) : null;
    fees.add(
      TransferFee(
        amount: fields.fee!,
        categoryPk: category.main?.categoryPk ?? last?.$1,
        subCategoryPk: category.sub?.categoryPk ?? last?.$2,
      ),
    );
  }
  if (!context.mounted) return AppLinkOutcome.failed;
  openTransferBalancePage(
    context,
    walletFrom: from,
    initialWalletTo: to,
    initialAmount: amounts.amount,
    initialRate: amounts.rate,
    initialDate: fields.date,
    initialTitle: fields.title,
    initialSourceFees: fees,
  );
  return AppLinkOutcome.done;
}

// Finds the account a correction names, matching names exactly or ignoring
// case only. Without a named account it is the primary account. Shows a
// snackbar and returns null when the named account does not exist.
Future<TransactionWallet?> _correctionWallet(
  LinkCorrectionFields fields,
) async {
  if (!fields.namesAccount) {
    return database.getWalletInstanceOrNull(
      appStateSettings["selectedWalletPk"] ?? "0",
    );
  }
  TransactionWallet? wallet = await resolveLinkWallet(
    name: fields.account,
    walletPk: fields.walletPk,
    strict: true,
  );
  if (wallet == null) {
    _showNotFound("account-not-found".tr(), fields.account ?? fields.walletPk);
  }
  return wallet;
}

Future<AppLinkOutcome> _correctBalanceNow(
  BuildContext context,
  LinkCorrectionFields fields, {
  required bool fromAutomation,
  Function(dynamic)? onDebug,
}) async {
  if (fields.newTotal == null) {
    if (fromAutomation) return AppLinkOutcome.failed;
    return _openCorrectBalancePage(context, fields);
  }
  TransactionWallet? wallet = await _correctionWallet(fields);
  if (wallet == null) return AppLinkOutcome.failed;
  double currentTotal =
      await database.watchTotalOfWalletNoConversion(wallet.walletPk).first ?? 0;
  double? difference = linkCorrectionDifference(
    currentTotal,
    fields.newTotal!,
    wallet.decimals,
  );
  if (onDebug != null) onDebug(difference);
  if (!context.mounted) return AppLinkOutcome.failed;
  await correctWalletBalance(
    context,
    difference,
    fields.newTotal!,
    wallet,
    fields.date,
    (fields.title ?? "").trim(),
    methodAdded: MethodAdded.appLink,
  );
  return AppLinkOutcome.done;
}

Future<AppLinkOutcome> _openCorrectBalancePage(
  BuildContext context,
  LinkCorrectionFields fields,
) async {
  TransactionWallet? wallet = await _correctionWallet(fields);
  if (wallet == null || !context.mounted) return AppLinkOutcome.failed;
  pushRoute(
    context,
    CorrectBalancePage(
      wallet: wallet,
      initialNewTotal: fields.newTotal,
      initialDate: fields.date,
      initialTitle: fields.title,
    ),
  );
  return AppLinkOutcome.done;
}

Future<void> processMessageToParse(
  BuildContext context,
  Map<String, String?> params,
) async {
  String message =
      (params["messagetoparse"] ?? params["messageToParse"] ?? "").toString();
  NotificationDrainResult result = await importManualNotification(
    database,
    message,
    deviceId: clientID,
    failures: notificationFailures,
    diagnostics: FileNotificationDiagnostics(),
    package: params["package"],
    title: params["title"] ?? "",
    postTime: parseLinkDate(
      params["date"] ?? params["datecreated"] ?? params["dateCreated"],
    ),
  );
  openSnackbar(
    SnackbarMessage(
      title: result.read > 0
          ? "notification-message-read".tr()
          : "notification-message-not-read".tr(),
      description: result.read > 0 ? null : message,
    ),
  );
}
