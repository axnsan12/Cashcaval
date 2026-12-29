package me.cvjd.cashcaval

import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.RemoteException
import android.provider.Settings
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Holds the snapshots of a running scan between the service's process and Dart. While Dart's side is
 * attached, a snapshot goes straight to it. While it is not, as when Android has destroyed the
 * activity, the hub keeps the latest snapshots, up to a cap, for Dart to take when it returns.
 * Everything here runs on the main thread.
 */
object CashcavalScanHub {
    private const val CHANNEL = "me.cvjd.cashcaval/scan"
    private const val MAX_BUFFERED = 120
    private const val MAX_BUFFERED_CHARS = 6_000_000

    private var channel: MethodChannel? = null
    private var attached: BinaryMessenger? = null

    /** The running scan. What another one still sends is dropped, so that it can't end up in this one. */
    private var scan: ScanReceiver? = null
    private val buffer = ArrayDeque<String>()
    private var bufferedChars = 0
    private var doneWhileDetached = false

    fun attach(messenger: BinaryMessenger, bridge: CashcavalScanBridge) {
        val c = MethodChannel(messenger, CHANNEL)
        c.setMethodCallHandler(bridge)
        channel = c
        attached = messenger
    }

    /** Detaches [messenger]. A newer activity's messenger stays when an older one detaches late. */
    fun detach(messenger: BinaryMessenger) {
        if (attached !== messenger) return
        channel?.setMethodCallHandler(null)
        channel = null
        attached = null
    }

    /** Drops what an earlier scan left, and takes what [next] receives from here on. */
    fun begin(next: ScanReceiver) {
        clear()
        scan = next
    }

    private fun clear() {
        buffer.clear()
        bufferedChars = 0
        doneWhileDetached = false
    }

    fun deliver(from: ScanReceiver, json: String) {
        if (from !== scan) return
        val c = channel
        if (c != null) {
            c.invokeMethod("snapshot", json)
            return
        }
        buffer.addLast(json)
        bufferedChars += json.length
        while (buffer.size > MAX_BUFFERED || bufferedChars > MAX_BUFFERED_CHARS) {
            bufferedChars -= buffer.removeFirst().length
        }
    }

    fun done(from: ScanReceiver) {
        if (from !== scan) return
        val c = channel
        if (c != null) c.invokeMethod("done", null) else doneWhileDetached = true
    }

    /** Returns what arrived while Dart was away, and whether "Done" was tapped meanwhile. */
    fun drain(): Map<String, Any> {
        val snapshots = buffer.toList()
        val done = doneWhileDetached
        clear()
        return mapOf("snapshots" to snapshots, "done" to done)
    }
}

/** Takes the screens of one scan from the service's process, and puts their parts together. */
class ScanReceiver : IScanReceiver.Stub() {
    private val handler = Handler(Looper.getMainLooper())
    private val parts = ByteArrayOutputStream()

    @Synchronized
    override fun screen(part: ByteArray, last: Boolean) {
        parts.write(part)
        if (!last) return
        val json = parts.toString("UTF-8")
        parts.reset()
        handler.post { CashcavalScanHub.deliver(this, json) }
    }

    override fun done() {
        handler.post { CashcavalScanHub.done(this) }
    }
}

/**
 * Starts and ends scans in the service's process. The calls run one after another on a thread of their own, because
 * they wait for that process.
 */
private object ScanControl {
    private const val CONNECT_SECONDS = 5L
    private const val TAG = "CashcavalScan"
    private val executor = Executors.newSingleThreadExecutor()
    private var connection: Connection? = null
    private var scan: IScan? = null

    private class Connection(val context: Context) : ServiceConnection {
        val control = CompletableFuture<IScanControl>()

        override fun onServiceConnected(name: ComponentName, service: IBinder) {
            control.complete(IScanControl.Stub.asInterface(service))
        }

        // The service's process has ended, and the scan with it. Dart keeps the screens it has.
        override fun onServiceDisconnected(name: ComponentName) = executor.execute { close(this) }
    }

    /** Runs [then] on the main thread with whether the scan has started. */
    fun start(
        context: Context,
        packageName: String,
        labels: CashcavalScanService.OverlayLabels,
        receiver: ScanReceiver,
        then: (Boolean) -> Unit,
    ) = executor.execute {
        connection?.let(::close)
        val opened = Connection(context.applicationContext)
        connection = opened
        scan = try {
            val intent = Intent(opened.context, ScanControlService::class.java)
            opened.context.bindService(intent, opened, Context.BIND_AUTO_CREATE)
            opened.control.get(CONNECT_SECONDS, TimeUnit.SECONDS)
                .start(packageName, labels.reading, labels.rows, labels.done, receiver)
        } catch (e: Exception) {
            Log.w(TAG, "The scan can't start", e)
            null
        }
        val started = scan != null
        if (!started) close(opened)
        Handler(Looper.getMainLooper()).post { then(started) }
    }

    fun setRows(count: Int) = executor.execute { call { it.setRows(count) } }

