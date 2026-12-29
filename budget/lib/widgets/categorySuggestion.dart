import 'dart:math' as math;

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/ai/categoryQuestion.dart';
import 'package:budget/struct/ai/categorySuggester.dart';
import 'package:budget/struct/defaultPreferences.dart' show AppAnimations;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// How a suggested category looks (docs/features/ai-categories.md §5.6): a ring in the colours of the rainbow, and a
// small mark.

const List<Color> _rainbow = [
  Color(0xFFFF5F6D),
  Color(0xFFFFC371),
  Color(0xFFF9F871),
  Color(0xFF6EE7A8),
  Color(0xFF5CC8FF),
  Color(0xFFA78BFA),
  Color(0xFFFF7AD9),
  Color(0xFFFF5F6D),
];

// How long the ring turns after it appears, and how often it goes round.
const Duration suggestionRingDuration = Duration(seconds: 2);
const double _ringTurns = 2;

// Draws the ring around `child`, just outside its bounds. It turns when it appears, and then stands still.
class SuggestionRing extends StatefulWidget {
  const SuggestionRing({
    required this.child,
    required this.borderRadius,
    this.width = 3,
    this.gap = 2,
    this.glow = true,
    super.key,
  });

  final Widget child;
  // The radius of the corners of `child`.
  final double borderRadius;
  final double width;
  // The space between `child` and the ring.
  final double gap;
  final bool glow;

  @override
  State<SuggestionRing> createState() => _SuggestionRingState();
}

class _SuggestionRingState extends State<SuggestionRing> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this, duration: suggestionRingDuration);
  late final Animation<double> _angle = _controller
      .drive(CurveTween(curve: Curves.easeOutCubic))
      .drive(Tween(begin: 0, end: _ringTurns * 2 * math.pi));
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    bool still = MediaQuery.disableAnimationsOf(context) ||
        appStateSettings["batterySaver"] == true ||
        appStateSettings["appAnimations"] == AppAnimations.disabled.index;
    still ? _controller.value = 1 : _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    double reach = widget.gap + widget.width + (widget.glow ? _RingPainter.glowReach : 0);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: -reach,
          right: -reach,
          top: -reach,
          bottom: -reach,
          child: IgnorePointer(
            // The ring paints for two seconds while the page around it stays as it is.
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _RingPainter(
                  angle: _angle,
                  radius: widget.borderRadius,
                  width: widget.width,
                  gap: widget.gap,
                  glow: widget.glow,
                ),
              ),
            ),
          ),
        ),
        widget.child,
      ],
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.angle,
    required this.radius,
    required this.width,
    required this.gap,
    required this.glow,
  }) : super(repaint: angle);

  // How far the glow goes beyond the ring.
  static const double glowReach = 9;

  final Animation<double> angle;
  final double radius;
  final double width;
  final double gap;
  final bool glow;

  @override
  void paint(Canvas canvas, Size size) {
    double outside = glow ? glowReach : 0;
    Rect ring = (Offset.zero & size).deflate(outside + width / 2);
    RRect line = RRect.fromRectAndRadius(ring, Radius.circular(radius + gap + width / 2));
    Paint paint = Paint()
      ..style = PaintingStyle.stroke
      ..shader = SweepGradient(colors: _rainbow, transform: GradientRotation(angle.value))
          .createShader(Offset.zero & size);
    if (glow) {
      // Wide faint lines on top of each other look like a glow, and cost less than a blur.
      for (var (double wide, double alpha) in const [(18.0, 0.07), (12.0, 0.10), (7.0, 0.14)]) {
        canvas.drawRRect(
          line,
          paint
            ..strokeWidth = width + wide
            ..color = Colors.black.withValues(alpha: alpha),
        );
      }
    }
    canvas.drawRRect(
      line,
      paint
        ..strokeWidth = width
        ..color = Colors.black,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.radius != radius || old.width != width || old.gap != gap || old.glow != glow || old.angle != angle;
}

// The small sign on the corner of a suggested icon: AI suggested it, or the user has used it for this title before.
class SuggestionMark extends StatelessWidget {
  const SuggestionMark({required this.known, this.size = 19, super.key});

  final bool known;
  final double size;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: known ? colors.secondaryContainer : const Color(0xFFF3E8FF),
        shape: BoxShape.circle,
      ),
      child: Icon(
        known ? Icons.history_rounded : Icons.auto_awesome_rounded,
        size: size * 0.68,
        color: known ? colors.onSecondaryContainer : const Color(0xFF7A3FC4),
      ),
    );
  }
}

