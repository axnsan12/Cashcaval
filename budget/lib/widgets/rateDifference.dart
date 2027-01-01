import 'package:budget/colors.dart';
import 'package:budget/widgets/selectAmount.dart' show getDecimalSeparator;
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

// A rate further than this from the rate of the day stands out: a typo, or a bank with a high markup.
const double unusualRateShare = 0.10;

// Returns how far a rate is from the rate of the day, as a share of that one: 0.02 when the foreign currency cost 2 % more
// than that day, and below 0 when it cost less. Null while either rate isn't known.
double? rateDifference(double? rate, double? dayRate) =>
    rate == null || dayRate == null || rate <= 0 || dayRate <= 0 ? null : (rate - dayRate) / dayRate;

// Returns a difference with its sign, such as "+1.8%".
String rateDifferenceText(double difference) {
  String percent = (difference.abs() * 100).toStringAsFixed(1);
  if (percent == "0.0") return "0%";
  return (difference < 0 ? "-" : "+") + percent.replaceAll(".", getDecimalSeparator()) + "%";
}

// The end of a row of an Exchange Rate sheet: how far its rate is from the rate of the day. Amber beyond
// `unusualRateShare`.
class RateDifference extends StatelessWidget {
  const RateDifference(this.difference, {super.key});
  final double difference;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.only(start: 5, end: 5),
        child: TextFont(
          text: rateDifferenceText(difference),
          fontSize: 16,
          fontWeight: FontWeight.bold,
          textColor: difference.abs() > unusualRateShare ? getColor(context, "warningOrange") : null,
        ),
      );
}
