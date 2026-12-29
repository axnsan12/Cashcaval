import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/initializeBiometrics.dart';
import 'package:budget/struct/privateMode.dart';
import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/widgets/fogText.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/privateModeSheet.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/shown_amounts.dart';
import 'helpers/widget_harness.dart';

TransactionWallet _wallet(String pk, String currency) => TransactionWallet(
      walletPk: pk,
      name: pk,
      dateCreated: DateTime(2026),
      order: 0,
      currency: currency,
      decimals: 2,
      archived: false,
    );

final AllWallets wallets = () {
  List<TransactionWallet> list = [_wallet("main", "eur"), _wallet("lei", "ron")];
  return AllWallets(list: list, indexedByPk: {for (TransactionWallet w in list) w.walletPk: w});
}();

const PrivateMode all = PrivateMode(hides: HiddenAmounts.all);
const PrivateMode large = PrivateMode(hides: HiddenAmounts.large, limit: 100, limitCurrency: "eur");

/// A page with an amount of its own that a number pad changes, and another amount.
class _AmountPage extends StatefulWidget {
  const _AmountPage(this.amount);
  final double? amount;

  @override
  State<_AmountPage> createState() => _AmountPageState();
}

class _AmountPageState extends State<_AmountPage> {
  late double? amount = widget.amount;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Column(children: [
          const SizedBox(height: 60),
          TextButton(
            key: const ValueKey("own"),
            onPressed: () => openBottomSheet(
              context,
              fullSnap: true,
              PopupFramework(
                child: SelectAmount(
                  amountPassed: (amount ?? 0).toString(),
                  selectedWalletPk: "main",
                  setSelectedAmount: (value, _) => setState(() => amount = value),
                  next: () => popRoute(context),
                  nextLabel: "set-amount".tr(),
                ),
              ),
            ),
            child: TextFont(text: convertToMoney(walletsForField(context, amount), amount ?? 0, currencyKey: "eur")),
          ),
          TextFont(
            key: const ValueKey("other"),
            text: convertToMoney(Provider.of<AllWallets>(context), 555, currencyKey: "eur"),
          ),
        ]),
      );
}

