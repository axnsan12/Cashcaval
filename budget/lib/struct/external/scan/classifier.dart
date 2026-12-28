import 'dart:math';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/scan/scanFields.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/merchantNames.dart';

// The generic rules of the scan (docs/features/external-accounts.md §5.4): rows by structure, fields
// by shape, the per-screen test for a transaction list, and the account header. The same code
// serves every app; a template only replaces how one row's fields are found (templateInterpreter.dart).

// What a reader needs to know about the scan.
class ScanContext {
  const ScanContext({
    required this.today,
    required this.words,
    this.dayFirst = true,
    this.accountCurrency,
    this.maskedSamples = false,
  });

  // The day the scan runs, which resolves "Today" and dates without a year.
  final DateTime today;
  // The month names, weekdays and relative words of the languages that the scan reads dates in.
  final DateWords words;
  final bool dayFirst;
  // The lower-case currency code of the external account, which tells a row's own amount from its
  // original amount in a foreign currency.
  final String? accountCurrency;
  // True when the rows are samples whose digits were masked: a date can then be impossible, such as
  // day 37, and a template is checked on its patterns without needing a valid date.
  final bool maskedSamples;

  // Returns this context for a scan that ran on `day`, so that "Today" on its screens is that day.
  ScanContext on(DateTime day) => _with(day, words);

  // Returns this context with the words of other languages.
  ScanContext reading(DateWords words) => _with(today, words);

  ScanContext _with(DateTime today, DateWords words) => ScanContext(
        today: today,
        words: words,
        dayFirst: dayFirst,
        accountCurrency: accountCurrency,
        maskedSamples: maskedSamples,
      );
}

// Turns the texts of one row into a ScanRow. The generic reader works by shape; a template reader
// works from the patterns of one app.
abstract class ScanRowReader {
  // Names the list of the app's screen for the cases where the generic search picks another node.
  // Null leaves the search to the generic rules.
  ScanListHint? get listHint;

  ScanRow readRow(List<String> texts, ScanContext context, {int? top});
}

// Where the transaction list of an app is: the view id and the class of the scrollable node that
// holds the rows. Either part can be missing. A view id matches a node whose id equals it or ends
// with it, so "list" matches "ro.example:id/list". A class matches by its last part.
class ScanListHint {
  const ScanListHint({this.viewId, this.cls});

  final String? viewId;
  final String? cls;

  bool get isEmpty => (viewId ?? "").isEmpty && (cls ?? "").isEmpty;

  bool matches(ScanNode node) {
    String? id = viewId;
    if (id != null && id.isNotEmpty) {
      String? nodeId = node.viewId;
      if (nodeId == null || !(nodeId == id || nodeId.endsWith("/$id") || nodeId.endsWith(id))) return false;
    }
    String? name = cls;
    if (name != null && name.isNotEmpty) {
      String? nodeClass = node.cls;
      if (nodeClass == null || !(nodeClass == name || nodeClass.endsWith(".$name"))) return false;
    }
    return !isEmpty;
  }
}

// What a scan has learned about the app's screens, which lets the classifier accept a list whose
// rows rely on a heading that has scrolled out of view.
class ScanScreenMemory {
  final Set<String> _transactionLists = {};

  void confirmed(String signature) => _transactionLists.add(signature);
  bool isConfirmed(String signature) => _transactionLists.contains(signature);
}

// Joins the identifying parts of a list into one string: the package and the list's class and view
// ID. Two snapshots of one screen of an app have the same signature.
String scanScreenSignature(ScanSnapshot snapshot, ScanNode? list) =>
    "${snapshot.package}|${list?.cls ?? ""}|${list?.viewId ?? ""}";

