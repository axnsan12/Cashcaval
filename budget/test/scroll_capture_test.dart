import 'package:budget/struct/scrollCapture.dart';
import 'package:budget/widgets/util/sliverPinnedOverlapInjector.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_sticky_header/flutter_sticky_header.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sliver_tools/sliver_tools.dart';

// A 360 x 800 dp phone at 3x with a 24 dp status bar and a 24 dp gesture bar.
const double ratio = 3;
const double statusBar = 24;
const double gestureBar = 24;

const double rowHeight = 50;
const double headerHeight = 40;
const int rowsPerSection = 6;
const double sectionHeight = headerHeight + rowsPerSection * rowHeight;

void setPhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(360 * ratio, 800 * ratio);
  tester.view.devicePixelRatio = ratio;
  const FakeViewPadding insets = FakeViewPadding(
    top: statusBar * ratio,
    bottom: gestureBar * ratio,
  );
  tester.view.padding = insets;
  tester.view.viewPadding = insets;
  addTearDown(tester.view.reset);
}

/// Pumps frames until [future] completes, as the engine would while Android
/// waits for an answer.
Future<T> pumpUntilDone<T>(WidgetTester tester, Future<T> future) async {
  bool done = false;
  late T value;
  future.then((result) {
    value = result;
    done = true;
  });
  for (int frame = 0; frame < 100 && !done; frame++) {
    await tester.pump();
  }
  expect(done, isTrue, reason: "The capture call never finished");
  return value;
}

/// A row of content with a known place in the page: [contentTop] is its top
/// in logical pixels when the list is at offset 0.
class Placed {
  Placed(this.key, this.contentTop);
  final Key key;
  final double contentTop;
}

class Band {
  Band(this.top, this.bottom, this.sourceTop);
  final int top;
  final int bottom;
  final int sourceTop;
}

/// Answers Android's calls like the system's screenshot service does: the
/// first screen, then up to the start of the list, then down to its end,
/// asking again for any gap a band leaves.
///
/// Checks each band as it is captured. Every placed row that shows in the
/// band's source rows must keep one place in the bands, the same distance from
/// every other placed row as in the page. With [fixedLayout], it must also sit
/// where it was laid out, which leaves out pinned and stuck headers, at the row
/// in the band that matches its place in the page.
Future<List<Band>> captureAll(
  WidgetTester tester,
  ScrollCapture capture,
  List<Placed> placed, {
  required double startOffset,
  bool fixedLayout = true,
}) async {
  final List<int>? bounds =
      await capture.handle(const MethodCall("search")) as List<int>?;
  expect(bounds, isNotNull);
  // Android asks for bands half as tall as the bounds.
  final int tile = (bounds![3] - bounds[1]) ~/ 2;
  expect(
    await pumpUntilDone(tester, capture.handle(const MethodCall("start"))),
    isTrue,
  );

  final List<Band> bands = [];
  final Map<Placed, double> seen = {};
  bool up = true;
  int? coveredTop;
  int? coveredBottom;
  for (int request = 0; request < 200; request++) {
    final int? gap = firstGap(bands);
    final int top = gap != null
        ? gap
        : coveredTop == null
        ? 0
        : up
        ? coveredTop - tile
        : coveredBottom!;
    final Map<String, int>? result = await pumpUntilDone(
      tester,
      capture.handle(MethodCall("capture", [top, top + tile])),
    ) as Map<String, int>?;
    if (result == null) {
      expect(gap, isNull, reason: "A gap at $gap could not be captured");
      if (up && coveredTop != null) {
        up = false;
        continue;
      }
      break;
    }
    final Band band = Band(
      result["top"]!,
      result["bottom"]!,
      result["sourceTop"]!,
    );
    expect(band.top, greaterThanOrEqualTo(top));
    expect(band.bottom, lessThanOrEqualTo(top + tile));
    checkBand(tester, band, bounds, placed, startOffset, seen, fixedLayout);
    bands.add(band);
    coveredTop = coveredTop == null
        ? band.top
        : (band.top < coveredTop ? band.top : coveredTop);
    coveredBottom = coveredBottom == null
        ? band.bottom
        : (band.bottom > coveredBottom ? band.bottom : coveredBottom);
  }
  await pumpUntilDone(tester, capture.handle(const MethodCall("end")));
  final List<Placed> rows = seen.keys.toList()
    ..sort((a, b) => a.contentTop.compareTo(b.contentTop));
  for (int index = 1; index < rows.length; index++) {
    expect(
      seen[rows[index]]! - seen[rows[index - 1]]!,
      moreOrLessEquals(
        (rows[index].contentTop - rows[index - 1].contentTop) * ratio,
        epsilon: 1.5,
      ),
      reason: "${rows[index].key} is out of line with ${rows[index - 1].key}",
    );
  }
  return bands;
}

