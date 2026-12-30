package me.cvjd.cashcaval

import android.content.Context
import android.util.Log
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import kotlin.math.abs

/** What [NotificationStore] did with a notification, named by [label] in the diagnostics. */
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

    fun toJson(): JSONObject = JSONObject(toMap())

    companion object {
        fun fromJson(json: JSONObject): NotificationEntry? = try {
            NotificationEntry(
                json.getString("key"),
                json.getString("package"),
                json.getLong("postTime"),
                json.optString("title"),
                json.optString("text"),
            )
        } catch (e: JSONException) {
            null
        }
    }
}

/** A notification, with a function that names its app. The function runs only when the store lacks the name. */
class Labelled(val entry: NotificationEntry, val label: () -> String)

/**
 * Keeps notifications on the device for Cashcaval's notification sources (docs/features/external-accounts.md §8.3).
 *
 * The latest [MAX_RECENT] notifications of every app stay in the recent list, so a setup can pick an app and a sample
 * at once, and a new template can read notifications that came before it. Dart writes the allow-list of packages. For
 * an allowed package, each notification joins the queue, which Dart drains and acknowledges, and the package's
 * samples. While a setup runs (the capture, at most [CAPTURE_MILLIS] long), every package keeps samples too.
 *
 * Two processes work on one store: the listener's adds notifications, and the app's writes the allow-list and takes
 * the queue. Every change reads the files, changes them and replaces them under one [ProcessLock], so no change of
 * the other process gets lost. Each file is replaced in one step, so reading needs no lock, and a process that ends
 * at any point leaves the store as it was before or after its change. [SETTINGS] and [KEPT] are never replaced
 * together: a change that needs both writes them in an order in which stopping in between does no harm.
 *
 * Every function can throw an IOException, when the disk is full or the other process keeps the lock.
 */
