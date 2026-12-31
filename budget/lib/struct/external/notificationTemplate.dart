import 'dart:convert';
import 'dart:math';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/notificationText.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:crypto/crypto.dart';

// Notification templates (docs/features/notification-templates.md): what a bank app's notification
// says, read into a ParsedRow. Two kinds exist:
//
// - "marked": a pattern that notificationMarks.dart writes from the words the user marked in a sample;
// - "delimiters": a configuration converted from Cashew, which cuts the title and the amount out of
//   Cashew's message format by the text before and after each.
//
// A template's "contains" filter tells transactions from other notifications (login codes, offers).
// A notification that passes the filter but yields no amount or merchant is a parse failure, which
// the source keeps as a sample (EA-35).

// A notification as the listener stored it.
class CapturedNotification {
  const CapturedNotification({
    required this.id,
    required this.package,
    required this.postTime,
    this.key = "",
    this.title = "",
    this.text = "",
  });

  factory CapturedNotification.fromMap(Map<Object?, Object?> map) => CapturedNotification(
        id: (map["id"] ?? "${map["key"]}@${map["postTime"]}").toString(),
        key: (map["key"] ?? "").toString(),
        package: (map["package"] ?? "").toString(),
        postTime: DateTime.fromMillisecondsSinceEpoch((map["postTime"] as num?)?.toInt() ?? 0),
        title: (map["title"] ?? "").toString(),
        text: (map["text"] ?? "").toString(),
      );

  final String id;
  final String key;
  final String package;
  final DateTime postTime;
  final String title;
  final String text;

  Map<String, Object?> toMap() => {
        "id": id,
        "key": key,
        "package": package,
        "postTime": postTime.millisecondsSinceEpoch,
        "title": title,
        "text": text,
      };

  // The text that marked templates read: the title on the first line when there is one, then the
  // text.
  String get message => title.trim().isEmpty ? text : "${title.trim()}\n$text";

  // The message as Cashew built it, which converted Cashew configurations cut their fields from.
  String get cashewMessage =>
      "Package name: $package\nNotification removed: false\n\n----\n\n"
      "Notification Title: $title\n\nNotification Content: $text";

  // The row's source reference (§7.1.2): a hash of the app, title and text, and the post time
  // rounded down to 10 minutes, so a notification that Android posts again makes no second row.
  String get sourceRef {
    String hash = sha256.convert(utf8.encode(jsonEncode([package, title, text]))).toString();
    int slot = postTime.millisecondsSinceEpoch ~/ const Duration(minutes: 10).inMilliseconds;
    return "n:$hash@${slot * 10}";
  }
}

// An amount that a payment can also print, such as the one in the currency it was paid in: its text with the sign and the
// currency, and the currency alone.
typedef PrintedAmount = ({String text, String? currency});
typedef OptionalPlace = ({int start, int end, PrintedAmount printed});

// What a template read from one notification.
class NotificationParse {
  const NotificationParse({
    this.amount,
    this.currency,
    this.merchant,
    this.card,
    this.credit = false,
    this.problem,
    this.printedAmount,
    this.printedCurrency,
    this.decimalSeparator = "auto",
    this.originalAmount,
    this.originalCurrency,
    this.printedOriginal,
    this.balance,
    this.balanceCurrency,
    this.printedBalance,
  });

  // The unsigned amount, as printed.
  final double? amount;
  // The printed currency. A sign that several currencies share, such as "$", is the one it stands for when the account
  // isn't known. `inAccount` gives the one that it means to an account.
  final String? currency;
  // The shop or person. Null when the template marks none.
  final String? merchant;
  // The card, as printed: usually its last digits, or its name.
  final String? card;
  // Whether money came in: a credit word appeared, or the amount carried a "+".
  final bool credit;
  // Why the notification couldn't be read. Null when it was read.
  final NotificationParseProblem? problem;

  // The amount and its currency as the text has them. Null in a parse that was made without a text.
  final String? printedAmount;
  final String? printedCurrency;
  final String decimalSeparator;

  // The unsigned amount in the currency that the payment was made in, when the text prints it beside the amount and it can
  // be read.
  final double? originalAmount;
  final String? originalCurrency;
  final PrintedAmount? printedOriginal;

  // The account's balance after the payment, with its sign, when the text prints it and it can be read. The currency is
  // null where the text names none.
  final double? balance;
  final String? balanceCurrency;
  final PrintedAmount? printedBalance;

