import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart' show externalIcon;
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

// What a transaction is linked to, on the page that edits it: the bank rows that saw it, or the purchase that it gives
// money back for. The chips have one shape, so they line up under each other. One without a link is an outline.
class LinkChip extends StatelessWidget {
  const LinkChip({
    required this.icon,
    required this.title,
    required this.onTap,
    this.description,
    this.badges,
    this.linked = true,
    this.onLongPress,
    super.key,
  });

  final IconData icon;
  final String title;
  // The line below the title: a text, or badges in its place.
  final String? description;
  final Widget? badges;
  final bool linked;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    Color faint = externalSecondaryText(context);
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 22, vertical: 5),
      child: Tappable(
        color: linked ? colors.secondaryContainer.withValues(alpha: 0.6) : Colors.transparent,
        borderRadius: 15,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 11),
          // A filled chip has a border that doesn't show, so its content stands where that of an outline does.
          decoration: BoxDecoration(
            border: Border.all(
              color: linked ? Colors.transparent : colors.secondary.withValues(alpha: 0.35),
              width: 1.2,
            ),
            borderRadius: BorderRadius.circular(15),
          ),
          child: Row(
            children: [
              Icon(icon, size: 22, color: colors.secondary.withValues(alpha: linked ? 1 : 0.5)),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(
                      text: title,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      maxLines: 3,
                      textColor: linked ? null : faint,
                    ),
                    SizedBox(height: 3),
                    badges ??
                        TextFont(
                          text: description ?? "",
                          fontSize: 13,
                          maxLines: 3,
                          textColor: faint,
                        ),
                  ],
                ),
              ),
              Icon(
                linked
                    ? externalIcon(Icons.chevron_right_outlined, Icons.chevron_right_rounded)
                    : externalIcon(Icons.add_link_outlined, Icons.add_link_rounded),
                color: colors.secondary.withValues(alpha: linked ? 1 : 0.6),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
