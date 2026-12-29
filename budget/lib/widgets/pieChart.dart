import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/pinWheelReveal.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/keptRows.dart';
import 'package:budget/functions.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

class CategoryTotal {
  CategoryTotal(
    this.categoryPk,
    this.total,
  );

  String categoryPk;
  double total;
}

class CategoryTotalDetailed {
  CategoryTotalDetailed(this.categoryPk, this.total, this.categoryDetails);

  String categoryPk;
  double total;
  TransactionCategory categoryDetails;
}

Future<List<CategoryTotalDetailed>> getCategoryDetails(
    List<CategoryTotal> data) async {
  List<CategoryTotalDetailed> output = [];
  for (CategoryTotal element in data) {
    output.add(
      CategoryTotalDetailed(
        element.categoryPk,
        element.total,
        await database.getCategoryInstance(element.categoryPk),
      ),
    );
  }
  return output;
}

/// Returns the colour of the section at [index] of a category pie drawn from
/// [data]. A section next to one of the same category colour gets a lighter
/// tone, so the two stay apart. Other charts of the same data call this to
/// match the pie.
Color categoryPieSectionColor(
    BuildContext context, List<CategoryWithTotal> data, int index) {
  String? colour = data[index].category.colour;
  bool isTouchingSameColorSection =
      nullIfIndexOutOfRange(data, index - 1)?.category.colour == colour ||
          nullIfIndexOutOfRange(data, index + 1)?.category.colour == colour;
  return dynamicPastel(
    context,
    HexColor(colour, defaultColor: Theme.of(context).colorScheme.primary),
    amountLight: 0.3 +
        (isTouchingSameColorSection && index % 3 == 0 ? 0.2 : 0) +
        (isTouchingSameColorSection && index % 3 == 1 ? 0.35 : 0),
    amountDark: 0.1 +
        (isTouchingSameColorSection && index % 3 == 0 ? 0.2 : 0) +
        (isTouchingSameColorSection && index % 3 == 1 ? 0.35 : 0),
  );
}

class EmptyPieChart extends StatelessWidget {
  const EmptyPieChart({super.key});

  @override
  Widget build(BuildContext context) {
    return const Placeholder();
  }
}

class PieChartWrapper extends StatelessWidget {
  const PieChartWrapper({
    Key? key,
    required this.data,
    required this.totalSpent,
    required this.setSelectedCategory,
    required this.pieChartDisplayStateKey,
    this.middleColor,
    this.disableLarge = false,
    this.keptIcons,
  }) : super(key: key);
  final List<CategoryWithTotal> data;
  final double totalSpent;
  final Function(String categoryPk, TransactionCategory? category)
      setSelectedCategory;
  final GlobalKey<PieChartDisplayState>? pieChartDisplayStateKey;
  final Color? middleColor;
  final bool disableLarge;

  /// Holds the icons of the slices, so a change builds again only those that look different after it.
  final KeptRows? keptIcons;

