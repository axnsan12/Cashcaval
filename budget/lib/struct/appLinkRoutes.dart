import 'dart:convert';

import 'package:budget/struct/commonDateFormats.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:intl/intl.dart';

/// The host of Cashcaval's links: `https://cashcaval.cvjd.me/<route>?<parameters>`.
const String cashcavalLinkHost = "cashcaval.cvjd.me";

/// The longest link the automation receiver accepts, in characters. The
/// Android receiver applies the same limit.
const int maxAutomationLinkLength = 32768;

/// The most transactions one `JSON` parameter may hold in an automation link.
const int maxLinkJsonTransactions = 50;

/// The longest value one parameter of an automation link may hold, in
/// characters.
const int maxLinkValueLength = 4000;

/// The largest absolute amount a link may carry. The database caps amounts at
/// the same value.
const double maxLinkAmount = 999999999999;

/// The routes Cashcaval answers. Each name is the first path segment of a link,
/// spelled as in Cashew's links.
enum AppLinkRoute {
  addTransaction,
  addTransactionRoute,
  addTransactionPage,
  addTransferRoute,
  addTransferPage,
  correctTotalBalance,
  correctTotalBalanceRoute,
  addBudgetPage,
  searchTransactionsPage,
  notificationSettingsPage,
  allSpendingPage,
  allSpendingPageNetWorthFiltered,
  budgetPage,
  transactionPage,
  upcomingOverdueTransactionsPage,
  walletPage,
}

/// The routes the automation receiver accepts: the ones that write data
/// without opening a page.
const Set<AppLinkRoute> automationRoutes = {
  AppLinkRoute.addTransaction,
  AppLinkRoute.correctTotalBalance,
};

/// The parameters of one transaction, in lower case. Links may spell them in
/// any case.
const Set<String> transactionLinkParams = {
  "amount",
  "title",
  "name",
  "note",
  "notes",
  "category",
  "categorypk",
  "subcategory",
  "subcategorypk",
  "fallbackcategory",
  "account",
  "wallet",
  "walletpk",
  "budget",
  "budgetpk",
  "goal",
  "goalpk",
  "date",
  "datecreated",
  "categorypolarity",
};

/// The parameters of a balance correction, in lower case.
const Set<String> correctionLinkParams = {
  "amount",
  "account",
  "wallet",
  "walletpk",
  "title",
  "name",
  "date",
  "datecreated",
};

/// How running a link ended.
enum AppLinkOutcome {
  /// The link ran.
  done,

  /// The link needs the user, for example to pick a category, and waits until
  /// Cashcaval is in front.
  deferred,

  /// The link could not run, for example because its account does not exist.
  failed,
}

/// A parsed Cashcaval link: its route and its query parameters.
class AppLink {
  const AppLink(this.route, this.params, {this.extraPath = const []});

  final AppLinkRoute route;

  /// The query parameters, keyed in lower case.
  final Map<String, String> params;

  /// The path segments after the route, such as `intelligence` in
  /// `/addTransaction/intelligence`.
  final List<String> extraPath;

  /// Returns the first of [keys] that holds a non-blank value, as written.
  String? text(List<String> keys) => linkText(params, keys);

  /// Returns the first of [keys] that holds a non-blank value, trimmed.
  String? name(List<String> keys) => linkName(params, keys);
}

/// Returns the first of [keys] in [params] that holds a non-blank value, as
/// written.
String? linkText(Map<String, String> params, List<String> keys) {
  for (String key in keys) {
    String? value = params[key];
    if (value != null && value.trim().isNotEmpty) return value;
  }
  return null;
}

/// Returns the first of [keys] in [params] that holds a non-blank value,
/// trimmed.
String? linkName(Map<String, String> params, List<String> keys) =>
    linkText(params, keys)?.trim();

/// Puts parameter names in lower case and drops parameters without a value.
Map<String, String> normalizeLinkParams(Map<String, String?> params) {
  Map<String, String> result = {};
  params.forEach((key, value) {
    if (value != null) result[key.trim().toLowerCase()] = value;
  });
  return result;
}

/// Decodes [value] once more. `Uri.queryParameters` has decoded it already;
/// links whose values were encoded twice rely on this second pass, as in
/// Cashew. Returns [value] unchanged when it holds a stray "%".
String decodeLinkValue(String value) {
  try {
    return Uri.decodeComponent(value);
  } catch (e) {
    return value;
  }
}

