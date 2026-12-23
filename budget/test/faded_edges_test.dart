import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart' show SelectExcludeBudget;
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/widgets/linearGradientFadedEdges.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/sliverStickyLabelDivider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The fade at the edges of a list, and other parts that show on pages and on sheets. They must show the surface behind
// them, whatever its colour is, so these tests read the pixels that the widgets draw.

const GlobalObjectKey _surface = GlobalObjectKey("surface");

// The pixels of the surface that `_onSurface` puts behind the widget.
class _Pixels {
  _Pixels(this._bytes, this._width);
  final ByteData _bytes;
  final int _width;

  Color at(Offset position) {
    int i = (position.dy.floor() * _width + position.dx.floor()) * 4;
    return Color.fromARGB(_bytes.getUint8(i + 3), _bytes.getUint8(i),
        _bytes.getUint8(i + 1), _bytes.getUint8(i + 2));
  }
}

Future<_Pixels> _readPixels(WidgetTester tester) async {
  RenderRepaintBoundary boundary =
      tester.renderObject(find.byKey(_surface)) as RenderRepaintBoundary;
  return (await tester.runAsync(() async {
    ui.Image image = await boundary.toImage();
    ByteData bytes =
        (await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!;
    int width = image.width;
    image.dispose();
    return _Pixels(bytes, width);
  }))!;
}

Matcher _isColor(Color expected) => predicate<Color>(
      (color) =>
          ((color.r - expected.r).abs() * 255).round() <= 1 &&
          ((color.g - expected.g).abs() * 255).round() <= 1 &&
          ((color.b - expected.b).abs() * 255).round() <= 1 &&
          ((color.a - expected.a).abs() * 255).round() <= 1,
      "is $expected",
    );

Widget _onSurface({
  required Widget child,
  required Color Function(BuildContext) color,
  ThemeData? theme,
  TextDirection direction = TextDirection.ltr,
  double? width,
}) =>
    MaterialApp(
      theme: theme ?? getLightTheme(),
      builder: (context, navigator) =>
          Directionality(textDirection: direction, child: navigator!),
      home: Align(
        alignment: Alignment.topLeft,
        child: RepaintBoundary(
          key: _surface,
          child: Builder(
            builder: (context) => Material(
              color: color(context),
              child: SizedBox(width: width, child: child),
            ),
          ),
        ),
      ),
    );

Widget _chips() => BrowsableChips<String>(
      title: "Things",
      items: const ["Bank card", "Bank cash", "Cash", "Savings", "Travel"],
      alwaysBrowse: true,
      getLabel: (item) => item,
      getSelected: (item) => false,
      onSelected: (item) {},
    );

void main() {
  setUp(() => loadTestSettings());

  for (final (
        String name,
        Map<String, dynamic> settings,
        ThemeData Function() theme
      ) in [
    ("light", {"materialYou": false}, getLightTheme),
    ("light Material You", {"materialYou": true}, getLightTheme),
    ("dark", {"materialYou": false}, getDarkTheme),
    ("dark Material You", {"materialYou": true}, getDarkTheme),
    (
      "full black",
      {"materialYou": true, "forceFullDarkBackground": true},
      getDarkTheme
    ),
  ]) {
    for (TextDirection direction in TextDirection.values) {
      testWidgets(
          'a chip row on a sheet has no bar beside the chevron box: $name, ${direction.name}',
          (tester) async {
        await loadTestSettings(settings);
        phoneScreen(tester, width: 360);
        await tester.pumpWidget(_onSurface(
          theme: theme(),
          direction: direction,
          color: getPopupBackgroundColor,
          child: _chips(),
        ));
        await tester.pump(const Duration(seconds: 2));

        BuildContext context = tester.element(find.byKey(_surface));
        Color sheet = getPopupBackgroundColor(context);
        // Otherwise a fade in the page colour would look right too.
        // ignore: deprecated_member_use
        expect(sheet, isNot(_isColor(Theme.of(context).colorScheme.background)));

        Rect list = tester.getRect(find.byType(LinearGradientFadedEdges));
        bool ltr = direction == TextDirection.ltr;
        _Pixels pixels = await _readPixels(tester);
        // The gap between the box and the first chip. The list starts at the box.
        for (double x in [0, 1, 2, 4, 6, 8]) {
          double dx = ltr ? list.left + x : list.right - 1 - x;
          expect(pixels.at(Offset(dx, list.center.dy)), _isColor(sheet),
              reason: "$x px into the list");
        }
      });
    }
  }

  testWidgets('the heading of the excluded budgets has no band on a sheet',
      (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(
      tester,
      () => db.into(db.budgets).insert(BudgetsCompanion.insert(
            name: "Trip",
            amount: 100,
            startDate: DateTime(2026),
            endDate: DateTime(2026, 12, 31),
            periodLength: 1,
            order: 0,
          )),
    );
    phoneScreen(tester, width: 360);
    await tester.pumpWidget(_onSurface(
      theme: getDarkTheme(),
      color: getPopupBackgroundColor,
      child: SelectExcludeBudget(setSelectedExcludedBudgets: (_) {}),
    ));
    await settle(tester);
    Rect heading = tester.getRect(find.byType(StickyLabelDivider));
    _Pixels pixels = await _readPixels(tester);
    expect(pixels.at(heading.centerRight - const Offset(5, 0)),
        _isColor(getPopupBackgroundColor(tester.element(find.byKey(_surface)))));
  });

  group('the edges', () {
    const Color surface = Color(0xFF2040A0);
    const Color content = Color(0xFFFFE000);

    Widget fade({
      bool start = false,
      bool end = false,
      bool top = false,
      bool bottom = false,
      Widget child = const SizedBox(
          width: 100, height: 60, child: ColoredBox(color: content)),
    }) =>
        LinearGradientFadedEdges(
          enableStart: start,
          enableEnd: end,
          enableTop: top,
          enableBottom: bottom,
          gradientSize: 20,
          child: child,
        );

    Future<_Pixels> draw(WidgetTester tester, Widget child,
        {TextDirection direction = TextDirection.ltr}) async {
      await tester.pumpWidget(_onSurface(
        color: (_) => surface,
        direction: direction,
        child: child,
      ));
      return _readPixels(tester);
    }

    const Offset left = Offset(0, 30);
    const Offset right = Offset(99, 30);
    const Offset top = Offset(50, 0);
    const Offset bottom = Offset(50, 59);
    const Offset center = Offset(50, 30);

    for (final (
          String name,
          Widget child,
          TextDirection direction,
          List<Offset> faded
        ) in [
      ("start", fade(start: true), TextDirection.ltr, [left]),
      ("end", fade(end: true), TextDirection.ltr, [right]),
      ("start in RTL", fade(start: true), TextDirection.rtl, [right]),
      ("end in RTL", fade(end: true), TextDirection.rtl, [left]),
      ("top", fade(top: true), TextDirection.ltr, [top]),
      ("bottom", fade(bottom: true), TextDirection.ltr, [bottom]),
      (
        "all",
        fade(start: true, end: true, top: true, bottom: true),
        TextDirection.ltr,
        [left, right, top, bottom]
      ),
      ("none", fade(), TextDirection.ltr, []),
    ]) {
      testWidgets('$name: only the faded edges show the surface',
          (tester) async {
        _Pixels pixels = await draw(tester, child, direction: direction);
        for (Offset edge in [left, right, top, bottom]) {
          expect(pixels.at(edge),
              _isColor(faded.contains(edge) ? surface : content),
              reason: "at $edge");
        }
        expect(pixels.at(center), _isColor(content));
      });
    }

    testWidgets('the content comes in gradually', (tester) async {
      _Pixels pixels = await draw(tester, fade(start: true));
      List<double> red = [
        for (double x = 0; x < 20; x++) pixels.at(Offset(x, 30)).r
      ];
      for (int i = 3; i < 18; i++) {
        expect(red[i], greaterThan(red[i - 1]), reason: "at $i px");
      }
      expect(pixels.at(const Offset(20, 30)), _isColor(content));
    });

    testWidgets('a list without a faded edge has no offscreen layer',
        (tester) async {
      await draw(tester, fade());
      expect(tester.layers.whereType<ShaderMaskLayer>(), isEmpty);
      await draw(tester, fade(start: true));
      expect(tester.layers.whereType<ShaderMaskLayer>(), hasLength(1));
      await draw(tester, fade());
      expect(tester.layers.whereType<ShaderMaskLayer>(), isEmpty);
    });

    testWidgets('a list keeps its scroll position when the fade turns on',
        (tester) async {
      Widget list = SizedBox(
        width: 200,
        height: 60,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            for (int i = 0; i < 20; i++) SizedBox(width: 50, child: Text("$i"))
          ],
        ),
      );
      await draw(tester, fade(child: list));
      await tester.drag(find.byType(ListView), const Offset(-120, 0));
      await tester.pump();
      double scrolled =
          tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels;
      expect(scrolled, greaterThan(0));
      await draw(tester, fade(start: true, child: list));
      expect(
          tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
          scrolled);
    });

    testWidgets('a small child keeps its size at the start of a wider space',
        (tester) async {
      Key child = const ValueKey("child");
      for (TextDirection direction in TextDirection.values) {
        await tester.pumpWidget(_onSurface(
          color: (_) => surface,
          direction: direction,
          child: SizedBox(
            width: 300,
            child: fade(
              start: true,
              child: SizedBox(key: child, width: 100, height: 60),
            ),
          ),
        ));
        Rect rect = tester.getRect(find.byKey(child));
        expect(rect.width, 100);
        expect(rect.left, direction == TextDirection.ltr ? 0 : 200);
      }
    });
  });
}
