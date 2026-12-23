import 'dart:async';

import 'package:budget/main.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:flutter/material.dart';

class WatchForDayChange extends StatefulWidget {
  final Widget child;
  const WatchForDayChange({required this.child, super.key});

  @override
  _WatchForDayChangeState createState() => _WatchForDayChangeState();
}

class _WatchForDayChangeState extends State<WatchForDayChange> {
  late DateTime _currentDate;
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _currentDate = DateTime.now();
    _timer = Timer.periodic(Duration(seconds: 1), (_) => _checkDay());
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  void _checkDay() {
    if (DateTime.now().day == _currentDate.day) return;
    setState(() {
      _currentDate = DateTime.now();
    });
    appStateKey.currentState?.refreshAppState();
    homePageStateKey.currentState?.refreshState();
    transactionsListPageStateKey.currentState?.refreshState();
    budgetsListPageStateKey.currentState?.refreshState();
    settingsPageStateKey.currentState?.refreshState();
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}
