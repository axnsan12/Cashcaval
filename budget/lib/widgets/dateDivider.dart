import 'package:budget/widgets/navigationFramework.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:budget/struct/dateFormats.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/sliverStickyLabelDivider.dart';
import 'package:flutter/src/widgets/basic.dart';
import 'package:flutter/src/widgets/framework.dart';

class DateDivider extends StatelessWidget {
  DateDivider({
    Key? key,
    required this.date,
    this.info,
    this.infoWidget,
    this.color,
    this.useHorizontalPaddingConstrained = true,
    this.afterDate = "",
    this.maxLines,
  }) : super(key: key);

  final DateTime date;
  final String? info;
  final Widget? infoWidget;
  final Color? color;
  final bool useHorizontalPaddingConstrained;
  final String afterDate;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsetsDirectional.symmetric(
        horizontal: useHorizontalPaddingConstrained == false
            ? 0
            : getHorizontalPaddingConstrained(context),
      ),
      child: StickyLabelDivider(
        info: formatDateLabel(
              date,
              now: DateTime.now(),
              style: dateFormatStyleOf(appStateSettings),
              order: dateOrderOf(appStateSettings),
              locale: navigatorKey.currentContext?.locale.toString(),
            ) +
            afterDate,
        extraInfo: info,
        extraInfoWidget: infoWidget,
        color: color,
        fontSize: 14,
        maxLines: maxLines,
      ),
    );
  }
}
