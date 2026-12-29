import 'package:budget/functions.dart';
import 'package:budget/struct/sync/deviceSync.dart' show SyncStep;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

// Covers the app while the first sync of a device brings the data of the others (ST-19). A change that the user makes while
// the device writes that data waits until all of it is written, and is lost when the app ends before that. So nobody can
// leave the popup during that step. A server can take long to answer, so the user can go on without waiting for it.
class FirstSyncPopup {
  // A sync that the app started by itself, `inBackground`, covers the app only while it writes the data.
  FirstSyncPopup({bool inBackground = false}) : _isLeft = inBackground;

  // Whether the popup is open. The sidebar of wide screens stands outside of the pages that a popup covers.
  static final ValueNotifier<bool> coversApp = ValueNotifier(false);

  final ValueNotifier<SyncStep> _step = ValueNotifier(SyncStep.downloading);
  bool _isLeft;
  // Closes the popup that is open. Null while there is none.
  ValueNotifier<bool>? _closes;

  // Opens on the first download, so a device that has nothing to get doesn't see it.
  void onStep(SyncStep step) {
    _step.value = step;
    bool covers = step == SyncStep.saving || !_isLeft && (step == SyncStep.downloading || _closes != null);
    covers ? _open() : close();
  }

  void _open() {
    BuildContext? context = navigatorKey.currentContext;
    if (_closes != null || context == null) return;
    ValueNotifier<bool> closes = _closes = ValueNotifier(false);
    coversApp.value = true;
    openPopupCustom(
      context,
      title: "first-sync".tr(),
      barrierDismissible: false,
      isLoading: true,
      child: FirstSyncProgress(
        step: _step,
        closes: closes,
        onLeave: () {
          _isLeft = true;
          close();
        },
      ),
    );
  }

  void close() {
    _closes?.value = true;
    _closes = null;
    coversApp.value = false;
  }
}

class FirstSyncProgress extends StatefulWidget {
  const FirstSyncProgress({required this.step, required this.closes, required this.onLeave, super.key});

  final ValueListenable<SyncStep> step;
  // Turns true when the popup has to close.
  final ValueListenable<bool> closes;
  final VoidCallback onLeave;

  @override
  State<FirstSyncProgress> createState() => _FirstSyncProgressState();
}

class _FirstSyncProgressState extends State<FirstSyncProgress> {
  @override
  void initState() {
    super.initState();
    widget.closes.addListener(closeIfDone);
    // The sync can end before the popup is drawn.
    WidgetsBinding.instance.addPostFrameCallback((_) => closeIfDone());
  }

  @override
  void dispose() {
    widget.closes.removeListener(closeIfDone);
    super.dispose();
  }

  void closeIfDone() {
    if (!mounted || !widget.closes.value) return;
    ModalRoute<Object?>? route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    // Something can have opened over it, such as the page of a notification.
    route.isCurrent ? popRoute(context) : Navigator.of(context).removeRoute(route);
  }

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 400),
    child: ValueListenableBuilder<SyncStep>(valueListenable: widget.step, builder: buildStep),
  );

  Widget buildStep(BuildContext context, SyncStep step, Widget? _) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: const LinearProgressIndicator(minHeight: 6),
      ),
      const SizedBox(height: 12),
      TextFont(
        text: switch (step) {
          SyncStep.downloading => "downloading",
          SyncStep.saving => "saving-on-this-device",
          SyncStep.uploading => "uploading",
        }.tr(),
        fontSize: 14,
        maxLines: 3,
        textAlign: TextAlign.center,
      ),
      const SizedBox(height: 15),
      Button(
        label: "continue-in-background".tr(),
        expandedLayout: true,
        disabled: step == SyncStep.saving,
        color: Theme.of(context).colorScheme.tertiaryContainer,
        textColor: Theme.of(context).colorScheme.onTertiaryContainer,
        onTap: widget.onLeave,
      ),
    ],
  );
}
