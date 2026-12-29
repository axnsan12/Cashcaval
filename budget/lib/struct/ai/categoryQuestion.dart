import 'dart:math' as math;

import 'package:budget/database/tables.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/digitMask.dart';
import 'package:budget/struct/renameRules.dart' show looksLikePerson, personKindHints;
import 'package:budget/struct/textSearch.dart';
import 'package:drift/drift.dart';

// What the category suggestions ask a decision model (docs/features/ai-categories.md §5.4): which of the user's
// categories a new title belongs to. Only this file decides what goes into such a request.

// A new title that needs a category.
class CategoryAsk {
  const CategoryAsk({required this.title, this.amount, this.currency, this.income});

  final String title;
  // The amount when it is known, with any sign, and its currency.
  final double? amount;
  final String? currency;
  // The direction, when the user set it or a bank row has it. Null lists the categories of both.
  final bool? income;

  // The amount that the request may tell, or null.
  double? get roundedAmount => amount == null || amount == 0 ? null : roundToOneDigit(amount!.abs());
}

// Returns `amount` with one digit that isn't 0: 640 becomes 600, and 0.37 becomes 0.4.
double roundToOneDigit(double amount) {
  double unit = math.pow(10, (math.log(amount) / math.ln10 + 1e-9).floor()).toDouble();
  return double.parse(((amount / unit).round() * unit).toStringAsPrecision(6));
}

// A main category, or one of its subcategories.
class CategoryOption {
  const CategoryOption(this.main, [this.sub]);

  final TransactionCategory main;
  final TransactionCategory? sub;

  String get pk => (sub ?? main).categoryPk;
  String get name => sub == null ? main.name : main.name + " › " + sub!.name;
}

// A choice question takes 255 answers at most. With more categories than this, only the main ones are listed.
const int maxCategoryOptions = 200;

// How many past transactions go out with a title: those with similar words, those with the nearest amounts, and the
// last ones (§6 has what each of them adds).
const int similarTitlesSent = 5;
const int nearestAmountsSent = 3;
const int lastTransactionsSent = 5;

// Numbers with this many digits are replaced in every title.
const int _longNumber = 5;

// The answer that says that nothing fits.
const String _noneKey = "other";
const String _noneText = "The title doesn't say what it was for, or no category fits";
const String _aboutUser =
    "A person keeps track of their own spending and income. They named the categories themselves, and use each one in their own way.";

// A title of the past in one category.
class PastTitle {
  const PastTitle({required this.title, required this.option, this.count = 1, this.amount});

  final String title;
  final CategoryOption option;
  // How many transactions have it in this category.
  final int count;
  // The amount of its transaction that is nearest to the new one.
  final double? amount;
}

// What the user's own data says for one question.
class CategoryKnowledge {
  CategoryKnowledge._({
    required this.options,
    required this.similar,
    required this.nearest,
    required this.last,
    required Set<String> names,
  }) : _names = names;

  // The categories to pick from.
  final List<CategoryOption> options;
  // The past titles that share words with the new one, the most similar first.
  final List<PastTitle> similar;
  // The past titles whose amount is nearest to the new one. Empty while the amount isn't known.
  final List<PastTitle> nearest;
  // The titles of the last transactions, newest first.
  final List<PastTitle> last;
  // The words of the names of people, which no past title may hold.
  final Set<String> _names;

  // Whether `title` is only the name of somebody.
  bool isOnlyAName(String title) {
    Set<String> words = nameWords(title);
    return words.isNotEmpty && words.every(_names.contains);
  }
}

// Reads what the questions about several titles need. What they share is read once.
class CategoryPast {
  CategoryPast(this.db);

  final FinanceDatabase db;
  late final Future<List<TransactionCategory>> _categories =
      (db.select(db.categories)..orderBy([(c) => OrderingTerm.asc(c.order)])).get();
  late final Future<Set<String>> _names = _namesOfPeople(db);
  late final Future<int> _titleCount = _PastTitles.countIn(db);
  // The last transactions, by the direction of the categories to pick from.
  final Map<bool?, Future<List<PastTitle>>> _last = {};