/// Returns the top of the first gap between the captured bands, or null.
int? firstGap(List<Band> bands) {
  if (bands.isEmpty) return null;
  final List<Band> sorted = [...bands]..sort((a, b) => a.top.compareTo(b.top));
  int reached = sorted.first.bottom;
  for (final Band band in sorted.skip(1)) {
    if (band.top > reached) return reached;
    if (band.bottom > reached) reached = band.bottom;
  }
  return null;
}

void checkBand(
  WidgetTester tester,
  Band band,
  List<int> bounds,
  List<Placed> placed,
  double startOffset,
  Map<Placed, double> seen,
  bool fixedLayout,
) {
  final double offset = currentOffset(tester);
  final double sourceTop = band.sourceTop / ratio;
  final double sourceBottom = (band.sourceTop + band.bottom - band.top) / ratio;
  int checked = 0;
  for (final Placed row in placed) {
    final Finder finder = find.byKey(row.key, skipOffstage: false);
    if (finder.evaluate().isEmpty) continue;
    final RenderBox box = tester.renderObject<RenderBox>(finder);
    if (!box.attached || !box.hasSize) continue;
    final Rect rect = box.localToGlobal(Offset.zero) & box.size;
    if (rect.bottom <= sourceTop + 0.01 || rect.top >= sourceBottom - 0.01) {
      continue;
    }
    checked++;
    // The row's top in the coordinates of the bands, in pixels.
    final double inBands = rect.top * ratio - band.sourceTop + band.top;
    if (seen[row] case final double before) {
      expect(
        inBands,
        moreOrLessEquals(before, epsilon: 1.5),
        reason: "${row.key} shows in two places",
      );
    }
    seen[row] = inBands;
    if (!fixedLayout) continue;
    expect(
      rect.top,
      moreOrLessEquals(row.contentTop - offset, epsilon: 0.5),
      reason:
          "${row.key} shows in band ${band.top}-${band.bottom} away from its place",
    );
    // The row's place in the band matches its place in the page.
    final double inBand = (row.contentTop - startOffset) * ratio - bounds[1];
    expect(
      rect.top * ratio - band.sourceTop,
      moreOrLessEquals(inBand - band.top, epsilon: 1.5),
    );
  }
  // A band at the top of a changing page can show only the changing row.
  if (!fixedLayout) return;
  expect(
    checked,
    greaterThan(0),
    reason: "Band ${band.top}-${band.bottom} shows no placed row",
  );
}

/// The page's offset: the NestedScrollView's when there is one, else the list's.
double currentOffset(WidgetTester tester) {
  final Iterable<NestedScrollViewState> nested = tester
      .stateList<NestedScrollViewState>(find.byType(NestedScrollView));
  if (nested.isNotEmpty) {
    final ScrollPosition outer = nested.first.outerController.position;
    final ScrollPosition inner = nested.first.innerController.position;
    return inner.pixels > inner.minScrollExtent
        ? outer.maxScrollExtent + inner.pixels - inner.minScrollExtent
        : outer.pixels;
  }
  return tester
      .state<ScrollableState>(find.byType(Scrollable).first)
      .position
      .pixels;
}

/// Checks that the bands cover the page from the top of the list to its end
/// without holes.
void expectCoversPage(List<Band> bands, int from, int to) {
  expect(firstGap(bands), isNull);
  final int top = bands.map((band) => band.top).reduce((a, b) => a < b ? a : b);
  final int bottom = bands
      .map((band) => band.bottom)
      .reduce((a, b) => a > b ? a : b);
  expect(top, closeTo(from, 1));
  expect(bottom, closeTo(to, 1));
}

