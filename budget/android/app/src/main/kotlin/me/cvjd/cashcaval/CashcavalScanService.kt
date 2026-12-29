package me.cvjd.cashcaval

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.LinearLayout
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.abs

/**
 * The scan of a bank's app (docs/features/external-accounts.md §5.4, §11.5).
 *
 * The service reads one app's accessibility tree, the same text a screen reader gets, and only
 * while the user runs a scan from Cashcaval. Outside a scan its package filter names a package
 * that does not exist and it listens to no event types, so Android delivers nothing to it. It takes
 * no screenshots. Cashcaval is not an accessibility tool, so the service config declares
 * `isAccessibilityTool="false"`.
 *
 * While a scan runs, a content or scroll event schedules one capture after a short quiet period, or a little
 * later when the events go on. The capture serialises the tree to JSON on a thread of its own and hands it to the
 * scan's [ScanLink], which delivers it to Dart (`classifier.dart`) in the app's process. This service runs in a small
 * process of its own, because Android keeps it for as long as the user leaves the service on. Cashcaval's own overlay
 * shows the number of rows, a "Done" button and a ring, which fills until the screen is read and starts over with each
 * event.
 *
 * Reading the tree takes many calls to the app, which can scroll its list in between and give the view of
 * one row to another. One reading of such a row holds the texts of two payments. The service therefore reads
 * every row of a list twice, and marks a row as "unsteady" when it no longer is the same one. In a list that
 * gives no index, it notes where a row with the same texts moved to, and Dart decides.
 */
class CashcavalScanService : AccessibilityService() {
    companion object {
        /** A package that no app has: the filter outside a scan. */
        private const val IDLE_PACKAGE = "me.cvjd.cashcaval.scan.idle"
        private const val QUIET_MILLIS = 220L

        /** The longest that a reading waits for a list that keeps moving. */
        private const val LONGEST_MILLIS = 400L
        private const val FIRST_MILLIS = 800L
        private const val MAX_NODES = 2500
        private const val MAX_DEPTH = 45

        /** How many readings in a row may be given up because the list moved on too fast. */
        private const val MAX_GIVEN_UP = 3

        /** The service while Android has it connected. Only its own process has one, and only the main thread uses it. */
        var instance: CashcavalScanService? = null
            private set

        /** Whether the user has turned the service on in Android's accessibility settings. */
        fun isEnabled(context: Context): Boolean {
            val enabled = Settings.Secure.getString(
                context.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
            ) ?: return false
            val name = "${context.packageName}/${CashcavalScanService::class.java.name}"
            val shortName = "${context.packageName}/.${CashcavalScanService::class.java.simpleName}"
            return enabled.split(':').any { it.equals(name, true) || it.equals(shortName, true) }
        }
    }

    private val handler = Handler(Looper.getMainLooper())
    private var reader: Reader? = null
    private var link: ScanLink? = null
    private var overlay: View? = null
    private var overlayText: TextView? = null
    private var overlayRing: ReadingRing? = null
    private var labels = OverlayLabels("reading", "rows", "Done")

