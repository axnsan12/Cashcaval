import 'package:budget/struct/merchantNames.dart';
import 'package:flutter_test/flutter_test.dart';

// Merchant keys, location tokens, fallback names and text similarity
// (docs/features/merchant-rename-rules.md §6.1 and §6.7). The merchants are invented.

void main() {
  group('normalizeMerchant', () {
    test('turns the raw texts of the §6.1 table into their keys', () {
      Set<String> locations = {'LAKESIDE'};
      Map<String, String> table = {
        'ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL': 'ZIPRIDE *TRIP',
        'ZipRide*Eats 2611': 'ZIPRIDE*EATS',
        'FRESHMART 0423 LAKESIDE': 'FRESHMART',
        'PAYFLOW*GADGETHUB.RO': 'PAYFLOW*GADGETHUB.RO',
        'Caf? Luna SRL': 'CAF? LUNA SRL',
        'EPOS 03/11/2026 CAFE LUNA': 'CAFE LUNA',
      };
      table.forEach((raw, key) {
        expect(normalizeMerchant(raw, locationTokens: locations), key, reason: raw);
      });
    });

    test('drops diacritics and upper-cases', () {
      expect(normalizeMerchant('Café Luna'), 'CAFE LUNA');
      expect(normalizeMerchant('Ștrudel Țăndări'), 'STRUDEL TANDARI');
      expect(normalizeMerchant('Größe Bäckerei'), 'GROSSE BACKEREI');
      expect(normalizeMerchant('Smørbrød Łąka'), 'SMORBROD LAKA');
      // Decomposed text: "e" followed by a combining acute accent.
      expect(normalizeMerchant('Cafe\u0301 Luna'), 'CAFE LUNA');
    });

    test("keeps '?' and the other key characters, and spaces out the rest", () {
      expect(normalizeMerchant('Caf? Luna'), 'CAF? LUNA');
      expect(normalizeMerchant("Ben & Jo's #1 Grill+Bar"), "BEN & JO'S #1 GRILL+BAR");
      expect(normalizeMerchant('FRESHMART, (LAKESIDE)  "EXPRESS"'), 'FRESHMART LAKESIDE EXPRESS');
    });

    test('drops leading payment words and the dates and times among them', () {
      expect(normalizeMerchant('POS 03/11/2026 ZIPRIDE*TRIP'), 'ZIPRIDE*TRIP');
      expect(normalizeMerchant('PURCHASE CARD ****4821 18:42 FRESHMART'), 'FRESHMART');
      expect(normalizeMerchant('CARD'), 'CARD');
    });

    test('strips trailing noise one token at a time', () {
      expect(normalizeMerchant('FRESHMART 18:42'), 'FRESHMART');
      expect(normalizeMerchant('FRESHMART 03.11.2026 2026-11-03 03/11'), 'FRESHMART');
      expect(normalizeMerchant('FRESHMART TID:00123'), 'FRESHMART');
      expect(normalizeMerchant('FRESHMART RRN612345 #77'), 'FRESHMART');
      expect(normalizeMerchant('FRESHMART ****4821'), 'FRESHMART');
      expect(normalizeMerchant('FRESHMART XX4821'), 'FRESHMART');
      expect(normalizeMerchant('FRESHMART ROU'), 'FRESHMART');
      expect(normalizeMerchant('FRESHMART SHOP.FRESHMART.COM/ORDERS RO'), 'FRESHMART');
    });

    test('keeps noise that sits before the merchant text ends', () {
      expect(normalizeMerchant('SP 4411 NORTHGYM'), 'SP 4411 NORTHGYM');
      expect(normalizeMerchant('FRESHMART 0423 EXPRESS'), 'FRESHMART 0423 EXPRESS');
    });

    test('never strips the first token', () {
      expect(normalizeMerchant('GADGETHUB.RO'), 'GADGETHUB.RO');
      expect(normalizeMerchant('NL 2611'), 'NL');
      expect(normalizeMerchant('LAKESIDE', locationTokens: {'LAKESIDE'}), 'LAKESIDE');
    });

    test('gives an empty key for empty text', () {
      expect(normalizeMerchant(''), '');
      expect(normalizeMerchant(' -- '), '--');
      expect(normalizeMerchant('()'), '');
    });
  });

  group('learnLocationTokens', () {
    test('learns a token that ends the keys of 3 different merchants', () {
      Set<String> tokens = learnLocationTokens([
        'FRESHMART 0423 LAKESIDE',
        'BOOKNOOK LAKESIDE',
        'CAFE LUNA LAKESIDE',
        'ZIPRIDE *TRIP',
      ]);
      expect(tokens, {'LAKESIDE'});
      expect(normalizeMerchant('FRESHMART 0423 LAKESIDE', locationTokens: tokens), 'FRESHMART');
    });

    test('needs 3 merchants, not 3 keys', () {
      expect(learnLocationTokens(['FRESHMART LAKESIDE', 'BOOKNOOK LAKESIDE']), isEmpty);
      // Three variants of one merchant: FRESHMART once the store numbers go.
      expect(
        learnLocationTokens([
          'FRESHMART 0423 LAKESIDE',
          'FRESHMART 0424 LAKESIDE',
          'FRESHMART LAKESIDE',
        ]),
        isEmpty,
      );
    });

    test('never learns a token that starts a key', () {
      expect(
        learnLocationTokens([
          'FRESHMART LAKESIDE',
          'BOOKNOOK LAKESIDE',
          'CAFE LUNA LAKESIDE',
          'LAKESIDE CINEMA',
        ]),
        isEmpty,
      );
      // A one-token key starts with its only token.
      expect(
        learnLocationTokens([
          'FRESHMART LAKESIDE',
          'BOOKNOOK LAKESIDE',
          'CAFE LUNA LAKESIDE',
          'LAKESIDE',
        ]),
        isEmpty,
      );
    });

    test('strips a city that the bank writes before the country', () {
      String raw = 'POS 03/11/2026 ZIPRIDE*TRIP AMSTERDAM NL';
      Set<String> tokens = learnLocationTokens([
        normalizeMerchant(raw),
        normalizeMerchant('BOOKNOOK AMSTERDAM NL'),
        normalizeMerchant('CAFE LUNA AMSTERDAM'),
      ]);
      expect(tokens, {'AMSTERDAM'});
      expect(normalizeMerchant(raw, locationTokens: tokens), 'ZIPRIDE*TRIP');
    });
  });

  group('fallbackMerchantName', () {
    test('gives the names of §6.7', () {
      expect(fallbackMerchantName('ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL'), 'Zipride');
      expect(fallbackMerchantName('Café Luna SRL'), 'Café Luna');
      expect(fallbackMerchantName('PAYFLOW*GADGETHUB.RO'), 'Gadgethub.ro');
    });

    test('strips noise, facilitators and legal forms and keeps the case of mixed text', () {
      expect(fallbackMerchantName('EPOS 03/11/2026 CAFE LUNA'), 'Cafe Luna');
      expect(fallbackMerchantName('ZipRide*Eats 2611'), 'ZipRide');
      expect(fallbackMerchantName('SQ *FRESHMART EXPRESS'), 'Freshmart Express');
      expect(fallbackMerchantName('AUTOFIX SERVICE S.R.L.'), 'Autofix Service');
      expect(fallbackMerchantName('BookNook Ltd.'), 'BookNook');
      expect(fallbackMerchantName('Caf? Luna SRL'), 'Caf? Luna');
      expect(fallbackMerchantName('NORTHGYM/LAKESIDE'), 'Northgym');
    });

    test('uses location tokens', () {
      expect(
        fallbackMerchantName('FRESHMART 0423 LAKESIDE', locationTokens: {'LAKESIDE'}),
        'Freshmart',
      );
      expect(fallbackMerchantName('FRESHMART 0423 LAKESIDE'), 'Freshmart 0423 Lakeside');
    });

    test('keeps a facilitator or a legal form that stands alone', () {
      expect(fallbackMerchantName('PAYPAL'), 'Paypal');
      expect(fallbackMerchantName('SRL'), 'Srl');
      expect(fallbackMerchantName(''), '');
    });
  });

  group('web addresses', () {
    // Each entry is the raw text, its merchant key and its fallback name.
    const List<(String, String, String)> cases = [
      // A processor or terminal code before the address: the address is the merchant.
      ('EA*BARSHAKER.RO', 'EA*BARSHAKER.RO', 'Barshaker.ro'),
      ('EA *BARSHAKER.RO', 'EA *BARSHAKER.RO', 'Barshaker.ro'),
      ('EA * BARSHAKER.RO', 'EA * BARSHAKER.RO', 'Barshaker.ro'),
      ('ea*barshaker.ro', 'EA*BARSHAKER.RO', 'Barshaker.ro'),
      ('SP *BEANBAG.COM', 'SP *BEANBAG.COM', 'Beanbag.com'),
      ('TST*BEANBAG.IO', 'TST*BEANBAG.IO', 'Beanbag.io'),
      ('POS*BEANBAG.IO', 'POS*BEANBAG.IO', 'Beanbag.io'),
      ('PAYU*LEMONSTAND.RO', 'PAYU*LEMONSTAND.RO', 'Lemonstand.ro'),
      ('PAYU LEMONSTAND.RO', 'PAYU LEMONSTAND.RO', 'Lemonstand.ro'),
      ('PAYPAL *EA*LEMONSTAND.RO', 'PAYPAL *EA*LEMONSTAND.RO', 'Lemonstand.ro'),
      ('PAYFLOW*GADGETHUB.RO', 'PAYFLOW*GADGETHUB.RO', 'Gadgethub.ro'),
      // The address alone, in either case, with a subdomain, a path or a second-level domain.
      ('BARSHAKER.RO', 'BARSHAKER.RO', 'Barshaker.ro'),
      ('barshaker.ro', 'BARSHAKER.RO', 'Barshaker.ro'),
      ('Barshaker.ro', 'BARSHAKER.RO', 'Barshaker.ro'),
      ('BarShaker.ro', 'BARSHAKER.RO', 'BarShaker.ro'),
      ('WWW.BARSHAKER.RO', 'WWW.BARSHAKER.RO', 'Barshaker.ro'),
      ('www.barshaker.ro', 'WWW.BARSHAKER.RO', 'Barshaker.ro'),
      ('PAY.BOOKNOOK.IO', 'PAY.BOOKNOOK.IO', 'Booknook.io'),
      ('SHOP.HELP.BOOKNOOK.COM', 'SHOP.HELP.BOOKNOOK.COM', 'Booknook.com'),
      ('DOMAINHUB.COM/BILL', 'DOMAINHUB.COM/BILL', 'Domainhub.com'),
      ('domainhub.com/bill?id=7', 'DOMAINHUB.COM/BILL?ID 7', 'Domainhub.com'),
      ('WEBSHOP.CO.UK', 'WEBSHOP.CO.UK', 'Webshop.co.uk'),
      ('PAYPAL *WEBSHOP.CO.UK', 'PAYPAL *WEBSHOP.CO.UK', 'Webshop.co.uk'),
      ('WEBSHOP.COM.RO', 'WEBSHOP.COM.RO', 'Webshop.com.ro'),
      ('KIOSK.CO', 'KIOSK.CO', 'Kiosk.co'),
      ('CAFÉ-LUNA.RO', 'CAFE-LUNA.RO', 'Café-luna.ro'),
      // Noise after the address goes, a place that no rule has learned stays.
      ('EA*BARSHAKER.RO 4411', 'EA*BARSHAKER.RO', 'Barshaker.ro'),
      ('EA*BARSHAKER.RO RO', 'EA*BARSHAKER.RO', 'Barshaker.ro'),
      ('POS 03/11/2026 EA*BARSHAKER.RO', 'EA*BARSHAKER.RO', 'Barshaker.ro'),
      ('BOOKNOOK.IO AMSTERDAM NL', 'BOOKNOOK.IO AMSTERDAM', 'Booknook.io Amsterdam'),
      ('TG*GADGETHUB.RO BUCURESTI RO', 'TG*GADGETHUB.RO BUCURESTI', 'Gadgethub.ro Bucuresti'),
      // A merchant name before the address: the address is noise, as before.
      ('ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL', 'ZIPRIDE *TRIP', 'Zipride'),
      ('FRESHMART SHOP.FRESHMART.COM/ORDERS RO', 'FRESHMART', 'Freshmart'),
      ('Café Luna www.cafeluna.ro', 'CAFE LUNA', 'Café Luna'),
      // Words around the address that are not a prefix leave the text alone.
      ('Paid at GADGETHUB.RO today', 'PAID AT GADGETHUB.RO TODAY', 'Paid at GADGETHUB.RO today'),
      ('ZIPRIDE*EATS.ZIPRIDE.COM', 'ZIPRIDE*EATS.ZIPRIDE.COM', 'Zipride'),
      // Words of 1 to 3 letters before an address stand for a longer text, so the address is the
      // merchant. A word of 4 letters or more, or one with a digit, is a merchant name.
      ('EA BARSHAKER.RO', 'EA BARSHAKER.RO', 'Barshaker.ro'),
      ('EA SP BEANBAG.COM', 'EA SP BEANBAG.COM', 'Beanbag.com'),
      ('BAR SHOP.RO', 'BAR SHOP.RO', 'Shop.ro'),
      ('ZIPRIDE BARSHAKER.RO', 'ZIPRIDE', 'Zipride'),
      ('EA1 BARSHAKER.RO', 'EA1', 'Ea1'),
    ];

    test('give the keys and names of the table', () {
      for (var (raw, key, name) in cases) {
        expect(normalizeMerchant(raw), key, reason: 'key of $raw');
        expect(fallbackMerchantName(raw), name, reason: 'name of $raw');
      }
    });

    test('keep two domains apart in the key', () {
      expect(normalizeMerchant('EA*BARSHAKER.RO'), isNot(normalizeMerchant('EA*BEANBAG.RO')));
      expect(normalizeMerchant('PAYU BARSHAKER.RO'), isNot(normalizeMerchant('PAYU BEANBAG.RO')));
      expect(normalizeMerchant('BARSHAKER.RO'), isNot(normalizeMerchant('BARSHAKER.COM')));
    });

    test('keep the key of a text with a merchant name in front of the address', () {
      expect(normalizeMerchant('FRESHMART SHOP.FRESHMART.COM'), 'FRESHMART');
      expect(normalizeMerchant('PAYU FRESHMART SHOP.FRESHMART.COM'), 'PAYU FRESHMART');
    });

    test('a location token after the address goes', () {
      expect(
        fallbackMerchantName('BOOKNOOK.IO AMSTERDAM NL', locationTokens: {'AMSTERDAM'}),
        'Booknook.io',
      );
      expect(
        normalizeMerchant('EA*BARSHAKER.RO LAKESIDE', locationTokens: {'LAKESIDE'}),
        'EA*BARSHAKER.RO',
      );
    });

    test('a facilitator or a code that stands alone stays', () {
      expect(fallbackMerchantName('EA*'), 'Ea');
      expect(normalizeMerchant('PAYU'), 'PAYU');
    });
  });

  group('textSimilarity of web addresses', () {
    test('compares the merchant label and not the domain suffix', () {
      expect(similarityWords('EA*BARSHAKER.RO'), {'barshaker'});
      expect(similarityWords('SHOP.BEANBAG.COM'), {'shop', 'beanbag'});
      expect(textSimilarity('EA*BARSHAKER.RO', 'BARSHAKER.RO'), 1);
      expect(textSimilarity('Barshaker', 'EA*BARSHAKER.RO'), 1);
      expect(textSimilarity('BARSHAKER.COM', 'BEANBAG.COM'), 0);
      expect(textSimilarity('WWW.BARSHAKER.NET', 'WWW.BEANBAG.ORG'), 0);
    });
  });

  group('textSimilarity', () {
    test('scores the pairs of external plan §7.6 example 5', () {
      String x1 = 'ILINCA BRAD november';
      String x2 = 'AUTOFIX SERVICE SRL';
      expect(textSimilarity('Rent Ilinca', x1), 0.5);
      expect(textSimilarity('Car service', x1), 0);
      expect(textSimilarity('Car service', x2), 0.5);
      expect(textSimilarity('Rent Ilinca', x2), 0);
    });

    test('folds diacritics and case, and matches prefixes', () {
      expect(textSimilarity('Café Luna', 'CAFE LUNA SRL'), 1);
      expect(textSimilarity('Fresh', 'FRESHMART EXPRESS'), 1);
      expect(textSimilarity('ZipRide', 'ZIPRIDE*TRIP'), 1);
    });

    test('ignores short words, digits and stop words', () {
      expect(similarityWords('Transfer 500 RON to Ilinca SRL'), {'ilinca'});
      expect(textSimilarity('Transfer RON', 'Transfer RON'), 0);
      expect(textSimilarity('', 'FRESHMART'), 0);
    });

    test('is symmetric', () {
      expect(
        textSimilarity('zip zipcar', 'zipride other'),
        textSimilarity('zipride other', 'zip zipcar'),
      );
    });
  });

  test('containsWebAddress finds host names', () {
    expect(containsWebAddress('help.zipride.com'), isTrue);
    expect(containsWebAddress('Paid at GADGETHUB.RO'), isTrue);
    expect(containsWebAddress('EA*BARSHAKER.RO'), isTrue);
    expect(containsWebAddress('SP *BEANBAG.COM'), isTrue);
    expect(containsWebAddress('ZIPRIDE*EATS'), isFalse);
    expect(containsWebAddress('Café Luna'), isFalse);
    expect(containsWebAddress('03.11.2026'), isFalse);
  });

  test('foldDiacritics keeps the case', () {
    expect(foldDiacritics('Café Ștrudel Æble'), 'Cafe Strudel AEble');
  });
}
