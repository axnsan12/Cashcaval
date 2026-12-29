package me.cvjd.cashcaval

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

private const val BANK = "com.example.bank"
private const val CHAT = "com.example.chat"

/** Replaces a file in one step, also on Windows, where [File.renameTo] doesn't. */
internal fun moveOver(from: File, to: File): Boolean {
    Files.move(from.toPath(), to.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
    return true
}

class NotificationStoreTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private var now = 1_800_000_000_000L
    private val folder get() = File(temporary.root, "notifications")
    private var old: OldFile? = null

    /** The preferences of an older version. */
    private class OldFile(var values: Map<String, Any>) : NotificationStore.OldPreferences {
        override fun read(): Map<String, *> = values
        override fun delete() {
            values = emptyMap()
        }
    }

    /** The store as a process sees it that has just started. */
    private fun store(move: (File, File) -> Boolean = ::moveOver) =
        NotificationStore(folder, waitMillis = 1000, old, { now }, move)

    private fun post(app: String, text: String, key: String = text, at: Long = ++now) =
        Labelled(NotificationEntry(key, app, at, "Title", text)) { app.substringAfterLast('.') }

    private fun NotificationStore.texts() = pending().map { it["text"] }

    @Test
    fun `only the notifications of allowed apps are queued, and all of them are recent`() {
        store().setAllowList(listOf(BANK))
        assertEquals(Received.QUEUED, store().receive(post(BANK, "Paid 12")))
        assertEquals(Received.RECENT, store().receive(post(CHAT, "Hello")))
        assertEquals(listOf("Paid 12"), store().texts())
        assertEquals(listOf(CHAT to "chat", BANK to "bank"), store().capturedApps().map { it["package"] to it["label"] })
        assertTrue(store().isAllowed(BANK))
        assertFalse(store().isAllowed(CHAT))
    }

    @Test
    fun `an acknowledged entry is gone, and the others stay`() {
        store().setAllowList(listOf(BANK))
        for (text in listOf("a", "b", "c")) store().receive(post(BANK, text))
        store().ack(store().pending().filter { it["text"] != "b" }.map { it["id"] as String })
        assertEquals(listOf("b"), store().texts())
    }

    @Test
    fun `an update with the same words is queued once, and one with others again`() {
        store().setAllowList(listOf(BANK))
        assertEquals(Received.QUEUED, store().receive(post(BANK, "Paid 12", key = "k")))
        assertEquals(Received.REPEAT, store().receive(post(BANK, "Paid 12", key = "k")))
        assertEquals(Received.QUEUED, store().receive(post(BANK, "Paid 13", key = "k")))
        assertEquals(listOf("Paid 12", "Paid 13"), store().texts())
    }

    @Test
    fun `what came while the listener was away is queued when it connects again, once`() {
        store().setAllowList(listOf(BANK))
        store().catchUp(emptyList())
        now += 60_000
        val before = post(BANK, "before")
        store().receive(before)
        store().ack(store().pending().map { it["id"] as String })
        now += 60_000
        val away = post(BANK, "away")
        val chat = post(CHAT, "chat")
        assertEquals(mapOf(away.entry to Received.QUEUED), store().catchUp(listOf(chat, away, before)))
        assertEquals(listOf("away"), store().texts())
        // Android can deliver it as well, and the listener can connect once more.
        assertEquals(Received.REPEAT, store().receive(away))
        store().ack(store().pending().map { it["id"] as String })
        assertEquals(Received.REPEAT, store().receive(away))
        assertEquals(emptyMap<NotificationEntry, Received>(), store().catchUp(listOf(chat, away, before)))
        assertEquals(emptyList<Any>(), store().texts())
    }

    @Test
    fun `what came before the first connection or before its app was allowed is only recent`() {
        store().setAllowList(listOf(BANK))
        val early = post(BANK, "early", at = now - 60_000)
        store().catchUp(listOf(early))
        assertEquals(emptyList<Any>(), store().texts())

        val chat = post(CHAT, "chat")
        now += 60_000
        store().setAllowList(listOf(BANK, CHAT))
        store().catchUp(listOf(early, chat))
        assertEquals(emptyList<Any>(), store().texts())
        assertEquals(1, store().samples(CHAT).size)
    }

    @Test
    fun `two notifications that arrive in the wrong order are both taken after a crash between them`() {
        store().setAllowList(listOf(BANK))
        store().catchUp(emptyList())
        now += 60_000
        val first = post(BANK, "first")
        val second = post(BANK, "second")
        store().receive(second)
        store().catchUp(listOf(first, second))
        assertEquals(listOf("second", "first"), store().texts())
    }

    @Test
    fun `a burst with more notifications than the recent list holds is queued once`() {
        store().setAllowList(listOf(BANK))
        store().catchUp(emptyList())
        now += 60_000
        val burst = List(NotificationStore.MAX_RECENT * 2) { post(BANK, "$it") }
        burst.forEach { store().receive(it) }
        store().ack(store().pending().map { it["id"] as String })
        assertEquals(emptyMap<NotificationEntry, Received>(), store().catchUp(burst))
        // What is no longer near the latest one isn't remembered, and its time alone rules it out.
        now += 60_000
        store().receive(post(BANK, "later"))
        assertFalse(File(folder, NotificationStore.KEPT).readText().contains("${burst.last().entry.id}#"))
        assertEquals(emptyMap<NotificationEntry, Received>(), store().catchUp(burst))
        assertEquals(listOf("later"), store().texts())
    }

    @Test
    fun `a clock that was set back doesn't stop the notifications`() {
        store().setAllowList(listOf(BANK))
        store().receive(post(BANK, "in the future"))
        now -= 86_400_000
        assertEquals(Received.QUEUED, store().receive(post(BANK, "today")))
        now += 60_000
        store().catchUp(listOf(post(BANK, "away")))
        assertEquals(listOf("in the future", "today", "away"), store().texts())
    }

    @Test
    fun `what came while the listener was away isn't missed because the clock was ahead before`() {
        store().setAllowList(listOf(BANK))
        now += 600_000
        store().receive(post(BANK, "ahead", at = now + 300_000))
        val away = post(BANK, "away")
        now += 30_000
        store().catchUp(listOf(away))
        assertEquals(listOf("ahead", "away"), store().texts())
    }

    @Test
    fun `a capture keeps samples of every app until it ends or its time is up`() {
        for (end in listOf<() -> Unit>({ store().stopCapture() }, { now += NotificationStore.CAPTURE_MILLIS })) {
            store().setAllowList(listOf(BANK))
            store().startCapture()
            assertEquals(Received.SAMPLED, store().receive(post(CHAT, "Hello $now")))
            // The recent list alone holds too few to keep it.
            repeat(NotificationStore.MAX_RECENT) { store().receive(post("com.example.other", "$it $now")) }
            assertEquals(1, store().samples(CHAT).size)
            end()
            assertEquals(0, store().samples(CHAT).size)
            assertFalse(File(folder, NotificationStore.KEPT).readText().contains("Hello"))
        }
    }

    @Test
    fun `the lists have an end, and old entries go`() {
        store().setAllowList(listOf(BANK))
        repeat(NotificationStore.MAX_QUEUE + 5) { store().receive(post(BANK, "$it")) }
        assertEquals(NotificationStore.MAX_QUEUE, store().pending().size)
        assertEquals("5", store().texts().first())
        now += NotificationStore.MAX_AGE_MILLIS
        store().receive(post(BANK, "new"))
        assertEquals(listOf("new"), store().texts())
        assertEquals(1, store().samples(BANK).size)
    }

    @Test
    fun `an app that repeats itself makes no write`() {
        store().receive(post(CHAT, "Playing", key = "k"))
        var writes = 0
        val counting = store { from, to -> moveOver(from, to).also { writes++ } }
        counting.receive(post(CHAT, "Playing", key = "k"))
        counting.pending()
        counting.setAllowList(emptyList())
        assertEquals(0, writes)
    }

    private val oldValues = mapOf(
        "allowList" to """["$BANK"]""",
        "captureUntil" to 0L,
        "queue" to """[{"id":"k@5","key":"k","package":"$BANK","postTime":1799999999000,"title":"Title","text":"waits"}]""",
        "recent" to """[{"id":"k@5","key":"k","package":"$BANK","postTime":1799999999000,"title":"Title","text":"waits"}]""",
        "labels" to """{"$BANK":"My bank"}""",
        "samples.$BANK" to """{"label":"My bank","entries":[
            {"id":"k@5","key":"k","package":"$BANK","postTime":1799999999000,"title":"Title","text":"waits"}]}""",
    )

    @Test
    fun `the notifications of an older version move over once, wherever the move is cut off`() {
        for (stop in 0..4) {
            folder.deleteRecursively()
            old = OldFile(oldValues)
            dies(stop) { it.allowList() }
            assertEquals(listOf("waits"), store().texts())
            assertEquals(listOf(BANK), store().allowList())
            assertEquals("My bank", store().capturedApps().single()["label"])
            assertEquals(emptyMap<String, Any>(), old!!.values)
            // One that came during the update is new.
            store().catchUp(listOf(post(BANK, "waits", key = "k", at = 1799999999000), post(BANK, "update")))
            assertEquals(listOf("waits", "update"), store().texts())
            store().ack(store().pending().map { it["id"] as String })
            assertEquals(emptyList<Any>(), store().texts())
        }
    }

    /** Runs [action] in a process that ends at its write number [stop]: an even one before the file is replaced, an odd one after. */
    private fun dies(stop: Int, action: (NotificationStore) -> Unit) {
        class Killed : Error()
        var writes = 0
        try {
            action(
                store { from, to ->
                    val write = writes++
                    if (write == stop / 2 && stop % 2 == 0) throw Killed()
                    moveOver(from, to)
                    if (write == stop / 2) throw Killed()
                    true
                },
            )
        } catch (_: Killed) {
        }
    }

    @Test
    fun `a process that ends in any change leaves the store before or after it`() {
        for (stop in 0..4) {
            folder.deleteRecursively()
            store().setAllowList(listOf(BANK))
            store().catchUp(emptyList())
            val waiting = post(BANK, "waits")
            val next = post(BANK, "next")
            val shade = listOf(waiting, next)
            store().receive(waiting)

            dies(stop) { it.receive(next) }
            store().catchUp(shade)
            assertEquals(listOf("waits", "next"), store().texts())

            dies(stop) { it.ack(listOf(waiting.entry.id)) }
            assertTrue(store().texts() in listOf(listOf("waits", "next"), listOf("next")))
            store().ack(listOf(waiting.entry.id))
            store().catchUp(shade)
            assertEquals(listOf("next"), store().texts())

            dies(stop) { it.setAllowList(listOf(CHAT)) }
            assertTrue(store().allowList().single() in listOf(BANK, CHAT))
            store().setAllowList(listOf(CHAT))
            assertEquals(listOf("next"), store().texts())

            dies(stop) { it.startCapture() }
            store().startCapture()
            store().receive(post("com.example.other", "sample"))
            dies(stop) { it.stopCapture() }
            store().stopCapture()
            assertFalse(File(folder, NotificationStore.KEPT).readText().contains("\"samples\":{\"com.example.other"))
        }
    }

    @Test
    fun `a write that fails changes nothing and says so`() {
        store().setAllowList(listOf(BANK))
        store().receive(post(BANK, "waits"))
        val full = store { _, _ -> false }
        try {
            full.receive(post(BANK, "next"))
            fail()
        } catch (_: IOException) {
        }
        assertEquals(listOf("waits"), store().texts())
        assertEquals(Received.QUEUED, store().receive(post(BANK, "next")))
    }

    @Test
    fun `a damaged file counts as empty`() {
        store().setAllowList(listOf(BANK))
        store().receive(post(BANK, "waits"))
        File(folder, NotificationStore.KEPT).writeText("{\"queue\":[")
        assertEquals(emptyList<Any>(), store().texts())
        assertEquals(Received.QUEUED, store().receive(post(BANK, "next")))
        assertEquals(listOf("next"), store().texts())
    }
}

