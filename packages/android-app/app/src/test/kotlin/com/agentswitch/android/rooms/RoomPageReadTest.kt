package com.agentswitch.android.rooms

import com.agentswitch.kit.api.APIEndpoint
import com.agentswitch.kit.api.APIError
import com.agentswitch.kit.api.AgentSwitchAPI
import com.agentswitch.kit.api.EndpointKind
import com.agentswitch.kit.api.FixedEndpoint
import com.agentswitch.kit.api.HTTPRequest
import com.agentswitch.kit.api.HTTPResponse
import com.agentswitch.kit.api.HTTPTransport
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import com.agentswitch.kit.storage.ResponseCache
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking

/** The room's page reads only what is new, the room whole now and then (batch2-item5.md; #2711, #2718). */
class RoomPageReadTest {
    /** A Mac that answers each read of the room by what it asks: with `after`, or whole. */
    private class Mac : HTTPTransport {
        val asked = mutableListOf<String>()
        var fails = false
        var whole: IntRange = 1..3
        var new: IntRange = IntRange.EMPTY

        override suspend fun send(request: HTTPRequest): Pair<ByteArray, HTTPResponse> {
            val query = java.net.URI(request.url).rawQuery ?: ""
            asked += query
            if (fails) throw APIError.Transport("timed out")
            val seqs = if ("after=" in query) new else whole
            val messages = seqs.joinToString(",") { """{"seq":$it,"from":"web","text":"m$it","at":1}""" }
            val body = """{"room":{"id":"r","name":"dev"},"messages":[$messages]}"""
            return body.toByteArray() to HTTPResponse(200, mapOf("Content-Type" to "application/json", "ETag" to "E${asked.size}"))
        }

        override suspend fun <T> stream(request: HTTPRequest, read: suspend (HTTPResponse, Flow<ByteArray>) -> T): T = error("no streams")
    }

    private val lan = APIEndpoint(host = "192.168.1.5", port = 4713, kind = EndpointKind.Lan)

