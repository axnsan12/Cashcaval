import 'package:budget/struct/hashtags.dart';
import 'package:flutter_test/flutter_test.dart';

// docs/features/tags-and-people.md §4.3 (the edge-case table), §6.1 to §6.3, §6.6 and §6.7.

List<String> _words(String text, [String sigil = '#']) =>
    findHashtags(text, sigil).map((t) => t.word).toList();

HashtagMatcher _matcher(List<HashtagLabel> labels) => HashtagMatcher(labels);

const HashtagLabel _pebble = HashtagLabel(id: 'pebble', name: 'pebble burger');
const HashtagLabel _roadTrip = HashtagLabel(id: 'trip', name: 'road trip');
const HashtagLabel _road = HashtagLabel(id: 'road', name: 'road');
const HashtagLabel _groceries = HashtagLabel(id: 'groc', name: 'Groceries');
const HashtagLabel _cafe = HashtagLabel(id: 'cafe', name: 'café');
const HashtagLabel _old = HashtagLabel(id: 'old', name: 'old', archived: true);
const HashtagLabel _dan = HashtagLabel(id: 'dan', name: 'dan');
const HashtagLabel _maria = HashtagLabel(id: 'maria', name: 'maria');
const HashtagLabel _anaMaria = HashtagLabel(id: 'am', name: 'ana maria');

final List<HashtagLabel> _tags = [
  _pebble,
  _roadTrip,
  _road,
  _groceries,
  _cafe,
  _old,
];

HashtagDraft _tagDraft({
  Iterable<String> selected = const [],
  Iterable<String> dismissed = const [],
}) => HashtagDraft(
  sigil: tagSigil,
  matcher: _matcher(_tags),
  selectedIds: selected,
  dismissedKeys: dismissed,
);

HashtagDraft _personDraft() => HashtagDraft(
  sigil: personSigil,
  matcher: _matcher([_dan, _maria, _anaMaria]),
);