// Returns the scrollable node that most likely holds the transaction rows: the one with the most
// labelled children. When no node reports itself scrollable, the container with at least four
// labelled children and the most of them.
//
// A `hint` from the app's template narrows the search to the nodes it matches, the one with the most
// labelled children first. The generic search runs when the hint matches nothing on the screen.
ScanNode? findScanList(ScanNode root, {ScanListHint? hint}) {
  ScanNode? best;
  int bestScore = -1;
  int labelled(ScanNode node) =>
      node.children.where((c) => c.visible && c.walk().any((n) => n.label != null)).length;
  if (hint != null && !hint.isEmpty) {
    for (ScanNode node in root.walk()) {
      if (!hint.matches(node) || node.children.isEmpty) continue;
      int score = labelled(node) * 1000 + node.children.length;
      if (score > bestScore) {
        best = node;
        bestScore = score;
      }
    }
    if (best != null) return best;
  }
  for (ScanNode node in root.walk()) {
    if (!node.scrollable || node.children.length < 2) continue;
    // A list whose rows all came back empty still counts, so the scan can tell it is hidden.
    int score = labelled(node) * 1000 + node.children.length;
    if (score > bestScore) {
      best = node;
      bestScore = score;
    }
  }
  if (best != null) return best;
  for (ScanNode node in root.walk()) {
    if (node.children.length < 4) continue;
    List<ScanNode> rows =
        node.children.where((c) => c.visible && c.walk().any((n) => n.label != null)).toList();
    // The rows of a list are containers, not the loose texts of a screen.
    if (rows.length < 4 || rows.where((c) => !c.isLeaf).length * 2 < rows.length) continue;
    if (rows.length > bestScore) {
      best = node;
      bestScore = rows.length;
    }
  }
  return best;
}

// Whether `row` can have gone to another payment while the service read it, given the next row of the list. A list
// gives the view of a row that scrolls out at one end to a row that comes in at the other. Where the app gives no
// index, a row that is still itself has only slid a little, and still stands right above the next one.
bool _isUnsteady(ScanNode row, ScanNode? below) {
  if (row.unsteady) return true;
  if (row.movedTo == null) return false;
  var (int top, int bottom) = row.movedTo!;
  int height = row.bottom - row.top;
  return max((top - row.top).abs(), (bottom - row.bottom).abs()) > height ||
      (below != null && (below.top - bottom).abs() > height);
}

// Collects the texts of a row in reading order. A node counts through its text or content
// description when it is a leaf or when nothing below it has any, so a container whose label merges
// its children's does not repeat them. With `list`, the texts that its edge hides count too.
List<String> scanRowTexts(ScanNode row, {ScanNode? list}) {
  List<String> out = [];
  bool counts(ScanNode node) => node.visible || (list != null && _isPastEdge(node, list));
  void visit(ScanNode node) {
    if (!counts(node)) return;
    bool below = node.children.any((c) => counts(c) && c.walk().any((n) => n.label != null));
    String? label = node.label;
    if (label != null && !below) {
      if (out.isEmpty || out.last != label) out.add(label);
      return;
    }
    for (ScanNode child in node.children) {
      visit(child);
    }
  }

  visit(row);
  if (out.length == 1) {
    List<String> parts = out.first
        .split(RegExp(r'\n| · | • | \| |; |, (?=[^\d])'))
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.length > 1) return parts;
  }
  return out;
}

// Returns whether the top or bottom edge of `list` hides a text of its child `row`. Android marks such a
// text as not visible and puts it past the edge. A text that is hidden for another reason, such as the button
// behind a row that slides, lies between the edges, or has no place on the screen at all.
bool isCutOffRow(ScanNode row, ScanNode list) =>
    row.walk().any((n) => !n.visible && n.label != null && _isPastEdge(n, list));

bool _isPastEdge(ScanNode node, ScanNode list) =>
    node.bounds.any((edge) => edge != 0) && (node.bottom <= list.top || node.top >= list.bottom);

// A bracket that the text opens and doesn't close.
final RegExp _openBracket = RegExp(r'\([^)]*$');

// What the patterns of a template took from a row before the built-in rules read the rest. A field that is
// null has no pattern, or one that didn't match, and is left to the rules.
class ScanTakenFields {
  const ScanTakenFields({
    this.amount,
    this.originalAmount,
    this.balanceAfter,
    this.dateText,
    this.date,
    this.merchant,
    this.note,
    this.mcc,
    this.status,
    this.credit,
    this.unsignedIsCredit = false,
    this.decimalSeparator = "auto",
  });

