import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/external/backgroundReads.dart';
import 'package:budget/struct/external/reconcile.dart' show BalanceCheckData, BalanceRowInput;
import 'package:budget/struct/external/recordedReads.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/statementFiles.dart' show lastStatementExtension;
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show kIsWeb, listEquals, visibleForTesting;

// The review queues and balance checks that every screen about external accounts shares
// (docs/features/external-accounts.md §7.10). Each account has one result. It is worked out once after a change, and
// only when the change touches the account. A screen that opens shows the last result at once.

// One account's queue with what its cards show besides it.
class ReviewAccountQueue {
  ReviewAccountQueue({
    required this.account,
    required this.queue,
    this.statementExtension,
    this.otherStatementExtensions = const {},
    this.kindHints = const {},
    this.sources = const [],
    this.imports = const [],
  });

  final ExternalAccount account;
  final ReviewQueue queue;
  // The account's sources and applied imports, which its page shows beside the queue.
  final List<ExternalSource> sources;
  final List<ExternalImport> imports;
  // The file type of the account's statements, for the statement badge.
  final String? statementExtension;
  // The same for the other accounts of its suggested transfers, by account.
  final Map<String, String?> otherStatementExtensions;
  // The kind hint of each refund suggestion's primary source row, by external transaction.
  final Map<String, String?> kindHints;

  // The file type of the statements of a transfer's other account. Null for a card without one.
  String? otherStatementExtensionOf(SuggestionCard card) =>
      otherStatementExtensions[card.otherExternal?.externalAccountFk];
}

// The queues of one account, or of every account, and every external account by key.
class ReviewQueues {
  ReviewQueues({required this.queues, required this.accounts});

  final List<ReviewAccountQueue> queues;
  final Map<String, ExternalAccount> accounts;

  // The cards of Suggested, each with the account whose queue it comes from, newest first. A transfer stands in the queues
  // of both its accounts. Of those two cards, this has the one of the account that the money left.
  late final List<(ReviewAccountQueue, SuggestionCard)> suggested = () {
    Map<String, (ReviewAccountQueue, SuggestionCard)> cards = {};
    for (ReviewAccountQueue q in queues) {
      for (SuggestionCard card in q.queue.suggested) {
        if (card.row.amount < 0 || !cards.containsKey(card.id)) cards[card.id] = (q, card);
      }
    }
    return cards.values.toList()..sort((a, b) => b.$2.row.x.eventDate.compareTo(a.$2.row.x.eventDate));
  }();

  // A transfer between two of the accounts counts once.
  int countOf(ReviewSegment segment) => segment == ReviewSegment.suggested
      ? suggested.length
      : queues.fold(0, (n, q) => n + q.queue.countOf(segment));
  int get badgeCount =>
      ReviewSegment.values.fold(0, (n, s) => s == ReviewSegment.matched ? n : n + countOf(s));
}

// Loads the queues of `accountPk`, or of every account. With `beforeSlate`, the queue of the stretch before
// that clean slate, and none once it is gone. Screens read them from the ReviewStore instead.
Future<ReviewQueues> loadReviewQueues(
  FinanceDatabase db, {
  String? accountPk,
  String? beforeSlate,
}) async {
  List<ExternalAccount> all = await db.externalAccountsDao.getAccounts();
  return ReviewQueues(
    queues: [
      for (ExternalAccount account in all)
        if (accountPk == null || account.externalAccountPk == accountPk)
          ?await _loadAccountQueue(db, account, beforeSlate),
    ],
    accounts: {for (ExternalAccount a in all) a.externalAccountPk: a},
  );
}

Future<ReviewAccountQueue?> _loadAccountQueue(
    FinanceDatabase db, ExternalAccount account, String? beforeSlate) async {
  ReviewQueue? queue = beforeSlate == null
      ? await loadReviewQueue(db, account)
      : await loadStretchQueue(db, account, beforeSlate);
  if (queue == null) return null;
  Map<String, String> refundRows = {
    for (SuggestionCard card in queue.suggested)
      if (card.kind == ExternalMatchKind.refundSuggested) card.row.pk: card.row.x.primaryRowFk,
  };
  Map<String, String?> hints = {
    if (refundRows.isNotEmpty)
      for (ExternalSourceRow row in await (db.select(db.externalSourceRows)
            ..where((r) => r.externalSourceRowPk.isIn(refundRows.values)))
          .get())
        row.externalSourceRowPk: row.kindHint,
  };
  Set<String> others = {
    for (SuggestionCard card in queue.suggested) ?card.otherExternal?.externalAccountFk,
  };
  return ReviewAccountQueue(
    account: account,
    queue: queue,
    statementExtension: await lastStatementExtension(db, account.externalAccountPk),
    otherStatementExtensions: {
      for (String other in others) other: await lastStatementExtension(db, other),
    },
    sources: await db.externalAccountsDao.getSources(account.externalAccountPk),
    imports: await db.externalAccountsDao.getAccountImports(account.externalAccountPk),
    kindHints: {
      for (MapEntry<String, String> refund in refundRows.entries) refund.key: hints[refund.value],
    },
  );
}