/// Returns whether [uri] is an https link on Cashcaval's host.
bool isCashcavalLinkHost(Uri uri) =>
    uri.scheme.toLowerCase() == "https" &&
    uri.host.toLowerCase() == cashcavalLinkHost;

/// Parses a Cashcaval link. Returns null when [uri] is not an https link on
/// Cashcaval's host, or when its first path segment names no route. With
/// [anyHost] (the web build, which reads its own address) the host is not
/// checked. [basePath] is the path the web build is served from, such as
/// `/app/`: when the link's path starts with it, the route is the segment
/// after it.
AppLink? parseCashcavalLink(Uri uri, {bool anyHost = false, String basePath = "/"}) {
  if (!anyHost && !isCashcavalLinkHost(uri)) return null;
  List<String> segments = uri.pathSegments
      .where((segment) => segment.isNotEmpty)
      .toList();
  List<String> base =
      basePath.split("/").where((segment) => segment.isNotEmpty).toList();
  if (base.isNotEmpty &&
      segments.length >= base.length &&
      List.generate(base.length, (i) => segments[i] == base[i]).every((same) => same)) {
    segments = segments.sublist(base.length);
  }
  if (segments.isEmpty) return null;
  AppLinkRoute? route = AppLinkRoute.values.asNameMap()[segments.first];
  if (route == null) return null;
  Map<String, String> params = {};
  try {
    uri.queryParameters.forEach((key, value) {
      params[key.trim().toLowerCase()] = decodeLinkValue(value);
    });
  } catch (e) {
    return null;
  }
  return AppLink(route, params, extraPath: segments.sublist(1));
}

/// Returns the key of the file that a link from a note names
/// (docs/features/storage.md §8), such as `https://cashcaval.cvjd.me/file#<key>`,
/// or null for any other link. [anyHost] and [basePath] are those of
/// [parseCashcavalLink].
String? fileKeyOfAppLink(Uri uri, {bool anyHost = false, String basePath = "/"}) {
  if (!anyHost && !isCashcavalLinkHost(uri)) return null;
  if (uri.path != "/file" && uri.path != "${basePath}file") return null;
  return fileKeyOfLink(fileLinkOf(uri.fragment));
}

/// Parses a link amount. Returns null for a missing, blank, unreadable,
/// infinite or out-of-range value.
double? parseLinkAmount(String? raw) {
  if (raw == null) return null;
  double? value = double.tryParse(raw.trim());
  if (value == null || !value.isFinite || value.abs() > maxLinkAmount) {
    return null;
  }
  return value;
}

/// Parses true, false, 1, 0, yes or no, in any case. Returns null for
/// anything else.
bool? parseLinkBool(String? raw) {
  switch (raw?.trim().toLowerCase()) {
    case "true" || "1" || "yes":
      return true;
    case "false" || "0" || "no":
      return false;
    default:
      return null;
  }
}

/// Parses a link date: ISO 8601 first, then Cashcaval's common date formats,
/// strictly, so a day above 12 never reads as a month. Keeps the written
/// wall-clock time and drops any time zone offset. Returns null for a
/// missing, blank or unreadable value.
DateTime? parseLinkDate(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  String text = raw.trim();
  DateTime? parsed = DateTime.tryParse(text);
  if (parsed != null) {
    return DateTime(
      parsed.year,
      parsed.month,
      parsed.day,
      parsed.hour,
      parsed.minute,
      parsed.second,
    );
  }
  for (String format in getCommonDateFormats()) {
    try {
      DateTime value = DateFormat(format, "en_US").parseStrict(text);
      if (value.year >= 1500) return value;
    } catch (e) {
      // Tries the next format.
    }
  }
  return null;
}

/// Returns whether a subcategory value asks for no subcategory: "none" or "-".
bool isNoSubcategoryValue(String? value) {
  String? text = value?.trim().toLowerCase();
  return text == "none" || text == "-";
}

