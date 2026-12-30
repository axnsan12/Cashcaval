import 'package:budget/struct/storage/errorForLog.dart';
import 'package:flutter/services.dart';

// Work that Android runs while Cashcaval is closed (docs/features/external-accounts.md §8). A WorkManager
// job (CashcavalBackgroundWorker.kt) starts a Flutter engine without a UI at `cashcavalBackgroundMain` in
// main.dart. That entry point asks the job for its task, runs it, and reports back with "done", after
// which the job destroys the engine.
//
// The job works on the database only while no UI runs (§8.4): drift's streams don't see writes made
// through another isolate's connection. A task checks `backgroundUiActive` before it opens the
// database and before each write batch, and stops when the UI has come up.

const MethodChannel backgroundChannel = MethodChannel("me.cvjd.cashcaval/background");

// The task names the native side passes to `cashcavalBackgroundMain`.
const String backgroundTaskNotifications = "notifications";
const String backgroundTaskBank = "bank";
const String backgroundTaskSync = "storageSync";

// Schedules periodic tasks. The jobs of a sync and of the notifications run their tasks over it in the UI, when the UI is
// in memory.
const MethodChannel backgroundScheduleChannel = MethodChannel("me.cvjd.cashcaval/backgroundSchedule");

// A task can return whether the job has to run again, which StorageSync.kt goes by.
typedef BackgroundTask = Future<Object?> Function();

final Map<String, BackgroundTask> _uiTasks = {};

// Lets the job of `task` run `run` in the UI.
void runBackgroundTaskInUi(String task, BackgroundTask run) {
  _uiTasks[task] = run;
  backgroundScheduleChannel.setMethodCallHandler(
    (call) async => call.method == "run" ? await _uiTasks[call.arguments]?.call() : null,
  );
}

// Asks the job for its task, runs the matching entry of `tasks`, and reports whether it finished.
// An unknown task finishes at once.
Future<void> runBackgroundJob(Map<String, BackgroundTask> tasks) async {
  bool finished = false;
  Object? again;
  try {
    String? task = await backgroundChannel.invokeMethod<String>("task");
    BackgroundTask? run = task == null ? null : tasks[task];
    if (run != null) again = await run();
    finished = true;
  } catch (e, stack) {
    print("Background task failed: ${errorForLog(e)}\n$stack");
  } finally {
    try {
      await backgroundChannel.invokeMethod<void>("done", {"ok": finished, if (again is bool) "again": again});
    } catch (e) {
      print("Background job could not report back: $e");
    }
  }
}

// Returns whether Cashcaval's UI is running. The job then leaves the database to the UI.
Future<bool> backgroundUiActive() async {
  try {
    return await backgroundChannel.invokeMethod<bool>("uiActive") ?? false;
  } on MissingPluginException {
    return false;
  }
}
