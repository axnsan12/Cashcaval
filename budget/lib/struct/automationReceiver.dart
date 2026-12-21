import 'dart:async';

import 'package:budget/functions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The settings key of the Automation Apps switch. Off by default; it belongs
/// to this device, so backups and synced settings never turn it on.
const String automationReceiverSettingKey = "allowAutomationBroadcasts";

/// Talks to the Android receiver (`me.cvjd.cashcaval.UriReceiver`), which holds
/// the links automation apps send until Dart takes them.
const MethodChannel _automationChannel = MethodChannel(
  "me.cvjd.cashcaval/automation",
);

/// Returns whether this platform has the automation receiver: Android only.
bool get automationReceiverSupported =>
    !kIsWeb && getPlatform(ignoreEmulation: true) == PlatformOS.isAndroid;

/// Tells the receiver whether to accept links. Turning it off also drops the
/// links it holds.
Future<void> setAutomationReceiverEnabled(bool enabled) async {
  if (!automationReceiverSupported) return;
  try {
    await _automationChannel.invokeMethod("setEnabled", enabled);
  } catch (e) {
    print("Could not update the automation receiver: " + e.toString());
  }
}

/// Takes the links the receiver holds, oldest first, and empties its queue.
Future<List<String>> takeQueuedAutomationLinks() async {
  if (!automationReceiverSupported) return [];
  try {
    List<Object?>? links = await _automationChannel.invokeListMethod<Object?>(
      "take",
    );
    return (links ?? []).whereType<String>().toList();
  } catch (e) {
    print("Could not read the automation queue: " + e.toString());
    return [];
  }
}

/// Puts [links] back at the front of the receiver's queue, for links that wait
/// until Cashcaval is in front.
Future<void> requeueAutomationLinks(List<String> links) async {
  if (!automationReceiverSupported || links.isEmpty) return;
  try {
    await _automationChannel.invokeMethod("requeue", links);
  } catch (e) {
    print("Could not keep automation links: " + e.toString());
  }
}

/// Calls [onQueued] each time the receiver queues a link while Cashcaval's engine
/// runs.
void listenForAutomationLinks(Future<void> Function() onQueued) {
  if (!automationReceiverSupported) return;
  _automationChannel.setMethodCallHandler((MethodCall call) async {
    // Answers at once; the links may wait for the category picker.
    if (call.method == "linkQueued") unawaited(onQueued());
    return null;
  });
}
