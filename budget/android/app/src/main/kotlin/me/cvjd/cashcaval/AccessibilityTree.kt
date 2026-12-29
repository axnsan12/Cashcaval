package me.cvjd.cashcaval

import android.content.Context
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.accessibility.AccessibilityManager
import io.flutter.embedding.engine.systemchannels.AccessibilityChannel
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Turns Flutter's accessibility tree off while Cashcaval's own scan service is the only accessibility service.
 *
 * Flutter builds that tree and sends its changes to Android with every frame as soon as any accessibility service is
 * on, whatever the service reads. The scan service reads other apps only, so nobody would use the tree, and scrolling
 * would wait for it. With any other service on, such as a screen reader or a password manager, the tree stays.
 *
 * It also tells Dart whether a screen reader is on (`lib/struct/accessibilityTreePace.dart`). Android calls that touch
 * exploration: a finger reads what it touches.
 */
class AccessibilityTree(context: Context, private val channel: AccessibilityChannel, messenger: BinaryMessenger) {
    private val app = context.applicationContext
    private val manager = app.getSystemService(AccessibilityManager::class.java)
    private val handler = Handler(Looper.getMainLooper())
    private val update = Runnable { update() }
    private val dart = MethodChannel(messenger, CHANNEL)
    private val screenReaderListener =
        AccessibilityManager.TouchExplorationStateChangeListener { on -> dart.invokeMethod("screenReader", on) }

    /** Flutter listens to the same change and turns the tree on, so this has the last word. */
    private val stateListener = AccessibilityManager.AccessibilityStateChangeListener { handler.post(update) }

    /** With one service on already, only the setting tells that another one follows. */
    private val setting = object : ContentObserver(handler) {
        override fun onChange(selfChange: Boolean) = update()
    }

    init {
        dart.setMethodCallHandler { call, result ->
            if (call.method == "screenReader") result.success(manager.isTouchExplorationEnabled) else result.notImplemented()
        }
        manager.addTouchExplorationStateChangeListener(screenReaderListener)
        manager.addAccessibilityStateChangeListener(stateListener)
        app.contentResolver.registerContentObserver(
            Settings.Secure.getUriFor(Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES),
            false,
            setting,
        )
    }

    fun detach() {
        dart.setMethodCallHandler(null)
        manager.removeTouchExplorationStateChangeListener(screenReaderListener)
        manager.removeAccessibilityStateChangeListener(stateListener)
        app.contentResolver.unregisterContentObserver(setting)
        handler.removeCallbacks(update)
    }

    /** Sets the tree by the services that are on. Flutter turns it on when its view attaches, so call this after that. */
    fun update() {
        if (!manager.isEnabled) return
        val enabled =
            Settings.Secure.getString(app.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES)
        if (hasOnlyServicesOf(app.packageName, enabled)) {
            channel.onAndroidAccessibilityDisabled()
        } else {
            channel.onAndroidAccessibilityEnabled()
        }
    }

    companion object {
        private const val CHANNEL = "me.cvjd.cashcaval/accessibility_tree"

        /**
         * Returns whether every service in Android's setting [enabled] is one of [packageName]. Accessibility without a
         * service in the setting comes from a test tool, which reads the tree.
         */
        fun hasOnlyServicesOf(packageName: String, enabled: String?): Boolean {
            val services = enabled.orEmpty().split(':').filter { it.isNotBlank() }
            return services.isNotEmpty() && services.all { it.substringBefore('/') == packageName }
        }
    }
}
