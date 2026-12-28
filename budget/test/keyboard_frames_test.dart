import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/main.dart' show App;
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/addCategoryPage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/widgets/transactionItems/pageItems.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/languageMap.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/textSizeScope.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column, View;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter/services.dart' hide TextInput;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Android sends new insets on every frame while the keyboard opens or closes. These tests step through
// such an animation and count what builds again and which queries run. Data is invented.

class _CountsQueries extends QueryInterceptor {
  int selects = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
      QueryExecutor executor, String statement, List<Object?> args) {
    selects++;
    return super.runSelect(executor, statement, args);
  }
}

const double _navigationBar = 24;

void _setKeyboard(WidgetTester tester, double height) {
  tester.view.viewInsets = FakeViewPadding(bottom: height);
  // The keyboard covers the system's navigation bar, so the padding shrinks as it opens.
  tester.view.padding = FakeViewPadding(
    top: 40,
    bottom: (_navigationBar - height).clamp(0, _navigationBar).toDouble(),
  );
}

// Runs `action` and returns how often each widget type was built again meanwhile.
Future<Map<Type, int>> _rebuildsDuring(Future<void> Function() action) async {
  Map<Type, int> rebuilds = {};
  RebuildDirtyWidgetCallback? previous = debugOnRebuildDirtyWidget;
  debugOnRebuildDirtyWidget = (Element element, _) {
    rebuilds.update(element.widget.runtimeType, (n) => n + 1, ifAbsent: () => 1);
  };
  try {
    await action();
  } finally {
    debugOnRebuildDirtyWidget = previous;
  }
  return rebuilds;
}

// Opens the keyboard to 300 over ten frames, then closes it over ten frames. Between two frames, the
// database gets time to answer queries that the frame started.
Future<Map<Type, int>> _animateKeyboard(WidgetTester tester) =>
    _rebuildsDuring(() async {
      for (int step in [for (int i = 1; i <= 10; i++) i, for (int i = 9; i >= 0; i--) i]) {
        _setKeyboard(tester, step * 30);
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(pumpEventQueue);
      }
    });

void _usePhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  tester.view.viewPadding = const FakeViewPadding(top: 40, bottom: _navigationBar);
  _setKeyboard(tester, 0);
  addTearDown(tester.view.reset);
}