  final ScanAmount? amount;
  final ScanAmount? originalAmount;
  final double? balanceAfter;
  // The date as the row prints it. `date` is null when the digits of the row were masked and it can't be read.
  final String? dateText;
  final ScanDate? date;
  final String? merchant;
  final String? note;
  final int? mcc;
  final ExternalRowStatus? status;
  // Whether the template's words say that an amount without a sign came in. Null when none of them does.
  final bool? credit;
  // Whether an amount with no sign and no word for its direction is money coming in.
  final bool unsignedIsCredit;
  final String decimalSeparator;
}

final RegExp _letterOrDigit = RegExp(r'[\p{L}\d]', unicode: true);

// The rules by shape, the same for every app. They read every field that a template has no pattern for.
class GenericScanRowReader implements ScanRowReader {
  const GenericScanRowReader();

  @override
  ScanListHint? get listHint => null;

  @override
  ScanRow readRow(List<String> texts, ScanContext context, {int? top}) => readRest(texts, texts, context, top: top);

  // Reads the row `texts` from `rest`, the texts that the patterns of a template left of it, and adds the
  // fields they took. Some apps join a payment's amount and date in one text, which is read as if its parts
  // were texts of their own, and some print a date as two texts, which are read as one. The row keeps the
  // app's texts: they identify it, and a template reads them.
  ScanRow readRest(
    List<String> texts,
    List<String> rest,
    ScanContext context, {
    ScanTakenFields taken = const ScanTakenFields(),
    int? top,
  }) {
    List<String> parts = taken.dateText == null
        ? joinScanDate(rest, context.today, context.words, dayFirst: context.dayFirst)
        : rest;
    if (taken.amount == null && !parts.any((t) => readScanAmount(t, words: context.words) != null)) {
      parts = [
        for (String t in parts)
          ...splitScanPayment(t, context.today, context.words, dayFirst: context.dayFirst) ?? [t],
      ];
    }
    ScanRow row = _readTexts(parts, context, taken, top);
    return ScanRow(
      texts: texts,
      kind: row.kind,
      fields: row.fields,
      reason: row.reason,
      headingDate: row.headingDate,
      headingText: row.headingText,
      top: top,
      bare: row.bare,
    );
  }

