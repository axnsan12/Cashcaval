import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/struct/budgetHistoryStorage.dart' show BudgetHistories;
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart' show DatedRates;
import 'package:budget/struct/external/backgroundReads.dart' show backgroundRead;
import 'package:budget/struct/languageMap.dart';
import 'package:budget/struct/privateMode.dart';
import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart' show flashTransaction;
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meta/meta.dart' show isTest;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'large_data.dart';
import 'settle_io.dart';
import 'shown_amounts.dart';
import 'widget_harness.dart';

export 'large_data.dart';

// Opens screens on the data of somebody who has used the app for years, and fails when one builds a long list whole or
// asks the database too often. docs/architecture.md, "Lists that grow with the user's data", says how to build one that
// passes. A test file calls `useLargeData` once and then lists its screens with `largePage` and `largeSheet`.

/// What a screen may cost. A screen that needs a higher limit than these says why.
class ScreenLimits {
  const ScreenLimits({
    this.farTexts = 100,
    this.openQueries = 110,
    this.writeQueries = 70,
    this.repeatedQueries = 0,
    this.readRows = 4000,
    this.rebuiltWidgets = 5000,
    this.visibleInPrivateMode,
  });

  /// The texts that are laid out farther than one screen away. Every row of a list has a text, so their number tells how
  /// many rows were built for nothing, whatever widgets the list uses.
  final int farTexts;

  /// The queries that run when the screen opens. A query for each row goes over it, and so does one for each account.
  final int openQueries;

  /// The queries that run again after one transaction has changed.
  final int writeQueries;

  /// How often the same query, with the same values, runs once more after that change.
  final int repeatedQueries;

  /// The rows that all queries of the opening return, and those after the change. Each becomes an object on the UI thread,
  /// unless `runReads` asked for it.
  /// The large data has twice as many transactions, so a screen that reads all of them goes over the limit.
  final int readRows;

  /// The widgets that one frame builds again after that change. A screen holds a few thousand, and a list that builds
  /// its rows again without need goes over the limit. An animation spreads its work over many frames.
  final int rebuiltWidgets;

  /// The texts that look like amounts and stay visible in private mode, such as exchange rates.
  final RegExp? visibleInPrivateMode;
}

/// The queries that ran, each with its values, and the rows that they returned.
class _QueryLog extends QueryInterceptor {
  final List<String> selects = [];
  final Map<String, int> rows = {};

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    selects.add("$statement $args");
    List<Map<String, Object?>> result = await executor.runSelect(statement, args);
    // On a phone, the rows of these queries stay in another isolate.
    if (Zone.current[backgroundRead] == true) return result;
    rows.update(statement, (n) => n + result.length, ifAbsent: () => result.length);
    return result;
  }

  void clear() {
    selects.clear();
    rows.clear();
  }
}

/// Prints what each screen costs, to set limits: `flutter test --dart-define=report=true test/large_data_pages_test.dart`.
const bool _report = bool.fromEnvironment("report");

final _QueryLog _log = _QueryLog();
late FinanceDatabase _db;

/// The queries that the watchers above every page run after a change.
Map<String, int>? _queriesOfWatchers;
int _amount = 100;

/// Fills one database with the large data for all tests of the file.
void useLargeData() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  Future<void> settings() => loadTestSettings({
    "hasOnboarded": true,
    "locale": "System",
    "selectedWalletPk": LargeData.busyWalletPk,
    "cachedCurrencyExchange": {"usd": 1.0, "eur": 0.9, "ron": 4.5},
    "canShowTransactionActionButtonTip": false,
  });
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
    await loadCurrencyJSON();
    await loadLanguageNamesJSON();
    await settings();
    _db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions).interceptWith(_log));
    await LargeData().fill(_db);
  });
  setUp(() {
    global.database = _db;
    return settings();
  });
}

/// Tests a page.
@isTest
void largePage(
  String name,
  FutureOr<Widget> Function(FinanceDatabase db) page, {
  ScreenLimits limits = const ScreenLimits(),
}) => _largeScreen(name, (context, db) async => pushRoute(context, await page(db)), limits);

/// Tests a sheet, or any other screen that a function opens.
@isTest
void largeSheet(
  String name,
  Future<void> Function(BuildContext context, FinanceDatabase db) open, {
  ScreenLimits limits = const ScreenLimits(),
}) => _largeScreen(name, open, limits);

