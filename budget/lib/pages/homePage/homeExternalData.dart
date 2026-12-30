import 'dart:async';

import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceDue.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:flutter/widgets.dart';

/// What the home sections about external accounts show: the review queue of
/// every account, and the balance checks and their due days by external account.
class HomeExternalData {
  HomeExternalData(this.queues, List<BalanceDue> dues)
      : dues = {for (BalanceDue due in dues) due.accountPk: due};

  final ReviewQueues queues;
  final Map<String, BalanceDue> dues;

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

  late ReviewQueues? _queues = ReviewStore.of(database).last();
  late List<BalanceDue>? _dues = lastBalanceDues(database);
  late final StreamSubscription<ReviewQueues> _watch;
  late final StreamSubscription<List<BalanceDue>> _watchDues;

  void _receive({ReviewQueues? queues, List<BalanceDue>? dues}) {
    if (identical(queues ?? _queues, _queues) && identical(dues ?? _dues, _dues)) return;
    setState(() {
      _queues = queues ?? _queues;
      _dues = dues ?? _dues;
      _combine();
    });
  }

  void _combine() {
    if (_queues != null && _dues != null) externalData = HomeExternalData(_queues!, _dues!);
  }

  @override
  void initState() {
    super.initState();
    _combine();
    _watch = ReviewStore.of(database).watch().listen((queues) {
      if (mounted) _receive(queues: queues);
    });
    _watchDues = watchBalanceDues(database).listen((dues) {
      if (mounted) _receive(dues: dues);
    });
  }

  @override
  void dispose() {
    _watch.cancel();
    _watchDues.cancel();
    super.dispose();
  }
}