  ScanRow _readTexts(List<String> texts, ScanContext context, ScanTakenFields taken, int? top) {
    if (texts.isEmpty && taken.amount == null) return ScanRow(texts: texts, kind: ScanRowKind.noise, top: top);

    List<ScanDate?> dates = [
      for (String t in texts)
        readScanDate(t, context.today, context.words, dayFirst: context.dayFirst, wholeText: true),
    ];
    List<(String, String)?> balanceLabels = [for (String t in texts) splitBalanceLabel(t)];

    List<ScanAmount?> amounts = List.filled(texts.length, null);
    List<double?> balanceAfter = List.filled(texts.length, null);
    for (int i = 0; i < texts.length; i++) {
      if (dates[i] != null) continue;
      (String, String)? label = balanceLabels[i];
      if (label != null) {
        ScanAmount? a = readScanAmount(label.$2, textIndex: i, decimalSeparator: taken.decimalSeparator);
        if (a != null && a.currency != null) balanceAfter[i] = a.signed;
        continue;
      }
      amounts[i] = readScanAmount(
        texts[i],
        textIndex: i,
        decimalSeparator: taken.decimalSeparator,
        words: context.words,
      );
    }

    // A number and its currency in two texts of their own.
    List<String?> currencyOnly = [
      for (int i = 0; i < texts.length; i++)
        amounts[i] == null && dates[i] == null ? scanCurrencyOf(texts[i]) : null,
    ];
    List<bool> consumedCurrency = List.filled(texts.length, false);
    for (int i = 0; i < texts.length; i++) {
      ScanAmount? a = amounts[i];
      if (a == null || a.currencyText != null) continue;
      for (int j in [i + 1, i - 1]) {
        if (j >= 0 && j < texts.length && currencyOnly[j] != null && !consumedCurrency[j]) {
          consumedCurrency[j] = true;
          amounts[i] = ScanAmount(
            value: a.value,
            negative: a.negative,
            explicitSign: a.explicitSign,
            currency: currencyOnly[j],
            currencyText: texts[j],
            textIndex: i,
          );
          break;
        }
      }
    }

    bool hasAmountText = amounts.any((a) => a != null) || balanceAfter.any((b) => b != null);
    bool hasDate = dates.any((d) => d != null);

    // The total of a month, such as "December 2026" with an amount, is no payment.
    List<String> spoken = [
      for (int i = 0; i < texts.length; i++)
        if (dates[i] == null && amounts[i] == null && currencyOnly[i] == null && texts[i].contains(_letterOrDigit))
          texts[i],
    ];
    if (!hasDate && taken.dateText == null && spoken.isNotEmpty && spoken.every((t) => isScanMonth(t, context.words))) {
      return ScanRow(texts: texts, kind: ScanRowKind.noise, top: top);
    }

    // A heading holds a date and nothing else that says anything.
    if (hasDate && !hasAmountText && taken.amount == null) {
      bool onlyDates = true;
      for (int i = 0; i < texts.length; i++) {
        if (dates[i] == null && !consumedCurrency[i] && texts[i].contains(RegExp(r'[A-Za-z\d]'))) {
          onlyDates = false;
        }
      }
      if (onlyDates) {
        ScanDate first = dates.firstWhere((d) => d != null)!;
        return ScanRow(
          texts: texts,
          kind: ScanRowKind.heading,
          headingDate: DateTime(first.date.year, first.date.month, first.date.day),
          headingText: texts.firstWhere((t) => true),
          top: top,
        );
      }
    }

    List<ScanAmount> found = [for (ScanAmount? a in amounts) if (a != null) a];
    if (found.isEmpty && taken.amount == null) {
      // A row with only a balance, or with no digits and a single text, is a label, not a payment.
      if (balanceAfter.any((b) => b != null) ||
          (texts.length <= 1 && !texts.first.contains(RegExp(r'\d')))) {
        return ScanRow(texts: texts, kind: ScanRowKind.noise, top: top);
      }
      return ScanRow(
        texts: texts,
        kind: ScanRowKind.rejected,
        reason: ScanRejectReason.noAmount,
        top: top,
        bare: !hasDate && taken.dateText == null,
      );
    }

    List<ScanAmount> known = [for (ScanAmount a in found) if (a.currency != null) a];
    if (known.isEmpty && taken.amount == null) {
      bool anyText = found.any((a) => a.currencyText != null);
      return ScanRow(
        texts: texts,
        kind: ScanRowKind.rejected,
        reason: anyText ? ScanRejectReason.unknownCurrency : ScanRejectReason.noCurrency,
        top: top,
      );
    }

    ScanAmount main;
    ScanAmount? original = taken.originalAmount;
    if (taken.amount case ScanAmount amount) {
      main = amount;
      original ??= known.where((a) => a.currency != amount.currency).firstOrNull;
    } else if (known.length == 1) {
      main = known.first;
    } else {
      List<ScanAmount> inAccount = [
        for (ScanAmount a in known) if (a.currency == context.accountCurrency) a,
      ];
      List<ScanAmount> others = [
        for (ScanAmount a in known) if (a.currency != context.accountCurrency) a,
      ];
      if (context.accountCurrency != null &&
          inAccount.length == 1 &&
          (others.length == 1 || original != null)) {
        main = inAccount.first;
        original ??= others.first;
      } else {
        return ScanRow(
          texts: texts,
          kind: ScanRowKind.rejected,
          reason: ScanRejectReason.twoAmounts,
          top: top,
        );
      }
    }

    // Every amount with a currency has its place by now, so none of them is a merchant or a note.
    Set<int> used = {for (ScanAmount a in known) a.textIndex};
    for (int i = 0; i < texts.length; i++) {
      if (consumedCurrency[i] || balanceAfter[i] != null) used.add(i);
    }
    ScanDate? ownDate = taken.date;
    int? mcc = taken.mcc;
    ExternalRowStatus status = taken.status ?? ExternalRowStatus.booked;
    String? dateText = taken.dateText;
    // The texts without the merchant category code.
    List<String> words = [...texts];
    for (int i = 0; i < texts.length; i++) {
      if (used.contains(i)) continue;
      if (dates[i] != null) {
        if (dateText == null) {
          ownDate = dates[i];
          dateText = texts[i];
        }
        used.add(i);
        continue;
      }
      int? tag = readScanMcc(texts[i]);
      if (tag != null) {
        mcc ??= tag;
        words[i] = withoutScanMcc(texts[i]);
        if (words[i].isEmpty) used.add(i);
        // A comma in the code's description splits it from its closing bracket.
        if (_openBracket.hasMatch(texts[i])) {
          int close = texts.indexWhere((t) => t.contains(")"), i + 1);
          for (int j = i + 1; j <= close && dates[j] == null && amounts[j] == null; j++) {
            used.add(j);
            words[j] = "";
          }
        }
        continue;
      }
      ExternalRowStatus? stated = scanStatusOf(texts[i]);
      if (stated != null) {
        if (taken.status == null && (stated == ExternalRowStatus.voided || status == ExternalRowStatus.booked)) {
          status = stated;
        }
        used.add(i);
        continue;
      }
      if (isCardTail(texts[i])) used.add(i);
    }

    List<String> rest = [
      for (int i = 0; i < texts.length; i++)
        if (!used.contains(i)) words[i],
    ];
    // Some apps show the first letter of the merchant in a circle before the name, and some describe the
    // icon of its category.
    RegExp letter = RegExp(r'\p{L}', unicode: true);
    bool isInitial(String t) => t.trim().runes.length == 1 && t.contains(letter);
    String? merchant = taken.merchant;
    if (merchant == null) {
      int merchantAt = rest.indexWhere((t) => t.contains(letter) && !isInitial(t) && !isScanCategoryLabel(t));
      if (merchantAt == -1) merchantAt = rest.indexWhere((t) => t.contains(letter) && !isInitial(t));
      if (merchantAt == -1) merchantAt = rest.indexWhere((t) => t.contains(letter));
      if (merchantAt != -1) merchant = rest.removeAt(merchantAt);
      if (merchantAt > 0) rest.removeWhere(isInitial);
    } else {
      rest.removeWhere(isInitial);
    }

    bool creditWord = [...words, ?taken.merchant, ?taken.note].any(hasCreditWord);
    bool credit = !main.explicitSign && (taken.credit ?? (creditWord || taken.unsignedIsCredit));
    double signed = main.explicitSign ? main.signed : (credit ? main.value : -main.value);
    double? originalSigned = original == null
        ? null
        : (signed < 0 ? -original.value : original.value);

    ScanFields fields = ScanFields(
      date: ownDate == null
          ? null
          : (ownDate.timeKnown
              ? ownDate.date
              : DateTime(ownDate.date.year, ownDate.date.month, ownDate.date.day)),
      dateText: dateText,
      timeKnown: ownDate?.timeKnown ?? false,
      amount: signed,
      currency: main.currency,
      originalAmount: originalSigned,
      originalCurrency: original?.currency,
      merchant: merchant,
      note: taken.note ?? (rest.isEmpty ? null : rest.join(" · ")),
      mcc: mcc,
      status: status,
      signAssumed: !main.explicitSign && taken.credit == null && !creditWord,
      balanceAfter: taken.balanceAfter ?? balanceAfter.firstWhere((b) => b != null, orElse: () => null),
    );
    return ScanRow(texts: texts, kind: ScanRowKind.transaction, fields: fields, top: top);
  }
}