  bool get ok => problem == null;
  bool get isTransaction => problem != NotificationParseProblem.filtered;

  // The amount with its sign: money out is negative.
  double? get signedAmount => _signed(amount);
  double? get signedOriginal => _signed(originalAmount);
  double? _signed(double? amount) => amount == null ? null : (credit ? amount.abs() : -amount.abs());

  // Whether it names a currency, also when nobody can tell which one, as with "kr".
  bool get namesCurrency => currency != null || isUnclearCurrency(printedCurrency);

  // Whether it names the currency of an account.
  bool isIn(String accountCurrency) =>
      notificationCurrency(printedCurrency ?? currency, account: accountCurrency) == accountCurrency.toLowerCase();

  // Returns what it says to an account in `accountCurrency`: "$24.50" is in Canadian dollars there when the account is,
  // and "paid 4.500" is four and a half when the account's amounts have three decimals. It has a problem when the
  // account can't tell the currency or the amount.
  NotificationParse inAccount(String accountCurrency) {
    if (!ok || (printedAmount == null && printedCurrency == null)) return this;
    String? own = printedCurrency == null ? currency : notificationCurrency(printedCurrency, account: accountCurrency);
    double? read = printedAmount == null
        ? amount
        : parseNotificationAmount(
            printedAmount!,
            decimalSeparator: decimalSeparator,
            currency: own ?? accountCurrency.toLowerCase(),
          )?.abs();
    String account = accountCurrency.toLowerCase();
    double? originalAmount;
    String? originalCurrency;
    if (printedOriginal case PrintedAmount original) {
      double? as(String currency) =>
          parseNotificationAmount(original.text, decimalSeparator: decimalSeparator, currency: currency)?.abs();
      if (own == null || own == account) {
        // It is in another currency than the account's. So "$" beside an amount in Canadian dollars is the US dollar.
        String? other = notificationCurrency(original.currency);
        if (other != null && other != account) (originalAmount, originalCurrency) = (as(other), other);
      } else if (notificationCurrency(original.currency, account: accountCurrency) == account && as(account) != null) {
        // The text prints both, and this one is the account's.
        (originalAmount, originalCurrency) = (read, own);
        (read, own) = (as(account), account);
      }
      if (originalAmount == null || originalAmount == 0) (originalAmount, originalCurrency) = (null, null);
    }
    String? balanceCurrency = notificationCurrency(printedBalance?.currency, account: accountCurrency);
    double? balance = printedBalance == null || isUnclearCurrency(printedBalance!.currency, account: accountCurrency)
        ? null
        : parseNotificationAmount(
            printedBalance!.text,
            decimalSeparator: decimalSeparator,
            currency: balanceCurrency ?? account,
          );
    return NotificationParse(
      amount: read,
      currency: own,
      merchant: merchant,
      card: card,
      credit: credit,
      problem: isUnclearCurrency(printedCurrency, account: accountCurrency)
          ? NotificationParseProblem.unclearCurrency
          : (read == null ? NotificationParseProblem.noAmount : null),
      printedAmount: printedAmount,
      printedCurrency: printedCurrency,
      decimalSeparator: decimalSeparator,
      originalAmount: originalAmount,
      originalCurrency: originalCurrency,
      printedOriginal: printedOriginal,
      balance: balance,
      balanceCurrency: balance == null ? null : balanceCurrency,
      printedBalance: printedBalance,
    );
  }

  // Returns the balance when it is in the currency of the account, which it is where the text names none.
  double? balanceIn(String accountCurrency) =>
      balanceCurrency == null || balanceCurrency == accountCurrency.toLowerCase() ? balance : null;
}

enum NotificationParseProblem {
  // The "contains" filter left it out: not a transaction.
  filtered,
  // It passed the filter, but the pattern didn't match it.
  noMatch,
  noAmount,
  noMerchant,
  // The printed currency can be one of several, and the account has none of them.
  unclearCurrency,
}

abstract class NotificationTemplate {
  const NotificationTemplate({
    this.contains = const [],
    this.creditWords = const [],
    this.defaultCategoryFk,
  });

  // Reads a template's stored definition. Returns null for a definition of an unknown type.
  static NotificationTemplate? fromDefinition(Map<String, Object?> definition) {
    switch (definition["type"]) {
      case "marked":
        return MarkedNotificationTemplate.fromDefinition(definition);
      case "delimiters":
        return DelimiterNotificationTemplate.fromDefinition(definition);
    }
    return null;
  }

