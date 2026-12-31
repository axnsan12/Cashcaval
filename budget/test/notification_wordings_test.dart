import 'package:budget/struct/external/notificationMarks.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/external/notificationText.dart';
import 'package:flutter_test/flutter_test.dart';

// The wordings of notifications that are easy to read wrong (docs/features/notification-templates.md §2). Each case
// marks the words of one sample, as a user taps them, and says what the template reads from other notifications. All of
// them are invented.

// What a template reads: "−12.50 ron · −2.40 eur · MERCHANT · card · balance", with the parts that it found. Null when the notification is
// left out, and the problem in brackets when it can't be read.
String? readOf(NotificationParse parse) {
  if (parse.problem == NotificationParseProblem.filtered) return null;
  if (!parse.ok) return "[${parse.problem!.name}]";
  return [
    [parse.signedAmount!.toStringAsFixed(2), if (parse.currency != null) parse.currency!].join(" "),
    if (parse.originalAmount != null) "${parse.signedOriginal!.toStringAsFixed(2)} ${parse.originalCurrency}",
    if (parse.merchant != null) parse.merchant!,
    if (parse.card != null) "card ${parse.card}",
    if (parse.balance != null)
      ["balance", parse.balance!.toStringAsFixed(2), if (parse.balanceCurrency != null) parse.balanceCurrency!].join(" "),
  ].join(" · ");
}

// A title and a text, split at the first line break.
CapturedNotification notificationOf(String message) {
  int cut = message.indexOf("\n");
  return CapturedNotification(
    id: "k@1",
    package: "com.northbank.app",
    postTime: DateTime(2026, 12, 3, 18, 42),
    title: cut == -1 ? "" : message.substring(0, cut),
    text: message.substring(cut + 1),
  );
}

