import 'dart:convert';

import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:flutter/foundation.dart';

// The requests that the category suggestions sent from this device (docs/features/ai-categories.md §5.8). A request goes
// out without a sheet that shows it first, so this list shows it afterwards. None of it is synced, backed up or
// exported.

const String categoryRequestsFileName = "aiCategoryRequests.json";

// What the list keeps.
const int maxCategoryRequests = 200;
const Duration categoryRequestsKept = Duration(days: 30);

// One title of a request, as it was sent, and what became of it.
class SentTitle {
  SentTitle({required this.title, this.answered = false, this.category, this.certainty, this.saved});

  final String title;
  // Whether the model answered. Without an answer, the request failed or was given up.
  bool answered;
  // The category that the model named and its key, or null when it found none that fits.
  ({String pk, String name})? category;
  double? certainty;
  // The category that the user saved instead.
  String? saved;

  Map<String, Object?> toJson() => {
        "title": title,
        if (answered) "answered": true,
        if (category != null) "pk": category!.pk,
        if (category != null) "category": category!.name,
        if (certainty != null) "certainty": certainty,
        if (saved != null) "saved": saved,
      };

  static SentTitle? fromJson(Object? json) => switch (json) {
        {"title": String title} => SentTitle(
            title: title,
            answered: json["answered"] == true,
            category: switch (json) {
              {"pk": String pk, "category": String name} => (pk: pk, name: name),
              _ => null,
            },
            certainty: json["certainty"] is num ? (json["certainty"] as num).toDouble() : null,
            saved: json["saved"] is String ? json["saved"] as String : null,
          ),
        _ => null,
      };
}

// A request that went out, with everything it held.
class SentCategoryRequest {
  SentCategoryRequest({required this.at, required this.request, required this.titles});

  final DateTime at;
  final AiRequest request;
  final List<SentTitle> titles;
}

class CategoryRequestStore {
  CategoryRequestStore({SuggestionStorage? storage, DateTime Function()? now})
      : storage = storage ??
            (kIsWeb
                ? PreferencesSuggestionStorage("aiCategoryRequests")
                : FileSuggestionStorage(categoryRequestsFileName)),
        _now = now ?? DateTime.now;

  final SuggestionStorage storage;
  final DateTime Function() _now;
  // Counts the changes, so that a page can follow them.
  final ValueNotifier<int> changes = ValueNotifier(0);
  // The requests, oldest first, once they are read. Every write starts from them.
  Future<List<SentCategoryRequest>>? _read;
  // The last of the writes, or null while there is none.
  Future<void>? _writing;

  Future<List<SentCategoryRequest>> _all() => _read ??= _load();

  Future<List<SentCategoryRequest>> _load() async {
    try {
      Object? json = jsonDecode(await storage.read() ?? "");
      return _decode(json);
    } catch (_) {
      // A damaged file can't be shown, and nothing else needs it.
      return [];
    }
  }

  // Leaves out what is too old and what is over the limit.
  void _trim(List<SentCategoryRequest> requests) {
    DateTime oldest = _now().subtract(categoryRequestsKept);
    requests.removeWhere((sent) => sent.at.isBefore(oldest));
    if (requests.length > maxCategoryRequests) {
      requests.removeRange(0, requests.length - maxCategoryRequests);
    }
  }

  // Returns the requests, newest first.
  Future<List<SentCategoryRequest>> all() async {
    List<SentCategoryRequest> requests = await _all();
    _trim(requests);
    return requests.reversed.toList();
  }

  // Adds a request before it goes out, so that one without an answer is in the list too.
  Future<SentCategoryRequest> add(AiRequest request, List<String> titles) async {
    SentCategoryRequest sent = SentCategoryRequest(
      at: _now(),
      request: request,
      titles: [for (String title in titles) SentTitle(title: title)],
    );
    (await _all()).add(sent);
    await _save();
    return sent;
  }

  // Writes what changed in one of the requests.
  Future<void> update() => _save();

  Future<void> clear() async {
    (await _all()).clear();
    await _save();
  }

