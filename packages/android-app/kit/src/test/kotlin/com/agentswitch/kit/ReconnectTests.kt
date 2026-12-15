package com.agentswitch.kit

import com.agentswitch.kit.api.*
import com.agentswitch.kit.connection.*
import com.agentswitch.kit.pairing.*
import kotlin.test.*
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.produceIn
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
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

        /** When each `/healthz` alone (no token: a check, not a selection) was asked. */
        val healthz = java.util.Collections.synchronizedList(mutableListOf<Long>())

        /** How long each probe takes (virtual milliseconds). */
        @Volatile var takes = 0L
        override suspend fun probe(endpoint: APIEndpoint, token: String?): ProbeOutcome {
            times.add(scope.testScheduler.currentTime)
            if (token == null) healthz.add(scope.testScheduler.currentTime)
            // What the Mac would say when asked, however long the answer takes to come.
            val outcome = (if (token == null) checks[endpoint.host] else null) ?: outcomes[endpoint.host] ?: ProbeOutcome.Unreachable("no route")
            if (takes > 0) kotlinx.coroutines.delay(takes)
            return outcome
        }

        /** When each selection began: probes closer together than 100 ms are one selection's. */
        fun selections(): List<Long> = synchronized(times) { times.toList() }.fold(mutableListOf()) { acc, t ->
            if (acc.isEmpty() || t - acc.last() > 100) acc.add(t)
            acc
        }
    }

    private fun TestScope.manager(prober: EndpointProber, random: Double = 0.5, discovery: ServiceDiscovery? = null): ConnectionManager =
        ConnectionManager(book = book, token = "t", discovery = discovery, prober = prober, settleDelay = 10.milliseconds,
            scope = backgroundScope, random = { random })

    /** Bonjour that listens its full time whatever happens meanwhile (as a platform browse that does not stop at once may). */
    private class SlowDiscovery(val takes: Long) : ServiceDiscovery {
        override suspend fun discover(timeout: kotlin.time.Duration): List<DiscoveredService> {
            kotlinx.coroutines.withContext(kotlinx.coroutines.NonCancellable) { kotlinx.coroutines.delay(takes) }
            return emptyList()
        }
    }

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

    /** Review #2531 ①: no network, and the address in use is not handed out — but kept, and used again when one comes. */
    @Test
    fun withoutANetworkTheAddressInUseIsNotUsedButKeptForWhenOneComes() = runTest {
        val prober = TimedProber(this, mapOf(lan.host to ProbeOutcome.Ok))
        val manager = manager(prober)
        val paths = ScriptedPaths()
        manager.startMonitoring(paths)
        paths.emit(wifi)
        val sent = manager.endpoint()
        assertEquals(lan, sent)
        manager.reportAnswer(sent, 0.05)
        val signals = manager.signals().produceIn(backgroundScope)
        assertEquals(LinkSignals(), signals.receive())

        paths.emit(none)
        runCurrent()
        assertEquals(LinkSignals(offline = true), signals.receive())
        assertEquals(APIError.Unreachable, assertFailsWith<APIError> { manager.endpoint() }, "nothing is sent on no network")
        assertEquals(ConnectionState.Connected(lan), manager.current, "the address is kept")
        // What went out before and fails now says nothing of the Mac: the address is not given up for it.
        repeat(LinkHealth.strikesToDrop) { manager.reportFailure(sent) }
        assertEquals(ConnectionState.Connected(lan), manager.current)

        val before = prober.times.size
        paths.emit(wifi)
        runCurrent()
        val again = manager.endpoint()
        assertEquals(lan, again, "used again the moment a network comes, while it settles")
        assertEquals(before, prober.times.size)
        assertEquals(LinkSignals(updating = true), signals.receive(), "Updating until it answers again")
        // Review #2563 ③: an answer to what went out before the network went does not end it; one sent now does.
        manager.reportAnswer(sent, 0.05)
        runCurrent()
        assertTrue(signals.tryReceive().isFailure)
        manager.reportAnswer(again, 0.05)
        assertEquals(LinkSignals(), signals.receive())
        manager.stop()
    }

    /** Review #2531 ②, #2536 ④: no network, or stopped — a check or a selection asked for sends nothing. */
    @Test
    fun withoutANetworkOrOnceStoppedACheckOrASelectionSendsNothing() = runTest {
        val prober = TimedProber(this, mapOf(lan.host to ProbeOutcome.Ok))
        val manager = manager(prober)
        val paths = ScriptedPaths()
        manager.startMonitoring(paths)
        paths.emit(wifi)
        assertEquals(lan, manager.endpoint())
        paths.emit(none)
        runCurrent()
        val before = prober.times.size
        assertEquals(ConnectionState.Connected(lan), manager.verify())
        assertEquals(ConnectionState.Connected(lan), manager.reselect())
        advanceTimeBy(30_000)
        runCurrent()
        assertEquals(before, prober.times.size, "no network: ${prober.times}")

        val stopped = manager(prober)
        assertEquals(lan, stopped.endpoint())
        stopped.stop()
        assertEquals(APIError.Unreachable, assertFailsWith<APIError> { stopped.endpoint() }, "review #2563 ①: not the address it had")
        val after = prober.times.size
        stopped.verify()
        stopped.reselect()
        advanceTimeBy(30_000)
        runCurrent()
        assertEquals(after, prober.times.size, "stopped: ${prober.times}")
    }

    /** Review #2531 ③: another network, then none before it settled — nothing is looked for. */
    @Test
    fun aNetworkGoneBeforeTheNewOneSettledLooksForNothing() = runTest {
        val prober = TimedProber(this, mapOf(lan.host to ProbeOutcome.Ok))
        val manager = manager(prober)
        val paths = ScriptedPaths()
        manager.startMonitoring(paths)
        paths.emit(wifi)
        assertEquals(lan, manager.endpoint())
        val before = prober.times.size
        paths.emit(cellular)
        runCurrent()
        advanceTimeBy(5)    // it settles in 10 ms
        paths.emit(none)
        runCurrent()
        advanceTimeBy(60_000)
        runCurrent()
        assertEquals(before, prober.times.size, "${prober.times}")
        manager.stop()
    }

    /** Review #2532 ①: in front, the address given up after three failures — the Mac is looked for at once, then at the pace. */
    @Test
    fun anAddressGivenUpIsLookedForAtOnceThenAtThePace() = runTest {
        val prober = TimedProber(this, mapOf(lan.host to ProbeOutcome.Ok))
        val manager = manager(prober)
        val sent = manager.endpoint()
        advanceTimeBy(5_000)
        prober.outcomes.clear()
        repeat(LinkHealth.strikesToDrop) { manager.reportFailure(sent) }
        runCurrent()
        advanceTimeBy(2_500)
        runCurrent()
        assertEquals(listOf(0L, 5_000, 6_000, 7_000), prober.selections(), "nobody asked again, and it still looked")
        manager.stop()
    }

    /** Review #2532 ②: a slow selection on Wi-Fi, no network, then cellular — the new network's own selection, not the old one's wait. */
    @Test
    fun aSelectionUnderwayIsGivenUpForTheNewNetworksOwn() = runTest {
        val prober = TimedProber(this, emptyMap())
        val manager = manager(prober)
        val paths = ScriptedPaths()
        manager.startMonitoring(paths)
        paths.emit(wifi)
        runCurrent()
        prober.takes = 6_000
        backgroundScope.launch { runCatching { manager.endpoint() } }
        runCurrent()
        advanceTimeBy(100)
        paths.emit(none)
        runCurrent()
        assertNotEquals(ConnectionState.Selecting, manager.current, "no network: nobody is looking")
        advanceTimeBy(200)
        prober.takes = 0
        prober.outcomes[lan.host] = ProbeOutcome.Ok
        paths.emit(cellular)
        runCurrent()
        assertEquals(ConnectionState.Connected(lan), manager.current, "looked for at 300 ms, not after the old one's 6 s")
        assertEquals(listOf(0L, 300), prober.selections())
        advanceTimeBy(10_000)
        runCurrent()
        assertEquals(ConnectionState.Connected(lan), manager.current, "what the old one found later is not used")
        manager.stop()
    }

    /** Review #2532 ②: Wi-Fi to cellular while a slow selection runs — the new network's starts at once, and the old one's end changes nothing. */
    @Test
    fun anotherNetworkStartsItsOwnSelectionAndTheOldOnesEndIsDropped() = runTest {
        val prober = TimedProber(this, emptyMap())
        val manager = manager(prober)
        val paths = ScriptedPaths()
        manager.startMonitoring(paths)
        paths.emit(wifi)
        runCurrent()
        prober.takes = 6_000
        backgroundScope.launch { runCatching { manager.endpoint() } }
        runCurrent()
        advanceTimeBy(300)
        prober.takes = 1_000
        prober.outcomes[lan.host] = ProbeOutcome.Ok
        paths.emit(cellular)
        runCurrent()
        advanceTimeBy(50)
        runCurrent()
        assertEquals(listOf(0L, 300), prober.selections(), "the new network's own, at once")
        assertEquals(ConnectionState.Selecting, manager.current, "the old one given up says nothing of the new one's")
        advanceTimeBy(1_000)
        runCurrent()
        assertEquals(ConnectionState.Connected(lan), manager.current)
        advanceTimeBy(10_000)
        runCurrent()
        assertEquals(ConnectionState.Connected(lan), manager.current)
        assertEquals(listOf(0L, 300), prober.selections())
        manager.stop()
    }

    /** Review #2563 ②: the network goes and comes back while the check in front waits for `/healthz` — nothing more is sent for it. */
    @Test
    fun aCheckBegunBeforeTheNetworkChangedSendsNothingMore() = runTest {
        val prober = TimedProber(this, mapOf(lan.host to ProbeOutcome.Ok))
        val manager = manager(prober)
        val paths = ScriptedPaths()
        manager.startMonitoring(paths)
        paths.emit(wifi)
        assertEquals(lan, manager.endpoint())
        val start = currentTime
        // The old path no longer answers /healthz, and slowly; a selection on the new one finds the Mac where it was.
        prober.checks[lan.host] = ProbeOutcome.Unreachable("old path")
        prober.takes = 300
        val checked = backgroundScope.async { manager.verify() }
        advanceTimeBy(50)
        paths.emit(none)
        runCurrent()
        advanceTimeBy(10)
        paths.emit(wifi)
        runCurrent()
        advanceTimeBy(2_000)
        runCurrent()
        assertEquals(ConnectionState.Connected(lan), checked.await())
        assertEquals(listOf(start), prober.healthz.toList(), "one /healthz, the one begun before")
        assertEquals(ConnectionState.Connected(lan), manager.current)
        manager.stop()
    }

    /** Review #2587: the app goes behind while the check in front waits — nothing more is sent for it, nothing is looked for. */
    @Test
    fun aCheckIsGivenUpWhenTheAppLeaves() = runTest {
        val prober = TimedProber(this, mapOf(lan.host to ProbeOutcome.Ok))
        val manager = manager(prober)
        assertEquals(lan, manager.endpoint())
        val before = prober.times.size
        prober.checks[lan.host] = ProbeOutcome.Unreachable("asleep")
        prober.takes = 300
        val start = currentTime
        val checked = backgroundScope.async { manager.verify() }
        advanceTimeBy(50)
        manager.leave()
        advanceTimeBy(5_000)
        runCurrent()
        assertEquals(ConnectionState.Connected(lan), checked.await())
        assertEquals(listOf(start), prober.healthz.toList())
        assertEquals(before + 1, prober.times.size, "no selection after it either")
        assertEquals(ConnectionState.Connected(lan), manager.current)
        manager.stop()
    }

    /** Review #2587: back in front again while the last check waits — the new one's word stands, the old one's is not written. */
    @Test
    fun aCheckIsGivenUpForTheNextOne() = runTest {
        val prober = TimedProber(this, mapOf(lan.host to ProbeOutcome.Ok))
        val manager = manager(prober)
        manager.reportAnswer(manager.endpoint(), 0.05)
        val signals = manager.signals().produceIn(backgroundScope)
        assertEquals(LinkSignals(), signals.receive())
        prober.takes = 300
        backgroundScope.launch { manager.verify() }
        advanceTimeBy(100)
        prober.takes = 50
        val second = backgroundScope.async { manager.verify() }
        advanceTimeBy(60)
        runCurrent()
        assertEquals(ConnectionState.Connected(lan), second.await())
        assertEquals(LinkSignals(updating = true), signals.receive())
        manager.reportAnswer(manager.endpoint(), 0.05)
        assertEquals(LinkSignals(), signals.receive())
        advanceTimeBy(1_000)
        runCurrent()
        assertTrue(signals.tryReceive().isFailure, "the first check's late answer does not say Updating again")
        assertEquals(2, prober.healthz.size)
        manager.stop()
    }

    /** Review #2563 ③: another network, the address kept and answering on it — what failed of the reads sent before gives nothing up. */
    @Test
    fun failuresOfReadsSentBeforeAnotherNetworkGiveNothingUp() = runTest {
        val prober = TimedProber(this, mapOf(lan.host to ProbeOutcome.Ok))
        val manager = manager(prober)
        val paths = ScriptedPaths()
        manager.startMonitoring(paths)
        paths.emit(wifi)
        val sent = manager.endpoint()
        paths.emit(cellular)
        advanceTimeBy(1_000)
        runCurrent()
        assertEquals(ConnectionState.Connected(lan), manager.current)
        manager.reportAnswer(manager.endpoint(), 0.05)
        val before = prober.times.size
        repeat(LinkHealth.strikesToDrop) { manager.reportFailure(sent) }
        advanceTimeBy(5_000)
        runCurrent()
        assertEquals(ConnectionState.Connected(lan), manager.current)
        assertEquals(before, prober.times.size, "no selection for them")
        assertFalse(manager.health.slow)
        manager.stop()
    }

    /** Review #2536 ①: the monitor knows there is no network before it says so — the app's first selection sends nothing. */
    @Test
    fun theFirstSelectionSendsNothingWhenTheMonitorKnowsThereIsNoNetwork() = runTest {
        val prober = TimedProber(this, mapOf(lan.host to ProbeOutcome.Ok))
        val manager = manager(prober)
        val paths = ScriptedPaths(now = none)
        // As AppModel.connect does: the monitor, then a selection at once — before the monitor's first word comes.
        manager.startMonitoring(paths)
        manager.reselect()
        runCurrent()
        assertTrue(prober.times.isEmpty(), "${prober.times}")
        paths.emit(none)
        runCurrent()
        paths.emit(wifi)
        runCurrent()
        assertEquals(ConnectionState.Connected(lan), manager.current, "at once when one comes")
        manager.stop()
    }

    /** Review #2536 ②: the network goes while Bonjour is listened to — nothing is tried when it is done. */
    @Test
    fun aNetworkGoneWhileBonjourListensTriesNothing() = runTest {
        val prober = TimedProber(this, mapOf(lan.host to ProbeOutcome.Ok))
        val manager = manager(prober, discovery = SlowDiscovery(1_500))
        val paths = ScriptedPaths()
        manager.startMonitoring(paths)
        paths.emit(wifi)
        runCurrent()
        backgroundScope.launch { runCatching { manager.endpoint() } }
        advanceTimeBy(300)
        paths.emit(none)
        runCurrent()
        advanceTimeBy(5_000)
        runCurrent()
        assertTrue(prober.times.isEmpty(), "${prober.times}")
        manager.stop()
    }

    /** Review #2536 ③: behind, a network back (or another) looks for nothing — only a read made there does. */
    @Test
    fun behindANetworkBackLooksForNothingTillAReadAsks() = runTest {
        val prober = TimedProber(this, emptyMap())
        val manager = manager(prober)
        val paths = ScriptedPaths()
        manager.startMonitoring(paths)
        paths.emit(wifi)
        runCatching { manager.endpoint() }
        manager.leave()
        val before = prober.times.size
        paths.emit(none)
        runCurrent()
        paths.emit(cellular)
        runCurrent()
        paths.emit(wifi)
        advanceTimeBy(60_000)
        runCurrent()
        assertEquals(before, prober.times.size, "${prober.times}")
        prober.outcomes[lan.host] = ProbeOutcome.Ok
        assertEquals(lan, manager.endpoint(), "a read made behind looks")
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
        val sent = manager.endpoint()
        assertEquals(LinkSignals(updating = true), signals.receive())
        manager.reportAnswer(sent, 0.05)
        assertEquals(LinkSignals(), signals.receive())
        // Back in front, checked: Updating until the pages' reads answer again — those sent from now on.
        manager.verify()
        assertEquals(LinkSignals(updating = true), signals.receive())
        manager.reportAnswer(sent, 0.05)
        runCurrent()
        assertTrue(signals.tryReceive().isFailure, "an answer to a read sent before the check")
        manager.reportAnswer(manager.endpoint(), 0.05)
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
