import 'package:budget/widgets/attachmentCompressionWidgets.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/pages/editAssociatedTitlesPage.dart';
import 'package:budget/pages/addTransactionPromptsPage.dart';
import 'package:budget/widgets/transactionsListLayoutSheet.dart';
import 'package:budget/pages/pinnedTransactionsPage.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/noteLabels.dart' show appendLabelToNoteSetting;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionSort.dart';
import 'package:budget/widgets/accountFilterChips.dart';
import 'package:budget/widgets/automationAppsSetting.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/bottomNavBar.dart'
    show floatingNavigationBarInsetOf;
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/scrollbarWrap.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/monthSelector.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:sliver_tools/sliver_tools.dart';
import 'package:budget/widgets/util/sliverPinnedOverlapInjector.dart';
import 'package:budget/widgets/util/multiDirectionalInfiniteScroll.dart';
import 'package:budget/widgets/sliverStickyHeaderIfTall.dart';
import 'package:budget/widgets/changePagesArrows.dart';

class TransactionsListPage extends StatefulWidget {
  const TransactionsListPage({Key? key}) : super(key: key);

  @override
  State<TransactionsListPage> createState() => TransactionsListPageState();
}

class TransactionsListPageState extends State<TransactionsListPage>
    with TickerProviderStateMixin {
  final pageId = "Transactions";
  ScrollController _scrollController = ScrollController();
  PageController _pageController = PageController(initialPage: 1000000);
  List<int> selectedTransactionIDs = [];
  GlobalKey<MonthSelectorState> monthSelectorStateKey = GlobalKey();
  SearchFilters searchFilters = SearchFilters();

  void refreshState() {
    setState(() {});
  }

  void scrollToTop({int duration = 1200}) {
    if (_scrollController.offset <= 0) {
      pushRoute(context, TransactionsSearchPage());
    } else {
      _scrollController.animateTo(0,
          duration: Duration(
              milliseconds: (getPlatform() == PlatformOS.isIOS
                      ? duration * 0.2
                      : duration)
                  .round()),
          curve: getPlatform() == PlatformOS.isIOS
              ? Curves.easeInOut
              : Curves.elasticOut);
    }
  }

  @override
  void initState() {
    super.initState();
    searchFilters.loadFilterString(
      appStateSettings["transactionsListPageSetFiltersString"],
      skipDateTimeRange: true,
      skipSearchQuery: true,
    );
  }

  @override
  void dispose() {
    // PageFramework disposes _scrollController.
    _pageController.dispose();
    super.dispose();
  }

  Future<void> selectFilters(BuildContext context) async {
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "filters".tr(),
        hasPadding: false,
        child: TransactionFiltersSelection(
          setSearchFilters: setSearchFilters,
          searchFilters: searchFilters,
          clearSearchFilters: clearSearchFilters,
        ),
      ),
    );
    Future.delayed(Duration(milliseconds: 250), () {
      updateSettings(
        "transactionsListPageSetFiltersString",
        searchFilters.getFilterString(),
        updateGlobalState: false,
      );
      setState(() {});
    });
  }

  void setSearchFilters(SearchFilters searchFilters) {
    this.searchFilters = searchFilters;
  }

  void clearSearchFilters() {
    searchFilters.clearSearchFilters();
    updateSettings("transactionsListPageSetFiltersString", null,
        updateGlobalState: false);
    setState(() {});
  }

  void setAccountFilters(List<String> walletPks) {
    searchFilters.walletPks = walletPks;
    updateSettings(
      "transactionsListPageSetFiltersString",
      searchFilters.getFilterString(),
      updateGlobalState: false,
    );
    setState(() {});
  }

  Future<void> selectSort(BuildContext context) async {
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "sort-transactions".tr(),
        hasPadding: false,
        child: TransactionSortSheet(
          initial: TransactionSort.ofTransactionsListPage(),
          onApply: (TransactionSort sort) {
            updateSettings(TransactionSort.settingsKey, sort.encode(),
                updateGlobalState: false);
            setState(() {});
          },
        ),
      ),
    );
  }

  Future<void> openPageSettings(BuildContext context) async {
    await openBottomSheet(
      context,
      PopupFramework(
        title: "transactions-page".tr(),
        hasPadding: false,
        child: TransactionsPageSettingsSheet(),
      ),
    );
    setState(() {});
  }

  void changePage(int difference) {
    _pageController.animateToPage(
      (_pageController.page ?? _pageController.initialPage).round() +
          difference,
      duration: Duration(milliseconds: 1000),
      curve: Curves.easeInOutCubicEmphasized,
    );
  }

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      title: "transactions".tr(),
      listID: pageId,
      scrollController: _scrollController,
      selectedTransactionsAppBar: SelectedTransactionsAppBar(pageID: pageId),
      scrollbar: false,
      actions: [
        IconButton(
          padding: EdgeInsetsDirectional.all(15),
          tooltip: "search-transactions".tr(),
          onPressed: () {
            pushRoute(context, TransactionsSearchPage());
          },
          icon: Icon(
            appStateSettings["outlinedIcons"]
                ? Icons.search_outlined
                : Icons.search_rounded,
          ),
        ),
        CustomPopupMenuButton(
          showButtons: false,
          keepOutFirst: false,
          items: [
            DropdownItemMenu(
              id: "filters",
              label: "filters".tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.filter_alt_outlined
                  : Icons.filter_alt_rounded,
              selected: searchFilters.isClear() == false,
              action: () {
                selectFilters(context);
              },
            ),
            DropdownItemMenu(
              id: "sort",
              label: "sort".tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.sort_outlined
                  : Icons.sort_rounded,
              selected: TransactionSort.ofTransactionsListPage() !=
                  TransactionSort.defaultSort,
              action: () {
                selectSort(context);
              },
            ),
            DropdownItemMenu(
              id: "settings",
              label: "settings".tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.settings_outlined
                  : Icons.settings_rounded,
              action: () {
                openPageSettings(context);
              },
            ),
          ],
        ),
      ],
      customScrollViewBuilder: (_, scrollPhysics, sliverAppBar) {
        return ValueListenableBuilder(
          valueListenable: cancelParentScroll,
          builder: (context, value, widget) {
            return NestedScrollView(
              controller: _scrollController,
              physics: value ? NeverScrollableScrollPhysics() : scrollPhysics,
              headerSliverBuilder:
                  (BuildContext contextHeader, bool innerBoxIsScrolled) {
                return <Widget>[
                  SliverOverlapAbsorber(
                    handle: NestedScrollView.sliverOverlapAbsorberHandleFor(
                        contextHeader),
                    sliver: MultiSliver(
                      children: [
                        sliverAppBar,
                        SliverStickyHeaderIfTall(
                          child: MonthSelector(
                            key: monthSelectorStateKey,
                            setSelectedDateStart:
                                (DateTime currentDateTime, int index) {
                              if (((_pageController.page ?? 0) -
                                          index -
                                          _pageController.initialPage)
                                      .abs() ==
                                  1) {
                                _pageController.animateToPage(
                                  _pageController.initialPage + index,
                                  duration: Duration(milliseconds: 1000),
                                  curve: Curves.easeInOutCubicEmphasized,
                                );
                              } else {
                                _pageController.jumpToPage(
                                  _pageController.initialPage + index,
                                );
                              }
                            },
                          ),
                        ),
                        SliverToBoxAdapter(child: SizedBox(height: 5)),
                        SliverToBoxAdapter(
                          child: AccountFilterChips(
                            selectedWalletPks: searchFilters.walletPks,
                            onChanged: setAccountFilters,
                          ),
                        ),
                        SliverToBoxAdapter(
                          child: AppliedFilterChips(
                            searchFilters: searchFilters,
                            openFiltersSelection: () {
                              selectFilters(context);
                            },
                            clearSearchFilters: clearSearchFilters,
                            padding:
                                EdgeInsetsDirectional.symmetric(vertical: 5),
                            hideAccounts: showAccountFilterChips(
                              appStateSettings,
                              accountFilterChipWallets(
                                Provider.of<AllWallets>(context).list,
                                searchFilters.walletPks,
                              ).length,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ];
              },
              body: ChangePagesArrows(
                onArrowLeft: () => changePage(-1),
                onArrowRight: () => changePage(1),
                child: Builder(
                  builder: (contextPageView) {
                    return PageView.builder(
                      controller: _pageController,
                      onPageChanged: (int index) {
                        final int pageOffset =
                            index - _pageController.initialPage;
                        DateTime startDate = DateTime.now()
                            .firstDayOfMonth()
                            .justDay(monthOffset: pageOffset);
                        monthSelectorStateKey.currentState
                            ?.setSelectedDateStart(startDate, pageOffset);
                        double middle = -(MediaQuery.sizeOf(context).width -
                                    getWidthNavigationSidebar(context)) /
                                2 +
                            100 / 2;
                        monthSelectorStateKey.currentState
                            ?.scrollTo(middle + (pageOffset - 1) * 100 + 100);
                      },
                      itemBuilder: (BuildContext context, int index) {
                        final int pageOffset =
                            index - _pageController.initialPage;
                        DateTime startDate = DateTime.now()
                            .firstDayOfMonth()
                            .justDay(monthOffset: pageOffset);

                        return ScrollbarWrap(
                          child: CustomScrollView(
                            slivers: [
                              SliverPinnedOverlapInjector(
                                handle: NestedScrollView
                                    .sliverOverlapAbsorberHandleFor(
                                        contextPageView),
                              ),
                              TransactionEntries(
                                searchFilters: searchFilters,
                                sort: TransactionSort.ofTransactionsListPage(),
                                renderType: appStateSettings["appAnimations"] !=
                                        AppAnimations.all.index
                                    ? TransactionEntriesRenderType
                                        .sliversNotSticky
                                    : TransactionEntriesRenderType
                                        .implicitlyAnimatedSlivers,
                                startDate,
                                new DateTime(startDate.year,
                                    startDate.month + 1, startDate.day - 1),
                                listID: pageId,
                                noResultsMessage: "no-transactions-for".tr() +
                                    " " +
                                    getMonth(startDate,
                                        includeYear: startDate.year !=
                                            DateTime.now().year) +
                                    ".",
                                showTotalCashFlow: true,
                                enableSpendingSummary: true,
                                showSpendingSummary: appStateSettings[
                                    "showTransactionsMonthlySpendingSummary"],
                                onLongPressSpendingSummary: () {
                                  openBottomSheet(
                                    context,
                                    PopupFramework(
                                      hasPadding: false,
                                      child: Column(
                                        children: [
                                          Padding(
                                            padding: const EdgeInsetsDirectional
                                                .symmetric(horizontal: 8),
                                            child: TextFont(
                                              text:
                                                  "enabled-in-settings-at-any-time"
                                                      .tr(),
                                              fontSize: 14,
                                              maxLines: 5,
                                              textAlign: TextAlign.center,
                                            ),
                                          ),
                                          SizedBox(height: 5),
                                          ShowTransactionsMonthlySpendingSummarySettingToggle(),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                              SliverToBoxAdapter(
                                child: SizedBox(
                                  height:
                                      40 +
                                      floatingNavigationBarInsetOf(context),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// Picks the Transactions page's sort field and direction. A tap on the
/// selected row flips the direction. "Reset" hands back the default sort and
/// "Apply" the picked one, each through [onApply], then the sheet closes.
class TransactionSortSheet extends StatefulWidget {
  const TransactionSortSheet({
    required this.initial,
    required this.onApply,
    super.key,
  });

  final TransactionSort initial;
  final void Function(TransactionSort sort) onApply;

  @override
  State<TransactionSortSheet> createState() => _TransactionSortSheetState();
}

class _TransactionSortSheetState extends State<TransactionSortSheet> {
  late TransactionSort sort = widget.initial;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: RadioItems<TransactionSortField>(
            initial: sort.field,
            items: TransactionSortField.values,
            displayFilter: (TransactionSortField field) => field.labelKey.tr(),
            getEndWidget: (TransactionSortField field) {
              if (field != sort.field) return null;
              return Tooltip(
                message: sort.descending
                    ? "sort-descending".tr()
                    : "sort-ascending".tr(),
                child: AnimatedRotation(
                  turns: sort.descending ? 0 : 0.5,
                  duration: Duration(milliseconds: 300),
                  curve: Curves.easeInOutCubic,
                  child: Icon(
                    appStateSettings["outlinedIcons"]
                        ? Icons.arrow_downward_outlined
                        : Icons.arrow_downward_rounded,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              );
            },
            onChanged: (TransactionSortField field) {
              setState(() {
                sort = sort.afterTap(field);
              });
            },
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
                    widget.onApply(TransactionSort.defaultSort);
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
                    widget.onApply(sort);
                    popRoute(context);
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The settings of the Transactions page, opened from its ⋮ menu.
class TransactionsPageSettingsSheet extends StatelessWidget {
  const TransactionsPageSettingsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TransactionsListLayoutSetting(),
        ShowTransactionsMonthlySpendingSummarySettingToggle(),
        AccountChipsSetting(),
      ],
    );
  }
}

class AccountChipsSetting extends StatelessWidget {
  const AccountChipsSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerSwitch(
      title: "account-chips".tr(),
      description: "account-chips-description".tr(),
      onSwitched: (value) {
        updateSettings("pinAccountFilters", value,
            updateGlobalState: false, pagesNeedingRefresh: [1]);
      },
      initialValue: appStateSettings["pinAccountFilters"] != false,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.account_balance_wallet_outlined
          : Icons.account_balance_wallet_rounded,
    );
  }
}

/// Shows every transaction setting in groups, each under its own header.
class TransactionsSettings extends StatelessWidget {
  const TransactionsSettings({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsHeader(title: "adding-transactions".tr()),
        AddingTransactionsSettings(),
        SettingsHeader(title: "scheduled".tr()),
        ScheduledTransactionsSettings(),
        SettingsHeader(title: "pinned-transactions".tr()),
        ManagePinsSetting(),
        SettingsHeader(title: "transactions-list".tr()),
        TransactionsListSettings(),
      ],
    );
  }
}

class AddingTransactionsSettings extends StatelessWidget {
  const AddingTransactionsSettings({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AddTransactionStepsSetting(),
        ShowTransactionsBalanceTransferTabSettingToggle(),
        AttachmentButtonSetting(),
        LabelInNoteSetting(),
        PhotoCompressionSetting(),
        AutoTitlesToggle(),
        AutomationAppsSetting(),
      ],
    );
  }
}

class ScheduledTransactionsSettings extends StatelessWidget {
  const ScheduledTransactionsSettings({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AutoPayTransactionsSetting(),
        MarkAsPaidOnDaySetting(),
        ConfirmPaidAmountSetting(),
      ],
    );
  }
}

class TransactionsListSettings extends StatelessWidget {
  const TransactionsListSettings({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TransactionsListLayoutSetting(),
        ShowTransactionsMonthlySpendingSummarySettingToggle(),
      ],
    );
  }
}

class ManagePinsSetting extends StatelessWidget {
  const ManagePinsSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerOpenPage(
      openPage: PinnedTransactionsPage(),
      title: "manage-pins".tr(),
      icon: pinIcon(),
    );
  }
}

class AttachmentButtonSetting extends StatelessWidget {
  const AttachmentButtonSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerSwitch(
      title: "attachment-button".tr(),
      description: "attachment-button-description".tr(),
      onSwitched: (value) {
        updateSettings("hideAddAttachmentButton", !value,
            updateGlobalState: false);
      },
      initialValue: appStateSettings["hideAddAttachmentButton"] != true,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.attachment_outlined
          : Icons.attachment_rounded,
    );
  }
}

class LabelInNoteSetting extends StatelessWidget {
  const LabelInNoteSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerSwitch(
      title: "label-in-note".tr(),
      description: "label-in-note-description".tr(),
      onSwitched: (value) {
        updateSettings(appendLabelToNoteSetting, value,
            updateGlobalState: false);
      },
      initialValue: appStateSettings[appendLabelToNoteSetting] != false,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.label_outlined
          : Icons.label_rounded,
    );
  }
}

class AutoPayTransactionsSetting extends StatelessWidget {
  const AutoPayTransactionsSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "auto-mark-transactions".tr(),
      description: "auto-mark-transactions-description".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.check_circle_outlined
          : Icons.check_circle_rounded,
      onTap: () {
        openBottomSheet(
          context,
          PopupFramework(
            hasPadding: false,
            child: UpcomingOverdueSettings(),
          ),
        );
      },
    );
  }
}

class ShowTransactionsMonthlySpendingSummarySettingToggle
    extends StatelessWidget {
  const ShowTransactionsMonthlySpendingSummarySettingToggle({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerSwitch(
      title: "monthly-spending-summary".tr(),
      description: "monthly-spending-summary-description".tr(),
      onSwitched: (value) {
        updateSettings("showTransactionsMonthlySpendingSummary", value,
            updateGlobalState: false, pagesNeedingRefresh: [1]);
      },
      initialValue: appStateSettings["showTransactionsMonthlySpendingSummary"],
      icon: appStateSettings["outlinedIcons"]
          ? Icons.balance_outlined
          : Icons.balance_rounded,
    );
  }
}

class ShowTransactionsBalanceTransferTabSettingToggle extends StatelessWidget {
  const ShowTransactionsBalanceTransferTabSettingToggle({super.key});

  static bool isShown(BuildContext context) =>
      Provider.of<AllWallets>(context).indexedByPk.keys.length > 1;

  @override
  Widget build(BuildContext context) {
    if (!isShown(context)) return SizedBox.shrink();
    return SettingsContainerSwitch(
      title: "show-balance-transfer-tab".tr(),
      description: "show-balance-transfer-tab-description".tr(),
      onSwitched: (value) {
        updateSettings("showTransactionsBalanceTransferTab", value,
            updateGlobalState: false);
      },
      initialValue: appStateSettings["showTransactionsBalanceTransferTab"],
      icon: appStateSettings["outlinedIcons"]
          ? Icons.compare_arrows_outlined
          : Icons.compare_arrows_rounded,
    );
  }
}

class NetSpendingDayTotalSetting extends StatelessWidget {
  const NetSpendingDayTotalSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerDropdown(
      title: "date-banner-total".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.playlist_add_outlined
          : Icons.playlist_add_rounded,
      initial: appStateSettings["netSpendingDayTotal"].toString(),
      items: ["false", "true"],
      onChanged: (value) async {
        updateSettings("netSpendingDayTotal", value == "true" ? true : false,
            updateGlobalState: true, pagesNeedingRefresh: [1]);
      },
      getLabel: (item) {
        if (item == "false") return "day-total".tr().capitalizeFirst;
        if (item == "true") return "net-total".tr().capitalizeFirst;
      },
    );
  }
}
