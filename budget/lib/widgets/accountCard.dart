import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addButton.dart';
import 'package:budget/widgets/openContainerNavigation.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

// The parts of the home page's rows of account cards. The accounts (WalletEntry) and the external
// accounts (HomePageExternalAccounts) are both built from them, so the two rows keep the same shape,
// height, type sizes and spacing.

// A card with an account's name, a dot in the account's color or an icon in its place, its amount, and a faded line
// under it.
class AccountCard extends StatelessWidget {
  const AccountCard({
    super.key,
    required this.name,
    required this.amount,
    required this.line,
    required this.openPage,
    required this.onTap,
    this.color,
    this.topIcon,
    this.bottomIcon,
    this.lineColor,
    this.maxLineWidth,
    this.selected = false,
    this.onLongPress,
  });

  final String name;
  final Widget amount;
  final String line;
  // The account's color, for the dot in the top corner.
  final Color? color;
  // Stands in the place of the dot, on the card of an account that has no color.
  final IconData? topIcon;
  // Stands in the bottom corner, below the dot.
  final IconData? bottomIcon;
  final Color? lineColor;
  // The most the line under the amount takes. A longer line shrinks. The name and the amount always decide the
  // width of the card, so two cards with the same name are of the same size.
  final double? maxLineWidth;
  // Outlines the card in the account's color.
  final bool selected;
  final Widget openPage;
  final void Function(VoidCallback openContainer) onTap;
  final VoidCallback? onLongPress;

  // The size of the dot and the icons, and the room that the text beside them leaves free.
  static const double _markSize = 20;
  static const double _markRoom = 17;

  // What a card adds to the width of its text: the space beside it, the outline and the padding.
  static const double _margin = 6;
  static const double _border = 2;
  static const double _padding = 18;
  static const double extraWidth = 2 * (_margin + _border + _padding);

  Widget _icon(BuildContext context, IconData icon) => Icon(
        icon,
        size: _markSize,
        color: Theme.of(context).colorScheme.secondary,
      );

  @override
  Widget build(BuildContext context) {
    Color? accountColor = color?.withValues(alpha: 0.7);
    Widget lineText = TextFont(
      textAlign: TextAlign.start,
      text: line,
      fontSize: 14,
      textColor: lineColor ?? getColor(context, "black").withValues(alpha: 0.65),
    );
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: _margin),
      decoration: BoxDecoration(
        borderRadius: BorderRadiusDirectional.circular(15),
        boxShadow: boxShadowCheck(boxShadowGeneral(context)),
      ),
      child: OpenContainerNavigation(
        borderRadius: 15,
        openPage: openPage,
        button: (openContainer) {
          return Tappable(
            color: getColor(context, "lightDarkAccentHeavyLight"),
            borderRadius: 14,
            onTap: () => onTap(openContainer),
            onLongPress: onLongPress,
            child: AnimatedContainer(
              decoration: BoxDecoration(
                borderRadius: BorderRadiusDirectional.circular(15),
                border: Border.all(
                  width: _border,
                  color: selected && accountColor != null
                      ? accountColor
                      : Colors.transparent,
                ),
              ),
              duration: Duration(milliseconds: 450),
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: _padding, vertical: 13),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    if (accountColor != null || topIcon != null)
                      PositionedDirectional(
                        end: -11,
                        top: -5,
                        child: topIcon != null
                            ? _icon(context, topIcon!)
                            : Container(
                                decoration: BoxDecoration(
                                  borderRadius:
                                      BorderRadiusDirectional.circular(100),
                                  color: accountColor,
                                ),
                                width: _markSize,
                                height: _markSize,
                              ),
                      ),
                    if (bottomIcon != null)
                      PositionedDirectional(
                        end: -11,
                        bottom: -5,
                        child: _icon(context, bottomIcon!),
                      ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Padding(
                          padding: EdgeInsetsDirectional.only(
                              end: accountColor == null && topIcon == null
                                  ? 0
                                  : _markRoom),
                          child: TextFont(
                            text: name,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        amount,
                        Padding(
                          padding: EdgeInsetsDirectional.only(
                              end: bottomIcon == null ? 0 : _markRoom),
                          child: maxLineWidth == null
                              ? lineText
                              : ConstrainedBox(
                                  constraints:
                                      BoxConstraints(maxWidth: maxLineWidth!),
                                  child: _ShrinkToWidth(
                                      fontSize: 14, child: lineText),
                                ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// Shrinks a line of text that is wider than the room it gets. The line still takes the height of its
// font size, so a card with a shrunk line stays as tall as the cards beside it.
class _ShrinkToWidth extends StatelessWidget {
  const _ShrinkToWidth({required this.fontSize, required this.child});

  final double fontSize;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: AlignmentDirectional.centerStart,
      children: [
        // An empty line gives the height.
        TextFont(text: "", fontSize: fontSize),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: child,
        ),
      ],
    );
  }
}

// The last card of a row of account cards: an outlined button as tall as the cards before it.
class AccountAddCard extends StatelessWidget {
  const AccountAddCard({
    super.key,
    required this.onTap,
    required this.label,
    this.icon,
    this.width = 130,
    this.labelMaxLines,
  });

  final VoidCallback onTap;
  final String label;
  final IconData? icon;
  // Includes the space of 6 on both sides.
  final double width;
  final int? labelMaxLines;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        // An invisible card gives the button the height of the cards.
        SizedBox(
          width: width,
          child: ExcludeSemantics(
            child: IgnorePointer(
              child: Opacity(
                opacity: 0,
                child: AccountCard(
                  name: "0",
                  amount: TextFont(
                    text: "0",
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                  line: "0",
                  openPage: SizedBox.shrink(),
                  onTap: (_) {},
                ),
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: 6, end: 6),
            child: AddButton(
              onTap: onTap,
              labelUnder: label,
              labelMaxLines: labelMaxLines,
              icon: icon,
            ),
          ),
        ),
      ],
    );
  }
}

// Scrolls account cards sideways. The first card lines up with the page's other sections.
class AccountCardRow extends StatelessWidget {
  const AccountCardRow({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      padding: EdgeInsetsDirectional.symmetric(horizontal: 7),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}
