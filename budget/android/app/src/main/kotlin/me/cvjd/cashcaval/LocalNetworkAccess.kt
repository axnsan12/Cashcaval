package me.cvjd.cashcaval

import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The permission to reach devices in the local network, such as a WebDAV server at home. Android asks for it
 * from version 17 on. Without it, a connection to such a device gets no answer.
 *
 * Dart calls `isAllowed`, and `request`, which shows Android's question. Both return whether the app may.
 */
class LocalNetworkAccess(private val activity: FragmentActivity, messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "me.cvjd.cashcaval/local_network"
        private const val PERMISSION = "android.permission.ACCESS_LOCAL_NETWORK"
        private const val FIRST_VERSION = 37
    }

    private val channel = MethodChannel(messenger, CHANNEL)
    private var pending: MethodChannel.Result? = null

    // Registered while the activity is created, as the activity result API requires.
    private val launcher = activity.registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { allowed ->
        pending?.success(allowed)
        pending = null
    }

    private val isAllowed: Boolean
        get() = Build.VERSION.SDK_INT < FIRST_VERSION ||
            ContextCompat.checkSelfPermission(activity, PERMISSION) == PackageManager.PERMISSION_GRANTED

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "isAllowed" -> result.success(isAllowed)
                "request" -> request(result)
                else -> result.notImplemented()
            }
        }
    }

    fun detach() {
        channel.setMethodCallHandler(null)
        pending?.success(false)
        pending = null
    }

    private fun request(result: MethodChannel.Result) {
        if (isAllowed) return result.success(true)
        pending?.success(false)
        pending = result
        launcher.launch(PERMISSION)
    }
}
