import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/settingsSearch/settingsEntries.dart';
import 'package:budget/pages/settingsSections.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/settingsSearch.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingHighlight.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart' show NavigationTab;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:flutter/services.dart' show rootBundle;

/// A setting that matches a search, and the entries that lead to it: the pages
/// and the rows that open its pop-up.
class SettingsSearchResult {
  const SettingsSearchResult(this.entry, this.path);

  final SettingsEntry entry;
  final List<SettingsEntry> path;

  int get _pageIndex =>
      [...path, entry].lastIndexWhere((e) => e is SettingsPageEntry);

  /// The page that a tap opens.
  SettingsPageEntry get page =>
      [...path, entry][_pageIndex] as SettingsPageEntry;

  /// The row of [page] that a tap marks, or null when the result is the page.
  SettingsEntry? get row => [...path, entry].elementAtOrNull(_pageIndex + 1);

  /// The steps that are left to reach the setting after a tap. A button is
  /// pressed for the user, so it leaves none.
  int get steps => entry is SettingsActionEntry || entry is SettingsTapEntry
      ? 0
      : path.length;

  IconData? get icon {
    if (entry case SettingsTapEntry tile) return tile.icon();
    return (page.icon ?? (path.first as SettingsPageEntry).icon)?.call();
  }

  String get title => entry.title.capitalizeFirst;

  /// The titles that lead to the setting: "General › Navigation Bar".
  String get place => [
        for (SettingsEntry e in path) ...[e.header, e.title],
        entry.header,
      ].nonNulls.map((title) => title.capitalizeFirst).join(" › ");
}

/// Returns the available settings under [entries] that match [query], the best
/// matches first. The settings of a single account come after all others, unless
/// [query] names the account. [english] holds the English translations when the app runs in
/// another language. [onMorePage] tells that [morePageTiles] are among the
/// entries.
List<SettingsSearchResult> searchSettings(
  BuildContext context,
  List<SettingsEntry> entries,
  String query, {
  Map<String, dynamic> english = const {},
  bool onMorePage = false,
}) {
  List<({bool ofOneAccount, int rank, SettingsSearchResult result})> found = [];
  List<String> texts(String? key) => [
        if (key != null) ...[
          key.tr(),
          if (english[key] is String) english[key] as String,
        ],
      ];
  void visit(SettingsEntry entry, List<SettingsEntry> path) {
    if (entry.isRepeat || !entry.isAvailable(context)) return;
    if (entry is! SettingsSheetEntry &&
        !(onMorePage && entry.isMorePageTile)) {
      int? rankIn(Iterable<SettingsEntry> places) => rankSetting(
            query,
            SettingTexts(
              titles: [
                entry.title,
                if (entry.englishTitle(english) case String title) title,
              ],
              words: [...texts(entry.words), ?entry.otherName],
              descriptions: texts(entry.description),
              places: [
                for (SettingsEntry e in places) ...[e.title, ?e.otherName],
                if (entry.header case String header) header,
              ],
            ),
          );
      int? rank = rankIn(path);
      if (rank != null) {
        bool isAccount(SettingsEntry e) =>
            e is SettingsPageEntry && e.isOneAccount;
        found.add((
          ofOneAccount: entry is! SettingsActionEntry &&
              path.any(isAccount) &&
              // The query matches without the account's name.
              rankIn(path.where((e) => !isAccount(e))) != null,
          rank: rank,
          result: SettingsSearchResult(entry, path),
        ));
      }
    }
    for (SettingsEntry child in entry.settings) visit(child, [...path, entry]);
  }

  for (SettingsEntry entry in entries) visit(entry, const []);
  // Among equally good matches, the ones that take fewer steps to reach come
  // first, then the order of the pages.
  mergeSort(found, compare: (a, b) {
    if (a.ofOneAccount != b.ofOneAccount) return a.ofOneAccount ? 1 : -1;
    return a.rank != b.rank
        ? a.rank.compareTo(b.rank)
        : a.result.steps.compareTo(b.result.steps);
  });
  return [for (var match in found) match.result];
}

/// Shows a search field above [child], and the matching settings in place of
/// [child] while the field has text.
class SettingsSearch extends StatefulWidget {
  const SettingsSearch({
    required this.child,
    this.onMorePage = false,
    super.key,
  });
  final Widget child;

  /// Whether the field is on the More page. It also finds the tiles of that page
  /// then, and Back empties it before it leaves the page.
  final bool onMorePage;

  @override
  State<SettingsSearch> createState() => SettingsSearchState();
}

class SettingsSearchState extends State<SettingsSearch> {
  final TextEditingController controller = TextEditingController();
  String query = "";

  // A navigation tab stays built behind the others, where Back is not its own.
  late final ValueListenable<bool> isPageShown =
      context.getInheritedWidgetOfExactType<NavigationTab>()?.shown ??
          const AlwaysStoppedAnimation(true);

  bool get takesBack =>
      widget.onMorePage && query.isNotEmpty && isPageShown.value;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void search(String value) => setState(() => query = value);

