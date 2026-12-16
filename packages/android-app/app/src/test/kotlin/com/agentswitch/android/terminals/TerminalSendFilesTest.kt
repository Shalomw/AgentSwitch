package com.agentswitch.android.terminals

import com.agentswitch.kit.api.APIEndpoint
import com.agentswitch.kit.api.AgentSwitchAPI
import com.agentswitch.kit.api.EndpointKind
import com.agentswitch.kit.api.FixedEndpoint
import com.agentswitch.kit.api.HTTPRequest
import com.agentswitch.kit.api.HTTPResponse
import com.agentswitch.kit.api.HTTPTransport
import com.agentswitch.kit.api.MacPick
import com.agentswitch.kit.api.TerminalEvent
import com.agentswitch.kit.api.TerminalInfo
import com.agentswitch.kit.api.TerminalStatus
import java.util.Collections
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout

/**
 * A terminal's reply and its files, in the three orders review #3175, #3179 and #3181 found (lead #3182): while a reply
 * is on its way the box takes no file and says so, and takes them again once it went; while files are read no reply goes.
 * The keyboard, a long press and `+` all come through `whileReading`, or `addMacFiles` for the Mac's.
 */
class TerminalSendFilesTest {
    /** A Mac whose replies wait for `gate`; the stream never says anything. */
    private class Mac : HTTPTransport {
        val asked: MutableList<String> = Collections.synchronizedList(mutableListOf())
        val bodies: MutableList<String> = Collections.synchronizedList(mutableListOf())
        val gate = CompletableDeferred<Unit>()
        /** `DELETE /terminals/t1` fails (the Mac says no). */
        var closeFails = false

        override suspend fun send(request: HTTPRequest): Pair<ByteArray, HTTPResponse> {
            val path = request.url.substringAfter(":4713").substringBefore("?")
            if (path.endsWith("/commands")) return """{"commands":[]}""".toByteArray() to HTTPResponse(200, mapOf("Content-Type" to "application/json"))
            asked += request.method + " " + path
            if (request.method == "DELETE") {
                return if (closeFails) """{"error":"no"}""".toByteArray() to HTTPResponse(500, mapOf("Content-Type" to "application/json"))
                else """{"ok":true}""".toByteArray() to HTTPResponse(200, mapOf("Content-Type" to "application/json"))
            }
            bodies += request.body?.decodeToString() ?: ""
            gate.await()
            return """{"sealed":0,"attached":1}""".toByteArray() to HTTPResponse(200, mapOf("Content-Type" to "application/json"))
        }

        override suspend fun <T> stream(request: HTTPRequest, read: suspend (HTTPResponse, Flow<ByteArray>) -> T): T = awaitCancellation()
    }

    private val terminal = TerminalInfo(id = "t1", harness = "claude", cwd = "/tmp/demo", name = "demo", status = TerminalStatus.Idle, createdAt = 0, lastOutputAt = 0)
    private val a = MacPick("/tmp/demo/a.txt", isFolder = false)
    private val b = MacPick("/tmp/demo/b.txt", isFolder = false)

    /** A page on a Mac that holds every reply until `mac.gate` opens. */
    private fun withPage(test: suspend CoroutineScope.(Mac, TerminalPageModel) -> Unit) = runBlocking {
        val mac = Mac()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        // A reply's files are kept while the app runs (ReplyDrafts): none from another test.
        ReplyDrafts.forget(terminal.id)
        try {
            withTimeout(5_000) {
                val api = AgentSwitchAPI(endpoints = FixedEndpoint(APIEndpoint(host = "192.168.1.5", port = 4713, kind = EndpointKind.Lan)), transport = mac, token = "tok")
                val page = TerminalPageModel(terminal, 12f, showsScreen = false, screenId = "phone-test", scope = scope)
                page.start(api, null)
                test(mac, page)
            }
        } finally {
            scope.cancel()
            ReplyDrafts.forget(terminal.id)
        }
    }

