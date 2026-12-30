import 'package:budget/functions.dart' show getWordedDateShort;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceDue.dart';
import 'package:budget/pages/external/externalWidgets.dart' show externalIcon;
import 'package:budget/widgets/balanceNumbersCard.dart' show balanceAmber;
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// How the app says that the balance of a shadow account is due to be checked (docs/features/balance-checks.md, BC-09).

// Builds with the due days of every shadow account, by its key, and with null until they are loaded.
class BalanceDuesWatch extends StatefulWidget {
  const BalanceDuesWatch({required this.builder, super.key});

  final Widget Function(BuildContext context, Map<String, BalanceDue>? dues) builder;

  @override
  State<BalanceDuesWatch> createState() => _BalanceDuesWatchState();
}

class _BalanceDuesWatchState extends State<BalanceDuesWatch> {
  late final Stream<List<BalanceDue>> dues = watchBalanceDues(database);

  @override
  Widget build(BuildContext context) => TabStreamBuilder<List<BalanceDue>>(
        stream: dues,
        initialData: lastBalanceDues(database),
        builder: (context, snapshot) => widget.builder(
          context,
          snapshot.hasData ? {for (BalanceDue due in snapshot.data!) due.accountPk: due} : null,
        ),
      );
}

IconData balanceDueIcon() => externalIcon(Icons.schedule_outlined, Icons.schedule_rounded);

// The day of the last or the next check, with its year only when it is far away.
String balanceDueDayText(DateTime due) => getWordedDateShort(
      due,
      includeYear: due.difference(DateTime.now()).inDays.abs() > 180,
      showTodayTomorrow: false,
    );

// "Last checked Nov 15", or "No balance yet": what stands beside the clock of a check that is due.
String balanceLastCheckedText(BalanceDue due) => switch (due.lastBalance) {
      DateTime last => "balance-last-checked".tr(args: [balanceDueDayText(last)]),
      null => "external-home-no-balance".tr(),
    };

// The yellow clock beside the bold amount of an account's card or row. It has the place and the size of the triangle for a
// balance that differs.
class BalanceDueIcon extends StatelessWidget {
  const BalanceDueIcon({required this.message, this.fontSize = 17, super.key});

  final String message;
  // The font size of the amount that the clock is centered beside.
  final double fontSize;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: message,
        child: Transform.translate(
          offset: Offset(0, textFontCapOffset(context, fontSize, fontWeight: FontWeight.bold)),
          child: Icon(
            balanceDueIcon(),
            size: MediaQuery.textScalerOf(context).scale(fontSize),
            color: balanceAmber(context),
          ),
        ),
      );
}

// A small clock with a text after it, both yellow.
class BalanceDueLabel extends StatelessWidget {
  const BalanceDueLabel({required this.text, this.fontSize = 14, this.maxLines = 3, super.key});

  final String text;
  final double fontSize;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    double size = MediaQuery.textScalerOf(context).scale(fontSize);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Level with the capitals of the text.
        Transform.translate(
          offset: Offset(0, textFontCapOffset(context, fontSize)),
          child: Icon(balanceDueIcon(), size: size, color: balanceAmber(context)),
        ),
        SizedBox(width: size * 0.3),
        Flexible(
          child: TextFont(
            text: text,
            fontSize: fontSize,
            maxLines: maxLines,
            textColor: balanceAmber(context),
          ),
        ),
      ],
    );
  }
}
