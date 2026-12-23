import 'package:budget/colors.dart';
import 'package:budget/widgets/guidePictures/guidePictureParts.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

const double _dotsSize = 30;

// Android's App info page for Cashcaval with the menu of its three dots open: an arrow leads from the
// dots to Allow restricted settings. Android draws the menu over the page. The picture keeps the app's
// icon and name beside the menu, so the page stays easy to recognize.
class RestrictedSettingsPicture extends StatelessWidget {
  const RestrictedSettingsPicture({super.key});

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    Color muted = guideMutedColor(context);
    return GuidePicture(
      semanticLabel: "guide-restricted-settings-picture".tr(),
      child: GuidePhoneFrame(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            GuideTitleBar(
              title: "android-app-info".tr(),
              actions: [
                Icon(Icons.open_in_new_rounded, size: 17, color: muted),
                SizedBox(width: 10),
                Container(
                  key: const ValueKey("guide-restricted-settings-dots"),
                  width: _dotsSize,
                  height: _dotsSize,
                  decoration: BoxDecoration(
                    color: colors.secondaryContainer,
                    border: Border.all(color: colors.primary, width: 2),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.more_vert_rounded,
                      size: 18, color: colors.onSecondaryContainer),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _AppIconAndName(),
                  SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        SizedBox(
                          width: _dotsSize,
                          height: 18,
                          child: CustomPaint(
                              painter: _DownArrowPainter(colors.primary)),
                        ),
                        const _OpenMenu(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const _AppInfoButtons(),
          ],
        ),
      ),
    );
  }
}

// The menu that the three dots open, with its one entry highlighted.
class _OpenMenu extends StatelessWidget {
  const _OpenMenu();

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsetsDirectional.all(4),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadiusDirectional.circular(13),
        boxShadow: [
          BoxShadow(
            color: getColor(context, "shadowColorLight"),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: GuideHighlight(
        key: const ValueKey("guide-restricted-settings-target"),
        child: Padding(
          padding:
              const EdgeInsetsDirectional.symmetric(horizontal: 8, vertical: 7),
          child: TextFont(
            text: "android-allow-restricted-settings".tr(),
            fontSize: 13,
            fontWeight: FontWeight.bold,
            textColor: colors.onSecondaryContainer,
            maxLines: 4,
          ),
        ),
      ),
    );
  }
}

// Cashcaval's icon and name. The name shrinks to its narrow column at a large text size.
class _AppIconAndName extends StatelessWidget {
  const _AppIconAndName();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 64,
      child: Column(
        children: [
          SizedBox(height: 4),
          Opacity(
            opacity: 0.7,
            child: Image(
              image: AssetImage("assets/icon/icon-small.png"),
              width: 38,
              height: 38,
            ),
          ),
          SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: TextFont(
              text: "Cashcaval",
              fontSize: 12,
              textColor: guideMutedColor(context),
              maxLines: 1,
            ),
          ),
        ],
      ),
    );
  }
}

// The page's three round buttons, without their labels.
class _AppInfoButtons extends StatelessWidget {
  const _AppInfoButtons();

  @override
  Widget build(BuildContext context) {
    Color muted = guideMutedColor(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(10, 8, 10, 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          for (IconData icon in [
            Icons.cloud_upload_outlined,
            Icons.delete_outline_rounded,
            Icons.report_outlined,
          ])
            Container(
              width: 44,
              height: 26,
              decoration: BoxDecoration(
                color: getColor(context, "black").withValues(alpha: 0.06),
                borderRadius: BorderRadiusDirectional.circular(13),
              ),
              child: Icon(icon, size: 15, color: muted),
            ),
        ],
      ),
    );
  }
}

// An arrow that points down, from the three dots to the menu.
class _DownArrowPainter extends CustomPainter {
  const _DownArrowPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    Paint paint = Paint()
      ..color = color
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    double x = size.width / 2;
    double tip = size.height - 2;
    canvas.drawPath(
      Path()
        ..moveTo(x, 0)
        ..lineTo(x, tip)
        ..moveTo(x - 6, tip - 6)
        ..lineTo(x, tip)
        ..lineTo(x + 6, tip - 6),
      paint,
    );
  }

  @override
  bool shouldRepaint(_DownArrowPainter oldDelegate) =>
      oldDelegate.color != color;
}
