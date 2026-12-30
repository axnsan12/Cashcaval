package me.cvjd.cashcaval

import android.Manifest
import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.storage.StorageManager
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.io.OutputStream
import kotlin.concurrent.thread

/**
 * Saves files for the user in Downloads, or in a folder that they picked with Android's own picker.
 *
 * An app can't write by path to most folders on Android 10 and later, such as an SD card or a cloud folder. So Downloads
 * is written through the media store, which finds the folder of the phone's current user, and a picked folder through
 * the grant that the picker gives for it.
 *
 * `canWriteToDownloads` answers whether Downloads can be written without a permission from the user. `describe` takes the
 * `folder` that the picker returned and answers its `name` for the user and whether it is `writable`. `write` copies the
 * file at `path` into `folder`, or into Downloads without one, as `fileName`. It answers the name that the new file got:
 * Android numbers it when the folder already has a file of that name.
 */
class UserFolders(private val context: Context, messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "me.cvjd.cashcaval/user_folders"
        private const val EXTERNAL_STORAGE = "com.android.externalstorage.documents"

        /**
         * Returns the name of a folder on the phone's own storage or on an SD card from the ID that Android gives it, such
         * as `primary:Documents/Bank` or `1234-5678:Backups`. `volumeName` names a storage by its ID.
         */
        fun nameOnStorage(documentId: String, volumeName: (String) -> String?): String {
            val volume = documentId.substringBefore(':')
            val path = documentId.substringAfter(':', "").trim('/')
            val root = when (volume) {
                "primary" -> if (path.isEmpty()) volumeName(volume) ?: "/" else ""
                "home" -> "Documents"
                else -> volumeName(volume) ?: volume
            }
            return listOf(root, path).filter { it.isNotEmpty() }.joinToString("/")
        }
    }

    private val channel = MethodChannel(messenger, CHANNEL)
    private val resolver: ContentResolver get() = context.contentResolver
    private val main = Handler(Looper.getMainLooper())

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "canWriteToDownloads" -> result.success(canWriteToDownloads())
                "describe" -> answer(result) { describe(Uri.parse(call.argument<String>("folder")!!)) }
                "write" -> answer(result) {
                    val source = File(call.argument<String>("path")!!)
                    val name = call.argument<String>("fileName")!!
                    val folder = call.argument<String>("folder")
                    if (folder == null) writeToDownloads(source, name) else writeTo(Uri.parse(folder), source, name)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun detach() {
        channel.setMethodCallHandler(null)
    }

    // Works off the main thread, because a cloud folder can take a while to answer.
    private fun answer(result: MethodChannel.Result, work: () -> Any?) {
        thread {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: Exception) {
                // The message can hold the name of a folder or a file, which must not reach the log.
                main.post { result.error("folder", e.javaClass.simpleName, null) }
            }
        }
    }

    private fun canWriteToDownloads(): Boolean {
        if (Environment.getExternalStorageState() != Environment.MEDIA_MOUNTED) return false
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q ||
            context.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
    }

    private fun describe(tree: Uri): Map<String, Any> {
        val folder = folderOf(tree)
        val id = DocumentsContract.getDocumentId(folder)
        var name: String? = null
        var writable = false
        resolver.query(folder, arrayOf(Document.COLUMN_DISPLAY_NAME, Document.COLUMN_FLAGS), null, null, null)?.use {
            if (it.moveToFirst()) {
                name = it.getString(0)
                writable = it.getInt(1) and Document.FLAG_DIR_SUPPORTS_CREATE != 0
            }
        }
        if (tree.authority == EXTERNAL_STORAGE) name = nameOnStorage(id, ::volumeName)
        return mapOf("name" to (name ?: id), "writable" to writable)
    }

    private fun volumeName(id: String): String? {
        val volumes = context.getSystemService(StorageManager::class.java).storageVolumes
        val volume = volumes.firstOrNull { if (id == "primary") it.isPrimary else it.uuid.equals(id, ignoreCase = true) }
        return volume?.getDescription(context)
    }

    private fun writeToDownloads(source: File, name: String): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) return writeToMediaStore(source, name)
        @Suppress("DEPRECATION")
        val downloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        downloads.mkdirs()
        source.copyTo(File(downloads, name), overwrite = true)
        return name
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun writeToMediaStore(source: File, name: String): String {
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, mimeTypeOf(name))
            put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
            // Other apps see the file once it is complete.
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val downloads = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val file = resolver.insert(downloads, values) ?: throw IOException("Downloads took no new file")
        try {
            copy(source, resolver.openOutputStream(file, "w"))
            resolver.update(file, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
        } catch (e: Exception) {
            runCatching { resolver.delete(file, null, null) }
            throw e
        }
        return nameOf(file) ?: name
    }

    private fun writeTo(tree: Uri, source: File, name: String): String {
        val file = DocumentsContract.createDocument(resolver, folderOf(tree), mimeTypeOf(name), name)
            ?: throw IOException("The folder took no new file")
        try {
            copy(source, resolver.openOutputStream(file, "w"))
        } catch (e: Exception) {
            runCatching { DocumentsContract.deleteDocument(resolver, file) }
            throw e
        }
        return nameOf(file) ?: name
    }

    private fun folderOf(tree: Uri): Uri =
        DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))

    private fun copy(source: File, target: OutputStream?) {
        (target ?: throw IOException("The new file could not be opened")).use { output ->
            source.inputStream().use { it.copyTo(output) }
        }
    }

    // Android adds an extension to a file whose name doesn't fit its type.
    private fun mimeTypeOf(name: String): String =
        MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase())
            ?: "application/octet-stream"

    // The media store and the folders of the picker name this column the same.
    private fun nameOf(file: Uri): String? = runCatching {
        resolver.query(file, arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    }.getOrNull()
}