    /** Review #3175: a picture given while the reply goes is refused and said, not lost later; after, it is taken. */
    @Test
    fun aPictureGivenWhileTheReplyGoesIsRefusedAndTakenOnceItWent() = withPage { mac, page ->
        val first = page.addMacFiles(listOf(a)).single()
        val going = async(start = CoroutineStart.UNDISPATCHED) { page.send("看 $first", sealed = false) }
        assertEquals(listOf("POST /terminals/t1/input"), mac.asked.toList())
        assertTrue(page.sending)

        // The keyboard's or a long press's picture, `+` › Paste Image: not read, said.
        var read = false
        assertEquals("正在发送，稍后再粘", page.whileReading { read = true; page.addMacFiles(listOf(b)) })
        assertFalse(read)
        assertEquals(0, page.reading)
        // `+` › Files on Mac, or one handed over: not added either.
        assertEquals(emptyList<String>(), page.addMacFiles(listOf(b)))
        assertEquals("正在发送，稍后再粘", page.refusal())
        assertEquals(listOf("a.txt"), page.draftFiles.map { it.name })
        // Nor does a second reply go.
        assertFalse(page.send("again", sealed = false))
        assertEquals(1, mac.asked.size)

        mac.gate.complete(Unit)
        assertTrue(going.await())
        assertTrue(page.draftFiles.isEmpty())
        assertNull(page.refusal())

        // Once it went, the same picture is taken, and the next reply carries it.
        var second = ""
        assertNull(page.whileReading { second = page.addMacFiles(listOf(b)).single() })
        assertEquals("[File #1]", second)
        assertTrue(page.send("再看 $second", sealed = false))
        assertTrue("/tmp/demo/b.txt" in mac.bodies[1] && "/tmp/demo/a.txt" !in mac.bodies[1], mac.bodies[1])
    }

    /** Review #3179: Send asked while a picture is still read sends nothing; once it is in, the reply goes with it. */
    @Test
    fun nothingGoesWhileAPictureIsStillRead() = withPage { mac, page ->
        mac.gate.complete(Unit)
        val first = page.addMacFiles(listOf(a)).single()
        val done = CompletableDeferred<Unit>()
        var second = ""
        val reading = async(start = CoroutineStart.UNDISPATCHED) { page.whileReading { done.await(); second = page.addMacFiles(listOf(b)).single() } }
        assertEquals(1, page.reading)
        assertFalse(page.send("看 $first", sealed = false))
        assertTrue(mac.asked.isEmpty())
        assertFalse(page.sending)

        done.complete(Unit)
        assertNull(reading.await())
        assertEquals(0, page.reading)
        assertTrue(page.send("看 $first $second", sealed = false))
        assertTrue("/tmp/demo/a.txt" in mac.bodies[0] && "/tmp/demo/b.txt" in mac.bodies[0], mac.bodies[0])

        // A read that fails stops counting.
        runCatching { page.whileReading { error("unreadable") } }
        assertEquals(0, page.reading)
    }

    /**
     * Review #3253: a command sent from a menu (`/model`) takes no file, and the reply being written keeps its own, also
     * when the page is opened again; the reply then goes with them.
     */
    @Test
    fun aCommandLeavesTheReplysFiles() = withPage { mac, page ->
        mac.gate.complete(Unit)
        val first = page.addMacFiles(listOf(a)).single()
        assertTrue(page.send("/model", sealed = false))
        assertEquals(listOf("a.txt"), page.draftFiles.map { it.name })
        assertEquals(listOf("a.txt"), ReplyDrafts.files[terminal.id].orEmpty().map { it.name })
        assertTrue(page.send("看 $first", sealed = false))
        assertTrue("/tmp/demo/a.txt" in mac.bodies[1], mac.bodies[1])
        assertTrue(page.draftFiles.isEmpty())
        assertNull(ReplyDrafts.files[terminal.id])
    }

