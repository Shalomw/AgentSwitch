package com.agentswitch.kit

import com.agentswitch.kit.api.*
import com.agentswitch.kit.connection.LinkHealth
import com.agentswitch.kit.storage.ReadCoalescer
import com.agentswitch.kit.storage.ResponseCache
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.runTest

/**
 * docs/app-v0.md §5 慢网络 (user #804): a page's first read kept for the next start, reads asked twice sharing one
 * request, waits that grow on a slow path. The iPhone's SlowNetworkTests.
 */
class SlowNetworkTests {
    private val lan = APIEndpoint(host = "192.168.1.5", port = 4713, kind = EndpointKind.Lan)
    private fun folder() = Files.createTempDirectory("responses").toFile()

    @Test
    fun whatIsKept() {
        assertTrue(ResponseCache.keeps(listOf("terminals"), emptyList()))
        assertTrue(ResponseCache.keeps(listOf("sessions"), listOf(URLQueryItem("limit", "100"))))
        assertTrue(ResponseCache.keeps(listOf("rooms"), emptyList()))
        assertTrue(ResponseCache.keeps(listOf("rooms", "a1b2c3d4e5"), emptyList()))
        assertTrue(ResponseCache.keeps(listOf("sessions", "codex", "s1", "record"), listOf(URLQueryItem("limit", "60"))))
        assertFalse(ResponseCache.keeps(listOf("sessions", "codex", "s1", "record"), listOf(URLQueryItem("before", "9"))), "a later page")
        assertFalse(ResponseCache.keeps(listOf("rooms", "attention"), emptyList()))
        assertFalse(ResponseCache.keeps(listOf("sessions", "search"), listOf(URLQueryItem("q", "x"))))
        assertFalse(ResponseCache.keeps(listOf("me"), emptyList()))
    }

