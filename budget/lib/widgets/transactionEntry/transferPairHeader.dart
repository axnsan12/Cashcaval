import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

/// The width of a transfer's icon: a category icon's 27 plus 20 of padding.
const double transferPairIconWidth = 47;

/// The height of a transfer's icon.
const double transferPairIconHeight = 47;

/// The height of a transfer leg's row without the row's own padding.
const double transferLegContentHeight = 30;

/// The height a list header reserves below the top of its title's capital
/// letters, which holds the title's line and the gap above the first leg.
const double transferPairHeaderDrop = 18;

/// Returns the title a grouped transfer shows: the shared title of both legs,
/// or both titles joined by an arrow when they differ.
List<String> transferPairTitles(Transaction outgoing, Transaction incoming,
    {String fallback = ""}) {
  String a = outgoing.name.trim() == "" ? fallback : outgoing.name.trim();
  String b = incoming.name.trim() == "" ? fallback : incoming.name.trim();
  if (a == b) return [a];
  return [a, b];
}

/// The icon of a grouped transfer: the Balance Correction icon, the size of a
/// category icon.
Widget transferPairIcon(Transaction outgoing, TransactionCategory? category) =>
    CategoryIcon(
      cacheImage: true,
      category: category,
      categoryPk: outgoing.categoryFk,
      size: 27,
      sizePadding: 20,
      margin: EdgeInsetsDirectional.zero,
      borderRadius: 100,
    );

/// Heads a grouped transfer: the legs' titles and the time. The two leg rows
/// follow it. With `showIcon`, the header leads with the transfer's icon; the
/// list instead centres the icon beside the header and the first leg, and the
/// header leaves its column empty.
class TransferPairHeader extends StatelessWidget {
  const TransferPairHeader({
    required this.outgoing,
    required this.incoming,
    required this.category,
    this.showIcon = true,
    super.key,
  });
  final Transaction outgoing;
  final Transaction incoming;
  final TransactionCategory? category;
  final bool showIcon;

  @override
  Widget build(BuildContext context) {
    List<String> titles = transferPairTitles(outgoing, incoming,
        fallback: category?.name ?? "");
    double fontSize = getIsFullScreen(context) == false ? 15.5 : 16.5;
    Widget row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        showIcon
            ? transferPairIcon(outgoing, category)
            : SizedBox(width: transferPairIconWidth),
        SizedBox(width: 10),
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: TextFont(
                  text: titles[0],
                  fontSize: fontSize,
                  maxLines: 1,
                ),
              ),
              if (titles.length > 1) ...[
                Padding(
                  padding:
                      const EdgeInsetsDirectional.symmetric(horizontal: 4),
                  child: Icon(
                    Icons.arrow_forward_rounded,
                    size: fontSize,
                    color: getColor(context, "textLight"),
                  ),
                ),
                Flexible(
                  child: TextFont(
                    text: titles[1],
                    fontSize: fontSize,
                    maxLines: 1,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (appStateSettings["transactionEntryShowTime"] != false)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 8, end: 2),
            child: TextFont(
              text: getWordedTime(null, outgoing.dateCreated),
              fontSize: 10.5,
              textColor: getColor(context, "textLight"),
            ),
          ),
      ],
    );
    if (showIcon) {
      return Padding(
          padding: const EdgeInsetsDirectional.only(top: 5), child: row);
    }
    // The list draws the transfer's icon beside the header and the first leg,
    // centred on the two of them. The header's height is measured from the top
    // of the title's capital letters, so the title sits a fixed distance above
    // the first leg whatever the font size.
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 5),
      child: SizedBox(
        height: transferPairHeaderDrop + textFontCapTop(context, fontSize),
        child: OverflowBox(
          alignment: AlignmentDirectional.topStart,
          maxHeight: double.infinity,
          child: row,
        ),
      ),
    );
  }
}
