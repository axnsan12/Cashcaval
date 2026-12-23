import 'package:budget/colors.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

// The parts of the pictures that instructions show: a small drawn screen of another app or of Android,
// with the one thing to tap highlighted. The pictures are widgets, so they follow the theme, the
// language and the text size.

// A picture for a guide. Screen readers get [semanticLabel], which says what to tap, and none of the
// rows drawn inside. The picture ignores taps, and its parts show no ink.
class GuidePicture extends StatelessWidget {
  const GuidePicture({
    super.key,
    required this.semanticLabel,
    required this.child,
    this.maxWidth = 340,
  });

  final String semanticLabel;
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      image: true,
      label: semanticLabel,
      child: ExcludeSemantics(
        child: IgnorePointer(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: child,
          ),
        ),
      ),
    );
  }
}

// The frame of a small phone around the drawn screen.
class GuidePhoneFrame extends StatelessWidget {
  const GuidePhoneFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    Color bezel = getColor(context, "black").withValues(alpha: 0.25);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadiusDirectional.circular(20),
      ),
      foregroundDecoration: BoxDecoration(
        border: Border.all(color: bezel, width: 3),
        borderRadius: BorderRadiusDirectional.circular(20),
      ),
      padding: const EdgeInsetsDirectional.all(3),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 7,
              height: 7,
              margin: const EdgeInsetsDirectional.only(top: 5, bottom: 2),
              decoration: BoxDecoration(color: bezel, shape: BoxShape.circle),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

// The title bar of the drawn screen: a back arrow, the title and the buttons at the end.
class GuideTitleBar extends StatelessWidget {
  const GuideTitleBar({super.key, required this.title, this.actions = const []});

  final String title;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(10, 4, 10, 4),
      child: Row(
        children: [
          Icon(Icons.arrow_back_rounded,
              size: 16, color: guideMutedColor(context)),
          SizedBox(width: 8),
          Expanded(
            child: TextFont(
              text: title,
              fontSize: 14,
              fontWeight: FontWeight.bold,
              maxLines: 3,
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

// The color of everything in a picture that isn't the thing to tap.
Color guideMutedColor(BuildContext context) => getColor(context, "black")
    .withValues(alpha: appStateSettings["increaseTextContrast"] ? 0.65 : 0.45);

// The box around the thing to tap.
class GuideHighlight extends StatelessWidget {
  const GuideHighlight({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        border: Border.all(color: colors.primary, width: 2),
        borderRadius: BorderRadiusDirectional.circular(10),
      ),
      child: child,
    );
  }
}

// One row of a list in the drawn screen. The highlighted row is the one to tap: a box surrounds it and
// an arrow points at it. The other rows are muted.
class GuideRow extends StatelessWidget {
  const GuideRow({
    super.key,
    required this.icon,
    required this.label,
    this.highlighted = false,
  });

  final IconData icon;
  final String label;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    Color color =
        highlighted ? colors.onSecondaryContainer : guideMutedColor(context);
    Widget row = Padding(
      padding: EdgeInsetsDirectional.symmetric(
          horizontal: highlighted ? 6 : 8, vertical: highlighted ? 6 : 4),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          SizedBox(width: 8),
          Expanded(
            child: TextFont(
              text: label,
              fontSize: 13,
              fontWeight: highlighted ? FontWeight.bold : FontWeight.normal,
              textColor: color,
              maxLines: 4,
            ),
          ),
          if (highlighted)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 6),
              child: Icon(Icons.arrow_back_rounded,
                  size: 20, color: colors.primary),
            ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 6),
      child: highlighted ? GuideHighlight(child: row) : row,
    );
  }
}

// The heading above a group of rows.
class GuideHeader extends StatelessWidget {
  const GuideHeader({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(14, 5, 14, 2),
      child: TextFont(
        text: label,
        fontSize: 11,
        fontWeight: FontWeight.bold,
        textColor: guideMutedColor(context),
        maxLines: 3,
      ),
    );
  }
}