    @Test
    fun aFirstReadIsKeptAndReadBack() = runTest {
        val transport = FakeTransport({ req, _ -> """{"terminals":[],"agents":["codex"]}""".toByteArray() to httpResponse(req.url) })
        val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = transport, token = "t")
        api.cache = ResponseCache(folder())
        assertNull(api.cached(listOf("terminals"), TerminalList.serializer()))
        api.terminals()
        val kept = assertNotNull(api.cached(listOf("terminals"), TerminalList.serializer()))
        assertEquals(listOf("codex"), kept.first.agents)
        assertTrue(System.currentTimeMillis() - kept.second < 60_000)
        api.cache?.clear()
        assertNull(api.cached(listOf("terminals"), TerminalList.serializer()))
    }

    @Test
    fun anErrorIsNotKept() = runTest {
        val transport = FakeTransport({ req, _ -> """{"error":"no"}""".toByteArray() to httpResponse(req.url, status = 500) })
        val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = transport, token = "t")
        api.cache = ResponseCache(folder())
        runCatching { api.terminals() }
        assertNull(api.cache?.load(listOf("terminals")))
    }

    @Test
    fun theSameReadAskedTwiceGoesOutOnce() = runTest {
        val transport = FakeTransport({ req, _ -> delay(150); """{"terminals":[],"agents":[]}""".toByteArray() to httpResponse(req.url) })
        val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = transport, token = "t")
        api.coalescer = ReadCoalescer()
        val a = async { api.terminals() }
        val b = async { api.terminals() }
        a.await(); b.await()
        assertEquals(1, transport.paths.count { it == "/terminals" })
        api.terminals()
        assertEquals(2, transport.paths.count { it == "/terminals" }, "one that comes after goes out again")
    }

    /** Review #2558: a read asked after the network changed (the address lent again) goes out itself, not joining the old one's. */
    @Test
    fun aReadIsNotSharedAcrossANetworkChange() = runTest {
        val transport = FakeTransport({ req, _ -> delay(150); """{"terminals":[],"agents":[]}""".toByteArray() to httpResponse(req.url) })
        var lent = lan.copy()
        val endpoints = object : EndpointProviding {
            override suspend fun endpoint() = lent
            override suspend fun reportFailure(endpoint: APIEndpoint) {}
        }
        val api = AgentSwitchAPI(endpoints = endpoints, transport = transport, token = "t")
        api.coalescer = ReadCoalescer()
        val a = async { api.terminals() }
        kotlinx.coroutines.yield()
        lent = lan.copy()
        val b = async { api.terminals() }
        a.await(); b.await()
        assertEquals(2, transport.paths.count { it == "/terminals" })
    }

    /** Review #2590, #2593: a read from the network before that comes back after a later one does not write over it — not the page's, not the cache. */
    @Test
    fun aLateAnswerFromBeforeDoesNotWriteOverALaterOne() = runTest {
        val gate = kotlinx.coroutines.CompletableDeferred<Boolean>()
        val transport = FakeTransport({ req, n ->
            if (n == 0) {
                if (!gate.await()) throw APIError.Unreachable
                """{"terminals":[],"agents":["v0"]}""".toByteArray() to httpResponse(req.url)
            } else {
                """{"terminals":[],"agents":["v1"]}""".toByteArray() to httpResponse(req.url)
            }
        })
        var lent = lan.copy()
        val endpoints = object : EndpointProviding {
            override suspend fun endpoint() = lent
            override suspend fun reportFailure(endpoint: APIEndpoint) {}
        }
        val api = AgentSwitchAPI(endpoints = endpoints, transport = transport, token = "t")
        api.coalescer = ReadCoalescer()
        api.cache = ResponseCache(folder())
        val old = async { api.terminals() }
        kotlinx.coroutines.yield()
        lent = lan.copy()
        assertEquals(listOf("v1"), api.terminals().agents)
        gate.complete(true)
        assertEquals(listOf("v1"), old.await().agents, "the late one gives the later answer")
        assertEquals(listOf("v1"), api.cached(listOf("terminals"), TerminalList.serializer())?.first?.agents, "and the cache keeps it")
        // A later read after both: its own answer, as ever.
        assertEquals(listOf("v1"), api.terminals().agents)
    }

    @Test
    fun aLateFailureFromBeforeIsTheLaterAnswer() = runTest {
        val gate = kotlinx.coroutines.CompletableDeferred<Boolean>()
        val transport = FakeTransport({ req, n ->
            if (n == 0 && !gate.await()) throw APIError.Unreachable
            """{"terminals":[],"agents":["v$n"]}""".toByteArray() to httpResponse(req.url)
        })
        var lent = lan.copy()
        val endpoints = object : EndpointProviding {
            override suspend fun endpoint() = lent
            override suspend fun reportFailure(endpoint: APIEndpoint) {}
        }
        val api = AgentSwitchAPI(endpoints = endpoints, transport = transport, token = "t")
        api.coalescer = ReadCoalescer()
        val old = async { runCatching { api.terminals() } }
        kotlinx.coroutines.yield()
        lent = lan.copy()
        assertEquals(listOf("v1"), api.terminals().agents)
        gate.complete(false)
        assertEquals(listOf("v1"), old.await().getOrThrow().agents, "not an error for the page")
    }

    private fun versioned(version: String, status: Int = 200) =
        """{"rooms":[],"v":"$version"}""".toByteArray() to HTTPResponse(status, mapOf("Content-Type" to "application/json", "ETag" to version))

    /** Review #2622 ①: a read that joins one on its way gets what that one gives, in that one's place in the order. */
    @Test
    fun aReadThatJoinsOneOnItsWayIsTakenInItsPlace() = runTest {
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
        val transport = FakeTransport({ _, n -> if (n == 0) { gate.await(); versioned("v0") } else versioned("v1") })
        val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = transport, token = "t")
        api.coalescer = ReadCoalescer()
        api.cache = ResponseCache(folder())
        val first = async { api.rooms("A") }
        kotlinx.coroutines.yield()
        assertEquals("v1", api.rooms(null)?.second)
        val third = async { api.rooms("A") }
        kotlinx.coroutines.yield()
        gate.complete(Unit)
        assertEquals("v1", first.await()?.second)
        assertEquals("v1", third.await()?.second, "it joined the first, and the first was sent before v1")
        assertEquals(2, transport.requests.size)
        assertTrue(String(api.cache!!.load(listOf("rooms"))!!.first).contains("v1"))
    }

    /** Review #2622 ②: a 304 says only that the version asked about is the one; a read that did not ask about it is not given it bare. */
    @Test
    fun aNotModifiedIsGivenOnlyToAReadOfThatVersion() = runTest {
        // What came before the 304, older: read again.
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
        val transport = FakeTransport({ req, n ->
            when (n) {
                0 -> { gate.await(); versioned("v0") }
                1 -> { assertEquals("A", req.headers["If-None-Match"]); versioned("A", status = 304) }
                else -> versioned("A")
            }
        })
        val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = transport, token = "t")
        api.coalescer = ReadCoalescer()
        val whole = async { api.rooms(null) }
        kotlinx.coroutines.yield()
        assertNull(api.rooms("A"), "unchanged for the one that asked")
        gate.complete(Unit)
        assertEquals("A", whole.await()?.second, "the version the 304 said, read whole")
        assertEquals(3, transport.requests.size)

        // The same version as the 304's: as good as it.
        val gate2 = kotlinx.coroutines.CompletableDeferred<Unit>()
        val same = FakeTransport({ _, n -> if (n == 0) { gate2.await(); versioned("A") } else versioned("A", status = 304) })
        val api2 = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = same, token = "t")
        api2.coalescer = ReadCoalescer()
        val whole2 = async { api2.rooms(null) }
        kotlinx.coroutines.yield()
        assertNull(api2.rooms("A"))
        gate2.complete(Unit)
        assertEquals("A", whole2.await()?.second)
        assertEquals(2, same.requests.size)

        // That version's whole answer known: given it.
        val gate3 = kotlinx.coroutines.CompletableDeferred<Unit>()
        val known = FakeTransport({ _, n ->
            when (n) {
                0 -> { gate3.await(); versioned("v0") }
                1 -> versioned("A")
                else -> versioned("A", status = 304)
            }
        })
        var lent = lan.copy()
        val endpoints = object : EndpointProviding {
            override suspend fun endpoint() = lent
            override suspend fun reportFailure(endpoint: APIEndpoint) {}
        }
        val api3 = AgentSwitchAPI(endpoints = endpoints, transport = known, token = "t")
        api3.coalescer = ReadCoalescer()
        val whole3 = async { api3.rooms(null) }
        kotlinx.coroutines.yield()
        lent = lan.copy()
        assertEquals("A", api3.rooms(null)?.second)
        assertNull(api3.rooms("A"))
        gate3.complete(Unit)
        assertEquals("A", whole3.await()?.second)
        assertEquals(3, known.requests.size)
    }

    /** Review #2651: a read asked once more goes to the address lent now, rebuilt; with none lent (stopped, no network), it does not go. */
    @Test
    fun aReadAskedAgainGoesWhereTheConnectionIsNow() = runTest {
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
        val transport = FakeTransport({ req, n ->
            when (n) {
                0 -> { gate.await(); versioned("v0") }
                1 -> versioned("A", status = 304)
                else -> versioned("A")
            }
        })
        val other = lan.copy(host = "192.168.1.77")
        var lent: APIEndpoint? = lan
        val endpoints = object : EndpointProviding {
            override suspend fun endpoint() = lent ?: throw APIError.Unreachable
            override suspend fun reportFailure(endpoint: APIEndpoint) {}
        }
        val api = AgentSwitchAPI(endpoints = endpoints, transport = transport, token = "t")
        api.coalescer = ReadCoalescer()
        val whole = async { api.rooms(null) }
        kotlinx.coroutines.yield()
        lent = other
        assertNull(api.rooms("A"))
        gate.complete(Unit)
        assertEquals("A", whole.await()?.second)
        assertEquals(listOf("192.168.1.5", "192.168.1.77", "192.168.1.77"), transport.requests.map { it.host })

        // Stopped meanwhile: nothing more goes out.
        val gate2 = kotlinx.coroutines.CompletableDeferred<Unit>()
        val stopped = FakeTransport({ _, n -> if (n == 0) { gate2.await(); versioned("v0") } else versioned("A", status = 304) })
        lent = lan
        val api2 = AgentSwitchAPI(endpoints = endpoints, transport = stopped, token = "t")
        api2.coalescer = ReadCoalescer()
        val whole2 = async { runCatching { api2.rooms(null) } }
        kotlinx.coroutines.yield()
        assertNull(api2.rooms("A"))
        lent = null
        gate2.complete(Unit)
        assertTrue(whole2.await().exceptionOrNull() is APIError.Unreachable)
        assertEquals(2, stopped.requests.size)
    }

    /**
     * Review #2652, #2716: asked again as often as it may be and still overtaken, a read gives nothing it knows to be
     * old: a page with a copy keeps it (unchanged), a first read is told to read again (not that nothing changed).
     */
    @Test
    fun aReadStillOvertakenAfterItsTriesLeavesThePageAsItIs() = runTest {
        // Its last try brings what is known to be old, or is lost on the way (review #2741): the same. No network
        // any more is not that: it is said.
        val lost = APIError.Transport("lost")
        for ((copy, end) in listOf<Pair<String?, APIError?>>("Z" to null, null to null, "Z" to lost, null to lost, "Z" to APIError.Unreachable)) {
            val gates = List(3) { kotlinx.coroutines.CompletableDeferred<Unit>() }
            var whole = 0
            val transport = FakeTransport({ req, _ ->
                if (req.headers["If-None-Match"] == "A") versioned("A", status = 304)
                else {
                    val n = whole++
                    gates[n].await()
                    if (end != null && n == 2) throw end
                    versioned("v0")
                }
            })
            val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = transport, token = "t")
            api.coalescer = ReadCoalescer()
            api.cache = ResponseCache(folder())
            val old = async { runCatching { api.rooms(copy) } }
            for (gate in gates) {
                kotlinx.coroutines.yield()
                assertNull(api.rooms("A"))
                gate.complete(Unit)
            }
            val got = old.await()
            if (end == APIError.Unreachable) {
                assertEquals(APIError.Unreachable, got.exceptionOrNull())
            } else if (copy != null) {
                assertNull(got.getOrThrow(), "unchanged: the page keeps what it has ($end)")
            } else {
                assertTrue(got.exceptionOrNull() is APIError.Transport, "a first read has nothing to keep: $got ($end)")
            }
            assertEquals(6, transport.requests.size)
            assertNull(api.cache!!.load(listOf("rooms")), "nor is v0 kept")
        }
    }

    /** Review #2716: a page with a copy, read whole after a 304 (#2655) and overtaken still, keeps its copy. */
    @Test
    fun aPageWithACopyKeepsItWhenItsWholeReadIsOvertakenToo() = runTest {
        val gates = mapOf(0 to kotlinx.coroutines.CompletableDeferred<Unit>(), 1 to kotlinx.coroutines.CompletableDeferred(),
            2 to kotlinx.coroutines.CompletableDeferred(), 5 to kotlinx.coroutines.CompletableDeferred())
        val transport = FakeTransport({ req, n ->
            gates[n]?.await()
            when (n) {
                0 -> versioned("B")
                1 -> versioned("A", status = 304)
                2, 5 -> { assertNull(req.headers["If-None-Match"], "read whole"); versioned("D") }
                3 -> """{"rooms":[]}""".toByteArray() to HTTPResponse(200, mapOf("Content-Type" to "application/json"))
                else -> versioned("C", status = 304)
            }
        })
        val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = transport, token = "t")
        api.coalescer = ReadCoalescer()
        val other = async { api.rooms(null) }
        kotlinx.coroutines.yield()
        val page = async { runCatching { api.rooms("A") } }
        kotlinx.coroutines.yield()
        gates.getValue(0).complete(Unit)
        other.await()
        gates.getValue(1).complete(Unit)
        kotlinx.coroutines.yield()
        // Read whole now (B came whole meanwhile); others' reads overtake it, and again.
        api.rooms(null)
        assertNull(api.rooms("C"))
        gates.getValue(2).complete(Unit)
        kotlinx.coroutines.yield()
        assertNull(api.rooms("C"))
        gates.getValue(5).complete(Unit)
        assertNull(page.await().getOrThrow(), "it keeps what it has")
        assertEquals(7, transport.requests.size)
    }

    /** Review #2655: a 304 that comes after another version came whole says the version asked about is the one again: read whole. */
    @Test
    fun aNotModifiedAfterAnotherVersionIsReadWhole() = runTest {
        val gates = List(2) { kotlinx.coroutines.CompletableDeferred<Unit>() }
        val transport = FakeTransport({ req, n ->
            when (n) {
                0 -> { gates[0].await(); versioned("B") }
                1 -> { gates[1].await(); versioned("A", status = 304) }
                else -> { assertNull(req.headers["If-None-Match"], "read whole"); versioned("A") }
            }
        })
        var lent = lan.copy()
        val endpoints = object : EndpointProviding {
            override suspend fun endpoint() = lent
            override suspend fun reportFailure(endpoint: APIEndpoint) {}
        }
        val api = AgentSwitchAPI(endpoints = endpoints, transport = transport, token = "t")
        api.coalescer = ReadCoalescer()
        api.cache = ResponseCache(folder())
        val first = async { api.rooms("A") }
        kotlinx.coroutines.yield()
        lent = lan.copy()
        val second = async { api.rooms("A") }
        kotlinx.coroutines.yield()
        gates[0].complete(Unit)
        assertEquals("B", first.await()?.second)
        gates[1].complete(Unit)
        assertEquals("A", second.await()?.second, "not null: the page has B by now")
        assertEquals(3, transport.requests.size)
        assertTrue(String(api.cache!!.load(listOf("rooms"))!!.first).contains("\"A\""))
    }

    /** Review #2623: what holds a late answer back is kept while it is out, however much else is read meanwhile — and not after. */
    @Test
    fun aLateAnswerIsHeldBackHoweverMuchElseIsRead() = runTest {
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
        val transport = FakeTransport({ req, n ->
            if (n == 0) { gate.await(); versioned("v0") } else if (req.path == "/rooms") versioned("v1") else """{}""".toByteArray() to httpResponse(req.url)
        })
        var lent = lan.copy()
        val endpoints = object : EndpointProviding {
            override suspend fun endpoint() = lent
            override suspend fun reportFailure(endpoint: APIEndpoint) {}
        }
        val coalescer = ReadCoalescer()
        val api = AgentSwitchAPI(endpoints = endpoints, transport = transport, token = "t")
        api.coalescer = coalescer
        api.cache = ResponseCache(folder())
        val old = async { api.rooms(null) }
        kotlinx.coroutines.yield()
        lent = lan.copy()
        assertEquals("v1", api.rooms(null)?.second)
        repeat(60) { api.exchange("GET", listOf("rooms", "r$it"), emptyList(), null) }
        gate.complete(Unit)
        assertEquals("v1", old.await()?.second)
        assertTrue(String(api.cache!!.load(listOf("rooms"))!!.first).contains("v1"))
        assertEquals(0, coalescer.known, "nothing kept once no read is out")
    }

    /** Review #2624: a folder named `/docs&hidden=1` is not `/docs` with hidden ones; each read is its own thing. */
    @Test
    fun readsOfThingsWrittenAlikeAreNotMixedUp() = runTest {
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
        val transport = FakeTransport({ req, n ->
            if (n == 0) gate.await()
            val path = req.query!!.split("&").first { it.startsWith("path=") }.removePrefix("path=").let { java.net.URLDecoder.decode(it, "UTF-8") }
            """{"path":${kotlinx.serialization.json.JsonPrimitive(path)},"parent":"/","home":"/Users/me","entries":[]}""".toByteArray() to httpResponse(req.url)
        })
        val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = transport, token = "t")
        api.coalescer = ReadCoalescer()
        val odd = async { api.folder("/docs&hidden=1", hidden = false, etag = null) }
        kotlinx.coroutines.yield()
        assertEquals("/docs", api.folder("/docs", hidden = true, etag = null)?.folder?.path)
        gate.complete(Unit)
        assertEquals("/docs&hidden=1", odd.await()?.folder?.path)
    }

    @Test
    fun aRequestWaitsAsLongAsThePathNeeds() = runTest {
        val slowPath = object : EndpointProviding {
            override suspend fun endpoint() = lan
            override suspend fun reportFailure(endpoint: APIEndpoint) {}
            override suspend fun timeout(base: Duration): Duration = base * 2
        }
        val transport = FakeTransport({ req, _ -> """{"terminals":[],"agents":[]}""".toByteArray() to httpResponse(req.url) })
        AgentSwitchAPI(endpoints = slowPath, transport = transport, token = "t").terminals()
        assertEquals(30.seconds, transport.requests.first().timeout)
    }
}

