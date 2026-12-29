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
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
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
  int get steps => entry is SettingsActionEntry ? 0 : path.length;

  IconData? get icon => (page.icon ?? (path.first as SettingsPageEntry).icon)
      ?.call();

  String get title => entry.title.capitalizeFirst;

  /// The titles that lead to the setting: "General › Navigation Bar".
  String get place => [
        for (SettingsEntry e in path) ...[e.header, e.title],
        entry.header,
      ].nonNulls.map((title) => title.capitalizeFirst).join(" › ");
}

/// Returns the available settings under [entries] that match [query], the best
/// matches first. [english] holds the English translations when the app runs in
/// another language.
List<SettingsSearchResult> searchSettings(
  BuildContext context,
  List<SettingsEntry> entries,
  String query, {
  Map<String, dynamic> english = const {},
}) {
  List<(int, SettingsSearchResult)> found = [];
  List<String> texts(String? key) => [
        if (key != null) ...[
          key.tr(),
          if (english[key] is String) english[key] as String,
        ],
      ];
  void visit(SettingsEntry entry, List<SettingsEntry> path) {
    if (entry.isRepeat || !entry.isAvailable(context)) return;
    if (entry is! SettingsSheetEntry) {
      int? rank = rankSetting(
        query,
        SettingTexts(
          titles: [
            entry.title,
            if (entry.englishTitle(english) case String title) title,
          ],
          words: texts(entry.words),
          descriptions: texts(entry.description),
          places: [
            for (SettingsEntry e in path) e.title,
            if (entry.header case String header) header,
          ],
        ),
      );
      if (rank != null) found.add((rank, SettingsSearchResult(entry, path)));
    }
    for (SettingsEntry child in entry.settings) visit(child, [...path, entry]);
  }

  for (SettingsEntry entry in entries) visit(entry, const []);
  // Among equally good matches, the ones that take fewer steps to reach come
  // first, then the order of the pages.
  mergeSort(
    found,
    compare: (a, b) => a.$1 != b.$1
        ? a.$1.compareTo(b.$1)
        : a.$2.steps.compareTo(b.$2.steps),
  );
  return [for ((int, SettingsSearchResult) match in found) match.$2];
}

/// Shows a search field above [child], and the matching settings in place of
/// [child] while the field has text.
class SettingsSearch extends StatefulWidget {
  const SettingsSearch({required this.child, super.key});
  final Widget child;

  @override
  State<SettingsSearch> createState() => _SettingsSearchState();
}

class _SettingsSearchState extends State<SettingsSearch> {
  final TextEditingController controller = TextEditingController();
  String query = "";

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
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsetsDirectional.only(
            // The More page's tiles are above the field with side navigation.
            top: getIsFullScreen(context) ? 10 : 0,
            bottom: 5,
          ),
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
                  labelText: "search-settings".tr(),
                  icon: query.isNotEmpty
                      ? null
                      : outlined
                          ? Icons.search_outlined
                          : Icons.search_rounded,
                  // Keeps the text clear of the button that empties the field.
                  paddingRight: query.isEmpty ? 12 : 48,
                  padding: const EdgeInsetsDirectional.symmetric(horizontal: 13),
                  onChanged: search,
                  onSubmitted: search,
                ),
                // Takes the height of the field, so the field doesn't grow.
                if (query.isNotEmpty)
                  PositionedDirectional(
                    top: 0,
                    bottom: 0,
                    end: 13,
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
              : SettingsSearchResults(query: query),
        ),
      ],
    );
  }
}

/// Lists the settings that match [query].
class SettingsSearchResults extends StatefulWidget {
  const SettingsSearchResults({required this.query, super.key});
  final String query;

  @override
  State<SettingsSearchResults> createState() => _SettingsSearchResultsState();
}

class _SettingsSearchResultsState extends State<SettingsSearchResults> {
  late final Stream<List<ExternalAccount>> externalAccounts =
      database.externalAccountsDao.watchAccounts();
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
    return StreamBuilder<List<ExternalAccount>>(
      stream: externalAccounts,
      builder: (context, snapshot) {
        List<SettingsSearchResult> results = searchSettings(
          context,
          [
            ...settingsSections(),
            ...settingsTools(externalAccounts: snapshot.data ?? const []),
            ...settingsOfOtherPages(),
          ],
          widget.query,
          english: english ?? const {},
        );
        if (results.isEmpty) {
          // The texts that are still loading can hold a match.
          if (!snapshot.hasData || english == null) return SizedBox.shrink();
          return NoResults(
            message: "no-settings-found".tr(),
            noSearchResultsVariation: true,
          );
        }
        return SettingsCard(
          children: [
            for (SettingsSearchResult result in results)
              SettingsSearchResultRow(
                key: ValueKey(result.place + " › " + result.title),
                result: result,
              ),
          ],
        );
      },
    );
  }
}

/// A search result: the setting's title and where it is. A tap opens its page
/// and marks its row.
class SettingsSearchResultRow extends StatelessWidget {
  const SettingsSearchResultRow({required this.result, super.key});
  final SettingsSearchResult result;

  @override
  Widget build(BuildContext context) {
    SettingsPageEntry page = result.page;
    String title = result.title;
    String? place = result.path.isEmpty ? null : result.place;
    Widget content() {
      SettingsEntry? row = result.row;
      if (row == null) return page.page();
      return SettingHighlightScope(title: row.title, child: page.page());
    }

    if (page is SettingsSheetEntry) {
      return SettingsContainer(
        title: title,
        description: place,
        icon: result.icon,
        backgroundColor: settingsCardColor(context),
        afterWidget: MoreChevron(
          color: Theme.of(context).colorScheme.secondary,
          size: 30,
        ),
        onTap: () => openBottomSheet(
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
