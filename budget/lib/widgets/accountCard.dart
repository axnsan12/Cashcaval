import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addButton.dart';
import 'package:budget/widgets/openContainerNavigation.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

// The parts of the home page's row of account cards.

// A card with an account's name, a dot in the account's color, its amount, and a faded line under it.
class AccountCard extends StatelessWidget {
  const AccountCard({
    super.key,
    required this.name,
    required this.amount,
    required this.line,
    required this.openPage,
    required this.onTap,
    this.color,
    this.lineColor,
    this.maxNameWidth,
    this.selected = false,
    this.onLongPress,
  });

  final String name;
  final Widget amount;
  final String line;
  // The account's color. A card without one has no dot.
  final Color? color;
  final Color? lineColor;
  // Cuts a longer name off. The card is as wide as its name without it.
  final double? maxNameWidth;
  // Outlines the card in the account's color.
  final bool selected;
  final Widget openPage;
  final void Function(VoidCallback openContainer) onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    Color? accountColor = color?.withValues(alpha: 0.7);
    return Container(
      padding: const EdgeInsetsDirectional.only(start: 6, end: 6),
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
                  width: 2,
                  color: selected && accountColor != null
                      ? accountColor
                      : Colors.transparent,
                ),
              ),
              duration: Duration(milliseconds: 450),
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 18, vertical: 13),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    if (accountColor != null)
                      PositionedDirectional(
                        end: -11,
                        top: -5,
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadiusDirectional.circular(100),
                            color: accountColor,
                          ),
                          width: 20,
                          height: 20,
                        ),
                      ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Padding(
                          padding: EdgeInsetsDirectional.only(
                              end: accountColor == null ? 0 : 17),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                                maxWidth: maxNameWidth ?? double.infinity),
                            child: TextFont(
                              text: name,
                              fontWeight: FontWeight.bold,
                              maxLines: maxNameWidth == null ? null : 1,
                            ),
                          ),
                        ),
                        amount,
                        TextFont(
                          textAlign: TextAlign.start,
                          text: line,
                          fontSize: 14,
                          textColor: lineColor ??
                              getColor(context, "black").withValues(alpha: 0.65),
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