/// Reads the transactions of a `JSON` parameter, shaped
/// `{"transactions": [{...}, ...]}`. Puts each entry's keys in lower case,
/// turns its values into text and drops null values. Returns null when the
/// text is not that shape.
List<Map<String, String>>? parseLinkJsonTransactions(String text) {
  dynamic data;
  try {
    data = json.decode(text);
  } catch (e) {
    return null;
  }
  if (data is! Map || data["transactions"] is! List) return null;
  List<Map<String, String>> result = [];
  for (dynamic entry in data["transactions"]) {
    if (entry is! Map) return null;
    Map<String, String> fields = {};
    for (MapEntry<dynamic, dynamic> field in entry.entries) {
      if (field.value == null) continue;
      if (field.value is Map || field.value is List) return null;
      fields[field.key.toString().trim().toLowerCase()] = field.value
          .toString();
    }
    result.add(fields);
  }
  return result;
}

/// The transaction a link describes, read from its parameters without the
/// database.
class LinkTransactionFields {
  const LinkTransactionFields({
    this.amount,
    this.currency,
    this.accountAmount,
    this.title,
    this.note,
    this.category,
    this.categoryPk,
    this.subcategory,
    this.subcategoryPk,
    this.noSubcategory = false,
    this.fallbackCategory,
    this.account,
    this.walletPk,
    this.budget,
    this.budgetPk,
    this.goal,
    this.goalPk,
    this.date,
    this.categoryPolarity = false,
    this.prompt = true,
  });

  /// Reads the fields from parameters keyed in lower case.
  factory LinkTransactionFields.fromParams(Map<String, String> params) {
    bool noSubcategory = isNoSubcategoryValue(params["subcategory"]);
    return LinkTransactionFields(
      amount: parseLinkAmount(params["amount"]),
      currency: linkText(params, ["currency"])?.trim().toLowerCase(),
      accountAmount: parseLinkAmount(params["accountamount"]),
      title: linkText(params, ["title", "name"]),
      note: linkText(params, ["note", "notes"]),
      category: linkName(params, ["category"]),
      categoryPk: linkName(params, ["categorypk"]),
      subcategory: noSubcategory ? null : linkName(params, ["subcategory"]),
      subcategoryPk: noSubcategory ? null : linkName(params, ["subcategorypk"]),
      noSubcategory: noSubcategory,
      fallbackCategory: linkName(params, ["fallbackcategory"]),
      account: linkName(params, ["account", "wallet"]),
      walletPk: linkName(params, ["walletpk"]),
      budget: linkName(params, ["budget"]),
      budgetPk: linkName(params, ["budgetpk"]),
      goal: linkName(params, ["goal"]),
      goalPk: linkName(params, ["goalpk"]),
      date: parseLinkDate(linkText(params, ["date", "datecreated"])),
      categoryPolarity: parseLinkBool(params["categorypolarity"]) ?? false,
      prompt: parseLinkBool(params["prompt"]) ?? true,
    );
  }

  /// The signed amount: positive for income, negative for an expense. Null
  /// when the link has none or it is unreadable.
  final double? amount;

  /// The lower-case code of the currency that [amount] was paid in, when it isn't the account's.
  final String? currency;

  /// What the account was charged for a payment in [currency]. Without it, the rate of the day decides.
  final double? accountAmount;
  final String? title;
  final String? note;

  /// A main category's name.
  final String? category;
  final String? categoryPk;

  /// A subcategory's name.
  final String? subcategory;
  final String? subcategoryPk;

  /// Whether the link asks for no subcategory (`subcategory=none` or `-`).
  final bool noSubcategory;

  /// A main category's name, used when no other parameter decides the
  /// category.
  final String? fallbackCategory;

  /// An account's name.
  final String? account;
  final String? walletPk;

  /// A manual (added-only) budget's name.
  final String? budget;
  final String? budgetPk;

  /// A goal's name.
  final String? goal;
  final String? goalPk;
  final DateTime? date;

  /// Whether the category's type decides income or expense instead of the
  /// amount's sign.
  final bool categoryPolarity;

  /// Whether the add page runs the initial input prompts.
  final bool prompt;
}

/// The transfer an `addTransferRoute` link describes.
class LinkTransferFields {
  const LinkTransferFields({
    this.accountFrom,
    this.walletFromPk,
    this.accountTo,
    this.walletToPk,
    this.amountFrom,
    this.amountTo,
    this.title,
    this.date,
    this.fee,
    this.feeCategory,
  });