    data class OverlayLabels(val reading: String, val rows: String, val done: String)

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        applyFilter(null)
    }

    override fun onUnbind(intent: Intent?): Boolean {
        stopScan()
        instance = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        stopScan()
        instance = null
        super.onDestroy()
    }

    override fun onInterrupt() {}

    /**
     * Starts reading [packageName]'s window, sends the screens over [link] and shows the overlay. Returns false when
     * the app's process has ended meanwhile.
     */
    fun startScan(packageName: String, labels: OverlayLabels, link: ScanLink): Boolean {
        stopScan()
        if (!link.open(this) { stopScan(link) }) return false
        this.link = link
        this.labels = labels
        applyFilter(packageName)
        showOverlay()
        // The app's current screen counts even before its next event.
        reader = Reader(packageName).also { it.readSoon(FIRST_MILLIS) }
        return true
    }

    /** Ends the scan of [link], unless it has ended already. */
    fun stopScan(link: ScanLink) {
        if (this.link === link) stopScan()
    }

    private fun stopScan() {
        stopReading()?.close()
    }

    /** Stops reading: the filter goes back to a package that does not exist. Returns the link, which stays open. */
    private fun stopReading(): ScanLink? {
        reader?.stop()
        reader = null
        applyFilter(null)
        hideOverlay()
        return link.also { link = null }
    }

    fun setRows(link: ScanLink, count: Int) {
        if (this.link === link) overlayText?.text = overlayLabel(count)
    }

    private fun overlayLabel(count: Int) = "Cashcaval · ${labels.reading} · $count ${labels.rows}"

    private fun applyFilter(packageName: String?) {
        val info = serviceInfo ?: return
        info.packageNames = arrayOf(packageName ?: IDLE_PACKAGE)
        info.eventTypes = if (packageName == null) {
            0
        } else {
            AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED or
                AccessibilityEvent.TYPE_VIEW_SCROLLED or
                AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED
        }
        info.flags = info.flags or
            AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS or
            AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS
        serviceInfo = info
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        val reader = reader ?: return
        if (event == null || event.packageName?.toString() != reader.target) return
        when (event.eventType) {
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> reader.lastActivity = event.className?.toString()
            AccessibilityEvent.TYPE_VIEW_SCROLLED -> reader.lastScroll = JSONObject().apply {
                put("scrollX", event.scrollX)
                put("scrollY", event.scrollY)
                put("maxScrollX", event.maxScrollX)
                put("maxScrollY", event.maxScrollY)
                put("fromIndex", event.fromIndex)
                put("toIndex", event.toIndex)
                put("itemCount", event.itemCount)
            }
        }
        reader.readSoon(QUIET_MILLIS)
    }

    /**
     * Reads the screens of [target] during one scan. The readings run on a thread of their own, so that the
     * overlay keeps moving and an event counts as soon as it arrives. Everything else is called on the main thread.
     */
    private inner class Reader(val target: String) {
        private val thread = HandlerThread("cashcaval-scan").apply { start() }
        private val background = Handler(thread.looper)
        private val read = Runnable { read() }

        @Volatile
        var lastActivity: String? = null

        @Volatile
        var lastScroll: JSONObject? = null

        /** How many times a reading was asked for. One that ends with the same number has read the latest screen. */
        @Volatile
        private var asked = 0

        /** The number that the latest finished reading started with. */
        private var answered = 0

        /** How long a reading takes, for the ring. */
        private var readMillis = 400L

        /** When the screen was first asked for since the latest reading began. 0 when it wasn't. */
        @Volatile
        private var waitingSince = 0L

        // Only the reading thread uses these.
        private var givenUp = 0
        private var sequence = 0
        private var lastFingerprint = 0

        /** What the rows say that were the same at both readings, for the next screens that show them. */
        private val steadyRows = HashSet<String>()

        /**
         * Reads the screen once nothing has asked for it anew for [wait] milliseconds. A list that keeps moving is
         * read all the same, because the rows of one that moves slowly stay readable.
         */
        fun readSoon(wait: Long) {
            asked++
            val now = SystemClock.uptimeMillis()
            if (waitingSince == 0L) waitingSince = now
            background.removeCallbacks(read)
            background.postAtTime(read, minOf(now + wait, maxOf(now, waitingSince + LONGEST_MILLIS)))
            overlayRing?.fill(wait + readMillis)
        }

        /** Runs [then] on the main thread once the screen as it is now has been read. */
        fun finish(then: () -> Unit) {
            background.removeCallbacks(read)
            if (answered == asked) return then()
            background.post {
                // No other reading follows, so this one goes on to the end.
                givenUp = MAX_GIVEN_UP
                read()
                handler.post(then)
            }
        }

        fun stop() {
            background.removeCallbacks(read)
            thread.quitSafely()
        }

        private fun read() {
            waitingSince = 0
            val number = asked
            val start = SystemClock.uptimeMillis()
            val snapshot = try {
                snapshot().also { givenUp = 0 }
            } catch (_: MovedOnException) {
                givenUp++
                handler.post { if (reader === this && number == asked) readSoon(QUIET_MILLIS) }
                return
            }
            val millis = SystemClock.uptimeMillis() - start
            handler.post {
                // The scan can be over by now, and another one can be running.
                if (reader !== this) return@post
                snapshot?.let { link?.send(it) }
                answered = number
                readMillis = (readMillis + millis) / 2
                if (number == asked) overlayRing?.complete()
            }
        }

        /** Returns the screen as JSON, or null when it isn't the app's or was the same at the last reading. */
        private fun snapshot(): String? {
            val root = rootInActiveWindow ?: return null
            try {
                if (root.packageName?.toString() != target) return null
                val count = Count(steadyRows, patient = givenUp >= MAX_GIVEN_UP)
                val tree = serialise(root, 0, count)
                val fingerprint = tree.toString().hashCode()
                if (fingerprint == lastFingerprint) return null
                lastFingerprint = fingerprint
                sequence++
                return JSONObject().apply {
                    put("seq", sequence)
                    put("timeMs", System.currentTimeMillis())
                    put("package", target)
                    lastActivity?.let { put("activity", it) }
                    lastScroll?.let { put("scroll", it) }
                    put("truncated", count.nodes >= MAX_NODES)
                    put("root", tree)
                }.toString()
            } finally {
                @Suppress("DEPRECATION")
                root.recycle()
            }
        }
    }

    /** The list went on to other rows while it was read. */
    private class MovedOnException : Exception()

    /**
     * What a reading has come across so far. One that isn't [patient] ends when the list moves on faster than it
     * can be read, so that the next one starts sooner.
     */
    private class Count(val steadyRows: MutableSet<String> = HashSet(), val patient: Boolean = true) {
        var nodes = 0
        var lists = 0
        var lost = 0
    }

    /** Reads [node] and what is below it. With [again], asks the app anew for [node] and for every text. */
    private fun serialise(
        node: AccessibilityNodeInfo,
        depth: Int,
        count: Count,
        again: Boolean = false,
    ): JSONObject {
        // Android keeps the nodes of the first reading, and only refresh() asks the app again. Each one is a call
        // of its own, so the layouts between a row and its texts are left out.
        val hasText = node.text != null || node.contentDescription != null
        if (again && (count.nodes == 0 || hasText) && !node.refresh()) return JSONObject()
        count.nodes++
        val json = JSONObject()
        node.className?.let { json.put("cls", it.toString()) }
        node.text?.let { json.put("text", it.toString()) }
        node.contentDescription?.let { json.put("desc", it.toString()) }
        node.viewIdResourceName?.let { json.put("id", it) }
        putPlace(node, json)
        if (node.isScrollable) json.put("scrollable", true)
        if (node.isClickable) json.put("clickable", true)
        if (!node.isVisibleToUser) json.put("visible", false)
        node.collectionInfo?.let { json.put("collectionRows", it.rowCount) }
        if (depth < MAX_DEPTH) {
            val isList = !again && node.isScrollable && node.childCount > 1
            val startsAtTop = isList && isAtTop(node)
            if (isList) count.lists++
            val children = JSONArray()
            var above: Row? = null
            for (index in 0 until node.childCount) {
                if (count.nodes >= MAX_NODES) break
                val child = node.getChild(index) ?: continue
                val lists = count.lists
                val row = Row(child, serialise(child, depth + 1, count, again), depth + 1)
                children.put(row.read)
                above?.let { readAgain(it, count) }
                // The rows of a list inside this one are read twice on their own.
                above = if (isList && count.lists == lists) row else null
            }
            above?.let { readAgain(it, count) }
            // The list can scroll on while its rows are read, so it has to be at the top after them too.
            if (startsAtTop && node.refresh() && isAtTop(node)) json.put("atTop", true)
            if (children.length() > 0) json.put("children", children)
        }
        return json
    }

    /**
     * Whether the list [node] shows its first row: it scrolls forward, but not back. A list that offers neither
     * may not say what it can do, so it doesn't count.
     */
    private fun isAtTop(node: AccessibilityNodeInfo): Boolean {
        val actions = node.actionList
        return AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD in actions &&
            AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD !in actions
    }

    /** A row of a list and its first reading. */
    private class Row(val node: AccessibilityNodeInfo, val read: JSONObject, val depth: Int)

    /**
     * Reads [row] a second time and marks it when its view has changed since the first. This runs once the row
     * below has been read, so two rows without the mark were in the list at the same time.
     *
     * A row keeps its texts and its index in the list while it scrolls. Where the list gives no index, the view
     * can have gone to another payment with the same texts, which only its place on the screen can tell. The
     * second place then goes along as "movedTo", the top and the bottom.
     *
     * A row that says the same as one that passed this before is no mix of two payments. When it slid, the list is
     * scrolling, and its new place is all that is read again: one call to the app instead of one for each text. A row
     * that stands still can have got another payment in its place, so it is read in full.
     */
    private fun readAgain(row: Row, count: Count) {
        val first = identity(row.read)
        val before = row.read.getJSONArray("bounds")
        val slid = if (first in count.steadyRows) {
            placeOf(row.node)?.takeIf { it.getJSONArray("bounds").toString() != before.toString() }
        } else {
            null
        }
        val now = slid ?: serialise(row.node, row.depth, Count(), again = true)
        val after = now.optJSONArray("bounds")
        var lost = false
        if (after == null || now.opt("index") != row.read.opt("index") || (slid == null && identity(now) != first)) {
            row.read.put("unsteady", true)
            lost = true
        } else if (!now.has("index") && after.toString() != before.toString()) {
            row.read.put("movedTo", JSONArray(listOf(after.getInt(1), after.getInt(3))))
            lost = abs(after.getInt(1) - before.getInt(1)) > before.getInt(3) - before.getInt(1)
        }
        if (!lost) count.steadyRows.add(first)
        if (lost && ++count.lost >= 2 && !count.patient) throw MovedOnException()
    }

    /** Asks the app where the row [node] is now: its edges and its index in the list. Null when it is gone. */
    private fun placeOf(node: AccessibilityNodeInfo): JSONObject? =
        if (node.refresh()) JSONObject().also { putPlace(node, it) } else null

    private fun putPlace(node: AccessibilityNodeInfo, json: JSONObject) {
        val bounds = Rect()
        node.getBoundsInScreen(bounds)
        json.put("bounds", JSONArray(listOf(bounds.left, bounds.top, bounds.right, bounds.bottom)))
        node.collectionItemInfo?.let { json.put("index", it.rowIndex) }
    }

    /** Returns what tells [row] from the other rows: its texts and its index in the list. */
    private fun identity(row: JSONObject): String {
        val out = StringBuilder(row.optString("index"))
        fun add(node: JSONObject) {
            out.append('|').append(node.optString("text")).append('|').append(node.optString("desc"))
            val children = node.optJSONArray("children") ?: return
            for (index in 0 until children.length()) add(children.getJSONObject(index))
        }
        add(row)
        return out.toString()
    }

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            resources.displayMetrics,
        ).toInt()

    private fun showOverlay() {
        hideOverlay()
        val windows = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val label = TextView(this).apply {
            text = overlayLabel(0)
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setPadding(dp(10), dp(8), dp(10), dp(8))
        }
        val done = TextView(this).apply {
            text = labels.done
            isSingleLine = true
            setTextColor(Color.BLACK)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setPadding(dp(14), dp(6), dp(14), dp(6))
            background = GradientDrawable().apply {
                setColor(Color.WHITE)
                cornerRadius = dp(16).toFloat()
            }
            setOnClickListener { finish() }
        }
        val pill = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(4), dp(4), dp(8), dp(4))
            background = GradientDrawable().apply {
                setColor(Color.argb(235, 28, 28, 30))
                cornerRadius = dp(24).toFloat()
            }
            overlayRing = ReadingRing(context).also {
                addView(it, LinearLayout.LayoutParams(dp(18), dp(18)).apply { marginStart = dp(10) })
            }
            // In large text the bar is too narrow for both. The button keeps its width, and the label wraps.
            addView(label, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            addView(done)
        }
        // TYPE_ACCESSIBILITY_OVERLAY needs no overlay permission, and only an accessibility service
        // can add one.
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            y = dp(56)
        }
        windows.addView(pill, params)
        overlay = pill
        overlayText = label
    }

    private fun hideOverlay() {
        val view = overlay ?: return
        try {
            (getSystemService(Context.WINDOW_SERVICE) as WindowManager).removeView(view)
        } catch (_: IllegalArgumentException) {
        }
        overlay = null
        overlayText = null
        overlayRing = null
    }

    /** "Done": takes the last snapshot, stops reading and brings Cashcaval back to the front. */
    private fun finish() {
        reader?.finish {
            val link = stopReading() ?: return@finish
            link.done {
                link.close()
                startActivity(
                    Intent(this, MainActivity::class.java).addFlags(
                        Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
                    ),
                )
            }
        }
    }
}