Future<void> pumpApp(WidgetTester tester, Widget home, {double textScale = 1}) async {
  tester.view.physicalSize = const Size(360, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(EasyLocalization(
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
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: Provider<AllWallets>.value(value: wallets, child: RebuildOnPrivateMode(child: child!)),
        ),
        home: Scaffold(body: home),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

String textOf(WidgetTester tester, String key) => tester
    .widget<RichText>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(RichText)).first)
    .text
    .toPlainText();

void main() {
  int asked = 0;
  Completer<bool>? answer;

  setUpAll(loadAppFonts);
  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadCurrencyJSON();
    await loadTestSettings({
      "selectedWalletPk": "main",
      "cachedCurrencyExchange": {"usd": 1.0, "eur": 0.8, "ron": 4.0},
    });
    privateMode.value = const PrivateMode();
    asked = 0;
    answer = null;
    screenLockForTesting = () {
      asked++;
      return (answer ??= Completer<bool>()..complete(true)).future;
    };
  });
  tearDown(() {
    privateMode.value = const PrivateMode();
    screenLockForTesting = null;
  });

  Future<void> openPage(WidgetTester tester, double? amount) async {
    await pumpApp(tester, const SizedBox());
    unawaited(pushRoute(navigatorKey.currentContext, _AmountPage(amount)));
    await tester.pumpAndSettle();
  }

  group("the fog", () {
    for (double scale in [1.0, 1.5]) {
      testWidgets("covers the digits and nothing else at text scale $scale", (tester) async {
        privateMode.value = all;
        await pumpApp(
          tester,
          textScale: scale,
          Center(
            child: TextFont(
              text: "You can spend ${convertToMoney(wallets, 39.43)}/day for 12 more days",
              fontSize: 14,
              maxLines: 3,
            ),
          ),
        );
        expect(shownAmounts(tester), isEmpty);
        List<Rect> fog = tester.renderObject<RenderFog>(find.byType(FogPaint)).fogBoxes();
        expect(fog, hasLength(1));
        Size text = tester.getSize(find.byType(FogPaint));
        expect(fog.single.left, greaterThan(0));
        expect(fog.single.right, lessThanOrEqualTo(text.width));
        expect(fog.single.width, closeTo(6 * 14 * scale * 0.55, 14 * scale));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets("takes the same room for every amount", (tester) async {
      privateMode.value = all;
      Set<double> widths = {};
      for (double amount in [1, 45.9, 1234567.89]) {
        await pumpApp(tester, Center(child: TextFont(text: convertToMoney(wallets, amount))));
        widths.add(tester.getSize(find.byType(FogPaint)).width);
      }
      expect(widths, hasLength(1));
    });

    testWidgets("covers an amount in a span of its own, and in a text that fits its line", (tester) async {
      privateMode.value = all;
      String amount = convertToMoney(wallets, 780);
      await pumpApp(
        tester,
        Column(children: [
          TextFont(text: "", richTextSpan: [const TextSpan(text: "Rent "), TextSpan(text: amount)]),
          SizedBox(width: 60, child: TextFont(text: amount, fontSize: 30, autoSizeText: true, minFontSize: 8, maxLines: 1)),
        ]),
      );
      List<RenderFog> fogs = tester.renderObjectList<RenderFog>(find.byType(FogPaint)).toList();
      expect([for (RenderFog fog in fogs) fog.fogBoxes().length], [1, 1]);
      expect(fogs.last.fogBoxes().single.right, lessThanOrEqualTo(60));
    });

    for (double height in [14, 24, 48]) {
      testWidgets("ends where its picture does, in a line $height high", (tester) async {
        await tester.runAsync(() async {
          const double ratio = 2;
          var (ui.Image image, Offset origin) = fogPicture(const TextStyle(fontFamily: "Inter"), height, ratio);
          Uint8List pixels = (await image.toByteData())!.buffer.asUint8List();
          int alpha(int x, int y) => pixels[(y * image.width + x) * 4 + 3];
          // An edge that shows would cut the fog off, and empty margins cost time in every frame of a list.
          Iterable<int> ring(int inset) => [
                for (int x = inset; x < image.width - inset; x++) ...[alpha(x, inset), alpha(x, image.height - 1 - inset)],
                for (int y = inset; y < image.height - inset; y++) ...[alpha(inset, y), alpha(image.width - 1 - inset, y)],
              ];
          expect(ring(0).reduce(max), lessThanOrEqualTo(5));
          expect(ring((height * ratio * 0.25).round()).reduce(max), greaterThan(25));
          expect(origin.dx, inExclusiveRange(-height / 2, 0));
          expect(origin.dy, inExclusiveRange(-height / 2, 0));
        });
      });
    }

    testWidgets("is read out as a hidden amount", (tester) async {
      SemanticsHandle semantics = tester.ensureSemantics();
      privateMode.value = all;
      await pumpApp(tester, Center(child: TextFont(text: convertToMoney(wallets, 780))));
      expect(find.bySemanticsLabel(RegExp("hidden amount")), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r"\d")), findsNothing);
      semantics.dispose();
    });
  });

  group("the sheet", () {
    for (double scale in [1.0, 1.5]) {
      testWidgets("fits a phone at text scale $scale", (tester) async {
        await pumpApp(tester, const PrivateModeButton(), textScale: scale);
        await tester.tap(find.byType(PrivateModeButton));
        await tester.pumpAndSettle();
        expect(find.text("Above €100"), findsOneWidget);
        expect(tester.takeException(), isNull);
        Rect pencil = tester.getRect(find.byTooltip("Largest Visible Amount"));
        expect(pencil.right, lessThanOrEqualTo(360));
        expect(tester.getRect(find.text("Hide Large Amounts")).right, lessThanOrEqualTo(pencil.left));
      });
    }

    testWidgets("hides amounts at once, without a question", (tester) async {
      await pumpApp(tester, Column(children: [
        const PrivateModeButton(),
        Builder(builder: (context) => TextFont(text: convertToMoney(Provider.of<AllWallets>(context, listen: false), 780))),
      ]));
      expect(shownAmounts(tester), ["€780"]);
      await tester.tap(find.byType(PrivateModeButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Hide All Amounts"));
      await tester.pumpAndSettle();
      expect(privateMode.value.hides, HiddenAmounts.all);
      expect(shownAmounts(tester), isEmpty, reason: "also where no provider rebuilds the text");
      expect(asked, 0);
    });

    for (bool confirmed in [true, false]) {
      testWidgets("turns off ${confirmed ? "after" : "not without"} the screen lock", (tester) async {
        answer = Completer<bool>()..complete(confirmed);
        privateMode.value = all;
        await pumpApp(tester, const PrivateModeButton());
        await tester.tap(find.byType(PrivateModeButton));
        await tester.pumpAndSettle();
        await tester.tap(find.text("Off"));
        await tester.pumpAndSettle();
        expect(asked, 1);
        expect(privateMode.value.isOn, !confirmed);
      });
    }

    testWidgets("changes the limit with the number pad", (tester) async {
      privateMode.value = large;
      await pumpApp(tester, const PrivateModeButton());
      await tester.tap(find.byType(PrivateModeButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip("Largest Visible Amount"));
      await tester.pumpAndSettle();
      expect(asked, 0, reason: "the limit is no hidden amount");
      await tester.tap(find.widgetWithText(InkWell, "0").last);
      await tester.pump();
      await tester.tap(find.text("Set Amount"));
      await tester.pumpAndSettle();
      expect(asked, 1, reason: "a higher limit shows more");
      expect(privateMode.value, large.copyWith(limit: 1000));
      expect(find.text("Above €1,000"), findsOneWidget);
      expect(find.byType(RadioItems<HiddenAmounts>), findsOneWidget);
    });
  });

  group("the number pad", () {
    testWidgets("asks for the screen lock, then shows the page's amounts until it closes", (tester) async {
      privateMode.value = all;
      await openPage(tester, 780);
      expect(shownAmounts(tester), isEmpty);

      await tester.tap(find.byKey(const ValueKey("own")));
      await tester.pumpAndSettle();
      expect(asked, 1);
      expect(shownAmounts(tester), containsAll(["€780", "€555"]));

      await tester.tap(find.text("Set Amount"));
      await tester.pumpAndSettle();
      expect(textOf(tester, "own"), "€780");
      await tester.tap(find.byKey(const ValueKey("own")));
      await tester.pumpAndSettle();
      expect(asked, 1, reason: "once for each page");
      await tester.tap(find.text("Set Amount"));
      await tester.pumpAndSettle();

      popRoute(navigatorKey.currentContext);
      await tester.pumpAndSettle();
      unawaited(pushRoute(navigatorKey.currentContext, const _AmountPage(780)));
      await tester.pumpAndSettle();
      expect(shownAmounts(tester), isEmpty, reason: "a page that opens again is hidden again");
      expect(privateMode.value, all);
    });

    testWidgets("closes when the screen lock isn't confirmed, and shows nothing before", (tester) async {
      privateMode.value = all;
      answer = Completer<bool>();
      await openPage(tester, 780);
      await tester.tap(find.byKey(const ValueKey("own")));
      await tester.pumpAndSettle();
      expect(find.byType(SelectAmount), findsOneWidget);
      expect(shownAmounts(tester), isEmpty);
      await tester.tap(find.widgetWithText(InkWell, "5").first, warnIfMissed: false);
      await tester.pump();

      answer!.complete(false);
      await tester.pumpAndSettle();
      expect(find.byType(SelectAmount), findsNothing);
      expect(shownAmounts(tester), isEmpty);
      expect(tester.state<_AmountPageState>(find.byType(_AmountPage)).amount, 780, reason: "nothing was typed");
    });

    testWidgets("takes a new amount without a question, and the page shows it", (tester) async {
      privateMode.value = all;
      await openPage(tester, null);
      for (int round = 0; round < 2; round++) {
        await tester.tap(find.byKey(const ValueKey("own")));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(InkWell, "4").first);
        // The button changes while the first digit comes in.
        await tester.pumpAndSettle();
        await tester.tap(find.text("Set Amount"));
        await tester.pumpAndSettle();
      }
      expect(asked, 0);
      expect(textOf(tester, "own"), "€44");
      expect(textOf(tester, "other"), isNot(contains("555")), reason: "other amounts stay hidden");
    });

    testWidgets("goes by the currency of the account that it names", (tester) async {
      privateMode.value = large;
      await pumpApp(tester, const SizedBox());
      // 150 lei are 30 euros, below the limit of 100.
      unawaited(openBottomSheet(
        navigatorKey.currentContext,
        fullSnap: true,
        PopupFramework(
          child: SelectAmount(amountPassed: "150", walletPkForCurrency: "lei", setSelectedAmount: (_, _) {}),
        ),
      ));
      await tester.pumpAndSettle();
      expect(asked, 0);
    });

    testWidgets("asks for nothing when the amount shows", (tester) async {
      privateMode.value = large;
      await openPage(tester, 45);
      await tester.tap(find.byKey(const ValueKey("own")));
      await tester.pumpAndSettle();
      expect(asked, 0);
      expect(find.byType(SelectAmount), findsOneWidget);
    });
  });
}
