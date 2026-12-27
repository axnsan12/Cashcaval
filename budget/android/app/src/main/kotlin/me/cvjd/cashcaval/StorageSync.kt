package me.cvjd.cashcaval

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.workDataOf
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONException
import org.json.JSONObject

/**
 * Decides whether the hourly sync job has something to do (docs/features/storage.md §5.7), before a Flutter
 * engine starts for it. It has when the device has changes or files to send, or when its last sync is long ago,
 * and the storage answers. It has nothing to do for a while after the storage has refused something.
 */
object StorageSync {
    /** The task that syncs with the storage. */
    const val TASK = "storageSync"

    private const val TAG = "CashcavalStorageSync"
    private const val WORK_ON_WIFI = "storageSyncOnWifi"
    private const val PREFERENCES = "FlutterSharedPreferences"
    private const val CONNECTION = "flutter.storageConnection"
    private const val SYNCED_AT = "flutter.storageSyncedAt"
    private const val UNSENT_CHANGES = "flutter.storageUnsentChanges"
    private const val FILES_WAITING = "flutter.storageFilesWaiting"
    private const val REFUSED_AT = "flutter.storageRefusedAt"
    private const val GOOGLE_HOST = "www.googleapis.com"
    private const val CONNECT_TIMEOUT_MS = 5000
    private val LONG_AGO_MS = TimeUnit.HOURS.toMillis(12)

    suspend fun shouldRun(context: Context): Boolean = withContext(Dispatchers.IO) {
        if (!isDue(context)) {
            Log.i(TAG, "Nothing to sync")
            return@withContext false
        }
        val address = storageAddress(context) ?: return@withContext false
        if (answers(address)) return@withContext true
        Log.i(TAG, "The storage can't be reached")
        // A server at home answers once the phone is back in its Wi-Fi.
        if (!isOnWifi(context)) enqueueOnWifi(context)
        false
    }

    private fun isDue(context: Context): Boolean {
        // Dart notes whether there are unsent changes. This must never open the database file: Android's SQLite deletes
        // a file that it finds damaged, and closing any handle on the file ends the locks of the app's own SQLite.
        val preferences = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        // After a refusal, such as from a full server, every job would send the same again. Dart takes the note away when
        // the user opens the app.
        if (System.currentTimeMillis() - preferences.getLong(REFUSED_AT, 0) in 0..LONG_AGO_MS) return false
        val sinceLastSync = System.currentTimeMillis() - preferences.getLong(SYNCED_AT, 0)
        return preferences.getBoolean(UNSENT_CHANGES, false) ||
            preferences.getBoolean(FILES_WAITING, false) ||
            sinceLastSync !in 0..LONG_AGO_MS
    }

    /** The host and the port of the storage, or null without one. */
    private fun storageAddress(context: Context): Pair<String, Int>? {
        val stored = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).getString(CONNECTION, null)
            ?: return GOOGLE_HOST to 443
        return try {
            val uri = Uri.parse(JSONObject(stored).getString("address"))
            val host = uri.host ?: return null
            host.trim('[', ']') to if (uri.port > 0) uri.port else if (uri.scheme == "http") 80 else 443
        } catch (e: JSONException) {
            null
        }
    }

    private fun answers(address: Pair<String, Int>): Boolean = try {
        Socket().use { it.connect(InetSocketAddress(address.first, address.second), CONNECT_TIMEOUT_MS) }
        true
    } catch (e: IOException) {
        false
    }

    private fun isOnWifi(context: Context): Boolean {
        val manager = context.getSystemService(ConnectivityManager::class.java) ?: return false
        val capabilities = manager.getNetworkCapabilities(manager.activeNetwork) ?: return false
        return capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
    }

    private fun enqueueOnWifi(context: Context) {
        val request = OneTimeWorkRequestBuilder<CashcavalBackgroundWorker>()
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.UNMETERED).build())
            .setInputData(workDataOf(CashcavalBackground.KEY_TASK to TASK))
            .build()
        WorkManager.getInstance(context.applicationContext)
            .enqueueUniqueWork(WORK_ON_WIFI, ExistingWorkPolicy.KEEP, request)
    }

    /** Cancels the job that waits for Wi-Fi. */
    fun cancelOnWifi(context: Context) {
        WorkManager.getInstance(context.applicationContext).cancelUniqueWork(WORK_ON_WIFI)
    }
}

/**
 * Tells the UI's Dart over [CHANNEL] when the phone joins a Wi-Fi network, with `wifiConnected`. Android calls
 * it for the network that the phone is in already, too.
 */
class WifiWatch(context: Context, messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "me.cvjd.cashcaval/wifi"
        private const val TAG = "CashcavalWifiWatch"
    }

    private val manager = context.getSystemService(ConnectivityManager::class.java)
    private val channel = MethodChannel(messenger, CHANNEL)
    private val main = Handler(Looper.getMainLooper())
    private var attached = true

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            main.post { if (attached) channel.invokeMethod("wifiConnected", null) }
        }
    }

    init {
        // A network at home can lack the internet, which a request asks for unless told otherwise.
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        try {
            manager?.registerNetworkCallback(request, callback)
        } catch (e: RuntimeException) {
            Log.w(TAG, "Couldn't watch the network", e)
        }
    }

    fun detach() {
        attached = false
        try {
            manager?.unregisterNetworkCallback(callback)
        } catch (e: IllegalArgumentException) {
            Log.w(TAG, "The network was not watched", e)
        }
    }
}
