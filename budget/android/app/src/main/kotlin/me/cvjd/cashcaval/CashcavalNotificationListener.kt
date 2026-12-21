package me.cvjd.cashcaval

import android.app.Notification
import android.content.Context
import android.content.SharedPreferences
import android.content.pm.ApplicationInfo
import android.os.Build
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONArray
import org.json.JSONObject

/**
 * Receives every notification on the phone while the user grants Cashcaval notification access, and
 * hands the ones Cashcaval may keep to [NotificationStore].
 *
 * Android binds the service whether or not Cashcaval's process runs, and binds it again after a reboot.
 * Its callbacks run on the main thread. A queued notification goes to the open app over the event
 * channel, or else to the background drain (see [CashcavalNotifications.deliver]).
 */
class CashcavalNotificationListener : NotificationListenerService() {
    /**
     * Ends an expired capture, and adds the notifications still in the shade to the recent list, so
     * a setup right after Cashcaval gains access can pick from them.
     */
    override fun onListenerConnected() {
        NotificationStore.endExpiredCapture(this)
        val active = try {
            activeNotifications.orEmpty()
        } catch (e: Exception) {
            // The listener disconnected again before the call.
            emptyArray()
        }
        val entries = active.filter { it.packageName != packageName }.mapNotNull { sbn ->
            val notification = sbn.notification ?: return@mapNotNull null
            val title = titleOf(notification)
            val text = textOf(notification)
            if (skipReason(notification, title, text) != null) return@mapNotNull null
            val extras = notification.extras ?: Bundle.EMPTY
            val entry = NotificationEntry(sbn.key, sbn.packageName, sbn.postTime, title, text)
            entry to { labelOf(sbn.packageName, extras) }
        }
        NotificationStore.seedRecent(this, entries)
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null || sbn.packageName == packageName) return
        val notification = sbn.notification ?: return
        val extras = notification.extras ?: Bundle.EMPTY
        val title = titleOf(notification)
        val text = textOf(notification)
        val skipped = skipReason(notification, title, text)
        if (skipped != null) {
            if (NotificationStore.isAllowed(this, sbn.packageName)) {
                NotificationDiagnostics.posted(this, sbn, skipped)
            }
            return
        }
        val entry = NotificationEntry(sbn.key, sbn.packageName, sbn.postTime, title, text)
        val received = NotificationStore.receive(this, entry) { labelOf(sbn.packageName, extras) }
        if (received.allowed) NotificationDiagnostics.posted(this, sbn, received.label)
        if (received == Received.QUEUED) CashcavalNotifications.deliver(this, entry)
    }

    override fun onNotificationRemoved(
        sbn: StatusBarNotification?,
        rankingMap: RankingMap?,
        reason: Int,
    ) {
        if (sbn == null || !NotificationStore.isAllowed(this, sbn.packageName)) return
        NotificationDiagnostics.removed(this, sbn, reason)
    }

    private fun titleOf(notification: Notification): String =
        notification.extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()

    /** Returns the big text when the notification has one, else its text. */
    private fun textOf(notification: Notification): String {
        val extras = notification.extras ?: return ""
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()
        return if (!bigText.isNullOrBlank()) bigText
            else extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty()
    }

    /** Returns why Cashcaval skips a notification, as the diagnostics name it, or null to keep it. */
    private fun skipReason(notification: Notification, title: String, text: String): String? = when {
        notification.flags and Notification.FLAG_GROUP_SUMMARY != 0 -> "skippedGroupSummary"
        notification.flags and Notification.FLAG_ONGOING_EVENT != 0 -> "skippedOngoing"
        title.isBlank() && text.isBlank() -> "skippedEmpty"
        else -> null
    }

    /**
     * Returns the name of the app that posted a notification. Package visibility hides most apps
     * from Cashcaval's package manager, so the application info the notification carries comes first.
     * The package manager comes next, and the package name last.
     */
    private fun labelOf(packageName: String, extras: Bundle): String {
        try {
            val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                extras.getParcelable(EXTRA_APP_INFO, ApplicationInfo::class.java)
            } else {
                @Suppress("DEPRECATION")
                extras.getParcelable(EXTRA_APP_INFO)
            }
            if (info != null && info.packageName == packageName) {
                val label = packageManager.getApplicationLabel(info).toString()
                if (label.isNotBlank()) return label
            }
        } catch (e: Exception) {
            // The notification carries no usable application info.
        }
        try {
            val info = packageManager.getApplicationInfo(packageName, 0)
            return packageManager.getApplicationLabel(info).toString()
        } catch (e: Exception) {
            // Hidden by package visibility, or uninstalled since.
        }
        return packageName
    }

    private companion object {
        /** The extra in which Notification.Builder stores the posting app's ApplicationInfo. */
        const val EXTRA_APP_INFO = "android.appInfo"
    }
}