  // Every entry must appear in the notification. Case and the kind of space don't matter.
  final List<String> contains;
  // Words that mean money came in, such as "received" or "refund".
  final List<String> creditWords;
  final String? defaultCategoryFk;

  Map<String, Object?> toDefinition();

  // The text this template reads from a notification.
  String textOf(CapturedNotification n);

  // How much of a text a pattern gets. A payment says what it has to say in far less, and a long text that repeats itself
  // can keep a pattern busy for many seconds.
  static const int maxText = 1000;

  bool passesFilter(CapturedNotification n) {
    String text = _plain(textOf(n));
    return contains.every((c) => c.trim().isEmpty || text.contains(_plain(c)));
  }

  static String _plain(String text) => text.toLowerCase().replaceAll(RegExp(r'\s+'), " ");

  NotificationParse parse(CapturedNotification n);

  // Whether it reads a card from a notification.
  bool get readsCards => false;

  bool _hasCreditWord(String text) {
    String lower = text.toLowerCase();
    return creditWords.any((w) =>
        w.trim().isNotEmpty &&
        RegExp(r'(^|[^\p{L}])' + RegExp.escape(w.toLowerCase()) + r'($|[^\p{L}])', unicode: true)
            .hasMatch(lower));
  }
}

// A template that was written from marked words: a pattern with named groups. "amount" is the amount after its currency,
// or alone, with "currency" and "sign" before it. "amountFirst" is one before its currency, which is in "currencyAfter".
// "currencyApart" is a currency elsewhere in the text, and "merchant" and "number" are the merchant and the card.
//
// What only some notifications print has a pattern of its own (`optionalPlace`), so that a payment without it is read just
// the same.
class MarkedNotificationTemplate extends NotificationTemplate {
  const MarkedNotificationTemplate({
    required this.pattern,
    super.contains,
    super.creditWords,
    super.defaultCategoryFk,
    this.decimalSeparator = "auto",
    this.sample,
    this.marks,
    this.earlierPattern,
    this.originalPattern,
    this.balancePattern,
  });

  factory MarkedNotificationTemplate.fromDefinition(Map<String, Object?> d) =>
      MarkedNotificationTemplate(
        pattern: (d["wording"] ?? d["pattern"] ?? "").toString(),
        earlierPattern: d["wording"] == null ? null : d["pattern"]?.toString(),
        contains: _strings(d["contains"]),
        creditWords: _strings(d["creditWords"]),
        defaultCategoryFk: d["defaultCategoryFk"]?.toString(),
        decimalSeparator: (d["decimalSeparator"] ?? "auto").toString(),
        sample: d["sample"]?.toString(),
        marks: d["marks"] is Map ? Map<String, Object?>.from(d["marks"] as Map) : null,
        originalPattern: d["original"]?.toString(),
        balancePattern: d["balance"]?.toString(),
      );

  final String pattern;
  final String decimalSeparator;
  // The text that the words were marked in, and their places in it (NotificationMarks.toJson). Null in a template that
  // was made before they were stored.
  final String? sample;
  final Map<String, Object?>? marks;
  // The pattern for versions up to 7.4.0, which read "pattern" and know its groups "amount", "currency", "number" and
  // "merchant" only. It reads the sample's order of an amount and its currency. The definition holds the other one as
  // "wording" then.
  final String? earlierPattern;
  // The patterns of the amount in the currency that the payment was made in, and of the balance. Each is null when the
  // sample marks none.
  final String? originalPattern;
  final String? balancePattern;

  @override
  Map<String, Object?> toDefinition() => {
        "type": "marked",
        "contains": contains,
        "pattern": earlierPattern ?? pattern,
        if (earlierPattern != null) "wording": pattern,
        "creditWords": creditWords,
        "decimalSeparator": decimalSeparator,
        "defaultCategoryFk": defaultCategoryFk,
        if (sample != null) "sample": sample,
        if (marks != null) "marks": marks,
        if (originalPattern != null) "original": originalPattern,
        if (balancePattern != null) "balance": balancePattern,
      };

  @override
  String textOf(CapturedNotification n) => n.message;

  // A pattern of a version up to 7.4.0 takes "1" from "1'234.50". It gets the separators of the patterns made here.
  RegExp get regExp =>
      RegExp(marks == null ? withWholeAmounts(pattern) : pattern, caseSensitive: false, unicode: true);

  @override
  bool get readsCards => pattern.contains("(?<number>");