  void clear() {
    controller.clear();
    search("");
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: isPageShown,
      builder: (context, child) => PopScope(
        canPop: !takesBack,
        onPopInvokedWithResult: (popped, _) {
          // Another widget of the main pages can be the one that takes Back.
          if (popped || !takesBack) return;
          clear();
          minimizeKeyboard(context);
        },
        child: child!,
      ),
      child: buildSearch(context),
    );
  }

  Widget buildSearch(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    // In line with what is below the field: the tiles, or the cards of settings.
    double margin = widget.onMorePage ? 8 : 13;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(bottom: 5),
          // Keeps the field apart from what is below it in the accessibility tree.
          // Texts that merge into a group above the field make a browser rebuild the
          // group, and the field loses its text.
          child: Semantics(
            container: true,
            explicitChildNodes: true,
            child: Stack(
              children: [
                TextInput(
                  key: const ValueKey("settings-search"),
                  controller: controller,
                  labelText: widget.onMorePage
                      ? "search-pages-and-settings".tr()
                      : "search-settings".tr(),
                  icon: query.isNotEmpty
                      ? null
                      : outlined
                          ? Icons.search_outlined
                          : Icons.search_rounded,
                  // Keeps the text clear of the button that empties the field.
                  paddingRight: query.isEmpty ? 12 : 48,
                  padding: EdgeInsetsDirectional.symmetric(horizontal: margin),
                  onChanged: search,
                  onSubmitted: search,
                ),
                // Takes the height of the field, so the field doesn't grow.
                if (query.isNotEmpty)
                  PositionedDirectional(
                    top: 0,
                    bottom: 0,
                    end: margin,
                    child: IconButton(
                      key: const ValueKey("settings-search-clear"),
                      tooltip: "clear-search".tr(),
                      onPressed: clear,
                      icon: Icon(
                        outlined ? Icons.close_outlined : Icons.close_rounded,
                        size: 20,
                        color: Theme.of(context).colorScheme.secondary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Semantics(
          container: true,
          child: query.trim().isEmpty
              ? widget.child
              : SettingsSearchResults(
                  query: query,
                  onMorePage: widget.onMorePage,
                  margin: margin,
                ),
        ),
      ],
    );
  }
}

/// Lists the settings that match [query].
class SettingsSearchResults extends StatefulWidget {
  const SettingsSearchResults({
    required this.query,
    required this.onMorePage,
    required this.margin,
    super.key,
  });
  final String query;
  final bool onMorePage;
  final double margin;

  @override
  State<SettingsSearchResults> createState() => _SettingsSearchResultsState();
}

class _SettingsSearchResultsState extends State<SettingsSearchResults> {
  late final Stream<(List<ExternalAccount>, Set<String>)> externalAccounts =
      database.externalAccountsDao.watchAccountsWithSources();
  // Null until the English translations are loaded. Empty when the app runs in
  // English.
  Map<String, dynamic>? english;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    loadEnglish();
  }

  Future<void> loadEnglish() async {
    Locale? locale = EasyLocalization.of(context)?.locale;
    if (locale == null || locale.languageCode == "en") {
      english = const {};
      return;
    }
    Map<String, dynamic> loaded = jsonDecode(
      await rootBundle.loadString("assets/translations/generated/en.json"),
    );
    if (mounted) setState(() => english = loaded);
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<(List<ExternalAccount>, Set<String>)>(
      stream: externalAccounts,
      builder: (context, snapshot) {
        // The results come at once, with those of the accounts.
        if (!snapshot.hasData) return SizedBox.shrink();
        List<SettingsSearchResult> results = searchSettings(
          context,
          [
            if (widget.onMorePage) ...morePageTiles(),
            ...settingsSections(),
            ...settingsTools(
              externalAccounts: snapshot.data!.$1,
              withSource: snapshot.data!.$2,
              wallets: Provider.of<AllWallets>(context).indexedByPk,
            ),
            ...settingsOfOtherPages(),
          ],
          widget.query,
          english: english ?? const {},
          onMorePage: widget.onMorePage,
        );
        if (results.isEmpty) {
          // The texts that are still loading can hold a match.
          if (english == null) return SizedBox.shrink();
          return NoResults(
            message: widget.onMorePage
                ? "no-pages-or-settings-found".tr()
                : "no-settings-found".tr(),
            noSearchResultsVariation: true,
          );
        }
        return SettingsCard(
          margin: widget.margin,
          // A single letter matches most of the settings.
          isLong: true,
          children: [
            for (var (int i, SettingsSearchResult result) in results.indexed)
              SettingsSearchResultRow(
                // Two shadow accounts of one Cashcaval account have the same name.
                key: ValueKey((
                  result.place + " › " + result.title,
                  results.take(i).where((r) => r.place == result.place && r.title == result.title).length,
                )),
                result: result,
              ),
          ],
        );
      },
    );
  }
}

/// A search result: the setting's title and where it is. A tap opens its page
/// and marks its row, or does what the tile of the More page does.
class SettingsSearchResultRow extends StatelessWidget {
  const SettingsSearchResultRow({required this.result, super.key});
  final SettingsSearchResult result;

  @override
  Widget build(BuildContext context) {
    String title = result.title;
    String? place = result.path.isEmpty ? null : result.place;
    Widget rowThatRuns(VoidCallback onTap) => SettingsContainer(
          title: title,
          description: place,
          icon: result.icon,
          backgroundColor: settingsCardColor(context),
          afterWidget: MoreChevron(
            color: Theme.of(context).colorScheme.secondary,
            size: 30,
          ),
          onTap: onTap,
        );
    if (result.entry case SettingsTapEntry tile) {
      return rowThatRuns(() => tile.onTap(context));
    }
    SettingsPageEntry page = result.page;
    Widget content() {
      SettingsEntry? row = result.row;
      if (row == null) return page.page();
      return SettingHighlightScope(title: row.title, child: page.page());
    }

    if (page is SettingsSheetEntry) {
      return rowThatRuns(
        () => openBottomSheet(
          context,
          PopupFramework(
            title: page.title,
            hasPadding: false,
            child: content(),
          ),
        ),
      );
    }
    return SettingsContainerOpenPage(
      openPage: content(),
      onOpen: page.onOpen,
      onClosed: page.onClosed,
      title: title,
      description: place,
      icon: result.icon,
      backgroundColor: settingsCardColor(context),
    );
  }
}
