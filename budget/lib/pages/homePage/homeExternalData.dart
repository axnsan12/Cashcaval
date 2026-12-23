import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:flutter/widgets.dart';

/// What the home sections about external accounts show: the review queue of
/// every account, and the balance checks by external account.
class HomeExternalData {
  const HomeExternalData({required this.queues, required this.checks});

  final ReviewQueues queues;

  /// Null while rows wait for review and no section on the home page needs the
  /// checks.
  final Map<String, BalanceCheck>? checks;
}

/// Gives a home section the data about external accounts, and rebuilds it when
/// the data changes.
///
/// Loading the queues reads every external transaction, so the sections share
/// one watch. The first section starts it, and the last one to go stops it.
/// Rebuilding a section doesn't load anything.
mixin HomeExternalDataState<T extends StatefulWidget> on State<T> {
  /// Whether the section needs the balance checks also while rows wait for
  /// review.
  bool get needsBalanceChecks;

  /// Null until the first load.
  HomeExternalData? externalData;

  void _receive(HomeExternalData data) {
    if (mounted) setState(() => externalData = data);
  }

  @override
  void initState() {
    super.initState();
    externalData = _SharedHomeExternalData.join(this);
  }

  @override
  void dispose() {
    _SharedHomeExternalData.leave(this);
    super.dispose();
  }
}

class _SharedHomeExternalData {
  static _SharedHomeExternalData? _current;

  final Set<HomeExternalDataState> _sections = {};
  HomeExternalData? _latest;

  late final ExternalReviewWatch<HomeExternalData> _watch = ExternalReviewWatch(
    load: _load,
    onData: (data) {
      _latest = data;
      for (HomeExternalDataState section in [..._sections]) {
        section._receive(data);
      }
    },
    alsoWatch: [
      database.externalSources,
      database.externalBalances,
      database.externalBalanceOffsets,
      database.wallets,
    ],
  );

  /// Adds a section, and returns the data when what is loaded already suits it.
  static HomeExternalData? join(HomeExternalDataState section) {
    _SharedHomeExternalData? running = _current;
    if (running == null) {
      _SharedHomeExternalData started = _current = _SharedHomeExternalData();
      started._sections.add(section);
      started._watch.start();
      return null;
    }
    running._sections.add(section);
    HomeExternalData? latest = running._latest;
    // The first load serves every section that joins while it runs, because it
    // looks for sections that need the checks only after it has read the queues.
    if (latest != null && latest.checks == null && section.needsBalanceChecks) {
      running._watch.reload();
      return null;
    }
    return latest;
  }

  static void leave(HomeExternalDataState section) {
    _SharedHomeExternalData? running = _current;
    if (running == null) return;
    running._sections.remove(section);
    if (running._sections.isNotEmpty) return;
    running._watch.dispose();
    _current = null;
  }

  Future<HomeExternalData> _load() async {
    ReviewQueues queues = await loadReviewQueues(database);
    Map<String, BalanceCheck>? checks;
    if (queues.badgeCount == 0 || _sections.any((s) => s.needsBalanceChecks)) {
      checks = {
        for (ReviewAccountQueue q in queues.queues)
          q.account.externalAccountPk: (await loadBalanceCheck(
            database,
            q.account,
            linkState: q.queue.state,
          )).check,
      };
    }
    return HomeExternalData(queues: queues, checks: checks);
  }
}