// Reads the account's balance that a screen shows: a balance label with an amount in the same text
// or in the next one. Returns null when none is found.
ScanBalance? findScanBalance(List<String> texts) {
  for (int i = 0; i < texts.length; i++) {
    (String, String)? split = splitBalanceLabel(texts[i]);
    if (split == null) continue;
    ScanAmount? amount = split.$2.trim().isEmpty ? null : readScanAmount(split.$2);
    int next = i + 1;
    while (amount == null && next < texts.length && next <= i + 2) {
      amount = readScanAmount(texts[next]);
      if (amount != null && amount.currency == null && next + 1 < texts.length) {
        String? code = scanCurrencyOf(texts[next + 1]);
        if (code != null) {
          amount = ScanAmount(
            value: amount.value,
            negative: amount.negative,
            explicitSign: amount.explicitSign,
            currency: code,
            currencyText: texts[next + 1],
            textIndex: amount.textIndex,
          );
        }
      }
      next++;
    }
    if (amount == null || amount.currency == null) continue;
    String label = split.$1;
    return ScanBalance(
      label: label,
      amount: amount.signed,
      currency: amount.currency!,
      availableCredit: foldDiacritics(label).toLowerCase().contains("credit"),
    );
  }
  return null;
}

final RegExp _ibanPattern = RegExp(r'\b[A-Z]{2}\d{2}(?:\s?[A-Z0-9]{4}){2,7}(?:\s?[A-Z0-9]{1,4})?\b');