    fun stop() = executor.execute {
        call { it.stop() }
        connection?.let(::close)
    }

    private fun call(action: (IScan) -> Unit) {
        try {
            scan?.let(action)
        } catch (e: RemoteException) {
            // The service's process has ended, and the scan with it.
        }
    }

    private fun close(ended: Connection) {
        if (connection !== ended) return
        connection = null
        scan = null
        ended.context.unbindService(ended)
    }
}

/** Cashcaval's side of the scan: Android's settings, the list of apps, and the service. */
class CashcavalScanBridge(
    private val activity: Activity,
    private val messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {
    init {
        CashcavalScanHub.attach(messenger, this)
    }

    fun detach() {
        CashcavalScanHub.detach(messenger)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(
                mapOf(
                    "enabled" to CashcavalScanService.isEnabled(activity),
                    "sdk" to Build.VERSION.SDK_INT,
                    "installer" to installer(),
                ),
            )
            "openAccessibilitySettings" -> {
                activity.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                result.success(true)
            }
            "openAppDetails" -> {
                activity.startActivity(
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                        .setData(Uri.parse("package:${activity.packageName}")),
                )
                result.success(true)
            }
            "launchableApps" -> launchableApps(result)
            "appIcon" -> appIcon(call, result)
            "start" -> start(call, result)
            "setRows" -> {
                ScanControl.setRows((call.argument<Number>("count") ?: 0).toInt())
                result.success(null)
            }
            "stop" -> {
                ScanControl.stop()
                result.success(null)
            }
            "drain" -> result.success(CashcavalScanHub.drain())
            else -> result.notImplemented()
        }
    }

    /**
     * The package name of the app that installed Cashcaval: a store, or Android's package installer for
     * an APK that the user opened. Null for an install with adb.
     */
    private fun installer(): String? = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            activity.packageManager.getInstallSourceInfo(activity.packageName).installingPackageName
        } else {
            @Suppress("DEPRECATION")
            activity.packageManager.getInstallerPackageName(activity.packageName)
        }
    } catch (_: Exception) {
        null
    }

    /**
     * Lists the apps that the launcher shows, on a background thread: reading an app's name opens that
     * app's resources, which is slow on a phone full of apps.
     */
    private fun launchableApps(result: MethodChannel.Result) {
        background.execute {
            try {
                val pm = activity.packageManager
                val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                val apps = pm.queryIntentActivities(intent, 0)
                    .distinctBy { it.activityInfo.packageName }
                    .filter { it.activityInfo.packageName != activity.packageName }
                    .map { mapOf("package" to it.activityInfo.packageName, "label" to it.loadLabel(pm).toString()) }
                activity.runOnUiThread { result.success(apps) }
            } catch (e: Exception) {
                activity.runOnUiThread { result.error("apps_unavailable", e.message, null) }
            }
        }
    }

    /**
     * Draws an app's icon to a PNG on a background thread, so a long list of apps never blocks the
     * main thread. Replies with null when the app has no icon or is gone.
     */
    private fun appIcon(call: MethodCall, result: MethodChannel.Result) {
        val pkg = call.argument<String>("package")
        val px = (call.argument<Number>("size") ?: 96).toInt().coerceIn(16, 256)
        if (pkg == null) {
            result.success(null)
            return
        }
        background.execute {
            val bytes = try {
                val drawable = activity.packageManager.getApplicationIcon(pkg)
                val bitmap = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
                drawable.setBounds(0, 0, px, px)
                drawable.draw(Canvas(bitmap))
                val out = ByteArrayOutputStream()
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                bitmap.recycle()
                out.toByteArray()
            } catch (_: Exception) {
                null
            }
            activity.runOnUiThread { result.success(bytes) }
        }
    }

    private val background = Executors.newFixedThreadPool(2)

    private fun versionOf(pkg: String): String? = try {
        activity.packageManager.getPackageInfo(pkg, 0).versionName
    } catch (_: PackageManager.NameNotFoundException) {
        null
    }

    private fun start(call: MethodCall, result: MethodChannel.Result) {
        val pkg = call.argument<String>("package")
        val launch = pkg?.let { activity.packageManager.getLaunchIntentForPackage(it) }
        if (pkg == null || launch == null) {
            result.error("no_app", "The app can't be opened.", null)
            return
        }
        val receiver = ScanReceiver()
        CashcavalScanHub.begin(receiver)
        val labels = CashcavalScanService.OverlayLabels(
            call.argument<String>("reading") ?: "reading",
            call.argument<String>("rows") ?: "rows",
            call.argument<String>("done") ?: "Done",
        )
        ScanControl.start(activity, pkg, labels, receiver) { started ->
            if (!started) {
                result.error("not_enabled", "The scan service is not turned on.", null)
                return@start
            }
            try {
                activity.startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                result.success(mapOf("version" to versionOf(pkg)))
            } catch (e: Exception) {
                ScanControl.stop()
                result.error("no_app", "The app can't be opened.", null)
            }
        }
    }
}
