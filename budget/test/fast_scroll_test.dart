import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:budget/colors.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/scrollButtons.dart';
import 'package:budget/widgets/transactionEntries.dart' show Section;
import 'package:budget/widgets/util/fastScroll.dart';
import 'package:budget/widgets/util/skippingList.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sticky_and_expandable_list/sticky_and_expandable_list.dart';

import 'helpers/widget_harness.dart';

// The arrows of a page scroll a long list to its ends at a speed that the frames can follow. The rows are invented, and
// each has another height, as transactions with and without items do.

enum Lists {
  flat(1),
  days(5),
  longDays(30);

  const Lists(this.rowsPerDay);
  final int rowsPerDay;
}

const double _screen = 731;
const int _rows = 4000;

double _height(int row) => 40.0 + (row * 37) % 60;

const Color _rowColor = Color(0xFF00AA00);
const Color _headingColor = Color(0xFF0000AA);
const GlobalKey _screenKey = GlobalObjectKey("screen");

/// The rows that were built since the last time this was set to zero.
int _built = 0;

class _Row extends StatelessWidget {
  const _Row(this.index);
  final int index;

  @override
  Widget build(BuildContext context) {
    _built++;
    return Container(height: _height(index), width: double.infinity, color: _rowColor, child: Text("Row $index"));
  }
}

Widget _list(Lists kind, int rows, {bool Function(int day)? isReady, PassingSections Function()? passing}) {
  switch (kind) {
    case Lists.flat:
      return SkippingSliverList(
        delegate: SliverChildBuilderDelegate((context, i) => _Row(i), childCount: rows),
      );
    case Lists.days:
    case Lists.longDays:
      int perDay = kind.rowsPerDay;
      List<Section> days = [
        for (int day = 0; day * perDay < rows; day++)
          Section()
            ..expanded = true
            ..header = Container(key: ValueKey("day $day"), height: 30, width: double.infinity, color: _headingColor, child: Text("Day $day"))
            // Every fourth day has only one row.
            ..items = [for (int i = 0; i < (day % 4 == 3 ? 1 : perDay); i++) _Row(day * perDay + i)],
      ];
      return SkippingExpandableList(
        extentOf: (i) => 30.0 + 70 * days[i].items.length,
        isReady: isReady,
        passing: passing == null ? null : ({required from, required to}) => passing(),
        builder: SliverExpandableChildDelegate<Widget, Section>(
          sectionList: days,
          headerBuilder: (context, section, _) => days[section].header,
          itemBuilder: (context, section, item, _) => days[section].items[item],
        ),
      );
  }
}

/// Sections of one color, one of which comes late now and then.
class _Passing implements PassingSections {
  int drawn = 0;
  int asked = 0;
  bool disposed = false;

  @override
  PassingSection? next() {
    if (++asked % 7 == 0) return null;
    drawn++;
    double height = 60.0 + 25 * (drawn % 5);
    ui.PictureRecorder recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(Rect.fromLTWH(0, 0, 360, height), Paint()..color = _rowColor);
    return PassingSection(recorder.endRecording(), height);
  }

  @override
  void dispose() => disposed = true;
}

int _lastRow(Lists kind, int rows) {
  if (kind == Lists.flat) return rows - 1;
  int day = (rows - 1) ~/ kind.rowsPerDay;
  return day * kind.rowsPerDay + (day % 4 == 3 ? 0 : kind.rowsPerDay - 1);
}

Future<void> _pump(WidgetTester tester, Widget list, {double width = 360, double below = 0}) async {
  tester.view.physicalSize = Size(width, _screen);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: getLightTheme(),
    builder: (context, child) => RepaintBoundary(key: _screenKey, child: child),
    home: PageFramework(
      title: "Page",
      scrollToTopButton: true,
      scrollToBottomButton: true,
      dragDownToDismiss: true,
      floatingActionButton: const SizedBox(width: 60, height: 60),
      slivers: [const SliverToBoxAdapter(child: SizedBox(height: 120, child: Text("Above"))), list, SliverToBoxAdapter(child: SizedBox(height: below))],
    ),
  ));
  await tester.pumpAndSettle();
}

ScrollPosition _position(WidgetTester tester) =>
    tester.state<ScrollableState>(find.byType(Scrollable).first).position;

Finder _arrow({required bool up}) => find
    .descendant(of: find.byType(ScrollToEdgesButton), matching: find.byType(Icon))
    .at(up ? 0 : 1);

