package me.cvjd.cashcaval

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.HardwareRenderer
import android.graphics.Rect
import android.graphics.RenderNode
import android.os.Build
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.PixelCopy
import android.view.ScrollCaptureCallback
import android.view.ScrollCaptureSession
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.function.Consumer

/**
 * Lets Android's scrolling screenshot ("Capture more", Android 12 and later) scroll Cashcaval's
 * lists. Flutter draws the whole UI into one surface, so the system finds no scrolling view of its
 * own. This callback on the FlutterView stands in for one and asks Dart (`scrollCapture.dart`) for
 * the frontmost list.
 *
 * `search` gets the list's bounds in the view. `start` makes Dart remember the scroll offset.
 * Each image request asks Dart to scroll a band of content into view. Dart answers with the part it
 * could show and the view row it starts at. This class copies those rows from Flutter's surface and
 * draws them into the session's surface. `end` scrolls back.
 *
 * Android asks for most bands twice. When Dart reports that nothing moved and the band is the same,
 * the copy of the last band is drawn again, which saves a copy of the screen.
 */
@RequiresApi(Build.VERSION_CODES.S)
class ScrollCapture(
    private val activity: Activity,
    private val flutterView: View,
    messenger: BinaryMessenger,
) : ScrollCaptureCallback {
    companion object {
        const val CHANNEL = "me.cvjd.cashcaval/scrollCapture"
        private const val TAG = "ScrollCapture"
    }

    private val channel = MethodChannel(messenger, CHANNEL)
    private val handler = Handler(Looper.getMainLooper())
    private var renderer: HardwareRenderer? = null
    private val content = RenderNode("scrollCapture")
    private var lastSource: Rect? = null
    private var lastCopy: Bitmap? = null

    init {
        flutterView.setScrollCaptureCallback(this)
    }

    fun detach() {
        flutterView.setScrollCaptureCallback(null)
        releaseRenderer()
    }

    override fun onScrollCaptureSearch(signal: CancellationSignal, onReady: Consumer<Rect>) {
        call("search", null) { result ->
            val bounds = (result as? List<*>)?.mapNotNull { (it as? Number)?.toInt() }
            onReady.accept(
                if (bounds != null && bounds.size == 4) {
                    Rect(bounds[0], bounds[1], bounds[2], bounds[3])
                } else {
                    Rect()
                }
            )
        }
    }

    override fun onScrollCaptureStart(
        session: ScrollCaptureSession,
        signal: CancellationSignal,
        onReady: Runnable,
    ) {
        releaseRenderer()
        renderer = HardwareRenderer().apply {
            setSurface(session.surface)
            setContentRoot(content)
        }
        call("start", null) { onReady.run() }
    }

    override fun onScrollCaptureImageRequest(
        session: ScrollCaptureSession,
        signal: CancellationSignal,
        captureArea: Rect,
        onComplete: Consumer<Rect>,
    ) {
        call("capture", listOf(captureArea.top, captureArea.bottom)) { result ->
            if (signal.isCanceled) return@call
            val band = result as? Map<*, *>
            val top = (band?.get("top") as? Number)?.toInt()
            val bottom = (band?.get("bottom") as? Number)?.toInt()
            val sourceTop = (band?.get("sourceTop") as? Number)?.toInt()
            val moved = (band?.get("moved") as? Number)?.toInt() != 0
            if (top == null || bottom == null || sourceTop == null || bottom <= top) {
                onComplete.accept(Rect())
                return@call
            }
            val bounds = session.scrollBounds
            val source = Rect(
                bounds.left + captureArea.left,
                sourceTop,
                bounds.left + captureArea.right,
                sourceTop + bottom - top,
            )
            val captured = Rect(captureArea.left, top, captureArea.right, bottom)
            val last = lastCopy
            if (!moved && source == lastSource && last != null) {
                onComplete.accept(if (draw(last)) captured else Rect())
                return@call
            }
            copy(source) { bitmap ->
                if (bitmap == null || signal.isCanceled || !draw(bitmap)) {
                    bitmap?.recycle()
                    onComplete.accept(Rect())
                } else {
                    keep(source, bitmap)
                    onComplete.accept(captured)
                }
            }
        }
    }

    /** Keeps [bitmap], the copy of [source], for a band that Android asks for again. */
    private fun keep(source: Rect, bitmap: Bitmap) {
        lastCopy?.takeIf { it !== bitmap }?.recycle()
        lastCopy = bitmap
        lastSource = source
    }

    override fun onScrollCaptureEnd(onReady: Runnable) {
        call("end", null) {
            releaseRenderer()
            onReady.run()
        }
    }

    /** Calls Dart and passes its answer to [done], or null when the call fails. */
    private fun call(method: String, arguments: Any?, done: (Any?) -> Unit) {
        channel.invokeMethod(method, arguments, object : MethodChannel.Result {
            override fun success(result: Any?) = done(result)

            override fun error(code: String, message: String?, details: Any?) {
                Log.w(TAG, "$method failed: $code $message")
                done(null)
            }

            override fun notImplemented() = done(null)
        })
    }

    /**
     * Copies [source], in the FlutterView's pixels, from what Flutter last drew. A FlutterSurfaceView
     * has a surface of its own that a copy of the window leaves out, so the copy reads that surface
     * directly. The other render modes draw into the window.
     */
    private fun copy(source: Rect, done: (Bitmap?) -> Unit) {
        val bitmap = Bitmap.createBitmap(source.width(), source.height(), Bitmap.Config.ARGB_8888)
        val listener = PixelCopy.OnPixelCopyFinishedListener { status ->
            if (status == PixelCopy.SUCCESS) {
                done(bitmap)
            } else {
                Log.w(TAG, "Copying the screen failed: $status")
                bitmap.recycle()
                done(null)
            }
        }
        try {
            val surfaceView = findSurfaceView(flutterView)
            if (surfaceView != null && surfaceView.holder.surface.isValid) {
                val rect = Rect(source).apply { offset(-surfaceView.left, -surfaceView.top) }
                PixelCopy.request(surfaceView, rect, bitmap, listener, handler)
            } else {
                val location = IntArray(2)
                flutterView.getLocationInWindow(location)
                val rect = Rect(source).apply { offset(location[0], location[1]) }
                PixelCopy.request(activity.window, rect, bitmap, listener, handler)
            }
        } catch (e: IllegalArgumentException) {
            Log.w(TAG, "Copying the screen failed", e)
            bitmap.recycle()
            done(null)
        }
    }

    /** Draws [bitmap] at the top left of the session's surface and waits until it is there. */
    private fun draw(bitmap: Bitmap): Boolean {
        val renderer = renderer ?: return false
        content.setPosition(0, 0, bitmap.width, bitmap.height)
        val canvas = content.beginRecording()
        try {
            canvas.drawBitmap(bitmap, 0f, 0f, null)
        } finally {
            content.endRecording()
        }
        val status = renderer.createRenderRequest().setWaitForPresent(true).syncAndDraw()
        return status == HardwareRenderer.SYNC_OK || status == HardwareRenderer.SYNC_REDRAW_REQUESTED
    }

    private fun releaseRenderer() {
        renderer?.destroy()
        renderer = null
        lastCopy?.recycle()
        lastCopy = null
        lastSource = null
    }

    private fun findSurfaceView(view: View): SurfaceView? {
        if (view is SurfaceView) return view
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                findSurfaceView(view.getChildAt(index))?.let { return it }
            }
        }
        return null
    }
}
