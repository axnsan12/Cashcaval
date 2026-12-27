package me.cvjd.cashcaval

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Intent
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Opens a file in another app (docs/features/storage.md §8), such as a PDF that the user attached to a transaction.
 *
 * `open` takes `path`, a file in the app's cache folder `open`, and its `mimeType`. It answers false when the file is
 * not in that folder or no app opens its type.
 */
class OpenFile(private val activity: Activity, messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "me.cvjd.cashcaval/open_file"
    }

    private val channel = MethodChannel(messenger, CHANNEL)

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "open" -> result.success(open(call.argument<String>("path")!!, call.argument<String>("mimeType")!!))
                else -> result.notImplemented()
            }
        }
    }

    fun detach() {
        channel.setMethodCallHandler(null)
    }

    private fun open(path: String, mimeType: String): Boolean {
        val file = File(path)
        val folder = File(activity.cacheDir, "open").canonicalFile
        // Only files of that folder may be handed to another app.
        if (!file.canonicalFile.startsWith(folder) || !file.isFile) return false
        val uri = FileProvider.getUriForFile(activity, activity.packageName + ".diagnostics", file)
        val view = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mimeType)
            clipData = ClipData.newRawUri(file.name, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return try {
            activity.startActivity(view)
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }
}
