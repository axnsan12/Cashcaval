package me.cvjd.cashcaval

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

/**
 * Holds the snapshots of a running scan between the service and Dart. While Dart's side is
 * attached, a snapshot goes straight to it. While it is not, as when Android has destroyed the
 * activity, the hub keeps the latest snapshots, up to a cap, for Dart to take when it returns.
 */
object CashcavalScanHub {
    private const val CHANNEL = "me.cvjd.cashcaval/scan"
    private const val MAX_BUFFERED = 120
    private const val MAX_BUFFERED_CHARS = 6_000_000

    private val handler = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var attached: BinaryMessenger? = null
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

    /** Drops what an earlier scan left, so that it can't end up in the next one. */
    fun clear() {
        buffer.clear()
        bufferedChars = 0
        doneWhileDetached = false
    }

    fun deliver(json: String) {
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

    fun done() {
        val c = channel
        if (c != null) {
            handler.post { c.invokeMethod("done", null) }
        } else {
            doneWhileDetached = true
        }
    }

    /** Returns what arrived while Dart was away, and whether "Done" was tapped meanwhile. */
    fun drain(): Map<String, Any> {
        val snapshots = buffer.toList()
        val done = doneWhileDetached
        clear()
        return mapOf("snapshots" to snapshots, "done" to done)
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
                    "connected" to (CashcavalScanService.instance != null),
                    "scanning" to (CashcavalScanService.instance?.scanning ?: false),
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
                CashcavalScanService.instance?.setRows((call.argument<Number>("count") ?: 0).toInt())
                result.success(null)
            }
            "stop" -> {
                CashcavalScanService.instance?.stopScan()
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
        val service = CashcavalScanService.instance
        if (service == null) {
            result.error("not_enabled", "The scan service is not turned on.", null)
            return
        }
        val pkg = call.argument<String>("package")
        val launch = pkg?.let { activity.packageManager.getLaunchIntentForPackage(it) }
        if (pkg == null || launch == null) {
            result.error("no_app", "The app can't be opened.", null)
            return
        }
        CashcavalScanHub.clear()
        service.startScan(
            pkg,
            CashcavalScanService.OverlayLabels(
                call.argument<String>("reading") ?: "reading",
                call.argument<String>("rows") ?: "rows",
                call.argument<String>("done") ?: "Done",
            ),
        )
        activity.startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        result.success(mapOf("version" to versionOf(pkg)))
    }
}
