import 'package:budget/colors.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

/// The role above a name in the development team of the About page.
class CreditRole extends StatelessWidget {
  const CreditRole(this.role, {super.key});

  final String role;

  @override
  Widget build(BuildContext context) => TextFont(
        text: role,
        fontSize: 18,
        fontWeight: FontWeight.bold,
        textAlign: TextAlign.center,
        maxLines: 5,
      );
}

/// A developer's name in large type, with Claude's mascot at its left when [withMascot] is set.
class CreditName extends StatelessWidget {
  const CreditName(this.name, {this.withMascot = false, super.key});

  final String name;
  final bool withMascot;

  static const double _fontSize = 29;

  @override
  Widget build(BuildContext context) {
    Widget text = TextFont(
      text: name,
      fontSize: _fontSize,
      fontWeight: FontWeight.bold,
      textColor: Theme.of(context).colorScheme.onPrimaryContainer,
      textAlign: TextAlign.center,
      maxLines: 5,
    );
    if (!withMascot) return text;
    return Row(
      mainAxisSize: MainAxisSize.min,
      textDirection: TextDirection.ltr,
      children: [
        // Moves the mascot level with the capital letters.
        Transform.translate(
          offset: Offset(
            0,
            textFontCapOffset(context, _fontSize, fontWeight: FontWeight.bold),
          ),
          child: ClaudeMascot(
            height: MediaQuery.textScalerOf(context).scale(_fontSize) * 0.7,
          ),
        ),
        SizedBox(width: 10),
        Flexible(child: text),
      ],
    );
  }
}

/// The address under a developer's name.
class CreditContact extends StatelessWidget {
  const CreditContact(this.contact, {super.key});

  final String contact;

  @override
  Widget build(BuildContext context) => TextFont(
        text: contact,
        fontSize: 16,
        textAlign: TextAlign.center,
        maxLines: 5,
        textColor: getColor(context, "textLight"),
      );
}

/// Claude's mascot, about [height] high. A screen reader skips it.
///
/// The figure is pixel art on a grid of 16 by 10 cells. Every cell covers a whole number of the
/// screen's pixels, so the edges stay sharp at every size.
class ClaudeMascot extends StatelessWidget {
  const ClaudeMascot({required this.height, super.key});

  final double height;

  static const int columns = 16;
  static const int rows = 10;

  @override
  Widget build(BuildContext context) {
    double pixelRatio = MediaQuery.devicePixelRatioOf(context);
    int cellPixels = (height * pixelRatio / rows).round();
    double cell = (cellPixels < 1 ? 1 : cellPixels) / pixelRatio;
    return CustomPaint(
      size: Size(columns * cell, rows * cell),
      painter: const _ClaudeMascotPainter(),
    );
  }
}

class _ClaudeMascotPainter extends CustomPainter {
  const _ClaudeMascotPainter();

  // Left, top, width and height in cells. The body leaves the two eyes open.
  static const List<(int, int, int, int)> _blocks = [
    (2, 0, 12, 2),
    (2, 2, 2, 2),
    (5, 2, 6, 2),
    (12, 2, 2, 2),
    (0, 4, 16, 2),
    (2, 6, 12, 2),
    (3, 8, 1, 2),
    (5, 8, 1, 2),
    (10, 8, 1, 2),
    (12, 8, 1, 2),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    double cell = size.width / ClaudeMascot.columns;
    Path figure = Path();
    for (var (left, top, width, height) in _blocks) {
      figure.addRect(Rect.fromLTWH(left * cell, top * cell, width * cell, height * cell));
    }
    canvas.drawPath(
      figure,
      Paint()
        ..color = const Color(0xFFD97757)
        ..isAntiAlias = false,
    );
  }

  @override
  bool shouldRepaint(_ClaudeMascotPainter oldDelegate) => false;
}