  // Returns the text with a placeholder in every character of the amount, the merchant and the card that the template reads
  // in it, so that the pattern of an optional amount can name them and never finds them.
  String _withPlaceholders(String text) {
    Map<String, (int, int)> places = groupPlaces(regExp, text);
    // A currency on the other side counts only where `currencyRead` takes it.
    if ((places["gap"], places["currencyBeside"]) case ((int from, int to), _) when from == to) {
      places.remove("currencyBeside");
    }
    String masked = text;
    void hide(Iterable<String> groups, String placeholder) {
      List<(int, int)> found = [for (String group in groups) ?places[group]];
      if (found.isEmpty) return;
      int start = found.map((p) => p.$1).reduce(min);
      int end = found.map((p) => p.$2).reduce(max);
      masked = masked.replaceRange(start, end, placeholder * (end - start));
    }

    hide(const ["sign", "currency", "amount", "amountFirst", "currencyAfter", "currencyBeside"], amountPlaceholder);
    hide(const ["merchant"], namePlaceholder);
    hide(const ["number"], namePlaceholder);
    return masked;
  }

  // Returns where the pattern of an optional amount finds it in a text with placeholders, and what it prints.
  static OptionalPlace? optionalPlace(String? pattern, String text) {
    if (pattern == null) return null;
    RegExpMatch? match;
    try {
      match = RegExp(pattern, caseSensitive: false, unicode: true).firstMatch(text);
    } on FormatException {
      match = null;
    }
    if (match == null) return null;
    return (
      start: match.start,
      end: match.end,
      printed: (text: match[0]!, currency: currencyRead((name) => match!.groupNames.contains(name) ? match.namedGroup(name) : null)),
    );
  }

  // Returns where the text prints the amount in the currency that the payment was made in, and the balance.
  ({OptionalPlace? original, OptionalPlace? balance}) optionalPlaces(String text) {
    if (originalPattern == null && balancePattern == null) return (original: null, balance: null);
    String read = _readable(text);
    // What a cut text ends with may go on.
    OptionalPlace? whole(OptionalPlace? found) =>
        found != null && read.length < text.length && found.end == read.length ? null : found;
    String covered = _withPlaceholders(read);
    OptionalPlace? original = whole(optionalPlace(originalPattern, covered));
    if (original != null) {
      covered = covered.replaceRange(
        original.start,
        original.end,
        namePlaceholder * (original.end - original.start),
      );
    }
    return (original: original, balance: whole(optionalPlace(balancePattern, covered)));
  }

  // Returns the part of a text that a pattern gets, cut between two words.
  static String _readable(String text) {
    if (text.length <= NotificationTemplate.maxText) return text;
    int cut = text.lastIndexOf(RegExp(r'\s'), NotificationTemplate.maxText);
    return text.substring(0, cut <= 0 ? NotificationTemplate.maxText : cut);
  }

  // The words come from the sample, so they have to be whole words: "at" isn't in "update".
  @override
  bool passesFilter(CapturedNotification n) {
    if (marks == null) return super.passesFilter(n);
    String text = NotificationTemplate._plain(textOf(n));
    const String letter = r"[\p{L}\p{N}]";
    return contains.every((c) {
      String words = NotificationTemplate._plain(c.trim());
      bool starts = RegExp("^$letter", unicode: true).hasMatch(words);
      bool ends = RegExp("$letter\$", unicode: true).hasMatch(words);
      return RegExp(
        (starts ? "(?<!$letter)" : "") + RegExp.escape(words) + (ends ? "(?!$letter)" : ""),
        unicode: true,
      ).hasMatch(text);
    });
  }

  // Returns whether a text that the pattern doesn't fit still looks like a payment, and so belongs among the ones that
  // couldn't be read. A text without a digit never does. Two words of the sample in a row show it, such as "paid at".
  // One word, such as "at", needs an amount with it: a number with a currency or decimals, or any number when the
  // sample's amount is one.
  bool _looksLikePayment(String text) {
    if (!text.contains(RegExp(r'\d'))) return false;
    if (marks == null || contains.any((c) => c.trim().contains(" "))) return true;
    // Whether a text prints an amount as such.
    bool prints(String text) {
      List<NotificationToken> tokens = notificationTokens(text);
      List<NotificationToken> numbers = [for (NotificationToken t in tokens) if (t.isAmount) t];
      return numbers.any((t) => t.currency != null || !t.isDigits) ||
          numbers.isNotEmpty && tokens.any((t) => t.kind == NotificationTokenKind.currency);
    }

    if (prints(text)) return true;
    return switch (marks!["amount"]) {
      [int start, int end] when end <= (sample ?? "").length =>
        marks!["currency"] == null &&
            !prints(sample!.substring(start, end)) &&
            notificationTokens(text).any((t) => t.isAmount),
      _ => false,
    };
  }