/** What [NotificationStore.receive] did with a notification, named by [label] in the diagnostics. */
enum class Received(val label: String, val allowed: Boolean) {
    /** Kept in the recent notifications only. */
    RECENT("recentOnly", false),

    /** Kept as a sample of a capture only. */
    SAMPLED("sampled", false),

    /** Queued for Dart. */
    QUEUED("queued", true),

    /** Not queued: an update of a queued notification with the same title and text. */
    REPEAT("repeatOfQueued", true),
}

/** One notification as Cashcaval keeps it. [id] is unique per post, while [key] repeats on updates. */
data class NotificationEntry(
    val key: String,
    val packageName: String,
    val postTime: Long,
    val title: String,
    val text: String,
) {
    val id: String get() = "$key@$postTime"

    /** Returns whether [other] shows the same title and text. */
    fun sameContent(other: NotificationEntry): Boolean = title == other.title && text == other.text

    /** Returns the map Dart receives: id, key, package, postTime (epoch ms), title and text. */
    fun toMap(): Map<String, Any> = mapOf(
        "id" to id,
        "key" to key,
        "package" to packageName,
        "postTime" to postTime,
        "title" to title,
        "text" to text,
    )

    fun toJson(): JSONObject = JSONObject()
        .put("id", id)
        .put("key", key)
        .put("package", packageName)
        .put("postTime", postTime)
        .put("title", title)
        .put("text", text)

    companion object {
        fun fromJson(json: JSONObject): NotificationEntry? = try {
            NotificationEntry(
                json.getString("key"),
                json.getString("package"),
                json.getLong("postTime"),
                json.optString("title"),
                json.optString("text"),
            )
        } catch (e: Exception) {
            null
        }
    }
}

/**
 * Keeps notifications on the device for Cashcaval's notification sources, in the app-private
 * preferences file [PREFS].
 *
 * The latest [MAX_RECENT] notifications of every app stay in the recent list, so a setup can pick
 * an app and a sample at once, and a new template can read notifications that came before it.
 * Dart writes the allow-list of packages. For an allowed package, each notification joins the
 * queue, which Dart drains and acknowledges, and the package's samples. While a setup runs (the
 * capture, at most [CAPTURE_MILLIS] long), every package keeps samples too.
 *
 * The listener and the method channels both call in on the main thread. The functions are
 * synchronized all the same, so a caller on another thread cannot interleave a read and a write.
 */
object NotificationStore {
    const val PREFS = "CashcavalNotificationQueue"

    /** The most entries the queue holds. The oldest go first. */
    const val MAX_QUEUE = 500

    /** The most samples kept per package. The oldest go first. */
    const val MAX_SAMPLES = 50

    /** The most notifications the recent list holds, of all apps together. The oldest go first. */
    const val MAX_RECENT = 100

    /** How long queued entries and samples are kept. */
    const val MAX_AGE_MILLIS = 30L * 24 * 60 * 60 * 1000

    /** How long a capture lasts unless Dart stops it first. */
    const val CAPTURE_MILLIS = 24L * 60 * 60 * 1000

    private const val KEY_ALLOW_LIST = "allowList"
    private const val KEY_CAPTURE_UNTIL = "captureUntil"
    private const val KEY_QUEUE = "queue"
    private const val KEY_RECENT = "recent"
    private const val KEY_LABELS = "labels"
    private const val SAMPLES_PREFIX = "samples."