Finder _input(String labelKey) => find.byWidgetPredicate(
    (widget) => widget is TextInput && widget.labelText == labelKey.tr());

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    entireAppLoaded = false;
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
    await loadCurrencyJSON();
    await loadLanguageNamesJSON();
  });

  setUp(() => loadTestSettings({
        "hasOnboarded": true,
        "locale": "System",
        "selectedWalletPk": "card",
        "canShowTransactionActionButtonTip": false,
        "notificationsUpcomingTransactions": false,
      }));

  group("the app", () {
    late _CountsQueries queries;

    // Shows the whole app, as main.dart builds it, with the editor open on a transaction.
    Future<void> openEditor(WidgetTester tester) async {
      for (String channel in [
        "plugins.flutter.io/quick_actions",
        "com.llfbandit.app_links/messages",
        "com.llfbandit.app_links/events",
      ]) {
        tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(MethodChannel(channel), (_) async => null);
        addTearDown(() => tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(MethodChannel(channel), null));
      }
      _usePhone(tester);
      queries = _CountsQueries();
      FinanceDatabase db = await openTestDatabase(tester, interceptor: queries);
      Transaction shop = await dbRun(tester, () async {
        for (int day = 0; day < 12; day++) {
          await db.into(db.transactions).insert(TransactionsCompanion.insert(
                transactionPk: Value("shop$day"),
                name: "Shop $day",
                amount: -10.0 - day,
                note: "",
                categoryFk: "food",
                walletFk: Value("card"),
                paid: Value(true),
                dateCreated: Value(DateTime.now().subtract(Duration(days: day))),
              ));
        }
        return db.getTransactionFromPk("shop3");
      });
      await tester.pumpWidget(EasyLocalization(
        supportedLocales: const [Locale("en")],
        startLocale: const Locale("en"),
        fallbackLocale: const Locale("en"),
        saveLocale: false,
        path: "unused",
        assetLoader: const EnglishTranslations(),
        child: const App(),
      ));
      await settle(tester);
      // Lets the timeout of the loading bar pass, which the app shows for its work at the start.
      await tester.pump(const Duration(seconds: 6));
      pushRoute(
        navigatorKey.currentContext!,
        AddTransactionPage(
          transaction: shop,
          routesToPopAfterDelete: RoutesToPopAfterDelete.One,
        ),
      );
      await settle(tester);
      await settle(tester);
      expect(find.byType(AddTransactionPage), findsOneWidget);
    }

    void expectQuiet(Map<Type, int> rebuilds) {
      for (Type type in [
        WatchAllWallets,
        WatchDatedRates,
        WatchBudgetHistories,
        WatchAllTags,
        WatchAllPeople,
        WatchAllComposites,
        WatchAllLinks,
        WatchLinkedEntries,
        AddTransactionPage,
        PageFramework,
      ]) {
        expect(rebuilds[type] ?? 0, 0, reason: "$type was built again");
      }
      expect(queries.selects, 0);
    }

    testWidgets("keeps its pages and runs no query while the keyboard moves",
        (tester) async {
      await openEditor(tester);
      queries.selects = 0;
      Map<Type, int> rebuilds = await _animateKeyboard(tester);
      expectQuiet(rebuilds);
      // Neither the editor nor the home page under it builds its texts again. The home page's
      // indicator for pulling down is the exception: it reads the padding, which changes once each way.
      expect(rebuilds[TextFont] ?? 0, lessThanOrEqualTo(2));
      // The keyboard's frames did reach the page.
      expect(rebuilds[Scaffold], greaterThan(0));
    });

    testWidgets("makes room for the keyboard", (tester) async {
      await openEditor(tester);
      Finder list = find.descendant(
          of: find.byType(AddTransactionPage), matching: find.byType(CustomScrollView));
      double bottom = tester.getBottomLeft(list.first).dy;
      _setKeyboard(tester, 300);
      await tester.pump();
      expect(tester.getBottomLeft(list.first).dy, closeTo(bottom - 300, 0.1));
      _setKeyboard(tester, 0);
      await tester.pump();
      expect(tester.getBottomLeft(list.first).dy, closeTo(bottom, 0.1));
    });

    testWidgets("focusing the title or the note keeps the editor", (tester) async {
      await openEditor(tester);
      MinimizeKeyboardFABOverlay closeButton() =>
          tester.widget(find.byType(MinimizeKeyboardFABOverlay));
      for (String field in ["title-placeholder", "notes-placeholder"]) {
        bool isNote = field == "notes-placeholder";
        await tester.ensureVisible(_input(field));
        await settle(tester);
        queries.selects = 0;
        Map<Type, int> rebuilds = await _rebuildsDuring(() async {
          await tester.tap(_input(field));
          await tester.pump();
          await tester.pump();
        });
        expectQuiet(rebuilds);
        expect(closeButton().isEnabled, isNote);

        expectQuiet(await _animateKeyboard(tester));

        rebuilds = await _rebuildsDuring(() async {
          FocusManager.instance.primaryFocus!.unfocus();
          await tester.pump();
          await tester.pump();
        });
        expectQuiet(rebuilds);
        expect(closeButton().isEnabled, isFalse);
      }
    });
  });

  group("the page frame", () {
    Map<String, Widget Function()> pages = {
      "budget": () => AddBudgetPage(routesToPopAfterDelete: RoutesToPopAfterDelete.None),
      "account": () => AddWalletPage(routesToPopAfterDelete: RoutesToPopAfterDelete.None),
      "category": () => AddCategoryPage(routesToPopAfterDelete: RoutesToPopAfterDelete.None),
      "itemized transaction": () => AddTransactionPage(
            routesToPopAfterDelete: RoutesToPopAfterDelete.None,
            startWithItems: StartWithItems(
              draft: CompositeDraft(
                name: "Market",
                walletPk: "card",
                date: DateTime(2026, 11, 3),
                items: [
                  CompositeItemDraft(
                      name: "Bread", amount: -4, kind: CompositeItemKind.expense, categoryPk: "food"),
                ],
              ),
            ),
          ),
    };
    for (MapEntry<String, Widget Function()> page in pages.entries) {
      testWidgets("of the ${page.key} page stays while the keyboard moves",
          (tester) async {
        _usePhone(tester);
        await openTestDatabase(tester);
        await pumpAndOpen(tester, (context) => pushRoute(context, page.value()));
        await settle(tester);
        expect(find.byType(PageFramework), findsOneWidget);
        Map<Type, int> rebuilds = await _animateKeyboard(tester);
        expect(rebuilds[PageFramework] ?? 0, 0);
        expect(rebuilds[Scaffold], greaterThan(0));
      });
    }
  });

  group("Text Size", () {
    Widget app(double factor, Widget child) => MaterialApp(
          theme: getLightTheme(),
          builder: (context, page) => TextSizeScope(factor: factor, child: page!),
          home: child,
        );

    testWidgets("follows its setting and the system, and keeps the open page",
        (tester) async {
      _usePhone(tester);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      late BuildContext inner;
      Widget page = Scaffold(
        body: Column(children: [
          Builder(builder: (context) {
            inner = context;
            return Text("Rent", textScaler: MediaQuery.textScalerOf(context));
          }),
          const TextField(),
        ]),
      );
      double shown() => tester.widget<Text>(find.text("Rent")).textScaler!.scale(10);

      await tester.pumpWidget(app(1, page));
      await tester.enterText(find.byType(TextField), "typed");
      expect(shown(), 10);
      for (double factor in [1.5, 0.6, 1.2, 1]) {
        await tester.pumpWidget(app(factor, page));
        expect(shown(), closeTo(10 * factor, 0.001));
        expect(find.text("typed"), findsOneWidget);
      }

      await tester.pumpWidget(app(1.5, page));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await tester.pump();
      expect(shown(), closeTo(30, 0.001));

      _setKeyboard(tester, 300);
      await tester.pump();
      expect(MediaQueryData.fromView(View.of(inner)).viewInsets.bottom, 300);
      expect(shown(), closeTo(30, 0.001));
    });

    testWidgets("builds nothing below it for the keyboard", (tester) async {
      _usePhone(tester);
      int builds = 0;
      Widget page = Builder(builder: (context) {
        builds++;
        return const Placeholder();
      });
      for (double factor in [1.0, 1.3]) {
        await tester.pumpWidget(app(factor, page));
        builds = 0;
        await _animateKeyboard(tester);
        expect(builds, 0);
      }
    });
  });
}
