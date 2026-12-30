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
import androidx.work.WorkInfo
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
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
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

    /** How long after its time a job counts as lost. A phone that sleeps can delay one too, and a new one does no harm. */
    private val OVERDUE_MILLIS = TimeUnit.MINUTES.toMillis(10)

    /**
     * Whether the UI's Flutter engine exists. [MainActivity] sets it when it configures the engine
     * and clears it when it cleans the engine up. A background job leaves the database to the UI
     * while it is set.
     */
    @Volatile
    var uiActive = false

    /**
     * Runs a task in the UI's Dart, while the UI's engine exists. Returns once the task has ended, with what it
     * says about another run, or null.
     */
    @Volatile
    internal var runInUi: (suspend (task: String) -> Boolean?)? = null

    /** Keeps two calls from looking at the jobs at the same time. */
    private val enqueuing = Mutex()

    /**
     * Enqueues a job that drains the notification queue in [DRAIN_DELAY_SECONDS], and returns once it is stored. A job
     * that hasn't started yet stays the only one, because it reads the queue after this call: a burst makes one run.
     * One that runs may have read the queue already, so another one follows it.
     */
    suspend fun enqueueNotificationDrain(context: Context) = enqueuing.withLock {
        val manager = WorkManager.getInstance(context.applicationContext)
        val jobs = manager.getWorkInfosForUniqueWorkFlow(WORK_NOTIFICATIONS).first()
        // A process that ended right after WorkManager had stored a job can leave one that Android doesn't know of.
        val overdue = System.currentTimeMillis() - OVERDUE_MILLIS
        val isLost = jobs.any { it.state == WorkInfo.State.ENQUEUED && it.nextScheduleTimeMillis < overdue }
        if (!isLost && jobs.any { it.state == WorkInfo.State.ENQUEUED || it.state == WorkInfo.State.BLOCKED }) {
            return@withLock
        }
        val request = OneTimeWorkRequestBuilder<CashcavalBackgroundWorker>()
            .setInitialDelay(DRAIN_DELAY_SECONDS, TimeUnit.SECONDS)
            .setInputData(workDataOf(KEY_TASK to TASK_NOTIFICATIONS))
            .build()
        val policy = if (isLost) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.APPEND_OR_REPLACE
        manager.enqueueUniqueWork(WORK_NOTIFICATIONS, policy, request).await()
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
 * Lets Dart schedule background tasks over [CHANNEL] (docs/features/external-accounts.md §8.1, §8.5,
 * docs/features/storage.md §5.7): the UI, and a background job that makes changes to send.
 *
 * Methods:
 * - `schedulePeriodic({name, task, hours, flexHours, requiresNetwork, batteryNotLow})` enqueues
 *   `task` as unique periodic work under `name` and returns null once it is enqueued.
 * - `scheduleSync({restart})` enqueues [StorageSync]'s job and returns null once it is enqueued.
 * - `cancel({name})` cancels the work and returns null once it is cancelled.
 * - `scheduled({name})` returns whether the work waits to run or runs.
 *
 * A missing or out-of-range argument fails with the code `badArgs`, and a WorkManager failure with
 * `workManager`.
 */
class CashcavalBackgroundSchedule(context: Context, messenger: BinaryMessenger, isUi: Boolean = true) {
    private val appContext = context.applicationContext
    private val channel = MethodChannel(messenger, CHANNEL)
    private val scope = MainScope()
    private val runInUi: suspend (String) -> Boolean? = ::runInDart

    init {
        if (isUi) CashcavalBackground.runInUi = runInUi
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "schedulePeriodic", "scheduleSync", "cancel", "scheduled" -> scope.launch { handle(call, result) }
                else -> result.notImplemented()
            }
        }
    }

    /** Disconnects the channel when the engine stops. Calls still running get no reply. */
    fun detach() {
        if (CashcavalBackground.runInUi === runInUi) CashcavalBackground.runInUi = null
        channel.setMethodCallHandler(null)
        scope.cancel()
    }

    /** Lets the UI's Dart run [task]. */
    private suspend fun runInDart(task: String) = withContext(Dispatchers.Main) {
        val done = CompletableDeferred<Boolean?>()
        channel.invokeMethod("run", task, object : MethodChannel.Result {
            override fun success(result: Any?) {
                done.complete(result as? Boolean)
            }

            override fun error(code: String, message: String?, details: Any?) {
                // The message is the text of a Dart error, which can quote the user's data.
                Log.w(TAG, "$task failed in the UI: $code")
                done.complete(null)
            }

            override fun notImplemented() {
                done.complete(null)
            }
        })
        done.await()
    }

    private suspend fun handle(call: MethodCall, result: MethodChannel.Result) {
        val name = if (call.method == "scheduleSync") StorageSync.TASK else call.argument<String>("name")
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
                "scheduleSync" -> {
                    StorageSync.enqueue(appContext, restart = call.argument<Boolean>("restart") == true)
                    result.success(null)
                }
                "cancel" -> {
                    if (name == StorageSync.TASK) StorageSync.cancelOnWifi(appContext)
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
 * engine also gets the notification queue and the Keystore signer. When the UI runs, the UI drains the queue and syncs
 * with the storage, while the job keeps the process awake. The UI fetches from banks itself, so that job finishes at once.
 */
class CashcavalBackgroundWorker(context: Context, params: WorkerParameters) :
    CoroutineWorker(context, params) {

    /**
     * Whether a sync leaves something that a later job may send. Dart says no when only the user can go on, such as
     * by opening the app after an update. A run that ends without a word leaves it to what waits.
     */
    private var mayGoOn = true

    override suspend fun doWork(): Result {
        val task = inputData.getString(CashcavalBackground.KEY_TASK) ?: return Result.success()
        ServicesProcess.start(applicationContext)
        if (task != StorageSync.TASK) return oneAtATime.withLock { run(task) }
        // Looks once it is its turn, because the job before it may have sent everything.
        oneAtATime.withLock { if (StorageSync.shouldRun(applicationContext)) run(task) }
        val goOn = mayGoOn && StorageSync.somethingWaits(applicationContext)
        return if (goOn && !StorageSync.waitedForWifi(inputData)) Result.retry() else Result.success()
    }

    private suspend fun run(task: String): Result {
        val drains = task == CashcavalBackground.TASK_NOTIFICATIONS
        // A job that runs again may have been ended after it had emptied the queue, and Dart then has the rest to do.
        if (drains && runAttemptCount == 0 && !hasNotifications()) return Result.success()
        if (CashcavalBackground.uiActive) {
            if (task != StorageSync.TASK && !drains) {
                Log.i(TAG, "Skipped $task: the UI is running")
                return Result.success()
            }
            // The UI often stays in memory for days, and Android stops its timers there. The job keeps it awake.
            Log.i(TAG, "Running $task in the UI")
            val answer = withTimeoutOrNull(TimeUnit.MINUTES.toMillis(TIMEOUT_MINUTES)) {
                CashcavalBackground.runInUi?.invoke(task)
            }
            if (drains) return if (hasNotifications()) retry(task) else Result.success()
            mayGoOn = answer ?: true
            return Result.success()
        }
        val done = CompletableDeferred<Boolean>()
        var isStopping = false
        var engine: FlutterEngine? = null
        var notifications: CashcavalNotifications? = null
        var keystore: KeystoreSigner? = null
        var syncLock: SyncLock? = null
        var schedule: CashcavalBackgroundSchedule? = null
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
                        "uiActive" -> result.success(CashcavalBackground.uiActive || isStopping)
                        "done" -> {
                            mayGoOn = call.argument<Boolean>("again") ?: true
                            done.complete(call.argument<Boolean>("ok") == true)
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                }
                notifications = CashcavalNotifications(applicationContext, messenger, withEvents = false)
                keystore = KeystoreSigner(applicationContext, messenger)
                syncLock = SyncLock(messenger)
                // The sync's own job goes on by itself while something waits.
                if (task != StorageSync.TASK) {
                    schedule = CashcavalBackgroundSchedule(applicationContext, messenger, isUi = false)
                }
                started.dartExecutor.executeDartEntrypoint(
                    DartExecutor.DartEntrypoint(loader.findAppBundlePath(), ENTRY_POINT)
                )
            }
            Log.i(TAG, "Started $task, attempt ${runAttemptCount + 1}")
            val ok = withTimeoutOrNull(TimeUnit.MINUTES.toMillis(TIMEOUT_MINUTES)) { done.await() }
            Log.i(TAG, "Finished $task: ${ok ?: "timed out"}")
            // Dart leaves the rest of the queue to the UI when that comes up, and Android can end the UI again.
            return if (ok == true && !(drains && hasNotifications())) Result.success() else retry(task)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.e(TAG, "Background $task failed", e)
            return retry(task)
        } finally {
            withContext(NonCancellable + Dispatchers.Main) {
                // Android stops a job when the network goes, for example. The task ends as it does for the UI, and closes
                // the database. An engine that ends in the middle of a transaction could leave the database locked.
                if (engine != null && !done.isCompleted) {
                    isStopping = true
                    withTimeoutOrNull(STOP_TIMEOUT_MS) { done.await() }
                }
                notifications?.detach()
                keystore?.detach()
                schedule?.detach()
                engine?.destroy()
                // After the engine, whose Dart code may still have been at work.
                syncLock?.detach()
            }
        }
    }

    /**
     * Lets a failed job run again, up to [MAX_ATTEMPTS] times. The last failure of the notifications counts as an end,
     * because WorkManager would give up the job that follows for the notifications that came since.
     */
    private fun retry(task: String): Result = when {
        runAttemptCount + 1 < MAX_ATTEMPTS -> Result.retry()
        task == CashcavalBackground.TASK_NOTIFICATIONS -> Result.success()
        else -> Result.failure()
    }

    /** Whether the queue holds anything. A store that can't be read leaves the question to Dart. */
    private fun hasNotifications(): Boolean = try {
        NotificationStore.open(applicationContext, waitMillis = 3000).hasPending()
    } catch (e: IOException) {
        true
    }

    private companion object {
        /** The jobs work on one database, so they run one after another. */
        val oneAtATime = Mutex()
        const val TAG = "CashcavalBackground"
        const val ENTRY_POINT = "cashcavalBackgroundMain"
        const val TIMEOUT_MINUTES = 5L
        const val STOP_TIMEOUT_MS = 10_000L
        const val MAX_ATTEMPTS = 3
    }
}
