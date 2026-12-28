package me.cvjd.cashcaval

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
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

/**
 * The scan of a bank's app (docs/features/external-accounts.md §5.4, §11.5).
 *
 * The service reads one app's accessibility tree, the same text a screen reader gets, and only
 * while the user runs a scan from Cashcaval. Outside a scan its package filter names a package
 * that does not exist and it listens to no event types, so Android delivers nothing to it. It takes
 * no screenshots. Cashcaval is not an accessibility tool, so the service config declares
 * `isAccessibilityTool="false"`.
 *
 * While a scan runs, a content or scroll event schedules one capture after a short quiet period.
 * The capture serialises the tree to JSON and hands it to [CashcavalScanHub], which delivers it to
 * Dart (`classifier.dart`). Cashcaval's own overlay shows the number of rows and a "Done" button.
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
        private const val MAX_NODES = 2500
        private const val MAX_DEPTH = 45

        @Volatile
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
    private var scanPackage: String? = null
    private var sequence = 0
    private var lastFingerprint = 0
    private var lastActivity: String? = null
    private var lastScroll: JSONObject? = null
    private var overlay: View? = null
    private var overlayText: TextView? = null
    private var labels = OverlayLabels("reading", "rows", "Done")
    private val capture = Runnable { captureNow() }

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

    val scanning: Boolean get() = scanPackage != null

    /** Starts reading [packageName]'s window and shows the overlay. */
    fun startScan(packageName: String, labels: OverlayLabels) {
        this.labels = labels
        scanPackage = packageName
        sequence = 0
        lastFingerprint = 0
        lastActivity = null
        lastScroll = null
        applyFilter(packageName)
        showOverlay()
        // The app's current screen counts even before its next event.
        handler.postDelayed(capture, 800)
    }

    /** Stops reading: the filter goes back to a package that does not exist. */
    fun stopScan() {
        handler.removeCallbacks(capture)
        scanPackage = null
        lastScroll = null
        applyFilter(null)
        hideOverlay()
    }

    fun setRows(count: Int) {
        overlayText?.text = overlayLabel(count)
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
        val target = scanPackage ?: return
        if (event == null || event.packageName?.toString() != target) return
        when (event.eventType) {
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> lastActivity = event.className?.toString()
            AccessibilityEvent.TYPE_VIEW_SCROLLED -> lastScroll = JSONObject().apply {
                put("scrollX", event.scrollX)
                put("scrollY", event.scrollY)
                put("maxScrollX", event.maxScrollX)
                put("maxScrollY", event.maxScrollY)
                put("fromIndex", event.fromIndex)
                put("toIndex", event.toIndex)
                put("itemCount", event.itemCount)
            }
        }
        handler.removeCallbacks(capture)
        handler.postDelayed(capture, QUIET_MILLIS)
    }

    /** Takes a snapshot now, for the last screen before the user taps "Done". */
    fun captureNow() {
        val target = scanPackage ?: return
        val root = rootInActiveWindow ?: return
        try {
            if (root.packageName?.toString() != target) return
            val count = Count()
            val tree = serialise(root, 0, count)
            val fingerprint = tree.toString().hashCode()
            if (fingerprint == lastFingerprint) return
            lastFingerprint = fingerprint
            sequence++
            val snapshot = JSONObject().apply {
                put("seq", sequence)
                put("timeMs", System.currentTimeMillis())
                put("package", target)
                lastActivity?.let { put("activity", it) }
                lastScroll?.let { put("scroll", it) }
                put("truncated", count.nodes >= MAX_NODES)
                put("root", tree)
            }
            CashcavalScanHub.deliver(snapshot.toString())
        } finally {
            @Suppress("DEPRECATION")
            root.recycle()
        }
    }

    /** What a reading has come across so far. */
    private class Count {
        var nodes = 0
        var lists = 0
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
        val bounds = Rect()
        node.getBoundsInScreen(bounds)
        json.put("bounds", JSONArray(listOf(bounds.left, bounds.top, bounds.right, bounds.bottom)))
        if (node.isScrollable) json.put("scrollable", true)
        if (node.isClickable) json.put("clickable", true)
        if (!node.isVisibleToUser) json.put("visible", false)
        node.collectionInfo?.let { json.put("collectionRows", it.rowCount) }
        node.collectionItemInfo?.let { json.put("index", it.rowIndex) }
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
                above?.let(::readAgain)
                // The rows of a list inside this one are read twice on their own.
                above = if (isList && count.lists == lists) row else null
            }
            above?.let(::readAgain)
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
     */
    private fun readAgain(row: Row) {
        val now = serialise(row.node, row.depth, Count(), again = true)
        if (identity(now) != identity(row.read)) {
            row.read.put("unsteady", true)
        } else if (!now.has("index") && now.optString("bounds") != row.read.optString("bounds")) {
            val bounds = now.optJSONArray("bounds") ?: return
            row.read.put("movedTo", JSONArray(listOf(bounds.getInt(1), bounds.getInt(3))))
        }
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
            setPadding(dp(14), dp(8), dp(10), dp(8))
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
    }

    /** "Done": takes the last snapshot, stops reading and brings Cashcaval back to the front. */
    private fun finish() {
        handler.removeCallbacks(capture)
        captureNow()
        stopScan()
        CashcavalScanHub.done()
        startActivity(
            Intent(this, MainActivity::class.java).addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
            ),
        )
    }
}
