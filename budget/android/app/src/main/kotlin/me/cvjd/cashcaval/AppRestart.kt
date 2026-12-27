package me.cvjd.cashcaval

import android.app.Activity
import android.app.ActivityOptions
import android.app.UiModeManager
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Process
import android.window.SplashScreen
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Restarts Cashcaval in a new process after its data was replaced or deleted
 * (docs/features/backup-and-sync.md §4.8).
 */
class AppRestart(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, CHANNEL)

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "restart" -> try {
                    activity.startActivity(RestartActivity.intent(activity))
                    result.success(null)
                } catch (e: Exception) {
                    result.error("restart", e.message ?: e.javaClass.simpleName, null)
                }
                "setNightMode" -> {
                    setNightMode(call.arguments as Boolean?)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Sets the theme of the splash screen, where Android can keep one for the app: dark, light, or
     * the phone's with null.
     */
    private fun setNightMode(night: Boolean?) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        activity.getSystemService(UiModeManager::class.java).setApplicationNightMode(
            when (night) {
                true -> UiModeManager.MODE_NIGHT_YES
                false -> UiModeManager.MODE_NIGHT_NO
                null -> UiModeManager.MODE_NIGHT_AUTO
            }
        )
    }

    fun detach() {
        channel.setMethodCallHandler(null)
    }

    private companion object {
        const val CHANNEL = "me.cvjd.cashcaval/restart"
    }
}

/**
 * Ends the app's process and opens [MainActivity] again. It runs in a process of its own, set in the
 * manifest, so it outlives the one it ends. An activity in the ended process could not start the next
 * one reliably. When Android doesn't start this activity, the app's process keeps running and can ask
 * the user to restart.
 */
class RestartActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val pid = intent.getIntExtra(EXTRA_PID, 0)
        // Not a normal exit: that runs the engine's shutdown code, which can crash.
        if (pid > 0 && pid != Process.myPid()) Process.killProcess(pid)
        startActivity(
            Intent(this, MainActivity::class.java)
                .setAction(Intent.ACTION_MAIN)
                .addCategory(Intent.CATEGORY_LAUNCHER)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            splashWithIcon()
        )
        finish()
        Runtime.getRuntime().exit(0)
    }

    /**
     * Asks for the app's icon on the splash screen. Android shows it by default only when the user
     * opens the app, and an empty screen when an activity does.
     */
    private fun splashWithIcon(): Bundle? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return null
        return ActivityOptions.makeBasic()
            .setSplashScreenStyle(SplashScreen.SPLASH_SCREEN_STYLE_ICON)
            .toBundle()
    }

    companion object {
        private const val EXTRA_PID = "pid"

        /** Returns the intent that restarts the process it is made in. */
        fun intent(activity: Activity): Intent =
            Intent(activity, RestartActivity::class.java)
                .putExtra(EXTRA_PID, Process.myPid())
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
}