class NotificationIntakeTest {
    private val later = ArrayDeque<Pair<Long, () -> Unit>>()
    private var calls = 0
    private val intake = NotificationIntake({ delay, action -> later.addLast(delay to action) }) { calls++ }
    private val taken = mutableListOf<Int>()
    private var problem: IOException? = null

    private fun add(number: Int, queued: Boolean = true, isWanted: Boolean = true) = intake.add(isWanted) {
        problem?.let { throw it }
        taken.add(number)
        queued
    }

    @Test
    fun `what the store refuses is tried again later, before what came after it`() {
        add(1)
        problem = IOException("The disk is full")
        add(2)
        add(3)
        assertEquals(listOf(1), taken)
        assertEquals(1, calls)
        assertEquals(1, later.size)
        val (first, retry) = later.removeFirst()
        retry()
        val (second, again) = later.removeFirst()
        assertTrue(second > first)
        problem = null
        again()
        assertEquals(listOf(1, 2, 3), taken)
        assertEquals(2, calls)
        assertEquals(0, later.size)
        add(4)
        assertEquals(listOf(1, 2, 3, 4), taken)
    }

    @Test
    fun `one that can't be stored at all doesn't hold up the others`() {
        intake.add(isWanted = true) { throw IllegalStateException() }
        add(1)
        assertEquals(listOf(1), taken)
        assertEquals(0, later.size)

        problem = IOException("The disk is full")
        add(2)
        problem = IOException("The disk is full")
        var tries = 0
        // Fails for now, and at the next try for good.
        intake.add(isWanted = true) { if (tries++ == 0) throw IOException() else throw IllegalStateException() }
        problem = null
        later.removeFirst().second()
        later.removeFirst().second()
        assertEquals(listOf(1, 2), taken)
        add(3)
        assertEquals(listOf(1, 2, 3), taken)
    }

    @Test
    fun `when too many wait, the ones that no source reads go first`() {
        problem = IOException("The disk is full")
        add(0)
        repeat(NotificationStore.MAX_QUEUE - 1) { add(it + 1, isWanted = false) }
        add(1000)
        problem = null
        later.removeFirst().second()
        assertEquals(NotificationStore.MAX_QUEUE, taken.size)
        assertEquals(listOf(0, 2, 3), taken.take(3))
        assertEquals(1000, taken.last())
    }

    @Test
    fun `the app is called only for something new in the queue, or when it keeps the lock`() {
        add(1, queued = false)
        assertEquals(0, calls)
        problem = LockTimeoutException(File("lock"))
        add(2, queued = false)
        assertEquals(1, calls)
    }
}
