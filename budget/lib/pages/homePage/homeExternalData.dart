import 'dart:async';

import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:flutter/widgets.dart';

/// What the home sections about external accounts show: the review queue of
/// every account, and the balance checks by external account.
class HomeExternalData {
  HomeExternalData(this.queues);

  final ReviewQueues queues;

  late final Map<String, BalanceCheck> checks = {
    for (ReviewAccountQueue q in queues.queues)
      q.account.externalAccountPk: q.queue.balances.check,
  };
}

/// Gives a home section the data about external accounts, and rebuilds it when
/// the data changes. The sections share the results of the [ReviewStore] with
/// every other screen, so rebuilding a section doesn't load anything.
mixin HomeExternalDataState<T extends StatefulWidget> on State<T> {
  /// Null until the first load.
  HomeExternalData? externalData;

  late final StreamSubscription<ReviewQueues> _watch;

  void _receive(ReviewQueues? queues) {
    if (queues == null || identical(queues, externalData?.queues)) return;
    externalData = HomeExternalData(queues);
  }

  @override
  void initState() {
    super.initState();
    _receive(ReviewStore.of(database).last());
    _watch = ReviewStore.of(database).watch().listen((queues) {
      if (mounted) setState(() => _receive(queues));
    });
  }

  @override
  void dispose() {
    _watch.cancel();
    super.dispose();
  }
}