  /// Reads the fields from parameters keyed in lower case.
  factory LinkTransferFields.fromParams(Map<String, String> params) {
    return LinkTransferFields(
      accountFrom: linkName(params, ["accountfrom", "walletfrom"]),
      walletFromPk: linkName(params, ["walletfrompk"]),
      accountTo: linkName(params, ["accountto", "walletto"]),
      walletToPk: linkName(params, ["wallettopk"]),
      amountFrom: parseLinkAmount(linkText(params, ["amountfrom", "amount"]))
          ?.abs(),
      amountTo: parseLinkAmount(params["amountto"])?.abs(),
      title: linkText(params, ["title", "name"]),
      date: parseLinkDate(linkText(params, ["date", "datecreated"])),
      fee: parseLinkAmount(params["fee"])?.abs(),
      feeCategory: linkName(params, ["feecategory"]),
    );
  }

  final String? accountFrom;
  final String? walletFromPk;
  final String? accountTo;
  final String? walletToPk;

  /// The amount leaving the source account, in its currency.
  final double? amountFrom;

  /// The amount reaching the destination account, in its currency.
  final double? amountTo;
  final String? title;
  final DateTime? date;

  /// The fee that the source account pays on top, in its currency.
  final double? fee;

  /// The name or the key of the fee's category. Without one, the fee gets the category of the last fee.
  final String? feeCategory;
}

/// Works out the Transfer page's amount, in the source currency, and its rate
/// from a link's [amountFrom] and [amountTo]. With both amounts and two
/// currencies their ratio becomes the rate. With only [amountTo], the amount
/// is [amountTo] at [defaultRate] (the known rate from source to destination),
/// or [amountTo] itself when no rate is known.
({double? amount, double? rate}) linkTransferAmounts({
  double? amountFrom,
  double? amountTo,
  double? defaultRate,
  bool differentCurrencies = false,
  int sourceDecimals = 2,
}) {
  double? from = amountFrom?.abs();
  double? to = amountTo?.abs();
  if (from != null && from > 0) {
    double? rate = differentCurrencies && to != null && to > 0
        ? to / from
        : null;
    return (amount: from, rate: rate);
  }
  if (to != null && to > 0) {
    if (defaultRate != null && defaultRate > 0) {
      num factor = 1;
      for (int i = 0; i < sourceDecimals; i++) factor *= 10;
      return (amount: (to / defaultRate * factor).round() / factor, rate: null);
    }
    return (amount: to, rate: null);
  }
  return (amount: null, rate: null);
}

/// The balance correction a `correctTotalBalance` link describes.
class LinkCorrectionFields {
  const LinkCorrectionFields({
    this.account,
    this.walletPk,
    this.newTotal,
    this.title,
    this.date,
  });

  /// Reads the fields from parameters keyed in lower case.
  factory LinkCorrectionFields.fromParams(Map<String, String> params) {
    return LinkCorrectionFields(
      account: linkName(params, ["account", "wallet"]),
      walletPk: linkName(params, ["walletpk"]),
      newTotal: parseLinkAmount(params["amount"]),
      title: linkText(params, ["title", "name"]),
      date: parseLinkDate(linkText(params, ["date", "datecreated"])),
    );
  }

  /// An account's name. Without it and [walletPk] the primary account is
  /// corrected.
  final String? account;
  final String? walletPk;

  /// The account's correct total (the `amount` parameter).
  final double? newTotal;
  final String? title;
  final DateTime? date;

  bool get namesAccount => account != null || walletPk != null;
}

/// Returns the difference a correction to [newTotal] adds to an account whose
/// total is [currentTotal], rounded to [decimals]. Returns null when the
/// total already matches.
double? linkCorrectionDifference(
  double currentTotal,
  double newTotal,
  int decimals,
) {
  num factor = 1;
  for (int i = 0; i < decimals; i++) factor *= 10;
  double difference = ((newTotal - currentTotal) * factor).round() / factor;
  if (difference == 0) return null;
  return difference;
}

/// Returns the first of [items] whose key is [key], else the first whose name
/// is [name], first exactly, then ignoring case and surrounding spaces.
T? findLinkEntry<T>(
  Iterable<T> items, {
  String? key,
  String? name,
  required String Function(T item) keyOf,
  required String Function(T item) nameOf,
}) {
  if (key != null) {
    for (T item in items) {
      if (keyOf(item) == key) return item;
    }
  }
  if (name != null) {
    for (T item in items) {
      if (nameOf(item) == name) return item;
    }
    String wanted = name.trim().toLowerCase();
    for (T item in items) {
      if (nameOf(item).trim().toLowerCase() == wanted) return item;
    }
  }
  return null;
}

