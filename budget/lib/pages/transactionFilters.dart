import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/addObjectivePage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:budget/widgets/accountPicker.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/widgets/iconButtonScaled.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/selectCategory.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:budget/colors.dart';
import 'package:provider/provider.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/widgets/noteLabelWidgets.dart' show LabelFilterRow;
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/amountRangeSlider.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:budget/widgets/watchAllWallets.dart' show hasExternalAccounts;

class SearchFilters {
  SearchFilters({
    this.walletPks = const [],
    this.categoryPks = const [],
    this.subcategoryPks = const [],
    this.budgetPks = const [],
    this.excludedBudgetPks = const [],
    this.objectivePks = const [],
    this.objectiveLoanPks = const [],
    this.expenseIncome = const [],
    this.positiveCashFlow, //Similar to isIncome, but includes anything that is positive amount (loans)
    this.paidStatus = const [],
    this.transactionTypes = const [],
    this.budgetTransactionFilters = const [],
    // this.reoccurence,
    this.methodAdded = const [],
    this.tagPks = const [],
    this.personPks = const [],
    this.linkedToBank,
    this.amountRange,
    this.dateTimeRange,
    this.searchQuery,
    this.titleContains,
    this.noteContains,
  }) {
    walletPks = this.walletPks.isEmpty ? [] : this.walletPks;
    categoryPks = this.categoryPks.isEmpty ? [] : this.categoryPks;
    subcategoryPks =
        this.subcategoryPks?.isEmpty == true ? [] : this.subcategoryPks;
    budgetPks = this.budgetPks.isEmpty ? [] : this.budgetPks;
    excludedBudgetPks =
        this.excludedBudgetPks.isEmpty ? [] : this.excludedBudgetPks;
    objectivePks = this.objectivePks.isEmpty ? [] : this.objectivePks;
    objectiveLoanPks =
        this.objectiveLoanPks.isEmpty ? [] : this.objectiveLoanPks;
    expenseIncome = this.expenseIncome.isEmpty ? [] : this.expenseIncome;
    positiveCashFlow = this.positiveCashFlow;
    paidStatus = this.paidStatus.isEmpty ? [] : this.paidStatus;
    transactionTypes =
        this.transactionTypes.isEmpty ? [] : this.transactionTypes;
    budgetTransactionFilters = this.budgetTransactionFilters.isEmpty
        ? []
        : this.budgetTransactionFilters;
    // reoccurence = [];
    methodAdded = this.methodAdded.isEmpty ? [] : this.methodAdded;
    tagPks = this.tagPks.isEmpty ? [] : this.tagPks;
    personPks = this.personPks.isEmpty ? [] : this.personPks;
  }
  //if the value is empty, it means all/ignore
  // think of it, if the tag is added it will be considered in the search
  List<String> walletPks;
  List<String> categoryPks;
  List<String>?
      subcategoryPks; // if this is null, it means any transaction WITHOUT a subcategory (blank list means all)
  List<String?> budgetPks;
  List<String> excludedBudgetPks;
  List<String?> objectivePks;
  List<String?> objectiveLoanPks;
  List<ExpenseIncome> expenseIncome;
  bool? positiveCashFlow;
  List<PaidStatus> paidStatus;
  List<TransactionSpecialType?> transactionTypes;
  List<BudgetTransactionFilters> budgetTransactionFilters;
  // List<BudgetReoccurence> reoccurence;
  List<MethodAdded?> methodAdded;
  // Transactions with any of these tags.
  List<String> tagPks;
  // Transactions with any of these people. A transaction must match the tags and the people both.
  List<String> personPks;
  // Transactions with a linked bank row, or those that a bank row could be linked to and isn't. Null for all.
  bool? linkedToBank;
  RangeValues? amountRange;
  DateTimeRange? dateTimeRange;
  String? searchQuery;
  String? titleContains;
  String? noteContains;

  /// A copy that stays as it is when this one changes.
  SearchFilters copy() => SearchFilters(
        walletPks: List.of(walletPks),
        categoryPks: List.of(categoryPks),
        subcategoryPks: subcategoryPks == null ? null : List.of(subcategoryPks!),
        budgetPks: List.of(budgetPks),
        excludedBudgetPks: List.of(excludedBudgetPks),
        objectivePks: List.of(objectivePks),
        objectiveLoanPks: List.of(objectiveLoanPks),
        expenseIncome: List.of(expenseIncome),
        positiveCashFlow: positiveCashFlow,
        paidStatus: List.of(paidStatus),
        transactionTypes: List.of(transactionTypes),
        budgetTransactionFilters: List.of(budgetTransactionFilters),
        methodAdded: List.of(methodAdded),
        tagPks: List.of(tagPks),
        personPks: List.of(personPks),
        linkedToBank: linkedToBank,
        amountRange: amountRange,
        dateTimeRange: dateTimeRange,
        searchQuery: searchQuery,
        titleContains: titleContains,
        noteContains: noteContains,
      );

  SearchFilters copyWith({
    List<String>? walletPks,
    List<String>? categoryPks,
    List<String>? subcategoryPks,
    List<String?>? budgetPks,
    List<String>? excludedBudgetPks,
    List<String?>? objectivePks,
    List<String?>? objectiveLoanPks,
    List<ExpenseIncome>? expenseIncome,
    bool? positiveCashFlow,
    List<PaidStatus>? paidStatus,
    List<TransactionSpecialType?>? transactionTypes,
    List<BudgetTransactionFilters>? budgetTransactionFilters,
    List<MethodAdded>? methodAdded,
    List<String>? tagPks,
    List<String>? personPks,
    RangeValues? amountRange,
    DateTimeRange? dateTimeRange,
    bool forceSetDateTimeRange = false,
    String? searchQuery,
    String? titleContains,
    String? noteContains,
  }) {
    return SearchFilters(
      walletPks: walletPks ?? this.walletPks,
      categoryPks: categoryPks ?? this.categoryPks,
      subcategoryPks: subcategoryPks ?? this.subcategoryPks,
      budgetPks: budgetPks ?? this.budgetPks,
      excludedBudgetPks: excludedBudgetPks ?? this.excludedBudgetPks,
      objectivePks: objectivePks ?? this.objectivePks,
      objectiveLoanPks: objectiveLoanPks ?? this.objectiveLoanPks,
      expenseIncome: expenseIncome ?? this.expenseIncome,
      positiveCashFlow: positiveCashFlow,
      paidStatus: paidStatus ?? this.paidStatus,
      transactionTypes: transactionTypes ?? this.transactionTypes,
      budgetTransactionFilters:
          budgetTransactionFilters ?? this.budgetTransactionFilters,
      methodAdded: methodAdded ?? this.methodAdded,
      tagPks: tagPks ?? this.tagPks,
      personPks: personPks ?? this.personPks,
      linkedToBank: this.linkedToBank,
      amountRange: amountRange ?? this.amountRange,
      dateTimeRange: forceSetDateTimeRange == true
          ? dateTimeRange
          : (dateTimeRange ?? this.dateTimeRange),
      searchQuery: searchQuery ?? this.searchQuery,
      titleContains: titleContains ?? this.titleContains,
      noteContains: noteContains ?? this.noteContains,
    );
  }