// Returns the key of the clean slate whose stretch the account's page tells of, or null when the account has none with a
// balance, or when the user ignores what lies before it. Nothing then works that stretch out ahead of time.
String? stretchSlateOf(ReviewAccountQueue q) {
  BalanceRowInput? slate = q.queue.balances.input.slate;
  return slate == null || slate.startOnly || slate.ignoresBefore ? null : slate.key;
}

// What a screen shows: every account, one of them, or the one that is linked to a Cashcaval account. With a clean
// slate, the stretch before it.
typedef _Scope = ({String? accountPk, String? walletPk, String? beforeSlate});

// One result: the queue of an account, or of the stretch before one of its clean slates.
typedef _Key = ({String accountPk, String? beforeSlate});

List<_Key> _keysOf(_Scope scope, List<ExternalAccount> accounts) {
  Iterable<ExternalAccount> shown = accounts;
  if (scope.accountPk != null) {
    shown = accounts.where((a) => a.externalAccountPk == scope.accountPk);
  } else if (scope.walletPk != null) {
    // A sync can bring two accounts for one Cashcaval account. The one created first wins.
    shown = (accounts.where((a) => a.walletFk == scope.walletPk).toList()
          ..sort((a, b) {
            int byDate = a.dateCreated.compareTo(b.dateCreated);
            return byDate != 0 ? byDate : a.externalAccountPk.compareTo(b.externalAccountPk);
          }))
        .take(1);
  }
  return [for (ExternalAccount a in shown) (accountPk: a.externalAccountPk, beforeSlate: scope.beforeSlate)];
}

// How a job finds out whether a result still holds: by making its queries again, or only those that read `tables`.
class _Check {
  const _Check(this.reads, this.tables);
  final RecordedReads reads;
  final Set<String>? tables;
}

// A question for the queues as they are now, or as they were at most `oldest` ago if nothing changed since.
class _Question {
  _Question(this.scope, this.oldest);
  final _Scope scope;
  final Duration oldest;
  final Completer<ReviewQueues> answer = Completer();
}

// What to find out for the screens that watch and for those that asked, at one moment.
class _Job {
  _Job({
    required this.time,
    required this.rates,
    required this.watched,
    required this.asked,
    required this.updates,
  });
  final DateTime time;
  final DatedRates rates;
  final Set<_Scope> watched;
  final List<_Question> asked;
  // The subscription that told of changes when the job began.
  final StreamSubscription<Set<TableUpdate>>? updates;
  final Map<_Key, _Check> checks = {};

  late final Set<_Scope> scopes = {...watched, for (_Question q in asked) q.scope};
}

// What a job found: every account, the results that it worked out anew, and those that still hold.
class _Answer {
  _Answer(this.accounts);
  final List<ExternalAccount> accounts;
  final Map<_Key, (ReviewAccountQueue?, RecordedReads)> computed = {};
  final Set<_Key> unchanged = {};
}

// Returns the work of a job. It works out the results without a check, and those whose check fails.
Future<_Answer> Function(ReadSession session) _answerTo(Set<_Scope> scopes, Map<_Key, _Check> checks) =>
    (session) async {
      _Answer answer = _Answer(await session.db.externalAccountsDao.getAccounts());
      Map<String, ExternalAccount> byPk = {for (ExternalAccount a in answer.accounts) a.externalAccountPk: a};
      for (_Key key in {for (_Scope scope in scopes) ..._keysOf(scope, answer.accounts)}) {
        _Check? check = checks[key];
        if (check != null && await session.unchanged(check.reads, tables: check.tables)) {
          answer.unchanged.add(key);
          continue;
        }
        answer.computed[key] = await session.record(() async {
          // The account's row is among what the result depends on.
          ExternalAccount account =
              await session.db.externalAccountsDao.getAccount(key.accountPk) ?? byPk[key.accountPk]!;
          ReviewAccountQueue? loaded = await _loadAccountQueue(session.db, account, key.beforeSlate);
          // The first read of the check works it out, which would otherwise happen while a screen builds.
          loaded?.queue.balances.check;
          return loaded;
        });
      }
      return answer;
    };

