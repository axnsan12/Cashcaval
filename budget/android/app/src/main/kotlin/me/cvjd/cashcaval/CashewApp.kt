package me.cvjd.cashcaval

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import androidx.activity.result.ActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.IOException

/**
 * Helps a Cashew user move their data on the first start: looks for Cashew on the device, opens it,
 * and picks the data file Cashew exported. The manifest declares Cashew's package under `<queries>`,
 * so Android 11 and later let Cashcaval see it.
 *
 * `isCashewInstalled` answers whether Cashew is installed. `openCashew` starts Cashew's launcher
 * activity and answers whether it could. `pickFromDownloads` opens the system file picker in the
 * Downloads folder, where Cashew saves its data files, and answers the picked file's `name` and
 * `bytes`, or null when the user cancels.
 */
class CashewApp(private val activity: FragmentActivity, messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "me.cvjd.cashcaval/cashew"
        const val CASHEW_PACKAGE = "com.budget.tracker_app"
        private const val EXTERNAL_STORAGE_DOCUMENTS = "com.android.externalstorage.documents"
    }

    private val channel = MethodChannel(messenger, CHANNEL)
    private var pending: MethodChannel.Result? = null

    // Registered while the activity is created, as the activity result API requires.
    private val launcher = activity.registerForActivityResult(
        ActivityResultContracts.StartActivityForResult(), ::onPicked
    )

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "isCashewInstalled" -> result.success(isInstalled())
                "openCashew" -> result.success(open())
                "pickFromDownloads" -> pickFromDownloads(result)
                else -> result.notImplemented()
            }
        }
    }

    fun detach() {
        channel.setMethodCallHandler(null)
        pending?.error("detached", "The activity went away", null)
        pending = null
    }

    private fun isInstalled(): Boolean {
        val packageManager = activity.packageManager
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getPackageInfo(CASHEW_PACKAGE, PackageManager.PackageInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                packageManager.getPackageInfo(CASHEW_PACKAGE, 0)
            }
            true
        } catch (e: PackageManager.NameNotFoundException) {
            false
        }
    }

    private fun open(): Boolean {
        val intent = activity.packageManager.getLaunchIntentForPackage(CASHEW_PACKAGE) ?: return false
        return try {
            activity.startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun pickFromDownloads(result: MethodChannel.Result) {
        if (pending != null) {
            result.error("busy", "The picker is already open", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val downloads = DocumentsContract.buildDocumentUri(
                    EXTERNAL_STORAGE_DOCUMENTS, "primary:" + Environment.DIRECTORY_DOWNLOADS
                )
                putExtra(DocumentsContract.EXTRA_INITIAL_URI, downloads)
            }
        }
        pending = result
        try {
            launcher.launch(intent)
        } catch (e: ActivityNotFoundException) {
            pending = null
            result.error("no_picker", "No app can pick a file", null)
        }
    }

    private fun onPicked(activityResult: ActivityResult) {
        val result = pending ?: return
        pending = null
        val uri = activityResult.data?.data
        if (activityResult.resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return
        }
        // Reads the file off the main thread; a data file can take a moment.
        Thread {
            try {
                val name = displayName(uri)
                val bytes = activity.contentResolver.openInputStream(uri)?.use { it.readBytes() }
                    ?: throw IOException("The file could not be opened")
                activity.runOnUiThread { result.success(mapOf("name" to name, "bytes" to bytes)) }
            } catch (e: Exception) {
                activity.runOnUiThread { result.error("read_failed", e.message, null) }
            }
        }.start()
    }

    private fun displayName(uri: Uri): String {
        activity.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val name = cursor.getString(0)
                    if (!name.isNullOrEmpty()) return name
                }
            }
        return uri.lastPathSegment ?: ""
    }
}