  // The database does the work on the past titles, off the UI's thread.
  Future<CategoryKnowledge> about(CategoryAsk ask) async {
    List<TransactionCategory> all = await _categories;
    bool offered(TransactionCategory c) => !c.archived && c.categoryPk != "0";
    List<CategoryOption> options = [
      for (TransactionCategory main in all)
        if (main.mainCategoryPk == null && offered(main) && (ask.income == null || main.income == ask.income)) ...[
          CategoryOption(main),
          for (TransactionCategory sub in all)
            if (sub.mainCategoryPk == main.categoryPk && offered(sub)) CategoryOption(main, sub),
        ],
    ];
    Map<String, CategoryOption> optionOf = {for (CategoryOption option in options) option.pk: option};
    if (options.length > maxCategoryOptions) {
      options = [for (CategoryOption option in options) if (option.sub == null) option].take(maxCategoryOptions).toList();
      Map<String, CategoryOption> mains = {for (CategoryOption option in options) option.pk: option};
      // What is in a subcategory then speaks for its main category.
      optionOf = {
        ...mains,
        for (TransactionCategory sub in all)
          if (mains[sub.mainCategoryPk] case CategoryOption main) sub.categoryPk: main,
      };
    }
    Set<String> names = await _names;
    _PastTitles past = _PastTitles(db, optionOf, names, foldForSearch(ask.title).trim());
    return CategoryKnowledge._(
      options: options,
      similar: await past.similarTo(ask.title, titles: await _titleCount),
      nearest: await past.nearestTo(ask),
      last: await (_last[ask.income] ??= past.last()),
      names: names,
    );
  }

  static Future<Set<String>> _namesOfPeople(FinanceDatabase db) async {
    List<String> names = [for (Person person in await db.select(db.people).get()) person.name];
    Expression<String> counterparty = db.externalSourceRows.counterparty;
    List<String> payers = await (db.selectOnly(db.externalSourceRows, distinct: true)
          ..addColumns([counterparty])
          ..where(counterparty.isNotNull() & db.externalSourceRows.kindHint.isIn(personKindHints)))
        .map((row) => row.read(counterparty)!)
        .get();
    return {
      for (String name in names) ...nameWords(name),
      for (String payer in payers)
        if (looksLikePerson(payer, kindHint: personKindHints.first)) ...nameWords(payer),
    };
  }

}

// Finds the past titles that say something about a new one.
class _PastTitles {
  _PastTitles(this.db, this.optionOf, this.names, this.asked);

  final FinanceDatabase db;
  // The answer that stands for each category. A title in another category says nothing.
  final Map<String, CategoryOption> optionOf;
  // The words of the names of people.
  final Set<String> names;
  // The title that is asked about. Only the example of the consent sheet has it in the past.
  final String asked;

  // How many rows to read at most, before titles with names and repeated ones are left out.
  static const int _read = 60;
  // Titles that share words are read whole, because how rare a word is counts all of them.
  static const int _readSimilar = 3000;

  static const String _from = "FROM transactions t";
  static const String _where = """
    WHERE TRIM(t.name) <> '' AND t.category_fk <> '0' AND t.paired_transaction_fk IS NULL
      AND t.objective_loan_fk IS NULL""";
  static const String _category = "COALESCE(t.sub_category_fk, t.category_fk)";

  Future<List<QueryRow>> _select(String sql, List<Variable> variables) =>
      db.customSelect(sql, variables: variables, readsFrom: {db.transactions, db.wallets}).get();

  // Returns the first `count` titles of `rows`, each once for its category.
  List<PastTitle> _firstOf(List<QueryRow> rows, int count) {
    List<PastTitle> found = [];
    Set<(CategoryOption, String)> seen = {};
    for (QueryRow row in rows) {
      if (found.length == count) break;
      CategoryOption? option = optionOf[row.read<String>("category")];
      String title = row.read<String>("title");
      if (option == null || nameWords(title).any(names.contains) || foldForSearch(title) == asked) continue;
      if (seen.add((option, foldForSearch(title)))) {
        found.add(PastTitle(title: title, option: option, amount: row.readNullable<double>("amount")));
      }
    }
    return found;
  }

