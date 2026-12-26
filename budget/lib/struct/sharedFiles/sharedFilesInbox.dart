import 'dart:async';

import 'package:budget/pages/moveFromCashewPage.dart'
    show firstStartImportAwaitsRestart;
import 'package:budget/struct/databaseGlobal.dart' show appDataClosed;
import 'package:budget/struct/initializeBiometrics.dart' show appIsLocked;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/sharedFiles/sharedFile.dart';
import 'package:budget/struct/sharedFiles/sharedFilesBridge.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/openPopup.dart' show loadingPopupInFront;
import 'package:budget/widgets/util/onAppResume.dart' show appLifecycleState;
import 'package:flutter/widgets.dart';

// Holds shared files back until the user can see Cashcaval's pages (docs/features/share-target.md §5): after
// the introduction, once Home shows, while the app isn't locked, in front, and no loading popup covers it.
// The files stay in the cache until then. A share that arrives while another one is open opens on top.
class SharedFilesInbox with WidgetsBindingObserver {
  SharedFilesInbox({
    required this.bridge,
    required this.open,
    required this.onIdle,
  });

  SharedFilesBridge bridge;
  // Shows what to do with a share. Completes when the user is done with it.
  final Future<void> Function(BuildContext context, Share share) open;
  // Runs after each look for shares once none is open or about to open. The last page of a share can close
  // before the share is done, so what waits for `busy` can't go by the pages alone.
  final VoidCallback onIdle;

  bool _homeReady = false;
  bool _taking = false;
  bool _again = false;
  // Whether this start of the app came with a share that hasn't opened yet.
  bool _expected = false;
  int _opened = 0;
  Timer? _timer;

  // Whether a share is open or about to open. Questions that open by themselves wait meanwhile.
  bool get busy => _expected || _taking || _opened > 0;

  // Whether a share started the app. The startup then leaves its dialogs for the next start.
  Future<bool> startedApp() async => _expected = await bridge.waiting();

  void homeIsReady() {
    if (!_homeReady) {
      _homeReady = true;
      bridge.listen(schedule);
      WidgetsBinding.instance.addObserver(this);
    }
    schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) schedule();
  }

  // Looks for shares once the current event is handled, so the app lock has reacted to a resume by then.
  void schedule() {
    if (!_homeReady) return;
    _timer?.cancel();
    _timer = Timer(Duration.zero, _takeAll);
  }

  bool get _canOpen {
    NavigatorState? navigator = navigatorKey.currentState;
    return navigator != null &&
        !appDataClosed &&
        appStateSettings["hasOnboarded"] == true &&
        !firstStartImportAwaitsRestart &&
        !appIsLocked &&
        appLifecycleState == AppLifecycleState.resumed &&
        !loadingPopupInFront(navigator);
  }

  Future<void> _takeAll() async {
    if (_taking) {
      _again = true;
      return;
    }
    if (!_canOpen) return;
    _taking = true;
    List<Share> shares;
    try {
      shares = await bridge.take();
      if (shares.isEmpty && _expected) _expected = await bridge.waiting();
    } finally {
      _taking = false;
    }
    if (_again) {
      _again = false;
      schedule();
    }
    if (shares.isNotEmpty) _expected = false;
    _opened++;
    try {
      for (Share share in shares) {
        BuildContext? context = navigatorKey.currentContext;
        if (context == null || !context.mounted) break;
        await open(context, share);
      }
    } finally {
      _opened--;
      if (!busy) onIdle();
    }
  }
}