  @override
  Widget build(BuildContext context) {
    final List<CategoryWithTotal> dataFiltered = [];
    int numberZeroTransactions = 0;
    // Remove all the categories with a total of 0
    // This fixes the touch index offset for PieChartDisplay!
    for (CategoryWithTotal categoryWithTotal in data) {
      if (categoryWithTotal.total == 0) {
        numberZeroTransactions++;
      } else {
        dataFiltered.add(categoryWithTotal);
      }
    }
    return Container(
      width: enableDoubleColumn(context) == false || disableLarge ? 200 : 300,
      height: enableDoubleColumn(context) == false || disableLarge ? 200 : 300,
      child: Stack(
        alignment: AlignmentDirectional.center,
        children: [
          ScaledAnimatedSwitcher(
            keyToWatch:
                (data.length <= 0 || numberZeroTransactions == data.length)
                    .toString(),
            child: data.length <= 0 || numberZeroTransactions == data.length
                ? Container(
                    key: ValueKey(1),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Theme.of(context)
                          .colorScheme
                          .secondaryContainer
                          .withOpacity(0.3),
                    ),
                  )
                : PieChartDisplay(
                    data: dataFiltered,
                    totalSpent: totalSpent,
                    setSelectedCategory: setSelectedCategory,
                    key: pieChartDisplayStateKey,
                    disableLarge: disableLarge,
                    keptIcons: keptIcons,
                  ),
          ),
          IgnorePointer(
            child: Center(
              child: Container(
                width: enableDoubleColumn(context) == false || disableLarge
                    ? 105
                    : 130,
                height: enableDoubleColumn(context) == false || disableLarge
                    ? 105
                    : 130,
                decoration: BoxDecoration(
                  color: middleColor?.withOpacity(0.2) ??
                      getColor(context, "white").withOpacity(0.2),
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
          IgnorePointer(
            child: Center(
              child: Container(
                width: enableDoubleColumn(context) == false || disableLarge
                    ? 80
                    : 110,
                height: enableDoubleColumn(context) == false || disableLarge
                    ? 80
                    : 110,
                decoration: BoxDecoration(
                    color:
                        middleColor ?? Theme.of(context).colorScheme.background,
                    shape: BoxShape.circle),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

GlobalKey<PieChartDisplayState> pieChartDisplayStatePastBudgetKey = GlobalKey();

class PieChartDisplay extends StatefulWidget {
  PieChartDisplay({
    Key? key,
    required this.data,
    required this.totalSpent,
    required this.setSelectedCategory,
    this.disableLarge = false,
    this.keptIcons,
  }) : super(key: key);
  final List<CategoryWithTotal> data;
  final double totalSpent;
  final Function(String categoryPk, TransactionCategory? category)
      setSelectedCategory;
  final bool disableLarge;
  final KeptRows? keptIcons;
  @override
  State<StatefulWidget> createState() => PieChartDisplayState();
}

class PieChartDisplayState extends State<PieChartDisplay> {
  int touchedIndex = -1;
  bool scaleIn = false;
  // How many slices show their icon.
  int showLabels = 0;
  // Slices that come after the first ones show their icon at once.
  bool allLabelsShown = false;
  @override
  void initState() {
    super.initState();
    Future.delayed(Duration(milliseconds: 0), () {
      setState(() {
        scaleIn = true;
      });
    });
    Future.delayed(Duration(milliseconds: 500), () async {
      // The icons come one after the other. Each step starts the animation of the chart again.
      while (mounted && showLabels < widget.data.length) {
        await Future.delayed(const Duration(milliseconds: 70));
        if (mounted)
          setState(() {
            showLabels = showLabels + 1;
          });
      }
      allLabelsShown = true;
    });
  }

  void setTouchedIndex(index) {
    setState(() {
      touchedIndex = index;
    });
  }

  void setTouchedCategoryPk(String? categoryPk) {
    if (categoryPk == null) return;
    int index = 0;
    bool found = false;
    for (CategoryWithTotal category in widget.data) {
      if (category.category.categoryPk == categoryPk) {
        found = true;
        break;
      }
      index++;
    }
    if (found == false)
      setTouchedIndex(-1);
    else
      setTouchedIndex(index);
  }

  // The chart paints again only when it changes itself, and not with each number that counts up beside it.
  @override
  Widget build(BuildContext context) => RepaintBoundary(child: buildChart(context));

  Widget buildChart(BuildContext context) {
    return PinWheelReveal(
      delay: Duration(milliseconds: 0),
      duration: Duration(milliseconds: 850),
      child: PieChart(
        PieChartData(
          startDegreeOffset: -45,
          pieTouchData: PieTouchData(
              touchCallback: (FlTouchEvent event, pieTouchResponse) {
            // print(event.runtimeType);
            setState(() {
              if (!event.isInterestedForInteractions ||
                  pieTouchResponse == null ||
                  pieTouchResponse.touchedSection == null) {
                return;
              }
              if (event.runtimeType == FlTapDownEvent &&
                  touchedIndex !=
                      pieTouchResponse.touchedSection!.touchedSectionIndex) {
                touchedIndex =
                    pieTouchResponse.touchedSection!.touchedSectionIndex;
                // print("TOUCHED");
                // print(touchedIndex);
                // print(widget.data);
                widget.setSelectedCategory(
                    widget.data[touchedIndex].category.categoryPk,
                    widget.data[touchedIndex].category);
              } else if (event.runtimeType == FlTapDownEvent) {
                touchedIndex = -1;
                widget.setSelectedCategory("-1", null);
              } else if (event.runtimeType == FlLongPressMoveUpdate) {
                touchedIndex =
                    pieTouchResponse.touchedSection!.touchedSectionIndex;
                widget.setSelectedCategory(
                    widget.data[touchedIndex].category.categoryPk,
                    widget.data[touchedIndex].category);
              }
            });
          }),
          borderData: FlBorderData(
            show: false,
          ),
          sectionsSpace: 0,
          centerSpaceRadius: 0,
          sections: showingSections(),
        ),
        swapAnimationDuration: Duration(milliseconds: 1300),
        swapAnimationCurve: ElasticOutCurve(0.6),
      ),
    );
  }

  List<PieChartSectionData> showingSections() {
    double totalPercentAccumulated = 0;
    return List.generate(widget.data.length, (i) {
      final bool isTouched = i == touchedIndex;
      final double radius =
          enableDoubleColumn(context) == false || widget.disableLarge
              ? isTouched
                  ? 106.0
                  : 100.0
              : isTouched
                  ? 146.0
                  : 136.0;
      final double widgetScale = isTouched ? 1.3 : 1.0;
      final Color color = categoryPieSectionColor(context, widget.data, i);
      double percent = widget.totalSpent == 0
          ? 0
          : (widget.data[i].total / widget.totalSpent * 100).abs();
      totalPercentAccumulated = totalPercentAccumulated + percent;
      final TransactionCategory category = widget.data[i].category;
      final Color categoryColor = HexColor(category.colour,
          defaultColor: Theme.of(context).colorScheme.primary);
      final bool showLabel = allLabelsShown || i < showLabels;
      final bool isSmall = percent < 5;
      final String percentLabel = convertToPercent(percent);
      // The label is in the middle of the slice.
      final bool isInFirstHalf = totalPercentAccumulated - percent / 2 < 50;
      Widget buildIcon() => _Badge(
            isInFirstHalf: isInFirstHalf,
            showLabels: showLabel,
            scale: widgetScale,
            color: color,
            iconName: category.iconName,
            categoryColor: categoryColor,
            emojiIconName: category.emojiIconName,
            percentLabel: percentLabel,
            isSmall: isSmall,
            isTouched: isTouched,
          );
      final Widget icon = widget.keptIcons?.row(
            category.categoryPk,
            (
              isInFirstHalf,
              showLabel,
              widgetScale,
              color,
              category.iconName,
              categoryColor,
              category.emojiIconName,
              percentLabel,
              isSmall,
              isTouched,
            ),
            buildIcon,
          ) ??
          buildIcon();
      return PieChartSectionData(
        color: color,
        value: widget.totalSpent == 0
            ? 5
            : (widget.data[i].total / widget.totalSpent).abs(),
        // The chart lays out a title in each frame, also an empty one.
        showTitle: false,
        radius: radius,
        badgeWidget: icon,
        badgePositionPercentageOffset: .98,
      );
    });
  }
}

class _Badge extends StatelessWidget {
  final double scale;
  final Color color;
  final String? iconName;
  final String? emojiIconName;
  final String percentLabel;
  // The icon of a small slice shows only while the slice is selected.
  final bool isSmall;
  final bool isTouched;
  final bool showLabels;
  final Color categoryColor;
  final bool isInFirstHalf;

  const _Badge({
    Key? key,
    required this.scale,
    required this.color,
    required this.iconName,
    required this.emojiIconName,
    required this.percentLabel,
    required this.isSmall,
    required this.isTouched,
    required this.showLabels,
    required this.categoryColor,
    required this.isInFirstHalf,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return AnimatedScale(
      curve: isSmall ? Curves.easeInOutCubicEmphasized : ElasticOutCurve(0.6),
      duration:
          isSmall ? Duration(milliseconds: 700) : Duration(milliseconds: 1300),
      scale: isSmall && isTouched == false
          ? 0
          : (showLabels || isTouched ? (isSmall ? 1 : scale) : 0),
      child: AnimatedSwitcher(
        duration: Duration(milliseconds: 500),
        child: Container(
          key: ValueKey(iconName),
          height: 45,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: color,
              width: 2.5,
            ),
          ),
          child: Stack(
            alignment: AlignmentDirectional.center,
            children: [
              AnimatedOpacity(
                duration: Duration(milliseconds: 200),
                opacity: this.scale == 1 ? 0 : 1,
                child: Center(
                  child: Transform.translate(
                    offset: Offset(
                      0,
                      // Prevent overlapping labels when displayed on top
                      isInFirstHalf ? -34 : 34,
                    ),
                    child: IntrinsicWidth(
                      child: Container(
                        height: 20,
                        padding: EdgeInsetsDirectional.symmetric(horizontal: 5),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadiusDirectional.circular(5),
                          border: Border.all(
                            color: color,
                            width: 1.5,
                          ),
                          color: Theme.of(context).colorScheme.background,
                        ),
                        child: Center(
                          child: MediaQuery.withNoTextScaling(
                            child: TextFont(
                              text: percentLabel,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Theme.of(context).colorScheme.background,
                ),
                child: Center(
                  // child: SimpleShadow(
                  //   child: Image(
                  //     image: assetImage,
                  //     width: 23,
                  //   ),
                  //   opacity: 0.8,
                  //   color: categoryColor,
                  //   offset: Offset(0, 0),
                  //   sigma: 1,
                  // ),
                  child: Container(
                    decoration: BoxDecoration(
                      color: Theme.of(context).brightness == Brightness.light
                          ? dynamicPastel(context, categoryColor,
                              amountLight: 0.55, amountDark: 0.35)
                          : Colors.transparent,
                      shape: BoxShape.circle,
                    ),
                    padding: EdgeInsetsDirectional.all(8),
                    child: emojiIconName != null || iconName == null
                        ? Container()
                        : CacheCategoryIcon(
                            iconName: iconName!,
                            size: 34,
                          ),
                  ),
                ),
              ),
              emojiIconName != null
                  ? EmojiIcon(
                      emojiIconName: emojiIconName,
                      size: 34 * 0.7,
                    )
                  : SizedBox.shrink(),
            ],
          ),
        ),
      ),
    );
  }
}
