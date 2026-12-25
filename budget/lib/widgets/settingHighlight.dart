import 'dart:async';

import 'package:flutter/material.dart';

/// Marks one setting of the page in [child]: scrolls to the row titled [title]
/// and tints it for a moment. The page's rows find the scope through
/// [SettingHighlightTarget].
class SettingHighlightScope extends StatefulWidget {
  const SettingHighlightScope({
    required this.title,
    required this.child,
    super.key,
  });

  final String title;
  final Widget child;

  @override
  State<SettingHighlightScope> createState() => _SettingHighlightScopeState();
}

class _SettingHighlightScopeState extends State<SettingHighlightScope> {
  Animation<double>? transition;
  bool rowFound = false;
  // The user's own scrolling wins over the scope's.
  bool touched = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => findRow());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    transition = ModalRoute.of(context)?.animation;
  }

  bool isTarget(String title) =>
      title.toLowerCase() == widget.title.toLowerCase();

  /// Completes when the page has finished opening.
  Future<void> pageOpened() {
    Animation<double>? animation = transition;
    if (animation == null || !animation.isAnimating) return Future.value();
    Completer<void> opened = Completer();
    void listener(AnimationStatus status) {
      if (status.isAnimating) return;
      animation.removeStatusListener(listener);
      opened.complete();
    }

    animation.addStatusListener(listener);
    return opened.future;
  }

  /// Returns the page's outermost vertical scrollable.
  ScrollableState? pageScrollable() {
    ScrollableState? found;
    void visit(Element element) {
      if (found != null) return;
      if (element is StatefulElement && element.state is ScrollableState) {
        ScrollableState state = element.state as ScrollableState;
        if (state.position.axis == Axis.vertical) {
          found = state;
          return;
        }
      }
      element.visitChildren(visit);
    }

    context.visitChildElements(visit);
    return found;
  }

  /// Scrolls down until the row is built. A lazy list builds only the rows near
  /// the screen. Goes back to the top when the page doesn't have the row.
  Future<void> findRow() async {
    await pageOpened();
    while (mounted && !rowFound && !touched) {
      ScrollPosition? position = pageScrollable()?.position;
      if (position == null || !position.hasContentDimensions) return;
      bool atEnd = position.pixels >= position.maxScrollExtent;
      double next = atEnd
          ? 0
          : (position.pixels + position.viewportDimension * 0.7)
              .clamp(0.0, position.maxScrollExtent);
      if (next == position.pixels) return;
      await position.animateTo(
        next,
        duration: const Duration(milliseconds: 200),
        curve: Curves.linear,
      );
      if (atEnd) return;
    }
  }

  Future<void> showRow(_HighlightedSettingState row) async {
    if (rowFound) return;
    rowFound = true;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !row.mounted) return;
    bringIntoView(row.context, duration: Duration.zero);
    await pageOpened();
    if (!mounted || !row.mounted) return;
    // Content above the row can load while the page opens and just after, and
    // moves the row.
    row.controller.addListener(
      () => bringIntoView(
        row.context,
        duration: const Duration(milliseconds: 300),
      ),
    );
    row.controller.forward(from: 0);
  }

  /// Scrolls to [row], unless it already shows well inside the page.
  void bringIntoView(BuildContext row, {required Duration duration}) {
    if (touched) return;
    ScrollableState? page = pageScrollable();
    if (page == null || page.position.isScrollingNotifier.value) return;
    RenderObject? box = row.findRenderObject();
    RenderObject? view = page.context.findRenderObject();
    if (box is! RenderBox || view is! RenderBox) return;
    if (!box.hasSize || !view.hasSize) return;
    double top = box.localToGlobal(Offset.zero, ancestor: view).dy;
    if (top >= view.size.height * 0.15 &&
        top + box.size.height <= view.size.height * 0.85) {
      return;
    }
    Scrollable.ensureVisible(
      row,
      alignment: 0.35,
      duration: duration,
      curve: Curves.easeInOutCubicEmphasized,
    );
  }

  @override
  Widget build(BuildContext context) {
    return _SettingHighlight(
      scope: this,
      child: Listener(
        onPointerDown: (_) => touched = true,
        // The mouse wheel.
        onPointerSignal: (_) => touched = true,
        child: widget.child,
      ),
    );
  }
}

class _SettingHighlight extends InheritedWidget {
  const _SettingHighlight({required this.scope, required super.child});
  final _SettingHighlightScopeState scope;

  @override
  bool updateShouldNotify(_SettingHighlight oldWidget) => false;
}

/// Wraps the row of a setting, so that the settings search can open the row's
/// page and mark it. Shows only [child] on a page that opens in any other way.
class SettingHighlightTarget extends StatelessWidget {
  const SettingHighlightTarget({
    required this.title,
    required this.child,
    super.key,
  });

  /// The title that the row shows. It is the row's only name on its page.
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    _SettingHighlightScopeState? scope =
        context.getInheritedWidgetOfExactType<_SettingHighlight>()?.scope;
    if (scope == null || !scope.isTarget(title)) return child;
    return _HighlightedSetting(scope: scope, child: child);
  }
}

class _HighlightedSetting extends StatefulWidget {
  const _HighlightedSetting({required this.scope, required this.child});
  final _SettingHighlightScopeState scope;
  final Widget child;

  @override
  State<_HighlightedSetting> createState() => _HighlightedSettingState();
}

class _HighlightedSettingState extends State<_HighlightedSetting>
    with SingleTickerProviderStateMixin {
  late final AnimationController controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2200),
  );
  late final Animation<double> tint = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 0, end: 1), weight: 10),
    TweenSequenceItem(tween: ConstantTween(1), weight: 60),
    TweenSequenceItem(tween: Tween(begin: 1, end: 0), weight: 30),
  ]).animate(controller);

  @override
  void initState() {
    super.initState();
    widget.scope.showRow(this);
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Color color = Theme.of(context).colorScheme.primary;
    return AnimatedBuilder(
      animation: tint,
      // Paints over the row, because rows on a card have an opaque background.
      builder: (context, child) => DecoratedBox(
        key: const ValueKey("setting-highlight"),
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.2 * tint.value),
          borderRadius: BorderRadius.circular(15),
        ),
        child: child,
      ),
      child: widget.child,
    );
  }
}