// Returns the first IBAN printed in `texts`, without spaces.
String? findScanIban(List<String> texts) {
  for (String t in texts) {
    RegExpMatch? m = _ibanPattern.firstMatch(t);
    if (m != null) {
      String iban = m[0]!.replaceAll(" ", "");
      if (iban.length >= 15 && iban.length <= 34) return iban;
    }
  }
  return null;
}

// Classifies the screens of one scan (§5.4): finds the list, reads its rows, decides whether the
// screen is a transaction list and reads the account header.
class ScanClassifier {
  ScanClassifier({
    required this.context,
    this.reader = const GenericScanRowReader(),
    ScanScreenMemory? memory,
  }) : memory = memory ?? ScanScreenMemory();

  final ScanContext context;
  final ScanRowReader reader;
  final ScanScreenMemory memory;

  // The languages found by `_languagesOfDate`, by the key of the row. A scan shows a row on many screens.
  final Map<String, List<String>> _dateLanguages = {};

  // Returns `row`, or leaves it out when it prints its date in a language that the scan doesn't read. As a row
  // without a date, it would take over the date of the row or the heading above it.
  ScanRow _withReadDate(ScanRow row) {
    if (row.kind == ScanRowKind.heading || row.fields?.dateText != null) return row;
    List<String> languages = _dateLanguages[row.key] ??= _languagesOfDate(row);
    if (languages.isEmpty) return row;
    return ScanRow(
      texts: row.texts,
      kind: ScanRowKind.rejected,
      fields: row.fields,
      reason: ScanRejectReason.dateLanguage,
      top: row.top,
      dateLanguages: languages,
    );
  }

  // Returns the languages that read a date in `row`, which the scan's own languages don't.
  List<String> _languagesOfDate(ScanRow row) {
    ScanRow read = reader.readRow(row.texts, context.reading(DateWords.every));
    String? date = switch (read.kind) {
      ScanRowKind.heading => read.headingText,
      ScanRowKind.transaction => read.fields!.dateText,
      // The total of a month.
      ScanRowKind.noise => row.texts
          .where((t) => isScanMonth(t, DateWords.every) && !isScanMonth(t, context.words))
          .firstOrNull,
      ScanRowKind.rejected => null,
    };
    // The name of a shop or a person can be a weekday or a word for today in some language, so a payment needs
    // more than that.
    if (date == null || (read.kind == ScanRowKind.transaction && !DateWords.every.namesDay(date))) return const [];
    bool isRead(DateWords words) =>
        readScanDate(date, context.today, words, dayFirst: context.dayFirst, wholeText: true) != null ||
        isScanMonth(date, words);
    return [
      for (String language in dateWordLists.keys)
        if (!context.words.languages.contains(language) && isRead(DateWords.of([language]))) language,
    ];
  }