void main() {
  // Returns the marks after taps on whole words of `sample`: the text of a run, which may appear once only.
  NotificationMarks marked(
    String sample, {
    required String amount,
    String? currency,
    String? original,
    String? balance,
    String? merchant,
    String? card,
    List<String> require = const [],
    List<String> free = const [],
    List<String> income = const [],
  }) {
    List<NotificationToken> tokens = notificationTokens(sample);
    (int, int) run(String text) {
      int start = sample.lastIndexOf(text);
      expect(start, isNot(-1), reason: "$text in $sample");
      List<int> within = [
        for (int i = 0; i < tokens.length; i++)
          if (tokens[i].start >= start && tokens[i].end <= start + text.length) i,
      ];
      expect(within, isNotEmpty, reason: "$text isn't made of whole words: ${tokens.map((t) => t.text)}");
      return (within.first, within.last);
    }

    NotificationMarks marks = const NotificationMarks();
    void tap(NotificationMark mode, String? text) {
      if (text == null) return;
      var (first, last) = run(text);
      for (int i = first; i <= last; i++) {
        marks = marks.tapped(mode, i, tokens);
      }
    }

    tap(NotificationMark.amount, amount);
    tap(NotificationMark.amount, currency);
    // A tap on the number takes the currency beside it along.
    for (var (mode, text) in [(NotificationMark.original, original), (NotificationMark.balance, balance)]) {
      if (text == null) continue;
      var (first, last) = run(text);
      marks = marks.tapped(mode, [for (int i = first; i <= last; i++) i].firstWhere((i) => tokens[i].isAmount), tokens);
      expect(mode == NotificationMark.original ? marks.original : marks.balance, (first, last), reason: text);
    }
    tap(NotificationMark.merchant, merchant);
    tap(NotificationMark.card, card);
    for (String word in [...require, ...free]) {
      int at = run(word).$1;
      expect(marks.requiredIn(tokens).contains(at), free.contains(word), reason: word);
      tap(NotificationMark.required, word);
    }
    for (String word in income) {
      tap(NotificationMark.income, word);
    }
    return marks;
  }

  // Checks what the template of a marked sample reads. The first entry of `reads` is the sample itself.
  void wording(
    String name, {
    required String amount,
    String? currency,
    String? original,
    String? balance,
    String? merchant,
    String? card,
    List<String> require = const [],
    List<String> free = const [],
    List<String> income = const [],
    required Map<String, String?> reads,
  }) {
    test(name, () {
      String sample = notificationOf(reads.keys.first).message;
      NotificationMarks marks = marked(sample,
          amount: amount,
          currency: currency,
          original: original,
          balance: balance,
          merchant: merchant,
          card: card,
          require: require,
          free: free,
          income: income);
      MarkedNotificationTemplate built = buildMarkedTemplate(sample, marks);
      // A stored template reads the same as the one that the page shows.
      NotificationTemplate template = NotificationTemplate.fromDefinition(built.toDefinition())!;
      expect(readMarkedSample(template, notificationOf(reads.keys.first), marks).asMarked, isTrue,
          reason: "${readOf(template.parse(notificationOf(sample)))} from ${built.pattern}");
      expect({for (String text in reads.keys) text: readOf(template.parse(notificationOf(text)))}, reads);
    });
  }

  group('the currency of an amount', () {
    const Map<String, String?> wallet = {
      "RON 24.50 with Northbank Card": "-24.50 ron",
      "24,50 RON with Northbank Card": "-24.50 ron",
      "RON24.50 with Northbank Card": "-24.50 ron",
      "24,50RON with Northbank Card": "-24.50 ron",
      "lei 24,50 with Northbank Card": "-24.50 ron",
      "24,50 lei with Northbank Card": "-24.50 ron",
      "ron24.50 with Northbank Card": "-24.50 ron",
      "€24.50 with Northbank Card": "-24.50 eur",
      "24,50 € with Northbank Card": "-24.50 eur",
      "US\$24.50 with Northbank Card": "-24.50 usd",
      "A\$ 24.50 with Northbank Card": "-24.50 aud",
      "zł24,50 with Northbank Card": "-24.50 pln",
      "Rs.450 with Northbank Card": "-450.00",
      "450 kr with Northbank Card": "-450.00",
      "RON 1,234.56 with Northbank Card": "-1234.56 ron",
      "1.234,56 RON with Northbank Card": "-1234.56 ron",
      "1 234,56 RON with Northbank Card": "-1234.56 ron",
      "1\u00A0234,56\u00A0RON with Northbank Card": "-1234.56 ron",
      "1\u202F234\u202F567,89 RON with Northbank Card": "-1234567.89 ron",
      "RON 14 with Northbank Card": "-14.00 ron",
      "14RON with Northbank Card": "-14.00 ron",
      "RON 1.234 with Northbank Card": "-1234.00 ron",
      "RON 0,05 with Northbank Card": "-0.05 ron",
      // A number without any currency is no amount here, because the app always prints one.
      "24.50 with Northbank Card": "[noMatch]",
      // Letters that are no currency.
      "GO 24.50 with Northbank Card": "[noMatch]",
    };
    for (String sample in [
      "RON 24.50 with Northbank Card",
      "24,50 RON with Northbank Card",
      "RON24.50 with Northbank Card",
      "24,50 lei with Northbank Card",
      "€24.50 with Northbank Card",
      "1 234,56 RON with Northbank Card",
    ]) {
      Map<String, String?> titled = {
        for (var MapEntry(:key, :value) in wallet.entries)
          "CITY MARKET RO 3157\n$key": value == null || value.startsWith("[")
              ? value
              : "$value · CITY MARKET RO 3157 · card Northbank Card",
      };
      String first = "CITY MARKET RO 3157\n$sample";
      wording(
        'can stand on either side, whichever side the sample has: $sample',
        amount: sample.replaceAll(" with Northbank Card", ""),
        merchant: "CITY MARKET RO 3157",
        card: "Northbank Card",
        reads: {first: titled[first], ...titled},
      );
    }

    wording(
      'can stand apart from the amount',
      amount: "25.98",
      currency: "EUR",
      merchant: "CITY MARKET",
      reads: {
        "spent EUR at CITY MARKET: 25.98": "-25.98 eur · CITY MARKET",
        "spent RON at CAFE LUNA: 1.204,50": "-1204.50 ron · CAFE LUNA",
        "spent € at BOOKNOOK: 7": "-7.00 eur · BOOKNOOK",
        "spent lei at SHOP 24: 12,30": "-12.30 ron · SHOP 24",
        // An amount that names its own currency goes by that.
        "spent EUR at CITY MARKET: 25.98 GBP": "-25.98 gbp · CITY MARKET",
        "Your EUR account is ready": null,
      },
    );

    wording(
      'can be missing, and a notification that prints one still reads',
      amount: "15.78",
      merchant: "CITY MARKET",
      card: "9234",
      reads: {
        "paid 15.78 with **9234 at CITY MARKET": "-15.78 · CITY MARKET · card 9234",
        "paid 1.204,50 with **7730 at CAFE LUNA": "-1204.50 · CAFE LUNA · card 7730",
        "paid 7 EUR with **9234 at CAFE LUNA": "-7.00 eur · CAFE LUNA · card 9234",
        "paid EUR 7.10 with **9234 at CAFE LUNA": "-7.10 eur · CAFE LUNA · card 9234",
        "paid €7 with ••9234 at CAFE LUNA": "-7.00 eur · CAFE LUNA · card 9234",
      },
    );

    wording(
      'isn\'t the name of a person',
      amount: "12.50",
      reads: {
        "You sent Ron 12.50": "-12.50",
        "You sent Ron 1,250.00": "-1250.00",
      },
    );

    wording(
      'belongs to the amount beside it, not to the next one',
      amount: "RON 12.50",
      merchant: "CAFE LUNA",
      reads: {
        "Card RON 12.50 EUR 2.51 at CAFE LUNA": "-12.50 ron · CAFE LUNA",
        "Card RON 5.00 EUR 1.00 at BOOKNOOK": "-5.00 ron · BOOKNOOK",
      },
    );
    for (String card in ["4821", "**4821"]) {
      wording(
        'isn\'t taken away by the card number $card right before it',
        amount: card == "4821" ? "24.50" : "RON 24.50",
        merchant: "COOP",
        reads: {
          "Card $card RON 24.50 COOP": "-24.50 ron · COOP",
          "Card $card EUR 41.50 COOP": "-41.50 eur · COOP",
          "Card $card RON 24 BOOKNOOK": "-24.00 ron · BOOKNOOK",
          "Card $card €5.00 BOOKNOOK": "-5.00 eur · BOOKNOOK",
        },
      );
    }
    wording(
      'stays with it when the card number before it is marked',
      amount: "RON 24.50",
      merchant: "COOP",
      card: "4821",
      reads: {
        "Card **4821 RON 24.50 at COOP": "-24.50 ron · COOP · card 4821",
        "Card **7730 EUR 41.50 at BOOKNOOK": "-41.50 eur · BOOKNOOK · card 7730",
      },
    );
    wording(
      'stays with the number that it is joined to',
      amount: "€24.50",
      merchant: "COOP",
      reads: {
        "Order 77 €24.50 at COOP": "-24.50 eur · COOP",
        "Order 8 RON 5.00 at KIOSK": "-5.00 ron · KIOSK",
      },
    );
    wording(
      'is the one after the number when a word before it is one too',
      amount: "24.50 EUR",
      merchant: "HOSTEL",
      reads: {
        "Plata din contul RON 24.50 EUR la HOSTEL": "-24.50 eur · HOSTEL",
        "Plata din contul RON 5.00 lei la KIOSK": "-5.00 ron · KIOSK",
        "Plata din contul EUR 7.00 USD la MUSEUM": "-7.00 usd · MUSEUM",
      },
    );
    wording(
      'before the number isn\'t replaced by a word that only looks like one',
      amount: "RON 12.50",
      reads: {"Paid RON 12.50 today": "-12.50 ron", "Paid RON 5.00 all in": "-5.00 ron"},
    );
    wording(
      'isn\'t swallowed by a number before it when the sample has none',
      amount: "24.50",
      merchant: "COOP",
      reads: {
        "Card 4821 24.50 COOP": "-24.50 · COOP",
        "Card 4821 EUR 24.50 COOP": "-24.50 eur · COOP",
      },
    );
    wording(
      'goes with the number that is tapped, when it stands between two',
      amount: "1500",
      merchant: "COOP",
      reads: {
        "Paid 1500 EUR 3.50 fee at COOP": "-1500.00 eur · COOP",
        "Paid 200 RON 1.50 fee at KIOSK": "-200.00 ron · KIOSK",
      },
    );
  });

  group('the digits of an amount', () {
    wording(
      'can be grouped by apostrophes',
      amount: "CHF 1'234.50",
      merchant: "COOP",
      reads: {
        "Card payment CHF 1'234.50 approved, at COOP today": "-1234.50 chf · COOP",
        "Card payment CHF 24.50 approved, at KIOSK today": "-24.50 chf · KIOSK",
        "Card payment CHF 12’000 approved, at GARAGE today": "-12000.00 chf · GARAGE",
      },
    );
    wording(
      'are read whole by a template made from a small amount',
      amount: "CHF 24.50",
      merchant: "COOP",
      reads: {
        "Card payment CHF 24.50 approved, at COOP today": "-24.50 chf · COOP",
        "Card payment CHF 1'234.50 approved, at COOP today": "-1234.50 chf · COOP",
      },
    );
    wording(
      'can have one decimal, or three in some currencies',
      amount: "32.5 RON",
      merchant: "COOP",
      reads: {
        "Paid 32.5 RON at COOP": "-32.50 ron · COOP",
        "Paid 4.500 KWD at KIOSK": "-4.50 kwd · KIOSK",
        "Paid 1.204 RON at GARAGE": "-1204.00 ron · GARAGE",
        "Paid KWD 4,500 at KIOSK": "[noAmount]",
      },
    );
  });

  group('signs and words for money in', () {
    wording(
      'a sign can stand before the currency or before the number',
      amount: "-RON12.50",
      reads: {
        "Card -RON12.50 done": "-12.50 ron",
        "Card RON-12.50 done": "-12.50 ron",
        "Card −12,50 RON done": "-12.50 ron",
        "Card RON12.50 done": "-12.50 ron",
        "Card +RON12.50 done": "12.50 ron",
        "Card RON +12.50 done": "12.50 ron",
        "Card +12,50 RON done": "12.50 ron",
        "Card +€12.50 done": "12.50 eur",
      },
    );
    wording(
      'a dash between words is no sign',
      amount: "12.50 RON",
      merchant: "CITY MARKET",
      reads: {
        "CITY MARKET - 12.50 RON paid": "-12.50 ron · CITY MARKET",
        "CAFE LUNA - 5,00 RON paid": "-5.00 ron · CAFE LUNA",
      },
    );
    wording(
      'an income word turns the payment around',
      amount: "75.20 RON",
      merchant: "HARBOUR ENERGY",
      income: ["received"],
      free: ["received"],
      reads: {
        "You received 75.20 RON from HARBOUR ENERGY": "75.20 ron · HARBOUR ENERGY",
        "You sent 10.00 RON from HARBOUR ENERGY": "-10.00 ron · HARBOUR ENERGY",
      },
    );
  });

  group('a text with several amounts', () {
    wording(
      'the owed one is read, not the total in the title',
      amount: "RON18.10",
      merchant: "Picnic snacks",
      reads: {
        "Picnic snacks (RON36.20)\nAdded by Mira\nYou owe RON18.10. See your total balance →":
            "-18.10 ron · Picnic snacks",
        // Someone else added it, and the last sentence is gone or another one.
        "Garden tools 2 (RON1,412.00)\nAdded by Radu Pop\nYou owe RON706.00": "-706.00 ron · Garden tools 2",
        "Museum (54,00 RON)\nYou owe 27,00 RON. Settle up now": "-27.00 ron · Museum",
        "Hostel (€96)\nAdded by Mira and 2 others\nYou owe €24. See your total balance →": "-24.00 eur · Hostel",
        // Brackets in the merchant's own name.
        "Pizza (large) (RON60)\nAdded by Mira\nYou owe RON20": "-20.00 ron · Pizza (large)",
        "Lunch (€10.00)\nAdded by Mira\nYou get back €5.00": null,
        "Weekly summary\nNothing new this week": null,
      },
    );
    wording(
      'the balance after the payment is left alone',
      amount: "84,00 lei",
      merchant: "MEGA STORE 0423",
      reads: {
        "Plată la MEGA STORE 0423, suma 84,00 lei. Sold 1.204,10 lei": "-84.00 ron · MEGA STORE 0423",
        "Plată la CAFE LUNA, suma 18,50 lei. Sold 980,00 lei": "-18.50 ron · CAFE LUNA",
        "Plată la CAFE LUNA, suma 18,50 lei": "-18.50 ron · CAFE LUNA",
      },
    );
    wording(
      'the balance before the payment is left alone',
      amount: "RON 12.50",
      merchant: "CAFE LUNA",
      reads: {
        "Balance RON 300.00. Paid RON 12.50 at CAFE LUNA": "-12.50 ron · CAFE LUNA",
        "Balance 295,00 RON. Paid 5,00 RON at BOOKNOOK": "-5.00 ron · BOOKNOOK",
        "Balance -RON12. Paid €5.00 at BOOKNOOK": "-5.00 eur · BOOKNOOK",
      },
    );
    wording(
      'the amount in the other currency can be the one that counts',
      amount: "61.20 RON",
      merchant: "HOSTEL LISBOA",
      reads: {
        "Paid 12.00 EUR (61.20 RON) at HOSTEL LISBOA": "-61.20 ron · HOSTEL LISBOA",
        "Paid 7.00 GBP (41.00 RON) at MUSEUM": "-41.00 ron · MUSEUM",
      },
    );
  });

  group('numbers that are no amounts', () {
    wording(
      'a date or a time right after the currency',
      amount: "25.40 RON",
      merchant: "MEGA STORE",
      reads: {
        "25.40 RON 29.12.2026 18:42 MEGA STORE": "-25.40 ron · MEGA STORE",
        "5,00 RON 30.12.2026 9:10 PETRO PLUS": "-5.00 ron · PETRO PLUS",
      },
    );
    wording(
      'a time alone after the currency',
      amount: "25.40 RON",
      reads: {"Paid 25.40 RON 18:42": "-25.40 ron", "Paid 5.00 RON 9:10": "-5.00 ron"},
    );
    wording(
      'dates and times around the amount',
      amount: "15.78",
      merchant: "CITY MARKET",
      reads: {
        "03.12.2026 18:42 paid 15.78 at CITY MARKET 03.12.2026 18:42": "-15.78 · CITY MARKET",
        "2026-12-04 09:10 paid 5.00 at PETRO PLUS 112 04.12.2026 09:10": "-5.00 · PETRO PLUS 112",
        "05/12/26 9:10 paid 5 at CAFE LUNA 05/12/26 9:10": "-5.00 · CAFE LUNA",
      },
    );
    wording(
      'a date beside the merchant ends its name',
      amount: "23.40 RON",
      merchant: "ZIPRIDE",
      reads: {
        "23.40 RON la ZIPRIDE 03.12.2026 18:42": "-23.40 ron · ZIPRIDE",
        "5,00 RON la PETRO PLUS 112 04.12.2026 09:10": "-5.00 ron · PETRO PLUS 112",
      },
    );
    wording(
      'a number of the shop directly before the amount',
      amount: "RON12.50",
      merchant: "BOOKNOOK",
      reads: {
        "BOOKNOOK RON12.50": "-12.50 ron · BOOKNOOK",
        "LA BAR 24 RON5.00": "-5.00 ron · LA BAR 24",
        "LA BAR 24 5.00 RON": "-5.00 ron · LA BAR 24",
        "SHOP 210 186,40 RON": "-186.40 ron · SHOP 210",
        "SHOP 8 1.186,40 RON": "-1186.40 ron · SHOP 8",
      },
    );
    wording(
      'a number and a currency in the title',
      amount: "186,40 RON",
      merchant: "CITY MARKET RO 3157",
      reads: {
        "CITY MARKET RO 3157\n186,40 RON": "-186.40 ron · CITY MARKET RO 3157",
        "SHOP RON 210\nRON 24.50": "-24.50 ron · SHOP RON 210",
        "24 HOURS\n5,00 RON": "-5.00 ron · 24 HOURS",
        "RON 5 SHOP\nRON 7.00": "-7.00 ron · RON 5 SHOP",
      },
    );
    wording(
      'a card, a code and an amount in one line',
      amount: "18,40",
      card: "4821",
      reads: {
        "Card ••4821: 18,40 aprobat 55120": "-18.40 · card 4821",
        "Card ••7730: 1.204,00 aprobat 99120": "-1204.00 · card 7730",
      },
    );
  });

  group('names', () {
    for (String shop in [
      "ZIPRIDE*TRIP",
      "RIDE* TRIP.EXAMPLE.COM",
      "7-Eleven",
      "H&M24",
      "A1",
      "Marks & Spencer",
      "St. Mary's",
      "CAFE \"LUNA\"",
      "MAD MAX",
      "ALL 4 YOU",
      "Café Căciulă",
      "Магазин 5",
      "Pizza (large)",
      "SHOP - MAIN ST.",
      "EUR SHOP",
      "at home",
    ]) {
      wording(
        'a merchant keeps its whole name: $shop',
        amount: "23.40 RON",
        merchant: "BOOKNOOK",
        reads: {
          "23.40 RON paid at BOOKNOOK. Available: 1,204.10 RON": "-23.40 ron · BOOKNOOK",
          "5.00 EUR paid at $shop. Available: 1,142.92 RON":
              "-5.00 eur · ${shop.replaceAll(RegExp(r'\.$'), "")}",
        },
      );
      wording(
        'a sample with this merchant reads others: $shop',
        amount: "23.40 RON",
        merchant: shop,
        reads: {
          "$shop\n23.40 RON with Northbank Card": "-23.40 ron · ${shop.replaceAll(RegExp(r'\.$'), "")}",
          "BOOKNOOK\n5.00 EUR with Northbank Card": "-5.00 eur · BOOKNOOK",
        },
      );
    }

    wording(
      'the card can be a name, digits or both',
      amount: "RON 18.45",
      merchant: "CITY MARKET",
      card: "Northbank Direct",
      reads: {
        "CITY MARKET\nRON 18.45 with Northbank Direct": "-18.45 ron · CITY MARKET · card Northbank Direct",
        "CAFE LUNA\n12,30 RON with Meridian Visa ••1234": "-12.30 ron · CAFE LUNA · card Meridian Visa ••1234",
        "CAFE LUNA\n12,30 RON with ••1234": "-12.30 ron · CAFE LUNA · card ••1234",
        "Your card Northbank Direct was added": null,
      },
    );
    wording(
      'the card can come before the amount',
      amount: "18.45 RON",
      merchant: "CITY MARKET",
      card: "Northbank Direct",
      reads: {
        "Northbank Direct: 18.45 RON at CITY MARKET": "-18.45 ron · CITY MARKET · card Northbank Direct",
        "Visa 24: 7,00 RON at BOOKNOOK": "-7.00 ron · BOOKNOOK · card Visa 24",
      },
    );
    for (String mask in ["**", "••", "...", "x", "*", "•••• •••• •••• "]) {
      wording(
        'the last digits read behind any mask: $mask',
        amount: "15.78",
        card: "9234",
        reads: {
          "paid 15.78 with **9234": "-15.78 · card 9234",
          "paid 5.00 with $mask 7730": "-5.00 · card 7730",
        },
      );
    }
  });

  group('words that are free or required', () {
    wording(
      'only the amount has to be marked',
      amount: "15.78",
      reads: {
        "paid 15.78 with **9234": "-15.78",
        "paid 7.00": "-7.00",
        "You paid RON 7.00 yesterday": "-7.00 ron",
        "Your code is 448251": null,
      },
    );
    wording(
      'a free word can differ, be missing or be several',
      amount: "RON 9.50",
      merchant: "CAFE LUNA",
      reads: {
        "Hi Mira! Card payment RON 9.50 to CAFE LUNA today": "-9.50 ron · CAFE LUNA",
        "Card payment RON 5.00 to BOOKNOOK today": "-5.00 ron · BOOKNOOK",
        "Good news, Radu Pop. Card payment RON 5.00 to BOOKNOOK today, thank you": "-5.00 ron · BOOKNOOK",
        // The word beside the merchant is required, so a wording without it shows as unreadable.
        "Card payment RON 5.00 to BOOKNOOK": "[noMatch]",
        "Card refused RON 5.00 to BOOKNOOK today": null,
      },
    );
    wording(
      'a notification that only shares a word with payments is left out',
      amount: "RON 18.45",
      merchant: "CITY MARKET",
      reads: {
        "RON 18.45 at CITY MARKET": "-18.45 ron · CITY MARKET",
        "Update your app to stay safe": null,
        "Meet us at the branch on 03.12.2026 at 18:42": null,
        "Your code is 448251. Use it at checkout": null,
        "Refused at CITY MARKET: 18.45 RON": "[noMatch]",
      },
    );
    wording(
      'a text without any number is no payment, even with all required words',
      amount: "RON18.10",
      merchant: "Picnic snacks",
      reads: {
        "Picnic snacks (RON36.20)\nAdded by Mira\nYou owe RON18.10.": "-18.10 ron · Picnic snacks",
        "Weekly summary\nYou owe nothing this week": null,
        // With a number, it may be a payment in a wording that changed.
        "Weekly summary\nYou owe 18.10 this week": "[noMatch]",
      },
    );
    wording(
      'the word after the punctuation is required when nothing else shows a payment',
      amount: "RON 24.50",
      merchant: "COOP",
      reads: {
        "COOP\nRON 24.50 · Visa ••1234": "-24.50 ron · COOP",
        "KIOSK\n5,00 EUR · Visa ••1234": "-5.00 eur · KIOSK",
        "Offer\n10 EUR cashback, this week only": null,
      },
    );
    wording(
      'an amount that has its line to itself has it in every payment',
      amount: "RON 24.50",
      merchant: "COOP",
      reads: {
        "COOP\nRON 24.50": "-24.50 ron · COOP",
        "KIOSK\n5,00 EUR": "-5.00 eur · KIOSK",
        "Offer\n10 EUR cashback, this week only": "[noMatch]",
      },
    );
    wording(
      'the punctuation and a number after the amount are required when no word is there',
      amount: "RON 24.50",
      merchant: "COOP",
      reads: {
        "COOP\nRON 24.50 · ••1234": "-24.50 ron · COOP",
        "KIOSK\n5,00 EUR · ••7730": "-5.00 eur · KIOSK",
        "Offer\n10 EUR cashback, this week only": "[noMatch]",
      },
    );
    wording(
      'a word can be made required to leave out other notifications',
      amount: "RON 18.45",
      merchant: "CITY MARKET",
      require: ["approved"],
      reads: {
        "RON 18.45 at CITY MARKET was approved": "-18.45 ron · CITY MARKET",
        "RON 5.00 at CAFE LUNA was approved": "-5.00 ron · CAFE LUNA",
        "RON 5.00 at CAFE LUNA was declined": "[noMatch]",
      },
    );
    wording(
      'a required word is no part of another word',
      amount: "RON 5.00",
      merchant: "CAFE LUNA",
      reads: {
        "Spent RON 5.00 by Mira at CAFE LUNA": "-5.00 ron · CAFE LUNA",
        "Spent RON 7.00 by Beatrice at BOOKNOOK": "-7.00 ron · BOOKNOOK",
      },
    );
    wording(
      'spaces and capitals don\'t matter',
      amount: "RON 12.50",
      merchant: "CAFE LUNA",
      reads: {
        "Card payment RON 12.50 at CAFE LUNA": "-12.50 ron · CAFE LUNA",
        "CARD  PAYMENT\u00A0RON  7.00 AT BOOKNOOK": "-7.00 ron · BOOKNOOK",
        "Card payment\nRON 7.00\nat BOOKNOOK": "-7.00 ron · BOOKNOOK",
      },
    );
  });

  group('a sample that can\'t be read as marked says so', () {
    void misread(String name, String message, NotificationMarks Function() marks, String? reads) {
      test(name, () {
        CapturedNotification sample = notificationOf(message);
        NotificationMarks made = marks();
        MarkedSampleParse read =
            readMarkedSample(buildMarkedTemplate(sample.message, made), sample, made);
        expect(read.asMarked, isFalse);
        expect(readOf(read.parse), reads);
      });
    }

    misread(
      'another amount comes first when the words before the marked one are freed',
      "Total RON 36.20. You owe RON 18.10 now",
      () => marked("Total RON 36.20. You owe RON 18.10 now", amount: "RON 18.10", free: ["You", "owe"]),
      "-36.20 ron",
    );
    misread(
      'a merchant has no end when the word after it is freed',
      "CAFE LUNA paid RON 5.00",
      () => marked("CAFE LUNA paid RON 5.00", amount: "RON 5.00", merchant: "CAFE LUNA", free: ["paid"]),
      "-5.00 ron · C",
    );
    misread(
      'the marked word is no amount',
      "Card payment RON 5.00",
      () => marked("Card payment RON 5.00", amount: "payment"),
      "[noAmount]",
    );
  });

  test('a long text is read up to a point, and nothing that goes on after it is', () {
    const String sample = "Paid RON 24.50 at COOP";
    MarkedNotificationTemplate template =
        buildMarkedTemplate(sample, marked(sample, amount: "RON 24.50", merchant: "COOP"));
    String more = "\n" + "RON 5 at " * 400;
    expect(readOf(template.parse(notificationOf("$sample$more"))), "-24.50 ron · COOP");
    expect(readOf(template.parse(notificationOf("Paid RON 24.50 at ${"COOP " * 400}"))), "[noMatch]");
  });

  group('the original amount and the balance', () {
    wording(
      'a payment abroad with the balance of a pot',
      amount: "RON116.40",
      original: "€21.70",
      balance: "lei1,840.20",
      card: "Spending pot RON",
      reads: const {
        "Booknook\n💸 RON116.40 (€21.70) paid. Spending pot RON balance: lei1,840.20":
            "-116.40 ron · -21.70 eur · card Spending pot RON · balance 1840.20 ron",
        "Booknook\n💸 RON116.40 paid. Spending pot RON balance: lei1,840.20":
            "-116.40 ron · card Spending pot RON · balance 1840.20 ron",
        "Booknook\n💸 RON116.40 (€21.70) paid. Spending pot RON": "-116.40 ron · -21.70 eur · card Spending pot RON",
        "Booknook\n💸 RON116.40 paid. Spending pot RON": "-116.40 ron · card Spending pot RON",
        "Booknook\n💸 RON116.40 paid. Travel balance: lei-40.20": "-116.40 ron · card Travel · balance -40.20 ron",
        "Booknook\n💸 €9.00 paid. Trip EUR balance: €12.50": "-9.00 eur · card Trip EUR · balance 12.50 eur",
        "Booknook\nNew offers for you": null,
      },
    );
    wording(
      'the original amount before the amount',
      amount: "RON116.40",
      original: "€21.70",
      merchant: "BOOKNOOK",
      reads: const {
        "Northbank\nYou paid €21.70 (RON116.40) at BOOKNOOK": "-116.40 ron · -21.70 eur · BOOKNOOK",
        "Northbank\nYou paid RON 80.00 at CAFE LUNA": "-80.00 ron · CAFE LUNA",
        "Northbank\nYou paid \$8.00 (RON36.40) at DINER": "-36.40 ron · -8.00 usd · DINER",
      },
    );
    wording(
      'the original amount at the start',
      amount: "116.40 RON",
      original: "21.70 EUR",
      merchant: "BOOKNOOK",
      reads: const {
        "BOOKNOOK\n21.70 EUR (116.40 RON)": "-116.40 ron · -21.70 eur · BOOKNOOK",
        "CAFE LUNA\n80.00 RON": "-80.00 ron · CAFE LUNA",
        "CAFE LUNA\nOffer, 10 EUR cashback": "[noMatch]",
      },
    );
    wording(
      'the original amount after the merchant',
      amount: "116.40 RON",
      original: "21.70 EUR",
      merchant: "BOOKNOOK",
      reads: const {
        "Northbank\nPaid 116.40 RON at BOOKNOOK (21.70 EUR)": "-116.40 ron · -21.70 eur · BOOKNOOK",
        "Northbank\nPaid 80.00 RON at CAFE LUNA": "-80.00 ron · CAFE LUNA",
        "Northbank\nPaid 80.00 RON at CAFE 24 LUNA (5 USD)": "-80.00 ron · -5.00 usd · CAFE 24 LUNA",
      },
    );
    wording(
      'the original amount in words',
      amount: "116.40 RON",
      original: "21.70 EUR",
      merchant: "BOOKNOOK",
      reads: const {
        "Northbank\nPaid 116.40 RON at BOOKNOOK. Original amount: 21.70 EUR. Rate 5.3641":
            "-116.40 ron · -21.70 eur · BOOKNOOK",
        "Northbank\nPaid 80.00 RON at CAFE LUNA. Rate 1": "-80.00 ron · CAFE LUNA",
      },
    );
    wording(
      'a balance in a sentence of its own',
      amount: "20.00 RON",
      balance: "500.00 RON",
      merchant: "CAFE LUNA",
      reads: const {
        "Northbank\nPaid 20.00 RON at CAFE LUNA. Your new balance is 500.00 RON.":
            "-20.00 ron · CAFE LUNA · balance 500.00 ron",
        "Northbank\nPaid 1,250.00 RON at BOOKNOOK. Your new balance is -750.00 RON.":
            "-1250.00 ron · BOOKNOOK · balance -750.00 ron",
        "Northbank\nPaid 20.00 RON at CAFE LUNA.": "-20.00 ron · CAFE LUNA",
        "Northbank\nPaid 20.00 RON at CAFE LUNA": "-20.00 ron · CAFE LUNA",
      },
    );
    wording(
      'a balance between two other statements',
      amount: "20.00 RON",
      balance: "500.00 RON",
      merchant: "CAFE LUNA",
      card: "4821",
      reads: const {
        "Northbank\nPaid 20.00 RON · CAFE LUNA · Available: 500.00 RON · Card 4821":
            "-20.00 ron · CAFE LUNA · card 4821 · balance 500.00 ron",
        "Northbank\nPaid 20.00 RON · CAFE LUNA · Card 4821": "-20.00 ron · CAFE LUNA · card 4821",
      },
    );
    wording(
      'a balance before the payment',
      amount: "20.00 RON",
      balance: "500.00 RON",
      reads: const {
        "Northbank\nBalance: 500.00 RON. 20.00 RON paid at CAFE": "-20.00 ron · balance 500.00 ron",
        "Northbank\n20.00 RON paid at CAFE": "-20.00 ron",
      },
    );
    wording(
      'a balance without a currency',
      amount: "20.00",
      balance: "1.500,25",
      reads: const {
        "Northbank\nPurchase 20.00 CAFE LUNA. Avail. balance 1.500,25": "-20.00 · balance 1500.25",
        "Northbank\nPurchase 20.00 CAFE LUNA": "-20.00",
        "Northbank\nPurchase 20.00 CAFE LUNA. Avail. balance: 80": "-20.00 · balance 80.00",
      },
    );
    wording(
      'a balance told by the word after it',
      amount: "20.00 RON",
      balance: "500.00 RON",
      reads: const {
        "Northbank\nSpent 20.00 RON, 500.00 RON left": "-20.00 ron · balance 500.00 ron",
        "Northbank\nSpent 20.00 RON": "-20.00 ron",
        "Northbank\nSpent 20.00 RON, 5.00 RON cashback": "-20.00 ron",
      },
    );
    wording(
      'a balance on a line of its own',
      amount: "RON 20.00",
      balance: "RON 500.00",
      merchant: "CAFE LUNA",
      reads: const {
        "CAFE LUNA\nRON 20.00\nRON 500.00": "-20.00 ron · CAFE LUNA · balance 500.00 ron",
        "BOOKNOOK\nRON 35.00": "-35.00 ron · BOOKNOOK",
      },
    );
    wording(
      'a balance after a time',
      amount: "RON 20.00",
      balance: "RON 500.00",
      reads: const {
        "Northbank\nPaid RON 20.00. Balance at 14:05: RON 500.00": "-20.00 ron · balance 500.00 ron",
        "Northbank\nPaid RON 21.00. Balance at 9:15: RON 479.00": "-21.00 ron · balance 479.00 ron",
      },
    );
    wording(
      'a balance after a short word and a date',
      amount: "20.00 RON",
      balance: "500.00 RON",
      card: "4821",
      reads: const {
        "Northbank\nCard 4821 debited 20.00 RON on 12 May 14:05, bal. 500.00 RON":
            "-20.00 ron · card 4821 · balance 500.00 ron",
        "Northbank\nCard 4821 debited 21.00 RON on 3 June 9:05, bal. 479.00 RON":
            "-21.00 ron · card 4821 · balance 479.00 ron",
        "Northbank\nCard 4821 debited 21.00 RON on 3 June 9:05": "-21.00 ron · card 4821",
      },
    );
    wording(
      'an amount alone with the balance on its line',
      amount: "RON 20.00",
      balance: "RON 500.00",
      merchant: "CAFE LUNA",
      reads: const {
        "CAFE LUNA\nRON 20.00 balance RON 500.00": "-20.00 ron · CAFE LUNA · balance 500.00 ron",
        "BOOKNOOK\nRON 35.00": "-35.00 ron · BOOKNOOK",
        "BOOKNOOK\nRON 35.00 cashback for you": "[noMatch]",
      },
    );

    // The wordings that a payment can have, with a place for the original amount and one for the balance.
    const Map<String, List<String>> layouts = {
      "💸 {A}{O} paid. {C}{B}": [" ({O})", " balance: {B}"],
      "You paid {A}{O} at {M}{B}": [" ({O})", ". Balance: {B}"],
      "You paid {O}{A} at {M}. {B}Card {C}": ["{O} = ", "Available balance {B}. "],
      "Card {C}: {A} at {M}{O}{B}": [" [{O}]", ", balance {B}"],
      "{M} {A}{O}{B}": [" / {O}", "\nAvailable: {B}"],
      "Purchase at {M}{O} for {A} with card {C}.{B}": [" ({O})", " You have {B} left."],
      "{B}Paid: {A}{O} · {M}": [" · {O}", "Balance {B}. "],
      "{A}{O} with {C}{B}": [" ≈ {O}", "\n{B}"],
    };
    for (var MapEntry(key: layout, value: [String originalPart, String balancePart]) in layouts.entries) {
      test('reads the same with and without them: ${layout.replaceAll("\n", "|")}', () {
        String text(
          ({String a, String o, String b, String m, String c}) of, {
          required bool original,
          required bool balance,
        }) =>
            "Northbank\n$layout"
                .replaceFirst("{O}", original ? originalPart : "")
                .replaceFirst("{B}", balance ? balancePart : "")
                .replaceFirst("{A}", of.a)
                .replaceFirst("{O}", of.o)
                .replaceFirst("{B}", of.b)
                .replaceFirst("{M}", of.m)
                .replaceFirst("{C}", of.c);
        const sampled = (a: "RON 116.40", o: "€21.70", b: "RON 1,840.20", m: "BOOKNOOK", c: "4821");
        const others = [
          (a: "RON 9.00", o: "\$2.10", b: "RON 12.00", m: "CAFE LUNA", c: "7730"),
          (a: "1.250,00 RON", o: "230,50 EUR", b: "-80,00 RON", m: "MARKET 24", c: "0012"),
        ];
        for (var (bool marksOriginal, bool marksBalance) in [(true, true), (true, false), (false, true)]) {
          String sample = text(sampled, original: marksOriginal, balance: marksBalance);
          NotificationMarks plain = marked(
            sample,
            amount: sampled.a,
            merchant: layout.contains("{M}") ? sampled.m : null,
            card: layout.contains("{C}") ? sampled.c : null,
          );
          NotificationMarks full = marked(
            sample,
            amount: sampled.a,
            original: marksOriginal ? sampled.o : null,
            balance: marksBalance ? sampled.b : null,
            merchant: layout.contains("{M}") ? sampled.m : null,
            card: layout.contains("{C}") ? sampled.c : null,
          );
          MarkedNotificationTemplate template = buildMarkedTemplate(sample, full);
          expect(readMarkedSample(template, notificationOf(sample), full).asMarked, isTrue,
              reason: "${readOf(template.parse(notificationOf(sample)))} from ${template.pattern}");
          for (var of in [sampled, ...others]) {
            for (var (bool original, bool balance) in [(true, true), (true, false), (false, true), (false, false)]) {
              if (original && !marksOriginal || balance && !marksBalance) continue;
              CapturedNotification n = notificationOf(text(of, original: original, balance: balance));
              NotificationParse parse = template.parse(n);
              String reason = "${n.message}: ${readOf(parse)} from ${template.pattern}";
              expect(parse.ok, isTrue, reason: reason);
              expect(parse.printedAmount, of.a.replaceAll("RON", "").trim(), reason: reason);
              expect(parse.printedOriginal?.text, original ? of.o : null, reason: reason);
              expect(parse.printedBalance?.text, balance ? of.b : null, reason: reason);
              if (layout.contains("{M}")) expect(parse.merchant, of.m, reason: reason);
              if (layout.contains("{C}")) expect(parse.card, of.c, reason: reason);
              // Versions up to 7.4.0 read "pattern". It has to find the same amount.
              RegExpMatch? earlier =
                  RegExp(template.earlierPattern!, caseSensitive: false, unicode: true).firstMatch(n.message);
              if (of.a.startsWith("RON")) {
                expect(earlier?.namedGroup("amount"), of.a.replaceAll("RON", "").trim(), reason: "earlier $reason");
              }
              // What the same template reads without the two marks, it reads with them.
              NotificationParse before = buildMarkedTemplate(sample, plain).parse(n);
              if (before.ok) {
                expect([parse.amount, parse.currency, parse.merchant, parse.card],
                    [before.amount, before.currency, before.merchant, before.card], reason: reason);
              }
            }
          }
        }
      });
    }
  });
}
