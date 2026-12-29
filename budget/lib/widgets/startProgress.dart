import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/struct/settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

// How long the work of a start may take before the screen shows its progress.
const Duration _quietTime = Duration(seconds: 1);

// Runs work that has to be through before the first screen, such as reading all notes after an upgrade
// (docs/features/tags-and-people.md §4.7). The start screen stays until then. Work that takes longer than a second gets a
// screen with its progress, which `work` reports from 0 to 1. `show` replaces `runApp` in tests.
Future<void> withStartProgress(
  Future<void> Function(ValueChanged<double> onProgress) work, {
  void Function(Widget app) show = runApp,
}) async {
  ValueNotifier<double> progress = ValueNotifier(0);
  Timer timer = Timer(_quietTime, () => show(StartProgress(progress: progress)));
  try {
    await work((value) => progress.value = value);
  } finally {
    timer.cancel();
  }
}

// A bar in the middle of an empty screen in the colours of the app. It has no text, because the start loads the
// translations later.
class StartProgress extends StatelessWidget {
  const StartProgress({required this.progress, super.key});
  final ValueListenable<double> progress;

  @override
  Widget build(BuildContext context) => MaterialApp(
        theme: getLightTheme(),
        darkTheme: getDarkTheme(),
        themeMode: getSettingConstants(appStateSettings)["theme"],
        home: Scaffold(
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 240),
              child: ValueListenableBuilder<double>(
                valueListenable: progress,
                builder: (context, value, _) => LinearProgressIndicator(
                  value: value,
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          ),
        ),
      );
}