    @Test
    fun theNewOnlyThenWholeWhenThereMayBeMoreAfterAFailureAndBackOnScreen() = runBlocking {
        val mac = Mac()
        val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = mac, token = "t")
        val model = RoomPageModel("r")
        model.refresh(api)
        assertEquals(listOf("main=1"), mac.asked)
        mac.new = 4..5
        model.refresh(api)
        assertEquals("main=1&after=3", mac.asked.last())
        assertEquals((1..5).toList(), model.allMessages.map { it.seq })
        assertEquals((1..5).toList(), model.detail?.messages?.map { it.seq })
        // Exactly as many as come at most: what the page had is let go, the room read whole at once.
        mac.new = 6..1005
        mac.whole = 1006..1205
        model.refresh(api)
        assertEquals(listOf("main=1&after=5", "main=1"), mac.asked.takeLast(2))
        assertEquals((1006..1205).toList(), model.allMessages.map { it.seq })
        // A read that failed (the connection gone): said, and the next is whole.
        mac.new = IntRange.EMPTY
        mac.fails = true
        model.refresh(api)
        assertNotNull(model.error)
        mac.fails = false
        model.refresh(api)
        assertEquals("main=1", mac.asked.last())
        assertNull(model.error)
        model.refresh(api)
        assertEquals("main=1&after=1205", mac.asked.last())
        // Back on screen: whole.
        model.readWhole()
        model.refresh(api)
        assertEquals("main=1", mac.asked.last())
        // Long gone, the last 200 all after what the page has: what lies between is not known, the page starts again.
        mac.whole = 2000..2199
        model.readWhole()
        model.refresh(api)
        assertEquals((2000..2199).toList(), model.allMessages.map { it.seq })
    }

    /** A Mac whose answers wait for their gates (by the order asked), and some come as an HTTP status. */
    private class SlowMac : HTTPTransport {
        val asked = mutableListOf<String>()
        val gates = HashMap<Int, CompletableDeferred<Unit>>()
        val status = HashMap<Int, Int>()
        val lost = HashSet<Int>()

        /** The user's own, by number: their numbers (cid). */
        val mine = HashMap<Int, String>()

        /** The room's name, as it is when each answer is written; by the order asked where it was another then. */
        var name = "dev"
        val names = HashMap<Int, String>()
        var whole: IntRange = 1..3
        var new: IntRange = IntRange.EMPTY
        var above: IntRange = IntRange.EMPTY

        fun gate(n: Int) = CompletableDeferred<Unit>().also { gates[n] = it }

        override suspend fun send(request: HTTPRequest): Pair<ByteArray, HTTPResponse> {
            val query = java.net.URI(request.url).rawQuery ?: ""
            val n = asked.size
            asked += java.net.URI(request.url).path + "?" + query
            gates[n]?.await()
            if (n in lost) throw APIError.Transport("lost")
            status[n]?.let { return """{"error":"no"}""".toByteArray() to HTTPResponse(it, mapOf("Content-Type" to "application/json")) }
            val seqs = when {
                "before=" in query -> above
                "after=" in query -> new
                else -> whole
            }
            val messages = seqs.joinToString(",") { seq ->
                mine[seq]?.let { """{"seq":$seq,"from":"you","text":"m$seq","at":1,"cid":"$it"}""" } ?: """{"seq":$seq,"from":"web","text":"m$seq","at":1}"""
            }
            val named = names[n] ?: name
            val body = if ("before=" in query) """{"messages":[$messages]}""" else """{"room":{"id":"r","name":"$named"},"messages":[$messages]}"""
            return body.toByteArray() to HTTPResponse(200, mapOf("Content-Type" to "application/json", "ETag" to "E$n"))
        }

        override suspend fun <T> stream(request: HTTPRequest, read: suspend (HTTPResponse, Flow<ByteArray>) -> T): T = error("no streams")
    }

    private fun <T> page(
        mac: SlowMac, cache: ResponseCache? = null, outbox: com.agentswitch.kit.api.RoomOutbox? = null,
        body: suspend kotlinx.coroutines.CoroutineScope.(RoomPageModel, AgentSwitchAPI) -> T,
    ): T = runBlocking {
        // As the app makes it: the same read on its way shared, reads taken in the order sent.
        val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = mac, token = "t").also {
            it.cache = cache
            it.coalescer = com.agentswitch.kit.storage.ReadCoalescer()
        }
        val scope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Unconfined)
        try { body(scope, RoomPageModel("r", outbox = outbox), api) } finally { scope.cancel() }
    }

    /** Review #2754: every message an `after` brings is kept, not only the last 200 the room stands with. */
    @Test
    fun everyNewOneIsKept() {
        val mac = SlowMac().apply { mine[4] = "aaaaaaaa1" }
        // Sent from here, its answer lost: the read that brings it, among many (before the last 200), says it is there.
        val outbox = com.agentswitch.kit.api.RoomOutbox(kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.Dispatchers.Unconfined), send = { error("not sent") })
        outbox.demo(listOf(com.agentswitch.kit.api.RoomOutgoing(cid = "aaaaaaaa1", room = "r", text = "m4", state = com.agentswitch.kit.api.RoomOutgoing.State.NotSent)))
        page(mac, outbox = outbox) { model, api ->
            model.refresh(api)
            mac.new = 4..204
            model.refresh(api)
            assertEquals((1..204).toList(), model.allMessages.map { it.seq })
            assertEquals(200, model.detail?.messages?.size)
            assertEquals(emptyList(), outbox.items.value, "the read holds it")
            mac.new = 205..1203
            model.refresh(api)
            assertEquals((1..1203).toList(), model.allMessages.map { it.seq })
        }
        // Exactly as many as come at most, the user's own among them: said to what waits before the page starts over.
        val many = SlowMac().apply { mine[4] = "bbbbbbbb2"; new = 4..1003 }
        val waiting = com.agentswitch.kit.api.RoomOutbox(kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.Dispatchers.Unconfined), send = { error("not sent") })
        waiting.demo(listOf(com.agentswitch.kit.api.RoomOutgoing(cid = "bbbbbbbb2", room = "r", text = "m4", state = com.agentswitch.kit.api.RoomOutgoing.State.NotSent)))
        page(many, outbox = waiting) { model, api ->
            model.refresh(api)
            many.whole = 1004..1203
            model.refresh(api)
            assertEquals(listOf("/rooms/r?main=1", "/rooms/r?main=1&after=3", "/rooms/r?main=1"), many.asked.map { it.substringBefore("&If") })
            assertEquals((1004..1203).toList(), model.allMessages.map { it.seq })
            assertEquals(emptyList(), waiting.items.value, "review #2777")
        }
    }

    /**
     * Review #2776: a read of the room asked while the same one is on its way, another read taken between, is its own
     * request — not the old one's answer under the new one's number.
     */
    @Test
    fun aReadOfTheRoomIsItsOwnRequest() {
        for (end in listOf(200, 404, 503)) {
            val mac = SlowMac().apply { name = "A" }
            page(mac) { model, api ->
                model.refresh(api)
                val old = mac.gate(1)
                mac.names[1] = "A"
                if (end != 200) mac.status[1] = end
                val early = launch { model.refresh(api) }
                mac.name = "B"
                model.readWhole()
                model.refresh(api)
                assertEquals("B", model.detail?.room?.name)
                // The same read as the old one: its own request, not a wait for the old one's answer.
                assertNotNull(kotlinx.coroutines.withTimeoutOrNull(5_000) { model.refresh(api) }, "$end: it waited for the old read")
                assertEquals(4, mac.asked.size, "$end: ${mac.asked}")
                old.complete(Unit)
                early.join()
                assertEquals("B", model.detail?.room?.name, "$end")
                assertEquals(false, model.gone, "$end")
                assertNull(model.error, "$end")
            }
        }
    }

    /** Review #2755, #2760: a read's failure or answer that comes after a later one's leaves the page as it is. */
    @Test
    fun aLateFailureOrAnswerLeavesThePageAsItIs() {
        val mac = SlowMac()
        page(mac) { model, api ->
            model.refresh(api)
            // An after out; the room read whole meanwhile (back on screen), and that fails.
            val after = mac.gate(1)
            mac.new = 4..5
            val early = launch { model.refresh(api) }
            mac.status[2] = 503
            model.readWhole()
            model.refresh(api)
            val failed = model.error
            assertNotNull(failed)
            after.complete(Unit)
            early.join()
            assertEquals(failed, model.error, "the late answer does not clear what the later read said")
            assertEquals((1..3).toList(), model.allMessages.map { it.seq })
            // An after out, the room read whole meanwhile and fine; the after's 404 comes then: the room is not gone.
            model.refresh(api)
            assertNull(model.error)
            val gone = mac.gate(mac.asked.size)
            mac.status[mac.asked.size] = 404
            val late = launch { model.refresh(api) }
            model.readWhole()
            model.refresh(api)
            gone.complete(Unit)
            late.join()
            assertEquals(false, model.gone)
            assertNull(model.error)
            // The same with a read lost on the way.
            val lostOne = mac.gate(mac.asked.size)
            mac.lost += mac.asked.size
            val lostLate = launch { model.refresh(api) }
            model.readWhole()
            model.refresh(api)
            lostOne.complete(Unit)
            lostLate.join()
            assertNull(model.error)
        }
    }

    /** Review #2759: what the page kept from the last time counts as read; a page above read before it started over is not its. */
    @Test
    fun aPageStartedOverTakesNothingOfBefore() {
        val folder = java.nio.file.Files.createTempDirectory("room-read").toFile()
        val cache = ResponseCache(folder)
        val kept = (1..200).joinToString(",") { """{"seq":$it,"from":"web","text":"m$it","at":1}""" }
        cache.save("""{"room":{"id":"r","name":"dev"},"messages":[$kept]}""".toByteArray(), listOf("rooms", "r"))
        val mac = SlowMac().apply { whole = 501..700 }
        page(mac, cache) { model, api ->
            model.refresh(api)
            assertEquals((501..700).toList(), model.allMessages.map { it.seq }, "no hole between 200 and 501")
            assertEquals(false, model.atBeginning)
        }
        // The page above asked, the room read whole meanwhile and started over: that page does not join it.
        val slow = SlowMac().apply { whole = 201..400; above = 1..200 }
        page(slow) { model, api ->
            model.refresh(api)
            val above = slow.gate(1)
            val older = launch { model.loadOlder(api) }
            slow.whole = 501..700
            model.readWhole()
            model.refresh(api)
            above.complete(Unit)
            older.join()
            assertEquals((501..700).toList(), model.allMessages.map { it.seq })
            assertEquals(false, model.atBeginning)
            assertEquals("/rooms/r/messages?main=1&before=201&limit=200", slow.asked[1])
        }
    }
}