  clearSearchFilters() {
    walletPks = [];
    categoryPks = [];
    subcategoryPks = [];
    budgetPks = [];
    excludedBudgetPks = [];
    objectivePks = [];
    objectiveLoanPks = [];
    expenseIncome = [];
    positiveCashFlow = null;
    paidStatus = [];
    transactionTypes = [];
    budgetTransactionFilters = [];
    // reoccurence = [];
    methodAdded = [];
    tagPks = [];
    personPks = [];
    linkedToBank = null;
    amountRange = null;
    dateTimeRange = null;
    searchQuery = null;
    titleContains = null;
    noteContains = null;
  }

  bool isClear({bool? ignoreDateTimeRange, bool? ignoreSearchQuery}) {
    if (walletPks.isEmpty &&
        categoryPks.isEmpty &&
        subcategoryPks?.isEmpty == true &&
        budgetPks.isEmpty &&
        excludedBudgetPks.isEmpty &&
        objectivePks.isEmpty &&
        objectiveLoanPks.isEmpty &&
        expenseIncome.isEmpty &&
        positiveCashFlow == null &&
        paidStatus.isEmpty &&
        transactionTypes.isEmpty &&
        budgetTransactionFilters.isEmpty &&
        // reoccurence == [] &&
        methodAdded.isEmpty &&
        tagPks.isEmpty &&
        personPks.isEmpty &&
        linkedToBank == null &&
        amountRange == null &&
        (ignoreDateTimeRange == true || dateTimeRange == null) &&
        (ignoreSearchQuery == true || searchQuery == null) &&
        titleContains == null &&
        noteContains == null)
      return true;
    else
      return false;
  }

  void loadFilterString(String? filterString,
      {bool skipDateTimeRange = false, bool skipSearchQuery = false}) {
    if (filterString == null) return;
    List<String> filterElements = filterString.split(":-:");
    clearSearchFilters();

    for (int i = 0; i < filterElements.length; i += 2) {
      if (i >= filterElements.length - 1) break;
      String? key = nullIfIndexOutOfRange(filterElements, i);
      String? value = nullIfIndexOutOfRange(filterElements, i + 1);
      if (key == null || value == null) break;
      try {
        switch (key) {
          case 'walletPks':
            walletPks.add(value);
            break;
          case 'categoryPks':
            categoryPks.add(value);
            break;
          case 'subcategoryPks':
            if (value == "null") {
              subcategoryPks = null;
            } else {
              subcategoryPks?.add(value);
            }
            break;
          case 'budgetPks':
            if (value == "null") {
              budgetPks.add(null);
            } else {
              budgetPks.add(value);
            }
            break;
          case 'excludedBudgetPks':
            excludedBudgetPks.add(value);
            break;
          case 'objectivePks':
            if (value == "null") {
              objectivePks.add(null);
            } else {
              objectivePks.add(value);
            }
            break;
          case 'objectiveLoanPks':
            if (value == "null") {
              objectiveLoanPks.add(null);
            } else {
              objectiveLoanPks.add(value);
            }
            break;
          case 'expenseIncome':
            expenseIncome.add(ExpenseIncome.values[int.parse(value)]);
            break;
          case 'positiveCashFlow':
            if (value == "null") {
              positiveCashFlow = null;
            } else {
              positiveCashFlow = bool.parse(value);
            }
            break;
          case 'paidStatus':
            paidStatus.add(PaidStatus.values[int.parse(value)]);
            break;
          case 'transactionTypes':
            if (value == "null") {
              transactionTypes.add(null);
            } else {
              transactionTypes
                  .add(TransactionSpecialType.values[int.parse(value)]);
            }
            break;
          case 'budgetTransactionFilters':
            budgetTransactionFilters
                .add(BudgetTransactionFilters.values[int.parse(value)]);
            break;
          case 'methodAdded':
            methodAdded.add(MethodAdded.values[int.parse(value)]);
            break;
          case 'tagPks':
            tagPks.add(value);
            break;
          case 'personPks':
            personPks.add(value);
            break;
          case 'linkedToBank':
            linkedToBank = bool.tryParse(value);
            break;
          case 'amountRange':
            if (value == "null") {
              amountRange = null;
            } else {
              value = value.replaceAll("RangeValues(", "");
              value = value.replaceAll(")", "");
              List<String> rangeValues = value.split(", ");
              amountRange = RangeValues(
                double.parse(rangeValues[0]),
                double.parse(rangeValues[1]),
              );
            }
            break;
          case 'dateTimeRange':
            if (value == "null" || skipDateTimeRange) {
              dateTimeRange = null;
            } else {
              List<String> dateValues = value.split(" - ");
              dateTimeRange = DateTimeRange(
                start: DateTime.parse(dateValues[0]),
                end: DateTime.parse(dateValues[1]),
              );
            }
            break;
          case 'searchQuery':
            if (value == "null" || value.trim() == "" || skipSearchQuery) {
              searchQuery = null;
            } else {
              searchQuery = value;
            }
            break;
          case 'titleContains':
            if (value == "null" || value.trim() == "") {
              titleContains = null;
            } else {
              titleContains = value;
            }
            break;
          case 'noteContains':
            if (value == "null" || value.trim() == "") {
              noteContains = null;
            } else {
              noteContains = value;
            }
            break;
          default:
            break;
        }
      } catch (e) {
        print(
          "Error loading filter string " + key.toString() + ": " + e.runtimeType.toString(),
        );
      }
    }
  }

