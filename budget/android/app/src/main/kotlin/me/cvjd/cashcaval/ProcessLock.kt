package me.cvjd.cashcaval

import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.channels.FileChannel
import java.nio.channels.FileLock
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit

/** Another thread or process kept a [ProcessLock] for longer than the caller waits. */
class LockTimeoutException(file: File) : IOException("${file.name} stays locked")

/**
 * A lock that Cashcaval's processes share: the app's own, and the one of the two services Android binds
 * (AndroidManifest.xml). The kernel keeps it for the process and takes it back when the process ends, however it
 * ends, so a crash never leaves it locked.
 *
 * A lock of this kind belongs to the whole process, and closing any handle on [file] releases it. The threads of one
 * process therefore take turns before they ask the kernel, nothing else may open [file], and a block must not lock
 * again. The wait has an end, because Android can freeze a process in the background while it holds the lock.
 */
class ProcessLock(private val file: File) {
    /** Runs [block] with the lock. Throws [LockTimeoutException] when it isn't free within [waitMillis]. */
    fun <T> withLock(waitMillis: Long, block: () -> T): T {
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(waitMillis)
        val turn = turns.getOrPut(file.absolutePath) { Semaphore(1, true) }
        if (!turn.tryAcquire(waitMillis, TimeUnit.MILLISECONDS)) throw LockTimeoutException(file)
        try {
            file.parentFile?.mkdirs()
            RandomAccessFile(file, "rw").use { handle ->
                val lock = lock(handle.channel, deadline)
                try {
                    return block()
                } finally {
                    lock.release()
                }
            }
        } finally {
            turn.release()
        }
    }

    private fun lock(channel: FileChannel, deadline: Long): FileLock {
        var pause = 1L
        while (true) {
            channel.tryLock()?.let { return it }
            if (System.nanoTime() >= deadline) throw LockTimeoutException(file)
            Thread.sleep(pause)
            pause = minOf(pause * 2, LONGEST_PAUSE_MILLIS)
        }
    }

    private companion object {
        const val LONGEST_PAUSE_MILLIS = 16L

        /** The turns of this process's threads, by the path of the lock file. */
        val turns = ConcurrentHashMap<String, Semaphore>()
    }
}

/**
 * Replaces [file] with [text] in one step. A reader finds the old text or the new one, never a part of it, also when
 * the process ends or the phone loses power on the way. The caller holds the lock of [file].
 */
internal fun replaceFile(file: File, text: String, move: (File, File) -> Boolean = File::renameTo) {
    val next = File("${file.path}.new")
    file.parentFile?.mkdirs()
    FileOutputStream(next).use {
        it.write(text.toByteArray())
        it.fd.sync()
    }
    if (!move(next, file)) throw IOException("${file.name} can't be replaced")
}

/**
 * Appends [line] to [file]. When a process ended in the middle of its line, the new one starts on a line of its own.
 * The caller holds the lock of [file].
 */
internal fun appendLine(file: File, line: String) {
    RandomAccessFile(file, "rw").use {
        val end = it.length()
        var text = line + "\n"
        if (end > 0) {
            it.seek(end - 1)
            if (it.read() != '\n'.code) text = "\n" + text
        }
        it.seek(end)
        it.write(text.toByteArray())
    }
}
