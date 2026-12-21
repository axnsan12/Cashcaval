import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/csvDateFormat.dart';
import 'package:budget/struct/dateFormats.dart';
import 'package:budget/struct/languageMap.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/statusBox.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// Returns whether an ambiguous numeric date reads the day first, from the
/// Date Format setting's field order or, by default, from [locale]'s numeric
/// date pattern.
bool csvPreferDayFirst(Map<String, dynamic> settings, String? locale) {
  switch (dateOrderOf(settings)) {
    case DateOrder.dayMonthYear:
      return true;
    case DateOrder.monthDayYear:
      return false;
    case DateOrder.localeDefault:
      try {
        return (DateFormat.yMd(locale).pattern ?? "").startsWith("d");
      } catch (e) {
        return false;
      }
  }
}

const String csvImportHelpLink =
    "https://cashcaval.cvjd.me/faq.html#import-csv-data";

/// Holds the date column of a CSV import and the user's date pattern. The
/// Date Format card and sheet listen to it; the import reads [userPattern]
/// and [guess] from it.
class CsvDateFormatController extends ChangeNotifier {
  CsvDateFormatController({
    required List<String> values,
    this.preferDayFirst = false,
    this.locale,
  }) : _values = values {
    _guess = guessCsvDateFormat(
      _values,
      preferDayFirst: preferDayFirst,
      locale: locale,
    );
  }

  final bool preferDayFirst;
  final String? locale;
  List<String> _values;
  CsvDateFormatGuess? _guess;
  String _userPattern = "";

  /// The pattern Cashcaval worked out from the column, or null when none fits.
  CsvDateFormatGuess? get guess => _guess;

  /// The pattern the user entered; empty when none was entered.
  String get userPattern => _userPattern;

  /// The first non-empty date of the column.
  String get firstValue {
    for (String value in _values) {
      String cleaned = cleanCsvDate(value);
      if (cleaned.isNotEmpty) return cleaned;
    }
    return "";
  }

  /// Replaces the column, after the Date column is assigned to another
  /// header, and works out its pattern again.
  void setValues(List<String> values) {
    _values = values;
    _guess = guessCsvDateFormat(
      _values,
      preferDayFirst: preferDayFirst,
      locale: locale,
    );
    notifyListeners();
  }

  void setUserPattern(String pattern) {
    if (pattern == _userPattern) return;
    _userPattern = pattern;
    notifyListeners();
  }

  /// Parses [value] the way the import will.
  DateTime? parse(String value) => parseCsvDate(
    value,
    userPattern: _userPattern,
    guess: _guess,
    locale: locale,
  );

  DateTime? get parsedFirstValue => parse(firstValue);

  CsvDateFormatState get state => csvDateFormatState(
    firstValue: firstValue,
    userPattern: _userPattern,
    guess: _guess,
    locale: locale,
  );

  /// Counts the non-empty dates the import cannot read.
  int get unreadableCount => _values
      .where((value) => cleanCsvDate(value).isNotEmpty && parse(value) == null)
      .length;
}

Color csvDateStateColor(BuildContext context, CsvDateFormatState state) {
  switch (state) {
    case CsvDateFormatState.guessed:
      return getColor(context, "starYellow");
    case CsvDateFormatState.valid:
      return getColor(context, "incomeAmount");
    case CsvDateFormatState.invalid:
      return getColor(context, "expenseAmount");
  }
}

/// Formats a parsed CSV date for the card, or "???" when it is null.
String csvParsedDateLabel(DateTime? date) {
  if (date == null) return "???";
  return getWordedDateShort(date, includeYear: true, showTodayTomorrow: false) +
      " " +
      getWordedTime(null, date);
}

/// The first date of the column, an arrow and the parsed result, coloured by
/// [CsvDateFormatState].
class CsvDateSampleRow extends StatelessWidget {
  const CsvDateSampleRow({required this.controller, super.key});
  final CsvDateFormatController controller;

