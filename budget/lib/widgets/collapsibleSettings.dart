import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/defaultPreferences.dart' show AppAnimations;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/util/longColumn.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

const Duration collapseDuration = Duration(milliseconds: 425);

// How long a part of a page takes to open or close: no time when the phone or the app has its animations off.
Duration collapseDurationOf(BuildContext context) => MediaQuery.disableAnimationsOf(context) ||
        appStateSettings["batterySaver"] == true ||
        appStateSettings["appAnimations"] == AppAnimations.disabled.index
    ? Duration.zero
    : collapseDuration;

// A row that opens and closes what is below it. The arrow turns when it does. A screen reader says whether it is open,
// and what a tap does.
class CollapsibleHeader extends StatelessWidget {
  const CollapsibleHeader({
    required this.title,
    required this.open,
    required this.onTap,
    this.description,
    super.key,
  });

  final String title;
  final String? description;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => MergeSemantics(
        child: Semantics(
          button: true,
          expanded: open,
          onTapHint: open ? "collapse".tr() : "expand".tr(),
          child: SettingsContainer(
            title: title,
            description: description,
            onTap: onTap,
            afterWidget: AnimatedRotation(
              turns: open ? 0.5 : 0,
              duration: collapseDurationOf(context),
              curve: Curves.fastOutSlowIn,
              child: Icon(
                appStateSettings["outlinedIcons"] ? Icons.expand_more_outlined : Icons.expand_more_rounded,
                size: 30,
                color: Theme.of(context).colorScheme.secondary,
              ),
            ),
          ),
        ),
      );
}

// A box with a row for each of `count` things, which starts closed under a header. `build` makes the rows, and is only
// called while the box is open. An empty list shows nothing, and a single row stands without a header, which would take
// as much room as the row.
class CollapsibleSettingsBox extends StatefulWidget {
  const CollapsibleSettingsBox({
    required this.title,
    required this.count,
    required this.rows,
    this.description,
    super.key,
  });

  final String title;
  final String? description;
  final int count;
  final List<Widget> Function() rows;

  @override
  State<CollapsibleSettingsBox> createState() => _CollapsibleSettingsBoxState();
}

class _CollapsibleSettingsBoxState extends State<CollapsibleSettingsBox> with SingleTickerProviderStateMixin {
  bool open = false;
  late final AnimationController controller = AnimationController(vsync: this)
    ..addStatusListener((status) {
      // The rows go once they are out of sight, and their streams with them.
      if (status.isDismissed) setState(() {});
    });
  late final Animation<double> size = CurvedAnimation(parent: controller, curve: Curves.fastOutSlowIn);

  void toggle() {
    controller.duration = collapseDurationOf(context);
    setState(() => open = !open);
    open ? controller.forward() : controller.reverse();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.count == 0) return const SizedBox.shrink();
    BorderRadiusGeometry radius = BorderRadiusDirectional.circular(getPlatform() == PlatformOS.isIOS ? 10 : 15);
    return Container(
      margin: const EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: radius,
        color: appStateSettings["materialYou"]
            ? dynamicPastel(context, Theme.of(context).colorScheme.secondaryContainer, amountLight: 0, amountDark: 0.6)
            : getColor(context, "lightDarkAccent"),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: widget.count == 1
            ? Column(children: widget.rows())
            : Column(
                children: [
                  CollapsibleHeader(
                    title: widget.title,
                    description: widget.description,
                    open: open,
                    onTap: toggle,
                  ),
                  if (open || !controller.isDismissed)
                    SizeTransition(
                      sizeFactor: size,
                      alignment: AlignmentDirectional.bottomCenter,
                      child: FadeTransition(opacity: controller, child: LongColumn(children: widget.rows())),
                    ),
                ],
              ),
      ),
    );
  }
}