/**
 * The ring in the scan's bar. It fills in the time that a reading usually takes, stops short of the end while
 * the reading takes longer, and turns into a disc with a check mark once the screen is read.
 */
private class ReadingRing(context: Context) : View(context) {
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val disc = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
    private var startedAt = 0L
    private var duration = 1L
    private var complete = false

    init {
        // The label next to it says that the scan is reading.
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    /** Starts over, to be full in about [millis]. */
    fun fill(millis: Long) {
        startedAt = SystemClock.uptimeMillis()
        duration = millis.coerceAtLeast(1)
        complete = false
        invalidate()
    }

    fun complete() {
        complete = true
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val size = minOf(width, height).toFloat()
        line.strokeWidth = size / 7
        val inset = line.strokeWidth / 2
        if (complete) {
            canvas.drawCircle(size / 2, size / 2, size / 2, disc)
            line.color = Color.BLACK
            canvas.drawLines(
                floatArrayOf(
                    size * 0.29f, size * 0.52f, size * 0.44f, size * 0.67f,
                    size * 0.44f, size * 0.67f, size * 0.72f, size * 0.36f,
                ),
                line,
            )
            return
        }
        line.color = Color.argb(80, 255, 255, 255)
        canvas.drawCircle(size / 2, size / 2, size / 2 - inset, line)
        if (startedAt == 0L) return
        val part = ((SystemClock.uptimeMillis() - startedAt).toFloat() / duration).coerceAtMost(MOST)
        line.color = Color.WHITE
        canvas.drawArc(inset, inset, size - inset, size - inset, -90f, 360 * part, false, line)
        if (part < MOST) postInvalidateOnAnimation()
    }

    private companion object {
        const val MOST = 0.92f
    }
}
