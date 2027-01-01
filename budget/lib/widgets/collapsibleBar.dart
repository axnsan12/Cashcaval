import 'package:budget/colors.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/openBottomSheet.dart' show getHorizontalPaddingConstrained;
import 'package:budget/widgets/tappable.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// A bar across the page that opens and collapses the part below it with a tap. [child] is what it says, before an arrow
/// at its end.
class CollapsibleBar extends StatelessWidget {
  const CollapsibleBar({
    required this.collapsed,
    required this.onTap,
    required this.child,
    this.useHorizontalPaddingConstrained = true,
    super.key,
  });

  final bool collapsed;
  final VoidCallback onTap;
  final Widget child;
  final bool useHorizontalPaddingConstrained;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    return Semantics(
      expanded: !collapsed,
      onTapHint: collapsed ? "expand".tr() : "collapse".tr(),
      child: Tappable(
        onTap: onTap,
        color: appStateSettings["materialYou"]
            ? dynamicPastel(context, colors.secondaryContainer, amountDark: 0.5, amountLight: 0)
            : getColor(context, "canvasContainer"),
        child: Padding(
          padding: EdgeInsetsDirectional.symmetric(
            horizontal: getHorizontalPaddingConstrained(context, enabled: useHorizontalPaddingConstrained),
          ),
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: 16),
            child: Row(
              children: [
                Expanded(child: child),
                Padding(
                  padding: const EdgeInsetsDirectional.only(top: 2, bottom: 2, start: 8, end: 2),
                  child: Tappable(
                    onTap: onTap,
                    color: colors.secondary.withOpacity(Theme.of(context).brightness == Brightness.dark ? 0.1 : 0.2),
                    borderRadius: 5,
                    child: Padding(
                      padding: const EdgeInsetsDirectional.symmetric(horizontal: 10),
                      child: AnimatedRotation(
                        turns: collapsed ? 0 : 0.5,
                        duration: const Duration(milliseconds: 425),
                        curve: Curves.fastOutSlowIn,
                        child: Icon(
                          appStateSettings["outlinedIcons"]
                              ? Icons.arrow_drop_down_outlined
                              : Icons.arrow_drop_down_rounded,
                          size: 30,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