  @override
  NotificationParse parse(CapturedNotification n) {
    if (!passesFilter(n)) return const NotificationParse(problem: NotificationParseProblem.filtered);
    String text = textOf(n);
    String read = _readable(text);
    RegExpMatch? match;
    try {
      match = regExp.firstMatch(read);
    } on FormatException {
      match = null;
    }
    // What a cut text ends with may go on.
    if (match != null && read.length < text.length && match.end == read.length) match = null;
    if (match == null) {
      return NotificationParse(
        problem: _looksLikePayment(text)
            ? NotificationParseProblem.noMatch
            : NotificationParseProblem.filtered,
      );
    }
    String? printed(String name) => match!.groupNames.contains(name) ? match.namedGroup(name) : null;
    String? group(String name) => printed(name)?.trim();
    String? amountText = group("amount") ?? group("amountFirst");
    String? currencyText = currencyRead(printed);
    String? currency = notificationCurrency(currencyText);
    double? amount =
        amountText == null ? null : amountBeforeAccount(amountText, decimalSeparator: decimalSeparator, currency: currency);
    String? merchant = cleanNotificationName(group("merchant"));
    bool marksMerchant = match.groupNames.contains("merchant");
    var optional = optionalPlaces(text);
    PrintedAmount? original = optional.original?.printed;
    PrintedAmount? balance = optional.balance?.printed;
    String? originalCurrency = notificationCurrency(original?.currency);
    String? balanceCurrency = notificationCurrency(balance?.currency);
    return NotificationParse(
      amount: amount?.abs(),
      currency: currency,
      merchant: merchant,
      card: cleanNotificationName(group("number")),
      credit: (amount ?? 0) > 0 && (group("sign") == "+" || (amountText ?? "").startsWith("+")) ||
          _hasCreditWord(text),
      problem: amount == null
          ? NotificationParseProblem.noAmount
          : (marksMerchant && merchant == null ? NotificationParseProblem.noMerchant : null),
      printedAmount: amountText,
      printedCurrency: currencyText,
      decimalSeparator: decimalSeparator,
      originalAmount: original == null
          ? null
          : amountBeforeAccount(original.text, decimalSeparator: decimalSeparator, currency: originalCurrency)?.abs(),
      originalCurrency: originalCurrency,
      printedOriginal: original,
      balance: balance == null
          ? null
          : amountBeforeAccount(balance.text, decimalSeparator: decimalSeparator, currency: balanceCurrency),
      balanceCurrency: balanceCurrency,
      printedBalance: balance,
    );
  }
}

// What stands for the amount, and for the merchant and the card, in the texts that the patterns of optional amounts read.
const String amountPlaceholder = "\uE000";
const String namePlaceholder = "\uE001";

// Returns where the named groups of a pattern are in a text that it matches, from the first character to after the last.
// Each group gets a look at everything before it, whose length is the group's place.
Map<String, (int, int)> groupPlaces(RegExp pattern, String text) {
  RegExpMatch? match = RegExp(
    pattern.pattern.replaceAllMapped(
      RegExp(r'\(\?<([A-Za-z]\w*)>'),
      (m) => "(?<=(?<before_${m[1]}>[\\s\\S]*))${m[0]}",
    ),
    caseSensitive: false,
    unicode: true,
  ).firstMatch(text);
  if (match == null) return const {};
  Map<String, (int, int)> places = {};
  for (String name in match.groupNames) {
    if (name.startsWith("before_")) continue;
    String? found = match.namedGroup(name);
    if (found == null || found.trim().isEmpty) continue;
    int start = match.namedGroup("before_$name")!.length + found.length - found.trimLeft().length;
    places[name] = (start, start + found.trim().length);
  }
  return places;
}

// A configuration converted from Cashew (§6.7): the title and the amount are the text between two
// delimiters in Cashew's message format.
class DelimiterNotificationTemplate extends NotificationTemplate {
  const DelimiterNotificationTemplate({
    required this.titleBefore,
    required this.titleAfter,
    required this.amountBefore,
    required this.amountAfter,
    super.contains,
    super.creditWords,
    super.defaultCategoryFk,
    this.defaultTitle,
    this.walletFk,
  });

