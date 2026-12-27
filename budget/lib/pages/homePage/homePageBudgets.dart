import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/editBudgetPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/util/keepAliveClientMixin.dart';
import 'package:budget/widgets/budgetContainer.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/selectItems.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:carousel_slider/carousel_slider.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:budget/pages/addButton.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';

class HomePageBudgets extends StatefulWidget {
  const HomePageBudgets({super.key});

  @override
  State<HomePageBudgets> createState() => _HomePageBudgetsState();
}

class _HomePageBudgetsState extends State<HomePageBudgets> {
  static const double viewportFraction = 0.95;
  static const double fullScreenItemWidth = 500;

  // Builds a copy of a budget card that only sets the height of the row. It
  // draws the plain background, since nobody sees it.
  Widget measuringCopy(Budget budget) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 3),
      child: BudgetContainer(budget: budget, animatedBackground: false),
    );
  }

  @override
  Widget build(BuildContext context) {
    return KeepAliveClientMixin(
      child: TabStreamBuilder<List<Budget>>(
        stream: database.getAllPinnedBudgets().$1,
        builder: (context, snapshot) {
          if (snapshot.hasData) {
            if (snapshot.data?.length == 0) {
              return AddButton(
                onTap: () {
                  openBottomSheet(
                    context,
                    EditHomePagePinnedBudgetsPopup(
                      showBudgetsTotalLabelSetting: false,
                    ),
                    useCustomController: true,
                  );
                },
                height: 160,
                width: null,
                margin: const EdgeInsetsDirectional.only(
                    start: 13, end: 13, bottom: 13),
                labelUnder: "budget".tr(),
                icon: Icons.format_list_bulleted_add,
              );
            }
            // if (snapshot.data!.length == 1) {
            //   return Padding(
            //     padding: const EdgeInsetsDirectional.only(
            //         start: 13, end: 13, bottom: 13),
            //     child: BudgetContainer(
            //       budget: snapshot.data![0],
            //     ),
            //   );
            // }
            bool fullScreen = getIsFullScreen(context);
            List<Widget> budgetItems = [
              ...(snapshot.data?.map((Budget budget) {
                    return Padding(
                      padding:
                          const EdgeInsetsDirectional.symmetric(horizontal: 3),
                      child: BudgetContainer(
                        intermediatePadding: false,
                        budget: budget,
                      ),
                    );
                  }).toList() ??
                  []),
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 3, end: 3),
                child: AddButton(
                  onTap: () {
                    openBottomSheet(
                      context,
                      EditHomePagePinnedBudgetsPopup(
                        showBudgetsTotalLabelSetting: false,
                      ),
                      useCustomController: true,
                    );
                  },
                  height: null,
                  width: null,
                  margin: EdgeInsetsDirectional.all(0),
                  labelUnder: "budget".tr(),
                  icon: Icons.format_list_bulleted_add,
                ),
              ),
            ];
            // Invisible copies of the cards give the Stack the height of the
            // tallest card. Each copy is laid out at the width its card gets
            // in the row, so its text wraps the same way. The row fills the
            // Stack, so it follows changes to the text scale and to the
            // budgets in the same layout pass. The copies keep the padding
            // around the timeline, and the cards in the row spread that
            // height around it.
            List<Widget> measuringCopies = [
              for (Budget budget in snapshot.data!)
                fullScreen
                    ? SizedBox(
                        width: fullScreenItemWidth,
                        child: measuringCopy(budget),
                      )
                    : FractionallySizedBox(
                        widthFactor: viewportFraction,
                        child: measuringCopy(budget),
                      ),
            ];
            return Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 13),
              child: SizedBox(
                width: double.infinity,
                child: Stack(
                  children: [
                    IgnorePointer(
                      child: Opacity(
                        opacity: 0,
                        child: Stack(children: measuringCopies),
                      ),
                    ),
                    Positioned.fill(
                      child: fullScreen
                          ? ListView(
                              addAutomaticKeepAlives: true,
                              clipBehavior: Clip.none,
                              scrollDirection: Axis.horizontal,
                              children: [
                                for (Widget widget in budgetItems)
                                  Padding(
                                    padding: const EdgeInsetsDirectional.only(
                                        end: 7),
                                    child: SizedBox(
                                      width: fullScreenItemWidth,
                                      child: widget,
                                    ),
                                  )
                              ],
                              padding: EdgeInsetsDirectional.symmetric(
                                horizontal: 10,
                              ),
                            )
                          : LayoutBuilder(
                              builder: (context, constraints) =>
                                  CarouselSlider(
                                options: CarouselOptions(
                                  height: constraints.maxHeight,
                                  enableInfiniteScroll: false,
                                  enlargeCenterPage: true,
                                  enlargeStrategy:
                                      CenterPageEnlargeStrategy.zoom,
                                  viewportFraction: viewportFraction,
                                  clipBehavior: Clip.none,
                                  // onPageChanged: (index, reason) {
                                  //   if (index == snapshot.data!.length) {
                                  //     pushRoute(context,
                                  //         AddBudgetPage());
                                  //   }
                                  // },
                                  enlargeFactor: 0.3,
                                ),
                                items: budgetItems,
                              ),
                            ),
                    ),
                  ],
                ),
              ),
            );
          } else {
            return SizedBox.shrink();
          }
        },
      ),
    );
  }
}

