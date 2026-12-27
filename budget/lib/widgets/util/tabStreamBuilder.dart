import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Knows whether a page covers the navigation tabs: from the moment it is pushed until it has finished closing. The app's
/// navigator reports to it. A dialog or a sheet leaves the tabs visible, so it covers nothing.
class PagesOverTabs extends NavigatorObserver {
  final ValueNotifier<bool> cover = ValueNotifier(false);
  final Set<Route<dynamic>> _pages = {};

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) _add(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (newRoute != null && _pages.contains(oldRoute)) _add(newRoute);
  }

  void _add(Route<dynamic> route) {
    if (route is! TransitionRoute || !route.opaque) return;
    _pages.add(route);
    cover.value = true;
    route.completed.whenComplete(() {
      _pages.remove(route);
      cover.value = _pages.isNotEmpty;
    });
  }
}

final PagesOverTabs pagesOverTabs = PagesOverTabs();

/// Tells the widgets of a navigation tab whether the tab is on the screen. A tab that was opened once stays built, so
/// its widgets have to ask. [shown] stays the same object, so a tab change doesn't rebuild the widgets that read it.
class NavigationTab extends InheritedWidget {
  const NavigationTab({super.key, required this.shown, required super.child});

  final ValueListenable<bool> shown;

  @override
  bool updateShouldNotify(NavigationTab oldWidget) => false;
}

/// A [StreamBuilder] that pauses its stream while its navigation tab is hidden, behind another tab or under a page, and
/// reads the newest data when the tab comes back. A database stream that is paused runs no query, so a write doesn't
/// refresh pages that nobody sees, and the page that saved closes smoothly. Outside a tab it works like a
/// [StreamBuilder].
class TabStreamBuilder<T> extends StreamBuilder<T> {
  const TabStreamBuilder({
    super.key,
    super.initialData,
    required super.stream,
    required super.builder,
  });

  @override
  State<TabStreamBuilder<T>> createState() => _TabStreamBuilderState<T>();
}

class _TabStreamBuilderState<T> extends State<TabStreamBuilder<T>> {
  StreamSubscription<T>? _subscription;
  late AsyncSnapshot<T> _snapshot = widget.initial();
  ValueListenable<bool>? _shown;

  @override
  void initState() {
    super.initState();
    _shown = context.getInheritedWidgetOfExactType<NavigationTab>()?.shown;
    _shown?.addListener(_followTab);
    _subscribe();
  }

  @override
  void didUpdateWidget(TabStreamBuilder<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.stream == widget.stream) return;
    if (_subscription != null) {
      _unsubscribe();
      _snapshot = widget.afterDisconnected(_snapshot);
    }
    _subscribe();
  }

  @override
  void dispose() {
    _shown?.removeListener(_followTab);
    _unsubscribe();
    super.dispose();
  }

  // A stream that comes while the tab is hidden isn't listened to before the tab is shown, because listening runs the
  // query once.
  void _subscribe() {
    if (widget.stream == null) return;
    _snapshot = widget.afterConnected(_snapshot);
    if (_shown?.value == false) return;
    _subscription = widget.stream!.listen(
      (T data) => setState(() => _snapshot = widget.afterData(_snapshot, data)),
      onError: (Object error, StackTrace stackTrace) => setState(
          () => _snapshot = widget.afterError(_snapshot, error, stackTrace)),
      onDone: () => setState(() => _snapshot = widget.afterDone(_snapshot)),
    );
  }

  void _unsubscribe() {
    _subscription?.cancel();
    _subscription = null;
  }

  void _followTab() {
    StreamSubscription<T>? subscription = _subscription;
    bool shown = _shown!.value;
    if (subscription == null) {
      if (shown) _subscribe();
    } else if (shown == subscription.isPaused) {
      shown ? subscription.resume() : subscription.pause();
    }
  }

  @override
  Widget build(BuildContext context) => widget.build(context, _snapshot);
}
