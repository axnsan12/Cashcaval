import 'dart:async';

import 'package:budget/functions.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/categoryRequestLimits.dart';
import 'package:budget/widgets/aiWarningCard.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide DateUtils;

// Says until when the category suggestions pause and why, and lets the user end the pause
// (docs/features/ai-categories.md §5.9). Shows nothing while they don't pause.
class CategoryPauseCard extends StatefulWidget {
  const CategoryPauseCard({super.key});

  @override
  State<CategoryPauseCard> createState() => _CategoryPauseCardState();
}

class _CategoryPauseCardState extends State<CategoryPauseCard> {
  Timer? over;

  @override
  void dispose() {
    over?.cancel();
    super.dispose();
  }

  static String _title(DateTime? until) {
    if (until == null) return "category-pause".tr();
    String time = getWordedTime(null, until);
    return until.justDay() == DateTime.now().justDay()
        ? "category-pause-until".tr(args: [time])
        : "category-pause-until-day".tr(args: [getWordedDateShort(until, lowerCaseTodayTomorrow: true), time]);
  }

  @override
  Widget build(BuildContext context) {
    over?.cancel();
    String model = currentModelOf(AiModelKind.decision);
    ActiveCategoryPause? pause = categorySuggestionsAllowed ? categoryRequestLimits.pauseOf(model) : null;
    if (pause == null) return const SizedBox.shrink();
    // The card goes when the pause ends.
    if (pause.until case DateTime until) {
      over = Timer(until.difference(DateTime.now()) + const Duration(seconds: 1), () => setState(() {}));
    }
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(18, 2, 18, 8),
      child: AiWarningCard(
        key: const ValueKey("category-pause"),
        title: _title(pause.until),
        message: ("category-pause-" + pause.reason.name).tr(args: [
          pause.reason == CategoryPause.busy ? aiAnswererName(model) : aiProviderOf(model).label,
        ]),
        buttons: [
          (
            label: "category-pause-resume".tr(),
            onTap: () async {
              await categoryRequestLimits.resume(model);
              if (mounted) setState(() {});
            },
          ),
        ],
      ),
    );
  }
}
