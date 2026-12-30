import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:flutter_test/flutter_test.dart';

// Notification templates (EA7, docs/features/external-accounts.md §7.1.3): amounts in every number
// format, templates built from marked words, Cashew's converted configurations, credit words and the
// contains filter. Every notification is invented.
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

  // The tokens of `sample` as text, to find the ones to mark.
  int tokenIndex(String sample, String token, {int from = 0}) {
    List<NotificationToken> tokens = notificationTokens(sample);
    for (int i = from; i < tokens.length; i++) {
      if (tokens[i].text == token) return i;
    }
    throw StateError("No token $token in $sample");
  }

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

    test('currencies read from codes and symbols', () {
      expect(notificationCurrency("RON"), "ron");
      expect(notificationCurrency("lei"), "ron");
      expect(notificationCurrency("€"), "eur");
      expect(notificationCurrency("EUR."), "eur");
      expect(notificationCurrency("Card"), isNull);
      expect(notificationCurrency(null), isNull);
    });
  });

  group('marked templates', () {
    const String sample = "Northbank\nCard ••4821: 23.40 RON paid at ZIPRIDE*TRIP";

    MarkedNotificationTemplate cardTemplate() => buildMarkedTemplate(sample, {
          NotificationField.number: (tokenIndex(sample, "4821"), tokenIndex(sample, "4821")),
          NotificationField.amount: (tokenIndex(sample, "23.40"), tokenIndex(sample, "23.40")),
          NotificationField.currency: (tokenIndex(sample, "RON"), tokenIndex(sample, "RON")),
          NotificationField.merchant: (
            tokenIndex(sample, "ZIPRIDE*TRIP"),
            tokenIndex(sample, "ZIPRIDE*TRIP"),
          ),
        });

    test('the sample splits into words, numbers and punctuation', () {
      expect(notificationTokens(sample).map((t) => t.text), [
        "Northbank", "Card", "••", "4821", ":", "23.40", "RON", "paid", "at", "ZIPRIDE*TRIP", //
      ]);
    });

    test('the marked words read every notification in the same format', () {
      MarkedNotificationTemplate template = cardTemplate();
      expect(template.contains, ["paid at"]);

      NotificationParse first = template.parse(note("Card ••4821: 23.40 RON paid at ZIPRIDE*TRIP"));
      expect(first.ok, isTrue);
      expect(first.signedAmount, -23.40);
      expect(first.currency, "ron");
      expect(first.number, "4821");
      expect(first.merchant, "ZIPRIDE*TRIP");

      NotificationParse other = template.parse(note("Card ••7730: 1.234,56 RON paid at CAFE LUNA"));
      expect(other.signedAmount, -1234.56);
      expect(other.number, "7730");
      expect(other.merchant, "CAFE LUNA");
    });

    test('a notification without the filter words is not a transaction', () {
      NotificationParse code = cardTemplate().parse(note("Your login code is 448210"));
      expect(code.problem, NotificationParseProblem.filtered);
      expect(code.isTransaction, isFalse);
    });

    test('a notification that passes the filter but no longer matches is a parse failure', () {
      NotificationParse changed = cardTemplate().parse(note("Card ••4821 paid at ZIPRIDE*TRIP"));
      expect(changed.isTransaction, isTrue);
      expect(changed.problem, NotificationParseProblem.noMatch);
    });

    test('a merchant before the amount ends at the words after it', () {
      const String text = "Plată la MEGA STORE 0423, suma 84,00 lei. Sold 1.204,10 lei";
      MarkedNotificationTemplate template = buildMarkedTemplate(text, {
        NotificationField.merchant: (tokenIndex(text, "MEGA"), tokenIndex(text, "0423")),
        NotificationField.amount: (tokenIndex(text, "84,00"), tokenIndex(text, "84,00")),
        NotificationField.currency: (tokenIndex(text, "lei"), tokenIndex(text, "lei")),
      });
      NotificationParse parse =
          template.parse(note("Plată la CAFE LUNA, suma 18,50 lei. Sold 980,00 lei", title: ""));
      expect(parse.merchant, "CAFE LUNA");
      expect(parse.signedAmount, -18.50);
      expect(parse.currency, "ron");
    });

    test('a merchant followed by more of the sentence stops before it', () {
      const String text = "Card ••4821: 9.50 EUR paid at BOOKNOOK. Available: 1,204.10 EUR";
      MarkedNotificationTemplate template = buildMarkedTemplate(text, {
        NotificationField.amount: (tokenIndex(text, "9.50"), tokenIndex(text, "9.50")),
        NotificationField.currency: (tokenIndex(text, "EUR"), tokenIndex(text, "EUR")),
        NotificationField.merchant: (tokenIndex(text, "BOOKNOOK"), tokenIndex(text, "BOOKNOOK")),
      });
      NotificationParse parse = template.parse(
        note("Card ••4821: 61.18 EUR paid at PETRO PLUS 112. Available: 1,142.92 EUR", title: ""),
      );
      expect(parse.merchant, "PETRO PLUS 112");
      expect(parse.signedAmount, -61.18);
    });

    test('credit words and a plus sign mean money came in', () {
      const String text = "You received 500.00 RON from ANA POP";
      MarkedNotificationTemplate template = buildMarkedTemplate(
        text,
        {
          NotificationField.amount: (tokenIndex(text, "500.00"), tokenIndex(text, "500.00")),
          NotificationField.currency: (tokenIndex(text, "RON"), tokenIndex(text, "RON")),
          NotificationField.merchant: (tokenIndex(text, "ANA"), tokenIndex(text, "POP")),
        },
        creditWords: ["received"],
      );
      NotificationParse parse = template.parse(note("You received 75.20 RON from LUMEN ENERGY"));
      expect(parse.credit, isTrue);
      expect(parse.signedAmount, 75.20);
      expect(parse.merchant, "LUMEN ENERGY");

      const String signed = "Card ••4821: +12.00 RON at ZIPRIDE";
      MarkedNotificationTemplate plus = buildMarkedTemplate(signed, {
        NotificationField.amount: (tokenIndex(signed, "12.00") - 1, tokenIndex(signed, "12.00")),
        NotificationField.merchant: (tokenIndex(signed, "ZIPRIDE"), tokenIndex(signed, "ZIPRIDE")),
      });
      expect(plus.parse(note(signed, title: "")).signedAmount, 12.00);
      expect(plus.parse(note("Card ••4821: -3.10 RON at ZIPRIDE", title: "")).signedAmount, -3.10);
    });

    test('the definition round-trips', () {
      MarkedNotificationTemplate template = cardTemplate();
      NotificationTemplate? read = NotificationTemplate.fromDefinition(template.toDefinition());
      expect(read, isA<MarkedNotificationTemplate>());
      expect((read as MarkedNotificationTemplate).pattern, template.pattern);
      expect(read.contains, template.contains);
      expect(NotificationTemplate.fromDefinition({"type": "unknown"}), isNull);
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
      expect(template.parse(note("Your login code is 448210")).isTransaction, isFalse);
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
  });
}