  String getFilterString() {
    String outString = "";
    for (String element in walletPks) {
      outString += "walletPks:-:" + element + ":-:";
    }
    for (String element in categoryPks) {
      outString += "categoryPks:-:" + element + ":-:";
    }
    for (String element in subcategoryPks ?? []) {
      outString += "subcategoryPks:-:" + element + ":-:";
    }
    if (subcategoryPks == null) {
      outString += "subcategoryPks:-:" + "null" + ":-:";
    }
    for (String? element in budgetPks) {
      outString += "budgetPks:-:" + element.toString() + ":-:";
    }
    for (String? element in excludedBudgetPks) {
      outString += "excludedBudgetPks:-:" + element.toString() + ":-:";
    }
    for (String? element in objectivePks) {
      outString += "objectivePks:-:" + element.toString() + ":-:";
    }
    for (String? element in objectiveLoanPks) {
      outString += "objectiveLoanPks:-:" + element.toString() + ":-:";
    }
    for (ExpenseIncome element in expenseIncome) {
      outString += "expenseIncome:-:" + (element.index).toString() + ":-:";
    }
    outString += "positiveCashFlow:-:" + positiveCashFlow.toString() + ":-:";
    for (PaidStatus element in paidStatus) {
      outString += "paidStatus:-:" + (element.index).toString() + ":-:";
    }
    for (TransactionSpecialType? element in transactionTypes) {
      outString +=
          "transactionTypes:-:" + (element?.index ?? null).toString() + ":-:";
    }
    for (BudgetTransactionFilters element in budgetTransactionFilters) {
      outString +=
          "budgetTransactionFilters:-:" + (element.index).toString() + ":-:";
    }
    for (MethodAdded? element in methodAdded) {
      outString +=
          "methodAdded:-:" + (element?.index ?? null).toString() + ":-:";
    }
    for (String element in tagPks) {
      outString += "tagPks:-:" + element + ":-:";
    }
    for (String element in personPks) {
      outString += "personPks:-:" + element + ":-:";
    }
    if (linkedToBank != null) {
      outString += "linkedToBank:-:" + linkedToBank.toString() + ":-:";
    }
    outString += "amountRange:-:" + amountRange.toString() + ":-:";
    outString += "dateTimeRange:-:" + dateTimeRange.toString() + ":-:";
    outString += "searchQuery:-:" + searchQuery.toString() + ":-:";
    outString += "titleContains:-:" + titleContains.toString() + ":-:";
    outString += "noteContains:-:" + noteContains.toString() + ":-:";
    //print(outString);
    return outString;
  }
}

(double, double)? parseSearchQueryForAmountText(String searchQuery) {
  final String query = searchQuery.trim();
  final double? number = double.tryParse(query)?.abs();

  if (number == null) return null;

  final bool isWholeNumber = query.contains(getDecimalSeparator()) == false;
  final double lowerBound;
  final double upperBound;

  if (isWholeNumber) {
    lowerBound = number.toInt().toDouble();
    upperBound = number.toInt().toDouble() + 1;
  } else {
    final int decimalPlaces = query.split('.')[1].length;
    final double step = 1 / pow(10, decimalPlaces);
    lowerBound = number;
    upperBound = number + step;
  }

  return (lowerBound, upperBound);
}

ParsedDateTimeQuery? parseSearchQueryForDateTimeText(String searchQuery) {
  ParsedDateTimeQuery parsed = ParsedDateTimeQuery();
  final List<String> words = foldForSearch(searchQuery).split(' ');
  final List<String> monthNames =
      localizedMonthNames.map(foldForSearch).toList();
  for (String word in words) {
    if (monthNames.contains(word)) {
      parsed.month = monthNames.indexOf(word) + 1;
    } else {
      int? intNumber = int.tryParse(word);
      if (intNumber != null) {
        if (intNumber >= 1 && intNumber <= 31) {
          parsed.day = intNumber;
        } else if (intNumber >= 1000 && intNumber <= 9999) {
          parsed.year = intNumber;
        }
      }
    }
  }
  // Require a month name to start a successful parse
  if (parsed.month == null) return null;

  return parsed;
}

class ParsedDateTimeQuery {
  int? year;
  int? day;
  int? month;
  ParsedDateTimeQuery({this.year, this.day, this.month});

  @override
  String toString() {
    final yearStr = year != null ? 'Year: $year' : 'null';
    final monthStr = month != null ? 'Month: $month' : 'null';
    final dayStr = day != null ? 'Day: $day' : 'null';

    return '$yearStr, $monthStr, $dayStr';
  }

  String formatDate(String locale) {
    final now = DateTime.now();

    int? finalYear = year ?? now.year;
    int? finalMonth = month ?? 1;
    int? finalDay = day ?? 1;

    DateTime date = DateTime(finalYear, finalMonth, finalDay);
    DateFormat formatter;

    if (year != null && month != null && day != null) {
      formatter = DateFormat.yMMMMd(locale);
    } else if (year != null && month != null) {
      formatter = DateFormat.yMMMM(locale);
    } else if (year != null && day != null) {
      // This should never happen, since a month should always be required
      formatter = DateFormat.yMd(locale);
    } else if (month != null && day != null) {
      formatter = DateFormat.MMMMd(locale);
    } else if (year != null) {
      formatter = DateFormat.y(locale);
    } else if (month != null) {
      formatter = DateFormat.MMMM(locale);
    } else if (day != null) {
      formatter = DateFormat.d(locale);
    } else {
      return "";
    }

    return formatter.format(date);
  }
}

// We need to create separate date time ranges because doing something like
// dayExpression = dateTime.day.equals(day);
// Won't work as data stored directly in the database uses different time zone
List<DateTimeRange> createDateTimeRanges(ParsedDateTimeQuery? parsed) {
  if (parsed == null) return [];
  List<DateTimeRange> ranges = [];

  int? year = parsed.year;
  int? month = parsed.month;
  int? day = parsed.day;

  if (year != null) {
    if (month != null) {
      if (day != null) {
        // Exact date
        final startDate = DateTime(year, month, day);
        final endDate =
            DateTime(year, month, day + 1).subtract(Duration(milliseconds: 1));
        ranges.add(DateTimeRange(start: startDate, end: endDate));
      } else {
        // Full month
        final startDate = DateTime(year, month, 1);
        final endDate = DateTime(year, month + 1, 1);
        ranges.add(DateTimeRange(start: startDate, end: endDate));
      }
    } else {
      // Full year
      final startDate = DateTime(year, 1, 1);
      final endDate = DateTime(year + 1, 1, 1);
      ranges.add(DateTimeRange(start: startDate, end: endDate));
    }
  } else if (month != null) {
    final startDate = DateTime.now();
    if (day != null) {
      // No year, month provided, day is not null
      for (int i = -200; i < 100; i++) {
        final rangeStart = DateTime(startDate.year + i, month, day);
        final rangeEnd = DateTime(startDate.year + i, month, day + 1)
            .subtract(Duration(milliseconds: 1));
        ranges.add(DateTimeRange(start: rangeStart, end: rangeEnd));
      }
    } else {
      // No year, month provided, day is null
      for (int i = -200; i < 100; i++) {
        final rangeStart = DateTime(startDate.year + i, month, 1);
        final rangeEnd = DateTime(startDate.year + i, month + 1, 0);
        ranges.add(DateTimeRange(start: rangeStart, end: rangeEnd));
      }
    }
  }

  return ranges;
}

class HighlightStringInList extends TextEditingController {
  final Pattern pattern;

