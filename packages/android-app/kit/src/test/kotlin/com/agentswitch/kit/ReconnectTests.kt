package com.agentswitch.kit

import com.agentswitch.kit.api.*
import com.agentswitch.kit.connection.*
import com.agentswitch.kit.pairing.*
import kotlin.test.*
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.produceIn
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest

/**
 * Connecting and coming back as Telegram and WeChat do (user #2488, connection-2476 plan §1–3, agreed with the iPhone
 * #2496, #2500): the line's words and when it shows them, the retries' pace, nothing tried without a network, another
 * network keeping the address in use, the count starting over in front.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ReconnectTests {
    private val book = PairingPayload.sample().addressBook
    private val lan = APIEndpoint(host = "192.168.1.5", port = 4713, kind = EndpointKind.Lan)
    private val tailnet = APIEndpoint(host = "100.101.102.103", port = 4713, kind = EndpointKind.Tailnet)
    private val wifi = NetworkPathSnapshot(satisfied = true, interfaces = listOf("wifi:wlan0"))
    private val cellular = NetworkPathSnapshot(satisfied = true, interfaces = listOf("cellular:rmnet0"))
    private val none = NetworkPathSnapshot(satisfied = false, interfaces = emptyList())

    /** Probe outcomes by host, the virtual time of each probe, and /healthz (no token) answered apart from a selection's. */
    private class TimedProber(val scope: TestScope, outcomes: Map<String, ProbeOutcome>) : EndpointProber {
        val outcomes = java.util.concurrent.ConcurrentHashMap(outcomes)
        val checks = java.util.concurrent.ConcurrentHashMap<String, ProbeOutcome>()
        val times = java.util.Collections.synchronizedList(mutableListOf<Long>())
        override suspend fun probe(endpoint: APIEndpoint, token: String?): ProbeOutcome {
            times.add(scope.testScheduler.currentTime)
            if (token == null) checks[endpoint.host]?.let { return it }
            return outcomes[endpoint.host] ?: ProbeOutcome.Unreachable("no route")
        }

        /** When each selection began: probes closer together than 100 ms are one selection's. */
        fun selections(): List<Long> = synchronized(times) { times.toList() }.fold(mutableListOf()) { acc, t ->
            if (acc.isEmpty() || t - acc.last() > 100) acc.add(t)
            acc
        }
    }

    private fun TestScope.manager(prober: EndpointProber, random: Double = 0.5): ConnectionManager =
        ConnectionManager(book = book, token = "t", discovery = null, prober = prober, settleDelay = 10.milliseconds,
            scope = backgroundScope, random = { random })

    // MARK: - the pace

    @Test
    fun retriesComeAfterOneOneTwoFourThenEightSecondsGiveOrTakeAFifth() {
        val schedule = RetrySchedule.standard
        assertEquals(listOf(1.seconds, 1.seconds, 2.seconds, 4.seconds, 8.seconds, 8.seconds, 8.seconds), (1..7).map { schedule.delay(it, random = 0.5) })
        assertEquals(800.milliseconds, schedule.delay(1, random = 0.0))
        assertEquals(9600.milliseconds, schedule.delay(9, random = 1.0))
        assertEquals(kotlin.time.Duration.ZERO, schedule.delay(0, random = 0.9), "the first try is at once")
        repeat(200) {
            val d = schedule.delay(6)
            assertTrue(d >= 6400.milliseconds && d <= 9600.milliseconds, "$d")
        }
    }

    @Test
    fun aMacThatDoesNotAnswerIsLookedForAtOnceThenAfterOneOneTwoFourAndEightSeconds() = runTest {
        val prober = TimedProber(this, emptyMap())
        val manager = manager(prober)
        runCatching { manager.endpoint() }
        advanceTimeBy(40_000)
        runCurrent()
        val at = prober.selections()
        assertEquals(listOf(0L, 1_000, 2_000, 4_000, 8_000, 16_000, 24_000, 32_000, 40_000), at.take(9))
        manager.stop()
    }

    // MARK: - no network

    @Test
    fun withoutANetworkNothingIsTriedAndItIsTriedTheMomentOneComes() = runTest {
        val prober = TimedProber(this, mapOf(lan.host to ProbeOutcome.Ok))
        val manager = manager(prober)
        val paths = ScriptedPaths()
        manager.startMonitoring(paths)
        val signals = manager.signals().produceIn(backgroundScope)
        assertEquals(LinkSignals(), signals.receive())
        paths.emit(none)
        runCurrent()
        assertEquals(LinkSignals(offline = true), signals.receive())
        assertEquals(APIError.Unreachable, assertFailsWith<APIError> { manager.endpoint() })
        advanceTimeBy(60_000)
        runCurrent()
        assertTrue(prober.times.isEmpty(), "no selection without a network: ${prober.times}")

        paths.emit(wifi)
        runCurrent()
        assertEquals(listOf(60_000L), prober.selections(), "at once")
        assertEquals(ConnectionState.Connected(lan), manager.current)
        manager.stop()
    }

    @Test
    fun aNetworkLostStopsTheRetriesAndOneBackStartsTheCountOver() = runTest {
        val prober = TimedProber(this, emptyMap())
        val manager = manager(prober)
        val paths = ScriptedPaths()
        manager.startMonitoring(paths)
        paths.emit(wifi)
        runCatching { manager.endpoint() }
        advanceTimeBy(8_500)    // tries at 0, 1, 2, 4, 8 s: the next is due 8 s on
        runCurrent()
        assertEquals(listOf(0L, 1_000, 2_000, 4_000, 8_000), prober.selections())
        paths.emit(none)
        advanceTimeBy(30_000)
        runCurrent()
        assertEquals(5, prober.selections().size, "nothing while there is no network")
        paths.emit(cellular)
        runCurrent()
        advanceTimeBy(1_500)
        runCurrent()
        // At once when it comes, then 1 s after: counted from nothing, not 8 s on.
        assertEquals(listOf(38_500L, 39_500), prober.selections().drop(5))
        manager.stop()
    }

    // MARK: - another network

    @Test
    fun anotherNetworkKeepsTheAddressInUseWhileOneIsLookedFor() = runTest {
        val prober = TimedProber(this, mapOf(lan.host to ProbeOutcome.Ok, tailnet.host to ProbeOutcome.Ok))
        val manager = manager(prober)
        val paths = ScriptedPaths()
        manager.startMonitoring(paths)
        paths.emit(wifi)
        assertEquals(lan, manager.endpoint())
        val states = manager.states().produceIn(backgroundScope)
        assertEquals(ConnectionState.Connected(lan), states.receive())
        val before = prober.times.size

        paths.emit(cellular)
        runCurrent()
        assertEquals(lan, manager.endpoint(), "still in use while the new network settles")
        advanceTimeBy(1_000)
        runCurrent()
        assertTrue(prober.times.size > before, "looked for again")
        assertEquals(ConnectionState.Connected(lan), manager.current)
        val next = states.tryReceive()
        assertTrue(next.isFailure, "no Selecting, no change: $next")
        manager.stop()
    }

    @Test
    fun anotherNetworkLetsTheAddressGoOnlyOnceItNoLongerAnswers() = runTest {
        val prober = TimedProber(this, mapOf(lan.host to ProbeOutcome.Ok))
        val manager = manager(prober)
        val paths = ScriptedPaths()
        manager.startMonitoring(paths)
        paths.emit(wifi)
        assertEquals(lan, manager.endpoint())

        // None answers a selection, but the one in use still answers /healthz: kept.
        prober.outcomes[lan.host] = ProbeOutcome.Unreachable("busy")
        prober.checks[lan.host] = ProbeOutcome.Ok
        paths.emit(cellular)
        advanceTimeBy(1_000)
        runCurrent()
        assertEquals(ConnectionState.Connected(lan), manager.current)

        // Then it does not either: let go, and looked for again in a second.
        prober.checks[lan.host] = ProbeOutcome.Unreachable("gone")
        val states = manager.states().produceIn(backgroundScope)
        assertEquals(ConnectionState.Connected(lan), states.receive())
        paths.emit(wifi)
        advanceTimeBy(100)
        runCurrent()
        assertEquals(ConnectionState.Unreachable, states.receive(), "straight to Unreachable, never Selecting while it was kept")
        manager.stop()
    }

    // MARK: - in front, behind

    @Test
    fun backInFrontTheCountStartsOverAndTheMacIsLookedForAtOnce() = runTest {
        val prober = TimedProber(this, emptyMap())
        val manager = manager(prober)
        runCatching { manager.endpoint() }
        advanceTimeBy(8_500)
        runCurrent()
        assertEquals(5, prober.selections().size)    // next one due at 16 s
        manager.leave()
        advanceTimeBy(20_000)
        runCurrent()
        assertEquals(5, prober.selections().size, "behind: no retries of its own")
        manager.verify()
        advanceTimeBy(1_500)
        runCurrent()
        assertEquals(listOf(28_500L, 29_500), prober.selections().drop(5), "at once, then 1 s after")
        manager.stop()
    }

    @Test
    fun behindAReadLooksForTheMacItself() = runTest {
        val prober = TimedProber(this, emptyMap())
        val manager = manager(prober)
        manager.leave()
        runCatching { manager.endpoint() }
        advanceTimeBy(30_000)
        runCurrent()
        assertEquals(1, prober.selections().size, "no retries behind")
        prober.outcomes[lan.host] = ProbeOutcome.Ok
        assertEquals(lan, manager.endpoint(), "a read made behind (Follow in Background) starts one")
        manager.stop()
    }

    // MARK: - Updating

    @Test
    fun updatingUntilSomethingAnswersOnTheAddressJustChosen() = runTest {
        val prober = TimedProber(this, mapOf(lan.host to ProbeOutcome.Ok))
        val manager = manager(prober)
        val signals = manager.signals().produceIn(backgroundScope)
        assertEquals(LinkSignals(), signals.receive())
        manager.endpoint()
        assertEquals(LinkSignals(updating = true), signals.receive())
        manager.reportAnswer(lan, 0.05)
        assertEquals(LinkSignals(), signals.receive())
        // Back in front, checked: Updating until the pages' reads answer again.
        manager.verify()
        assertEquals(LinkSignals(updating = true), signals.receive())
        manager.reportAnswer(lan, 0.05)
        assertEquals(LinkSignals(), signals.receive())
        manager.stop()
    }

    // MARK: - the line

    @Test
    fun theLineSaysWhatIsSeenToOnlyAfterASecondCountedFromWhenThingsStoppedBeingWell() {
        val up = ConnectionPhase.Connected(lan)
        var line = ConnectionLine().after(up, now = 0)
        assertFalse(line.shows(up, now = 0))
        line = line.after(ConnectionPhase.Connecting, now = 1_000)
        assertFalse(line.shows(ConnectionPhase.Connecting, now = 1_600), "a blip says nothing")
        assertEquals(400, line.due(ConnectionPhase.Connecting, now = 1_600))
        // Connecting 0.6 s then Updating: the second is counted from the first (#2500), not again.
        line = line.after(ConnectionPhase.Updating(lan), now = 1_600)
        assertFalse(line.shows(ConnectionPhase.Updating(lan), now = 1_900))
        assertTrue(line.shows(ConnectionPhase.Updating(lan), now = 2_000))
        assertNull(line.due(ConnectionPhase.Updating(lan), now = 2_000))
        // Well again: gone at once, and a new blip waits its own second.
        line = line.after(up, now = 2_100)
        assertFalse(line.shows(up, now = 2_100))
        line = line.after(ConnectionPhase.WaitingForNetwork, now = 3_000)
        assertFalse(line.shows(ConnectionPhase.WaitingForNetwork, now = 3_500))
        assertTrue(line.shows(ConnectionPhase.WaitingForNetwork, now = 4_000))
        // What needs the user: at once.
        for (phase in listOf(ConnectionPhase.Lost, ConnectionPhase.Unpaired, ConnectionPhase.CertificateChanged)) {
            val fresh = ConnectionLine().after(phase, now = 10_000)
            assertTrue(fresh.shows(phase, now = 10_000), "$phase")
            assertNull(fresh.due(phase, now = 10_000))
        }
        // Slow is well: not on the line.
        assertFalse(ConnectionLine().after(ConnectionPhase.Slow(lan), now = 0).shows(ConnectionPhase.Slow(lan), now = 5_000))
    }

    @Test
    fun noNetworkComesFirstAndUpdatingAndSlowAreSaidOnlyWhenConnected() {
        val progress = ConnectionProgress().after(ConnectionState.Connected(lan), at = 0)
        val offline = LinkSignals(offline = true)
        assertEquals(ConnectionPhase.WaitingForNetwork, progress.phase(ConnectionState.Connected(lan), offline))
        assertEquals(ConnectionPhase.WaitingForNetwork, progress.phase(ConnectionState.Unreachable, offline))
        assertEquals(ConnectionPhase.WaitingForNetwork, progress.phase(ConnectionState.Selecting, LinkSignals(offline = true, updating = true)))
        assertEquals(ConnectionPhase.Unpaired, progress.phase(ConnectionState.Unauthorized, offline), "what needs the user still says so")
        assertEquals(ConnectionPhase.CertificateChanged, progress.phase(ConnectionState.PinMismatch(seen = null), offline))
        assertEquals(ConnectionPhase.Updating(lan), progress.phase(ConnectionState.Connected(lan), LinkSignals(updating = true, slow = true)))
        assertEquals(ConnectionPhase.Slow(lan), progress.phase(ConnectionState.Connected(lan), LinkSignals(slow = true)))
        assertTrue(ConnectionPhase.Slow(lan).isWell)
        // Six minutes without a network and then one: Connecting, not Mac Not Found at the first failure.
        val long = progress.after(ConnectionState.Unreachable, at = 0)
        val later = ConnectionProgress.lostAfter.inWholeMilliseconds + 1
        assertEquals(ConnectionPhase.Lost, long.phase(ConnectionState.Unreachable, now = later))
        assertEquals(ConnectionPhase.Connecting, long.online().after(ConnectionState.Unreachable, at = later).phase(ConnectionState.Unreachable, now = later))
    }
}
