import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

const Size phone = Size(360, 800);

// The height of Android's navigation bar with three buttons, and with gestures.
const double threeButtons = 48;
const double gestures = 24;

const Key mainKey = ValueKey("main");
const Key otherKey = ValueKey("other");

// The longest labels that the transaction editor shows side by side, in Romanian.
const String longMain = "Salvează modificările";
const String longSide = "Se stabilește?";

final Finder shade = find.byKey(const ValueKey("button-system-bar-shade"));

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(loadTestSettings);

  BottomButton button(Key key, String label, {Color? color}) =>
      BottomButton(key: key, label: label, color: color, onTap: () {});

  void setScreen(WidgetTester tester, double systemBar) {
    tester.view.physicalSize = phone;
    tester.view.devicePixelRatio = 1;
    tester.view.viewPadding = FakeViewPadding(top: 24, bottom: systemBar);
    tester.view.padding = FakeViewPadding(top: 24, bottom: systemBar);
    addTearDown(tester.view.reset);
  }

  // Shows `bar` at the bottom of a page with an app bar, like PageFramework does.
  Future<void> pumpBar(
    WidgetTester tester,
    Widget bar, {
    double systemBar = threeButtons,
    double textScale = 1,
    ThemeData? theme,
  }) async {
    setScreen(tester, systemBar);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme ?? getLightTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Stack(
          children: [
            Scaffold(appBar: AppBar()),
            Align(alignment: AlignmentDirectional.bottomCenter, child: bar),
          ],
        ),
      ),
    );
  }

  Rect rectOf(WidgetTester tester, Key key) => tester.getRect(find.byKey(key));

  Rect shadeOf(WidgetTester tester, Key key) =>
      tester.getRect(find.descendant(of: find.byKey(key), matching: shade));

  // The label is whole, inside its button and centred in the part above the system bar.
  void expectLabelFits(WidgetTester tester, Key key, double systemBar) {
    Finder text = find.descendant(
      of: find.byKey(key),
      matching: find.byType(RichText),
    );
    RenderParagraph paragraph = tester.renderObject(text);
    expect(paragraph.didExceedMaxLines, isFalse);
    Rect label = tester.getRect(text);
    Rect box = rectOf(tester, key);
    expect(label.left, greaterThanOrEqualTo(box.left + 20 - 0.01));
    expect(label.right, lessThanOrEqualTo(box.right - 20 + 0.01));
    expect(label.center.dx, closeTo(box.center.dx, 1));
    expect(label.center.dy, closeTo((box.top + 800 - systemBar) / 2, 2));
    // No word is broken over two lines.
    String words = paragraph.text.toPlainText();
    for (int i = 1; i < words.length; i++) {
      if (words[i] == " " || words[i - 1] == " ") continue;
      double line(int offset) => paragraph
          .getOffsetForCaret(TextPosition(offset: offset), Rect.zero)
          .dy;
      expect(line(i), line(i - 1), reason: "'$words' breaks at $i");
    }
  }

  void expectSideBySide(WidgetTester tester, double systemBar) {
    Rect main = rectOf(tester, mainKey);
    Rect other = rectOf(tester, otherKey);
    expect(other.top, main.top);
    expect(main.bottom, 800);
    expect(other.bottom, 800);
    if (systemBar == 0) {
      expect(shade, findsNothing);
    } else {
      expect(shadeOf(tester, mainKey).top, 800 - systemBar);
      expect(shadeOf(tester, otherKey).top, 800 - systemBar);
    }
    Rect left = main.left < other.left ? main : other;
    Rect right = main.left < other.left ? other : main;
    expect(left.left, 0);
    expect(right.right, 360);
    expect(right.left - left.right, closeTo(bottomButtonGap, 0.01));
  }

  BorderRadius? cornersOf(WidgetTester tester, Key key) => tester
      .widget<Material>(
        find.descendant(of: find.byKey(key), matching: find.byType(Material)),
      )
      .borderRadius as BorderRadius?;

  group('one button', () {
    for (double textScale in [1.0, 1.3]) {
      for (double systemBar in [threeButtons, gestures]) {
        testWidgets(
          'continues under a system bar of $systemBar at text scale $textScale',
          (tester) async {
            await pumpBar(
              tester,
              BottomButtonBar(main: button(mainKey, longMain)),
              systemBar: systemBar,
              textScale: textScale,
            );
            Rect box = rectOf(tester, mainKey);
            expect((box.left, box.right, box.bottom), (0, 360, 800));
            expect(
              tester.getRect(shade),
              Rect.fromLTRB(0, 800 - systemBar, 360, 800),
            );
            expectLabelFits(tester, mainKey, systemBar);
            expect(cornersOf(tester, mainKey), bottomBarBorderRadius);
          },
        );
      }
    }

    testWidgets('has no darker part without a system bar', (tester) async {
      await pumpBar(
        tester,
        BottomButtonBar(main: button(mainKey, longMain)),
        systemBar: 0,
      );
      double height = rectOf(tester, mainKey).height;
      expect(rectOf(tester, mainKey).bottom, 800);
      expect(shade, findsNothing);
      expectLabelFits(tester, mainKey, 0);
      // The app bar's own style stays.
      expect(
        SystemChrome.latestStyle?.systemNavigationBarIconBrightness,
        Brightness.dark,
      );

      // The system bar adds its own height and nothing else.
      await pumpBar(tester, BottomButtonBar(main: button(mainKey, longMain)));
      expect(rectOf(tester, mainKey).height, height + threeButtons);
    });

    testWidgets('shrinks as one piece while it is pressed', (tester) async {
      await pumpBar(tester, BottomButtonBar(main: button(mainKey, longMain)));
      TestGesture press = await tester.startGesture(
        tester.getCenter(find.text(longMain)),
      );
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump(const Duration(milliseconds: 300));
      Rect part = tester.getRect(shade);
      expect(part.width, closeTo(360 * 0.95, 0.1));
      expect(part.height, closeTo(threeButtons * 0.95, 0.1));
      expect(part.bottom, closeTo(800, 0.1));
      await press.up();
      await tester.pumpAndSettle();
      expect(tester.getRect(shade).width, 360);
    });

    testWidgets('takes a tap on the part under the system bar', (tester) async {
      int taps = 0;
      await pumpBar(
        tester,
        SaveBottomButton(label: "Save", onTap: () => taps++),
      );
      await tester.tap(shade);
      await tester.pumpAndSettle();
      expect(taps, 1);
    });
  });

  group('two buttons of the transaction editor', () {
    for (double textScale in [1.0, 1.3]) {
      for (double systemBar in [threeButtons, gestures, 0.0]) {
        testWidgets(
          'share their edges over a system bar of $systemBar at text scale $textScale',
          (tester) async {
            await pumpBar(
              tester,
              BottomButtonBar(
                main: button(mainKey, longMain),
                side: button(otherKey, longSide),
              ),
              systemBar: systemBar,
              textScale: textScale,
            );
            expectSideBySide(tester, systemBar);
            expect(rectOf(tester, otherKey).width, lessThanOrEqualTo(180));
            expectLabelFits(tester, mainKey, systemBar);
            expectLabelFits(tester, otherKey, systemBar);
            expect(cornersOf(tester, mainKey), bottomBarBorderRadius);
            expect(cornersOf(tester, otherKey), bottomBarBorderRadius);
          },
        );
      }
    }

    testWidgets('a short label leaves the rest of the width to the main button', (
      tester,
    ) async {
      await pumpBar(
        tester,
        BottomButtonBar(
          main: button(mainKey, "Save Changes"),
          side: button(otherKey, "Pay?"),
        ),
      );
      expectSideBySide(tester, threeButtons);
      expect(rectOf(tester, otherKey).width, lessThan(90));
    });

    testWidgets('stay aligned while the second one appears and disappears', (
      tester,
    ) async {
      // At this scale both labels take two lines next to each other, and the main one takes one line
      // alone.
      Future<void> pump({required bool side}) => pumpBar(
        tester,
        BottomButtonBar(
          main: button(mainKey, longMain),
          side: side ? button(otherKey, longSide) : null,
        ),
        textScale: 1.3,
      );
      await pump(side: false);
      expect(rectOf(tester, mainKey).width, 360);
      for (bool side in [true, false]) {
        await pump(side: side);
        for (int i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 40));
          Rect main = rectOf(tester, mainKey);
          expect(main.bottom, 800);
          for (Element e in shade.evaluate()) {
            expect(tester.getRect(find.byElementPredicate((x) => x == e)).top, 752);
          }
          if (find.byKey(otherKey).evaluate().isNotEmpty) {
            Rect other = rectOf(tester, otherKey);
            expect((other.top, other.bottom), (main.top, main.bottom));
          }
          expect(tester.takeException(), isNull);
        }
        expect(find.byKey(otherKey), side ? findsOneWidget : findsNothing);
        expect(
          rectOf(tester, mainKey).width,
          side ? lessThan(230) : 360,
        );
      }
    });
  });

  group('two buttons of the same width', () {
    for (double textScale in [1.0, 1.3]) {
      testWidgets('share their edges at text scale $textScale', (tester) async {
        await pumpBar(
          tester,
          BottomButtonPair(
            other: button(otherKey, "Scanează din nou"),
            main: button(mainKey, "Folosește articolele"),
          ),
          textScale: textScale,
        );
        expectSideBySide(tester, threeButtons);
        expect(
          rectOf(tester, mainKey).width,
          closeTo(rectOf(tester, otherKey).width, 0.01),
        );
        expectLabelFits(tester, mainKey, threeButtons);
        expectLabelFits(tester, otherKey, threeButtons);
      });
    }

    testWidgets('stand on top of each other with large text', (tester) async {
      await pumpBar(
        tester,
        BottomButtonPair(
          other: button(otherKey, "Vezi tranzacțiile"),
          main: button(mainKey, "Folosește articolele"),
        ),
        textScale: 1.5,
      );
      Rect main = rectOf(tester, mainKey);
      Rect other = rectOf(tester, otherKey);
      expect((main.width, other.width), (360, 360));
      expect(other.top - main.bottom, bottomButtonGap);
      expect(other.bottom, 800);
      expect(shade, findsOneWidget);
      expectLabelFits(tester, otherKey, threeButtons);
    });

    testWidgets('no gap runs behind the system icons', (tester) async {
      await pumpBar(
        tester,
        BottomButtonPair(
          other: button(otherKey, "Rescan"),
          main: button(mainKey, "Use Items"),
        ),
      );
      Rect gap = tester.getRect(
        find.byKey(const ValueKey("bottom-button-gap-shade")),
      );
      expect((gap.top, gap.bottom), (752, 800));
      expect(gap.left, lessThan(rectOf(tester, otherKey).right));
      expect(gap.right, greaterThan(rectOf(tester, mainKey).left));
    });
  });

  group('colours', () {
    // Android draws dark navigation icons in black at 60 %.
    double contrast(Color background, Brightness icons) {
      double back = background.computeLuminance();
      double icon = icons == Brightness.light
          ? 1
          : darkenPastel(background, amount: 0.6).computeLuminance();
      return icon > back
          ? (icon + 0.05) / (back + 0.05)
          : (back + 0.05) / (icon + 0.05);
    }

    for (bool materialYou in [true, false]) {
      for (Brightness brightness in Brightness.values) {
        testWidgets(
          'are darker under the system bar, and its icons readable: '
          '${brightness.name}, Material You $materialYou',
          (tester) async {
            await loadTestSettings({"materialYou": materialYou});
            ThemeData theme = brightness == Brightness.light
                ? getLightTheme()
                : getDarkTheme();
            Color tertiary = theme.colorScheme.tertiaryContainer;
            BottomButton plain = button(mainKey, "Save");
            BottomButton light = button(otherKey, "Paid", color: tertiary);
            BottomButton disabled = BottomButton(
              key: mainKey,
              label: "Save",
              disabled: true,
              onTap: () {},
            );
            for (Widget bar in [
              BottomButtonBar(main: plain),
              BottomButtonBar(main: light),
              BottomButtonBar(main: disabled),
              BottomButtonBar(main: plain, side: light),
              BottomButtonPair(other: light, main: disabled),
            ]) {
              await pumpBar(tester, bar, theme: theme);
              await tester.pumpAndSettle();
              Brightness icons =
                  SystemChrome.latestStyle!.systemNavigationBarIconBrightness!;
              for (Element element in find.byType(Button).evaluate()) {
                Finder self = find.byElementPredicate((e) => e == element);
                Color own = tester
                    .widget<Material>(
                      find.descendant(of: self, matching: find.byType(Material)),
                    )
                    .color!;
                Color under = Color.alphaBlend(
                  tester
                      .widget<ColoredBox>(
                        find.descendant(of: self, matching: shade),
                      )
                      .color,
                  own,
                );
                expect(
                  under.computeLuminance(),
                  lessThan(own.computeLuminance() * 0.75),
                );
                expect(contrast(under, icons), greaterThanOrEqualTo(3));
              }
            }
          },
        );
      }
    }
  });

  testWidgets('a sheet over the page takes the system icons back', (
    tester,
  ) async {
    Brightness? icons() =>
        SystemChrome.latestStyle?.systemNavigationBarIconBrightness;
    await loadTestSettings({"materialYou": true});
    late BuildContext page;
    await pumpBar(
      tester,
      Builder(
        builder: (context) {
          page = context;
          return BottomButtonBar(main: button(mainKey, "Save"));
        },
      ),
    );
    expect(icons(), Brightness.light);
    openBottomSheet(page, const SizedBox(height: 300, child: Text("sheet")));
    await tester.pumpAndSettle();
    expect(find.text("sheet"), findsOneWidget);
    expect(icons(), Brightness.dark);
    Navigator.of(page).pop();
    await tester.pumpAndSettle();
    expect(icons(), Brightness.light);
  });

  testWidgets('the keyboard over the buttons takes the system icons back', (
    tester,
  ) async {
    Brightness? icons() =>
        SystemChrome.latestStyle?.systemNavigationBarIconBrightness;
    await loadTestSettings({"materialYou": true});
    await pumpBar(tester, BottomButtonBar(main: button(mainKey, "Save")));
    expect(icons(), Brightness.light);
    State before = tester.state(find.byKey(mainKey));
    // The keyboard's height counts from the bottom of the screen. While it closes, the icons change as
    // soon as it uncovers the part under the system bar.
    for ((double, Brightness) step in [
      (300, Brightness.dark),
      (threeButtons + 1, Brightness.dark),
      (threeButtons - 1, Brightness.light),
      (0, Brightness.light),
    ]) {
      tester.view.viewInsets = FakeViewPadding(bottom: step.$1);
      await tester.pump();
      await tester.pump();
      expect(icons(), step.$2, reason: "keyboard at ${step.$1}");
      expect(rectOf(tester, mainKey).bottom, 800);
    }
    // The buttons keep their state, such as a running press.
    expect(tester.state(find.byKey(mainKey)), same(before));
  });

  for (double textScale in [1.0, 1.3, 1.5, 2.0]) {
    testWidgets('the end of a page clears its buttons at text scale $textScale', (
      tester,
    ) async {
      phoneScreen(tester, width: 360, height: 800);
      tester.view.viewPadding = const FakeViewPadding(bottom: threeButtons);
      tester.view.padding = const FakeViewPadding(bottom: threeButtons);
      await pumpAndOpen(
        tester,
        (context) => pushRoute(
          context,
          const PromptPreviewPage(
            request: GeminiRequest(
              purpose: GeminiPurpose.receipt,
              instructions: "Read the receipt.",
              model: "gemini",
            ),
            sendLabel: "Agree and Send",
          ),
        ),
        textScale: textScale,
      );
      await tester.drag(
        find.byType(CustomScrollView),
        const Offset(0, -3000),
      );
      await settle(tester);
      // The higher one of the two, when they stand on top of each other.
      Rect send = tester.getRect(
        find.ancestor(
          of: find.text("Agree and Send"),
          matching: find.byType(Button),
        ),
      );
      expect(
        tester.getRect(find.byType(PromptPreviewContent)).bottom,
        lessThanOrEqualTo(send.top),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Save Changes and Pay of the transaction editor match', (
    tester,
  ) async {
    await loadTestSettings({
      "selectedWalletPk": "card",
      "canShowTransactionActionButtonTip": false,
      "notificationsUpcomingTransactions": false,
    });
    phoneScreen(tester, width: 360, height: 800);
    tester.view.viewPadding = const FakeViewPadding(bottom: threeButtons);
    tester.view.padding = const FakeViewPadding(bottom: threeButtons);
    FinanceDatabase db = await openTestDatabase(tester);
    Transaction rent = await dbRun(tester, () async {
      await db
          .into(db.transactions)
          .insert(
            TransactionsCompanion.insert(
              transactionPk: const Value("rent"),
              name: "Rent",
              amount: -900,
              note: "",
              categoryFk: "food",
              walletFk: const Value("card"),
              type: const Value(TransactionSpecialType.upcoming),
              paid: const Value(false),
              dateCreated: Value(DateTime(2027, 4, 15, 9)),
            ),
          );
      return db.getTransactionFromPk("rent");
    });
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        AddTransactionPage(
          transaction: rent,
          routesToPopAfterDelete: RoutesToPopAfterDelete.One,
        ),
      ),
    );
    Rect buttonRect(String label) => tester.getRect(
      find.ancestor(of: find.text(label), matching: find.byType(Button)),
    );
    Rect save = buttonRect("Save Changes");
    Rect pay = buttonRect("Pay?");
    expect((save.left, save.bottom), (0, 800));
    expect((pay.right, pay.bottom), (360, 800));
    expect(pay.top, save.top);
    expect(shade, findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
}