  HighlightStringInList({String? initialText})
      : pattern = RegExp(r'\b[^,]+(?=|$)') {
    this.text = initialText ?? '';
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (text.contains(", ") == false) return TextSpan(style: style, text: text);
    List<InlineSpan> children = [];
    text.splitMapJoin(
      pattern,
      onMatch: (Match match) {
        children.add(
          TextSpan(
            text: match[0] ?? "",
            style: TextStyle(
              color: Theme.of(context).colorScheme.onPrimary,
              backgroundColor: dynamicPastel(
                context,
                Theme.of(context).colorScheme.primary.withOpacity(0.5),
                inverse: true,
                amountDark: 0.1,
                amountLight: 0.25,
              ),
            ),
          ),
        );
        return match[0] ?? "";
      },
      onNonMatch: (String text) {
        children.add(TextSpan(text: text, style: style));
        return text;
      },
    );
    return TextSpan(style: style, children: children);
  }
}

class TransactionFiltersSelection extends StatefulWidget {
  const TransactionFiltersSelection(
      {required this.searchFilters,
      required this.setSearchFilters,
      required this.clearSearchFilters,
      super.key});

  final SearchFilters searchFilters;
  final Function(SearchFilters searchFilters) setSearchFilters;
  final Function() clearSearchFilters;

  @override
  State<TransactionFiltersSelection> createState() =>
      _TransactionFiltersSelectionState();
}