  // Returns the answer that exactly the question of `request`, about one title, got before, alone or in a request about
  // several titles. Null when nobody asked it.
  Future<SentTitle?> answerTo(AiRequest request) async {
    String asked = _contentOf(request, request.questions!);
    for (SentCategoryRequest sent in await all()) {
      if (sent.request.model != request.model) continue;
      // The questions about one title follow each other.
      int each = sent.request.questions!.length ~/ sent.titles.length;
      for (var (int i, SentTitle title) in sent.titles.indexed) {
        if (title.answered && _contentOf(sent.request, sent.request.questions!.skip(i * each).take(each)) == asked) {
          return title;
        }
      }
    }
    return null;
  }

  static String _contentOf(AiRequest request, Iterable<AiQuestion> questions) => jsonEncode([
        // For yes/no questions, the instructions hold what the past says.
        request.instructions,
        for (AiQuestion question in questions) [question.text, question.options, question.yes, question.no],
      ]);

  // Writes the list. A write that waits for another one takes up every change made until it starts.
  Future<void> _save() async {
    List<SentCategoryRequest> requests = await _all();
    _trim(requests);
    changes.value++;
    Future<void> write() async {
      try {
        await storage.write(jsonEncode(_encode(requests)));
      } catch (_) {
        // A list that can't be written must not keep the user from adding a transaction.
      }
    }

    Future<void> written = switch (_writing) {
      Future<void> last => last.then((_) => write()),
      null => write(),
    };
    _writing = written;
    await written;
    if (identical(_writing, written)) _writing = null;
  }

  static Map<String, Object?> _encode(List<SentCategoryRequest> requests) {
    _Texts texts = _Texts();
    List<Object?> encoded = [
      for (SentCategoryRequest sent in requests)
        {
          "at": sent.at.millisecondsSinceEpoch,
          "model": sent.request.model,
          "about": texts.indexOf(sent.request.instructions),
          "questions": _encodeQuestions(sent.request, texts),
          "titles": [for (SentTitle title in sent.titles) title.toJson()],
        },
    ];
    return {"version": 1, "texts": texts.all, "requests": encoded};
  }

  static List<Object?> _encodeQuestions(AiRequest request, _Texts texts) => [
        for (AiQuestion question in request.questions!)
          [
            question.id,
            texts.indexOf(question.text),
            if (question.options case Map<String, String> options)
              [
                for (MapEntry<String, String> option in options.entries) ...[
                  texts.indexOf(option.key),
                  texts.indexOf(option.value),
                ],
              ]
            else ...[texts.indexOf(question.yes), texts.indexOf(question.no)],
          ],
      ];

  static List<SentCategoryRequest> _decode(Object? json) {
    if (json is! Map || json["texts"] is! List || json["requests"] is! List) return [];
    List<String> texts = (json["texts"] as List).cast<String>();
    return [
      for (Object? sent in json["requests"] as List)
        if (sent case {
          "at": int at,
          "model": String model,
          "about": int about,
          "questions": List questions,
          "titles": List titles,
        })
          SentCategoryRequest(
            at: DateTime.fromMillisecondsSinceEpoch(at),
            request: AiRequest(
              purpose: AiPurpose.categorySuggestion,
              instructions: texts[about],
              model: model,
              questions: [
                for (Object? question in questions)
                  switch (question) {
                    [String id, int text, List options] => AiQuestion.choice(
                        id: id,
                        text: texts[text],
                        options: {
                          for (int i = 0; i + 1 < options.length; i += 2)
                            texts[options[i] as int]: texts[options[i + 1] as int],
                        },
                      ),
                    [String id, int text, int yes, int no] =>
                      AiQuestion(id: id, text: texts[text], yes: texts[yes], no: texts[no]),
                    _ => throw const FormatException(),
                  },
              ],
            ),
            titles: [for (Object? title in titles) SentTitle.fromJson(title) ?? (throw const FormatException())],
          ),
    ];
  }
}

// The texts of the stored requests, each once. The categories make up most of a request, and they are the same in
// nearly all of them.
class _Texts {
  final List<String> all = [];
  final Map<String, int> _index = {};

  int indexOf(String text) => _index[text] ??= (all..add(text)).length - 1;
}

// The store the app uses. Tests replace it with one on memory storage.
CategoryRequestStore categoryRequestStore = CategoryRequestStore();