class _Kept {
  _Kept(this.queue, this.reads, this.time, this.rates);
  // Null once the clean slate of the stretch is gone.
  final ReviewAccountQueue? queue;
  final RecordedReads reads;
  final DateTime time;
  final DatedRates rates;
  // Whether every change since then was looked at. Nothing tells of a change while no screen shows the result.
  bool current = false;

  // Whether amounts are converted with the exchange rates.
  late final bool usesRates =
      queue?.queue.state.transactions.values.any((x) => x.originalAmount != null) ?? false;
}

class _Listener {
  _Listener(this.scope, this.stream);
  final _Scope scope;
  final MultiStreamController<ReviewQueues> stream;
  ReviewQueues? shown;
}

class ReviewStore {
  ReviewStore._(this._db);

  static final Expando<ReviewStore> _stores = Expando();
  static ReviewStore of(FinanceDatabase db) => _stores[db] ??= ReviewStore._(db);

  // The time of day counts too: a transaction of tomorrow joins the balance, and recent rows stop being recent. A
  // screen that opens later than `_freshToOpen` after the last result asks for another one. A change that doesn't
  // touch an account works it out again only when its result is older than `_freshToKeep`.
  static const Duration _freshToOpen = Duration(minutes: 1);
  static const Duration _freshToKeep = Duration(hours: 1);

  // How long the web app waits before it checks a result that a page already shows. The page opens meanwhile.
  static const Duration _openingTime = Duration(milliseconds: 400);

  final FinanceDatabase _db;
  final Map<_Key, _Kept> _kept = {};
  final Map<_Scope, ReviewQueues> _assembled = {};
  final Set<_Listener> _listeners = {};
  final List<_Question> _waiting = [];
  final Set<String> _changedTables = {};
  // Null until the first job.
  List<ExternalAccount>? _accounts;
  StreamSubscription<Set<TableUpdate>>? _updates;
  bool _working = false;

  // How often the result of each account was worked out.
  @visibleForTesting
  final Map<String, int> computed = {};

  // Emits the queues of `accountPk`, of the account linked to `walletPk`, or of every account: the last ones at once,
  // and new ones after each change that touches them. With `beforeSlate`, the queue of the stretch before that clean
  // slate, and no queue once the clean slate is gone.
  Stream<ReviewQueues> watch({String? accountPk, String? walletPk, String? beforeSlate}) =>
      Stream.multi((stream) => _join(
          _Listener((accountPk: accountPk, walletPk: walletPk, beforeSlate: beforeSlate), stream)));

  // Returns the last queues without looking for changes, or null when there are none. It lets a page show them in its
  // first frame.
  ReviewQueues? last({String? accountPk, String? walletPk, String? beforeSlate}) =>
      _lastOf((accountPk: accountPk, walletPk: walletPk, beforeSlate: beforeSlate));

  // Returns the queues as the database has them now.
  Future<ReviewQueues> load({String? accountPk, String? walletPk, String? beforeSlate}) =>
      _ask((accountPk: accountPk, walletPk: walletPk, beforeSlate: beforeSlate), _freshToOpen);

  Future<ReviewQueues> _ask(_Scope scope, Duration oldest) {
    _Question question = _Question(scope, oldest);
    _waiting.add(question);
    _work();
    return question.answer.future;
  }

  // Brings the queues of every account up to date, with what lies before its clean slate, so that the next screen opens
  // with them. The web app leaves it to the screens, because it has only one thread.
  Future<void> keepReady() async {
    if (!await canReadInBackground(_db)) return;
    ReviewQueues all = await _ask((accountPk: null, walletPk: null, beforeSlate: null), _freshToKeep);
    await Future.wait([
      for (ReviewAccountQueue q in all.queues)
        if (stretchSlateOf(q) case String slate)
          _ask((accountPk: q.account.externalAccountPk, walletPk: null, beforeSlate: slate), _freshToKeep),
    ]);
  }