List<Widget> sections(List<Placed> placed, double start, {bool sticky = true}) {
  return [
    for (int section = 0; section < 8; section++)
      SliverStickyHeader(
        sticky: sticky,
        header: SizedBox(
          key: placedKey(
            placed,
            "header $section",
            start + section * sectionHeight,
          ),
          height: headerHeight,
          child: const ColoredBox(color: Color(0xFF607D8B)),
        ),
        sliver: SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, row) => SizedBox(
              key: placedKey(
                placed,
                "row $section.$row",
                start +
                    section * sectionHeight +
                    headerHeight +
                    row * rowHeight,
              ),
              height: rowHeight,
            ),
            childCount: rowsPerSection,
          ),
        ),
      ),
  ];
}

Key placedKey(List<Placed> placed, String name, double contentTop) {
  final Key key = ValueKey(name);
  if (!placed.any((row) => row.key == key)) placed.add(Placed(key, contentTop));
  return key;
}

/// Puts [child] on the phone screen, with the view's insets as MediaQuery
/// padding.
Widget phone(WidgetTester tester, Widget child) {
  return MediaQuery.fromView(
    view: tester.view,
    child: Directionality(textDirection: TextDirection.ltr, child: child),
  );
}

/// A pinned app bar: 200 dp tall below the status bar when expanded, and
/// 56 dp when collapsed.
class PinnedBar extends SliverPersistentHeaderDelegate {
  const PinnedBar(this.barKey);

  final Key barKey;

  @override
  double get maxExtent => statusBar + 200;

  @override
  double get minExtent => statusBar + 56;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlaps) =>
      SizedBox.expand(key: barKey);

  @override
  bool shouldRebuild(PinnedBar oldDelegate) => barKey != oldDelegate.barKey;
}

/// A row that has [rebuiltHeight] whenever it is built again after its first
/// build, like a banner that reloads its data.
class ChangesWhenRebuilt extends StatefulWidget {
  const ChangesWhenRebuilt({required this.builds, super.key});

  final List<int> builds;

  @override
  State<ChangesWhenRebuilt> createState() => _ChangesWhenRebuiltState();
}

class _ChangesWhenRebuiltState extends State<ChangesWhenRebuilt> {
  late final double height;

  @override
  void initState() {
    super.initState();
    height = widget.builds.isEmpty ? 74 : 200;
    widget.builds.add(1);
  }

  @override
  Widget build(BuildContext context) => SizedBox(height: height);
}