double _arrowOpacity(WidgetTester tester, {required bool up}) => tester
    .widget<AnimatedOpacity>(find.ancestor(of: _arrow(up: up), matching: find.byType(AnimatedOpacity)).first)
    .opacity;

Future<void> _dragUp(WidgetTester tester, {int times = 1}) async {
  for (int i = 0; i < times; i++) {
    await tester.dragFrom(const Offset(120, 600), const Offset(0, -500));
    await tester.pumpAndSettle();
  }
}

/// One frame of a scroll.
typedef _Frame = ({double offset, int built, int milliseconds});

/// Pumps frames until nothing moves, and returns them.
Future<List<_Frame>> _watch(WidgetTester tester, {int milliseconds = 16}) async {
  List<_Frame> frames = [];
  do {
    _built = 0;
    await tester.pump(Duration(milliseconds: milliseconds));
    frames.add((offset: _position(tester).pixels, built: _built, milliseconds: milliseconds));
    expect(frames.length, lessThan(600), reason: "the scroll doesn't end");
  } while (_position(tester).isScrollingNotifier.value);
  await tester.pumpAndSettle();
  return frames;
}

void _expectSmooth(List<_Frame> frames, {required bool up}) {
  for (int i = 1; i < frames.length - 1; i++) {
    double way = (frames[i].offset - frames[i - 1].offset) * (up ? -1 : 1);
    expect(way, greaterThan(0), reason: "frame $i of ${frames.length} stands still or goes back");
  }
  for (_Frame frame in frames) expect(frame.built, lessThanOrEqualTo(_mostRows));
}

/// The rows that one frame may build. A flight asks for eight at most, and a section has at least one.
const int _mostRows = 10;

/// Returns how much of the screen below the title bar, on a line from top to bottom, shows neither a row nor a heading.
/// A row that ends between two pixels leaves one that counts.
Future<int> _emptyHeight(WidgetTester tester) async {
  RenderRepaintBoundary screen = _screenKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  ByteData pixels = (await tester.runAsync(() async {
    ui.Image image = await screen.toImage();
    ByteData? data = await image.toByteData();
    image.dispose();
    return data!;
  }))!;
  int empty = 0;
  int from = tester.getBottomLeft(find.byType(AppBar)).dy.ceil() + 4;
  for (int y = from; y < _screen; y++) {
    int at = (y * 360 + 200) * 4;
    Color color = Color.fromARGB(255, pixels.getUint8(at), pixels.getUint8(at + 1), pixels.getUint8(at + 2));
    if (color != _rowColor && color != _headingColor) empty++;
  }
  return empty;
}

