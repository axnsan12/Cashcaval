package me.cvjd.cashcaval

import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.NotificationManagerCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.IOException

/**
 * Connects a Flutter engine to [NotificationStore] and to Android's notification access settings.
 *
 * The method channel [CHANNEL] serves both the UI engine and the background engine. Its calls run one after another
 * on a thread of their own, because a change of the store writes to the disk and can wait for the listener's process.
 * Only the UI engine also gets the event channel [EVENTS], which tells Dart that the queue has something new while Dart
 * listens. [context] opens the settings pages; an activity opens them in its own task.
 */
class CashcavalNotifications(
    private val context: Context,
    messenger: BinaryMessenger,
    withEvents: Boolean,
) {
    private val appContext = context.applicationContext
    private val store = NotificationStore.open(appContext, STORE_WAIT_MILLIS)
    private val methods =
        MethodChannel(messenger, CHANNEL, StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
    private val events = if (withEvents) EventChannel(messenger, EVENTS) else null
    private var sink: EventChannel.EventSink? = null

    init {
        methods.setMethodCallHandler { call, result ->
            try {
                handle(call, result)
            } catch (e: IOException) {
                result.error("store", e.message ?: e.javaClass.simpleName, null)
            }
        }
        events?.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                sink = events
                activeSink = events
            }

            override fun onCancel(arguments: Any?) {
                if (activeSink === sink) activeSink = null
                sink = null
            }
        })
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hasAccess" -> result.success(hasAccess(appContext))
            "openAccessSettings" -> result.success(openAccessSettings())
            "isIgnoringBatteryOptimizations" -> {
                val power = appContext.getSystemService(PowerManager::class.java)
                result.success(power?.isIgnoringBatteryOptimizations(appContext.packageName) ?: false)
            }
            "openBatterySettings" ->
                result.success(open(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)))
            "setAllowList" -> {
                store.setAllowList(strings(call.arguments))
                result.success(null)
            }
            "allowList" -> result.success(store.allowList())
            "startCapture" -> {
                store.startCapture()
                result.success(null)
            }
            "stopCapture" -> {
                store.stopCapture()
                result.success(null)
            }
            "capturedApps" -> result.success(store.capturedApps())
            "samples" -> {
                val packageName = call.arguments as? String
                if (packageName == null) {
                    result.error("bad_args", "samples needs a package name", null)
                } else {
                    result.success(store.samples(packageName))
                }
            }
            "pending" -> result.success(store.pending())
            "diagnostics" -> result.success(NotificationDiagnostics.read(appContext))
            "clearDiagnostics" -> {
                NotificationDiagnostics.clear(appContext)
                result.success(null)
            }
            "ack" -> {
                store.ack(strings(call.arguments))
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** Disconnects both channels when the engine stops. */
    fun detach() {
        methods.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        if (activeSink === sink) activeSink = null
        sink = null
    }

    /**
     * Opens Cashcaval's page in the notification access settings, or the list of all listeners where
     * the phone has no such page. Returns whether a settings page opened.
     */
    private fun openAccessSettings(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val component = ComponentName(appContext, CashcavalNotificationListener::class.java)
            val detail = Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS)
                .putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME, component.flattenToString())
            if (open(detail)) return true
        }
        return open(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
    }

    /** Starts [intent] and returns whether an activity took it. */
    private fun open(intent: Intent): Boolean {
        if (context !is Activity) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            context.startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun strings(arguments: Any?): List<String> =
        (arguments as? List<*>)?.filterIsInstance<String>() ?: listOf()

    companion object {
        const val CHANNEL = "me.cvjd.cashcaval/notifications"
        const val EVENTS = "me.cvjd.cashcaval/notifications/events"

        /** The sink of the UI engine while Dart listens to [EVENTS]. */
        private var activeSink: EventChannel.EventSink? = null

        /** Returns whether the user granted Cashcaval notification access. */
        fun hasAccess(context: Context): Boolean =
            NotificationManagerCompat.getEnabledListenerPackages(context).contains(context.packageName)

        /** How long a call waits for the listener's process. */
        private const val STORE_WAIT_MILLIS = 3000L

        /** Tells the open app that the queue has something new. Runs on the main thread, as the event sink requires. */
        fun tellApp() {
            activeSink?.success(null)
        }
    }
}