void main() {
  tearDown(() => scrollCaptureActive.value = false);

  testWidgets("offers no capture when nothing on screen scrolls", (
    tester,
  ) async {
    setPhone(tester);
    await tester.pumpWidget(
      phone(
        tester,
        ListView(
          children: const [SizedBox(height: 100), SizedBox(height: 100)],
        ),
      ),
    );
    final ScrollCapture capture = ScrollCapture(view: tester.view);
    expect(await capture.handle(const MethodCall("search")), isNull);

    await tester.pumpWidget(phone(tester, const Center(child: Text("Short"))));
    expect(await capture.handle(const MethodCall("search")), isNull);
  });

  testWidgets("captures a plain list from top to bottom", (tester) async {
    setPhone(tester);
    final List<Placed> placed = [];
    final ScrollController controller = ScrollController(
      initialScrollOffset: 600,
    );
    await tester.pumpWidget(
      phone(
        tester,
        ListView.builder(
          controller: controller,
          itemCount: 60,
          itemBuilder: (context, index) => SizedBox(
            // ListView pads its top by the status bar.
            key: placedKey(placed, "row $index", statusBar + index * rowHeight),
            height: rowHeight,
          ),
        ),
      ),
    );
    final ScrollCapture capture = ScrollCapture(view: tester.view);

    final List<int> bounds =
        (await capture.handle(const MethodCall("search")) as List<int>?)!;
    // The status bar and the gesture bar stay out.
    expect(bounds, [0, 72, 1080, 2400 - 72]);

    final List<Band> bands = await captureAll(
      tester,
      capture,
      placed,
      startOffset: 600,
    );
    final double end = controller.position.maxScrollExtent;
    expectCoversPage(
      bands,
      -600 * 3,
      ((end - 600) + 800 - gestureBar - statusBar) * 3 ~/ 1,
    );
    expect(controller.offset, 600);
  });

  testWidgets("leaves out a pinned app bar and stuck date headers", (
    tester,
  ) async {
    setPhone(tester);
    final List<Placed> placed = [];
    // The expanded app bar is 200 dp below the status bar.
    const double appBar = statusBar + 200;
    final ScrollController controller = ScrollController(
      initialScrollOffset: 900,
    );
    await tester.pumpWidget(
      phone(
        tester,
        CustomScrollView(
          controller: controller,
          slivers: [
            SliverPersistentHeader(
              pinned: true,
              delegate: PinnedBar(placedKey(placed, "app bar", 0)),
            ),
            ...sections(placed, appBar),
          ],
        ),
      ),
    );
    final ScrollCapture capture = ScrollCapture(view: tester.view);

    final List<Band> bands = await captureAll(
      tester,
      capture,
      placed,
      startOffset: 900,
    );
    final double end = controller.position.maxScrollExtent;
    expectCoversPage(
      bands,
      -900 * 3,
      ((end - 900) + 800 - gestureBar - statusBar) * 3 ~/ 1,
    );
    expect(controller.offset, 900);
  });

  testWidgets("captures a NestedScrollView like the Transactions page", (
    tester,
  ) async {
    setPhone(tester);
    final List<Placed> placed = [];
    const double appBar = statusBar + 200;
    const double monthBar = 50;
    const double chips = 40;
    final ScrollController outer = ScrollController();
    await tester.pumpWidget(
      phone(
        tester,
        NestedScrollView(
          controller: outer,
          headerSliverBuilder: (context, _) => [
            SliverOverlapAbsorber(
              handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
              sliver: MultiSliver(
                children: [
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: PinnedBar(placedKey(placed, "app bar", 0)),
                  ),
                  SliverPinnedHeader(
                    child: SizedBox(
                      key: placedKey(placed, "month bar", appBar),
                      height: monthBar,
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: SizedBox(
                      key: placedKey(placed, "chips", appBar + monthBar),
                      height: chips,
                    ),
                  ),
                ],
              ),
            ),
          ],
          body: Builder(
            builder: (context) => CustomScrollView(
              slivers: [
                SliverPinnedOverlapInjector(
                  handle: NestedScrollView.sliverOverlapAbsorberHandleFor(
                    context,
                  ),
                ),
                ...sections(placed, appBar + monthBar + chips),
                const SliverToBoxAdapter(child: SizedBox(height: 40)),
              ],
            ),
          ),
        ),
      ),
    );
    // Scrolls into the body, past the collapsed headers.
    final NestedScrollViewState nested = tester.state<NestedScrollViewState>(
      find.byType(NestedScrollView),
    );
    nested.innerController.jumpTo(700);
    await tester.pump();
    final double start = currentOffset(tester);
    expect(start, greaterThan(nested.outerController.position.maxScrollExtent));

    final ScrollCapture capture = ScrollCapture(view: tester.view);
    final List<Band> bands = await captureAll(
      tester,
      capture,
      placed,
      startOffset: start,
    );
    final double end =
        nested.outerController.position.maxScrollExtent +
        nested.innerController.position.maxScrollExtent;
    expectCoversPage(
      bands,
      (-start * 3).round(),
      ((end - start) + 800 - gestureBar - statusBar) * 3 ~/ 1,
    );
    expect(currentOffset(tester), moreOrLessEquals(start));
  });

  testWidgets("keeps bands in line when a row above changes height", (
    tester,
  ) async {
    setPhone(tester);
    final List<Placed> placed = [];
    final List<int> builds = [];
    final ScrollController controller = ScrollController();
    await tester.pumpWidget(
      phone(
        tester,
        ListView.builder(
          controller: controller,
          itemCount: 60,
          itemBuilder: (context, index) => index == 0
              ? ChangesWhenRebuilt(builds: builds)
              : SizedBox(
                  key: placedKey(
                    placed,
                    "row $index",
                    statusBar + 74 + (index - 1) * rowHeight,
                  ),
                  height: rowHeight,
                ),
        ),
      ),
    );
    // Scrolls far enough that the first row is built again on the way back.
    controller.jumpTo(1500);
    await tester.pump();
    final ScrollCapture capture = ScrollCapture(view: tester.view);

    final List<Band> bands = await captureAll(
      tester,
      capture,
      placed,
      startOffset: 1500,
      fixedLayout: false,
    );
    expect(builds.length, greaterThan(1));
    expect(firstGap(bands), isNull);
  });

  testWidgets("hides floating buttons while capturing and shows them after", (
    tester,
  ) async {
    setPhone(tester);
    await tester.pumpWidget(
      phone(
        tester,
        Stack(
          children: [
            ListView(
              children: [
                for (int i = 0; i < 40; i++) const SizedBox(height: 50),
              ],
            ),
            const Align(
              alignment: Alignment.bottomRight,
              child: HiddenDuringScrollCapture(
                child: SizedBox(key: Key("fab"), width: 56, height: 56),
              ),
            ),
          ],
        ),
      ),
    );
    double fabOpacity() => tester
        .widget<Opacity>(
          find.ancestor(
            of: find.byKey(const Key("fab")),
            matching: find.byType(Opacity),
          ),
        )
        .opacity;
    final ScrollCapture capture = ScrollCapture(view: tester.view);

    expect(fabOpacity(), 1);
    expect(await capture.handle(const MethodCall("search")), isNotNull);
    await pumpUntilDone(tester, capture.handle(const MethodCall("start")));
    expect(fabOpacity(), 0);
    await pumpUntilDone(tester, capture.handle(const MethodCall("end")));
    expect(fabOpacity(), 1);
  });

  testWidgets("answers a band asked for twice without scrolling again", (
    tester,
  ) async {
    setPhone(tester);
    final ScrollController controller = ScrollController(
      initialScrollOffset: 300,
    );
    await tester.pumpWidget(
      phone(
        tester,
        ListView(
          controller: controller,
          children: [for (int i = 0; i < 40; i++) const SizedBox(height: 50)],
        ),
      ),
    );
    final ScrollCapture capture = ScrollCapture(view: tester.view);
    expect(await capture.handle(const MethodCall("search")), isNotNull);
    await pumpUntilDone(tester, capture.handle(const MethodCall("start")));

    final Map<String, int> first = (await pumpUntilDone(
      tester,
      capture.handle(const MethodCall("capture", [1128, 2256])),
    ) as Map<String, int>);
    expect(first["moved"], 1);
    final double offset = controller.offset;
    final Map<String, int> again = (await pumpUntilDone(
      tester,
      capture.handle(const MethodCall("capture", [1128, 2256])),
    ) as Map<String, int>);
    expect(again, {...first, "moved": 0});
    expect(controller.offset, offset);
    await pumpUntilDone(tester, capture.handle(const MethodCall("end")));
  });

  testWidgets("ends a capture that Android stops calling", (tester) async {
    setPhone(tester);
    final ScrollController controller = ScrollController(
      initialScrollOffset: 300,
    );
    await tester.pumpWidget(
      phone(
        tester,
        ListView(
          controller: controller,
          children: [for (int i = 0; i < 40; i++) const SizedBox(height: 50)],
        ),
      ),
    );
    final ScrollCapture capture = ScrollCapture(view: tester.view);
    expect(await capture.handle(const MethodCall("search")), isNotNull);
    await pumpUntilDone(tester, capture.handle(const MethodCall("start")));
    await pumpUntilDone(
      tester,
      capture.handle(const MethodCall("capture", [3000, 5000])),
    );
    expect(controller.offset, isNot(300));
    expect(scrollCaptureActive.value, isTrue);

    await tester.pump(const Duration(seconds: 11));
    await tester.pump();
    expect(scrollCaptureActive.value, isFalse);
    expect(controller.offset, 300);
  });
}