class NotificationStore internal constructor(
    folder: File,
    private val waitMillis: Long,
    private val old: OldPreferences? = null,
    private val clock: () -> Long = System::currentTimeMillis,
    private val move: (File, File) -> Boolean = File::renameTo,
) {
    /** The preferences file in which versions up to 7.3.0 keep the same notifications. */
    interface OldPreferences {
        fun read(): Map<String, *>
        fun delete()
    }

    private val lock = ProcessLock(File(folder, "lock"))
    private val settingsFile = File(folder, SETTINGS)
    private val keptFile = File(folder, KEPT)

    @Volatile
    private var movedOver = false

    /** Stores [labelled] when its package is allowed or a capture runs, and returns what it did. */
    fun receive(labelled: Labelled): Received = change { settings, kept, now -> kept.take(settings, labelled, now) }

    /**
     * Takes the notifications that are in the shade when Android connects the listener, and returns what it did with
     * each one that is new. Android doesn't repeat what came while the listener wasn't running, such as after a
     * crash or an update. So the ones of allowed packages that were posted after the latest that the listener has
     * received join the queue. What came before its package was allowed doesn't. The others only join the recent list.
     */
    fun catchUp(active: List<Labelled>): Map<NotificationEntry, Received> = change { settings, kept, now ->
        val seenUntil = kept.seenUntil ?: now
        kept.seenUntil = minOf(seenUntil, now)
        val missed = LinkedHashMap<NotificationEntry, Received>()
        for (labelled in active.sortedBy { it.entry.postTime }) {
            val entry = labelled.entry
            if (kept.hasLately(entry)) continue
            val allowedSince = settings.allowed[entry.packageName]
            // A time in the future comes from a clock that was set back, and says nothing.
            val since = listOfNotNull(seenUntil - OUT_OF_ORDER_MILLIS, allowedSince).filter { it <= now }.maxOrNull()
            if (allowedSince != null && entry.postTime > (since ?: now)) {
                missed[entry] = kept.take(settings, labelled, now)
            } else if (kept.recent.none { it.id == entry.id }) {
                kept.addRecent(labelled)
            }
        }
        missed
    }

    /** Returns whether [packageName] is on the allow-list. */
    fun isAllowed(packageName: String): Boolean = packageName in readSettings().allowed

    /** Returns the allowed packages. */
    fun allowList(): List<String> = readSettings().allowed.keys.toList()

    /**
     * Replaces the allowed packages with [packages]. Outside a capture, the samples of packages that are no longer
     * allowed are removed. Queued entries stay until Dart acknowledges them.
     */
    fun setAllowList(packages: List<String>) = locked {
        val now = clock()
        val settings = readSettings()
        val allowed = packages.distinct().associateWith { settings.allowed[it] ?: now }
        if (allowed != settings.allowed) write(settings.copy(allowed = allowed))
        changeKept(now) { _, _ -> }
    }

    /** Starts a capture of [CAPTURE_MILLIS] with fresh samples for every package not allowed. */
    fun startCapture() = locked {
        val now = clock()
        changeKept(now) { settings, kept -> kept.samples.keys.retainAll(settings.allowed.keys) }
        write(readSettings().copy(captureUntil = now + CAPTURE_MILLIS))
    }

    /** Ends the capture and removes the samples of every package not allowed. */
    fun stopCapture() = locked {
        write(readSettings().copy(captureUntil = 0))
        changeKept(clock()) { _, _ -> }
    }

    /**
     * Returns one map per package with samples or recent notifications, the most recently active first: package,
     * label, count, and the latest notification's title, text and post time.
     */
    fun capturedApps(): List<Map<String, Any>> = change { _, kept, _ ->
        (kept.samples.keys + kept.recent.map { it.packageName }).mapNotNull { packageName ->
            val entries = kept.entriesOf(packageName)
            val latest = entries.firstOrNull() ?: return@mapNotNull null
            val label = kept.samples[packageName]?.label?.takeIf { it != packageName }
            mapOf(
                "package" to packageName,
                "label" to (label ?: kept.labels[packageName] ?: packageName),
                "count" to entries.size,
                "latestTitle" to latest.title,
                "latestText" to latest.text,
                "latestPostTime" to latest.postTime,
            )
        }.sortedByDescending { it["latestPostTime"] as Long }
    }

    /** Returns the samples and recent notifications of [packageName] as entry maps, newest first. */
    fun samples(packageName: String): List<Map<String, Any>> = change { _, kept, _ ->
        kept.entriesOf(packageName).map { it.toMap() }
    }

    /** Returns the queued entries as maps, oldest first, without removing them. */
    fun pending(): List<Map<String, Any>> = readKept(readSettings(), clock()).queue.map { it.toMap() }

    /** Returns whether the queue holds anything. */
    fun hasPending(): Boolean = readKept(readSettings(), clock()).queue.isNotEmpty()

    /** Removes the queued entries whose ids are in [ids], once Dart has stored them. */
    fun ack(ids: Collection<String>) {
        if (ids.isEmpty()) return
        val done = ids.toSet()
        change { _, kept, _ -> kept.queue.removeAll { it.id in done } }
    }

    private fun <T> locked(block: () -> T): T {
        moveOver()
        return lock.withLock(waitMillis, block)
    }

    private fun <T> change(block: (Settings, Kept, now: Long) -> T): T = locked {
        val now = clock()
        changeKept(now) { settings, kept -> block(settings, kept, now) }
    }

    /** Changes [KEPT] through [block]. The caller holds the lock. */
    private fun <T> changeKept(now: Long, block: (Settings, Kept) -> T): T {
        val settings = readSettings()
        val kept = readKept(settings, now)
        val result = block(settings, kept)
        kept.trim(settings, now)
        val text = kept.toJson().toString()
        if (text != kept.stored) replaceFile(keptFile, text, move)
        return result
    }

    private fun write(settings: Settings) = replaceFile(settingsFile, settings.toJson().toString(), move)

    private fun readSettings(): Settings {
        moveOver()
        return Settings.of(read(settingsFile))
    }

    /** Returns what is kept, without what its time or the end of a capture has removed. */
    private fun readKept(settings: Settings, now: Long): Kept {
        val stored = read(keptFile)
        return Kept.of(parse(stored), stored).also { it.trim(settings, now) }
    }

    private fun read(file: File): String? = try {
        file.readText()
    } catch (e: FileNotFoundException) {
        // A file that exists and can't be opened must not pass for an empty store, which would then replace it.
        if (file.exists()) throw e
        null
    }

    /**
     * Moves the notifications of [old] into the files, once. The settings are written last, so a process that ends on
     * the way leaves the move to the next one, and [old] is deleted only when both files are there.
     */
    private fun moveOver() {
        if (movedOver) return
        if (old != null) {
            lock.withLock(waitMillis) {
                val preferences = if (settingsFile.exists()) emptyMap<String, Any?>() else old.read()
                if (preferences.isNotEmpty()) {
                    replaceFile(keptFile, Kept.ofPreferences(preferences).toJson().toString(), move)
                    write(Settings.ofPreferences(preferences))
                }
                old.delete()
            }
        }
        movedOver = true
    }

    /** What Dart decides. [allowed] maps each allowed package to the time since when it is, in epoch milliseconds. */
    private data class Settings(val allowed: Map<String, Long>, val captureUntil: Long) {
        fun isCapturing(now: Long): Boolean = now < captureUntil

        fun toJson(): JSONObject = JSONObject().put("allowed", JSONObject(allowed)).put("captureUntil", captureUntil)

        companion object {
            fun of(stored: String?): Settings {
                val json = parse(stored)
                return Settings(
                    json.optJSONObject("allowed").entries { packages, key -> packages.optLong(key) },
                    json.optLong("captureUntil"),
                )
            }

            fun ofPreferences(preferences: Map<String, *>): Settings {
                val allowed = parseArray(preferences["allowList"])
                return Settings(
                    (0 until allowed.length()).associate { allowed.getString(it) to 0L },
                    preferences["captureUntil"] as? Long ?: 0L,
                )
            }
        }
    }

    private class Samples(val label: String, val entries: MutableList<NotificationEntry>)

    /** What the listener has kept. The lists hold the oldest first. [stored] is the text it was read from. */
    private class Kept(
        /** The post time of the latest notification that the listener has received, or null before the first one. */
        var seenUntil: Long?,
        /** The notifications of allowed apps that were received around [seenUntil], by [mark], with their post times. */
        val lately: MutableMap<String, Long>,
        val queue: MutableList<NotificationEntry>,
        val recent: MutableList<NotificationEntry>,
        val labels: MutableMap<String, String>,
        val samples: MutableMap<String, Samples>,
        val stored: String?,
    ) {
        fun take(settings: Settings, labelled: Labelled, now: Long): Received {
            val entry = labelled.entry
            val isNew = addRecent(labelled)
            val allowed = entry.packageName in settings.allowed
            // An app that repeats itself changes nothing, unless a source reads it, so there is nothing to write.
            if (isNew || allowed) seenUntil = entry.postTime
            if (!allowed && !settings.isCapturing(now)) return Received.RECENT
            addSample(labelled)
            if (!allowed) return Received.SAMPLED
            // A notification that Android delivers while the listener takes the shade comes through both.
            if (lately.put(mark(entry), entry.postTime) != null) return Received.REPEAT
            if (queue.lastOrNull { it.key == entry.key }?.sameContent(entry) == true) return Received.REPEAT
            queue.add(entry)
            return Received.QUEUED
        }

        fun hasLately(entry: NotificationEntry): Boolean = mark(entry) in lately

        /**
         * Adds an entry to the recent list, unless it repeats the title and text of the latest entry with its key.
         * Returns whether it did. The list keeps a label for each of its packages.
         */
        fun addRecent(labelled: Labelled): Boolean {
            val entry = labelled.entry
            if (recent.lastOrNull { it.key == entry.key }?.sameContent(entry) == true) return false
            recent.add(entry)
            if (entry.packageName !in labels) labels[entry.packageName] = labelled.label()
            return true
        }

        private fun addSample(labelled: Labelled) {
            val entry = labelled.entry
            val known = samples[entry.packageName]
            val entries = known?.entries ?: mutableListOf()
            if (entries.lastOrNull { it.key == entry.key }?.sameContent(entry) != true) entries.add(entry)
            val label = known?.label?.takeIf { it.isNotBlank() && it != entry.packageName } ?: labelled.label()
            samples[entry.packageName] = Samples(label, entries)
        }

        /** Returns the samples and recent notifications of [packageName] without repeats, newest first. */
        fun entriesOf(packageName: String): List<NotificationEntry> =
            (samples[packageName]?.entries.orEmpty() + recent.filter { it.packageName == packageName })
                .distinctBy { it.id }
                .sortedByDescending { it.postTime }

        /** Drops what is too old or too much, and what only a capture that is over kept. */
        fun trim(settings: Settings, now: Long) {
            queue.trim(MAX_QUEUE, now)
            recent.trim(MAX_RECENT, now)
            labels.keys.retainAll(recent.map { it.packageName }.toSet())
            if (!settings.isCapturing(now)) samples.keys.retainAll(settings.allowed.keys)
            for (kept in samples.values) kept.entries.trim(MAX_SAMPLES, now)
            lately.values.removeAll { abs(it - (seenUntil ?: 0)) > 2 * OUT_OF_ORDER_MILLIS }
        }

        private fun MutableList<NotificationEntry>.trim(most: Int, now: Long) {
            removeAll { now - it.postTime >= MAX_AGE_MILLIS }
            if (size > most) subList(0, size - most).clear()
        }

        fun toJson(): JSONObject = JSONObject()
            .put("seenUntil", seenUntil)
            .put("lately", JSONObject(lately.toMap()))
            .put("queue", array(queue))
            .put("recent", array(recent))
            .put("labels", JSONObject(labels.toMap()))
            .put(
                "samples",
                JSONObject(
                    samples.mapValues { (_, kept) ->
                        JSONObject().put("label", kept.label).put("entries", array(kept.entries))
                    },
                ),
            )

        private fun array(entries: List<NotificationEntry>) = JSONArray(entries.map { it.toJson() })

        companion object {
            /**
             * Tells one post from every other, also from another text that its app puts in its place in the same
             * millisecond.
             */
            private fun mark(entry: NotificationEntry) =
                "${entry.id}#${(entry.title + "\n" + entry.text).hashCode()}"

            fun of(json: JSONObject, stored: String?) = Kept(
                if (json.has("seenUntil")) json.optLong("seenUntil") else null,
                json.optJSONObject("lately").entries { lately, key -> lately.optLong(key) },
                entries(json.optJSONArray("queue")),
                entries(json.optJSONArray("recent")),
                json.optJSONObject("labels").entries { labels, key -> labels.optString(key) },
                json.optJSONObject("samples").entries { samples, packageName ->
                    samples(packageName, samples.optJSONObject(packageName))
                },
                stored,
            )

            fun ofPreferences(preferences: Map<String, *>): Kept {
                val recent = entries(parseArray(preferences["recent"]))
                return Kept(
                    recent.maxOfOrNull { it.postTime },
                    recent.associateTo(LinkedHashMap()) { mark(it) to it.postTime },
                    entries(parseArray(preferences["queue"])),
                    recent,
                    parse(preferences["labels"] as? String).entries { labels, key -> labels.optString(key) },
                    preferences.keys.filter { it.startsWith(OLD_SAMPLES) }.associateTo(LinkedHashMap<String, Samples>()) {
                        val packageName = it.removePrefix(OLD_SAMPLES)
                        packageName to samples(packageName, parse(preferences[it] as? String))
                    },
                    stored = null,
                )
            }

            private fun samples(packageName: String, json: JSONObject?) =
                Samples(json?.optString("label", packageName) ?: packageName, entries(json?.optJSONArray("entries")))

            private fun entries(array: JSONArray?): MutableList<NotificationEntry> =
                (0 until (array?.length() ?: 0))
                    .mapNotNullTo(mutableListOf()) { array?.optJSONObject(it)?.let(NotificationEntry::fromJson) }
        }
    }

    companion object {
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

        /** Android can deliver two notifications in another order than they were posted in, when they are this close. */
        private const val OUT_OF_ORDER_MILLIS = 10_000L

        internal const val SETTINGS = "settings.json"
        internal const val KEPT = "notifications.json"

        /** The preferences file of [OldPreferences]. */
        const val PREFS = "CashcavalNotificationQueue"
        private const val OLD_SAMPLES = "samples."
        private const val TAG = "CashcavalNotifications"

        /**
         * Opens the store in a folder that Android neither backs up nor moves to another phone. Each change waits up
         * to [waitMillis] for the other process.
         */
        fun open(context: Context, waitMillis: Long): NotificationStore {
            val app = context.applicationContext
            return NotificationStore(
                File(app.noBackupFilesDir, "notifications"),
                waitMillis,
                object : OldPreferences {
                    override fun read(): Map<String, *> = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).all

                    override fun delete() {
                        app.deleteSharedPreferences(PREFS)
                    }
                },
            )
        }

        /** Returns [stored] as an object, or an empty one when it is missing or damaged. */
        private fun parse(stored: String?): JSONObject {
            if (stored == null) return JSONObject()
            return try {
                JSONObject(stored)
            } catch (e: JSONException) {
                // The exception quotes the whole text, which holds the notifications.
                Log.w(TAG, "The stored notifications can't be read")
                JSONObject()
            }
        }

        private fun parseArray(stored: Any?): JSONArray = try {
            JSONArray(stored as? String ?: "[]")
        } catch (e: JSONException) {
            JSONArray()
        }

        private fun <T> JSONObject?.entries(value: (JSONObject, String) -> T): MutableMap<String, T> {
            val map = LinkedHashMap<String, T>()
            if (this != null) for (key in keys()) map[key] = value(this, key)
            return map
        }
    }
}
