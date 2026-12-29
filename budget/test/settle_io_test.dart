import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/settle_io.dart';

void main() {
  testWidgets('settle waits for the test engine, however late it answers', (tester) async {
    TestDefaultBinaryMessenger engine = tester.binding.defaultBinaryMessenger;
    engine.allMessagesHandler = (_, __, ___) =>
        Zone.root.run(() => Future.delayed(const Duration(milliseconds: 20), () => null));
    addTearDown(() => engine.allMessagesHandler = null);
    int answers = 0;
    unawaited(() async {
      while (answers < 5) {
        await const OptionalMethodChannel("no_plugin").invokeMethod<void>("call");
        answers++;
      }
    }());
    await settle(tester);
    expect(answers, 5);
  });
}