  // Returns the last result of an account when all that its page shows is known: the queue, and that of the stretch
  // before its clean slate.
  ReviewAccountQueue? lastForPage(String accountPk) {
    ReviewAccountQueue? own = last(accountPk: accountPk)?.queues.firstOrNull;
    if (own == null) return null;
    String? slate = stretchSlateOf(own);
    return slate == null || last(accountPk: accountPk, beforeSlate: slate) != null ? own : null;
  }

  // Loads what `lastForPage` returns, and returns it. Null when the account is gone.
  Future<ReviewAccountQueue?> loadForPage(String accountPk) async {
    ReviewAccountQueue? own = (last(accountPk: accountPk) ?? await load(accountPk: accountPk)).queues.firstOrNull;
    String? slate = own == null ? null : stretchSlateOf(own);
    if (slate != null && last(accountPk: accountPk, beforeSlate: slate) == null) {
      await load(accountPk: accountPk, beforeSlate: slate);
    }
    return own;
  }

  void _join(_Listener listener) {
    ReviewQueues? last = _lastOf(listener.scope);
    DateTime oldest = DateTime.now().subtract(_freshToOpen);
    for (_Key key in _keysOf(listener.scope, _accounts ?? const [])) {
      if (_kept[key] case _Kept kept when kept.time.isBefore(oldest)) kept.current = false;
    }
    _listeners.add(listener);
    listener.stream.onCancel = () => _leave(listener);
    _updates ??= _db.tableUpdates(TableUpdateQuery.onAllTables(_tables)).listen(_onTables);
    if (last != null) _emit(listener, last);
    if (kIsWeb && last != null) {
      Timer(_openingTime, _work);
    } else {
      _work();
    }
  }

  void _leave(_Listener listener) {
    _listeners.remove(listener);
    if (_listeners.isNotEmpty) return;
    _updates?.cancel();
    _updates = null;
    _doubtAll();
  }

  void _doubtAll() {
    for (_Kept kept in _kept.values) {
      kept.current = false;
    }
  }

  // Every table that a queue or a balance check reads.
  List<TableInfo> get _tables => [
        _db.externalAccounts,
        _db.externalSources,
        _db.externalImports,
        _db.externalSourceRows,
        _db.externalTransactions,
        _db.externalMatches,
        _db.externalMatchDecisions,
        _db.externalBalances,
        _db.externalBalanceOffsets,
        _db.transactions,
        _db.compositeTransactions,
        _db.wallets,
        _db.categories,
        _db.deleteLogs,
      ];

  void _onTables(Set<TableUpdate> updates) {
    _changedTables.addAll(updates.map((u) => u.table));
    Set<_Key> watched = _watchedKeys;
    _kept.forEach((key, kept) {
      if (!watched.contains(key)) kept.current = false;
    });
    _work();
  }

  Set<_Key> get _watchedKeys =>
      {for (_Listener l in _listeners) ..._keysOf(l.scope, _accounts ?? const [])};

  ReviewQueues? _lastOf(_Scope scope) {
    List<ExternalAccount>? accounts = _accounts;
    if (accounts == null) return null;
    List<_Key> keys = _keysOf(scope, accounts);
    if (!keys.every(_kept.containsKey)) return null;
    return _assembled[scope] ??= ReviewQueues(
      queues: [for (_Key key in keys) ?_kept[key]!.queue],
      accounts: {for (ExternalAccount a in accounts) a.externalAccountPk: a},
    );
  }

  void _emit(_Listener listener, ReviewQueues queues) {
    if (identical(listener.shown, queues)) return;
    listener.shown = queues;
    listener.stream.add(queues);
  }

  // Whether the exchange rates that a result was converted with are still in use.
  bool _ratesHold(_Kept kept) => !kept.usesRates || identical(kept.rates, currentDatedRates);

  // Runs jobs until nothing is left to find out. A change that arrives during one is looked at in the next. Looks for
  // the next job and leaves without a pause between them, so that no change gets lost there.
  Future<void> _work() async {
    if (_working) return;
    _working = true;
    try {
      for (_Job? job = _nextJob(); job != null;) {
        bool failed = !await _run(job);
        // After an error, only a new change or question tries again.
        job = failed && _waiting.isEmpty && _changedTables.isEmpty ? null : _nextJob();
      }
    } finally {
      _working = false;
    }
  }

