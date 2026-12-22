package me.cvjd.cashcaval

import android.content.ClipData
import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Opens the user's mail app with a draft that holds the encrypted diagnostics file. A mailto: link
 * cannot carry an attachment, so the draft is an ACTION_SEND intent: the address in EXTRA_EMAIL, the
 * file as a content URI from the app's FileProvider, and the type message/rfc822, which mail apps
 * accept. The chooser also lists other apps that accept any file.
 *
 * `sendMail` takes `path` (a file in the app's cache `diagnostics` folder), `email`, `subject` and
 * `body`. It answers true when the chooser was opened, and false when the file is not in that folder
 * or no mail app is installed.
 */
class DiagnosticsMail(private val activity: FragmentActivity, messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "me.cvjd.cashcaval/diagnostics"
    }

    private val channel = MethodChannel(messenger, CHANNEL)

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "sendMail" -> result.success(
                    sendMail(
                        call.argument<String>("path")!!,
                        call.argument<String>("email")!!,
                        call.argument<String>("subject") ?: "",
                        call.argument<String>("body") ?: "",
                    )
                )
                else -> result.notImplemented()
            }
        }
    }

    fun detach() {
        channel.setMethodCallHandler(null)
    }

    private fun sendMail(path: String, email: String, subject: String, body: String): Boolean {
        val file = File(path)
        val folder = File(activity.cacheDir, "diagnostics").canonicalFile
        // Only files of the diagnostics folder may be handed to another app.
        if (!file.canonicalFile.startsWith(folder) || !file.isFile) return false
        // The chooser opens even when no app can take the draft, so look for a mail app first.
        val mailto = Intent(Intent.ACTION_SENDTO, Uri.parse("mailto:"))
        if (mailto.resolveActivity(activity.packageManager) == null) return false
        val uri = FileProvider.getUriForFile(activity, activity.packageName + ".diagnostics", file)
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "message/rfc822"
            putExtra(Intent.EXTRA_EMAIL, arrayOf(email))
            putExtra(Intent.EXTRA_SUBJECT, subject)
            putExtra(Intent.EXTRA_TEXT, body)
            putExtra(Intent.EXTRA_STREAM, uri)
            clipData = ClipData.newRawUri(file.name, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        activity.startActivity(Intent.createChooser(send, null))
        return true
    }
}