class EditHomePagePinnedBudgetsPopup extends StatelessWidget {
  const EditHomePagePinnedBudgetsPopup(
      {super.key, required this.showBudgetsTotalLabelSetting});
  final bool showBudgetsTotalLabelSetting;

  @override
  Widget build(BuildContext context) {
    return TabStreamBuilder<List<Budget>>(
        stream: database.watchAllBudgets(),
        builder: (context, snapshot) {
          List<Budget> allBudgets = snapshot.data ?? [];
          return PopupFramework(
            title: "select-budgets".tr(),
            outsideExtraWidget: OutsideExtraWidgetIconButton(
              iconData: appStateSettings["outlinedIcons"]
                  ? Icons.edit_outlined
                  : Icons.edit_rounded,
              onPressed: () async {
                pushRoute(context, EditBudgetPage());
              },
            ),
            child: Column(
              children: [
                if (showBudgetsTotalLabelSetting)
                  ClipRRect(
                    borderRadius: BorderRadiusDirectional.circular(15),
                    child: TotalSpentToggle(),
                  ),
                if (showBudgetsTotalLabelSetting)
                  SettingsContainerSwitch(
                    enableBorderRadius: true,
                    title: "animated-budget-background".tr(),
                    description: "animated-budget-background-description".tr(),
                    icon: appStateSettings["outlinedIcons"]
                        ? Icons.animation_outlined
                        : Icons.animation_rounded,
                    onSwitched: (value) {
                      updateSettings("animatedBudgetBackground", value,
                          updateGlobalState: false,
                          pagesNeedingRefresh: [0, 2]);
                    },
                    initialValue:
                        appStateSettings["animatedBudgetBackground"] != false,
                  ),
                if (showBudgetsTotalLabelSetting)
                  HorizontalBreak(
                    padding: EdgeInsetsDirectional.only(top: 10, bottom: 5),
                  ),
                if (allBudgets.length <= 0)
                  NoResultsCreate(
                    message: "no-budgets-found".tr(),
                    buttonLabel: "create-budget".tr(),
                    route: AddBudgetPage(
                      routesToPopAfterDelete: RoutesToPopAfterDelete.None,
                    ),
                  ),
                SelectItems(
                  syncWithInitial: true,
                  checkboxCustomIconSelected: Icons.push_pin_rounded,
                  checkboxCustomIconUnselected: Icons.push_pin_outlined,
                  items: [
                    for (Budget budget in allBudgets) budget.budgetPk.toString()
                  ],
                  getColor: (budgetPk, selected) {
                    for (Budget budget in allBudgets)
                      if (budget.budgetPk.toString() == budgetPk.toString()) {
                        return HexColor(budget.colour,
                                defaultColor:
                                    Theme.of(context).colorScheme.primary)
                            .withOpacity(selected == true ? 0.7 : 0.5);
                      }
                    return null;
                  },
                  displayFilter: (budgetPk) {
                    for (Budget budget in allBudgets)
                      if (budget.budgetPk.toString() == budgetPk.toString()) {
                        return budget.name;
                      }
                    return "";
                  },
                  initialItems: [
                    for (Budget budget in allBudgets)
                      if (budget.pinned) budget.budgetPk.toString()
                  ],
                  onChangedSingleItem: (value) async {
                    Budget budget = allBudgets[allBudgets
                        .indexWhere((item) => item.budgetPk == value)];
                    Budget budgetToUpdate =
                        await database.getBudgetInstance(budget.budgetPk);
                    await database.createOrUpdateBudget(
                      budgetToUpdate.copyWith(pinned: !budgetToUpdate.pinned),
                      updateSharedEntry: false,
                    );
                  },
                  onLongPress: (String budgetPk) async {
                    Budget budget = await database.getBudgetInstance(budgetPk);
                    pushRoute(
                      context,
                      AddBudgetPage(
                        routesToPopAfterDelete: RoutesToPopAfterDelete.One,
                        budget: budget,
                      ),
                    );
                  },
                ),
                if (allBudgets.length > 0)
                  AddButton(
                    onTap: () {},
                    height: 50,
                    width: null,
                    margin: const EdgeInsetsDirectional.only(
                      start: 13,
                      end: 13,
                      bottom: 13,
                      top: 13,
                    ),
                    openPage: AddBudgetPage(
                      routesToPopAfterDelete: RoutesToPopAfterDelete.None,
                    ),
                    afterOpenPage: () {
                      Future.delayed(Duration(milliseconds: 100), () {
                        bottomSheetControllerGlobalCustomAssigned
                            ?.snapToExtent(0);
                      });
                    },
                  ),
              ],
            ),
          );
        });
  }
}