// Puts the ring and the mark on the icon of a category that stands in the header of the add page (CS-05). `child` is the
// icon without a margin.
class SuggestedHeaderIcon extends StatelessWidget {
  const SuggestedHeaderIcon({required this.suggestion, required this.child, super.key});

  final CategorySuggestion suggestion;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: suggestionSemantics(suggestion.option, known: suggestion.known),
      child: Padding(
        padding: const EdgeInsetsDirectional.all(8),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            SuggestionRing(borderRadius: 20, gap: 0, child: child),
            PositionedDirectional(
              top: -9,
              end: -9,
              child: IgnorePointer(child: SuggestionMark(known: suggestion.known, size: 22)),
            ),
          ],
        ),
      ),
    );
  }
}

// Puts the ring and the mark on the round icon of a row, such as a line of a scanned receipt. `size` is the diameter of
// `child`.
class SuggestedRowIcon extends StatelessWidget {
  const SuggestedRowIcon({required this.suggestion, required this.size, required this.child, super.key});

  final CategorySuggestion suggestion;
  final double size;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: suggestionSemantics(suggestion.option, known: suggestion.known),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          SuggestionRing(borderRadius: size / 2, width: 2, gap: 1, glow: false, child: child),
          PositionedDirectional(
            top: -5,
            end: -5,
            child: IgnorePointer(child: SuggestionMark(known: suggestion.known, size: 15)),
          ),
        ],
      ),
    );
  }
}

// Returns what a screen reader says about a suggested category.
String suggestionSemantics(CategoryOption option, {required bool known}) =>
    (known ? "category-suggestion-known-semantics" : "category-suggestion-semantics")
        .tr(args: [option.sub == null ? option.main.name : option.main.name + ", " + option.sub!.name]);

// Returns the subcategory, or the main category without one, in the colour of the main category.
TransactionCategory suggestedIconOf(CategoryOption option) =>
    option.sub?.copyWith(colour: Value(option.main.colour)) ?? option.main;

// The space between the icon of the grid's tile and its name, which the ring needs.
const double _nameGap = 6;

// How far the name of a suggested subcategory can reach below its cell in the grid, on its second line.
double suggestedNameOverhang(BuildContext context, {required double cell, required double side}) =>
    math.max(0, side + _nameGap + 2 * 1.4 * MediaQuery.textScalerOf(context).scale(10) - cell);

// The suggestion at the end of the category grid (CS-03), and its place while the answer may still come (CS-04).
class SuggestedCategoryTile extends StatelessWidget {
  const SuggestedCategoryTile({
    required this.suggestion,
    required this.size,
    required this.sizePadding,
    required this.onTap,
    super.key,
  });

  // Null while the answer may still come.
  final CategorySuggestion? suggestion;
  // As in the CategoryIcon of the grid.
  final double size;
  final double sizePadding;
  final ValueChanged<CategorySuggestion> onTap;

