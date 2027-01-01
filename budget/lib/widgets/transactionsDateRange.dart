import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// The dates of a list of transactions, which stand at its end under its totals. A null [range] is all time. With
/// [onClear], a cross after them goes back to the dates that the list started with.
class TransactionsDateRange extends StatelessWidget {
  const TransactionsDateRange({required this.range, required this.onTap, this.onClear, super.key});

  final DateTimeRange? range;
  final VoidCallback onTap;
  final VoidCallback? onClear;

  static const double _crossWidth = 36;

  String _text(DateTimeRange? range) {
    if (range == null) return "all-time".tr();
    String start = getWordedDateShortMore(range.start, includeYear: true);
    // A period without an end runs for the next 100 years.
    if (range.end.year >= DateTime.now().year + 99) return start + " " + "onwards".tr();
    return start + " – " + getWordedDateShortMore(range.end, includeYear: true);
  }

  @override
  Widget build(BuildContext context) {
    Color color = getColor(context, "textLight");
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // As wide as the cross, so that the dates stay centred below the totals.
        if (onClear != null) const SizedBox(width: _crossWidth),
        Flexible(
          child: Tappable(
            borderRadius: 10,
            onTap: onTap,
            color: Colors.transparent,
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                start: onClear == null ? 10 : 4,
                end: onClear == null ? 10 : 4,
                top: 10,
                bottom: 8,
              ),
              child: TextFont(
                text: _text(range),
                fontSize: 13,
                textAlign: TextAlign.center,
                textColor: color,
                maxLines: 2,
              ),
            ),
          ),
        ),
        if (onClear != null)
          Tooltip(
            message: "clear".tr(),
            child: Tappable(
              borderRadius: 10,
              onTap: onClear,
              color: Colors.transparent,
              child: SizedBox(
                width: _crossWidth,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(top: 11, bottom: 9),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    heightFactor: 1,
                    child: Icon(
                      appStateSettings["outlinedIcons"] ? Icons.close_outlined : Icons.close_rounded,
                      size: 16,
                      color: color,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