  Future<List<PastTitle>> last() async => _firstOf(
        await _select(
          """
          SELECT $_category AS category, TRIM(t.name) AS title, NULL AS amount $_from $_where AND t.date_created <= ?1
          ORDER BY t.date_created DESC, t.rowid DESC LIMIT $_read
          """,
          [Variable<DateTime>(DateTime.now())],
        ),
        lastTransactionsSent,
      );

  Future<List<PastTitle>> nearestTo(CategoryAsk ask) async {
    if (ask.roundedAmount == null || ask.currency == null) return [];
    // Twice as much is as far as half as much. The other columns come from the row with the smallest distance.
    return _firstOf(
      await _select(
        """
        SELECT $_category AS category, TRIM(t.name) AS title, ABS(t.amount) AS amount, COUNT(*) AS n,
          MIN(CASE WHEN ABS(t.amount) > ?1 THEN ABS(t.amount) / ?1 ELSE ?1 / ABS(t.amount) END) AS distance
        $_from JOIN wallets w ON w.wallet_pk = t.wallet_fk $_where AND t.amount <> 0 AND w.currency = ?2
        GROUP BY category, LOWER(TRIM(t.name))
        ORDER BY distance, n DESC LIMIT $_read
        """,
        [Variable<double>(ask.amount!.abs()), Variable<String>(ask.currency)],
      ),
      nearestAmountsSent,
    );
  }

  // Returns how many different titles there are.
  static Future<int> countIn(FinanceDatabase db) => db
      .customSelect("SELECT COUNT(DISTINCT LOWER(TRIM(t.name))) AS n $_from $_where", readsFrom: {db.transactions})
      .map((row) => row.read<int>("n"))
      .getSingle();

  Future<List<PastTitle>> similarTo(String title, {required int titles}) async {
    Set<String> words = nameWords(title);
    if (words.isEmpty) return [];
    // A word of the title or its first five letters, so that "tablet" and "tablets" find each other.
    List<String> starts = [for (String word in words) word.length > 5 ? word.substring(0, 5) : word];
    List<QueryRow> rows = await _select(
      """
      SELECT category, title, n, search_fold(title) AS folded
      FROM (
        SELECT $_category AS category, TRIM(t.name) AS title, COUNT(*) AS n $_from $_where
        GROUP BY category, LOWER(TRIM(t.name))
      )
      WHERE ${[for (int i = 0; i < starts.length; i++) "INSTR(folded, ?${i + 1}) > 0"].join(" OR ")}
      LIMIT $_readSimilar
      """,
      [for (String start in starts) Variable<String>(start)],
    );
    // In how many titles each word occurs. A rare word says more than "market".
    Map<String, int> usedIn = {};
    Map<String, Set<String>> wordsOf = {};
    for (QueryRow row in rows) {
      String folded = row.read<String>("folded");
      if (wordsOf.containsKey(folded)) continue;
      for (String word in wordsOf[folded] = nameWords(folded)) {
        usedIn[word] = (usedIn[word] ?? 0) + 1;
      }
    }
    List<(double, PastTitle)> scored = [];
    for (QueryRow row in rows) {
      CategoryOption? option = optionOf[row.read<String>("category")];
      String folded = row.read<String>("folded");
      Set<String> past = wordsOf[folded]!;
      if (option == null || past.any(names.contains) || folded == asked) continue;
      double score = 0;
      for (String word in words) {
        double match = past.contains(word)
            ? 1
            : past.any((other) => _startAlike(word, other))
                ? 0.6
                : 0;
        score += match * math.log(titles / math.max(1, usedIn[word] ?? 1));
      }
      if (score <= 1.5) continue;
      scored.add((
        // The words that the new title doesn't have make a past one less similar.
        score / (1 + 0.15 * past.length),
        PastTitle(title: row.read<String>("title"), option: option, count: row.read<int>("n")),
      ));
    }
    scored.sort((a, b) {
      int byScore = b.$1.compareTo(a.$1);
      return byScore != 0 ? byScore : b.$2.count.compareTo(a.$2.count);
    });
    return [for (var (_, PastTitle found) in scored.take(similarTitlesSent)) found];
  }

