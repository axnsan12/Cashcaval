package me.cvjd.cashcaval

import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.random.Random
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assume.assumeFalse
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

private const val APP = "com.example.bank"

/**
 * Appends a line that is on the disk when this returns, as a database would. It starts with a line break of its own,
 * because a killed process can leave the line before it unfinished.
 */
private fun File.note(line: String) = FileOutputStream(this, true).use {
    it.write("\n$line\n".toByteArray())
    it.fd.sync()
}

/** Returns the complete lines. */
private fun File.notes(): List<String> =
    if (exists()) readText().substringBeforeLast('\n', "").lines().filter { it.isNotEmpty() } else emptyList()

/** What one of the processes of [ProcessesTest] does: `<role> <folder> <argument>`. */
fun main(arguments: Array<String>) {
    val folder = File(arguments[1])
    val store = NotificationStore(File(folder, "store"), waitMillis = 10_000)
    when (arguments[0]) {
        // The listener. The test posts to the shade, and a listener that starts takes the shade first.
        "listener" -> {
            fun labelled(line: String): Labelled {
                val (number, time) = line.split(' ')
                return Labelled(NotificationEntry("key$number", APP, time.toLong(), "Paid", number)) { "Bank" }
            }
            var seen = File(folder, "shade").notes()
            store.catchUp(seen.map(::labelled))
            File(folder, "connected").note("yes")
            while (true) {
                val shade = File(folder, "shade").notes()
                for (line in shade.drop(seen.size)) store.receive(labelled(line))
                seen = shade
                Thread.sleep(1)
            }
        }
        // The app: takes the queue, writes it down, acknowledges it, and writes that down too.
        "app" -> while (true) {
            val queue = store.pending()
            if (queue.isEmpty()) {
                Thread.sleep(1)
                continue
            }
            for (entry in queue) File(folder, "taken").note(entry["text"] as String)
            store.ack(queue.map { it["id"] as String })
            File(folder, "taken").note(queue.joinToString("\n") { "acknowledged ${it["text"]}" })
            store.setAllowList(listOf(APP, "com.example.${Random.nextInt(3)}"))
        }
        "count" -> repeat(arguments[2].toInt()) {
            ProcessLock(File(folder, "lock")).withLock(60_000) {
                val counter = File(folder, "counter")
                counter.writeText("${counter.readText().toInt() + 1}")
            }
        }
        "keep" -> ProcessLock(File(folder, "lock")).withLock(10_000) {
            File(folder, "kept").note("yes")
            Thread.sleep(60_000)
        }
    }
}

/**
 * Two real processes on one store, and the kernel's own locks. They are killed the way Android does it. Windows keeps
 * a file that somebody reads from being replaced, which Android doesn't, so these tests skip it.
 */
class ProcessesTest {
    @get:Rule
    val temporary = TemporaryFolder()
    private val running = mutableListOf<Process>()

    @Before
    fun setUp() = assumeFalse(System.getProperty("os.name").startsWith("Windows"))

    @After
    fun tearDown() = running.forEach { it.destroyForcibly().waitFor() }

    private fun file(name: String) = File(temporary.root, name)

    private fun start(role: String, argument: String = ""): Process {
        val java = File(System.getProperty("java.home"), "bin/java").path
        val command = listOf(
            java, "-cp", System.getProperty("java.class.path"), "me.cvjd.cashcaval.ProcessesTestKt",
            role, temporary.root.path, argument,
        )
        return ProcessBuilder(command).inheritIO().start().also { running.add(it) }
    }

    private fun waitFor(what: String, condition: () -> Boolean) {
        val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(120)
        while (!condition()) {
            check(System.nanoTime() < end) { "$what never happened" }
            Thread.sleep(2)
        }
    }

    @Test
    fun `the lock keeps processes and their threads apart`() {
        file("counter").writeText("0")
        val processes = List(4) { start("count", "200") }
        val threads = List(4) { Thread { main(arrayOf("count", temporary.root.path, "200")) }.apply { start() } }
        threads.forEach { it.join() }
        assertEquals(List(4) { 0 }, processes.map { it.waitFor() })
        assertEquals("1600", file("counter").readText())
    }

    @Test
    fun `a lock that another process keeps has an end, and is free once that process is killed`() {
        val keeper = start("keep")
        waitFor("The lock") { file("kept").exists() }
        val lock = ProcessLock(file("lock"))
        try {
            lock.withLock(50) { throw AssertionError("Both have the lock") }
        } catch (_: LockTimeoutException) {
        }
        keeper.destroyForcibly().waitFor()
        assertEquals("free", lock.withLock(1000) { "free" })
    }

    /** Returns the notifications that the app took, in order, with the ones that it took again. */
    private fun taken() = file("taken").notes().filter { !it.startsWith("acknowledged ") }

    /**
     * Posts notifications while the two processes run, and kills the ones that [kill] names. They come in rounds that
     * fit into the queue, and a round ends when the app has taken all of it. The store drops the oldest of a longer
     * queue, and on a slow machine an app that is killed again and again falls behind by any number.
     */
    private fun post(count: Int, kill: Set<String>, random: Random) {
        val store = NotificationStore(file("store"), waitMillis = 1000)
        store.setAllowList(listOf(APP))
        var listener = start("listener")
        waitFor("The connection") { file("connected").exists() }
        var app = start("app")
        var takenBefore = 0L
        val began = System.currentTimeMillis()
        for (round in (0 until count).chunked(NotificationStore.MAX_QUEUE / 2)) {
            for (number in round) {
                file("shade").note("$number ${maxOf(System.currentTimeMillis(), began + number)}")
                Thread.sleep(random.nextLong(0, 12))
                if ("listener" in kill && random.nextInt(40) == 0) {
                    listener.destroyForcibly().waitFor()
                    listener = start("listener")
                }
                // An app that hasn't taken anything since its start has no work that a kill could cut off.
                if ("app" in kill && random.nextInt(40) == 0 && file("taken").length() > takenBefore) {
                    app.destroyForcibly().waitFor()
                    takenBefore = file("taken").length()
                    app = start("app")
                }
            }
            val posted = (0..round.last()).map { "$it" }
            try {
                waitFor("The last notification") { taken().toSet().containsAll(posted) }
            } catch (e: IllegalStateException) {
                throw AssertionError("Lost: ${posted - taken().toSet()}")
            }
            waitFor("The end of the queue") { !store.hasPending() }
        }
    }

    @Test
    fun `a listener that is killed again and again loses nothing and queues nothing twice`() {
        post(1200, kill = setOf("listener"), Random(1))
        assertEquals(1200, taken().size)
        assertEquals(emptyMap<String, Int>(), taken().groupingBy { it }.eachCount().filter { it.value > 1 })
    }

    @Test
    fun `an app that is killed again and again gets everything, and repeats only what it hadn't acknowledged`() {
        post(1200, kill = setOf("listener", "app"), Random(2))
        val acknowledged = mutableSetOf<String>()
        for (line in file("taken").notes()) {
            if (line.startsWith("acknowledged ")) acknowledged.add(line.removePrefix("acknowledged "))
            else assertFalse("$line comes again", line in acknowledged)
        }
    }

    @Test
    fun `a line that a killed process left unfinished keeps the next one whole`() {
        val log = file("log")
        appendLine(log, "one")
        FileOutputStream(log, true).use { it.write("tw".toByteArray()) }
        appendLine(log, "three")
        assertEquals("one\ntw\nthree\n", log.readText())
    }
}
