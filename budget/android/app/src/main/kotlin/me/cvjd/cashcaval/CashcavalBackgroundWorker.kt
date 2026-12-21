package me.cvjd.cashcaval

import android.content.Context
import android.util.Log
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.Operation
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.await
import androidx.work.workDataOf
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Schedules the work Cashcaval does while it is closed (docs/features/external-accounts.md §8) and
 * tracks whether its UI runs.
 */
object CashcavalBackground {
    /** The channel through which the background engine asks for its task and reports back. */
    const val CHANNEL = "me.cvjd.cashcaval/background"

    /** The input data key that names the task. */
    const val KEY_TASK = "task"

    /** The task that drains the notification queue. */
    const val TASK_NOTIFICATIONS = "notifications"

    private const val WORK_NOTIFICATIONS = "cashcaval-notifications"

    /** How long the drain waits before it runs, so that a burst of notifications makes one run. */
    private const val DRAIN_DELAY_SECONDS = 10L

    /**
     * Whether the UI's Flutter engine exists. [MainActivity] sets it when it configures the engine
     * and clears it when it cleans the engine up. A background job leaves the database to the UI
     * while it is set.
     */
    @Volatile
    var uiActive = false

    @Volatile
    private var drainRunning = false

    @Volatile
    private var drainRequested = false

    /**
     * Enqueues the notification drain to run in [DRAIN_DELAY_SECONDS]. An enqueued drain is kept,
     * so a burst makes one run. During a run, the request is remembered, and [drainFinished]
     * enqueues the next run.
     */
    fun enqueueNotificationDrain(context: Context) {
        if (drainRunning) {
            drainRequested = true
            return
        }
        enqueueDrain(context, ExistingWorkPolicy.KEEP)
    }

    /** Marks the start of a drain. Requests from here on lead to another run. */
    internal fun drainStarted() {
        drainRequested = false
        drainRunning = true
    }

    /**
     * Marks the end of a drain. When notifications were queued during the run and the UI is not
     * up to take them, appends another run after the one that is ending.
     */
    internal fun drainFinished(context: Context) {
        drainRunning = false
        if (drainRequested && !uiActive) {
            drainRequested = false
            enqueueDrain(context, ExistingWorkPolicy.APPEND_OR_REPLACE)
        }
    }

    private fun enqueueDrain(context: Context, policy: ExistingWorkPolicy) {
        val request = OneTimeWorkRequestBuilder<CashcavalBackgroundWorker>()
            .setInitialDelay(DRAIN_DELAY_SECONDS, TimeUnit.SECONDS)
            .setInputData(workDataOf(KEY_TASK to TASK_NOTIFICATIONS))
            .build()
        WorkManager.getInstance(context.applicationContext)
            .enqueueUniqueWork(WORK_NOTIFICATIONS, policy, request)
    }

    /**
     * Enqueues [task] as unique periodic work under [name]. It runs once every [hours], within the
     * last [flexHours] of each period, and only while the [constraints] hold. Work already under
     * [name] takes the new interval, flex, constraints and task, and keeps its place in the
     * schedule. WorkManager raises a flex under 5 minutes to 5 minutes.
     */
    fun schedulePeriodic(
        context: Context,
        name: String,
        task: String,
        hours: Long,
        flexHours: Long,
        constraints: Constraints,
    ): Operation {
        val request = PeriodicWorkRequestBuilder<CashcavalBackgroundWorker>(
            hours, TimeUnit.HOURS, flexHours, TimeUnit.HOURS
        )
            .setConstraints(constraints)
            .setInputData(workDataOf(KEY_TASK to task))
            .build()
        return WorkManager.getInstance(context.applicationContext)
            .enqueueUniquePeriodicWork(name, ExistingPeriodicWorkPolicy.UPDATE, request)
    }

    /** Cancels the unique work under [name], periodic or one-time. */
    fun cancel(context: Context, name: String): Operation =
        WorkManager.getInstance(context.applicationContext).cancelUniqueWork(name)

    /** Returns whether unique work under [name] waits to run or runs. */
    suspend fun isScheduled(context: Context, name: String): Boolean =
        WorkManager.getInstance(context.applicationContext)
            .getWorkInfosForUniqueWorkFlow(name)
            .first()
            .any { !it.state.isFinished }
}

/**
 * Lets the UI's Dart schedule periodic background tasks over [CHANNEL]
 * (docs/features/external-accounts.md §8.1, §8.5).
 *
 * Methods:
 * - `schedulePeriodic({name, task, hours, flexHours, requiresNetwork, batteryNotLow})` enqueues
 *   `task` as unique periodic work under `name` and returns null once it is enqueued.
 * - `cancel({name})` cancels the work and returns null once it is cancelled.
 * - `scheduled({name})` returns whether the work waits to run or runs.
 *
 * A missing or out-of-range argument fails with the code `badArgs`, and a WorkManager failure with
 * `workManager`.
 */
