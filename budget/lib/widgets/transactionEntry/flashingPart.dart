import 'package:budget/colors.dart';
import 'package:budget/struct/listenableSelector.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart' show FlashingContainer, recentlyAddedTransactionInfo;
import 'package:flutter/material.dart';
import 'package:visibility_detector/visibility_detector.dart';

/// A part of a list's row that flashes when `flashTransaction` names it, as the row of a plain transaction does: the
/// header of a composite, or what one account paid of a purchase.
class FlashingPart extends StatelessWidget {
  const FlashingPart({required this.flashKey, required this.child, this.radius = 12, this.outset = 0, super.key});

  final String flashKey;
  final double radius;
  // How far the flash reaches past the start and the end of the child.
  final double outset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.passthrough,
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: -outset,
          right: -outset,
          top: 0,
          bottom: 0,
          child: ValueListenableBuilder(
            valueListenable: recentlyAddedTransactionInfo.select((controller) => controller.value.of(flashKey)),
            builder: (context, flash, _) {
              var (bool waits, bool starts, _) = flash ?? (false, false, 0);
              Widget flashing = FlashingContainer(
                isAnimating: starts,
                loopCount: recentlyAddedTransactionInfo.value.loopCount,
                borderRadius: BorderRadius.circular(radius),
                backgroundColor: appStateSettings["materialYou"] == true
                    ? Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.4)
                    : getColor(context, "black").withValues(
                        alpha: Theme.of(context).brightness == Brightness.light ? 0.1 : 0.2),
                child: const SizedBox.expand(),
              );
              if (!waits) return flashing;
              return VisibilityDetector(
                key: ValueKey("flash-" + flashKey),
                onVisibilityChanged: (info) {
                  if (info.visibleFraction >= 0.9) recentlyAddedTransactionInfo.value.triggerAnimation();
                },
                child: flashing,
              );
            },
          ),
        ),
        child,
      ],
    );
  }
}