class LinkHealthTests {
    @Test
    fun timeoutsGrowWithTheRoundTripAndStopAtAMinute() {
        assertEquals(15.seconds, LinkHealth().timeout(15.seconds), "nothing known: the base")
        assertEquals(15.seconds, LinkHealth(rtt = 0.05).timeout(15.seconds))
        assertEquals(20.seconds, LinkHealth(rtt = 2.5).timeout(15.seconds), "eight round trips")
        assertEquals(60.seconds, LinkHealth(rtt = 20.0).timeout(15.seconds))
        assertEquals(100.seconds, LinkHealth(rtt = 20.0).timeout(100.seconds), "a longer base stays")
    }

    @Test
    fun givenUpAfterThreeInARowOrFortyFiveSeconds() {
        val t = 1_000_000L
        var h = LinkHealth()
        h.failed(t).let { (n, drop) -> h = n; assertFalse(drop) }
        h.failed(t + 1_000).let { (n, drop) -> h = n; assertFalse(drop) }
        assertTrue(h.failed(t + 2_000).second)
        val (once, first) = LinkHealth().failed(t)
        assertFalse(first)
        assertTrue(once.failed(t + 46_000).second, "failing for longer than 45 s")
    }

    @Test
    fun slowWhileFailingOrWhenAnswersTakeLong() {
        var h = LinkHealth()
        assertFalse(h.slow)
        h = h.answered(2.0)
        assertTrue(h.slow)
        repeat(10) { h = h.answered(0.05) }
        assertFalse(h.slow)
        h = h.failed().first
        assertTrue(h.slow)
    }
}