  @override
  Widget build(BuildContext context) {
    double side = size + sizePadding;
    CategorySuggestion? found = suggestion;
    if (found == null) {
      return Align(
        alignment: AlignmentDirectional.topCenter,
        child: ExcludeSemantics(
          child: Container(
            key: const ValueKey("category-suggestion-waiting"),
            width: side,
            height: side,
            decoration: BoxDecoration(
              color: getColor(context, "lightDarkAccentHeavyLight").withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(15),
            ),
            child: Icon(
              Icons.auto_awesome_rounded,
              size: 20,
              color: getColor(context, "black").withValues(alpha: 0.2),
            ),
          ),
        ),
      );
    }
    CategoryOption option = found.option;
    Widget icon = CategoryIcon(
      category: suggestedIconOf(option),
      size: size,
      sizePadding: sizePadding,
      margin: EdgeInsetsDirectional.zero,
      canEditByLongPress: false,
      onTap: () => onTap(found),
    );
    return Semantics(
      key: const ValueKey("category-suggestion"),
      container: true,
      button: true,
      liveRegion: true,
      label: suggestionSemantics(option, known: found.known),
      onTap: () => onTap(found),
      excludeSemantics: true,
      child: Tooltip(
        message: option.name,
        triggerMode: TooltipTriggerMode.manual,
        child: Stack(
            clipBehavior: Clip.none,
            alignment: AlignmentDirectional.topCenter,
            children: [
              SizedBox(
                width: side,
                height: side,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    found.known ? icon : SuggestionRing(borderRadius: 15, child: icon),
                    PositionedDirectional(top: -8, end: -8, child: IgnorePointer(child: SuggestionMark(known: found.known))),
                  ],
                ),
              ),
              // A second line reaches below the cell. Nothing else of the grid is there, and the sheet keeps
              // suggestedNameOverhang free.
              PositionedDirectional(
                top: side + _nameGap,
                start: 0,
                end: 0,
                child: Column(
                  children: [
                    for (String line in [
                      if (option.sub != null) option.main.name + " ›",
                      (option.sub ?? option.main).name,
                    ])
                      TextFont(text: line, fontSize: 10, maxLines: 1, textAlign: TextAlign.center),
                  ],
                ),
              ),
            ],
          ),
      ),
    );
  }
}

// Scrolls what is around `child` once, as far as it takes to show `child`.
class ShownFromTheStart extends StatefulWidget {
  const ShownFromTheStart({required this.child, super.key});

  final Widget child;

  @override
  State<ShownFromTheStart> createState() => _ShownFromTheStartState();
}

class _ShownFromTheStartState extends State<ShownFromTheStart> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Scrollable.ensureVisible(context, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// A suggested category as a chip that a tap takes, in the row of a rename rule (CS-08).
class SuggestedCategoryChip extends StatelessWidget {
  const SuggestedCategoryChip({required this.suggestion, required this.onTap, super.key});

  final CategorySuggestion suggestion;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    CategoryOption option = suggestion.option;
    Widget chip = Tappable(
      color: getColor(context, "lightDarkAccentHeavyLight"),
      borderRadius: 10,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 9, vertical: 7),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(
              child: CategoryIcon(
                category: suggestedIconOf(option),
                size: 20,
                sizePadding: 0,
                margin: EdgeInsetsDirectional.zero,
                noBackground: true,
                canEditByLongPress: false,
                onTap: onTap,
              ),
            ),
            const SizedBox(width: 7),
            Flexible(child: TextFont(text: option.name, fontSize: 14, maxLines: 2)),
            const SizedBox(width: 6),
            Icon(
              suggestion.known ? Icons.history_rounded : Icons.auto_awesome_rounded,
              size: 15,
              color: Theme.of(context).colorScheme.secondary,
            ),
          ],
        ),
      ),
    );
    return Semantics(
      key: const ValueKey("category-suggestion-chip"),
      container: true,
      button: true,
      label: suggestionSemantics(option, known: suggestion.known),
      onTap: onTap,
      excludeSemantics: true,
      child: ConstrainedBox(
        // Leaves the name of the row its place on a narrow screen with large text.
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.48),
        child: suggestion.known ? chip : SuggestionRing(borderRadius: 10, width: 2, gap: 0, glow: false, child: chip),
      ),
    );
  }
}
