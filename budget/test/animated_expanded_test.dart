import 'package:budget/widgets/animatedExpanded.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget app({required bool expand}) => MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              AnimatedExpanded(
                key: const ValueKey("part"),
                expand: expand,
                child: const SizedBox(height: 60, child: Row(children: [Text("Details"), Expanded(child: TextField())])),
              ),
            ],
          ),
        ),
      );
  Finder details = find.text("Details", skipOffstage: false);
  Size size(WidgetTester tester) => tester.getSize(find.byKey(const ValueKey("part")));

  testWidgets("a collapsed part isn't built before it is shown, and takes the full width", (tester) async {
    await tester.pumpWidget(app(expand: false));
    expect(details, findsNothing);
    expect(size(tester), const Size(800, 0));

    await tester.pumpWidget(app(expand: true));
    await tester.pump(const Duration(milliseconds: 200));
    expect(size(tester).height, inExclusiveRange(0, 60));
    await tester.pumpAndSettle();
    expect(details, findsOneWidget);
    expect(size(tester), const Size(800, 60));
  });

  testWidgets("a part that was shown keeps its state while it is collapsed", (tester) async {
    await tester.pumpWidget(app(expand: true));
    await tester.enterText(find.byType(TextField), "typed");
    await tester.pumpWidget(app(expand: false));
    await tester.pumpAndSettle();
    expect(size(tester).height, 0);
    expect(find.text("typed", skipOffstage: false), findsOneWidget);

    await tester.pumpWidget(app(expand: true));
    await tester.pumpAndSettle();
    expect(find.text("typed"), findsOneWidget);
  });
}