/// The result of checking a link sent to the automation receiver.
class AutomationLinkCheck {
  const AutomationLinkCheck.accepted(AppLink this.link) : reason = null;
  const AutomationLinkCheck.rejected(String this.reason) : link = null;

  final AppLink? link;

  /// Why the link was rejected, for the log. It names the caller's own input
  /// only, never data from Cashcaval.
  final String? reason;

  bool get isAccepted => link != null;
}

/// Checks a link sent to the automation receiver. Accepts only the routes that
/// need no page: `addTransaction`, with one transaction or a `JSON` list, and
/// `correctTotalBalance`. Each transaction and correction needs a valid
/// amount. Unknown parameters, unreadable dates and values over
/// [maxLinkValueLength] are rejected.
AutomationLinkCheck checkAutomationLink(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return AutomationLinkCheck.rejected("missing link");
  }
  if (raw.length > maxAutomationLinkLength) {
    return AutomationLinkCheck.rejected("link too long");
  }
  Uri? uri = Uri.tryParse(raw.trim());
  if (uri == null ||
      !isCashcavalLinkHost(uri) ||
      uri.userInfo.isNotEmpty ||
      (uri.hasPort && uri.port != 443)) {
    return AutomationLinkCheck.rejected("not a Cashcaval link");
  }
  AppLink? link = parseCashcavalLink(uri);
  if (link == null ||
      !automationRoutes.contains(link.route) ||
      link.extraPath.isNotEmpty) {
    return AutomationLinkCheck.rejected("unsupported action");
  }
  String? problem = link.route == AppLinkRoute.addTransaction
      ? _checkAutomationTransactions(link.params)
      : _checkAutomationFields(link.params, correctionLinkParams);
  if (problem != null) return AutomationLinkCheck.rejected(problem);
  return AutomationLinkCheck.accepted(link);
}

String? _checkAutomationTransactions(Map<String, String> params) {
  String? jsonText = params["json"];
  if (jsonText == null) {
    return _checkAutomationFields(params, transactionLinkParams);
  }
  if (params.length > 1) {
    return "JSON cannot be combined with other parameters";
  }
  List<Map<String, String>>? entries = parseLinkJsonTransactions(jsonText);
  if (entries == null) return "invalid JSON";
  if (entries.isEmpty) return "JSON holds no transactions";
  if (entries.length > maxLinkJsonTransactions) return "too many transactions";
  for (int i = 0; i < entries.length; i++) {
    String? problem = _checkAutomationFields(entries[i], transactionLinkParams);
    if (problem != null) {
      return "transaction " + (i + 1).toString() + ": " + problem;
    }
  }
  return null;
}

String? _checkAutomationFields(
  Map<String, String> params,
  Set<String> allowed,
) {
  for (MapEntry<String, String> param in params.entries) {
    if (!allowed.contains(param.key)) {
      String key = param.key.length > 40
          ? param.key.substring(0, 40) + "…"
          : param.key;
      return "unknown parameter: " + key;
    }
    if (param.value.length > maxLinkValueLength) {
      return "value too long: " + param.key;
    }
  }
  if (parseLinkAmount(params["amount"]) == null) {
    return "missing or invalid amount";
  }
  String? date = linkText(params, ["date", "datecreated"]);
  if (date != null && parseLinkDate(date) == null) return "invalid date";
  if (params.containsKey("categorypolarity") &&
      parseLinkBool(params["categorypolarity"]) == null) {
    return "invalid categoryPolarity";
  }
  return null;
}

/// Runs queued automation [links] in order with [run] and returns the ones to
/// keep for later: those [run] deferred. Rejected links and links that fail
/// are dropped; [onRejected] receives each rejection's reason.
Future<List<String>> runAutomationLinks(
  List<String> links,
  Future<AppLinkOutcome> Function(AppLink link) run, {
  void Function(String reason)? onRejected,
}) async {
  List<String> keep = [];
  for (String raw in links) {
    AutomationLinkCheck check = checkAutomationLink(raw);
    if (!check.isAccepted) {
      onRejected?.call(check.reason ?? "");
      continue;
    }
    AppLinkOutcome outcome;
    try {
      outcome = await run(check.link!);
    } catch (e) {
      onRejected?.call("failed: " + e.toString());
      outcome = AppLinkOutcome.failed;
    }
    if (outcome == AppLinkOutcome.deferred) keep.add(raw);
  }
  return keep;
}