    private fun prefs(context: Context): SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /**
     * Stores [entry] when its package is allowed or a capture runs, and returns what it did. [label]
     * names the posting app; it runs only when the package's samples lack a name.
     */
    @Synchronized
    fun receive(context: Context, entry: NotificationEntry, label: () -> String): Received {
        val prefs = prefs(context)
        val now = System.currentTimeMillis()
        endExpiredCapture(prefs, now)
        val name = lazy(label)
        val editor = prefs.edit()
        addRecent(prefs, editor, entry, { name.value }, now)
        val allowed = entry.packageName in readAllowList(prefs)
        if (!allowed && !isCapturing(prefs, now)) {
            // The recent list may lose its latest entry if the process ends before the write.
            editor.apply()
            return Received.RECENT
        }

        addSample(prefs, editor, entry, { name.value }, now)
        var received = Received.SAMPLED
        if (allowed) {
            val queue = readEntries(prefs.getString(KEY_QUEUE, null)).fresh(now)
            val previous = queue.lastOrNull { it.key == entry.key }
            if (previous == null || !previous.sameContent(entry)) {
                queue.add(entry)
                received = Received.QUEUED
            } else {
                received = Received.REPEAT
            }
            editor.putString(KEY_QUEUE, writeEntries(queue.takeLast(MAX_QUEUE)))
        }
        // Commits at once, so a notification survives the process ending right after it.
        editor.commit()
        return received
    }

    /**
     * Adds each entry of [entries] to the recent list unless the list holds it already, with a
     * function that names its app. The queue and samples stay as they are.
     */
    @Synchronized
    fun seedRecent(context: Context, entries: List<Pair<NotificationEntry, () -> String>>) {
        if (entries.isEmpty()) return
        val prefs = prefs(context)
        val now = System.currentTimeMillis()
        val known = readEntries(prefs.getString(KEY_RECENT, null)).map { it.id }.toSet()
        val fresh = entries.filter { it.first.id !in known }.sortedBy { it.first.postTime }
        if (fresh.isEmpty()) return
        val editor = prefs.edit()
        for ((entry, label) in fresh) {
            addRecent(prefs, editor, entry, label, now)
            // Applies each addition, so the next one reads it back.
            editor.commit()
        }
    }

    /** Returns whether [packageName] is on the allow-list. */
    @Synchronized
    fun isAllowed(context: Context, packageName: String): Boolean =
        packageName in readAllowList(prefs(context))

    /** Returns the allowed packages. */
    @Synchronized
    fun allowList(context: Context): List<String> = readAllowList(prefs(context)).toList()

    /**
     * Replaces the allowed packages with [packages]. Outside a capture, the samples of packages
     * that are no longer allowed are removed. Queued entries stay until Dart acknowledges them.
     */
    @Synchronized
    fun setAllowList(context: Context, packages: List<String>) {
        val prefs = prefs(context)
        val allowed = packages.distinct()
        val editor = prefs.edit().putString(KEY_ALLOW_LIST, JSONArray(allowed).toString())
        if (!isCapturing(prefs, System.currentTimeMillis())) {
            removeSamplesExcept(prefs, editor, allowed.toSet())
        }
        editor.commit()
    }

    /** Starts a capture of [CAPTURE_MILLIS] with fresh samples for every package not allowed. */
    @Synchronized
    fun startCapture(context: Context) {
        val prefs = prefs(context)
        val editor = prefs.edit()
            .putLong(KEY_CAPTURE_UNTIL, System.currentTimeMillis() + CAPTURE_MILLIS)
        removeSamplesExcept(prefs, editor, readAllowList(prefs))
        editor.commit()
    }

    /** Ends the capture and removes the samples of every package not allowed. */
    @Synchronized
    fun stopCapture(context: Context) {
        val prefs = prefs(context)
        val editor = prefs.edit().remove(KEY_CAPTURE_UNTIL)
        removeSamplesExcept(prefs, editor, readAllowList(prefs))
        editor.commit()
    }