class _TransactionFiltersSelectionState
    extends State<TransactionFiltersSelection> {
  late SearchFilters selectedFilters = widget.searchFilters;
  late ScrollController titleContainsScrollController = ScrollController();
  late TextEditingController titleContainsController = HighlightStringInList(
    initialText: selectedFilters.titleContains,
  );

  void setSearchFilters() {
    widget.setSearchFilters(selectedFilters);
    setState(() {});
  }

  @override
  void dispose() {
    titleContainsController.dispose();
    titleContainsScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SelectCategory(
          horizontalList: true,
          showSelectedAllCategoriesIfNoneSelected: true,
          addButton: false,
          selectedCategories: selectedFilters.categoryPks,
          setSelectedCategories: (List<String>? categories) async {
            selectedFilters.categoryPks = categories ?? [];
            if (selectedFilters.categoryPks.length <= 0)
              selectedFilters.subcategoryPks = [];

            // Remove any subcategories that are selected that no longer
            // have the primary category selected
            for (String subCategoryPk in ([
              ...selectedFilters.subcategoryPks ?? []
            ])) {
              TransactionCategory subCategory =
                  await database.getCategoryInstance(subCategoryPk);
              if ((categories ?? []).contains(subCategory.mainCategoryPk) ==
                  false) {
                (selectedFilters.subcategoryPks ?? []).remove(subCategoryPk);
              }
            }

            setSearchFilters();
          },
        ),
        SelectCategory(
          horizontalList: true,
          showSelectedAllCategoriesIfNoneSelected: true,
          addButton: false,
          selectedCategories: selectedFilters.subcategoryPks,
          setSelectedCategories: (List<String>? categories) {
            selectedFilters.subcategoryPks = categories ?? [];
            setSearchFilters();
          },
          mainCategoryPks: selectedFilters.categoryPks,
          forceSelectAllToFalse: selectedFilters.subcategoryPks == null,
          header: [
            SelectedCategoryHorizontalExtraButton(
              label: "none".tr(),
              onTap: () {
                selectedFilters.subcategoryPks = null;
                setSearchFilters();
              },
              isOutlined: selectedFilters.subcategoryPks == null,
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.block_outlined
                  : Icons.block_rounded,
            ),
          ],
        ),
        TabStreamBuilder<RangeValues>(
          stream: database.getHighestLowestAmount(
            SearchFilters(
              dateTimeRange: selectedFilters.dateTimeRange,
            ),
          ),
          builder: ((context, snapshot) {
            if (snapshot.hasData) {
              RangeValues rangeLimit = RangeValues(
                  (snapshot.data?.start ?? -0.00000001),
                  (snapshot.data?.end ?? 0.00000001));
              if ((selectedFilters.amountRange?.start ?? 0) <
                      rangeLimit.start ||
                  (selectedFilters.amountRange?.end ?? 0) > rangeLimit.end) {
                selectedFilters.amountRange = rangeLimit;
              }
              if (selectedFilters.amountRange?.end == rangeLimit.end &&
                  selectedFilters.amountRange?.start == rangeLimit.start) {
                selectedFilters.amountRange = null;
              }
              return AmountRangeSlider(
                rangeLimit: rangeLimit,
                initialRange: selectedFilters.amountRange,
                onChange: (RangeValues rangeValue) {
                  if (rangeLimit == rangeValue)
                    selectedFilters.amountRange = null;
                  else
                    selectedFilters.amountRange = rangeValue;
                },
              );
            }
            return SizedBox.shrink();
          }),
        ),
        SizedBox(height: 10),
        SelectChips(
          items: ExpenseIncome.values,
          getLabel: (ExpenseIncome item) {
            return item == ExpenseIncome.expense
                ? "expense".tr()
                : item == ExpenseIncome.income
                    ? "income".tr()
                    : "";
          },
          getCustomBorderColor: (ExpenseIncome item) {
            Color? customBorderColor;
            if (item == ExpenseIncome.expense) {
              customBorderColor = getColor(context, "expenseAmount");
            } else if (item == ExpenseIncome.income) {
              customBorderColor = getColor(context, "incomeAmount");
            }
            if (customBorderColor == null) return null;
            return dynamicPastel(
              context,
              lightenPastel(customBorderColor, amount: 0.3),
              amount: 0.4,
            );
          },
          onSelected: (ExpenseIncome item) {
            if (selectedFilters.expenseIncome.contains(item)) {
              selectedFilters.expenseIncome.remove(item);
            } else {
              selectedFilters.expenseIncome.add(item);
            }
            setSearchFilters();
          },
          getSelected: (ExpenseIncome item) {
            return selectedFilters.expenseIncome.contains(item);
          },
        ),
        SelectChips(
          items: [null, ...TransactionSpecialType.values],
          getLabel: (TransactionSpecialType? item) {
            return transactionTypeDisplayToEnum[item]
                    ?.toString()
                    .toLowerCase()
                    .tr() ??
                "";
          },
          getCustomBorderColor: (TransactionSpecialType? item) {
            Color? customBorderColor;
            if (item == TransactionSpecialType.credit) {
              customBorderColor = getColor(context, "unPaidUpcoming");
            } else if (item == TransactionSpecialType.debt) {
              customBorderColor = getColor(context, "unPaidOverdue");
            }
            if (customBorderColor == null) return null;
            return dynamicPastel(
              context,
              lightenPastel(customBorderColor, amount: 0.3),
              amount: 0.4,
            );
          },
          onSelected: (TransactionSpecialType? item) {
            if (selectedFilters.transactionTypes.contains(item)) {
              selectedFilters.transactionTypes.remove(item);
            } else {
              selectedFilters.transactionTypes.add(item);
            }
            setSearchFilters();
          },
          getSelected: (TransactionSpecialType? item) {
            return selectedFilters.transactionTypes.contains(item);
          },
        ),
        SelectChips(
          items: PaidStatus.values,
          getLabel: (PaidStatus item) {
            return item == PaidStatus.paid
                ? "paid".tr()
                : item == PaidStatus.notPaid
                    ? "not-paid".tr()
                    : item == PaidStatus.skipped
                        ? "skipped".tr()
                        : "";
          },
          onSelected: (PaidStatus item) {
            if (selectedFilters.paidStatus.contains(item)) {
              selectedFilters.paidStatus.remove(item);
            } else {
              selectedFilters.paidStatus.add(item);
            }
            setSearchFilters();
          },
          getSelected: (PaidStatus item) {
            return selectedFilters.paidStatus.contains(item);
          },
        ),
        if (appStateSettings["showMethodAdded"] == true)
          TabStreamBuilder<List<MethodAdded?>>(
            stream: database.watchAllDistinctMethodAdded(),
            builder: (context, snapshot) {
              if (snapshot.data == null || (snapshot.data?.length ?? 0) <= 1)
                return SizedBox.shrink();
              List<MethodAdded?> possibleMethodAdded = snapshot.data ?? [];
              return SelectChips(
                items: possibleMethodAdded,
                getLabel: (MethodAdded? item) {
                  return item?.name.capitalizeFirst ?? "default".tr();
                },
                onSelected: (MethodAdded? item) {
                  if (selectedFilters.methodAdded.contains(item)) {
                    selectedFilters.methodAdded.remove(item);
                  } else {
                    selectedFilters.methodAdded.add(item);
                  }
                  setSearchFilters();
                },
                getSelected: (MethodAdded? item) {
                  return selectedFilters.methodAdded.contains(item);
                },
              );
            },
          ),

        AccountChips(
          accounts: Provider.of<AllWallets>(context).list,
          multiSelect: true,
          canEdit: true,
          getSelected: (TransactionWallet? item) {
            return selectedFilters.walletPks.contains(item?.walletPk);
          },
          onSelected: (TransactionWallet? item) {
            if (item == null) return;
            if (selectedFilters.walletPks.contains(item.walletPk)) {
              selectedFilters.walletPks.remove(item.walletPk);
            } else {
              selectedFilters.walletPks.add(item.walletPk);
            }
            setSearchFilters();
          },
          bankRow: !hasExternalAccounts(context)
              ? null
              : BankRowChoice(
                  linked: selectedFilters.linkedToBank,
                  onChanged: (linked) {
                    selectedFilters.linkedToBank = linked;
                    setSearchFilters();
                  },
                ),
        ),

        TabStreamBuilder<List<Budget>>(
          stream: database.watchAllAddableBudgets(),
          builder: (context, snapshot) {
            if (snapshot.data != null && snapshot.data!.length <= 0)
              return SizedBox.shrink();
            if (snapshot.hasData) {
              return Column(
                children: [
                  // SelectChips(
                  //   items: <BudgetTransactionFilters>[
                  //     BudgetTransactionFilters.addedToOtherBudget,
                  //     ...(appStateSettings["sharedBudgets"]
                  //         ? [BudgetTransactionFilters.sharedToOtherBudget]
                  //         : []),
                  //   ],
                  //   getLabel: (BudgetTransactionFilters item) {
                  //     return item == BudgetTransactionFilters.addedToOtherBudget
                  //         ? "added-to-other-budgets".tr()
                  //         : item == BudgetTransactionFilters.sharedToOtherBudget
                  //             ? "shared-to-other-budgets".tr()
                  //             : "";
                  //   },
                  //   onSelected: (BudgetTransactionFilters item) {
                  //     if (selectedFilters.budgetTransactionFilters
                  //         .contains(item)) {
                  //       selectedFilters.budgetTransactionFilters.remove(item);
                  //     } else {
                  //       selectedFilters.budgetTransactionFilters.add(item);
                  //     }
                  //     setSearchFilters();
                  //   },
                  //   getSelected: (BudgetTransactionFilters item) {
                  //     return selectedFilters.budgetTransactionFilters
                  //         .contains(item);
                  //   },
                  // ),
                  BrowsableChips(
                    title: "budgets".tr(),
                    items: [null, ...snapshot.data!],
                    onLongPress: (Budget? item) {
                      pushRoute(
                        context,
                        AddBudgetPage(
                          budget: item,
                          routesToPopAfterDelete:
                              RoutesToPopAfterDelete.PreventDelete,
                        ),
                      );
                    },
                    getLabel: (Budget? item) {
                      if (item == null) return "no-budget".tr();
                      return item.name;
                    },
                    onSelected: (Budget? item) {
                      if (selectedFilters.budgetPks.contains(item?.budgetPk)) {
                        selectedFilters.budgetPks.remove(item?.budgetPk);
                      } else {
                        selectedFilters.budgetPks.add(item?.budgetPk);
                      }
                      setSearchFilters();
                    },
                    getSelected: (Budget? item) {
                      return selectedFilters.budgetPks.contains(item?.budgetPk);
                    },
                    getCustomBorderColor: (Budget? item) {
                      if (item == null) return null;
                      return dynamicPastel(
                        context,
                        lightenPastel(
                          HexColor(
                            item.colour,
                            defaultColor: Theme.of(context).colorScheme.primary,
                          ),
                          amount: 0.3,
                        ),
                        amount: 0.4,
                      );
                    },
                  ),
                ],
              );
            } else {
              return SizedBox.shrink();
            }
          },
        ),
        TabStreamBuilder<List<Budget>>(
          stream: database.watchAllExcludedTransactionsBudgetsInUse(),
          builder: (context, snapshot) {
            if (snapshot.data != null && snapshot.data!.length <= 0)
              return SizedBox.shrink();
            if (snapshot.hasData) {
              return Column(
                children: [
                  BrowsableChips(
                    title: "budgets".tr(),
                    items: snapshot.data!,
                    onLongPress: (Budget? item) {
                      pushRoute(
                        context,
                        AddBudgetPage(
                          budget: item,
                          routesToPopAfterDelete:
                              RoutesToPopAfterDelete.PreventDelete,
                        ),
                      );
                    },
                    getLabel: (Budget item) {
                      return "excluded-from".tr() + " " + item.name;
                    },
                    onSelected: (Budget item) {
                      if (selectedFilters.excludedBudgetPks
                          .contains(item.budgetPk)) {
                        selectedFilters.excludedBudgetPks.remove(item.budgetPk);
                      } else {
                        selectedFilters.excludedBudgetPks.add(item.budgetPk);
                      }
                      setSearchFilters();
                    },
                    getSelected: (Budget item) {
                      return selectedFilters.excludedBudgetPks
                          .contains(item.budgetPk);
                    },
                    getCustomBorderColor: (Budget? item) {
                      if (item == null) return null;
                      return dynamicPastel(
                        context,
                        lightenPastel(
                          HexColor(
                            item.colour,
                            defaultColor: Theme.of(context).colorScheme.primary,
                          ),
                          amount: 0.3,
                        ),
                        amount: 0.4,
                      );
                    },
                  ),
                ],
              );
            } else {
              return SizedBox.shrink();
            }
          },
        ),

        TabStreamBuilder<List<Objective>>(
          stream: database.watchAllObjectives(
              objectiveType: ObjectiveType.goal, archivedLast: true),
          builder: (context, snapshot) {
            if (snapshot.data != null && snapshot.data!.length <= 0)
              return SizedBox.shrink();
            if (snapshot.hasData) {
              return BrowsableChips(
                title: "goals".tr(),
                items: [null, ...snapshot.data!],
                onLongPress: (Objective? item) {
                  pushRoute(
                    context,
                    AddObjectivePage(
                      objective: item,
                      routesToPopAfterDelete:
                          RoutesToPopAfterDelete.PreventDelete,
                    ),
                  );
                },
                getLabel: (Objective? item) {
                  if (item == null) return "no-goal".tr();
                  return item.name;
                },
                onSelected: (Objective? item) {
                  if (selectedFilters.objectivePks
                      .contains(item?.objectivePk)) {
                    selectedFilters.objectivePks.remove(item?.objectivePk);
                  } else {
                    selectedFilters.objectivePks.add(item?.objectivePk);
                  }
                  setSearchFilters();
                },
                getSelected: (Objective? item) {
                  return selectedFilters.objectivePks
                      .contains(item?.objectivePk);
                },
                getCustomBorderColor: (Objective? item) {
                  if (item == null) return null;
                  return dynamicPastel(
                    context,
                    lightenPastel(
                      HexColor(
                        item.colour,
                        defaultColor: Theme.of(context).colorScheme.primary,
                      ),
                      amount: 0.3,
                    ),
                    amount: 0.4,
                  );
                },
              );
            } else {
              return SizedBox.shrink();
            }
          },
        ),

        TabStreamBuilder<List<Objective>>(
          stream: database.watchAllObjectives(
              objectiveType: ObjectiveType.loan, archivedLast: true),
          builder: (context, snapshot) {
            if (snapshot.data != null && snapshot.data!.length <= 0)
              return SizedBox.shrink();
            if (snapshot.hasData) {
              return BrowsableChips(
                title: "loans".tr(),
                items: [null, ...snapshot.data!],
                onLongPress: (Objective? item) {
                  pushRoute(
                    context,
                    AddObjectivePage(
                      objective: item,
                      routesToPopAfterDelete:
                          RoutesToPopAfterDelete.PreventDelete,
                      objectiveType: ObjectiveType.loan,
                    ),
                  );
                },
                getLabel: (Objective? item) {
                  if (item == null) return "no-loan".tr();
                  return item.name;
                },
                onSelected: (Objective? item) {
                  if (selectedFilters.objectiveLoanPks
                      .contains(item?.objectivePk)) {
                    selectedFilters.objectiveLoanPks.remove(item?.objectivePk);
                  } else {
                    selectedFilters.objectiveLoanPks.add(item?.objectivePk);
                  }
                  setSearchFilters();
                },
                getSelected: (Objective? item) {
                  return selectedFilters.objectiveLoanPks
                      .contains(item?.objectivePk);
                },
                getCustomBorderColor: (Objective? item) {
                  if (item == null) return null;
                  return dynamicPastel(
                    context,
                    lightenPastel(
                      HexColor(
                        item.colour,
                        defaultColor: Theme.of(context).colorScheme.primary,
                      ),
                      amount: 0.3,
                    ),
                    amount: 0.4,
                  );
                },
              );
            } else {
              return SizedBox.shrink();
            }
          },
        ),
        // SelectChips(
        //   items: MethodAdded.values,
        //   getLabel: (item) {
        //     return item == MethodAdded.csv
        //         ? "CSV"
        //         : item == MethodAdded.shared
        //             ? "Shared"
        //             : item == MethodAdded.email
        //                 ? "Email"
        //                 : "";
        //   },
        //   onSelected: (item) {
        //     if (selectedFilters.methodAdded.contains(item)) {
        //       selectedFilters.methodAdded.remove(item);
        //     } else {
        //       selectedFilters.methodAdded.add(item);
        //     }
        //     setSearchFilters();
        //   },
        //   getSelected: (item) {
        //     return selectedFilters.methodAdded.contains(item);
        //   },
        // ),

        // The tags and the people come last, directly above the text fields.
        if (Provider.of<AllTags>(context).list.isNotEmpty)
          LabelFilterRow(
            kind: LabelKind.tag,
            labels: [
              for (Tag tag in Provider.of<AllTags>(context).list) TagLabel(tag),
            ],
            selectedPks: selectedFilters.tagPks,
            onToggle: (String pk) {
              if (selectedFilters.tagPks.contains(pk)) {
                selectedFilters.tagPks.remove(pk);
              } else {
                selectedFilters.tagPks.add(pk);
              }
              setSearchFilters();
            },
          ),
        if (Provider.of<AllPeople>(context).list.isNotEmpty)
          LabelFilterRow(
            kind: LabelKind.person,
            labels: [
              for (Person person in Provider.of<AllPeople>(context).list)
                PersonLabel(person),
            ],
            selectedPks: selectedFilters.personPks,
            onToggle: (String pk) {
              if (selectedFilters.personPks.contains(pk)) {
                selectedFilters.personPks.remove(pk);
              } else {
                selectedFilters.personPks.add(pk);
              }
              setSearchFilters();
            },
          ),

        SizedBox(height: 5),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 20),
          child: Column(
            children: [
              TitleInput(
                maxLines: 5,
                resizePopupWhenChanged: false,
                titleInputController: titleContainsController,
                titleInputScrollController: titleContainsScrollController,
                padding: EdgeInsetsDirectional.zero,
                setSelectedCategory: (_) {},
                setSelectedSubCategory: (_) {},
                alsoSearchCategories: false,
                setSelectedTitle: (String value) {
                  if (value.trim() == "") {
                    selectedFilters.titleContains = null;
                  } else {
                    selectedFilters.titleContains = value.trim();
                  }
                },
                showCategoryIconForRecommendedTitles: false,
                unfocusWhenRecommendedTapped: false,
                onNewRecommendedTitle: () {},
                onRecommendedTitleTapped:
                    (TransactionAssociatedTitleWithCategory title) async {
                  List<String> splitTitles = titleContainsController.text
                      .trim()
                      .replaceAll(", ", ",")
                      .split(",");
                  if (splitTitles.length <= 0) return;
                  splitTitles.last = title.title.title;
                  titleContainsController.text = splitTitles.join(", ") + ", ";

                  if (titleContainsController.text == "") {
                    selectedFilters.titleContains = null;
                  } else {
                    selectedFilters.titleContains =
                        titleContainsController.text.trim();
                  }

                  // Scroll to the end of the text input
                  titleContainsController.selection =
                      TextSelection.fromPosition(
                    TextPosition(offset: titleContainsController.text.length),
                  );
                  Future.delayed(Duration(milliseconds: 50), () {
                    // delay cannot be zero
                    titleContainsScrollController.animateTo(
                      titleContainsScrollController.position.maxScrollExtent,
                      curve: Curves.easeInOutCubicEmphasized,
                      duration: Duration(milliseconds: 500),
                    );
                  });
                },
                textToSearchFilter: (String text) {
                  return (text.split(",").lastOrNull ?? "").trim();
                },
                getTextToExclude: (String text) {
                  text = text.trim().replaceAll(", ", ",");
                  return (text.split(","));
                },
                handleOnRecommendedTitleTapped: false,
                onSubmitted: (_) {},
                autoFocus: false,
                labelText: "title-contains".tr() + "...",
              ),
              SizedBox(height: 7),
              TextInput(
                maxLines: 5,
                padding: EdgeInsetsDirectional.zero,
                labelText: "notes-contain".tr() + "...",
                onChanged: (value) {
                  if (value.trim() == "") {
                    selectedFilters.noteContains = null;
                  } else {
                    selectedFilters.noteContains = value.trim();
                  }
                },
                initialValue: selectedFilters.noteContains,
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.sticky_note_2_outlined
                    : Icons.sticky_note_2_rounded,
              )
            ],
          ),
        ),

        Padding(
          padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 20, vertical: 10),
          child: Row(
            children: [
              Flexible(
                child: Button(
                  expandedLayout: true,
                  label: "reset".tr(),
                  onTap: () {
                    widget.clearSearchFilters();
                    popRoute(context);
                  },
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  textColor: Theme.of(context).colorScheme.onTertiaryContainer,
                ),
              ),
              SizedBox(width: 13),
              Flexible(
                child: Button(
                  expandedLayout: true,
                  label: "apply".tr(),
                  onTap: () {
                    popRoute(context);
                  },
                ),
              ),
            ],
          ),
        )
      ],
    );
  }
}

