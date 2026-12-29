import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// Lets one sync at a time work on the database (docs/features/storage.md §5.7). The app and a background job run in
// isolates of their own, so on Android the lock is in SyncLock.kt, which both can reach. Without it, two syncs would
// write over each other's temporary files and over what the device knows about the storage. Restoring a backup and
// deleting all data take the lock for good, because the app then starts again on other data.

const MethodChannel syncLockChannel = MethodChannel("me.cvjd.cashcaval/sync_lock");

class SyncLock {
  // Whether a caller of this isolate holds the lock, or is about to get it.
  bool _held = false;
  // The callers of this isolate that wait, the first one first.
  final List<Completer<void>> _waiting = [];

  bool get _hasNative => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  // Waits until no other sync runs.
  Future<void> acquire() async {
    if (_held) {
      Completer<void> turn = Completer();
      _waiting.add(turn);
      await turn.future;
    }
    _held = true;
    if (!_hasNative) return;
    try {
      await syncLockChannel.invokeMethod<void>("acquire");
    } on MissingPluginException {
      // A test, which has one isolate.
    }
  }

  // Takes the lock when no other sync runs. Returns whether it did.
  Future<bool> tryAcquire() async {
    if (_held) return false;
    _held = true;
    if (!_hasNative) return true;
    try {
      if (await syncLockChannel.invokeMethod<bool>("tryAcquire") == true) return true;
    } on MissingPluginException {
      return true;
    }
    _next();
    return false;
  }

  Future<void> release() async {
    if (_hasNative) {
      try {
        await syncLockChannel.invokeMethod<void>("release");
      } on MissingPluginException {
        // A test, which has one isolate.
      }
    }
    _next();
  }

  // Takes the lock for a change of all data, and returns what gives it back. Waits for a sync that runs, but not forever:
  // the change stops a sync of this app by itself, and a background sync ends as soon as it sees the app.
  Future<void Function()> hold({Duration limit = const Duration(seconds: 30)}) async {
    bool held = false, givenBack = false;
    Future<void> turn = acquire().then((_) {
      held = true;
      if (givenBack) release();
    });
    await turn.timeout(limit, onTimeout: () {});
    return () {
      givenBack = true;
      if (held) release();
    };
  }

  // Forgets who holds the lock and who waits, such as a sync that the end of a failed test cut off.
  @visibleForTesting
  void reset() {
    _held = false;
    _waiting.clear();
  }

  void _next() {
    // The first one that waits holds it from here on, so that no other caller gets in between.
    _held = _waiting.isNotEmpty;
    if (_waiting.isNotEmpty) _waiting.removeAt(0).complete();
  }
}

final SyncLock syncLock = SyncLock();