void main() {
  group('findHashtags', () {
    test('reads a word after a sigil that starts a word', () {
      expect(_words('#kfc'), ['kfc']);
      expect(_words('Lunch #pebble burger'), ['pebble']);
      expect(_words('#Pebble_Burger'), ['Pebble_Burger']);
      expect(_words('#2026trip'), ['2026trip']);
      expect(_words('a #b and #c'), ['b', 'c']);
    });

    test('reports where the token is', () {
      HashtagToken token = findHashtags('Lunch #kfc today', '#').single;
      expect(token.start, 6);
      expect(token.end, 10);
      expect('Lunch #kfc today'.substring(token.start, token.end), '#kfc');
    });

    test('reads letters of any script', () {
      expect(_words('#café #日本旅行 #Ștefan #Ünal'), [
        'café',
        '日本旅行',
        'Ștefan',
        'Ünal',
      ]);
    });

    test('ends a token at punctuation', () {
      expect(_words('#kfc, #kfc. (#kfc) #kfc!'), ['kfc', 'kfc', 'kfc', 'kfc']);
      expect(_words('x:#kfc'), ['kfc']);
    });

    test('keeps - and an apostrophe inside a word only', () {
      expect(_words('#e-mail #don\'t #a- #b\'s'), [
        'e-mail',
        "don't",
        'a',
        'b\'s',
      ]);
      expect(_words('#x–y'), ['x']);
    });

    test('ignores a sigil that does not start a word', () {
      expect(_words('abc#def'), isEmpty);
      expect(_words('C# and F#'), isEmpty);
      expect(_words('a@b.com', '@'), isEmpty);
      expect(_words('me@x.com', '@'), isEmpty);
      expect(_words('path/#kfc'), isEmpty);
      expect(_words('snake_#kfc'), isEmpty);
    });

    test('ignores a sigil inside a link', () {
      expect(_words('see https://example.com/page#top now'), isEmpty);
      expect(_words('www.example.com/a#b #real'), ['real']);
      expect(_words('HTTP://EXAMPLE.COM/#X'), isEmpty);
    });

    test('ignores a lone sigil and a sigil before a symbol', () {
      expect(_words('#'), isEmpty);
      expect(_words('# heading'), isEmpty);
      expect(_words('#_x #-x #!x #😀'), isEmpty);
      expect(_words('trailing #'), isEmpty);
    });

    test('reads digits after the sigil as a token', () {
      expect(_words('Order #4821 paid'), ['4821']);
    });

    test('reads a token after a newline and after quotes', () {
      expect(_words('first\n#two'), ['two']);
      expect(_words('"#quoted" and “#curly”'), ['quoted', 'curly']);
    });

    test('keeps the two kinds apart', () {
      expect(_words('#a @b #c @d', '@'), ['b', 'd']);
      expect(_words('#a @b #c @d', '#'), ['a', 'c']);
    });

    test('handles a text with astral characters', () {
      expect(_words('😀 #kfc 😀'), ['kfc']);
      expect(_words('😀#kfc'), isEmpty);
    });
  });

  group('creation candidates', () {
    HashtagToken one(String text, [String sigil = '#']) =>
        findHashtags(text, sigil).single;

    test('need a letter and a valid first character', () {
      expect(one('#kfc').isCandidate, isTrue);
      expect(one('#2026trip').isCandidate, isTrue);
      expect(one('#123').isCandidate, isFalse);
      expect(one('#2026').isCandidate, isFalse);
      expect(one('#1').isCandidate, isFalse);
    });

    test('are letters first for a person', () {
      expect(one('@dan', '@').isCandidate, isTrue);
      expect(one('@5pm', '@').isCandidate, isFalse);
      expect(one('@ana_maria', '@').isCandidate, isTrue);
    });

    test('are not offered for a very long word', () {
      expect(one('#${'a' * 50}').isCandidate, isTrue);
      expect(one('#${'a' * 51}').isCandidate, isFalse);
    });

    test('name a new label with the underscore read as a space', () {
      expect(one('#Pebble_Burger').name, 'Pebble Burger');
      expect(one('#kfc_').name, 'kfc');
    });
  });

  group('isValidLabelName', () {
    test('accepts a letter or a number first, in any script', () {
      expect(isValidLabelName('kfc'), isTrue);
      expect(isValidLabelName('2026'), isTrue);
      expect(isValidLabelName('Ștefan'), isTrue);
      expect(isValidLabelName('日本'), isTrue);
      expect(isValidLabelName('  road trip  '), isTrue);
      expect(isValidLabelName('R&D'), isTrue);
    });

    test('refuses any other first character', () {
      expect(isValidLabelName(''), isFalse);
      expect(isValidLabelName('   '), isFalse);
      expect(isValidLabelName('#kfc'), isFalse);
      expect(isValidLabelName('@dan'), isFalse);
      expect(isValidLabelName('_x'), isFalse);
      expect(isValidLabelName('-x'), isFalse);
      expect(isValidLabelName('!'), isFalse);
      expect(isValidLabelName('😀 party'), isFalse);
      expect(isValidLabelName('\u0301a'), isFalse);
    });

    test('refuses a name longer than the limit', () {
      expect(isValidLabelName('a' * labelNameLimit), isTrue);
      expect(isValidLabelName('a' * (labelNameLimit + 1)), isFalse);
    });
  });

  group('foldKey', () {
    test('lowers case, reads _ as a space and collapses white space', () {
      expect(foldKey('Pebble_Burger'), 'pebble burger');
      expect(foldKey('  Road \t Trip '), 'road trip');
      expect(foldKey('ȘTEFAN'), 'ștefan');
    });
  });

  group('HashtagMatcher', () {
    HashtagMatch? match(String text, [List<HashtagLabel>? labels]) {
      HashtagToken token = findHashtags(text, '#').first;
      return _matcher(labels ?? _tags).match(text, token);
    }

    test('matches a name with spaces as a whole', () {
      HashtagMatch m = match('Lunch #pebble burger with Dan')!;
      expect(m.label.id, 'pebble');
      expect(
        'Lunch #pebble burger with Dan'.substring(m.start, m.end),
        '#pebble burger',
      );
      expect(m.key, 'pebble burger');
    });

    test('takes the longest name first', () {
      expect(match('#road trip to Rome')!.label.id, 'trip');
      HashtagMatch m = match('#road works')!;
      expect(m.label.id, 'road');
      expect('#road works'.substring(m.start, m.end), '#road');
    });

    test('reads an underscore as the space of a name', () {
      expect(match('#road_trip')!.label.id, 'trip');
      expect(match('#Pebble_Burger')!.label.id, 'pebble');
    });

    test('ignores case', () {
      expect(match('#GROCERIES')!.label.id, 'groc');
      expect(match('#groceries')!.label.id, 'groc');
    });

    test('needs the end of a word after the name', () {
      expect(match('#roadworks'), isNull);
      expect(match('#road-trip'), isNull);
      expect(match('#road2'), isNull);
      expect(match('#road, then'), isNotNull);
    });

    test('matches the whole word, so a prefix of a name is not enough', () {
      expect(match('#pebble'), isNull);
      expect(match('#pebble and'), isNull);
    });

    test('reads a run of spaces between the words of a name', () {
      HashtagMatch m = match('#road   trip!')!;
      expect(m.label.id, 'trip');
      expect(m.key, 'road trip');
    });

    test('does not join words across a newline', () {
      expect(match('#road\ntrip')!.label.id, 'road');
    });

    test('matches without diacritics when one name qualifies', () {
      expect(match('#cafe')!.label.id, 'cafe');
      expect(match('#CAFÉ')!.label.id, 'cafe');
    });

    test('prefers an exact name over the diacritics-free pass', () {
      List<HashtagLabel> labels = [
        _cafe,
        const HashtagLabel(id: 'plain', name: 'cafe'),
      ];
      expect(match('#cafe', labels)!.label.id, 'plain');
      expect(match('#café', labels)!.label.id, 'cafe');
    });

    test('matches nothing when two names qualify without diacritics', () {
      List<HashtagLabel> labels = [
        _cafe,
        const HashtagLabel(id: 'cafè', name: 'cafè'),
      ];
      expect(match('#cafe', labels), isNull);
    });

    test('lets the lower order win between two names that fold alike', () {
      List<HashtagLabel> labels = [
        const HashtagLabel(id: 'b', name: 'Kfc', order: 5),
        const HashtagLabel(id: 'a', name: 'kfc', order: 2),
      ];
      expect(match('#kfc', labels)!.label.id, 'a');
    });

    test('returns archived names too', () {
      expect(match('#old')!.label.archived, isTrue);
    });

    test('ignores a name that starts with a symbol', () {
      List<HashtagLabel> labels = [const HashtagLabel(id: 'x', name: '!x')];
      expect(match('#x', labels), isNull);
    });

    test('keeps an empty matcher empty', () {
      expect(_matcher([]).isEmpty, isTrue);
      expect(match('#kfc', []), isNull);
    });

    test('finds a person by the same rules', () {
      HashtagToken token = findHashtags('with @ana maria', '@').first;
      HashtagMatch m = _matcher([_dan, _anaMaria])
          .match('with @ana maria', token)!;
      expect(m.label.id, 'am');
    });
  });

  group('HashtagDraft', () {
    test('selects the tag when its words are committed (example 1)', () {
      HashtagDraft draft = _tagDraft();
      HashtagReadout r = draft.reconcile('Lunch #pebble burger ');
      expect(draft.selectedIds, ['pebble']);
      expect(draft.sourceOf('pebble'), HashtagSource.text);
      expect(r.hits.single.state, HashtagState.selected);
    });

    test('does not apply the token under the caret', () {
      HashtagDraft draft = _tagDraft();
      draft.reconcile('Lunch #pebble burger', caret: 20);
      expect(draft.selectedIds, isEmpty);
      draft.reconcile('Lunch #pebble burger ', caret: 21);
      expect(draft.selectedIds, ['pebble']);
    });

    test('selects nothing for the prefixes of a word on the way to it', () {
      HashtagDraft draft = _tagDraft();
      List<HashtagLabel> labels = [const HashtagLabel(id: 'k', name: 'k')];
      draft.updateMatcher(_matcher([...labels, ..._tags]));
      for (String typed in ['#', '#k', '#kf', '#kfc']) {
        draft.reconcile(typed, caret: typed.length);
        expect(draft.selectedIds, isEmpty, reason: typed);
      }
    });

    test('keeps a selected tag while the caret is inside its words', () {
      HashtagDraft draft = _tagDraft();
      draft.reconcile('Lunch #pebble burger ');
      draft.reconcile('Lunch #pebble burger ', caret: 12);
      expect(draft.selectedIds, ['pebble']);
    });

    test('unselects a tag whose words were removed from the text', () {
      HashtagDraft draft = _tagDraft();
      draft.reconcile('Lunch #pebble burger ');
      draft.reconcile('Lunch ');
      expect(draft.selectedIds, isEmpty);
    });

    test('never unselects a tag that was picked by hand (example 4)', () {
      HashtagDraft draft = _tagDraft();
      draft.select('pebble');
      draft.reconcile('#pebble burger ');
      draft.reconcile('');
      expect(draft.selectedIds, ['pebble']);
      expect(draft.sourceOf('pebble'), HashtagSource.manual);
    });

    test('remembers an unselect and keeps the text (example 3)', () {
      HashtagDraft draft = _tagDraft();
      draft.reconcile('Lunch #pebble burger ');
      draft.unselect('pebble');
      expect(draft.selectedIds, isEmpty);
      expect(draft.dismissedKeys, {'pebble burger'});

      HashtagReadout r = draft.reconcile('Lunch #pebble burger, fixed typo ');
      expect(draft.selectedIds, isEmpty);
      expect(r.dismissedChips.single.label!.id, 'pebble');
      expect(r.hits.single.state, HashtagState.dismissed);
    });

    test('keeps a dismissal across a reopen of the transaction', () {
      HashtagDraft draft = _tagDraft(dismissed: ['pebble burger']);
      draft.reconcile('Lunch #pebble burger ');
      expect(draft.selectedIds, isEmpty);
      expect(draft.dismissedKeys, {'pebble burger'});
    });

    test('drops a dismissal when its words are deleted', () {
      HashtagDraft draft = _tagDraft();
      draft.reconcile('Lunch #pebble burger ');
      draft.unselect('pebble');
      draft.reconcile('Lunch ');
      expect(draft.dismissedKeys, isEmpty);
      draft.reconcile('Lunch #pebble burger ');
      expect(draft.selectedIds, ['pebble']);
    });

    test('selects again by a tap and clears the dismissal', () {
      HashtagDraft draft = _tagDraft();
      draft.reconcile('#pebble burger ');
      draft.unselect('pebble');
      draft.select('pebble');
      expect(draft.selectedIds, ['pebble']);
      expect(draft.dismissedKeys, isEmpty);
      draft.reconcile('#pebble burger ');
      expect(draft.selectedIds, ['pebble']);
    });

    test('does not dismiss anything when the unselected tag has no words', () {
      HashtagDraft draft = _tagDraft(selected: ['road']);
      draft.reconcile('plain note');
      draft.unselect('road');
      expect(draft.dismissedKeys, isEmpty);
    });

    test('offers a chip for words that name nothing (example 5)', () {
      HashtagDraft draft = _tagDraft();
      HashtagReadout r = draft.reconcile('Lunch #kfc ');
      expect(draft.selectedIds, isEmpty);
      expect(r.createChips.single.token.name, 'kfc');
      expect(r.createChips.single.state, HashtagState.create);
    });

    test('offers one chip for a word written twice', () {
      HashtagDraft draft = _tagDraft();
      HashtagReadout r = draft.reconcile('#kfc and #KFC ');
      expect(r.createChips, hasLength(1));
    });

    test('offers no chip for the word under the caret', () {
      HashtagDraft draft = _tagDraft();
      HashtagReadout r = draft.reconcile('#kf', caret: 3);
      expect(r.createChips, isEmpty);
    });

    test('offers no chip for numbers, long words or symbols', () {
      HashtagDraft draft = _tagDraft();
      HashtagReadout r = draft.reconcile(
        '#123 #2026 Order #4821 #${'a' * 51} #_x ',
      );
      expect(r.createChips, isEmpty);
      expect(r.hits.every((h) => h.state == HashtagState.plain), isTrue);
    });

    test('dismisses a create chip', () {
      HashtagDraft draft = _tagDraft();
      draft.reconcile('#kfc ');
      draft.dismissKey('kfc');
      HashtagReadout r = draft.reconcile('#kfc ');
      expect(r.createChips, isEmpty);
    });

    test('selects a label made from a chip until its word goes', () {
      HashtagDraft draft = _tagDraft();
      draft.reconcile('#kfc ');
      draft.updateMatcher(
        _matcher([..._tags, const HashtagLabel(id: 'kfc', name: 'kfc')]),
      );
      draft.selectFromText('kfc');
      HashtagReadout r = draft.reconcile('#kfc ');
      expect(draft.selectedIds, ['kfc']);
      expect(draft.sourceOf('kfc'), HashtagSource.text);
      expect(r.createChips, isEmpty);
      draft.reconcile('');
      expect(draft.selectedIds, isEmpty);
    });

    test('matches a renamed tag by its new case without touching the text', () {
      HashtagDraft draft = _tagDraft();
      draft.updateMatcher(
        _matcher([const HashtagLabel(id: 'kfc', name: 'KFC')]),
      );
      draft.reconcile('Lunch #kfc ');
      expect(draft.selectedIds, ['kfc']);
    });

    test('offers an archived tag as a chip and selects nothing', () {
      HashtagDraft draft = _tagDraft();
      HashtagReadout r = draft.reconcile('#old ');
      expect(draft.selectedIds, isEmpty);
      expect(r.archivedChips.single.label!.id, 'old');
      draft.select('old');
      r = draft.reconcile('#old ');
      expect(draft.selectedIds, ['old']);
      expect(r.archivedChips, isEmpty);
    });

    test('ignores the second tag of two that share a start (example 2)', () {
      HashtagDraft draft = _tagDraft();
      draft.reconcile('#road trip to Rome #road works ');
      expect(draft.selectedIds, unorderedEquals(['trip', 'road']));
    });

    test('keeps the selection order', () {
      HashtagDraft draft = _tagDraft(selected: ['groc']);
      draft.reconcile('#road trip #pebble burger ');
      expect(draft.selectedIds, ['groc', 'trip', 'pebble']);
    });

    test('applies at most 20 distinct tags', () {
      List<HashtagLabel> labels = [
        for (int i = 0; i < 25; i++) HashtagLabel(id: 't$i', name: 'tag$i'),
      ];
      HashtagDraft draft = HashtagDraft(
        sigil: tagSigil,
        matcher: _matcher(labels),
      );
      String text = [for (int i = 0; i < 25; i++) '#tag$i'].join(' ') + ' ';
      HashtagReadout r = draft.reconcile(text);
      expect(draft.selectedIds, hasLength(maxHashtagsPerNote));
      expect(draft.selectedIds.first, 't0');
      expect(r.hits.where((h) => h.state == HashtagState.plain), hasLength(5));
    });

    test('only reads when told not to apply the text', () {
      HashtagDraft draft = _tagDraft();
      HashtagReadout r = draft.reconcile('#pebble burger ', applyText: false);
      expect(draft.selectedIds, isEmpty);
      expect(r.hits.single.state, HashtagState.plain);
    });

    test('clears the selection and dismisses the words that named a tag', () {
      HashtagDraft draft = _tagDraft(selected: ['groc']);
      draft.reconcile('#pebble burger #road trip ');
      draft.clear();
      expect(draft.selectedIds, isEmpty);
      expect(draft.dismissedKeys, {'pebble burger', 'road trip'});
    });

    test('reads people with the same rules', () {
      HashtagDraft draft = _personDraft();
      HashtagReadout r = draft.reconcile(
        'Split with @dan, @ana maria and @ioana ',
      );
      expect(draft.selectedIds, ['dan', 'am']);
      expect(r.createChips.single.token.name, 'ioana');
    });

    test('does not read # words as people or @ words as tags', () {
      HashtagDraft people = _personDraft();
      people.reconcile('#dan #maria ');
      expect(people.selectedIds, isEmpty);
      HashtagDraft tags = _tagDraft();
      tags.reconcile('@road @pebble burger ');
      expect(tags.selectedIds, isEmpty);
    });

    test('creates no person from a time', () {
      HashtagDraft draft = _personDraft();
      HashtagReadout r = draft.reconcile('at @5pm ');
      expect(r.createChips, isEmpty);
    });

    test('handles a note of 500 characters', () {
      HashtagDraft draft = _tagDraft();
      String text = ('word #kfc ' * 50).substring(0, 500);
      draft.reconcile(text);
      expect(draft.selectedIds, isEmpty);
    });
  });

  group('worked example 6', () {
    test('reads no token from numbers, links and e-mail addresses', () {
      String text =
          'Order #4821 paid, see https://shop.example/a#top, mail me@x.com';
      expect(findHashtags(text, '#').map((t) => t.isCandidate), [false]);
      expect(findHashtags(text, '@'), isEmpty);
    });
  });

  group('searchItems', () {
    List<String> run(List<String> items, String query) =>
        searchItems<String>(items, query, (s) => s).map((h) => h.item).toList();

    test('returns everything for an empty query', () {
      expect(run(['b', 'a'], ''), ['b', 'a']);
      expect(run(['b', 'a'], '  '), ['b', 'a']);
      expect(run(['b', 'a'], '#'), ['b', 'a']);
    });

    test('orders by score and keeps the order of the list inside a score', () {
      List<String> items = [
        'groceries',
        'trip 2015',
        'road trip',
        'road',
        'project A',
      ];
      expect(run(items, 'ro'), ['road trip', 'road', 'groceries', 'project A']);
      expect(run(items, 'road'), ['road', 'road trip']);
      expect(run(items, 'trip'), ['trip 2015', 'road trip']);
    });

    test('scores an equal key above a start above a substring', () {
      List<SearchHit<String>> hits = searchItems<String>(
        ['xroad', 'road trip', 'road'],
        'road',
        (s) => s,
      );
      expect(hits.map((h) => h.item), ['road', 'road trip', 'xroad']);
      expect(hits.map((h) => h.score), [3, 2, 1]);
    });

    test('ignores case, diacritics and a leading sigil', () {
      expect(run(['Café', 'cafe bar', 'tea'], 'CAFE'), ['Café', 'cafe bar']);
      expect(run(['café'], 'cafe'), ['café']);
      expect(run(['Ștefan'], 'stefan'), ['Ștefan']);
      expect(run(['Hồng Phúc'], 'hong phuc'), ['Hồng Phúc']);
      expect(run(['Елена', 'Пётр'], 'петр'), ['Пётр']);
      expect(run(['road trip'], '#road'), ['road trip']);
      expect(run(['dan'], '@da'), ['dan']);
    });

    test('reads an underscore as a space', () {
      expect(run(['road trip'], 'road_trip'), ['road trip']);
    });

    test('drops items that do not match', () {
      expect(run(['dan', 'maria'], 'zzz'), isEmpty);
    });

    test('marks the match in the original text', () {
      SearchHit<String> hit = searchItems<String>(
        ['Road Trip'],
        'trip',
        (s) => s,
      ).single;
      expect('Road Trip'.substring(hit.matchStart, hit.matchEnd), 'Trip');
      SearchHit<String> accented = searchItems<String>(
        ['Un café'],
        'cafe',
        (s) => s,
      ).single;
      expect(
        'Un café'.substring(accented.matchStart, accented.matchEnd),
        'café',
      );
    });

    test('searches items of any type by their text', () {
      List<({String name, int n})> items = [
        (name: 'dan', n: 1),
        (name: 'ana', n: 2),
      ];
      List<int> found = searchItems(
        items,
        'an',
        (i) => i.name,
      ).map((h) => h.item.n).toList();
      expect(found, [2, 1]);
    });

    test('runs over hundreds of items', () {
      List<String> items = [for (int i = 0; i < 500; i++) 'tag number $i'];
      Stopwatch watch = Stopwatch()..start();
      List<String> found = run(items, '49');
      expect(found, isNotEmpty);
      expect(watch.elapsedMilliseconds, lessThan(1000));
    });
  });
}