  // Returns what has to be found out now, or null when every result that is shown holds.
  _Job? _nextJob() {
    _Job job = _Job(
      time: DateTime.now(),
      rates: currentDatedRates,
      watched: {for (_Listener l in _listeners) l.scope},
      asked: [..._waiting],
      updates: _updates,
    );
    Set<String> tables = {..._changedTables};
    _waiting.clear();
    _changedTables.clear();
    if (job.scopes.isEmpty) return null;

    List<ExternalAccount> accounts = _accounts ?? const [];
    bool needed = _accounts == null ||
        job.asked.isNotEmpty ||
        tables.contains(_db.externalAccounts.actualTableName);
    // How old the result of each question may be.
    Map<_Key, Duration> asked = {};
    for (_Question q in job.asked) {
      for (_Key key in _keysOf(q.scope, accounts)) {
        asked.update(key, (oldest) => q.oldest < oldest ? q.oldest : oldest, ifAbsent: () => q.oldest);
      }
    }
    Set<_Key> watched = _watchedKeys;
    for (_Key key in {...watched, ...asked.keys}) {
      _Kept? kept = _kept[key];
      if (kept == null || !_ratesHold(kept)) {
        needed = true;
        continue;
      }
      // A change may have been missed, or a question is about what the database has now.
      bool whole = !kept.current || asked.containsKey(key);
      if (!whole && !kept.reads.any((query) => query.reads(tables))) {
        job.checks[key] = const _Check([], null);
        continue;
      }
      needed = true;
      Duration oldest = watched.contains(key) && !kept.current ? _freshToOpen : asked[key] ?? _freshToKeep;
      if (job.time.difference(kept.time).abs() <= oldest && job.time.day == kept.time.day) {
        job.checks[key] = _Check(kept.reads, whole ? null : tables);
      }
    }
    return needed ? job : null;
  }

  // Returns whether the job came to an end without an error.
  Future<bool> _run(_Job job) async {
    try {
      _take(await runReads(_db, _answerTo(job.scopes, job.checks)), job);
      for (_Question q in job.asked) {
        q.answer.complete(_lastOf(q.scope)!);
      }
      return true;
    } catch (error, trace) {
      print("Review queue failed to load: " + errorForLog(error));
      // The changes that the job was about are still to be looked at.
      _doubtAll();
      for (_Question q in job.asked) {
        if (!q.answer.isCompleted) q.answer.completeError(error, trace);
      }
      return false;
    }
  }

  void _take(_Answer answer, _Job job) {
    if (!listEquals(_accounts, answer.accounts)) {
      _accounts = answer.accounts;
      _assembled.clear();
      Set<String> left = {for (ExternalAccount a in answer.accounts) a.externalAccountPk};
      _kept.removeWhere((key, _) => !left.contains(key.accountPk));
    }
    answer.computed.forEach((key, result) {
      _kept[key] = _Kept(result.$1, result.$2, job.time, job.rates);
      computed.update(key.accountPk, (n) => n + 1, ifAbsent: () => 1);
    });
    if (answer.computed.isNotEmpty) {
      _assembled.removeWhere(
          (scope, _) => _keysOf(scope, answer.accounts).any(answer.computed.containsKey));
    }
    // Changes to the other results went unnoticed during the job, or will from now on.
    Set<_Key> followed = _updates == null || !identical(_updates, job.updates)
        ? const {}
        : {for (_Scope scope in job.watched) ..._keysOf(scope, answer.accounts)}.intersection(_watchedKeys);
    for (_Key key in [...answer.computed.keys, ...answer.unchanged]) {
      _kept[key]?.current = followed.contains(key);
    }
    for (_Listener listener in [..._listeners]) {
      if (_lastOf(listener.scope) case ReviewQueues queues) _emit(listener, queues);
    }
  }
}

// Emits the account's balance check, again whenever something that it reads changes, and null once the account is
// unlinked. A new listener gets the last check at once.
Stream<BalanceCheckData?> watchBalanceCheck(FinanceDatabase db, String accountPk) => ReviewStore.of(db)
    .watch(accountPk: accountPk)
    .map((queues) => queues.queues.firstOrNull?.queue.balances)
    .distinct(identical);

// Returns the last check of an account, or null. It lets a page show the check in its first frame.
BalanceCheckData? lastBalanceCheck(FinanceDatabase db, String accountPk) =>
    ReviewStore.of(db).last(accountPk: accountPk)?.queues.firstOrNull?.queue.balances;
