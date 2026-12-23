import 'package:budget/struct/styleSettings.dart';
import 'package:flutter/widgets.dart';

/// Multiplies the size the system gives each font size in [child] by
/// Cashcaval's Text Size [factor], so the system's own curve still applies.
///
/// Reading the whole MediaQuery rebuilds the reader on every frame of the
/// keyboard's animation, because each frame has new insets. This widget is the
/// only reader above the pages. It hands on the same [child], so a new inset
/// rebuilds only the widgets below that read the insets themselves.
class TextSizeScope extends StatelessWidget {
  const TextSizeScope({required this.factor, required this.child, super.key});

  final double factor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // The MediaQuery stays in the tree at a factor of 1, so changing Text Size
    // keeps the open pages.
    return MediaQuery(
      data: withTextSize(MediaQuery.of(context), factor),
      child: child,
    );
  }
}