void _largeScreen(String name, Future<void> Function(BuildContext, FinanceDatabase) open, ScreenLimits limits) {
  testWidgets("$name stays light with large data, and hides its amounts in private mode", (tester) async {
    BuildContext context = await pumpLargeApp(tester);
    await _settleQueries(tester);
    if (_queriesOfWatchers == null) {
      _log.clear();
      await _changeTransaction(tester);
      _queriesOfWatchers = _count(_log.selects);
    }

    _log.clear();
    await tester.runAsync(() async {
      // Not awaited, because many of them end when the screen closes.
      unawaited(open(context, _db));
      await pumpEventQueue();
    });
    await _settleQueries(tester);
    _Texts texts = _Texts.of(tester);
    List<String> opening = [..._log.selects];
    Map<String, int> openingRows = {..._log.rows};

    _log.clear();
    int rebuilt = await _mostRebuiltInFrame(() => _changeTransaction(tester));
    Map<String, int> change = _count(_log.selects);
    for (MapEntry<String, int> query in _queriesOfWatchers!.entries) {
      int own = (change[query.key] ?? 0) - query.value;
      own > 0 ? change[query.key] = own : change.remove(query.key);
    }
    int changing = change.values.fold(0, (sum, n) => sum + n);

    Map<String, int> changingRows = {..._log.rows};

    if (_report) {
      int sum(Map<String, int> rows) => rows.values.fold(0, (sum, n) => sum + n);
      debugPrint(
        "$name: far texts ${texts.far}, open queries ${opening.length}, change queries $changing, "
        "repeated ${changing - change.length}, rows ${sum(openingRows)} and ${sum(changingRows)}, rebuilt $rebuilt",
      );
    }

    privateMode.value = const PrivateMode(hides: HiddenAmounts.all);
    await settle(tester, rounds: 3, step: const Duration(milliseconds: 400));
    List<String> amounts = shownAmounts(tester, except: limits.visibleInPrivateMode);
    privateMode.value = const PrivateMode();

    // Closes the app, and lets the last timers of the screen run out.
    await tester.pumpWidget(Container());
    await settle(tester, rounds: 5, step: const Duration(seconds: 5));

    expect(texts.onScreen, greaterThanOrEqualTo(3), reason: "$name didn't open");
    expect(
      amounts,
      isEmpty,
      reason:
          "$name shows amounts that private mode hides. Format them with convertToMoney, and draw them with TextFont or "
          "FogRichText (docs/features/private-mode.md §5)",
    );
    expect(
      texts.far,
      lessThanOrEqualTo(limits.farTexts),
      reason: "$name builds rows far from the screen. Most of them are in:\n" + _top(texts.places),
    );
    expect(
      opening.length,
      lessThanOrEqualTo(limits.openQueries),
      reason:
          "$name asks the database too often when it opens. The most frequent queries:\n" +
          _top(_count(opening.map(_withoutValues))),
    );
    expect(
      changing,
      lessThanOrEqualTo(limits.writeQueries),
      reason:
          "$name asks the database too often after one change. The most frequent queries:\n" +
          _top(
            _count([
              for (var q in change.entries)
                for (int i = 0; i < q.value; i++) _withoutValues(q.key),
            ]),
          ),
    );
    expect(
      changing - change.length,
      lessThanOrEqualTo(limits.repeatedQueries),
      reason:
          "$name loads the same data several times after one change:\n" +
          _top({
            for (var q in change.entries)
              if (q.value > 1) q.key: q.value,
          }),
    );
    for ((String, Map<String, int>) part in [("opens", openingRows), ("follows one change", changingRows)]) {
      expect(
        part.$2.values.fold(0, (sum, n) => sum + n),
        lessThanOrEqualTo(limits.readRows),
        reason: "$name reads too many rows when it ${part.$1}. The queries with the most:\n" + _top(part.$2),
      );
    }
    expect(
      rebuilt,
      lessThanOrEqualTo(limits.rebuiltWidgets),
      reason: "$name builds too many widgets again in one frame after one change",
    );
  });
}

/// Runs [action] and returns the most widgets that one frame built again meanwhile.
Future<int> _mostRebuiltInFrame(Future<void> Function() action) async {
  int most = 0, inFrame = 0;
  Duration? frame;
  RebuildDirtyWidgetCallback? previous = debugOnRebuildDirtyWidget;
  debugOnRebuildDirtyWidget = (_, _) {
    Duration now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    inFrame = now == frame ? inFrame + 1 : 1;
    frame = now;
    if (inFrame > most) most = inFrame;
  };
  try {
    await action();
  } finally {
    debugOnRebuildDirtyWidget = previous;
  }
  return most;
}

Map<String, int> _count(Iterable<String> texts) {
  Map<String, int> counts = {};
  for (String text in texts) counts.update(text, (n) => n + 1, ifAbsent: () => 1);
  return counts;
}

String _top(Map<String, int> counts) {
  List<MapEntry<String, int>> sorted = counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  return [
    for (MapEntry<String, int> e in sorted.take(6))
      "${e.value} × ${e.key.length > 300 ? e.key.substring(0, 300) + "…" : e.key}",
  ].join("\n");
}

String _withoutValues(String query) => query.substring(0, query.lastIndexOf(" ["));

/// The texts that are laid out, by their distance from the screen.
class _Texts {
  int onScreen = 0;
  int far = 0;

  /// The far texts by the widgets around them.
  Map<String, int> places = {};