  static bool _startAlike(String a, String b) =>
      a.length > 4 && b.length > 4 && a.substring(0, 5) == b.substring(0, 5);
}

final RegExp _word = RegExp(r"[\p{L}]{3,}", unicode: true);

// Returns the words of `name` with at least 3 letters, without diacritics and in lower case.
Set<String> nameWords(String name) =>
    {for (RegExpMatch match in _word.allMatches(foldForSearch(name))) match[0]!};

final RegExp _letter = RegExp(r"\p{L}", unicode: true);

// Whether `title` says enough to ask about it.
bool saysSomething(String title) => _letter.allMatches(title).length >= 3;

// How likely one answer is.
typedef LikelyCategory = ({CategoryOption option, double certainty});

// A request about one or several titles, with the way to read its answer.
class CategoryQuestions {
  CategoryQuestions._(this.request, this.titles, this._options, this._choices);

  // How many titles share a request. Gemini refuses nearly equal requests that arrive together, and a model that takes
  // only yes/no questions gets one for each of the `options` categories.
  static int titlesTogether(int options, {required bool choices}) => choices ? 10 : math.max(1, 100 ~/ options);

  final AiRequest request;
  // The titles as they are sent.
  final List<String> titles;
  final List<List<CategoryOption>> _options;
  final bool _choices;

  // Builds the request about `asks`, each with what the user's data says for it. `choices` is whether the model picks
  // one of several answers. Without it, each category gets a yes/no question.
  factory CategoryQuestions(
    List<(CategoryAsk, CategoryKnowledge)> asks, {
    required String model,
    required bool choices,
  }) {
    NumberMask mask = NumberMask(seed: 0, minRun: _longNumber, minGrouped: _longNumber);
    List<String> titles = [];
    List<AiQuestion> questions = [];
    String about = _aboutUser;
    String list(String intro, List<PastTitle> past, {String? currency}) => past.isEmpty
        ? ""
        : intro +
            [
              for (PastTitle one in past)
                '"' +
                    mask.apply(one.title) +
                    '"' +
                    (one.amount == null ? "" : _about(roundToOneDigit(one.amount!), currency)) +
                    " in " +
                    one.option.name,
            ].join("; ") +
            ".";
    String pastOf(CategoryAsk ask, CategoryKnowledge known) =>
        list(" Past transactions with the nearest amounts: ", known.nearest, currency: ask.currency) +
        list(" Past transactions with similar words: ", known.similar) +
        list(" The last transactions before it: ", known.last);

    if (!choices) {
      about += " Their categories: " +
          [for (CategoryOption option in asks.first.$2.options) option.name].join("; ") +
          ".";
    }
    for (var (int i, (CategoryAsk ask, CategoryKnowledge known)) in asks.indexed) {
      String title = mask.apply(ask.title.trim());
      titles.add(title);
      double? amount = ask.roundedAmount;
      String transaction = '"' + title + '"' + (amount == null ? "" : _about(amount, ask.currency));
      if (choices) {
        questions.add(AiQuestion.choice(
          id: _questionId(i),
          text: "Which category does this person put the transaction " +
              transaction +
              " in?" +
              pastOf(ask, known),
          options: {
            for (var (int k, CategoryOption option) in known.options.indexed) _optionId(k): option.name,
            _noneKey: _noneText,
          },
        ));
        continue;
      }
      // What the past says goes out once, and not with the question about each category.
      about += " About " + transaction + ":" + pastOf(ask, known);
      for (var (int k, CategoryOption option) in known.options.indexed) {
        questions.add(AiQuestion(
          id: _questionId(i) + "_" + _optionId(k),
          text: "Does this person put the transaction " + transaction + ' in the category "' + option.name + '"?',
          yes: '"' + option.name + '" is the category that fits best',
          no: "Another category fits better, or the title doesn't say what it was for",
        ));
      }
    }
    return CategoryQuestions._(
      AiRequest(
        purpose: AiPurpose.categorySuggestion,
        instructions: about,
        model: model,
        questions: questions,
      ),
      titles,
      [for (var (_, CategoryKnowledge known) in asks) known.options],
      choices,
    );
  }

