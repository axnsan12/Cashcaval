import 'dart:math';

import 'package:budget/struct/hashtags.dart';
import 'package:flutter_test/flutter_test.dart';

// docs/features/tags-and-people.md §4.3 (the edge cases), §6.1 to §6.3 and §6.6.

const int _limit = 2000;

List<String> _words(String text) => [for (NoteWord w in findNoteWords(text)) w.sigil + w.name];

String _without(String note, String word) => withoutNoteWord(note, word[0], labelKey(word.substring(1)));

String _renamed(String note, String from, String to) =>
    withNoteWordRenamed(note, from[0], labelKey(from.substring(1)), to.substring(1));

String? _with(String note, String word, {int limit = _limit}) =>
    withNoteWord(note, word[0], word.substring(1), limit: limit);

void main() {
  group('findNoteWords', () {
    for (var (String text, List<String> words) in [
      ('Lunch #kfc with @dan', ['#kfc', '@dan']),
      ('#Pebble_Burger #2026trip #e-mail', ['#Pebble_Burger', '#2026trip', '#e-mail']),
      ('#café #日本旅行 #Ștefan', ['#café', '#日本旅行', '#Ștefan']),
      ('#road trip', ['#road']),
      ('#kfc, #kfc. (#kfc)', ['#kfc', '#kfc', '#kfc']),
      ("@dan's birthday, @dan’s cake", ['@dan', '@dan']),
      ("Dinner at @O'Neil", ["@O'Neil"]),
      ('#kfc-ul din colț', ['#kfc-ul']),
      ('#kfc#work@dan', ['#kfc', '#work', '@dan']),
      ("@dan's#work", ['@dan', '#work']),
      ('#B&B', ['#B']),
      ('#123 Order #4821', ['#123', '#4821']),
      ('abc#def C# a@b.com #_x #-x #! #😀 #', []),
      ('https://example.com/page#top www.example.com/#top', []),
      ('Lunch.#kfc me@dan#kfc /#kfc', []),
      ('Lunch\n#kfc', ['#kfc']),
      ('', []),
    ]) {
      test('reads "$text"', () => expect(_words(text), words));
    }

    test('says where the words are', () {
      String text = "At #kfc's (@dan)";
      expect([for (NoteWord w in findNoteWords(text)) text.substring(w.start, w.end)], ['#kfc', '@dan']);
    });

    test('a new tag needs a letter, and a new person starts with one', () {
      bool makes(String text) => findNoteWords(text).single.makesLabel;
      expect(makes('#kfc'), isTrue);
      expect(makes('#2026trip'), isTrue);
      expect(makes('#2026'), isFalse);
      expect(makes('@dan'), isTrue);
      expect(makes('@5pm'), isFalse);
      expect(makes('#${'a' * 50}'), isTrue);
      expect(makes('#${'a' * 51}'), isFalse);
    });
  });

  group('names', () {
    test('case and accents make no other name', () {
      expect(labelKey('KFC'), labelKey('kfc'));
      expect(labelKey('Mașină'), labelKey('masina'));
      expect(labelKey('café'), labelKey('cafe\u0301'));
      expect(labelKey("O’Neil"), labelKey("o'neil"));
      expect({labelKey('road_trip'), labelKey('roadtrip'), labelKey('road-trip')}, hasLength(3));
    });

    test('a name is what can be typed after the sigil', () {
      for (String name in ['kfc', 'road_trip', 'e-mail', "O'Neil", '2026', '日本', 'x_']) {
        expect(isTypableName(name), isTrue, reason: name);
      }
      for (String name in ['', 'road trip', ' kfc', '#kfc', '@dan', 'a[b]', 'a{b', 'B&B', 'Dr. Who', '_x', '-x', 'x-', '🍕',
        "McDonald's", 'a#b', 'www.a']) {
        expect(isTypableName(name), isFalse, reason: name);
      }
    });

    for (var (String name, String typable) in [
      ('kfc', 'kfc'),
      ('road trip', 'road_trip'),
      ('  road   trip ', 'road_trip'),
      ('Mom & Dad', 'Mom_Dad'),
      ('B&B', 'B_B'),
      ('@dan', 'dan'),
      ('#kfc', 'kfc'),
      ('C#', 'C'),
      ('a_ b', 'a_b'),
      ('a _b', 'a_b'),
      ('food/drink [old]', 'food_drink_old'),
      ("McDonald's", 'McDonalds'),
      ("McDonald's 🍔", 'McDonalds'),
      ("Wendy's!", 'Wendys'),
      ('Mom’s.', 'Moms'),
      ("Dan's's", "Dan'ss"),
      ('a--b', 'a_b'),
      ('x-', 'x'),
      ('café 🍕 bar', 'café_bar'),
      ('🍕', ''),
      ('_x', 'x'),
    ]) {
      test('"$name" becomes "$typable"', () {
        expect(typableName(name), typable);
        if (typable.isNotEmpty) expect(isTypableName(typable), isTrue);
      });
    }

    test('of random characters read back whole, or have nothing to type', () {
      Random random = Random(11);
      List<String> parts = [
        'a', 'B', 'ș', 'e\u0301', '\u0301', '日', '5', '_', '-', "'", '’', "'s", '’S', ' ', '.', '&', '#', '@', '🍔', '!',
        'www.', 'https://', //
      ];
      for (int i = 0; i < 50000; i++) {
        String name = [
          for (int k = random.nextInt(8); k >= 0; k--) parts[random.nextInt(parts.length)],
        ].join();
        String typable = typableName(name);
        expect(typable.isEmpty || isTypableName(typable), isTrue, reason: '"$name" -> "$typable"');
        expect(typableName(typable), typable, reason: name);
      }
    });
  });

  group('adding a word', () {
    for (var (String note, String result) in [
      ('', '#kfc'),
      ('Lunch', 'Lunch #kfc'),
      ('Lunch ', 'Lunch #kfc'),
      ('Lunch\n', 'Lunch\n#kfc'),
      ('Lunch.', 'Lunch. #kfc'),
      ('Lunch at kfc', 'Lunch at kfc #kfc'),
      ('Lunch #kfcdrive', 'Lunch #kfcdrive #kfc'),
      ('Lunch #KFC', 'Lunch #KFC'),
      ('Lunch @kfc', 'Lunch @kfc #kfc'),
      ('See https://a.example/x', 'See https://a.example/x #kfc'),
    ]) {
      test('"$note"', () => expect(_with(note, '#kfc'), result));
    }

    test('needs room', () {
      expect(_with('a' * 5, '#kfc', limit: 10), 'aaaaa #kfc');
      expect(_with('a' * 6, '#kfc', limit: 10), isNull);
      expect(_with('#kfc ${'a' * 20}', '#kfc', limit: 10), startsWith('#kfc'));
    });
  });

  group('taking a word out', () {
    for (var (String note, String result) in [
      ('Lunch #kfc with @dan', 'Lunch with @dan'),
      ('Lunch #kfc', 'Lunch'),
      ('#kfc lunch', 'lunch'),
      ('Lunch #kfc.', 'Lunch.'),
      ('Lunch #kfc, then home', 'Lunch, then home'),
      ('Lunch, #kfc', 'Lunch'),
      ('Lunch, #kfc with Dan', 'Lunch, with Dan'),
      ('#kfc, #work, #home', '#work, #home'),
      ('#work, #kfc, #home', '#work, #home'),
      ('#work, #home, #kfc', '#work, #home'),
      ('#work,#kfc,#home', '#work,#home'),
      ('Tags: #kfc, #work', 'Tags: #work'),
      ('Tags: #kfc', 'Tags:'),
      ('Lunch (#kfc), late', 'Lunch, late'),
      ('Lunch (#kfc #work)', 'Lunch (#work)'),
      ('Lunch (with #kfc)', 'Lunch (with)'),
      ('Lunch “#kfc” late', 'Lunch late'),
      ('Lunch - #kfc - late', 'Lunch - late'),
      ('Lunch - #kfc', 'Lunch'),
      ('#kfc: 2 menus', '2 menus'),
      ('#kfc!!', ''),
      ("@dan at #kfc's", '@dan at'),
      ('#kfc and #KFC', 'and'),
      ('#kfc lunch, #kfc dinner', 'lunch, dinner'),
      ('#kfc #kfc', ''),
      ('#kfc#work', '#work'),
      ('#work#kfc', '#work'),
      ('Lunch\n#kfc #work\nlate', 'Lunch\n#work\nlate'),
      ('Lunch\n#kfc\nlate', 'Lunch\nlate'),
      ('- #kfc\n- milk', '- milk'),
      ('🍗 #kfc 🍟', '🍗 🍟'),
      ('#kfcdrive #kfc-ul #kfc_2 kfc x#kfc @kfc', '#kfcdrive #kfc-ul #kfc_2 kfc x#kfc @kfc'),
      ('https://a.example/#kfc', 'https://a.example/#kfc'),
    ]) {
      test('"${note.replaceAll('\n', '⏎')}"', () => expect(_without(note, '#kfc'), result));
    }

    test('ignores accents', () => expect(_without('La #mașină și #Masina', '#masina'), 'La și'));

    test('keeps the link that the word begins', () {
      expect(_without('#www.shop.example,#deals', '#www'), 'www.shop.example,#deals');
      expect(_words(_without('#kfc#www.shop.example,#deals', '#www')), ['#kfc']);
    });

    test('leaves the words that are kept', () {
      String note = 'Old #kfc and new #kfc';
      expect(withoutNoteWord(note, '#', 'kfc', keep: (word) => word.start > 10), 'Old and new #kfc');
    });
  });

  group('renaming a word', () {
    for (var (String note, String result) in [
      ('Trip (#lisbon), late', 'Trip (#portugal), late'),
      ('#lisbon #Lisbon #lisbón', '#portugal #portugal #portugal'),
      ("#lisbon's trams", "#portugal's trams"),
      ('#lisbon_2025 #lisbon-trip #lisbonne lisbon @lisbon', '#lisbon_2025 #lisbon-trip #lisbonne lisbon @lisbon'),
      ('https://a.example/#lisbon #lisbon.', 'https://a.example/#lisbon #portugal.'),
    ]) {
      test('"$note"', () => expect(_renamed(note, '#lisbon', '#portugal'), result));
    }
  });

  test('taking a word out of a random note with links always works, and keeps its other words', () {
    Random random = Random(13);
    List<String> parts = [
      '#www', '#www.shop.example', 'www.', '#https', '://', 'https://a.example/', '#deals', '@www', ',', '.', '/', '#', '@',
      ' ', '\n', 'x', "'s", '(', ')', ':', //
    ];
    for (int i = 0; i < 50000; i++) {
      String note = [
        for (int k = random.nextInt(9); k >= 0; k--) parts[random.nextInt(parts.length)],
      ].join();
      for (String word in {for (String w in _words(note)) labelKey(w)}) {
        String without = _without(note, word);
        expect(_words(without), [for (String w in _words(note)) if (labelKey(w) != word) w],
            reason: '$note without $word -> $without');
      }
    }
  });

  test('random notes keep all of their other words', () {
    Random random = Random(7);
    List<String> parts = [
      '#kfc', '#KFC', "#kfc's", '#work', '@dan', "@dan's", 'lunch', 'at', '5', '€', ',', ';', '.', '!', ':', '(', ')', '"',
      '-', '/', ' ', ' ', ' ', '\n', 'https://a.example/#kfc', '#kfcdrive', 'x#kfc', '🍗', //
    ];
    for (int i = 0; i < 20000; i++) {
      String note = [
        for (int k = random.nextInt(12); k >= 0; k--) parts[random.nextInt(parts.length)],
      ].join();
      List<String> others = [for (String w in _words(note)) if (labelKey(w) != '#kfc') w];
      String without = _without(note, '#kfc');
      expect(_words(without), others, reason: '$note -> $without');
      String renamed = _renamed(note, '#kfc', '#portugal');
      expect(_words(renamed).length, _words(note).length, reason: note);
      expect([for (String w in _words(renamed)) if (w != '#portugal') w], others, reason: note);
      expect(_words(_with(without, '#kfc')!), [...others, '#kfc'], reason: without);
    }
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
      List<String> found = run(items, '49');
      expect(found, isNotEmpty);
    });
  });
}
