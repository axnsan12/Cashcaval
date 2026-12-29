import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:flutter_test/flutter_test.dart';

// The rename rule engine (docs/features/merchant-rename-rules.md §6.2–§6.8). The merchants, people
// and accounts are invented.

RenameRule rule(
  String pk,
  String pattern,
  String name, {
  String? account,
  int appliesTo = renameRuleAppliesToExternalRows | renameRuleAppliesToCsvImport,
  RenameRuleOrigin origin = RenameRuleOrigin.manual,
  bool enabled = true,
  int priority = 0,
  DateTime? created,
}) => RenameRule(
  pk: pk,
  pattern: pattern,
  displayName: name,
  externalAccountFk: account,
  appliesTo: appliesTo,
  origin: origin,
  enabled: enabled,
  priority: priority,
  dateCreated: created ?? DateTime(2026, 11, 1),
);

RenameRule declined(String pk, String pattern) =>
    rule(pk, pattern, '', origin: RenameRuleOrigin.declined, enabled: false);

const int external = renameRuleAppliesToExternalRows;
const int csv = renameRuleAppliesToCsvImport;

void main() {
  group('patternMatches', () {
    test('anchors a pattern without * at the start or the end', () {
      expect(patternMatches('ZIPRIDE*', 'ZIPRIDE *TRIP'), isTrue);
      expect(patternMatches('ZIPRIDE*', 'ZIPRIDE'), isTrue);
      expect(patternMatches('ZIPRIDE*', 'MY ZIPRIDE'), isFalse);
      expect(patternMatches('*EXPRESS', 'FRESHMART EXPRESS'), isTrue);
      expect(patternMatches('*EXPRESS', 'EXPRESS FUEL'), isFalse);
      expect(patternMatches('*GADGETHUB*', 'PAYFLOW*GADGETHUB.RO'), isTrue);
      expect(patternMatches('*GADGETHUB*', 'GADGETHUB'), isTrue);
    });

    test('needs the whole key for a pattern without *', () {
      expect(patternMatches('FRESHMART', 'FRESHMART'), isTrue);
      expect(patternMatches('FRESHMART', 'FRESHMART EXPRESS'), isFalse);
      expect(patternMatches('FRESHMART', 'MY FRESHMART'), isFalse);
      expect(patternMatches('', ''), isTrue);
      expect(patternMatches('', 'FRESHMART'), isFalse);
      expect(patternMatches('*', ''), isTrue);
      expect(patternMatches('*', 'FRESHMART'), isTrue);
    });

    test('finds the literal segments in order', () {
      expect(patternMatches('UBER*APP*', 'UBER *APP RIDE'), isTrue);
      expect(patternMatches('UBER*APP*', 'UBERAPP'), isTrue);
      expect(patternMatches('UBER*APP*', 'UBER EATS'), isFalse);
      expect(patternMatches('UBER*APP*', 'APP UBER'), isFalse);
      expect(patternMatches('ZIPRIDE*EATS*TRIP', 'ZIPRIDE TRIP EATS'), isFalse);
      expect(patternMatches('ZIPRIDE*EATS*TRIP', 'ZIPRIDE EATS TRIP'), isTrue);
      // The end segment can't reuse characters of the start segment.
      expect(patternMatches('ZIPRIDE*RIDE', 'ZIPRIDE'), isFalse);
      expect(patternMatches('ZIPRIDE*RIDE', 'ZIPRIDE RIDE'), isTrue);
    });

    test("lets a '?' in the key stand for any character", () {
      expect(patternMatches('CAFE LUNA*', 'CAF? LUNA'), isTrue);
      expect(patternMatches('*LUNA*', 'CAFE L?NA SRL'), isTrue);
      expect(patternMatches('CAFE LUNA*', 'CAF? SOLE'), isFalse);
      // A '?' in the pattern is a literal character.
      expect(patternMatches('CAF?*', 'CAFE LUNA'), isFalse);
      expect(patternMatches('CAF?*', 'CAF? LUNA'), isTrue);
    });
  });

  test('normalizePattern folds typed text', () {
    expect(normalizePattern(' café  luna** '), 'CAFE LUNA*');
    expect(normalizePattern('*gadgethub.ro*'), '*GADGETHUB.RO*');
  });

  test('specificity counts literal characters', () {
    expect(patternSpecificity('ZIPRIDE*'), 7);
    expect(patternSpecificity('ZIPRIDE*EATS*'), 11);
    expect(patternSpecificity('FRESHMART*'), 9);
    expect(patternSpecificity('*EXPRESS*'), 7);
  });

  group('narrows', () {
    test('a pattern narrows another that matches its text', () {
      expect(narrows('ZIPRIDE*EATS*', 'ZIPRIDE*'), isTrue);
      expect(narrows('ZIPRIDE*', 'ZIPRIDE*EATS*'), isFalse);
      expect(narrows('*EXPRESS FUEL*', '*EXPRESS*'), isTrue);
    });

    test('neither of two crossing or equal patterns narrows the other', () {
      expect(narrows('FRESHMART*', '*EXPRESS*'), isFalse);
      expect(narrows('*EXPRESS*', 'FRESHMART*'), isFalse);
      expect(narrows('FRESHMART*', 'FRESHMART*'), isFalse);
    });
  });

  group('the order of §6.3', () {
    void expectFirst(RenameRule first, RenameRule second, RenameRuleOrderStep step) {
      expect(ruleOrderStep(first, second), step);
      expect(ruleOrderStep(second, first), step);
      expect(compareRules(first, second), lessThan(0));
      expect(compareRules(second, first), greaterThan(0));
    }

    // Each pair differs at one step and loses on every later one, so the step decides.
    test('1. higher priority', () {
      expectFirst(
        rule('b', '*EXPRESS*', 'Express Fuel', priority: 1),
        rule('a', 'FRESHMART*', 'FreshMart', account: 'card', created: DateTime(2026, 12)),
        RenameRuleOrderStep.priority,
      );
    });

    test('2. limited to this account before global', () {
      expectFirst(
        rule('b', '*EXPRESS*', 'Express Fuel', account: 'card'),
        rule('a', 'FRESHMART*', 'FreshMart', created: DateTime(2026, 12)),
        RenameRuleOrderStep.account,
      );
    });

    test('3. higher specificity', () {
      expectFirst(
        rule('b', '*ZIPRIDE*EATS*', 'ZipRide Eats', origin: RenameRuleOrigin.learned),
        rule('a', 'ZIPRIDE*', 'ZipRide', created: DateTime(2026, 12)),
        RenameRuleOrderStep.specificity,
      );
    });

    test('4. anchored at the start before not', () {
      expectFirst(
        rule('b', 'ZIPRIDE*', 'ZipRide', origin: RenameRuleOrigin.learned),
        rule('a', '*ZIPRIDE*', 'Zip Ride', created: DateTime(2026, 12)),
        RenameRuleOrderStep.anchor,
      );
    });

    test('5. manual before learned and from history', () {
      for (RenameRuleOrigin origin in [RenameRuleOrigin.learned, RenameRuleOrigin.fromHistory]) {
        expectFirst(
          rule('b', 'ZIPRIDE*', 'ZipRide'),
          rule('a', 'ZIPRIDE*', 'Zip Ride', origin: origin, created: DateTime(2026, 12)),
          RenameRuleOrderStep.origin,
        );
      }
    });

    test('6. newer dateCreated', () {
      expectFirst(
        rule('b', 'ZIPRIDE*', 'ZipRide', created: DateTime(2026, 12)),
        rule('a', 'ZIPRIDE*', 'Zip Ride'),
        RenameRuleOrderStep.dateCreated,
      );
    });

    test('7. smaller primary key', () {
      expectFirst(
        rule('a', 'ZIPRIDE*', 'ZipRide'),
        rule('b', 'ZIPRIDE*', 'Zip Ride'),
        RenameRuleOrderStep.pk,
      );
    });

    test('sorts the same way whatever the input order', () {
      List<RenameRule> rules = [
        rule('c', 'ZIPRIDE*', 'ZipRide'),
        rule('a', '*ZIPRIDE*', 'Zip Ride'),
        rule('b', 'ZIPRIDE*EATS*', 'ZipRide Eats'),
        rule('d', 'ZIPRIDE*', 'ZipRide card', account: 'card'),
      ];
      List<String> order(List<RenameRule> input) =>
          matchingRules('ZIPRIDE*EATS', 'card', external, input).map((r) => r.pk).toList();
      expect(order(rules), ['d', 'b', 'c', 'a']);
      expect(order(rules.reversed.toList()), ['d', 'b', 'c', 'a']);
    });
  });

  group('the targets of a rule', () {
    test('a rule of the first two targets alone applies to receipts too', () {
      RenameRule stored = rule('a', 'FRESHMART*', 'FreshMart', appliesTo: 3);
      for (int target in [external, csv, renameRuleAppliesToReceipts]) {
        expect(stored.appliesToTarget(target), isTrue);
      }
    });

    test('a rule can be for receipts alone', () {
      RenameRule receipts =
          rule('a', 'FRESHMART*', 'FreshMart', appliesTo: renameRuleTargets(renameRuleAppliesToReceipts));
      expect(winningRule('FRESHMART', null, renameRuleAppliesToReceipts, [receipts]), receipts);
      expect(winningRule('FRESHMART', null, external, [receipts]), isNull);
      expect(winningRule('FRESHMART', null, csv, [receipts]), isNull);
    });
  });

  group('winningRule', () {
    test('takes only rules for the target and the account', () {
      List<RenameRule> rules = [
        rule('csv', 'FRESHMART*', 'FreshMart CSV', appliesTo: csv),
        rule('card', 'FRESHMART*', 'FreshMart card', account: 'card', appliesTo: external),
      ];
      expect(winningRule('FRESHMART', 'card', external, rules)?.pk, 'card');
      expect(winningRule('FRESHMART', 'current', external, rules), isNull);
      expect(winningRule('FRESHMART', null, external, rules), isNull);
      expect(winningRule('FRESHMART', null, csv, rules)?.pk, 'csv');
      expect(winningRule('FRESHMART', 'card', csv, rules)?.pk, 'csv');
    });

    test('skips rules that are off or declined', () {
      List<RenameRule> rules = [
        rule('off', 'FRESHMART*', 'FreshMart', enabled: false),
        declined('declined', 'FRESHMART*'),
      ];
      expect(winningRule('FRESHMART', null, external, rules), isNull);
      expect(winningRule('BOOKNOOK', null, external, [rule('a', 'FRESHMART*', 'F')]), isNull);
    });
  });

  group('learnPattern', () {
    test('extends a run of tokens to the whole name', () {
      expect(learnPattern('ZIP RIDE TRIP', 'ZipRide'), 'ZIP RIDE*');
      expect(learnPattern('PAYFLOW*GADGETHUB.RO', 'Gadgethub.ro'), '*GADGETHUB.RO*');
    });

    test('anchors on a run that starts the name when it has 4 letters', () {
      expect(learnPattern('FRESHMART 0423', 'FreshMart Express'), 'FRESHMART*');
      expect(learnPattern('ZIPRIDE *TRIP', 'Zip'), 'ZIPRIDE*');
      // ZIP has 3 letters, and ZIPCAR doesn't continue the name.
      expect(learnPattern('ZIP CAR', 'ZipRide'), 'ZIP CAR*');
    });

    test('never anchors on a facilitator', () {
      expect(learnPattern('SQ *FRESHMART', 'FreshMart'), '*FRESHMART*');
      expect(learnPattern('PAYU*FRESHMART', 'PayU'), 'PAYU*FRESHMART*');
      // PAYU alone would rename every merchant behind the facilitator.
      expect(learnPattern('PAYU 4411 NORTHGYM', 'Gym'), '*NORTHGYM*');
      expect(learnPattern('PAYU*NORTHGYM 4411', 'Gym'), 'PAYU*NORTHGYM*');
    });

    test('falls back to the leading tokens, then to the longest token', () {
      expect(learnPattern('CAFE LUNA SRL', 'Coffee'), 'CAFE LUNA SRL*');
      expect(learnPattern('NORTHGYM 4411 LAKESIDE', 'Gym'), 'NORTHGYM*');
      expect(learnPattern('SP 4411 NORTHGYM', 'Gym'), '*NORTHGYM*');
      expect(learnPattern('SP 44 AB', 'Gym'), isNull);
      expect(learnPattern('', 'Gym'), isNull);
    });

    test('keeps a short leading word in front of the longest one', () {
      // LAKESIDE alone would name every merchant of the city.
      expect(learnPattern('VEL 0047 LAKESIDE C5', 'Velmart'), 'VEL*LAKESIDE*');
      expect(learnPattern('VEL 0047 LAKESIDE C5', 'Groceries'), 'VEL*LAKESIDE*');
      expect(learnPattern('VE 0047 LAKESIDE', 'Velmart'), 'VE*LAKESIDE*');
      // Two letters that the name doesn't start with say nothing about the merchant.
      expect(learnPattern('VE 0047 LAKESIDE', 'Groceries'), '*LAKESIDE*');
      expect(learnPattern('PAYU VEL 0047 LAKESIDE', 'Velmart'), 'PAYU VEL*LAKESIDE*');
      // Without another word, VEL* is too broad to offer.
      expect(learnPattern('VEL 0047 C5', 'Velmart'), isNull);
    });

    test('matches the key that it was learned from', () {
      expect(learnPattern('*FRESHMART 0423', 'FreshMart'), '*FRESHMART*');
      expect(learnPattern('/FRESHMART 0423', 'FreshMart'), '/FRESHMART*');
    });
  });

  group('patterns from chosen tokens (RR-04)', () {
    String made(String key, Set<int> chosen, {bool startsWith = true}) =>
        patternOfTokens(key, chosen, startsWith: startsWith);

    test('a * stands for left-out tokens, and neighbours keep the text between them', () {
      const String key = 'VEL 0047 LAKESIDE C5';
      expect(made(key, {0}), 'VEL*');
      expect(made(key, {0, 2}), 'VEL*LAKESIDE*');
      expect(made(key, {3, 0}), 'VEL*C5*');
      expect(made(key, {0, 1, 3}), 'VEL 0047*C5*');
      expect(made('PAYFLOW*GADGETHUB.RO', {0, 1, 2}), 'PAYFLOW*GADGETHUB.RO*');
      expect(made('PAYFLOW*GADGETHUB.RO', {0, 2}), 'PAYFLOW*RO*');
    });

    test('"Starts with" needs the first token', () {
      const String key = 'VEL 0047 LAKESIDE C5';
      expect(made(key, {0, 2}, startsWith: false), '*VEL*LAKESIDE*');
      expect(made(key, {2}, startsWith: false), '*LAKESIDE*');
      expect(made(key, {2}), '*LAKESIDE*');
    });

    test('every choice makes a pattern that matches the key and opens again as itself', () {
      for (String key in [
        'VEL 0047 LAKESIDE C5',
        'PAYFLOW*GADGETHUB.RO',
        'ZIPRIDE *TRIP',
        '*FRESHMART /EXPRESS 24',
        'CAF? LUNA CAF? LUNA',
        'A B A A B',
      ]) {
        int count = merchantTokens(key).length;
        for (int bits = 1; bits < 1 << count; bits++) {
          Set<int> chosen = {
            for (int i = 0; i < count; i++)
              if (bits & (1 << i) != 0) i,
          };
          for (bool startsWith in [true, false]) {
            String pattern = made(key, chosen, startsWith: startsWith);
            expect(patternMatches(pattern, key), isTrue, reason: '$pattern on $key');
            Set<int>? opened = tokensOfPattern(key, pattern);
            expect(opened, isNotNull, reason: '$pattern on $key');
            expect(
              made(key, opened!, startsWith: patternAnchoredAtStart(pattern)),
              pattern,
              reason: 'on $key',
            );
          }
        }
      }
    });

    test('finds the chosen tokens of a pattern, and none for a pattern that no choice makes', () {
      const String key = 'VEL 0047 LAKESIDE C5';
      expect(tokensOfPattern(key, 'VEL*LAKESIDE*'), {0, 2});
      expect(tokensOfPattern(key, '*0047 LAKESIDE*'), {1, 2});
      expect(tokensOfPattern(key, '*VEL*C5*'), {0, 3});
      for (String other in ['VEL*LAKE*', 'VEL', '*C5', 'LAKESIDE*', 'VEL*SEASIDE*', '*', '']) {
        expect(tokensOfPattern(key, other), isNull, reason: other);
      }
      expect(tokensOfPattern('', 'VEL*'), isNull);
      // A repeated token doesn't multiply the work.
      String repeated = List.filled(60, 'A').join(' ');
      expect(tokensOfPattern(repeated, '${'A*' * 30}B*'), isNull);
    });

    test('shows a pattern with the merchant whose tokens make it', () {
      const List<String> keys = ['ZIPRIDE *TRIP', 'FRESHMART 0423 LAKESIDE', 'FRESHLAKE'];
      expect(keyForPattern('ZIPRIDE*', keys), 'ZIPRIDE *TRIP');
      expect(keyForPattern('*LAKESIDE*', keys), 'FRESHMART 0423 LAKESIDE');
      // No choice of tokens makes it, so a merchant that it matches shows.
      expect(keyForPattern('FRESH*LAKE*', keys), 'FRESHMART 0423 LAKESIDE');
      // It matches none.
      expect(keyForPattern('VELMART*', keys), 'ZIPRIDE *TRIP');
      expect(keyForPattern('ZIPRIDE*', const []), isNull);
    });
  });

  group('guards of §4.8', () {
    test('too short: fewer than 3 letters or digits', () {
      expect(checkPattern('AB*').tooShort, isTrue);
      expect(checkPattern('*A*').tooShort, isTrue);
      expect(checkPattern('A B*').tooShort, isTrue);
      expect(checkPattern('AB1*').tooShort, isFalse);
      // The learned pattern *AB* is too short, so nothing is offered.
      expect(proposePattern('SQ *AB', 'AB'), isNull);
    });

    test('hold for a pattern with several segments', () {
      expect(checkPattern('A*B*').tooShort, isTrue);
      expect(checkPattern('*A*4*').tooShort, isTrue);
      expect(checkPattern('VEL*C5*').tooShort, isFalse);
      List<String> keys = [
        for (int i = 0; i < 6; i++) 'VEL 004$i LAKESIDE C$i',
        for (int i = 0; i < 14; i++) 'KIOSK $i',
      ];
      expect(checkPattern('VEL*LAKESIDE*', merchantKeys: keys).tooBroad, isTrue);
      expect(checkPattern('VEL*LAKESIDE C1*', merchantKeys: keys).tooBroad, isFalse);
      List<RenameRule> rules = [declined('d', 'VEL*LAKESIDE*')];
      expect(proposePattern(keys.first, 'Velmart', rules: rules), isNull);
      expect(checkPattern('VEL*C1*', merchantKeys: keys, rules: rules).declinedKeys, [keys[1]]);
    });

    test('too broad: more than 50 keys, or at least 5 that are more than 20 % of them', () {
      // 51 of 351 keys is under 20 %, but more than 50.
      List<String> keys = [
        for (int i = 0; i < 51; i++) 'CAFE $i',
        for (int i = 0; i < 300; i++) 'SHOP $i',
      ];
      PatternCheck wide = checkPattern('CAFE*', merchantKeys: keys);
      expect(wide.matchedKeys, hasLength(51));
      expect(wide.merchantKeyCount, 351);
      expect(wide.tooBroad, isTrue);
      expect(checkPattern('CAFE 1*', merchantKeys: keys).tooBroad, isFalse);

      List<String> ten = [
        'FRESHMART',
        'FRESHMART EXPRESS',
        'FRESHMART LAKESIDE',
        'BOOKNOOK',
        'CAFE LUNA SRL',
        'ZIPRIDE *TRIP',
        'ZIPRIDE*EATS',
        'NORTHGYM',
        'AUTOFIX SERVICE SRL',
        'PAYFLOW*GADGETHUB.RO',
      ];
      // 3 of 10 is over 20 %, but the share counts from 5 matched keys.
      expect(checkPattern('FRESHMART*', merchantKeys: ten).tooBroad, isFalse);
      expect(
          checkPattern('FRESHMART*', merchantKeys: [
            ...ten,
            'FRESHMART CENTRAL',
            'FRESHMART GARA',
            for (int i = 0; i < 10; i++) 'KIOSK $i',
          ]).tooBroad,
          isTrue);
      expect(checkPattern('ZIPRIDE*', merchantKeys: ten).tooBroad, isFalse);
      expect(checkPattern('ZIPRIDE*', merchantKeys: ten).matchedKeys.length, 2);
      // One key is one merchant, however few keys the user has.
      expect(checkPattern('BOOKNOOK*', merchantKeys: ['BOOKNOOK', 'NORTHGYM']).tooBroad, isFalse);
    });

    test('declined: blocks the offer for its key and lists its keys in the editor', () {
      List<RenameRule> rules = [declined('d', 'ZIPRIDE*EATS*')];
      expect(proposePattern('ZIPRIDE*EATS', 'Dinner', rules: rules), isNull);

      RenameRuleProposal? proposal = proposePattern(
        'ZIPRIDE *TRIP',
        'ZipRide',
        merchantKeys: ['ZIPRIDE *TRIP', 'ZIPRIDE*EATS', 'BOOKNOOK'],
        rules: rules,
      );
      expect(proposal?.pattern, 'ZIPRIDE*');
      expect(proposal?.check.declinedKeys, ['ZIPRIDE*EATS']);
    });

    test('named several ways, none with 60 %: the prompt prefers "Just this one"', () {
      RenameRuleProposal? spread = proposePattern(
        'FRESHMART',
        'Groceries',
        linkedNames: ['FreshMart', 'FreshMart', 'Food', 'Snacks'],
      );
      expect(spread?.nameCount, 4);
      expect(spread?.preferJustThisOne, isTrue);

      RenameRuleProposal? steady = proposePattern(
        'FRESHMART',
        'FreshMart',
        linkedNames: ['FreshMart', 'freshmart ', 'Groceries'],
      );
      expect(steady?.nameCount, 2);
      expect(steady?.preferJustThisOne, isFalse);
    });
  });

  group('looksLikePerson', () {
    test('a transfer to 2–4 alphabetic words', () {
      expect(looksLikePerson('ILINCA BRAD', kindHint: 'transfer'), isTrue);
      expect(looksLikePerson('ANA-MARIA DE LA LUNA', kindHint: 'settleUp'), isTrue);
      expect(looksLikePerson('?TEFAN POPA', kindHint: 'transfer'), isTrue);
      expect(looksLikePerson('X', counterparty: 'Ilinca Brad 03/11', kindHint: 'transfer'), isTrue);
      expect(looksLikePerson('ILINCA BRAD', kindHint: 'card'), isFalse);
      expect(looksLikePerson('ILINCA BRAD'), isFalse);
      expect(looksLikePerson('AUTOFIX SERVICE SRL', kindHint: 'transfer'), isFalse);
      expect(looksLikePerson('ZIPRIDE *TRIP', kindHint: 'transfer'), isFalse);
      expect(looksLikePerson('GADGETHUB.RO SHOP', kindHint: 'transfer'), isFalse);
      expect(looksLikePerson('ILINCA BRAD 4411 RENT', kindHint: 'transfer'), isFalse);
      expect(looksLikePerson('ILINCA', kindHint: 'transfer'), isFalse);
      expect(looksLikePerson('ONE TWO THREE FOUR FIVE', kindHint: 'transfer'), isFalse);
    });

    test("a key with a Splitwise friend's name", () {
      expect(looksLikePerson('BRAD ILINCA', friendNames: ['Ilinca Brad']), isTrue);
      expect(looksLikePerson('ILINCA BRAD', friendNames: ['Tudor Sava']), isFalse);
      expect(looksLikePerson('ILINCA BRAD SHOP', friendNames: ['Ilinca Brad']), isFalse);
    });

    test('names spread over 2 or more with none holding 60 %', () {
      expect(looksLikePerson('TUDOR SAVA', linkedNames: ['Pizza', 'Cinema']), isTrue);
      expect(
        looksLikePerson('FRESHMART', linkedNames: ['FreshMart', 'FreshMart', 'Food']),
        isFalse,
      );
      expect(looksLikePerson('FRESHMART', linkedNames: ['FreshMart']), isFalse);
    });
  });

  group('cameFromMerchantText', () {
    test('a title equal to the merchant text or with raw characters', () {
      String raw = 'ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL';
      expect(cameFromMerchantText('Zipride', counterparty: raw), isTrue);
      expect(cameFromMerchantText('zipride', displayName: 'Zipride'), isTrue);
      expect(cameFromMerchantText(raw.toLowerCase(), counterparty: raw), isTrue);
      expect(cameFromMerchantText('Zipride*trip'), isTrue);
      expect(cameFromMerchantText('FreshMart 0423'), isTrue);
      expect(cameFromMerchantText('gadgethub.ro'), isTrue);
    });

    test('not a title the user wrote', () {
      expect(cameFromMerchantText('Taxi home', counterparty: 'ZIPRIDE *TRIP'), isFalse);
      expect(cameFromMerchantText('ZipRide to the airport', displayName: 'ZipRide'), isFalse);
      expect(cameFromMerchantText(''), isFalse);
    });
  });

  group('rawLookingTitles', () {
    RenameRule zipRide = rule('r1', 'ZIPRIDE*', 'ZipRide');
    List<MerchantText> names = [
      const MerchantText(key: 'ZIPRIDE *TRIP', counterparty: 'ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL'),
      const MerchantText(key: 'BOOKNOOK', counterparty: 'BOOKNOOK LAKESIDE'),
    ];

    test('takes raw-looking titles, linked to a bank row or not', () {
      List<PastTitle> titles = [
        // Created from an external transaction: the fallback name.
        const PastTitle(pk: 'linked', title: 'Zipride', walletPk: 'card'),
        // Imported from Cashew's notification parsing, linked to nothing.
        const PastTitle(pk: 'cashew', title: 'Zipride*trip', walletPk: 'card'),
        const PastTitle(pk: 'eats', title: 'ZIPRIDE*EATS 2611', walletPk: 'cash'),
        const PastTitle(pk: 'raw', title: 'zipride *trip help.zipride.com nl', walletPk: 'card'),
        const PastTitle(pk: 'typed', title: 'ZipRide to the airport', walletPk: 'card'),
        const PastTitle(pk: 'done', title: 'ZipRide', walletPk: 'card'),
        const PastTitle(pk: 'other', title: 'Booknook', walletPk: 'card'),
        const PastTitle(pk: 'person', title: 'Rent', walletPk: 'card'),
      ];
      expect(rawLookingTitles(zipRide, titles, names).map((t) => t.pk), [
        'linked',
        'cashew',
        'eats',
        'raw',
      ]);
      // Without merchant texts, only titles with raw characters qualify.
      expect(rawLookingTitles(zipRide, titles, []).map((t) => t.pk), ['cashew', 'eats', 'raw']);
    });

    test('an account rule sees only its account', () {
      RenameRule cardOnly = rule('r2', 'ZIPRIDE*', 'ZipRide', account: 'northbank-card');
      List<PastTitle> titles = [
        const PastTitle(pk: 'a', title: 'Zipride*trip', walletPk: 'card'),
        const PastTitle(pk: 'b', title: 'Zipride*trip', walletPk: 'cash'),
      ];
      expect(rawLookingTitles(cardOnly, titles, names, walletPk: 'card').map((t) => t.pk), ['a']);
      expect(rawLookingTitles(cardOnly, titles, names), isEmpty);
      expect(rawLookingTitles(zipRide, titles, names).map((t) => t.pk), ['a', 'b']);
    });
  });

  group('worked examples of §6.8', () {
    test('1: learning ZIPRIDE* and finding 9 past titles', () {
      String raw = 'ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL';
      String key = normalizeMerchant(raw);
      String fallback = fallbackMerchantName(raw);
      expect(key, 'ZIPRIDE *TRIP');
      expect(fallback, 'Zipride');
      // Step 1: the old title equals the fallback name.
      expect(cameFromMerchantText('Zipride', displayName: fallback, counterparty: raw), isTrue);
      // Step 2: a card payment.
      expect(looksLikePerson(key, counterparty: raw, kindHint: 'card'), isFalse);
      // Steps 3–4.
      RenameRuleProposal? proposal = proposePattern(
        key,
        'ZipRide',
        merchantKeys: [
          key,
          'ZIPRIDE*EATS',
          'FRESHMART',
          'FRESHMART EXPRESS',
          'BOOKNOOK',
          'CAFE LUNA SRL',
          'NORTHGYM',
          'AUTOFIX SERVICE SRL',
          'PAYFLOW*GADGETHUB.RO',
          'SP 4411 NORTHGYM',
        ],
      );
      expect(proposal?.pattern, 'ZIPRIDE*');
      expect(proposal?.startsWith, isTrue);
      expect(proposal?.check.tooBroad, isFalse);
      // Step 7.
      RenameRule created = rule(
        'r1',
        proposal!.pattern,
        'ZipRide',
        origin: RenameRuleOrigin.learned,
      );
      List<PastTitle> past = [
        for (int i = 0; i < 9; i++)
          PastTitle(pk: 'cashew$i', title: 'Zipride*trip', walletPk: 'card'),
        const PastTitle(pk: 'typed', title: 'ZipRide to the airport', walletPk: 'card'),
      ];
      List<MerchantText> names = [MerchantText(key: key, counterparty: raw, displayName: fallback)];
      expect(rawLookingTitles(created, past, names, walletPk: 'card'), hasLength(9));
    });

    test('2: other proposals', () {
      expect(proposePattern('CAFE LUNA SRL', 'Café Luna')?.pattern, 'CAFE LUNA*');
      RenameRuleProposal? gadgetHub = proposePattern('PAYFLOW*GADGETHUB.RO', 'GadgetHub');
      expect(gadgetHub?.pattern, '*GADGETHUB*');
      expect(gadgetHub?.startsWith, isFalse);
      expect(proposePattern('SP 4411 NORTHGYM', 'Gym')?.pattern, '*NORTHGYM*');
      String velmart = normalizeMerchant('VEL 0047 LAKESIDE C5');
      expect(velmart, 'VEL 0047 LAKESIDE C5');
      expect(proposePattern(velmart, 'Velmart')?.pattern, 'VEL*LAKESIDE*');
      expect(
        looksLikePerson('ILINCA BRAD', counterparty: 'ILINCA BRAD', kindHint: 'transfer'),
        isTrue,
      );
      // A "Zipride*trip" title came from merchant text, so the same edit offers ZIPRIDE* once a
      // bank row links to it.
      expect(cameFromMerchantText('Zipride*trip'), isTrue);
      expect(proposePattern('ZIPRIDE *TRIP', 'ZipRide')?.pattern, 'ZIPRIDE*');
    });

    test('3: the more specific rule wins without a conflict', () {
      RenameRule r1 = rule('r1', 'ZIPRIDE*', 'ZipRide');
      RenameRule r2 = rule('r2', 'ZIPRIDE*EATS*', 'ZipRide Eats');
      expect(patternSpecificity(r1.pattern), 7);
      expect(patternSpecificity(r2.pattern), 11);
      expect(winningRule('ZIPRIDE*EATS', null, external, [r1, r2]), r2);
      expect(ruleOrderStep(r2, r1), RenameRuleOrderStep.specificity);
      expect(winningRule('ZIPRIDE *TRIP', null, external, [r1, r2]), r1);
      expect(narrows(r2.pattern, r1.pattern), isTrue);
      expect(conflicts([r1, r2], ['ZIPRIDE*EATS', 'ZIPRIDE *TRIP']), isEmpty);
    });

    test('4: a conflict, and picking its winner', () {
      RenameRule r3 = rule('r3', 'FRESHMART*', 'FreshMart');
      RenameRule r4 = rule('r4', '*EXPRESS*', 'Express Fuel');
      List<String> keys = ['FRESHMART EXPRESS', 'FRESHMART', 'NORTHBANK EXPRESS FUEL'];
      List<RenameRuleConflict> found = conflicts([r3, r4], keys);
      expect(found, hasLength(1));
      expect(found.single.winner, r3);
      expect(found.single.loser, r4);
      expect(found.single.keys, ['FRESHMART EXPRESS']);
      expect(found.single.reason, RenameRuleOrderStep.specificity);

      int priority = priorityToWin([r3, r4]);
      expect(priority, 1);
      RenameRule picked = rule('r4', '*EXPRESS*', 'Express Fuel', priority: priority);
      expect(winningRule('FRESHMART EXPRESS', null, external, [r3, picked]), picked);
      RenameRuleConflict after = conflicts([r3, picked], keys).single;
      expect(after.winner, picked);
      expect(after.reason, RenameRuleOrderStep.priority);
      expect(priorityToWin([r3, picked]), 2);
    });

    test('5: suggestions from history', () {
      List<MerchantLink> links = [
        for (int i = 0; i < 8; i++)
          const MerchantLink(
            key: 'PAYFLOW*GADGETHUB.RO',
            title: 'GadgetHub',
            counterparty: 'PAYFLOW*GADGETHUB.RO',
            kindHint: 'card',
          ),
        const MerchantLink(key: 'PAYFLOW*GADGETHUB.RO', title: 'Phone case', kindHint: 'card'),
        for (String title in ['Pizza', 'Cinema', 'Rent share', 'Fuel', 'Pizza', 'Concert'])
          MerchantLink(key: 'TUDOR SAVA', title: title, counterparty: 'Tudor Sava'),
      ];
      List<HistorySuggestion> suggestions = historySuggestions(links);
      expect(suggestions, hasLength(1));
      HistorySuggestion gadgetHub = suggestions.single;
      expect(gadgetHub.key, 'PAYFLOW*GADGETHUB.RO');
      expect(gadgetHub.pattern, '*GADGETHUB*');
      expect(gadgetHub.displayName, 'GadgetHub');
      expect(gadgetHub.count, 8);
      expect(gadgetHub.total, 9);
      expect(
        looksLikePerson(
          'TUDOR SAVA',
          linkedNames: [
            for (MerchantLink link in links)
              if (link.key == 'TUDOR SAVA') link.title,
          ],
        ),
        isTrue,
      );
    });

    test('6: a lost character', () {
      String key = normalizeMerchant('Caf? Luna');
      expect(key, 'CAF? LUNA');
      RenameRule cafeLuna = rule('r5', 'CAFE LUNA*', 'Café Luna');
      expect(winningRule(key, null, external, [cafeLuna])?.displayName, 'Café Luna');
    });
  });

  group('historySuggestions', () {
    List<MerchantLink> named(
      String key,
      String title,
      int count, {
      String? counterparty,
      String? kindHint,
    }) => [
      for (int i = 0; i < count; i++)
        MerchantLink(key: key, title: title, counterparty: counterparty, kindHint: kindHint),
    ];

    test('needs 3 links and one name with 60 % of them', () {
      expect(historySuggestions(named('BOOKNOOK', 'BookNook', 2)), isEmpty);
      expect(historySuggestions(named('BOOKNOOK', 'BookNook', 3)).single.pattern, 'BOOKNOOK*');
      expect(
        historySuggestions([...named('BOOKNOOK', 'BookNook', 3), ...named('BOOKNOOK', 'Books', 2)])
            .single
            .count,
        3,
      );
      expect(
        historySuggestions([...named('BOOKNOOK', 'BookNook', 3), ...named('BOOKNOOK', 'Books', 3)]),
        isEmpty,
      );
    });

    test('counts titles trimmed and ignoring case, and keeps the common spelling', () {
      HistorySuggestion suggestion = historySuggestions([
        ...named('BOOKNOOK', 'BookNook', 2),
        ...named('BOOKNOOK', ' booknook', 1),
      ]).single;
      expect(suggestion.displayName, 'BookNook');
      expect(suggestion.count, 3);
    });

    test('skips keys that a rule covers', () {
      List<MerchantLink> links = named('BOOKNOOK', 'BookNook', 4);
      expect(historySuggestions(links, rules: [rule('a', 'BOOK*', 'Books')]), isEmpty);
      expect(historySuggestions(links, rules: [declined('d', 'BOOKNOOK*')]), isEmpty);
      expect(
        historySuggestions(links, rules: [rule('off', 'BOOK*', 'Books', enabled: false)]),
        hasLength(1),
      );
    });

    test('skips people', () {
      expect(historySuggestions(named('ILINCA BRAD', 'Rent', 4, kindHint: 'transfer')), isEmpty);
      expect(
        historySuggestions(named('ILINCA BRAD', 'Rent', 4), friendNames: ['Ilinca Brad']),
        isEmpty,
      );
    });

    test('skips names that came from merchant text', () {
      expect(
        historySuggestions(
          named('ZIPRIDE *TRIP', 'Zipride', 4, counterparty: 'ZIPRIDE *TRIP HELP.ZIPRIDE.COM'),
        ),
        isEmpty,
      );
      expect(historySuggestions(named('ZIPRIDE *TRIP', 'Zipride*trip', 4)), isEmpty);
    });

    test('ranks by link count and shows a pattern once', () {
      List<HistorySuggestion> suggestions = historySuggestions([
        ...named('BOOKNOOK', 'BookNook', 3),
        ...named('PAYFLOW*GADGETHUB.RO', 'GadgetHub', 5),
        ...named('SQ *GADGETHUB', 'GadgetHub', 4),
      ]);
      expect(suggestions.map((s) => s.key), ['PAYFLOW*GADGETHUB.RO', 'BOOKNOOK']);
    });
  });

  group('conflicts', () {
    List<String> keys = ['FRESHMART EXPRESS'];

    test('none between rules that give the same name', () {
      expect(
        conflicts([
          rule('a', 'FRESHMART*', 'FreshMart'),
          rule('b', '*EXPRESS*', 'freshmart '),
        ], keys),
        isEmpty,
      );
    });

    test('none without a shared key', () {
      expect(
        conflicts(
          [rule('a', 'FRESHMART*', 'FreshMart'), rule('b', '*EXPRESS*', 'Express Fuel')],
          ['FRESHMART', 'NORTHBANK EXPRESS'],
        ),
        isEmpty,
      );
    });

    test('none with a rule that is off or declined', () {
      expect(
        conflicts([
          rule('a', 'FRESHMART*', 'FreshMart'),
          rule('b', '*EXPRESS*', 'Express Fuel', enabled: false),
          declined('c', '*EXPRESS*'),
        ], keys),
        isEmpty,
      );
    });

    test('none between rules that never rename the same row', () {
      expect(
        conflicts([
          rule('a', 'FRESHMART*', 'FreshMart', account: 'card'),
          rule('b', '*EXPRESS*', 'Express Fuel', account: 'current'),
        ], keys),
        isEmpty,
      );
      expect(
        conflicts([
          rule('a', 'FRESHMART*', 'FreshMart', appliesTo: renameRuleTargets(csv)),
          rule('b', '*EXPRESS*', 'Express Fuel', appliesTo: renameRuleTargets(external)),
        ], keys),
        isEmpty,
      );
    });

    test('between two rules that meet only on receipts', () {
      expect(
        conflicts([
          rule('a', 'FRESHMART*', 'FreshMart', appliesTo: renameRuleTargets(csv | renameRuleAppliesToReceipts)),
          rule('b', '*EXPRESS*', 'Express Fuel', appliesTo: renameRuleTargets(renameRuleAppliesToReceipts)),
        ], keys),
        hasLength(1),
      );
    });

    test('between an account rule and a global rule, and between equal patterns', () {
      RenameRule card = rule('a', '*EXPRESS*', 'Express Fuel', account: 'card');
      RenameRule global = rule('b', 'FRESHMART*', 'FreshMart');
      RenameRuleConflict conflict = conflicts([global, card], keys).single;
      expect(conflict.winner, card);
      expect(conflict.reason, RenameRuleOrderStep.account);

      expect(
        conflicts(
          [rule('a', 'FRESHMART*', 'FreshMart'), rule('b', 'FRESHMART*', 'Fresh Mart')],
          ['FRESHMART'],
        ),
        hasLength(1),
      );
    });
  });
}