  static String _questionId(int i) => "t" + i.toString().padLeft(2, "0");
  static String _optionId(int k) => "c" + k.toString().padLeft(3, "0");

  static String _about(double amount, String? currency) =>
      " of about " + _plainNumber(amount) + (currency == null ? "" : " " + currency.toUpperCase());

  static String _plainNumber(double amount) =>
      amount == amount.roundToDouble() ? amount.round().toString() : amount.toString();

  // Returns the likeliest category of each title, or null where the model says that none fits.
  List<LikelyCategory?> read(AiDecisions answers) => [
        for (int i = 0; i < _options.length; i++) _likeliest(i, answers),
      ];

  LikelyCategory? _likeliest(int i, AiDecisions answers) {
    Map<String, double> likely = _choices
        ? answers.picks[_questionId(i)] ?? const {}
        : {
            for (int k = 0; k < _options[i].length; k++)
              _optionId(k): answers.yes[_questionId(i) + "_" + _optionId(k)] ?? 0,
          };
    LikelyCategory? best;
    for (var (int k, CategoryOption option) in _options[i].indexed) {
      double certainty = likely[_optionId(k)] ?? 0;
      if (certainty > (best?.certainty ?? 0)) best = (option: option, certainty: certainty);
    }
    return best == null || best.certainty < (likely[_noneKey] ?? 0) ? null : best;
  }
}

// Returns the category that the user's own data gives a title: the one that transactions with exactly this title have
// most often, or the one of the associated title that is exactly this. Null when it gives none.
Future<CategoryOption?> knownCategoryOf(FinanceDatabase db, String title) async {
  String folded = foldForSearch(title).trim();
  if (folded.isEmpty) return null;
  List<QueryRow> used = await db.customSelect(
    """
    SELECT t.category_fk AS main, t.sub_category_fk AS sub, TRIM(t.name) AS title, COUNT(*) AS n,
      MAX(t.date_created) AS last
    FROM transactions t
    WHERE LENGTH(TRIM(t.name)) = ?1 AND t.category_fk <> '0' AND t.paired_transaction_fk IS NULL
      AND t.objective_loan_fk IS NULL
    GROUP BY main, sub, LOWER(TRIM(t.name))
    ORDER BY n DESC, last DESC
    """,
    variables: [Variable<int>(title.trim().length)],
    readsFrom: {db.transactions},
  ).get();
  Map<(String, String?), int> counts = {};
  for (QueryRow row in used) {
    if (foldForSearch(row.read<String>("title")) != folded) continue;
    (String, String?) category = (row.read<String>("main"), row.readNullable<String>("sub"));
    counts[category] = (counts[category] ?? 0) + row.read<int>("n");
  }
  for (MapEntry<(String, String?), int> entry
      in counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value))) {
    CategoryOption? option = await _optionOf(db, entry.key.$1, entry.key.$2);
    if (option != null) return option;
  }
  List<TransactionAssociatedTitle> titles = await (db.select(db.associatedTitles)
        ..where((a) => a.archived.equals(false) & a.title.length.equals(title.trim().length))
        ..orderBy([(a) => OrderingTerm.desc(a.order)]))
      .get();
  for (TransactionAssociatedTitle associated in titles) {
    if (foldForSearch(associated.title).trim() != folded) continue;
    TransactionCategory? category = await db.getCategoryInstanceOrNull(associated.categoryFk);
    CategoryOption? option = category == null
        ? null
        : await _optionOf(db, category.mainCategoryPk ?? category.categoryPk,
            category.mainCategoryPk == null ? null : category.categoryPk);
    if (option != null) return option;
  }
  return null;
}

// Returns the category with its subcategory, as far as they exist and aren't archived.
Future<CategoryOption?> _optionOf(FinanceDatabase db, String mainPk, String? subPk) async {
  TransactionCategory? main = await db.getCategoryInstanceOrNull(mainPk);
  if (main == null || main.archived) return null;
  TransactionCategory? sub = subPk == null ? null : await db.getCategoryInstanceOrNull(subPk);
  return CategoryOption(main, sub == null || sub.archived ? null : sub);
}
