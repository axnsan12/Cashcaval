import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The channel on which `AccessibilityTree.kt` answers `screenReader` with a bool, and calls it when that changes.
const MethodChannel accessibilityTreeChannel = MethodChannel("me.cvjd.cashcaval/accessibility_tree");

/// Whether a screen reader may be in use. It then gets every change of the accessibility tree with the frame that shows
/// it. Stays true where the platform doesn't tell.
///
/// Flutter's own `accessibleNavigation` doesn't answer this on Android: it turns true once any accessibility service, such
/// as a password manager, has read a part of the tree.
bool screenReaderMayBeOn = true;

/// Asks Android whether a screen reader is on, and follows the changes.
Future<void> watchScreenReader() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  accessibilityTreeChannel.setMethodCallHandler((call) async {
    if (call.method == "screenReader") screenReaderMayBeOn = call.arguments != false;
  });
  try {
    screenReaderMayBeOn = await accessibilityTreeChannel.invokeMethod<bool>("screenReader") != false;
  } on MissingPluginException {
    screenReaderMayBeOn = true;
  }
}

/// The binding of the app's UI. It paces the accessibility tree with a [PacedPipelineOwner].
class CashcavalBinding extends WidgetsFlutterBinding {
  static CashcavalBinding? _created;

  static void ensureInitialized() => _created ??= CashcavalBinding();

  @override
  PipelineOwner createRootPipelineOwner() => PacedPipelineOwner();
}

/// Leaves a pause between two updates of the accessibility tree, unless a screen reader may be in use.
///
/// While any accessibility service is on, Flutter updates the tree after every frame, on the UI thread. A scroll moves
/// every row in it, and the update takes longer than the frame itself. Android sends its own events about a scroll with
/// the same pause (`ViewConfiguration.getSendRecurringAccessibilityEventsInterval`).
final class PacedPipelineOwner extends PipelineOwner {
  PacedPipelineOwner() : super(onSemanticsUpdate: (_) {});

  static const Duration pause = Duration(milliseconds: 100);

  Timer? _pause;
  bool _skipped = false;

  @override
  void flushSemantics() {
    if (screenReaderMayBeOn || semanticsOwner == null) return super.flushSemantics();
    if (_pause != null) {
      _skipped = true;
      return;
    }
    super.flushSemantics();
    _pause = Timer(pause, _endPause);
  }

  /// Brings the changes of the frames in the pause into the tree, also when no other frame follows.
  void _endPause() {
    _pause = null;
    if (_skipped) SchedulerBinding.instance.scheduleFrame();
    _skipped = false;
  }
}
