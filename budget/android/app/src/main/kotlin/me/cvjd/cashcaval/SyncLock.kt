package me.cvjd.cashcaval

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Lets one Flutter engine at a time sync: the one of the UI, or that of a background job
 * (docs/features/storage.md §5.7). Both work on the same database and with the same temporary files, and the
 * isolates of their Dart code share nothing that could keep them apart.
 *
 * Methods: `acquire` returns once this engine holds the lock, `tryAcquire` returns at once whether it does, and
 * `release` gives it back. An engine that ends gives it back, too. Everything here runs on the main thread.
 */
class SyncLock(messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "me.cvjd.cashcaval/sync_lock"
        private var holder: SyncLock? = null
        private val waiting = ArrayDeque<Pair<SyncLock, MethodChannel.Result>>()

        private fun giveToNext() {
            val (next, result) = waiting.removeFirstOrNull() ?: run {
                holder = null
                return
            }
            holder = next
            result.success(null)
        }
    }

    private val channel = MethodChannel(messenger, CHANNEL)

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "acquire" -> if (holder == null) {
                    holder = this
                    result.success(null)
                } else {
                    waiting.addLast(this to result)
                }
                "tryAcquire" -> {
                    val free = holder == null
                    if (free) holder = this
                    result.success(free)
                }
                "release" -> {
                    if (holder === this) giveToNext()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun detach() {
        channel.setMethodCallHandler(null)
        waiting.removeAll { it.first === this }
        if (holder === this) giveToNext()
    }
}