    /** Ends a capture whose time ran out, as [stopCapture] does. */
    @Synchronized
    fun endExpiredCapture(context: Context) {
        endExpiredCapture(prefs(context), System.currentTimeMillis())
    }

    /**
     * Returns one map per package with samples or recent notifications, the most recently active
     * first: package, label, count, and the latest notification's title, text and post time.
     */
    @Synchronized
    fun capturedApps(context: Context): List<Map<String, Any>> {
        val prefs = prefs(context)
        val now = System.currentTimeMillis()
        endExpiredCapture(prefs, now)
        val recent = readEntries(prefs.getString(KEY_RECENT, null)).fresh(now)
        val labels = readLabels(prefs)
        val packages = prefs.all.keys
            .filter { it.startsWith(SAMPLES_PREFIX) }
            .map { it.removePrefix(SAMPLES_PREFIX) }
            .toSet() + recent.map { it.packageName }
        return packages
            .mapNotNull { packageName ->
                val (label, sampled) = readSamples(prefs, packageName)
                val entries = merged(sampled, recent.filter { it.packageName == packageName }, now)
                val latest = entries.firstOrNull() ?: return@mapNotNull null
                mapOf(
                    "package" to packageName,
                    "label" to (labels[packageName]?.takeIf { label == packageName } ?: label),
                    "count" to entries.size,
                    "latestTitle" to latest.title,
                    "latestText" to latest.text,
                    "latestPostTime" to latest.postTime,
                )
            }
            .sortedByDescending { it["latestPostTime"] as Long }
    }

    /** Returns the samples and recent notifications of [packageName] as entry maps, newest first. */
    @Synchronized
    fun samples(context: Context, packageName: String): List<Map<String, Any>> {
        val prefs = prefs(context)
        val now = System.currentTimeMillis()
        endExpiredCapture(prefs, now)
        val recent = readEntries(prefs.getString(KEY_RECENT, null))
            .filter { it.packageName == packageName }
        return merged(readSamples(prefs, packageName).second, recent, now).map { it.toMap() }
    }

    /** Returns the fresh entries of [a] and [b] without repeats, newest first. */
    private fun merged(
        a: List<NotificationEntry>,
        b: List<NotificationEntry>,
        now: Long,
    ): List<NotificationEntry> = (a + b).fresh(now)
        .distinctBy { it.id }
        .sortedByDescending { it.postTime }

    /** Returns the queued entries as maps, oldest first, without removing them. */
    @Synchronized
    fun pending(context: Context): List<Map<String, Any>> =
        readEntries(prefs(context).getString(KEY_QUEUE, null))
            .fresh(System.currentTimeMillis())
            .map { it.toMap() }

    /** Removes the queued entries whose ids are in [ids], once Dart has stored them. */
    @Synchronized
    fun ack(context: Context, ids: Collection<String>) {
        if (ids.isEmpty()) return
        val prefs = prefs(context)
        val drop = ids.toSet()
        val queue = readEntries(prefs.getString(KEY_QUEUE, null))
            .fresh(System.currentTimeMillis())
            .filter { it.id !in drop }
        val editor = prefs.edit()
        if (queue.isEmpty()) editor.remove(KEY_QUEUE) else editor.putString(KEY_QUEUE, writeEntries(queue))
        editor.commit()
    }

    private fun isCapturing(prefs: SharedPreferences, now: Long): Boolean =
        now < prefs.getLong(KEY_CAPTURE_UNTIL, 0L)

    private fun endExpiredCapture(prefs: SharedPreferences, now: Long) {
        val until = prefs.getLong(KEY_CAPTURE_UNTIL, 0L)
        if (until == 0L || now < until) return
        val editor = prefs.edit().remove(KEY_CAPTURE_UNTIL)
        removeSamplesExcept(prefs, editor, readAllowList(prefs))
        editor.commit()
    }