  ScreenReading classify(ScanSnapshot snapshot) {
    Stopwatch clock = Stopwatch()..start();
    ScanNode? list = findScanList(snapshot.root, hint: reader.listHint);
    Set<ScanNode> inList = list == null ? {} : list.walk().toSet();
    List<String> outside = [
      for (ScanNode node in snapshot.root.walk())
        if (!inList.contains(node) && node.visible && node.label != null) node.label!,
    ];
    ScanBalance? balance = findScanBalance(outside);
    String? iban = findScanIban(outside);

    if (list == null) {
      return ScreenReading(
        sequence: snapshot.sequence,
        verdict: ScanScreenVerdict.noList,
        verdictDetail: "No scrollable list with rows on the screen.",
        balance: balance,
        iban: iban,
        elapsedMicros: clock.elapsedMicroseconds,
      );
    }

    List<ScanRow> rows = [];
    int visibleChildren = 0;
    int emptyChildren = 0;
    // The index of the last row that has one, and how many rows without one came after it.
    int? above;
    int unnumbered = 0;
    bool apart = false;
    bool fromTop = list.atTop;
    for (var (int i, ScanNode child) in list.children.indexed) {
      bool unsteady = _isUnsteady(child, list.children.elementAtOrNull(i + 1));
      if (unsteady) apart = true;
      int? index = child.index;
      if (index == null) {
        unnumbered++;
      } else {
        // While a list scrolls, a view above can already show a row from the other end, and two views can show
        // their rows in reverse. Rows with the same index share a line of a grid.
        int step = above == null ? 0 : index - above;
        if (step < 0 || step > unnumbered + 1) apart = true;
        above = index;
        unnumbered = 0;
      }
      if (!child.visible) {
        if (rows.isEmpty && child.walk().any((n) => n.label != null)) fromTop = false;
        continue;
      }
      visibleChildren++;
      List<String> texts = scanRowTexts(child);
      if (texts.isEmpty) {
        emptyChildren++;
        continue;
      }
      ScanRow row = _withReadDate(reader.readRow(texts, context, top: child.top));
      // A payment with a part missing is no payment to count: the snapshot that shows it whole gives it.
      // Read as it is, it would not agree with that one, and the scan would hold the payment twice.
      if (row.kind != ScanRowKind.heading && isCutOffRow(child, list)) {
        ScanRow read = _withReadDate(reader.readRow(scanRowTexts(child, list: list), context, top: child.top));
        row = ScanRow(
          texts: texts,
          kind: ScanRowKind.noise,
          top: child.top,
          cut: true,
          whole: ScanRow(
            texts: read.texts,
            kind: read.kind,
            fields: read.fields,
            reason: read.reason,
            top: child.top,
            cut: true,
          ),
        );
      }
      // The texts of such a row can belong to two payments. Another snapshot shows it whole, or a gap is left.
      if (unsteady) row = ScanRow(texts: texts, kind: ScanRowKind.noise, top: child.top, unsteady: true);
      row.apart = apart;
      apart = unsteady;
      rows.add(row);
    }

    String signature = scanScreenSignature(snapshot, list);
    if (visibleChildren >= 3 && emptyChildren == visibleChildren) {
      return ScreenReading(
        sequence: snapshot.sequence,
        verdict: ScanScreenVerdict.hidden,
        verdictDetail: "All $visibleChildren rows of the list have no text.",
        balance: balance,
        iban: iban,
        listClass: list.cls,
        listViewId: list.viewId,
        listChildren: visibleChildren,
        elapsedMicros: clock.elapsedMicroseconds,
      );
    }

    // Rows after a heading take its date. Rows above the first heading wait for the heading that
    // the aligner finds above them in an earlier or later snapshot.
    DateTime? heading;
    String? headingText;
    bool hasHeading = rows.any((r) => r.kind == ScanRowKind.heading);
    for (ScanRow row in rows) {
      if (row.apart) {
        heading = null;
        headingText = null;
      }
      if (row.kind == ScanRowKind.heading) {
        heading = row.headingDate;
        headingText = row.headingText;
      } else if (row.reason == ScanRejectReason.dateLanguage) {
        // It can be a heading, so the one above it doesn't date the rows below.
        heading = null;
        headingText = null;
      } else if (row.kind == ScanRowKind.transaction && row.fields!.date == null) {
        row.headingDate = heading;
        row.headingText = headingText;
      } else if (row.whole != null && row.whole!.date == null) {
        row.whole!.headingDate = heading;
      }
    }
    bool confirmed = memory.isConfirmed(signature);
    bool otherLanguage = rows.any((r) => r.reason == ScanRejectReason.dateLanguage);
    bool datesAllowed = hasHeading || confirmed || otherLanguage || rows.any((r) => r.fields?.date != null);
    for (ScanRow row in rows) {
      if (row.kind == ScanRowKind.transaction && row.date == null && !datesAllowed) {
        row.kind = ScanRowKind.rejected;
        row.reason = ScanRejectReason.noDate;
      }
    }

    // A payment with its date in another language shows a transaction list as well as one that was read. A heading
    // in another language counts for neither side, like one that was read.
    bool isPayment(ScanRow row) =>
        row.kind == ScanRowKind.transaction || (row.reason == ScanRejectReason.dateLanguage && row.fields != null);
    int accepted = rows.where(isPayment).length;
    int rejected = rows
        .where((r) => r.kind == ScanRowKind.rejected && r.reason != ScanRejectReason.dateLanguage)
        .length;
    int needed = confirmed ? 1 : 2;
    ScanScreenVerdict verdict;
    String detail = "$accepted of ${accepted + rejected} rows parse";
    if (accepted + rejected == 0) {
      verdict = ScanScreenVerdict.tooFewRows;
      detail = "The list has no rows with an amount.";
    } else if (accepted < needed) {
      verdict = ScanScreenVerdict.tooFewRows;
      detail += "; a transaction list needs at least $needed.";
    } else if (accepted <= rejected) {
      verdict = ScanScreenVerdict.mostRowsUnparsed;
      detail += "; a transaction list needs more than half.";
    } else {
      verdict = ScanScreenVerdict.transactionList;
    }
    if (otherLanguage) detail += "; some dates are in a language that isn't read";
    int noDate = rows.where((r) => r.reason == ScanRejectReason.noDate).length;
    if (verdict != ScanScreenVerdict.transactionList && noDate > 0 && noDate * 2 >= rejected) {
      verdict = ScanScreenVerdict.noDates;
      detail = "$noDate rows have an amount but no date, and the screen has no date heading.";
    }
    if (verdict == ScanScreenVerdict.transactionList) memory.confirmed(signature);

    // A balance row inside the list is part of the header, not a payment.
    for (ScanRow row in rows) {
      if (row.kind == ScanRowKind.noise && !row.cut && !row.unsteady && balance == null) {
        balance = findScanBalance(row.texts);
      }
    }
    return ScreenReading(
      sequence: snapshot.sequence,
      verdict: verdict,
      verdictDetail: detail,
      rows: rows,
      fromTop: fromTop,
      balance: balance,
      iban: iban,
      listClass: list.cls,
      listViewId: list.viewId,
      listChildren: visibleChildren,
      elapsedMicros: clock.elapsedMicroseconds,
    );
  }
}

// Returns a short readable line for a reject reason, for the preview and the diagnostics page.
String scanRejectReasonSummary(ScanRejectReason reason) => switch (reason) {
      ScanRejectReason.noAmount => "no amount",
      ScanRejectReason.twoAmounts => "two amounts",
      ScanRejectReason.noCurrency => "no currency next to the number",
      ScanRejectReason.unknownCurrency => "unknown currency",
      ScanRejectReason.noDate => "no date or date heading",
      ScanRejectReason.templateMismatch => "the template's pattern did not match",
      ScanRejectReason.dateLanguage => "the date is in a language that isn't read",
    };

// Folds the texts of a row for comparing them with Gemini's parse.
String foldScanText(String text) =>
    foldMerchantText(text).replaceAll(RegExp(r' +'), " ").trim();