  factory DelimiterNotificationTemplate.fromDefinition(Map<String, Object?> d) {
    Object? contains = d["contains"];
    return DelimiterNotificationTemplate(
      contains: contains is List ? _strings(contains) : [if (contains != null) contains.toString()],
      titleBefore: (d["titleBefore"] ?? "").toString(),
      titleAfter: (d["titleAfter"] ?? "").toString(),
      amountBefore: (d["amountBefore"] ?? "").toString(),
      amountAfter: (d["amountAfter"] ?? "").toString(),
      defaultTitle: d["defaultTitle"]?.toString(),
      defaultCategoryFk: d["defaultCategoryFk"]?.toString(),
      walletFk: d["walletFk"]?.toString(),
      creditWords: _strings(d["creditWords"]),
    );
  }

  final String titleBefore;
  final String titleAfter;
  final String amountBefore;
  final String amountAfter;
  final String? defaultTitle;
  // The Cashew account the configuration added to: its external account receives the rows.
  final String? walletFk;

  @override
  Map<String, Object?> toDefinition() => {
        "type": "delimiters",
        "contains": contains.length == 1 ? contains.single : contains,
        "titleBefore": titleBefore,
        "titleAfter": titleAfter,
        "amountBefore": amountBefore,
        "amountAfter": amountAfter,
        "defaultTitle": defaultTitle,
        "defaultCategoryFk": defaultCategoryFk,
        "walletFk": walletFk,
        if (creditWords.isNotEmpty) "creditWords": creditWords,
      };

  @override
  String textOf(CapturedNotification n) => n.cashewMessage;

  // Returns the text between `before` and the next `after`, or null when either is missing.
  static String? _between(String text, String before, String after) {
    int start = text.indexOf(before);
    if (start == -1) return null;
    start += before.length;
    int end = after.isEmpty ? text.length : text.indexOf(after, start);
    if (end == -1) return null;
    return text.substring(start, end).replaceAll("\n", " ").trim();
  }

  @override
  NotificationParse parse(CapturedNotification n) {
    if (!passesFilter(n)) return const NotificationParse(problem: NotificationParseProblem.filtered);
    String text = textOf(n);
    String? amountText = _between(text, amountBefore, amountAfter);
    double? amount = amountText == null ? null : amountBeforeAccount(amountText);
    String? merchant = cleanNotificationName(_between(text, titleBefore, titleAfter)) ??
        cleanNotificationName(defaultTitle);
    return NotificationParse(
      amount: amount?.abs(),
      merchant: merchant,
      credit: _hasCreditWord(text),
      problem: amount == null
          ? NotificationParseProblem.noAmount
          : (merchant == null ? NotificationParseProblem.noMerchant : null),
      printedAmount: amountText,
    );
  }
}

List<String> _strings(Object? value) =>
    value is List ? [for (Object? v in value) if (v != null) v.toString()] : const [];

// Trims the name of a merchant or a card, and the punctuation a sentence puts after it. Null when nothing is left.
String? cleanNotificationName(String? text) {
  if (text == null) return null;
  String t = text.replaceAll(RegExp(r'\s+'), " ").trim().replaceAll(RegExp(r'[.,;:]+$'), "").trim();
  return t.isEmpty ? null : t;
}

// Returns the row a parsed notification makes for an account in `accountCurrency`: the post time is
// the event time; an amount in another currency is kept as the original amount only, unless the notification prints the
// account's as well.
ParsedRow notificationRow(
  CapturedNotification n,
  NotificationParse parse, {
  required String accountCurrency,
  required String parserVersion,
}) {
  double? signed = parse.signedAmount;
  bool foreign = parse.currency != null && parse.currency != accountCurrency.toLowerCase();
  return ParsedRow(
    eventDate: n.postTime,
    eventTimeKnown: true,
    status: ExternalRowStatus.pending,
    amount: foreign ? null : signed,
    originalAmount: foreign ? signed : parse.signedOriginal,
    originalCurrency: foreign ? parse.currency : (parse.originalAmount == null ? null : parse.originalCurrency),
    balanceAfter: parse.balanceIn(accountCurrency),
    counterparty: parse.merchant,
    sourceId: n.sourceRef,
    raw: {"notification": n.toMap(), if (parse.card != null) "number": parse.card},
    parserVersion: parserVersion,
  );
}
