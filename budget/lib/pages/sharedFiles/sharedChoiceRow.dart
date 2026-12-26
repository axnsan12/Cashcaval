import 'package:budget/colors.dart';
import 'package:budget/pages/external/externalAccountCards.dart'
    show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart'
    show externalIcon;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

// One choice of the sheets for shared files: an icon or an account's colour, a title, a line under it, and
// a chevron. Without `onTap` it is greyed and does nothing.
class SharedChoiceRow extends StatelessWidget {
  const SharedChoiceRow({
    required this.title,
    required this.onTap,
    this.icon,
    this.color,
    this.description,
    this.selected = false,
    super.key,
  });

  final String title;
  final String? description;
  final IconData? icon;
  // The colour of the circle that stands in for an icon.
  final Color? color;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    ColorScheme scheme = Theme.of(context).colorScheme;
    Color outline = selected
        ? scheme.primary
        : appStateSettings["materialYou"] == true
        ? scheme.secondary.withValues(alpha: 0.5)
        : getColor(context, "lightDarkAccentHeavy");
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 10),
      child: Opacity(
        opacity: onTap == null ? 0.45 : 1,
        child: Semantics(
          button: true,
          enabled: onTap != null,
          child: Tappable(
            onTap: onTap,
            color: Colors.transparent,
            borderRadius: 15,
            child: Container(
              decoration: BoxDecoration(
                border: Border.all(color: outline, width: 2),
                borderRadius: BorderRadiusDirectional.circular(15),
              ),
              padding: const EdgeInsetsDirectional.only(
                start: 16,
                end: 12,
                top: 14,
                bottom: 14,
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 28,
                    child: Center(
                      child: icon != null
                          ? Icon(icon, size: 26, color: scheme.secondary)
                          : Container(
                              width: 16,
                              height: 16,
                              decoration: BoxDecoration(
                                color: color ?? scheme.primary,
                                shape: BoxShape.circle,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextFont(
                          text: title,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          maxLines: 2,
                        ),
                        if (description != null)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(top: 2),
                            child: TextFont(
                              text: description!,
                              fontSize: 13,
                              maxLines: 3,
                              textColor: externalSecondaryText(context),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    selected
                        ? externalIcon(Icons.check_outlined, Icons.check_rounded)
                        : externalIcon(
                            Icons.chevron_right_outlined,
                            Icons.chevron_right_rounded,
                          ),
                    color: scheme.secondary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
