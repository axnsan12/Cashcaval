import 'dart:convert';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/notificationMarks.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/external/notificationText.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:flutter_test/flutter_test.dart';

// Notification templates (docs/features/notification-templates.md): amounts in every number format, the words of a
// sample and their marks, templates from before the marks, and Cashew's converted configurations. The wordings that are
// easy to read wrong are in notification_wordings_test.dart. Every notification is invented.
void main() {
  CapturedNotification note(String text, {String title = "Northbank", DateTime? at}) =>
      CapturedNotification(
        id: "k@1",
        key: "k",
        package: "com.northbank.app",
        postTime: at ?? DateTime(2026, 12, 3, 18, 42),
        title: title,
        text: text,
      );

  group('amounts and currencies', () {
    test('every separator style reads the same amount', () {
      expect(parseNotificationAmount("1.234,56"), 1234.56);
      expect(parseNotificationAmount("1,234.56"), 1234.56);
      expect(parseNotificationAmount("1234,56"), 1234.56);
      expect(parseNotificationAmount("1 234,56"), 1234.56);
      expect(parseNotificationAmount("1\u00A0234,56"), 1234.56);
      expect(parseNotificationAmount("23.40"), 23.40);
      expect(parseNotificationAmount("-23.40"), -23.40);
      expect(parseNotificationAmount("−9,50"), -9.50);
      expect(parseNotificationAmount("+500"), 500);
      // Before three digits, separators group thousands.
      expect(parseNotificationAmount("1.234"), 1234);
      expect(parseNotificationAmount("1.234.567"), 1234567);
      expect(parseNotificationAmount("12,5", decimalSeparator: ","), 12.5);
      expect(parseNotificationAmount("1.234", decimalSeparator: ","), 1234);
      expect(parseNotificationAmount("no digits"), isNull);
    });

    test('one decimal is a decimal, and so are three where they can be nothing else', () {
      expect(parseNotificationAmount("32.5"), 32.5);
      expect(parseNotificationAmount("-32,5"), -32.5);
      expect(parseNotificationAmount("1.234,5"), 1234.5);
      expect(parseNotificationAmount("0.500"), 0.5);
      expect(parseNotificationAmount("KWD 4.500", currency: "kwd"), 4.5);
      expect(parseNotificationAmount("1,234.500", currency: "kwd"), 1234.5);
      expect(parseNotificationAmount("1,234,567", currency: "kwd"), 1234567);
      expect(parseNotificationAmount("4.500", currency: "ron"), 4500);
      expect(parseNotificationAmount("25.000", currency: "iqd"), 25000);
      // Nobody can tell what these are.
      expect(parseNotificationAmount("4,500", currency: "kwd"), isNull);
      expect(parseNotificationAmount("1.234,567", currency: "ron"), isNull);
      expect(parseNotificationAmount("1234.567"), isNull);
    });

    test('a template reads one decimal, and lists an amount that it can\'t tell', () {
      const MarkedNotificationTemplate template = MarkedNotificationTemplate(
        pattern: r"Paid (?<amount>[\d.,]+) (?<currency>[A-Z]{3}) at (?<merchant>.+)",
        contains: ["Paid"],
      );
      expect(template.parse(note("Paid 32.5 RON at COOP")).signedAmount, -32.5);
      expect(template.parse(note("Paid 4.500 KWD at COOP")).signedAmount, -4.5);
      expect(template.parse(note("Paid 1.234,567 RON at COOP")).problem, NotificationParseProblem.noAmount);
    });

    test('a currency attached to the amount, and a stop after it, leave the amount as it is', () {
      expect(parseNotificationAmount("RON12.50"), 12.50);
      expect(parseNotificationAmount("-RON12.50"), -12.50);
      expect(parseNotificationAmount("RON-12.50"), -12.50);
      expect(parseNotificationAmount("lei1.234,56"), 1234.56);
      expect(parseNotificationAmount("12.50€"), 12.50);
      expect(parseNotificationAmount("RON12.50."), 12.50);
      expect(parseNotificationAmount("Rs.50"), 50);
    });

    test('currencies read from codes and symbols', () {
      expect(notificationCurrency("RON"), "ron");
      expect(notificationCurrency("lei"), "ron");
      expect(notificationCurrency("€"), "eur");
      expect(notificationCurrency("EUR."), "eur");
      expect(notificationCurrency("US\$"), "usd");
      expect(notificationCurrency("Card"), isNull);
      expect(notificationCurrency(null), isNull);
    });

    test('a sign that several currencies share is the one of the account', () {
      for (var (String sign, String account, String? meant) in [
        ("\$", "ron", "usd"),
        ("\$", "usd", "usd"),
        ("\$", "cad", "cad"),
        ("\$", "AUD", "aud"),
        ("US\$", "cad", "usd"),
        ("¥", "cny", "cny"),
        ("¥", "ron", "jpy"),
        ("£", "egp", "egp"),
        ("lei", "mdl", "mdl"),
        ("lei", "eur", "ron"),
        ("kr", "nok", "nok"),
        ("kr", "ron", null),
        ("Rs.", "pkr", "pkr"),
        ("€", "cad", "eur"),
      ]) {
        expect(notificationCurrency(sign, account: account), meant, reason: "$sign in $account");
        expect(isUnclearCurrency(sign, account: account), meant == null, reason: "$sign in $account");
      }
      const MarkedNotificationTemplate template = MarkedNotificationTemplate(
          pattern: r"Paid (?<currency>\$|kr )?(?<amount>[\d.,]+) at (?<merchant>.+)", contains: ["Paid"]);
      NotificationParse read(String text, String account) => template.parse(note(text)).inAccount(account);
      expect((read(r"Paid $24.50 at COOP", "cad").currency, read(r"Paid $24.50 at COOP", "cad").signedAmount),
          ("cad", -24.50));
      expect(read(r"Paid $24.50 at COOP", "ron").currency, "usd");
      expect(read("Paid kr 45.00 at KIOSK", "sek").currency, "sek");
      expect(read("Paid kr 45.00 at KIOSK", "ron").problem, NotificationParseProblem.unclearCurrency);
      // Without a printed currency, the account's own says how many decimals an amount has.
      expect(read("Paid 4.500 at KIOSK", "kwd").signedAmount, -4.5);
      expect(read("Paid 1,234.500 at KIOSK", "kwd").signedAmount, -1234.5);
      expect(read("Paid 1,234.500 at KIOSK", "ron").problem, NotificationParseProblem.noAmount);
      expect(read("Paid 4.500 at KIOSK", "ron").signedAmount, -4500);
    });
  });

  // Splits `text` into its words, with the kind of each that is no plain word: "¤" an amount, "€" a currency that stands
  // apart, "#" a date or a time.
  List<String> words(String text) => [
        for (NotificationToken t in notificationTokens(text))
          t.text +
              switch (t.kind) {
                NotificationTokenKind.amount => "¤",
                NotificationTokenKind.currency => "€",
                NotificationTokenKind.date || NotificationTokenKind.time => "#",
                _ => "",
              },
      ];

  group('the words of a sample', () {
    test('an amount is one word with its currency and its sign', () {
      for (String amount in [
        "RON12.50", "RON 12.50", "12.50RON", "12.50 RON", "RON\u00A012.50", "ron12.50", "lei12,50", "12,50 lei", //
        "€12.50", "€ 12.50", "12,50 €", "US\$12.50", "US\$ 12.50", "12.50US\$", "Rs.450.00", "kr100", "100 kr", //
        "RON1.234,56", "RON1,234.56", "1 234,56 RON", "RON 1 234,56", "1\u00A0234,56 lei", "RON12", "12 RON", //
        "-RON12.50", "RON-12.50", "−12.50 RON", "+€12.50", "12.50", "4821",
      ]) {
        expect(words("You owe $amount. See"), ["You", "owe", "$amount¤", ".", "See"], reason: amount);
        expect(words("($amount)"), ["(", "$amount¤", ")"], reason: amount);
      }
    });

    test('names, people, dates and times are no amounts', () {
      for (String name in ["A1", "H&M24", "Route66", "ALL4YOU", "EUR24H", "TOP10", "STORE12.50", "ZIPRIDE*TRIP"]) {
        expect(words("at $name now"), ["at", name, "now"]);
      }
      expect(words("Ron 12.50"), ["Ron", "12.50¤"]);
      expect(words("on 2026-12-03 at 18:42, 03.12.2026 9:05:10 or 3/12/26"),
          ["on", "2026-12-03#", "at", "18:42#", ",", "03.12.2026#", "9:05:10#", "or", "3/12/26#"]);
      expect(words("shop - 12.50 EUR"), ["shop", "-", "12.50 EUR¤"]);
      expect(words("7-Eleven"), ["7¤", "-", "Eleven"]);
    });

    test('a currency belongs to the number beside it, or stands apart', () {
      expect(words("RON 12.50 EUR 2.50"), ["RON 12.50¤", "EUR 2.50¤"]);
      expect(words("12.50 RON 2.50 EUR"), ["12.50 RON¤", "2.50 EUR¤"]);
      expect(words("EUR 2.50RON"), ["EUR€", "2.50RON¤"]);
      expect(words("5.00 RON 3 items"), ["5.00 RON¤", "3¤", "items"]);
      expect(words("spent EUR at"), ["spent", "EUR€", "at"]);
      expect(words("Paid\nRON\n12.50"), ["Paid", "RON€", "12.50¤"]);
    });

    test('a line break ends a line of words', () {
      expect([for (NotificationToken t in notificationTokens("A b\n\nc 5\nd")) t.line], [0, 0, 2, 2, 3]);
    });
  });

  group('marks', () {
    const String sample = "Northbank\nCard ••4821: 23.40 RON paid at ZIPRIDE*TRIP";
    final List<NotificationToken> tokens = notificationTokens(sample);
    int at(String word) => tokens.indexWhere((t) => t.text == word);
    List<String> required(NotificationMarks marks) =>
        [for (int i in marks.requiredIn(tokens).toList()..sort()) tokens[i].text];

    test('taps mark an amount and make a name longer, shorter or new', () {
      NotificationMarks marks = const NotificationMarks();
      void tap(NotificationMark mode, String word) => marks = marks.tapped(mode, at(word), tokens);
      tap(NotificationMark.amount, "23.40 RON");
      expect(marks.amount, at("23.40 RON"));
      tap(NotificationMark.merchant, "at");
      tap(NotificationMark.merchant, "ZIPRIDE*TRIP");
      expect(marks.merchant, (at("at"), at("ZIPRIDE*TRIP")));
      tap(NotificationMark.merchant, "at");
      expect(marks.merchant, (at("ZIPRIDE*TRIP"), at("ZIPRIDE*TRIP")));
      tap(NotificationMark.merchant, "Card");
      expect(marks.merchant, (at("Card"), at("Card")));
      // A word has one mark. The last one that it got counts.
      tap(NotificationMark.card, "Card");
      expect((marks.merchant, marks.card), (null, (at("Card"), at("Card"))));
      tap(NotificationMark.card, "Card");
      expect(marks.card, isNull);
      tap(NotificationMark.card, "23.40 RON");
      expect(marks.amount, isNull);
      tap(NotificationMark.amount, "23.40 RON");
      expect((marks.amount, marks.card), (at("23.40 RON"), null));
      tap(NotificationMark.amount, "23.40 RON");
      expect(marks.amount, isNull);
    });

    test('the words that tell the amount and the names are required, and a tap changes that', () {
      NotificationMarks marks = NotificationMarks(
        amount: at("23.40 RON"),
        merchant: (at("ZIPRIDE*TRIP"), at("ZIPRIDE*TRIP")),
        card: (at("4821"), at("4821")),
      );
      expect(required(marks), ["Card", "paid", "at"]);
      marks = marks.tapped(NotificationMark.required, at("paid"), tokens);
      marks = marks.tapped(NotificationMark.required, at("Northbank"), tokens);
      expect(required(marks), ["Northbank", "Card", "at"]);
      // A marked word can't be required as well.
      expect(marks.tapped(NotificationMark.required, at("4821"), tokens), same(marks));

      NotificationMarks read = NotificationMarks.fromJson(marks.toJson(tokens), tokens);
      expect((read.amount, read.merchant, read.card), (marks.amount, marks.merchant, marks.card));
      expect(required(read), required(marks));
      expect(read.added, marks.added);
      expect(read.freed, marks.freed);
    });

    test('a stored template opens with its marks', () {
      NotificationMarks marks = NotificationMarks(
        amount: at("23.40 RON"),
        merchant: (at("ZIPRIDE*TRIP"), at("ZIPRIDE*TRIP")),
        freed: {at("Card")},
        income: const {"refund"},
      );
      MarkedNotificationTemplate built = buildMarkedTemplate(sample, marks, defaultCategoryFk: "12");
      NotificationTemplate stored = NotificationTemplate.fromDefinition(built.toDefinition())!;
      expect(stored.toDefinition(), built.toDefinition());
      expect(stored.defaultCategoryFk, "12");
      var opened = marksOfTemplate(stored, const [])!;
      expect(opened.sample, sample);
      expect((opened.marks.amount, opened.marks.merchant), (marks.amount, marks.merchant));
      expect(opened.marks.freed, marks.freed);
      expect(opened.marks.income, marks.income);
    });

    // The patterns that the template page wrote before the marks were stored.
    const Map<String, Object?> earlier = {
      "type": "marked",
      "contains": ["paid at"],
      "pattern": r"Northbank\s*Card\s*••(?<number>\d+):\s*(?<amount>[+\-−]?\d+(?:[.,]\d{1,2})?)\s*"
          r"(?<currency>[^\s\d.,:;()]{1,4})\s*paid\s*at\s*(?<merchant>[^\n]+)",
    };

    test('an earlier template reads as before, and opens with the words that it finds in its sample', () {
      NotificationTemplate template = NotificationTemplate.fromDefinition(earlier)!;
      NotificationParse parse = template.parse(note("Card ••4821: 23.40 EUR paid at ZIPRIDE"));
      expect((parse.merchant, parse.signedAmount, parse.currency, parse.card), ("ZIPRIDE", -23.40, "eur", "4821"));
      expect(template.parse(note("Card ••4821 was paid at last")).problem, NotificationParseProblem.noMatch);
      expect(template.parse(note("Your code is 448251")).problem, NotificationParseProblem.filtered);

      var opened = marksOfTemplate(template, ["Another text", sample])!;
      expect(opened.sample, sample);
      expect((opened.marks.amount, opened.marks.merchant, opened.marks.card),
          (at("23.40 RON"), (at("ZIPRIDE*TRIP"), at("ZIPRIDE*TRIP")), (at("4821"), at("4821"))));
    });

    // The patterns of 7.4.0 for samples that name a shop or a card twice.
    const String amount =
        r"(?<amount>[+\-−]?(?:\d{1,3}(?:[ \u00A0\u202F.,]\d{3})+(?:[.,]\d{1,2})?|\d+(?:[.,]\d{1,2})?))";
    for (var (String text, String pattern, String merchant, String? card) in [
      (
        "CAFE LUNA\nPaid 12.00 RON at CAFE LUNA",
        "CAFE\\s*LUNA\\s*Paid\\s*$amount\\s*(?<currency>[^\\s\\d.,:;()]{1,4})\\s*at\\s*(?<merchant>[^\\n]+)",
        "CAFE LUNA",
        null,
      ),
      (
        "Card 4821\nCard 4821 paid 12.00 RON at KIOSK",
        "Card\\s*[\\d.,]+\\s*Card\\s*(?<number>\\d+)\\s*paid\\s*$amount\\s*(?<currency>[^\\s\\d.,:;()]{1,4})\\s*at"
            "\\s*(?<merchant>[^\\n]+)",
        "KIOSK",
        "4821",
      ),
    ]) {
      test('an earlier template opens with the second ${card ?? merchant} marked: "$text"', () {
        MarkedNotificationTemplate template = MarkedNotificationTemplate(pattern: pattern, contains: const ["paid"]);
        NotificationMarks marks = marksOfTemplate(template, [text])!.marks;
        List<NotificationToken> tokens = notificationTokens(text);
        String? marked((int, int)? run) => run == null ? null : text.substring(tokens[run.$1].start, tokens[run.$2].end);
        expect((marked(marks.merchant), marked(marks.card)), (merchant, card));
        expect(tokens[(card == null ? marks.merchant! : marks.card!).$1].start, text.lastIndexOf(card ?? merchant));
        CapturedNotification sample = note(text.split("\n").last, title: text.split("\n").first);
        NotificationParse again = buildMarkedTemplate(text, marks).parse(sample);
        expect((again.merchant, again.card, again.signedAmount, again.currency), (merchant, card, -12.00, "ron"));
      });
    }

    test('the filter of an earlier template stays, while its words are required', () {
      const String text = "Northbank\nPaid 12.00 RON at KIOSK. Status: approved";
      MarkedNotificationTemplate template = MarkedNotificationTemplate(
        pattern: "Paid\\s*$amount\\s*(?<currency>[^\\s\\d.,:;()]{1,4})\\s*at\\s*(?<merchant>.+?)\\s*Status",
        contains: const ["Approved"],
      );
      NotificationMarks marks = marksOfTemplate(template, [text])!.marks;
      MarkedNotificationTemplate built = buildMarkedTemplate(text, marks);
      CapturedNotification declined = note("Paid 99.00 RON at KIOSK. Status: declined");
      expect(built.parse(note("Paid 5.00 RON at COOP. Status: approved")).signedAmount, -5.00);
      expect(built.parse(declined).problem, NotificationParseProblem.filtered);
      // It is still there after the template was stored and opened again.
      NotificationMarks opened = marksOfTemplate(
          NotificationTemplate.fromDefinition(jsonDecode(jsonEncode(built.toDefinition())) as Map<String, Object?>)!,
          const [])!.marks;
      expect(opened.filter, {"Approved"});
      List<NotificationToken> tokens = notificationTokens(text);
      opened = opened.tapped(
          NotificationMark.required, tokens.indexWhere((t) => t.text == "approved"), tokens);
      expect(buildMarkedTemplate(text, opened).contains, isNot(contains("Approved")));
      // A filter within a word can't be required, so the template opens without marks.
      expect(marksOfTemplate(MarkedNotificationTemplate(pattern: template.pattern, contains: const ["approv"]), [text]),
          isNull);
    });

    test('an earlier template reads an amount with apostrophes whole', () {
      MarkedNotificationTemplate template = MarkedNotificationTemplate(
          pattern: "at\\s*(?<merchant>.+?)\\s*CHF\\s*$amount", contains: const ["at"]);
      expect(template.parse(note("Card payment at COOP CHF 1'234.50")).signedAmount, -1234.50);
      expect(template.parse(note("Card payment at COOP CHF 24.50")).signedAmount, -24.50);
    });

    for (var (String text, String amount, String? merchant, String? card) in [
      ("Card ••4821: 23.40 RON paid at KIOSK", "23.40 RON", "KIOSK", "4821"),
      ("Paid RON 1.204,50 at KIOSK", "RON 1.204,50", "KIOSK", null),
      ("spent EUR at KIOSK: 25.98", "25.98", "KIOSK", null),
      ("Card 4821 EUR 41.50 KIOSK", "41.50", "KIOSK", "4821"),
    ]) {
      test('versions up to 7.4.0 read the definition too: "$text"', () {
        String message = "Northbank\n$text";
        List<NotificationToken> tokens = notificationTokens(message);
        int of(String word) => tokens.indexWhere((t) => t.text == word);
        NotificationMarks marks = NotificationMarks(
          merchant: merchant == null ? null : (of(merchant), of(merchant)),
          card: card == null ? null : (of(card), of(card)),
        ).tapped(NotificationMark.amount, of(amount), tokens);
        if (text.startsWith("spent")) marks = marks.tapped(NotificationMark.amount, of("EUR"), tokens);
        MarkedNotificationTemplate built = buildMarkedTemplate(message, marks);
        Map<String, Object?> definition = built.toDefinition();
        // They know "pattern" with these groups, and nothing of the marks.
        String pattern = definition["pattern"] as String;
        expect({for (RegExpMatch m in RegExp(r"\(\?<([a-zA-Z]\w*)>").allMatches(pattern)) m[1]!}
            .difference({"amount", "currency", "number", "merchant"}), isEmpty);
        NotificationParse old =
            MarkedNotificationTemplate(pattern: pattern, contains: built.contains).parse(note(text));
        NotificationParse now = NotificationTemplate.fromDefinition(definition)!.parse(note(text));
        for (NotificationParse parse in [old, now]) {
          expect((parse.merchant, parse.card), (merchant, card));
          expect((parse.signedAmount, parse.currency), (now.signedAmount, text.contains("EUR") ? "eur" : "ron"));
        }
      });
    }

    test('the marks move to the same words of another sample', () {
      const String text = "CAFE LUNA\nPaid 12.00 RON at till 4. Status: approved";
      List<NotificationToken> tokens = notificationTokens(text);
      int of(String word) => tokens.indexWhere((t) => t.text == word);
      NotificationMarks marks = NotificationMarks(amount: of("12.00 RON"), merchant: (of("CAFE"), of("LUNA")))
          .tapped(NotificationMark.required, of("approved"), tokens);
      const String other = "Shop approved 24\nPaid RON 5.00 at till 11. Today's status: approved";
      NotificationMarks moved = marksMovedTo(other, sample: text, marks: marks)!;
      List<NotificationToken> there = notificationTokens(other);
      expect([for (int i in moved.requiredIn(there).toList()..sort()) there[i].text], ["Paid", "approved"]);
      expect(there[moved.requiredIn(there).reduce((a, b) => a > b ? a : b)].start, other.lastIndexOf("approved"));
      expect(marksMovedTo(text, sample: other, marks: moved)!.sameAs(marks), isTrue);
      expect(marksMovedTo("Paid 99.00 RON at till 4. Status: declined", sample: text, marks: marks), isNull);
    });

    test('an earlier template that can\'t read its sample opens without marks', () {
      NotificationTemplate template = NotificationTemplate.fromDefinition(earlier)!;
      expect(marksOfTemplate(template, const []), isNull);
      expect(marksOfTemplate(template, ["Northbank\nCard ••4821 paid at ZIPRIDE"]), isNull);
    });
  });

  group('Cashew configurations', () {
    test('a converted configuration reads Cashew\'s message, with any number format', () {
      NotificationTemplate template = NotificationTemplate.fromDefinition({
        "type": "delimiters",
        "contains": "paid at",
        "titleBefore": "paid at ",
        "titleAfter": "",
        "amountBefore": "••4821: ",
        "amountAfter": " RON",
        "defaultTitle": null,
        "defaultCategoryFk": "12",
        "walletFk": "card",
      })!;
      expect(template, isA<DelimiterNotificationTemplate>());
      NotificationParse parse = template.parse(note("Card ••4821: 1.234,56 RON paid at TECHNOVA"));
      expect(parse.ok, isTrue);
      expect(parse.signedAmount, -1234.56);
      expect(parse.merchant, "TECHNOVA");
      expect(template.defaultCategoryFk, "12");
      expect(template.parse(note("Your login code is 448251")).isTransaction, isFalse);
    });

    test('a converted configuration reads an amount with an attached currency and a stop after it', () {
      NotificationTemplate template = NotificationTemplate.fromDefinition({
        "type": "delimiters",
        "contains": "You owe",
        "titleBefore": "Notification Title: ",
        "titleAfter": " (",
        "amountBefore": "You owe ",
        "amountAfter": " See",
      })!;
      NotificationParse parse =
          template.parse(note("You owe RON18.10. See your total balance", title: "Picnic snacks (RON36.20)"));
      expect((parse.merchant, parse.signedAmount), ("Picnic snacks", -18.10));
    });

    test('a configuration whose title isn\'t found uses its default title', () {
      NotificationTemplate template = NotificationTemplate.fromDefinition({
        "type": "delimiters",
        "contains": "Fuel",
        "titleBefore": "Merchant: ",
        "titleAfter": ";",
        "amountBefore": "Amount ",
        "amountAfter": " RON",
        "defaultTitle": "Fuel",
      })!;
      NotificationParse parse = template.parse(note("Fuel. Amount 210,00 RON"));
      expect(parse.merchant, "Fuel");
      expect(parse.signedAmount, -210.00);
    });
  });

  group('rows', () {
    test('a repost within ten minutes keeps the reference; a later one makes a new row', () {
      CapturedNotification a = note("Card ••4821: 23.40 RON paid at ZIPRIDE", at: DateTime(2026, 12, 3, 18, 41));
      CapturedNotification repost = note("Card ••4821: 23.40 RON paid at ZIPRIDE", at: DateTime(2026, 12, 3, 18, 48));
      CapturedNotification later = note("Card ••4821: 23.40 RON paid at ZIPRIDE", at: DateTime(2026, 12, 3, 18, 52));
      expect(a.sourceRef, startsWith("n:"));
      expect(repost.sourceRef, a.sourceRef);
      expect(later.sourceRef, isNot(a.sourceRef));
    });

    test('a row is a pending payment at the post time; another currency stays the original', () {
      CapturedNotification n = note("Card ••4821: 9.50 EUR paid at BOOKNOOK");
      NotificationParse parse = const NotificationParse(amount: 9.50, currency: "eur", merchant: "BOOKNOOK");
      ParsedRow foreign = notificationRow(n, parse, accountCurrency: "ron", parserVersion: "notification:t1");
      expect(foreign.status, ExternalRowStatus.pending);
      expect(foreign.eventDate, n.postTime);
      expect(foreign.eventTimeKnown, isTrue);
      expect(foreign.amount, isNull);
      expect(foreign.originalAmount, -9.50);
      expect(foreign.originalCurrency, "eur");
      expect(foreign.sourceId, n.sourceRef);
      expect(foreign.parserVersion, "notification:t1");

      ParsedRow local = notificationRow(n, parse, accountCurrency: "EUR", parserVersion: "notification:t1");
      expect(local.amount, -9.50);
      expect(local.originalAmount, isNull);
    });

    group('an original amount and a balance', () {
      const String sample = "Northbank\nPaid RON 116.40 (€21.70) at BOOKNOOK. Balance: RON 1,840.20";
      List<NotificationToken> tokens = notificationTokens(sample);
      int of(String text) => tokens.indexWhere((t) => t.text == text);
      MarkedNotificationTemplate template = buildMarkedTemplate(
        sample,
        NotificationMarks(
          amount: of("RON 116.40"),
          original: (of("€21.70"), of("€21.70")),
          balance: (of("RON 1,840.20"), of("RON 1,840.20")),
          merchant: (of("BOOKNOOK"), of("BOOKNOOK")),
        ),
      );
      // The amount, the original amount with its currency, and the balance of the row in an account.
      (double?, double?, String?, double?) row(String text, String currency) {
        CapturedNotification n = note(text);
        NotificationParse parse = template.parse(n).inAccount(currency);
        expect(parse.ok, isTrue, reason: text);
        ParsedRow row = notificationRow(n, parse, accountCurrency: currency, parserVersion: "notification:t1");
        return (row.amount, row.originalAmount, row.originalCurrency, row.balanceAfter);
      }

      test('are on the row of an account in the currency of the amount', () {
        expect(row("Paid RON 116.40 (€21.70) at BOOKNOOK. Balance: RON 1,840.20", "RON"),
            (-116.40, -21.70, "eur", 1840.20));
        expect(row("Paid RON 116.40 at BOOKNOOK", "ron"), (-116.40, null, null, null));
      });

      test('trade places when the account has the other currency', () {
        expect(row("Paid RON 116.40 (€21.70) at BOOKNOOK. Balance: €340.00", "eur"), (-21.70, -116.40, "ron", 340.0));
        // Neither is the account's: the amount is in another currency, as without the mark.
        expect(row("Paid RON 116.40 (€21.70) at BOOKNOOK", "gbp"), (null, -116.40, "ron", null));
      });

      test('say nothing in the currency that the account already has, or that nobody can tell', () {
        expect(row("Paid RON 116.40 (RON 21.70) at BOOKNOOK", "ron"), (-116.40, null, null, null));
        expect(row("Paid RON 116.40 (kr 21.70) at BOOKNOOK", "ron"), (-116.40, null, null, null));
        expect(row("Paid RON 116.40 at BOOKNOOK. Balance: €340.00", "ron"), (-116.40, null, null, null));
        expect(row("Paid RON 116.40 at BOOKNOOK. Balance: kr 340.00", "ron"), (-116.40, null, null, null));
      });

      test('read a shared sign as the account does', () {
        expect(row(r"Paid $116.40 (US$84.00) at BOOKNOOK. Balance: $1,840.20", "cad"),
            (-116.40, -84.0, "usd", 1840.20));
        expect(row(r"Paid CAD 116.40 ($84.00) at BOOKNOOK. Balance: -$40.20", "cad"), (-116.40, -84.0, "usd", -40.20));
      });

      test('are in the definition beside what earlier versions read', () {
        Map<String, Object?> d = template.toDefinition();
        expect(d.keys, containsAll(["pattern", "wording", "original", "balance"]));
        // Without the two marks, the definition has nothing new.
        Map<String, Object?> plain =
            buildMarkedTemplate(sample, NotificationMarks(amount: of("RON 116.40"))).toDefinition();
        expect(plain.keys.toSet().intersection({"original", "balance"}), isEmpty);
        expect((plain["marks"] as Map).keys, unorderedEquals(["amount", "required"]));
        var opened = marksOfTemplate(NotificationTemplate.fromDefinition(d)!, const [])!;
        expect((opened.marks.original, opened.marks.balance),
            ((of("€21.70"), of("€21.70")), (of("RON 1,840.20"), of("RON 1,840.20"))));
      });

      test('taps mark them, one mark a number', () {
        NotificationMarks marks = NotificationMarks(amount: of("RON 116.40"));
        marks = marks.tapped(NotificationMark.balance, of("RON 1,840.20"), tokens);
        expect(marks.balance, (of("RON 1,840.20"), of("RON 1,840.20")));
        // A word is no balance.
        expect(marks.tapped(NotificationMark.balance, of("Balance"), tokens), same(marks));
        marks = marks.tapped(NotificationMark.original, of("€21.70"), tokens);
        expect(marks.tapped(NotificationMark.original, of("€21.70"), tokens).original, isNull);
        // The amount takes it over, and the balance takes it from the amount.
        NotificationMarks amount = marks.tapped(NotificationMark.amount, of("€21.70"), tokens);
        expect((amount.amount, amount.original), (of("€21.70"), null));
        NotificationMarks balance = amount.tapped(NotificationMark.balance, of("€21.70"), tokens);
        expect((balance.amount, balance.balance), (null, (of("€21.70"), of("€21.70"))));
      });

      test('the marks move to a sample with them, and one without them has the others', () {
        NotificationMarks marks = marksOfTemplate(template, const [])!.marks;
        const String without = "Northbank\nPaid RON 9.00 at KIOSK 24";
        NotificationMarks moved = marksMovedTo(without, sample: sample, marks: marks)!;
        List<NotificationToken> there = notificationTokens(without);
        expect((moved.original, moved.balance, there[moved.amount!].text), (null, null, "RON 9.00"));
        expect((marks.hasMoreThan(moved), moved.hasMoreThan(marks)), (true, false));
        const String other = "Northbank\nPaid RON 9.00 (€1.80) at KIOSK 24. Balance: RON 1,831.20";
        moved = marksMovedTo(other, sample: sample, marks: marks)!;
        there = notificationTokens(other);
        expect((there[moved.original!.$1].text, there[moved.balance!.$1].text), ("€1.80", "RON 1,831.20"));
      });
    });
  });
}
