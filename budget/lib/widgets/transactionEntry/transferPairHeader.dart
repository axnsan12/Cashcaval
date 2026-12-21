import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

/// Returns the title a grouped transfer shows: the shared title of both legs,
/// or both titles joined by an arrow when they differ.
List<String> transferPairTitles(Transaction outgoing, Transaction incoming,
    {String fallback = ""}) {
  String a = outgoing.name.trim() == "" ? fallback : outgoing.name.trim();
  String b = incoming.name.trim() == "" ? fallback : incoming.name.trim();
  if (a == b) return [a];
  return [a, b];
}

/// Heads a grouped transfer: the Balance Correction icon and the legs' titles.
/// The two leg rows follow it.
class TransferPairHeader extends StatelessWidget {
  const TransferPairHeader({
    required this.outgoing,
    required this.incoming,
    required this.category,
    super.key,
  });
  final Transaction outgoing;
  final Transaction incoming;
  final TransactionCategory? category;

  @override
  Widget build(BuildContext context) {
    List<String> titles = transferPairTitles(outgoing, incoming,
        fallback: category?.name ?? "");
    double fontSize = getIsFullScreen(context) == false ? 15.5 : 16.5;
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 4),
      child: Row(
        children: [
          CategoryIcon(
            cacheImage: true,
            category: category,
            categoryPk: outgoing.categoryFk,
            size: 27,
            sizePadding: 20,
            margin: EdgeInsetsDirectional.zero,
            borderRadius: 100,
          ),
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
                    padding: const EdgeInsetsDirectional.symmetric(
                        horizontal: 4),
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
      ),
    );
  }
}