/// The places of the rows on the screen, by their index.
Map<int, double> _places(WidgetTester tester) => {
      for (Element row in find.byType(_Row).evaluate())
        (row.widget as _Row).index: (row.renderObject! as RenderBox).localToGlobal(Offset.zero).dy,
    };

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({"appAnimations": AppAnimations.all.index}));

  for (Lists kind in Lists.values) {
    group("a list of ${kind.name}", () {
      testWidgets("scrolls fast to its exact end and back to its exact start", (tester) async {
        await _pump(tester, _list(kind, _rows));
        await _dragUp(tester, times: 2);
        expect(_position(tester).maxScrollExtent, greaterThan(50000 * 3));

        double start = _position(tester).pixels;
        await tester.tap(_arrow(up: false));
        List<_Frame> down = await _watch(tester);
        expect(down[1].offset - start, greaterThan(20), reason: "starts at once");
        _expectSmooth(down, up: false);
        // About a second for the whole list.
        expect(down.length * 16, lessThan(1300));
        expect(_position(tester).pixels, _position(tester).maxScrollExtent);
        int last = _lastRow(kind, _rows);
        Map<int, double> atEnd = _places(tester);
        expect(atEnd.keys, contains(last));
        // Below the last row comes the space at the end of a page.
        expect(atEnd[last]! + _height(last), closeTo(_screen - 30, 1));

        await tester.tap(_arrow(up: true));
        List<_Frame> up = await _watch(tester);
        _expectSmooth(up, up: true);
        expect(up.length * 16, lessThan(1300));
        expect(_position(tester).pixels, 0);
        expect(find.text("Above"), findsOneWidget);
        expect(find.text("Row 0"), findsOneWidget);
      });

      testWidgets("slows down into the end", (tester) async {
        await _pump(tester, _list(kind, _rows));
        await _dragUp(tester);
        await tester.tap(_arrow(up: false));
        List<_Frame> frames = await _watch(tester);
        List<double> steps = [for (int i = 1; i < frames.length; i++) frames[i].offset - frames[i - 1].offset];
        // The rows at the end are there before it slows down.
        for (_Frame frame in frames.sublist(frames.length - 25)) expect(frame.built, 0);
        // No step of the last fifth of a second is longer than the one before it, apart from what an estimate moves.
        List<double> last = steps.sublist(steps.length - 12);
        for (int i = 1; i < last.length; i++) expect(last[i], lessThanOrEqualTo(last[i - 1] + 1));
        expect(last.first, lessThan(80));
      });

      testWidgets("stays within its frames when they are slow", (tester) async {
        await _pump(tester, _list(kind, _rows));
        await _dragUp(tester);
        await tester.tap(_arrow(up: false));
        List<_Frame> frames = await _watch(tester, milliseconds: 90);
        _expectSmooth(frames, up: false);
        expect(_position(tester).pixels, _position(tester).maxScrollExtent);
      });

      testWidgets("moves with the finger from its end all the way up after a skip", (tester) async {
        int rows = 400;
        await _pump(tester, _list(kind, rows));
        await _dragUp(tester);
        await tester.tap(_arrow(up: false));
        await _watch(tester);
        TestGesture finger = await tester.startGesture(const Offset(120, 100));
        await finger.moveBy(const Offset(0, 30));
        await tester.pump();
        int first = rows;
        for (int i = 0; i < 2000 && _position(tester).pixels > 0; i++) {
          Map<int, double> before = _places(tester);
          await finger.moveBy(const Offset(0, 120));
          await tester.pump(const Duration(milliseconds: 16));
          Map<int, double> after = _places(tester);
          if (_position(tester).pixels <= 0) break;
          // Every row moves by as much as the finger, and none is left out.
          int shared = before.keys.firstWhere(after.containsKey);
          expect(after[shared]! - before[shared]!, closeTo(120, 0.01));
          int top = after.keys.reduce((a, b) => a < b ? a : b);
          expect(top, lessThanOrEqualTo(first));
          first = top;
        }
        await finger.up();
        await tester.pumpAndSettle();
        expect(find.text("Row 0"), findsOneWidget);
        expect(_position(tester).pixels, 0);
      });

      testWidgets("fills the screen with rows in every frame", (tester) async {
        await _pump(tester, _list(kind, _rows));
        await _dragUp(tester, times: 2);
        for (bool up in [false, true]) {
          await tester.tap(_arrow(up: up));
          do {
            await tester.pump(const Duration(milliseconds: 16));
            // The space at the end of the page, and what stands above the list.
            bool atEdge = _position(tester).pixels < 400 || _position(tester).extentAfter < 60;
            if (!atEdge) expect(await _emptyHeight(tester), lessThan(25), reason: "at ${_position(tester).pixels}");
          } while (_position(tester).isScrollingNotifier.value);
          await tester.pumpAndSettle();
        }
      });

      testWidgets("shows the rows that belong there when a finger stops it on the way", (tester) async {
        for (int frames in [1, 4, 12, 24, 32, 40]) {
          for (bool up in [false, true]) {
            await _pump(tester, _list(kind, _rows));
            await _dragUp(tester, times: 2);
            if (up) {
              await tester.tap(_arrow(up: false));
              await _watch(tester);
              await tester.dragFrom(const Offset(120, 200), const Offset(0, 400));
              await tester.pumpAndSettle();
            }
            await tester.tap(_arrow(up: up));
            for (int i = 0; i < frames; i++) await tester.pump(const Duration(milliseconds: 16));
            TestGesture finger = await tester.startGesture(const Offset(120, 400));
            await tester.pump(const Duration(milliseconds: 16));
            await finger.up();
            await tester.pumpAndSettle();
            if (_position(tester).pixels > 400 && _position(tester).extentAfter > 60) {
              expect(await _emptyHeight(tester), lessThan(25), reason: "after $frames frames");
            }
            // The rows follow each other, and the page still gets to both of its ends from there.
            List<int> rows = _places(tester).keys.toList()..sort();
            expect(rows.last - rows.first, lessThan(80));
            await tester.pumpWidget(Container());
          }
        }
      });

      testWidgets("gets to the end of a list that grows meanwhile", (tester) async {
        ValueNotifier<int> rows = ValueNotifier(_rows);
        addTearDown(rows.dispose);
        await _pump(
          tester,
          ValueListenableBuilder<int>(valueListenable: rows, builder: (_, rows, __) => _list(kind, rows)),
        );
        await _dragUp(tester);
        await tester.tap(_arrow(up: false));
        for (int i = 0; i < 40; i++) {
          if (i % 10 == 5) rows.value += 25;
          await tester.pump(const Duration(milliseconds: 16));
        }
        await _watch(tester);
        expect(_position(tester).pixels, _position(tester).maxScrollExtent);
        expect(_places(tester).keys, contains(_lastRow(kind, rows.value)));

        await tester.tap(_arrow(up: true));
        for (int i = 0; i < 40; i++) {
          if (i % 10 == 5) rows.value -= 300;
          await tester.pump(const Duration(milliseconds: 16));
        }
        await _watch(tester);
        expect(_position(tester).pixels, 0);
        expect(find.text("Row 0"), findsOneWidget);
      });

      testWidgets("gets to the end of a list whose last rows keep changing", (tester) async {
        ValueNotifier<int> rows = ValueNotifier(_rows);
        addTearDown(rows.dispose);
        await _pump(
          tester,
          ValueListenableBuilder<int>(valueListenable: rows, builder: (_, rows, __) => _list(kind, rows)),
        );
        await _dragUp(tester);
        await tester.tap(_arrow(up: false));
        // The rows at the end start over each time, so they are never ready by themselves.
        for (int i = 0; i < 160; i++) {
          rows.value = _rows + (i ~/ 3) % 2 * kind.rowsPerDay;
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(_places(tester).keys, contains(greaterThan(_rows - 2 * kind.rowsPerDay)));
        expect(_position(tester).extentAfter, lessThan(31 * 100));
        await tester.pumpAndSettle();
        expect(_arrowOpacity(tester, up: false), _position(tester).extentAfter > 1 ? 1 : lessThan(0.5));
        await tester.tap(_arrow(up: false));
        await _watch(tester);
        expect(_position(tester).pixels, _position(tester).maxScrollExtent);
      });

      testWidgets("goes straight to its ends without animations", (tester) async {
        appStateSettings["appAnimations"] = AppAnimations.minimal.index;
        await _pump(tester, _list(kind, _rows));
        await _dragUp(tester);
        await tester.tap(_arrow(up: false));
        List<_Frame> down = await _watch(tester);
        expect(down.length, lessThan(8));
        expect(_places(tester).keys, contains(_lastRow(kind, _rows)));
        expect(_position(tester).pixels, _position(tester).maxScrollExtent);
        await tester.tap(_arrow(up: true));
        List<_Frame> up = await _watch(tester);
        expect(up.length, lessThan(8));
        expect(_position(tester).pixels, 0);
        expect(find.text("Row 0"), findsOneWidget);
        // A screen of rows, in days that come whole.
        for (_Frame frame in [...down, ...up]) expect(frame.built, lessThanOrEqualTo(20 + 2 * kind.rowsPerDay));
      });
    });
  }

  testWidgets("other sections fly by between the two ends, without a gap", (tester) async {
    _Passing? passing;
    // At its end, the list fills only half of the screen.
    double below = _screen / 2;
    await _pump(tester, _list(Lists.days, _rows, passing: () => passing = _Passing()), below: below);
    await _dragUp(tester, times: 2);
    for (bool up in [false, true]) {
      await tester.tap(_arrow(up: up));
      do {
        await tester.pump(const Duration(milliseconds: 16));
        // The space at the end of the page, and what stands above the list.
        bool atEdge = _position(tester).pixels < 400 || _position(tester).extentAfter < below + 60;
        if (!atEdge) expect(await _emptyHeight(tester), lessThan(25), reason: "at ${_position(tester).pixels}");
      } while (_position(tester).isScrollingNotifier.value);
      expect(_position(tester).pixels, up ? 0 : _position(tester).maxScrollExtent);
      expect(passing!.drawn, greaterThan(10));
      expect(passing!.disposed, isTrue);
      await tester.pumpAndSettle();
    }
  });

  for (AppAnimations animations in [AppAnimations.all, AppAnimations.minimal]) {
    testWidgets("the end waits for rows that aren't read yet, with ${animations.name} animations", (tester) async {
      appStateSettings["appAnimations"] = animations.index;
      int last = (_rows - 1) ~/ Lists.days.rowsPerDay;
      bool read = false;
      Set<int> asked = {};
      await _pump(
        tester,
        _list(
          Lists.days,
          _rows,
          isReady: (day) {
            asked.add(day);
            return read || day < last - 50;
          },
        ),
      );
      await _dragUp(tester);
      await tester.tap(_arrow(up: false));
      for (int i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.text("Row ${_lastRow(Lists.days, _rows)}"), findsNothing);
      }
      expect(asked, contains(last));
      read = true;
      await _watch(tester);
      expect(_position(tester).pixels, _position(tester).maxScrollExtent);
      expect(find.text("Row ${_lastRow(Lists.days, _rows)}").hitTestable(), findsOneWidget);
    });
  }

  testWidgets("the headings of the days stick to the top after a skip", (tester) async {
    await _pump(tester, _list(Lists.days, _rows));
    await _dragUp(tester);
    await tester.tap(_arrow(up: false));
    await _watch(tester);
    for (int i = 0; i < 12; i++) {
      await tester.dragFrom(const Offset(120, 300), Offset(0, 83.0 + 7 * i));
      await tester.pumpAndSettle();
      double bar = tester.getBottomLeft(find.byType(AppBar)).dy;
      Map<int, double> rows = _places(tester);
      // The day that the top of the list shows: the first one with a row that ends below the bar.
      int row = (rows.keys.toList()..sort()).firstWhere((r) => rows[r]! + _height(r) > bar + 30);
      int day = row ~/ Lists.days.rowsPerDay;
      int firstOfDay = day * Lists.days.rowsPerDay;
      double heading = tester.getTopLeft(find.byKey(ValueKey("day $day"))).dy;
      if (rows[firstOfDay] != null && rows[firstOfDay]! - 30 >= bar) {
        expect(heading, closeTo(rows[firstOfDay]! - 30, 0.5), reason: "drag $i: above its rows");
      } else {
        expect(heading, closeTo(bar, 1.5), reason: "drag $i: at the top of the list");
      }
    }
  });

  testWidgets("both arrows show on a list of any length, and the button keeps its size", (tester) async {
    await _pump(tester, _list(Lists.flat, _rows));
    expect(_position(tester).maxScrollExtent, greaterThan(50000));
    await _dragUp(tester, times: 2);
    Size size = tester.getSize(find.byType(ScrollToEdgesButton));
    Offset place = tester.getTopLeft(find.byType(ScrollToEdgesButton));
    expect(_arrow(up: true), findsOneWidget);
    expect(_arrow(up: false), findsOneWidget);
    expect(_arrowOpacity(tester, up: true), 1);
    expect(_arrowOpacity(tester, up: false), 1);

    await tester.tap(_arrow(up: false));
    await _watch(tester);
    expect(tester.getSize(find.byType(ScrollToEdgesButton)), size);
    expect(tester.getTopLeft(find.byType(ScrollToEdgesButton)), place);
    expect(_arrowOpacity(tester, up: true), 1);
    expect(_arrowOpacity(tester, up: false), lessThan(0.5));
    // A tap on the greyed arrow does nothing, not even on the row behind it.
    double end = _position(tester).pixels;
    await tester.tap(_arrow(up: false));
    await tester.pumpAndSettle();
    expect(_position(tester).pixels, end);

    await tester.dragFrom(const Offset(120, 300), const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(_arrowOpacity(tester, up: false), 1);
  });

  testWidgets("the arrow down comes back when the list grows below the screen", (tester) async {
    ValueNotifier<int> rows = ValueNotifier(40);
    addTearDown(rows.dispose);
    await _pump(
      tester,
      ValueListenableBuilder<int>(valueListenable: rows, builder: (_, rows, __) => _list(Lists.flat, rows)),
    );
    await _dragUp(tester);
    await tester.tap(_arrow(up: false));
    await _watch(tester);
    expect(_arrowOpacity(tester, up: false), lessThan(0.5));
    rows.value = 5000;
    await tester.pumpAndSettle();
    expect(_arrowOpacity(tester, up: false), 1);
  });

  testWidgets("the button hides at the top, also after quick changes of direction", (tester) async {
    await _pump(tester, _list(Lists.flat, _rows));
    double opacity() => tester
        .widget<FadeTransition>(
          find.ancestor(of: find.byType(ScrollToEdgesButton), matching: find.byType(FadeTransition)).first,
        )
        .opacity
        .value;
    expect(opacity(), 0);
    _position(tester).jumpTo(500);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    _position(tester).jumpTo(0);
    await tester.pumpAndSettle();
    expect(opacity(), 0);
    _position(tester).jumpTo(500);
    await tester.pumpAndSettle();
    expect(opacity(), 1);
  });

  for (Duration after in const [Duration(milliseconds: 60), Duration(milliseconds: 400)]) {
    testWidgets("a finger stops the scroll after ${after.inMilliseconds} ms", (tester) async {
      await _pump(tester, _list(Lists.days, _rows));
      await _dragUp(tester);
      await tester.tap(_arrow(up: false));
      for (int i = 0; i < after.inMilliseconds ~/ 16; i++) await tester.pump(const Duration(milliseconds: 16));
      TestGesture finger = await tester.startGesture(const Offset(120, 400));
      await tester.pump(const Duration(milliseconds: 16));
      double stopped = _position(tester).pixels;
      expect(stopped, lessThan(_position(tester).maxScrollExtent - 100));
      for (int i = 0; i < 10; i++) await tester.pump(const Duration(milliseconds: 50));
      expect(_position(tester).pixels, closeTo(stopped, 0.01));
      await finger.up();
      await tester.pumpAndSettle();
      expect(_position(tester).pixels, closeTo(stopped, 0.01));
    });
  }

  testWidgets("the wheel of a mouse stops the scroll", (tester) async {
    await _pump(tester, _list(Lists.flat, _rows));
    await _dragUp(tester);
    await tester.tap(_arrow(up: false));
    for (int i = 0; i < 6; i++) await tester.pump(const Duration(milliseconds: 16));
    double before = _position(tester).pixels;
    TestPointer mouse = TestPointer(7, PointerDeviceKind.mouse);
    mouse.hover(const Offset(120, 400));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -50)));
    await tester.pumpAndSettle();
    expect(_position(tester).pixels, closeTo(before - 50, 0.01));
  });

  testWidgets("the other arrow turns the scroll around", (tester) async {
    await _pump(tester, _list(Lists.flat, _rows));
    await _dragUp(tester, times: 4);
    await tester.tap(_arrow(up: false));
    for (int i = 0; i < 8; i++) await tester.pump(const Duration(milliseconds: 16));
    await tester.tap(_arrow(up: true));
    await _watch(tester);
    expect(_position(tester).pixels, 0);
  });

  testWidgets("the physics of iOS end at the same places", (tester) async {
    await _pump(tester, _list(Lists.flat, _rows));
    await _dragUp(tester);
    await tester.tap(_arrow(up: false));
    _expectSmooth(await _watch(tester), up: false);
    expect(_position(tester).pixels, _position(tester).maxScrollExtent);
    await tester.tap(_arrow(up: true));
    _expectSmooth(await _watch(tester), up: true);
    expect(_position(tester).pixels, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets("a page whose rows can't be skipped gets there as well", (tester) async {
    await _pump(
      tester,
      SliverList(delegate: SliverChildBuilderDelegate((context, i) => _Row(i), childCount: 1500)),
    );
    await _dragUp(tester);
    for (bool up in [false, true]) {
      await tester.tap(_arrow(up: up));
      List<_Frame> frames = await _watch(tester);
      expect(frames.length * 16, lessThan(2600));
      // Spread over the frames, instead of all rows in one.
      for (_Frame frame in frames) expect(frame.built, lessThanOrEqualTo(60));
      expect(_position(tester).pixels, up ? 0 : _position(tester).maxScrollExtent);
    }
  });

  testWidgets("ends its future when a page closes during the scroll", (tester) async {
    await _pump(tester, _list(Lists.flat, _rows));
    ScrollController controller = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
    bool ended = false;
    scrollToVeryBottom(controller).then((_) => ended = true);
    for (int i = 0; i < 5; i++) await tester.pump(const Duration(milliseconds: 16));
    expect(ended, isFalse);
    await tester.pumpWidget(Container());
    await tester.pumpAndSettle();
    expect(ended, isTrue);
  });
}