  _Texts.of(WidgetTester tester) {
    Rect screen = Offset.zero & (tester.view.physicalSize / tester.view.devicePixelRatio);
    // A list builds a part of a screen ahead. What is within one screen counts as near.
    Rect around = Rect.fromLTRB(-screen.width, -screen.height, 2 * screen.width, 2 * screen.height);
    void visit(Element element) {
      if (element.widget is RichText) {
        RenderBox text = element.renderObject! as RenderBox;
        if (text.hasSize) {
          Rect box = MatrixUtils.transformRect(text.getTransformTo(null), Offset.zero & text.size);
          if (box.overlaps(screen)) {
            onScreen++;
          } else if (!box.overlaps(around)) {
            far++;
            places.update(_placeOf(element), (n) => n + 1, ifAbsent: () => 1);
          }
        }
      }
      element.visitChildren(visit);
    }

    visit(tester.binding.rootElement!);
  }

  static final RegExp _ofTheApp = RegExp("Page|Sheet|Popup|Entry|Row|List|Column|Items|Picker|Card|Container");

  static String _placeOf(Element text) {
    List<String> names = [];
    text.visitAncestorElements((element) {
      String name = element.widget.runtimeType.toString();
      if (_ofTheApp.hasMatch(name) &&
          !name.contains("Listener") &&
          !const {"Row", "Column", "Container", "AnimatedContainer"}.contains(name)) {
        names.add(name);
      }
      return names.length < 5;
    });
    return names.join(" in ");
  }
}

/// Pumps until the queries have come to an end, and the animations that their results start.
Future<void> _settleQueries(WidgetTester tester) async {
  int quiet = 0, seen = -1;
  for (int i = 0; i < 60 && quiet < 5; i++) {
    await settle(tester, rounds: 1, step: const Duration(milliseconds: 100));
    quiet = _log.selects.length == seen ? quiet + 1 : 0;
    seen = _log.selects.length;
  }
  await settle(tester, rounds: 3, step: const Duration(milliseconds: 400));
}

/// Adds a transaction and changes one of the newest, in one write, and flashes the row, as saving a page does.
Future<void> _changeTransaction(WidgetTester tester) async {
  _amount++;
  await tester.runAsync(
    () => _db.transaction(() async {
      Transaction changed = await _db.getTransactionFromPk("t3");
      await _db.into(_db.transactions).insert(changed.copyWith(transactionPk: "added$_amount"));
      await (_db.update(
        _db.transactions,
      )..where((t) => t.transactionPk.equals("t3"))).write(TransactionsCompanion(amount: Value(-_amount.toDouble())));
    }),
  );
  flashTransaction("t3");
  await _settleQueries(tester);
}

/// Shows an empty page below the app's own watchers, on a phone. Returns its context.
Future<BuildContext> pumpLargeApp(WidgetTester tester) async {
  tester.view.physicalSize = const Size(384, 853);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  const Key emptyPage = ValueKey("empty-page");
  await tester.pumpWidget(
    EasyLocalization(
      supportedLocales: const [Locale("en")],
      startLocale: const Locale("en"),
      fallbackLocale: const Locale("en"),
      saveLocale: false,
      path: "unused",
      assetLoader: const EnglishTranslations(),
      child: Builder(
        builder: (context) => MaterialApp(
          navigatorKey: navigatorKey,
          theme: getLightTheme(),
          localizationsDelegates: context.localizationDelegates,
          supportedLocales: context.supportedLocales,
          locale: context.locale,
          builder: (context, child) => WatchAllWallets(
            child: WatchAllCategories(
              child: WatchAllTags(
                child: WatchAllPeople(
                  child: WatchDatedRates(
                    child: WatchBudgetHistories(
                      child: WatchAllComposites(
                        child: WatchAllLinks(
                          child: WatchLinkedEntries(
                            // The stream of WatchSelectedWalletPk can be listened to only once.
                            child: StreamProvider<SelectedWalletPk>.value(
                              initialData: SelectedWalletPk(selectedWalletPk: LargeData.busyWalletPk),
                              value: const Stream.empty(),
                              child: Stack(
                                children: [
                                  RebuildOnPrivateMode(child: child!),
                                  GlobalSnackbar(key: snackbarKey),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          home: Scaffold(
            body: Builder(
              key: emptyPage,
              builder: (context) {
                // The watchers start to listen when somebody reads them. In the app, Home has done that.
                Provider.of<AllWallets>(context);
                Provider.of<AllTags>(context);
                Provider.of<AllPeople>(context);
                Provider.of<BudgetHistories>(context);
                Provider.of<DatedRates>(context);
                allCompositesOf(context);
                allLinksOf(context);
                isLinkedEntry(context, const CashcavalEntryRef(transactionPk: ""));
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      ),
    ),
  );
  await settle(tester);
  return tester.element(find.byKey(emptyPage));
}
