import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'settle_io.dart';

// Waits until the scan preview on screen knows what its import does. It tries the import in a database
// transaction, and a test that asks the database for something meanwhile would wait for it forever: the page
// only goes on when the test pumps a frame.
Future<void> settleScanPreview(WidgetTester tester) => settleIo(
      tester,
      until: () async {
        Finder counts = find.byKey(const ValueKey("scan-preview-count-added"));
        return counts.evaluate().isNotEmpty &&
            find.descendant(of: counts, matching: find.text("\u2013")).evaluate().isEmpty;
      },
    );
