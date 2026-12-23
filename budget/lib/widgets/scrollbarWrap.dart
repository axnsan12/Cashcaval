import 'package:budget/colors.dart';
import 'package:budget/struct/scrollCapture.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class ScrollbarWrap extends StatelessWidget {
  const ScrollbarWrap({
    required this.child,
    this.enabled = true,
    this.scrollController,
    super.key,
  });
  final Widget child;
  final bool enabled;
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context) {
    // disable in debug mode because of scroll controller warnings
    if (kIsWeb || kDebugMode || enabled == false) {
      return child;
    }
    // The thumb turns clear during a scrolling screenshot, which would
    // otherwise show it once per captured screen.
    Widget scrollbar = ValueListenableBuilder<bool>(
      valueListenable: scrollCaptureActive,
      builder: (context, capturing, child) => RawScrollbar(
        controller: scrollController,
        thumbColor: capturing
            ? Colors.transparent
            : dynamicPastel(
                context,
                Theme.of(context).colorScheme.onSecondaryContainer
                    .withOpacity(0.3),
                amountDark: 0.3,
              ),
        radius: Radius.circular(20),
        thickness: 3,
        child: child!,
      ),
      child: child,
    );
    // Built once above, so a new inset of the keyboard's animation doesn't
    // rebuild the scrollbar.
    return Builder(
      builder: (context) => MediaQuery.removePadding(
        context: context,
        removeLeft: true,
        removeRight: true,
        child: scrollbar,
      ),
    );
  }
}