class CashcavalBackgroundSchedule(context: Context, messenger: BinaryMessenger) {
    private val appContext = context.applicationContext
    private val channel = MethodChannel(messenger, CHANNEL)
    private val scope = MainScope()

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "schedulePeriodic", "cancel", "scheduled" -> scope.launch { handle(call, result) }
                else -> result.notImplemented()
            }
        }
    }

    /** Disconnects the channel when the engine stops. Calls still running get no reply. */
    fun detach() {
        channel.setMethodCallHandler(null)
        scope.cancel()
    }

    private suspend fun handle(call: MethodCall, result: MethodChannel.Result) {
        val name = call.argument<String>("name")
        if (name.isNullOrEmpty()) {
            result.error(BAD_ARGS, "${call.method} needs the string name", null)
            return
        }
        try {
            when (call.method) {
                "schedulePeriodic" -> {
                    val task = call.argument<String>("task")
                    val hours = call.argument<Number>("hours")?.toLong() ?: 0L
                    val flexHours = call.argument<Number>("flexHours")?.toLong() ?: -1L
                    if (task.isNullOrEmpty() || hours < 1 || flexHours !in 0..hours) {
                        val problem = "schedulePeriodic needs a task, hours of at least 1, " +
                            "and flexHours from 0 to hours"
                        result.error(BAD_ARGS, problem, null)
                        return
                    }
                    val constraints = Constraints.Builder()
                        .setRequiredNetworkType(
                            if (call.argument<Boolean>("requiresNetwork") == true) NetworkType.CONNECTED
                            else NetworkType.NOT_REQUIRED
                        )
                        .setRequiresBatteryNotLow(call.argument<Boolean>("batteryNotLow") == true)
                        .build()
                    CashcavalBackground.schedulePeriodic(appContext, name, task, hours, flexHours, constraints)
                        .await()
                    result.success(null)
                }
                "cancel" -> {
                    CashcavalBackground.cancel(appContext, name).await()
                    result.success(null)
                }
                "scheduled" -> result.success(CashcavalBackground.isScheduled(appContext, name))
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "${call.method} $name failed", e)
            result.error(WORK_MANAGER, e.message ?: e.javaClass.simpleName, null)
        }
    }

    companion object {
        const val CHANNEL = "me.cvjd.cashcaval/backgroundSchedule"
        private const val BAD_ARGS = "badArgs"
        private const val WORK_MANAGER = "workManager"
        private const val TAG = "CashcavalBackground"
    }
}

/**
 * Runs one background task in a Flutter engine without a UI, for one-time and periodic work alike.
 *
 * The engine starts at `cashcavalBackgroundMain` in main.dart, which asks for the task over
 * [CashcavalBackground.CHANNEL], runs it, and calls `done`. The worker then destroys the engine. The
 * engine also gets the notification queue and the Keystore signer. When the UI runs, the worker
 * finishes at once, because the UI drains the queue and fetches from banks itself.
 */
class CashcavalBackgroundWorker(context: Context, params: WorkerParameters) :
    CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        val task = inputData.getString(CashcavalBackground.KEY_TASK) ?: return Result.success()
        if (CashcavalBackground.uiActive) {
            Log.i(TAG, "Skipped $task: the UI is running")
            return Result.success()
        }
        val drain = task == CashcavalBackground.TASK_NOTIFICATIONS
        if (drain) CashcavalBackground.drainStarted()
        val done = CompletableDeferred<Boolean>()
        var engine: FlutterEngine? = null
        var notifications: CashcavalNotifications? = null
        var keystore: KeystoreSigner? = null
        try {
            withContext(Dispatchers.Main) {
                val loader = FlutterInjector.instance().flutterLoader()
                loader.startInitialization(applicationContext)
                loader.ensureInitializationComplete(applicationContext, null)
                val started = FlutterEngine(applicationContext)
                engine = started
                val messenger = started.dartExecutor.binaryMessenger
                MethodChannel(messenger, CashcavalBackground.CHANNEL).setMethodCallHandler { call, result ->
                    when (call.method) {
                        "task" -> result.success(task)
                        "uiActive" -> result.success(CashcavalBackground.uiActive)
                        "done" -> {
                            done.complete(call.argument<Boolean>("ok") == true)
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                }
                notifications = CashcavalNotifications(applicationContext, messenger, withEvents = false)
                keystore = KeystoreSigner(applicationContext, messenger)
                started.dartExecutor.executeDartEntrypoint(
                    DartExecutor.DartEntrypoint(loader.findAppBundlePath(), ENTRY_POINT)
                )
            }
            Log.i(TAG, "Started $task, attempt ${runAttemptCount + 1}")
            val ok = withTimeoutOrNull(TimeUnit.MINUTES.toMillis(TIMEOUT_MINUTES)) { done.await() }
            Log.i(TAG, "Finished $task: ${ok ?: "timed out"}")
            return when {
                ok == true -> Result.success()
                runAttemptCount + 1 < MAX_ATTEMPTS -> Result.retry()
                else -> Result.failure()
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.e(TAG, "Background $task failed", e)
            return if (runAttemptCount + 1 < MAX_ATTEMPTS) Result.retry() else Result.failure()
        } finally {
            withContext(NonCancellable + Dispatchers.Main) {
                notifications?.detach()
                keystore?.detach()
                engine?.destroy()
            }
            if (drain) CashcavalBackground.drainFinished(applicationContext)
        }
    }

    private companion object {
        const val TAG = "CashcavalBackground"
        const val ENTRY_POINT = "cashcavalBackgroundMain"
        const val TIMEOUT_MINUTES = 5L
        const val MAX_ATTEMPTS = 3
    }
}