    /** Review #3252: the terminal closed from its page, what was kept for its reply goes; not when closing failed. */
    @Test
    fun aClosedTerminalKeepsNoReply() = withPage { mac, page ->
        page.addMacFiles(listOf(a))
        ReplyDrafts.text[terminal.id] = "看 [File #1]"
        mac.closeFails = true
        assertFalse(page.close())
        assertEquals(listOf("a.txt"), ReplyDrafts.files[terminal.id].orEmpty().map { it.name })
        assertEquals("看 [File #1]", ReplyDrafts.text[terminal.id])
        // Not closed: what is written on is kept as before.
        page.keepReplyText("看 [File #1] 再")
        assertEquals("看 [File #1] 再", ReplyDrafts.text[terminal.id])
        mac.closeFails = false
        assertTrue(page.close())
        assertNull(ReplyDrafts.files[terminal.id])
        assertNull(ReplyDrafts.text[terminal.id])
    }

    /**
     * Review #3284: a command still on its way when the terminal is closed, or the Mac says it was removed, lands after;
     * nothing of the page, which lingers as it leaves, writes the kept reply back: the files, the words, a file picked late.
     */
    @Test
    fun nothingWritesTheReplyBackOnceTheTerminalEnded() = withPage { mac, page ->
        page.addMacFiles(listOf(a))
        page.keepReplyText("看 [File #1]")
        val going = async(start = CoroutineStart.UNDISPATCHED) { page.send("/model", sealed = false) }
        assertTrue(page.sending)
        assertTrue(page.close())
        assertNull(ReplyDrafts.files[terminal.id])
        assertNull(ReplyDrafts.text[terminal.id])

        mac.gate.complete(Unit)
        assertTrue(going.await())
        assertEquals(listOf("a.txt"), page.draftFiles.map { it.name })
        page.keepReplyText("看 [File #1] 再")
        page.addMacFiles(listOf(b))
        assertNull(ReplyDrafts.files[terminal.id])
        assertNull(ReplyDrafts.text[terminal.id])
    }

    @Test
    fun nothingWritesTheReplyBackOnceTheMacRemovedIt() = withPage { mac, page ->
        page.addMacFiles(listOf(a))
        page.keepReplyText("看 [File #1]")
        val going = async(start = CoroutineStart.UNDISPATCHED) { page.send("/model", sealed = false) }
        page.handle(TerminalEvent.Removed)
        assertTrue(page.removed)
        assertNull(ReplyDrafts.files[terminal.id])
        assertNull(ReplyDrafts.text[terminal.id])

        mac.gate.complete(Unit)
        assertTrue(going.await())
        page.keepReplyText("看 [File #1] 再")
        page.addMacFiles(listOf(b))
        assertNull(ReplyDrafts.files[terminal.id])
        assertNull(ReplyDrafts.text[terminal.id])
    }

    /**
     * Review #3181: the reply's file taken out (×) while it goes, then another given, which would get the same
     * `[File #1]`: refused and said; once the reply went it is taken as `[File #1]` and goes with the next.
     */
    @Test
    fun aFileTakenOutAndAnotherGivenWhileTheReplyGoes() = withPage { mac, page ->
        val first = page.addMacFiles(listOf(a)).single()
        val going = async(start = CoroutineStart.UNDISPATCHED) { page.send("看 $first", sealed = false) }
        assertTrue(page.sending)
        // × on a's chip: its placeholder leaves the box, and the box says so.
        page.keepDraftFiles("看 ")
        assertTrue(page.draftFiles.isEmpty())
        var read = false
        assertEquals("正在发送，稍后再粘", page.whileReading { read = true; page.addMacFiles(listOf(b)) })
        assertFalse(read)
        assertTrue(page.draftFiles.isEmpty())

        mac.gate.complete(Unit)
        assertTrue(going.await())
        assertTrue("/tmp/demo/a.txt" in mac.bodies[0], mac.bodies[0])

        var second = ""
        assertNull(page.whileReading { second = page.addMacFiles(listOf(b)).single() })
        assertEquals("[File #1]", second)
        assertEquals(listOf("b.txt"), page.draftFiles.map { it.name })
        assertTrue(page.send("看 $second", sealed = false))
        assertTrue("/tmp/demo/b.txt" in mac.bodies[1], mac.bodies[1])
        assertTrue(page.draftFiles.isEmpty())
    }
}
