package me.cvjd.cashcaval

import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Binder
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.os.RemoteException
import android.os.SystemClock
import android.util.Log
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicLong

/**
 * The line of one scan from the accessibility service to the app's process, where Dart reads the screens.
 *
 * The screens go out one after another on a thread of their own, and each call returns once the app's process has the
 * part, so they arrive whole and in order. While the line is open, it holds on to the app's process, which Android
 * would otherwise clear or freeze behind the bank's app. When that process ends all the same, or a screen can't be
 * delivered, the scan is lost with it, and the line says so.
 */
class ScanLink(private val receiver: IScanReceiver) {
    private val main = Handler(Looper.getMainLooper())
    private val thread = HandlerThread("cashcaval-scan-link")
    private val waitingChars = AtomicLong()
    private var context: Context? = null
    private var sender: Handler? = null
    private var onLost: (() -> Unit)? = null
    private val death = IBinder.DeathRecipient { lost("The app's process has ended") }

    private val hold = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName, service: IBinder) {}
        override fun onServiceDisconnected(name: ComponentName) {}
    }

    /** Opens the line, or returns false when the app's process has ended already. [onLost] runs on the main thread. */
    fun open(context: Context, onLost: () -> Unit): Boolean {
        try {
            receiver.asBinder().linkToDeath(death, 0)
        } catch (e: RemoteException) {
            return false
        }
        // The service can end before the line does, and Android would take the binding away with it.
        val app = context.applicationContext
        this.context = app
        this.onLost = onLost
        app.bindService(Intent(app, ScanHoldService::class.java), hold, Context.BIND_AUTO_CREATE)
        thread.start()
        sender = Handler(thread.looper)
        return true
    }

    /** Sends a screen as JSON. */
    fun send(json: String) {
        if (waitingChars.addAndGet(json.length.toLong()) > MAX_WAITING_CHARS) {
            return lost("The app's process takes the screens too slowly")
        }
        sender?.post {
            try {
                val bytes = json.toByteArray()
                for (start in bytes.indices step PART_BYTES) {
                    val end = minOf(start + PART_BYTES, bytes.size)
                    sendPart(bytes.copyOfRange(start, end), last = end == bytes.size)
                }
            } catch (e: Exception) {
                lost("A screen can't be delivered: $e")
            }
            waitingChars.addAndGet(-json.length.toLong())
        }
    }

    /** Sends one part. All calls under way to a process share one buffer, so a full one gets some time to empty. */
    private fun sendPart(part: ByteArray, last: Boolean) {
        var tries = 0
        while (true) {
            try {
                return receiver.screen(part, last)
            } catch (e: RemoteException) {
                if (++tries == MAX_TRIES || !receiver.asBinder().isBinderAlive) throw e
                Thread.sleep(RETRY_MILLIS)
            }
        }
    }

    /** Says that the user is done, after the screens under way, and runs [then] on the main thread. */
    fun done(then: () -> Unit) {
        sender?.post {
            try {
                receiver.done()
            } catch (e: Exception) {
                Log.w(TAG, "The end of the scan can't be delivered", e)
            }
            main.post(then)
        }
    }

    fun close() {
        val context = context ?: return
        this.context = null
        onLost = null
        context.unbindService(hold)
        try {
            receiver.asBinder().unlinkToDeath(death, 0)
        } catch (e: NoSuchElementException) {
            // The process has ended.
        }
        thread.quitSafely()
    }

    private fun lost(reason: String) {
        main.post {
            val action = onLost ?: return@post
            onLost = null
            Log.w(TAG, reason)
            action()
        }
    }

    private companion object {
        const val TAG = "CashcavalScan"
        const val PART_BYTES = 64 * 1024
        const val MAX_WAITING_CHARS = 6_000_000L
        const val MAX_TRIES = 20
        const val RETRY_MILLIS = 50L
    }
}

/**
 * Lets the app's process start a scan in the process of the accessibility service, which only Android itself can bind.
 * The calls arrive on other threads, and the scan runs on the main one.
 */
class ScanControlService : Service() {
    private val main = Handler(Looper.getMainLooper())

    private val control = object : IScanControl.Stub() {
        override fun start(
            packageName: String,
            reading: String,
            rows: String,
            done: String,
            receiver: IScanReceiver,
        ): IScan? {
            val link = ScanLink(receiver)
            val scan = object : IScan.Stub() {
                override fun setRows(count: Int) {
                    main.post { CashcavalScanService.instance?.setRows(link, count) }
                }

                override fun stop() {
                    main.post { CashcavalScanService.instance?.stopScan(link) }
                }
            }
            val labels = CashcavalScanService.OverlayLabels(reading, rows, done)
            val started = CompletableFuture<Boolean>()
            val giveUpAt = SystemClock.uptimeMillis() + CONNECT_MILLIS
            main.post(object : Runnable {
                override fun run() {
                    val service = CashcavalScanService.instance
                    if (service == null && SystemClock.uptimeMillis() < giveUpAt &&
                        CashcavalScanService.isEnabled(this@ScanControlService)
                    ) {
                        // This process has just started, and Android connects the accessibility service in a moment.
                        main.postDelayed(this, 100)
                        return
                    }
                    val runs = try {
                        service?.startScan(packageName, labels, link) ?: false
                    } catch (e: RuntimeException) {
                        Log.w(TAG, "The scan can't start", e)
                        service?.stopScan(link)
                        false
                    }
                    started.complete(runs)
                }
            })
            return try {
                scan.takeIf { started.get(START_SECONDS, TimeUnit.SECONDS) }
            } catch (e: TimeoutException) {
                // The main thread takes this after the start, so the late scan ends at once.
                scan.stop()
                null
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder = control

    private companion object {
        const val TAG = "CashcavalScan"
        const val CONNECT_MILLIS = 3000L
        const val START_SECONDS = 4L
    }
}

/** Runs in the app's process. A [ScanLink] binds it, so that Android keeps that process while the scan goes on. */
class ScanHoldService : Service() {
    override fun onBind(intent: Intent?): IBinder = Binder()
}
