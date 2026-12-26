package me.cvjd.cashcaval

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import androidx.core.content.IntentCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Takes the files that other apps share with Cashcaval (docs/features/share-target.md).
 *
 * [receive] copies the files of a share intent to the app's cache, in the background, and tells Dart
 * once they are there. Dart takes a share when it can show it, reads the files and deletes the copies.
 * The copies are named by number, and nothing about a file is written to the log.
 *
 * The other app's files are only readable while Cashcaval's activity holds the access that came with
 * the intent, so they are copied at once and not when Dart asks.
 */
object SharedFiles {
    private const val CHANNEL = "me.cvjd.cashcaval/sharedFiles"
    private const val FOLDER = "shared"

    /** The most files of one share. Dart is told how many more there were. */
    private const val MAX_FILES = 10

    /** The largest file, in bytes. */
    private const val MAX_BYTES = 50L * 1024 * 1024

    private val main = Handler(Looper.getMainLooper())

    // One thread, so the leftovers of an earlier run are deleted before the first copy starts.
    private val worker = Executors.newSingleThreadExecutor()
    private var cleaned = false

    // The shares that Dart hasn't taken. Read and changed on the main thread only.
    private val waiting = mutableListOf<Share>()

    private var channel: MethodChannel? = null
    private var channelMessenger: BinaryMessenger? = null

    private class Share(var answer: Map<String, Any?>? = null)

    private class TooLarge : IOException()

    /**
     * Keeps the files of [intent] when it is a share with files. Android sends the intent that started the
     * activity again when the user reopens it from the recent apps, and that one is ignored.
     */
    fun receive(context: Context, intent: Intent?) {
        if (intent == null) return
        if (intent.action != Intent.ACTION_SEND && intent.action != Intent.ACTION_SEND_MULTIPLE) return
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val uris = urisOf(intent)
        if (uris.isEmpty()) return
        val appContext = context.applicationContext
        val declaredType = intent.type
        val share = Share()
        waiting.add(share)
        deleteLeftovers(appContext)
        worker.execute {
            val answer = copy(appContext, uris, declaredType)
            main.post {
                share.answer = answer
                channel?.invokeMethod("shared", null)
            }
        }
    }

    /** Connects the method channel of a starting Flutter engine. */
    fun attach(context: Context, messenger: BinaryMessenger) {
        deleteLeftovers(context.applicationContext)
        val methodChannel = MethodChannel(messenger, CHANNEL)
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                // Whether a share waits, also while its files are still being copied.
                "waiting" -> result.success(waiting.isNotEmpty())
                // The shares whose files are copied, oldest first. Dart owns the copies from here on.
                "take" -> {
                    val ready = waiting.filter { it.answer != null }
                    waiting.removeAll(ready)
                    result.success(ready.map { it.answer })
                }
                else -> result.notImplemented()
            }
        }
        channel = methodChannel
        channelMessenger = messenger
    }

    /**
     * Disconnects the method channel of the engine behind [messenger] when it stops. Android may
     * destroy an old activity after the next one has started, so a newer engine's channel stays.
     */
    fun detach(messenger: BinaryMessenger) {
        if (channelMessenger !== messenger) return
        channel?.setMethodCallHandler(null)
        channel = null
        channelMessenger = null
    }

    private fun urisOf(intent: Intent): List<Uri> {
        val extras = if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)?.let { listOf(it) }
        }
        if (!extras.isNullOrEmpty()) return extras.filterNotNull()
        // Some apps put the files in the clip data alone.
        val clip = intent.clipData ?: return emptyList()
        return (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
    }

    private fun copy(context: Context, uris: List<Uri>, declaredType: String?): Map<String, Any?> {
        val folder = File(File(context.cacheDir, FOLDER), UUID.randomUUID().toString())
        val files = mutableListOf<Map<String, Any?>>()
        var unreadable = 0
        var tooLarge = 0
        for ((index, uri) in uris.take(MAX_FILES).withIndex()) {
            val target = File(folder, index.toString())
            try {
                if (!mayRead(context, uri)) throw IOException()
                folder.mkdirs()
                copyFile(context, uri, target)
                files.add(
                    mapOf(
                        "path" to target.path,
                        "name" to nameOf(context, uri),
                        "type" to (context.contentResolver.getType(uri) ?: declaredType),
                    )
                )
            } catch (e: TooLarge) {
                target.delete()
                tooLarge++
            } catch (e: Exception) {
                // The other app withdrew the access, or its file is gone.
                target.delete()
                unreadable++
            }
        }
        return mapOf(
            "files" to files,
            "unreadable" to unreadable,
            "tooLarge" to tooLarge,
            "left" to maxOf(0, uris.size - MAX_FILES),
        )
    }

    /**
     * Returns whether another app's file is behind [uri]. An app could otherwise send the address of a
     * file that only Cashcaval can read, and have Cashcaval open it.
     */
    private fun mayRead(context: Context, uri: Uri): Boolean {
        if (uri.scheme != "content") return false
        // An address can carry a user ID in front of the authority, as in "10@com.example.files".
        val authority = uri.authority?.substringAfterLast('@') ?: return false
        if (authority == context.packageName || authority.startsWith(context.packageName + ".")) return false
        return context.packageManager.resolveContentProvider(authority, 0)?.packageName != context.packageName
    }

    private fun copyFile(context: Context, uri: Uri, target: File) {
        val input = context.contentResolver.openInputStream(uri) ?: throw IOException()
        input.use { source ->
            target.outputStream().use { sink ->
                val buffer = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val read = source.read(buffer)
                    if (read < 0) break
                    total += read
                    if (total > MAX_BYTES) throw TooLarge()
                    sink.write(buffer, 0, read)
                }
            }
        }
    }

    private fun nameOf(context: Context, uri: Uri): String? = try {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst() && !it.isNull(0)) it.getString(0) else null
        }
    } catch (e: Exception) {
        null
    }

    /** Deletes the copies that an earlier run of the app left behind, once per process. */
    private fun deleteLeftovers(context: Context) {
        if (cleaned) return
        cleaned = true
        worker.execute { File(context.cacheDir, FOLDER).deleteRecursively() }
    }
}
