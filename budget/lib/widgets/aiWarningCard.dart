import 'package:budget/colors.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

// An orange card in the AI settings and on the Ask AI sheet: what doesn't work, why, and buttons that change it.
class AiWarningCard extends StatelessWidget {
  const AiWarningCard({required this.title, required this.message, required this.buttons, super.key});

  final String title;
  final String message;
  final List<({String label, VoidCallback onTap})> buttons;

  @override
  Widget build(BuildContext context) {
    Color color = getColor(context, "warningOrange");
    // Large text makes a label wider than the card, so each button then has a line of its own to wrap in.
    bool large = MediaQuery.textScalerOf(context).scale(14) / 14 > 1.35;
    return Container(
      padding: const EdgeInsetsDirectional.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 28,
            child: Icon(
              appStateSettings["outlinedIcons"] == true ? Icons.error_outline : Icons.error_rounded,
              size: 21,
              color: color,
            ),
          ),
          SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(text: title, fontSize: 15, fontWeight: FontWeight.bold, maxLines: 3),
                SizedBox(height: 2),
                TextFont(text: message, fontSize: 14, maxLines: 10),
                SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (var (:String label, :VoidCallback onTap) in buttons)
                      Button(
                        label: label,
                        fontSize: 14,
                        expandedLayout: large,
                        padding: const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 10),
                        onTap: onTap,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