class AppliedFilterChips extends StatelessWidget {
  const AppliedFilterChips({
    required this.searchFilters,
    required this.openFiltersSelection,
    required this.clearSearchFilters,
    this.openSelectDate,
    this.padding = const EdgeInsetsDirectional.only(bottom: 8.0),
    this.hideAccounts = false,
    super.key,
  });
  final SearchFilters searchFilters;
  final Function openFiltersSelection;
  final Function clearSearchFilters;
  final Function? openSelectDate;
  final EdgeInsetsDirectional padding;
  // Leaves out the account chips, for a page that shows its own account row.
  final bool hideAccounts;

  Future<List<Widget>> getSearchFilterWidgets(BuildContext context) async {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    List<Widget> out = [];
    // Title contains
    if (searchFilters.titleContains != null) {
      out.add(AppliedFilterChip(
        label:
            "title-contains".tr() + ": " + (searchFilters.titleContains ?? ""),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    // Notes contains
    if (searchFilters.noteContains != null) {
      out.add(AppliedFilterChip(
        label: "notes-contain".tr() + ": " + (searchFilters.noteContains ?? ""),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    // Categories
    for (TransactionCategory category in await database.getAllCategories(
        categoryFks: searchFilters.categoryPks, allCategories: false)) {
      out.add(AppliedFilterChip(
        label: category.name,
        customBorderColor: HexColor(
          category.colour,
          defaultColor: Theme.of(context).colorScheme.primary,
        ),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    for (TransactionCategory category in await database.getAllCategories(
        categoryFks: searchFilters.subcategoryPks,
        allCategories: false,
        includeSubCategories: true)) {
      out.add(AppliedFilterChip(
        label: category.name,
        customBorderColor: HexColor(
          category.colour,
          defaultColor: Theme.of(context).colorScheme.primary,
        ),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    if (searchFilters.subcategoryPks == null) {
      out.add(AppliedFilterChip(
        label: "no-subcategory".tr(),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    // Amount range
    if (searchFilters.amountRange != null) {
      out.add(
        AppliedFilterChip(
          label: convertToMoney(allWallets, searchFilters.amountRange!.start) +
              " – " +
              convertToMoney(
                allWallets,
                searchFilters.amountRange!.end,
              ),
          openFiltersSelection: openFiltersSelection,
        ),
      );
    }
    // Expense Income
    if (searchFilters.expenseIncome.contains(ExpenseIncome.expense)) {
      out.add(AppliedFilterChip(
        label: "expense".tr(),
        customBorderColor: getColor(context, "expenseAmount"),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    if (searchFilters.expenseIncome.contains(ExpenseIncome.income)) {
      out.add(AppliedFilterChip(
        label: "income".tr(),
        customBorderColor: getColor(context, "incomeAmount"),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    // Cash Flow
    if (searchFilters.positiveCashFlow == false) {
      out.add(AppliedFilterChip(
        label: "outgoing".tr(),
        customBorderColor: getColor(context, "expenseAmount"),
        openFiltersSelection: openFiltersSelection,
      ));
    } else if (searchFilters.positiveCashFlow == true) {
      out.add(AppliedFilterChip(
        label: "incoming".tr(),
        customBorderColor: getColor(context, "incomeAmount"),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    // Transaction Types
    for (TransactionSpecialType? transactionType
        in searchFilters.transactionTypes) {
      Color? customBorderColor;
      if (transactionType == TransactionSpecialType.credit) {
        customBorderColor = getColor(context, "unPaidUpcoming");
      } else if (transactionType == TransactionSpecialType.debt) {
        customBorderColor = getColor(context, "unPaidOverdue");
      }
      out.add(AppliedFilterChip(
        label: transactionTypeDisplayToEnum[transactionType]
                ?.toString()
                .toLowerCase()
                .tr() ??
            "default".tr(),
        customBorderColor: customBorderColor,
        openFiltersSelection: openFiltersSelection,
      ));
    }
    // Paid status
    if (searchFilters.paidStatus.contains(PaidStatus.paid)) {
      out.add(AppliedFilterChip(
        label: "paid".tr(),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    if (searchFilters.paidStatus.contains(PaidStatus.notPaid)) {
      out.add(AppliedFilterChip(
        label: "not-paid".tr(),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    if (searchFilters.paidStatus.contains(PaidStatus.skipped)) {
      out.add(AppliedFilterChip(
        label: "skipped".tr(),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    // Budget Transaction Filters
    if (searchFilters.budgetTransactionFilters
        .contains(BudgetTransactionFilters.sharedToOtherBudget)) {
      out.add(AppliedFilterChip(
        label: "added-to-other-budgets".tr(),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    if (searchFilters.budgetTransactionFilters
        .contains(BudgetTransactionFilters.addedToOtherBudget)) {
      out.add(AppliedFilterChip(
        label: "added-to-other-budgets".tr(),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    // Wallets
    for (String walletPk in hideAccounts ? [] : searchFilters.walletPks) {
      out.add(AppliedFilterChip(
        label: allWallets.indexedByPk[walletPk]?.name ?? "",
        customBorderColor: HexColor(
          allWallets.indexedByPk[walletPk]?.colour,
          defaultColor: Theme.of(context).colorScheme.primary,
        ),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    if (searchFilters.linkedToBank case bool linked) {
      out.add(AppliedFilterChip(
        label: bankRowLabel(linked),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    // Budgets
    for (Budget budget in await database.getAllBudgets()) {
      if (searchFilters.budgetPks.contains(budget.budgetPk))
        out.add(AppliedFilterChip(
          label: budget.name,
          customBorderColor: HexColor(
            budget.colour,
            defaultColor: Theme.of(context).colorScheme.primary,
          ),
          openFiltersSelection: openFiltersSelection,
        ));
    }
    // Excluded Budgets
    for (Budget budget in await database.getAllBudgets()) {
      if (searchFilters.excludedBudgetPks.contains(budget.budgetPk))
        out.add(AppliedFilterChip(
          label: "excluded-from".tr() + ": " + budget.name,
          customBorderColor: HexColor(
            budget.colour,
            defaultColor: Theme.of(context).colorScheme.primary,
          ),
          openFiltersSelection: openFiltersSelection,
        ));
    }
    if (searchFilters.budgetPks.contains(null)) {
      out.add(AppliedFilterChip(
        label: "no-budget".tr(),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    // Objectives
    for (Objective objective
        in await database.getAllObjectives(objectiveType: ObjectiveType.goal)) {
      if (searchFilters.objectivePks.contains(objective.objectivePk))
        out.add(AppliedFilterChip(
          label: objective.name,
          customBorderColor: HexColor(
            objective.colour,
            defaultColor: Theme.of(context).colorScheme.primary,
          ),
          openFiltersSelection: openFiltersSelection,
        ));
    }
    if (searchFilters.objectivePks.contains(null)) {
      out.add(AppliedFilterChip(
        label: "no-goal".tr(),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    // Loan Objectives
    for (Objective objective
        in await database.getAllObjectives(objectiveType: ObjectiveType.loan)) {
      if (searchFilters.objectiveLoanPks.contains(objective.objectivePk))
        out.add(AppliedFilterChip(
          label: objective.name,
          customBorderColor: HexColor(
            objective.colour,
            defaultColor: Theme.of(context).colorScheme.primary,
          ),
          openFiltersSelection: openFiltersSelection,
        ));
    }
    if (searchFilters.objectiveLoanPks.contains(null)) {
      out.add(AppliedFilterChip(
        label: "no-loan".tr(),
        openFiltersSelection: openFiltersSelection,
      ));
    }
    // Date and time range
    if (out.length > 0 &&
        openSelectDate != null &&
        searchFilters.dateTimeRange != null) {
      out.add(AppliedFilterChip(
        label: getWordedDateShortMore(
              searchFilters.dateTimeRange!.start,
              includeYear:
                  searchFilters.dateTimeRange!.start != DateTime.now().year,
            ) +
            " – " +
            getWordedDateShortMore(
              searchFilters.dateTimeRange!.end,
              includeYear:
                  searchFilters.dateTimeRange!.end != DateTime.now().year,
            ),
        openFiltersSelection: () => {openSelectDate!()},
      ));
    }
    // Date from search text
    ParsedDateTimeQuery? parsedDateTimeQuery = searchFilters.searchQuery == null
        ? null
        : parseSearchQueryForDateTimeText(searchFilters.searchQuery ?? "");
    if (parsedDateTimeQuery != null) {
      out.add(AppliedFilterChip(
        customBorderColor: Theme.of(context).colorScheme.tertiary,
        label: parsedDateTimeQuery.formatDate(context.locale.toString()),
        openFiltersSelection: () => {openSelectDate!()},
      ));
    }
    // Amount from search text
    (double, double)? bounds = searchFilters.searchQuery == null
        ? null
        : parseSearchQueryForAmountText(searchFilters.searchQuery ?? "");
    if (bounds != null) {
      double lowerBound = bounds.$1;
      out.add(AppliedFilterChip(
        customBorderColor: Theme.of(context).colorScheme.tertiary,
        label: "= " + lowerBound.toString(),
        openFiltersSelection: () => {openSelectDate!()},
      ));
    }

    // Tags
    AllTags allTags = Provider.of<AllTags>(context, listen: false);
    for (Tag tag in allTags.list) {
      if (searchFilters.tagPks.contains(tag.tagPk))
        out.add(AppliedFilterChip(
          label: "#" + tag.name,
          openFiltersSelection: openFiltersSelection,
        ));
    }

    // People
    AllPeople allPeople = Provider.of<AllPeople>(context, listen: false);
    for (Person person in allPeople.list) {
      if (searchFilters.personPks.contains(person.personPk))
        out.add(AppliedFilterChip(
          label: "@" + person.name,
          openFiltersSelection: openFiltersSelection,
        ));
    }

    // Method Added
    for (MethodAdded? methodAdded in searchFilters.methodAdded) {
      out.add(AppliedFilterChip(
        label: methodAdded?.name.toString().capitalizeFirst ?? "default".tr(),
        openFiltersSelection: openFiltersSelection,
      ));
    }

    return out;
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        openFiltersSelection();
      },
      child: FutureBuilder(
        future: getSearchFilterWidgets(context),
        builder: (context, AsyncSnapshot<List<Widget>> snapshot) {
          return AnimatedSize(
            curve: Curves.easeInOutCubicEmphasized,
            duration: Duration(milliseconds: 1000),
            child: snapshot.hasData &&
                    snapshot.data != null &&
                    snapshot.data!.length > 0
                ? Padding(
                    padding: padding,
                    child: SingleChildScrollView(
                      padding: EdgeInsetsDirectional.symmetric(horizontal: 16),
                      scrollDirection: Axis.horizontal,
                      child: AnimatedSizeSwitcher(
                        clipBehavior: Clip.none,
                        child: Row(
                          key: ValueKey(snapshot.data.toString()),
                          children: [
                            SizedBox(width: 5),
                            IconButtonScaled(
                              iconData: Icons.close_rounded,
                              iconSize: 14,
                              scale: 1.5,
                              onTap: () {
                                clearSearchFilters();
                              },
                            ),
                            SizedBox(width: 2),
                            ...(snapshot.data ?? [])
                          ],
                        ),
                      ),
                    ),
                  )
                : SizedBox.shrink(),
          );
        },
      ),
    );
  }
}