    /**
     * Adds [entry] to the recent list, unless it repeats the title and text of the latest entry
     * with its key, and keeps a label for each package the list holds.
     */
    private fun addRecent(
        prefs: SharedPreferences,
        editor: SharedPreferences.Editor,
        entry: NotificationEntry,
        label: () -> String,
        now: Long,
    ) {
        val recent = readEntries(prefs.getString(KEY_RECENT, null)).fresh(now)
        val previous = recent.lastOrNull { it.key == entry.key }
        if (previous != null && previous.sameContent(entry)) return
        recent.add(entry)
        val kept = recent.takeLast(MAX_RECENT)
        editor.putString(KEY_RECENT, writeEntries(kept))
        val labels = readLabels(prefs)
        val packages = kept.map { it.packageName }.toSet()
        val next = JSONObject()
        for ((packageName, name) in labels) if (packageName in packages) next.put(packageName, name)
        if (!next.has(entry.packageName)) next.put(entry.packageName, label())
        editor.putString(KEY_LABELS, next.toString())
    }

    private fun readLabels(prefs: SharedPreferences): Map<String, String> {
        val stored = prefs.getString(KEY_LABELS, null) ?: return emptyMap()
        return try {
            val json = JSONObject(stored)
            json.keys().asSequence().associateWith { json.getString(it) }
        } catch (e: Exception) {
            emptyMap()
        }
    }

    private fun addSample(
        prefs: SharedPreferences,
        editor: SharedPreferences.Editor,
        entry: NotificationEntry,
        label: () -> String,
        now: Long,
    ) {
        val (storedLabel, stored) = readSamples(prefs, entry.packageName)
        val entries = stored.fresh(now)
        val previous = entries.lastOrNull { it.key == entry.key }
        if (previous == null || !previous.sameContent(entry)) entries.add(entry)
        val name = storedLabel.takeIf { it.isNotBlank() && it != entry.packageName } ?: label()
        val json = JSONObject()
            .put("label", name)
            .put("entries", JSONArray(entries.takeLast(MAX_SAMPLES).map { it.toJson() }))
        editor.putString(SAMPLES_PREFIX + entry.packageName, json.toString())
    }

    /** Returns the stored app label and samples of [packageName], oldest first. */
    private fun readSamples(
        prefs: SharedPreferences,
        packageName: String,
    ): Pair<String, MutableList<NotificationEntry>> {
        val stored = prefs.getString(SAMPLES_PREFIX + packageName, null)
            ?: return packageName to mutableListOf()
        return try {
            val json = JSONObject(stored)
            json.optString("label", packageName) to readEntries(json.optJSONArray("entries"))
        } catch (e: Exception) {
            packageName to mutableListOf()
        }
    }

    private fun removeSamplesExcept(
        prefs: SharedPreferences,
        editor: SharedPreferences.Editor,
        keep: Set<String>,
    ) {
        for (key in prefs.all.keys) {
            if (key.startsWith(SAMPLES_PREFIX) && key.removePrefix(SAMPLES_PREFIX) !in keep) {
                editor.remove(key)
            }
        }
    }

    private fun readAllowList(prefs: SharedPreferences): Set<String> {
        val stored = prefs.getString(KEY_ALLOW_LIST, null) ?: return emptySet()
        return try {
            val array = JSONArray(stored)
            (0 until array.length()).map { array.getString(it) }.toSet()
        } catch (e: Exception) {
            emptySet()
        }
    }

    private fun readEntries(stored: String?): MutableList<NotificationEntry> {
        if (stored == null) return mutableListOf()
        return try {
            readEntries(JSONArray(stored))
        } catch (e: Exception) {
            mutableListOf()
        }
    }

    private fun readEntries(array: JSONArray?): MutableList<NotificationEntry> {
        if (array == null) return mutableListOf()
        return (0 until array.length())
            .mapNotNull { array.optJSONObject(it)?.let(NotificationEntry::fromJson) }
            .toMutableList()
    }

    private fun writeEntries(entries: List<NotificationEntry>): String =
        JSONArray(entries.map { it.toJson() }).toString()

    /** Returns the entries posted within [MAX_AGE_MILLIS] of [now]. */
    private fun List<NotificationEntry>.fresh(now: Long): MutableList<NotificationEntry> =
        filter { now - it.postTime < MAX_AGE_MILLIS }.toMutableList()
}
