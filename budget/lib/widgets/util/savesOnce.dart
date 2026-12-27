import 'dart:async';

import 'package:budget/widgets/globalLoadingProgress.dart';
import 'package:budget/widgets/navigationFramework.dart'
    show loadingIndeterminateKey;
import 'package:flutter/material.dart';

// Runs `write`, and shows the app's loading bar when it takes longer than a moment.
Future<R> withLoadingBarWhenSlow<R>(Future<R> Function() write) async {
  GlobalLoadingIndeterminateState? loadingBar;
  Timer slow = Timer(const Duration(milliseconds: 300), () {
    loadingBar = loadingIndeterminateKey.currentState;
    loadingBar?.setVisibility(true);
  });
  try {
    return await write();
  } finally {
    slow.cancel();
    loadingBar?.setVisibility(false);
  }
}

// A page that runs one save at a time and takes no taps meanwhile. A tap could otherwise open a sheet over the page
// that is about to close, or save a second time.
mixin SavesOnce<T extends StatefulWidget> on State<T> {
  final ValueNotifier<bool> _saving = ValueNotifier(false);

  // Runs `save` and returns its result. Returns null without running it while another save runs.
  Future<R?> saveOnce<R>(Future<R> Function() save) async {
    if (_saving.value) return null;
    _saving.value = true;
    try {
      return await save();
    } finally {
      if (mounted) _saving.value = false;
    }
  }

  // Keeps taps from `page` while a save runs.
  Widget withoutTapsWhileSaving(Widget page) => ValueListenableBuilder<bool>(
        valueListenable: _saving,
        child: page,
        builder: (context, saving, child) =>
            AbsorbPointer(absorbing: saving, child: child),
      );

  @override
  void dispose() {
    _saving.dispose();
    super.dispose();
  }
}