  @override
  Widget build(BuildContext context) {
    CsvDateFormatState state = controller.state;
    Color stateColor = csvDateStateColor(context, state);
    String parsedText = csvParsedDateLabel(controller.parsedFirstValue);
    return Row(
      children: [
        Expanded(
          child: OutlinedContainer(
            borderRadius: 10,
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 8,
                vertical: 8,
              ),
              child: TextFont(
                key: ValueKey("csv-date-sample"),
                text: controller.firstValue,
                fontSize: 15,
                textAlign: TextAlign.center,
                maxLines: 2,
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 8),
          child: Icon(
            appStateSettings["outlinedIcons"]
                ? Icons.arrow_forward_outlined
                : Icons.arrow_forward_rounded,
          ),
        ),
        Expanded(
          child: AnimatedContainer(
            key: ValueKey("csv-date-result"),
            duration: Duration(milliseconds: 250),
            decoration: BoxDecoration(
              color: stateColor.withValues(alpha: 0.25),
              border: Border.all(color: stateColor, width: 2),
              borderRadius: BorderRadiusDirectional.circular(10),
            ),
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 8,
              vertical: 8,
            ),
            child: TextFont(
              text: parsedText,
              fontSize: 15,
              textAlign: TextAlign.center,
              maxLines: 2,
            ),
          ),
        ),
      ],
    );
  }
}

/// The Date Format card of the Assign Columns sheet. Tapping it opens
/// [CsvDateFormatSheet].
class CsvDateFormatCard extends StatelessWidget {
  const CsvDateFormatCard({
    required this.controller,
    required this.color,
    super.key,
  });
  final CsvDateFormatController controller;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      color: color,
      borderRadius: 10,
      onTap: () => openBottomSheet(
        context,
        CsvDateFormatSheet(controller: controller),
        popupWithKeyboard: true,
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          vertical: 10,
          horizontal: 15,
        ),
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFont(text: "date-format".tr(), fontSize: 15),
              SizedBox(height: 8),
              CsvDateSampleRow(controller: controller),
            ],
          ),
        ),
      ),
    );
  }
}

/// Lets the user enter the pattern of the CSV's dates, with the first date
/// and its parsed result, and asks them to check a pattern Cashcaval worked out.
class CsvDateFormatSheet extends StatelessWidget {
  const CsvDateFormatSheet({required this.controller, super.key});
  final CsvDateFormatController controller;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "date-format".tr(),
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          CsvDateFormatState state = controller.state;
          int unreadable = controller.unreadableCount;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFont(
                text: "csv-date-format-description".tr(
                  namedArgs: {"app": globalAppName},
                ),
                fontSize: 15,
                maxLines: 10,
              ),
              SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextFont(
                      text: "example".tr() + " " + "dd/MM/yyyy HH:mm",
                      fontSize: 15,
                      maxLines: 2,
                    ),
                  ),
                  Tappable(
                    borderRadius: 8,
                    onTap: () => openUrl(csvImportHelpLink),
                    child: Padding(
                      padding: const EdgeInsetsDirectional.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      child: TextFont(
                        text: "learn-more".tr(),
                        fontSize: 15,
                        textColor: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
                ],
              ),
              TextFont(
                text: "csv-date-format-legend".tr(),
                fontSize: 13,
                maxLines: 5,
                textColor: getColor(context, "textLight"),
              ),
              SizedBox(height: 12),
              CsvDateSampleRow(controller: controller),
              SizedBox(height: 12),
              TextInput(
                key: ValueKey("csv-date-pattern"),
                labelText: controller.guess?.pattern ?? "dd/MM/yyyy",
                initialValue: controller.userPattern,
                padding: EdgeInsetsDirectional.zero,
                autocorrect: false,
                textCapitalization: TextCapitalization.none,
                onChanged: controller.setUserPattern,
              ),
              if (unreadable > 0)
                Padding(
                  padding: const EdgeInsetsDirectional.only(top: 10),
                  child: TextFont(
                    text: "csv-dates-not-matching".tr(
                      namedArgs: {"count": unreadable.toString()},
                    ),
                    fontSize: 14,
                    maxLines: 5,
                    textColor: getColor(context, "expenseAmount"),
                  ),
                ),
              if (state == CsvDateFormatState.guessed)
                StatusBox(
                  key: ValueKey("csv-date-verify"),
                  padding: EdgeInsetsDirectional.only(top: 15),
                  color: getColor(context, "warningOrange"),
                  smallIcon: appStateSettings["outlinedIcons"]
                      ? Icons.warning_outlined
                      : Icons.warning_rounded,
                  title: "verify-date-format".tr(),
                  description:
                      "verify-date-format-description".tr(
                        namedArgs: {"app": globalAppName},
                      ) +
                      (controller.guess?.ambiguous == true
                          ? " " + "csv-date-format-ambiguous".tr()
                          : ""),
                ),
            ],
          );
        },
      ),
    );
  }
}
