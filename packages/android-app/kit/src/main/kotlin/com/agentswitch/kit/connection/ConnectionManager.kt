package com.agentswitch.kit.connection

import com.agentswitch.kit.api.APIEndpoint
import com.agentswitch.kit.api.APIError
import com.agentswitch.kit.api.EndpointProviding
import com.agentswitch.kit.pairing.ServerAddressBook
import java.util.UUID
import kotlin.coroutines.cancellation.CancellationException
import kotlin.random.Random
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.consumeAsFlow
import kotlinx.coroutines.flow.onCompletion
import kotlinx.coroutines.launch

/** A network path as far as re-selection cares: when this changes, the best address may have changed too. */
data class NetworkPathSnapshot(
    val satisfied: Boolean,
    /** "wifi:wlan0", "cellular:rmnet0", "other:tun0"… */
    val interfaces: List<String>,
)

/** Network path changes (the app's ConnectivityManager callback, a scripted flow in tests). */
interface PathMonitoring {
    fun changes(): Flow<NetworkPathSnapshot>

    /**
     * Whether the phone has a network now, read at once (null: not known until [changes] says). A selection asked right
     * after the monitor starts — the app's first — is then not sent out on none (review #2536).
     */
    fun current(): NetworkPathSnapshot? = null
}

sealed class ConnectionState {
    data object Idle : ConnectionState()
    data object Selecting : ConnectionState()
    data class Connected(val value: APIEndpoint) : ConnectionState()

    /** The Mac rejected the device token: pair again. */
    data object Unauthorized : ConnectionState()

    /** Something answered with a different certificate. */
    data class PinMismatch(val seen: String?) : ConnectionState()
    data object Unreachable : ConnectionState()

    val endpoint: APIEndpoint? get() = (this as? Connected)?.value
}

/**
 * What the line says besides the state (ConnectionPhase): answers come late or one was lost (LinkHealth); the phone
 * itself has no network (user #2488: Waiting for Network, not a Mac that cannot be found); an address was just chosen
 * and nothing has answered on it yet (Updating).
 */
data class LinkSignals(val slow: Boolean = false, val offline: Boolean = false, val updating: Boolean = false)

/**
 * Owns "which address do we use now" for one paired Mac. Selection runs on first use, after a reported failure and
 * whenever the network path changes; concurrent callers share one selection. When no address answers it tries again
 * on its own, as [RetrySchedule] says and never giving up (control-v0 §5: a Mac that sleeps for an hour must be
 * found again without the user doing anything); meanwhile callers fail at once instead of each starting a selection
 * of their own. Not while the phone has no network (nothing to try on: it tries the moment one comes; the address in
 * use is kept for then, and nothing is sent on it meanwhile), nor behind (only the reads made there start one), nor
 * after [stop]. Another network keeps the address in use while one is looked for (user #2488): it is let go only for a
 * better one, or once it no longer answers either; a selection that was running is given up for the new network's,
 * and what it finds after is dropped (review #2532).
 *
 * Swift's is an actor. Here the state is guarded by one lock held only for short, non-suspending steps (as an actor
 * is reentrant at its suspension points); the selection, the retries and the path monitor run in [scope], which the
 * tests give a virtual-time scope.
 */
class ConnectionManager(
    book: ServerAddressBook,
    private val token: String?,
    private val discovery: ServiceDiscovery?,
    private val prober: EndpointProber,
    private val discoveryTimeout: Duration = 1500.milliseconds,
    private val settleDelay: Duration = 500.milliseconds,
    private val retry: RetrySchedule = RetrySchedule.standard,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
    /** Milliseconds since 1970, for [lastReport]. */
    private val now: () -> Long = System::currentTimeMillis,
    /** In [0, 1), for the retries' jitter (a fixed one in tests). */
    private val random: () -> Double = { Random.nextDouble() },
) : EndpointProviding {
    /** When the last selection ended (milliseconds since 1970) and how each address fared. */
    data class LastReport(val at: Long, val reports: List<ProbeReport>)

    private val lock = Any()
    private var book: ServerAddressBook = book
    private var state: ConnectionState = ConnectionState.Idle
    private var inflight: Deferred<ConnectionState>? = null

    /** Counts the selections given up (another network, none at all): what one of them finds later is not used. */
    private var generation = 0
    private var monitor: Job? = null

    /** Another network's selection, due once it settles. */
    private var looking: Job? = null

    /** The next automatic selection while unreachable; `failures` drives its delay. */
    private var retryTask: Job? = null
    private var failures = 0

    /** The phone has a network (the path monitor's last word; so until it says otherwise). */
    private var online = true

    /** The app is not in front: no retries of its own (`verify()` brings it back). */
    private var behind = false

    /** Something answered on the address in use since it was chosen; until then the line says Updating. */
    private var answered = false

    /**
     * The address as handed out since the network or the choice last changed — one instance, told apart from an equal
     * one by identity. What a request sent before then reports says nothing of the path now (review #2563): an answer
     * that went out on the old network does not end Updating, its failures do not give the address up.
     */
    private var lent: APIEndpoint? = null

    /** Counts the network changes seen (none, one again, another): a check begun before one is given up. */
    private var network = 0

    /** Counts the foreground checks begun and the times the app went behind: a check is given up once either comes (review #2587). */
    private var checks = 0

    /** After `stop()` nothing starts again (a selection that was running when it stopped schedules no retry). */
    private var stopped = false
    private val observers = LinkedHashMap<UUID, Channel<ConnectionState>>()

    /** The last selection: when it ended and how each address fared (settings › Mac shows it). */
    var lastReport: LastReport? = null
        get() = synchronized(lock) { field }
        private set

    val current: ConnectionState get() = synchronized(lock) { state }

    /** How the address in use fares (LinkHealth): its answers' times, the failures since the last answer. */
    var health: LinkHealth = LinkHealth()
        get() = synchronized(lock) { field }
        private set
    private val signalObservers = LinkedHashMap<UUID, Channel<LinkSignals>>()
    private var told = LinkSignals()

    /** Called with the lock held. */
    private fun signalsNow(): LinkSignals {
        val endpoint = state.endpoint
        return LinkSignals(slow = endpoint != null && health.slow, offline = !online, updating = endpoint != null && !answered)
    }

    /** What the line is to say besides the state, starting with now (the newest kept for a slow collector). Collect it once. */
    fun signals(): Flow<LinkSignals> {
        val id = UUID.randomUUID()
        val channel = Channel<LinkSignals>(1, BufferOverflow.DROP_OLDEST)
        synchronized(lock) {
            channel.trySend(signalsNow())
            if (stopped) channel.close() else signalObservers[id] = channel
        }
        return channel.consumeAsFlow().onCompletion { synchronized(lock) { signalObservers.remove(id) } }
    }

    /** Called with the lock held. */
    private fun tell() {
        val now = signalsNow()
        if (now == told) return
        told = now
        for (channel in signalObservers.values) channel.trySend(now)
    }

    /** State changes, starting with the current one (the newest 8 kept for a slow collector). Collect it once. */
    fun states(): Flow<ConnectionState> {
        val id = UUID.randomUUID()
        val channel = Channel<ConnectionState>(8, BufferOverflow.DROP_OLDEST)
        synchronized(lock) {
            channel.trySend(state)
            if (stopped) channel.close() else observers[id] = channel
        }
        return channel.consumeAsFlow().onCompletion { synchronized(lock) { observers.remove(id) } }
    }

    override suspend fun endpoint(): APIEndpoint {
        synchronized(lock) {
            // No network on the phone: nothing reaches the Mac, so nothing is sent (review #2531). The address in use
            // is kept for when one comes; meanwhile nothing is looked for either.
            if (!online || stopped) throw APIError.Unreachable
            state.endpoint?.let { return lend(it) }
            // The automatic retry owns the next attempt; a poll or a stream asking now would only pile selections up.
            if (state == ConnectionState.Unreachable && retryTask != null) throw APIError.Unreachable
        }
        return when (val result = reselect()) {
            is ConnectionState.Connected -> synchronized(lock) { if (state.endpoint == result.value) lend(result.value) else result.value }
            ConnectionState.Unauthorized -> throw APIError.Unauthorized
            is ConnectionState.PinMismatch -> throw APIError.PinMismatch(seen = result.seen)
            ConnectionState.Idle, ConnectionState.Selecting, ConnectionState.Unreachable -> throw APIError.Unreachable
        }
    }

    /** New addresses for the same Mac (it told us where it is now); the next selection uses them. */
    fun update(book: ServerAddressBook) {
        synchronized(lock) { this.book = book }
    }

    /**
     * A request to [endpoint] got no answer. The address is kept — the next request tries it again — until LinkHealth
     * gives it up (three in a row, or 45 s of them); meanwhile the line says Slow. Given up, another is looked for at
     * once (review #2532), then as [RetrySchedule] says. What fails without a network says nothing of the address.
     */
    override suspend fun reportFailure(endpoint: APIEndpoint) {
        synchronized(lock) {
            if (state.endpoint != endpoint || endpoint !== lent || !online) return
            val (next, drop) = health.failed(now())
            if (drop) {
                health = LinkHealth()
                set(ConnectionState.Idle)
                selectSoon()
            } else {
                health = next
            }
            tell()
        }
    }

    override suspend fun reportAnswer(endpoint: APIEndpoint, seconds: Double) {
        synchronized(lock) {
            if (state.endpoint != endpoint || endpoint !== lent) return
            health = health.answered(seconds)
            answered = true
            tell()
        }
    }

    override suspend fun timeout(base: Duration): Duration = health.timeout(base)

    /**
     * Runs a selection (or joins the one in progress). `quiet` (another network, user #2488): the address in use is
     * kept while it runs, and kept after when none answered but it still does — the line never says Connecting for a
     * Mac that never went away. Without a network, or once stopped, nothing is tried: the state stays as it is.
     */
    suspend fun reselect(quiet: Boolean = false): ConnectionState {
        var task = synchronized(lock) {
            if (!online || stopped) return state
            inflight ?: start(quiet)
        }
        while (true) {
            try {
                return task.await()
            } catch (e: CancellationException) {
                currentCoroutineContext().ensureActive()
                // Given up for another network's (or for none): that one's answer is this one's too.
                task = synchronized(lock) { inflight?.takeIf { it !== task } } ?: return current
            }
        }
    }

    /** A selection of its own. Called with the lock held, with none running. */
    private fun start(quiet: Boolean): Deferred<ConnectionState> {
        if (!quiet || state.endpoint == null) set(ConnectionState.Selecting)
        val book = this.book
        val generation = this.generation
        return scope.async {
            val result = try {
                val found = discovery?.discover(discoveryTimeout) ?: emptyList()
                // The network went while Bonjour was listened to (review #2536): nothing is tried on none.
                synchronized(lock) {
                    if (generation != this@ConnectionManager.generation || !online || stopped) throw CancellationException("no network")
                }
                val candidates = EndpointSelector.candidates(book, found)
                val (selection, reports) = EndpointSelector.selectReporting(candidates, token, prober)
                synchronized(lock) { if (generation == this@ConnectionManager.generation) lastReport = LastReport(now(), reports) }
                val chosen = when (selection) {
                    is SelectionResult.Selected -> ConnectionState.Connected(selection.endpoint)
                    SelectionResult.Unauthorized -> ConnectionState.Unauthorized
                    is SelectionResult.PinMismatch -> ConnectionState.PinMismatch(seen = selection.seen)
                    SelectionResult.Unreachable -> ConnectionState.Unreachable
                }
                // None answered: the one in use is let go only once it does not either.
                val kept = current.endpoint
                if (quiet && chosen == ConnectionState.Unreachable && kept != null && answers(kept) == true) ConnectionState.Connected(kept) else chosen
            } catch (e: CancellationException) {
                // Stopped while selecting: what a cancelled selection finds is nothing.
                finish(generation, ConnectionState.Unreachable)
                throw e
            }
            finish(generation, result)
            result
        }.also { inflight = it }
    }

    /**
     * The selection running is given up (another network, none at all): what it finds is not used, and the state does
     * not say Selecting for it any more. Called with the lock held.
     */
    private fun dropSelection() {
        val running = inflight ?: return
        generation += 1
        inflight = null
        running.cancel()
        if (state == ConnectionState.Selecting) set(ConnectionState.Idle)
    }

    private fun finish(generation: Int, result: ConnectionState) {
        synchronized(lock) {
            // Given up for another (review #2532): it neither ends the one running now nor takes its place.
            if (generation != this.generation) return
            inflight = null
            val endpoint = result.endpoint
            if (endpoint != null && (endpoint != state.endpoint || health.strikes > 0)) {
                // A probe is two requests (/healthz, /me): half its time is one answer's.
                val probe = lastReport?.reports?.firstOrNull { it.endpoint == endpoint }?.seconds
                health = LinkHealth(rtt = probe?.let { it / 2 })
            }
            // Another address, or one again: Updating until something answers on it.
            if (endpoint != null && endpoint != state.endpoint) answered = false
            if (endpoint != null) lent = null
            set(result)
            tell()
            scheduleRetry(result)
        }
    }

    /**
     * Back in the foreground (control-v0 §5): the address that worked before the phone slept may be gone (another
     * Wi-Fi, Tailscale switched off) while the state still says connected. A short `/healthz` on it; a new selection
     * when it does not answer, or when there was no address to check. A revoked pairing stays as it is. The retries
     * count from nothing again (user #2488), and what the pages show is Updating until the Mac answers one of them.
     */
    suspend fun verify(): ConnectionState {
        val (before, mine, seen) = synchronized(lock) {
            behind = false
            // Stopped (another Mac, unpaired): nothing more is sent for this one. No network: nothing to check on; the
            // Mac is looked for when one comes (review #2531, #2536).
            if (stopped || !online) return state
            restart()
            checks += 1
            Triple(state, checks, network)
        }
        if (before == ConnectionState.Unauthorized) return before
        val endpoint = before.endpoint ?: return reselect()
        // The network changed while it was asked (review #2563): what it says is of the old one, and the path monitor
        // looks on the new one. The app went behind, or came back and began another check (review #2587). Either way
        // nothing more is sent for this one, and what it found is not written.
        val still = { synchronized(lock) { !stopped && online && network == seen && checks == mine } }
        when (answers(endpoint, still)) {
            null -> return current
            true -> {
                synchronized(lock) {
                    if (still() && state.endpoint == endpoint) {
                        answered = false
                        lent = null
                        tell()
                    }
                }
                return current
            }
            false -> synchronized(lock) {
                if (!still()) return state
                if (state.endpoint == endpoint) set(ConnectionState.Idle)
            }
        }
        // Another address was taken meanwhile (another network): it stays.
        if (current.endpoint != null) return current
        return reselect()
    }

    /**
     * The app went behind: nothing looked for on its own until `verify()` — no retries, nothing when the network
     * changes (review #2536) — only the reads made there look for the Mac.
     */
    fun leave() {
        synchronized(lock) {
            behind = true
            checks += 1
            retryTask?.cancel()
            retryTask = null
            looking?.cancel()
            looking = null
        }
    }

    /**
     * `/healthz` on [endpoint], asked twice before it is given up: one probe lost on a slow path is not a gone Mac.
     * Null: [still] said no before an ask or after it (the check is no longer wanted).
     */
    private suspend fun answers(endpoint: APIEndpoint, still: () -> Boolean = { true }): Boolean? {
        repeat(2) {
            if (!still()) return null
            val ok = prober.probe(endpoint, token = null) == ProbeOutcome.Ok
            if (!still()) return null
            if (ok) return true
        }
        return false
    }

    /** The address as handed out now (see [lent]). Called with the lock held. */
    private fun lend(endpoint: APIEndpoint): APIEndpoint = lent?.takeIf { it == endpoint } ?: endpoint.copy().also { lent = it }

    /** The retries count from nothing, the one due is dropped. Called with the lock held. */
    private fun restart() {
        failures = 0
        retryTask?.cancel()
        retryTask = null
    }

    /** No address, none being looked for: one now, in front and with a network (review #2532). Called with the lock held. */
    private fun selectSoon() {
        if (!online || behind || stopped || inflight != null) return
        retryTask?.cancel()
        retryTask = scope.launch { retryNow() }
    }

    /** Called with the lock held. */
    private fun scheduleRetry(result: ConnectionState) {
        retryTask?.cancel()
        retryTask = null
        if (result != ConnectionState.Unreachable || stopped) {
            failures = 0
            return
        }
        failures += 1
        // No network: nothing to try on (the path monitor starts one when it comes). Behind: the reads made there do.
        if (!online || behind) return
        val delay = retry.delay(afterFailures = failures, random = random())
        retryTask = scope.launch {
            delay(delay)
            retryNow()
        }
    }

    private suspend fun retryNow() {
        val me = currentCoroutineContext()[Job]
        synchronized(lock) {
            if (retryTask === me) retryTask = null
            if (state != ConnectionState.Unreachable && state != ConnectionState.Idle) return
        }
        reselect()
    }

    /**
     * Follows the phone's networks (the first snapshot is the starting point, not a change; whether there is one at
     * all is read at once). None: the line says Waiting for Network, nothing is tried and a selection running is given
     * up. Another one, or one again (user #2488): the retries count from nothing and the Mac is looked for at once —
     * quietly, keeping the address in use, when there is one; a selection running is given up for this one's. Behind,
     * nothing is looked for: the reads made there do it.
     */
    fun startMonitoring(paths: PathMonitoring) {
        synchronized(lock) {
            if (stopped) return
            monitor?.cancel()
            paths.current()?.let {
                online = it.satisfied
                tell()
            }
            val delay = settleDelay
            monitor = scope.launch {
                var last: NetworkPathSnapshot? = null
                paths.changes().collect { snapshot ->
                    val previous = last
                    last = snapshot
                    synchronized(lock) {
                        val wasOnline = online
                        online = snapshot.satisfied
                        if (online != wasOnline || (previous != null && previous != snapshot)) {
                            network += 1
                            lent = null
                        }
                        if (!online) {
                            retryTask?.cancel()
                            retryTask = null
                            looking?.cancel()
                            looking = null
                            dropSelection()
                        } else if (!wasOnline && state.endpoint != null) {
                            // The address kept through no network: Updating until it answers again.
                            answered = false
                        }
                        tell()
                        val another = previous != null && previous != snapshot
                        if (!online || !(another || !wasOnline)) return@collect
                        restart()
                        looking?.cancel()
                        looking = null
                        dropSelection()
                        if (behind || stopped) return@collect
                        if (state.endpoint == null) {
                            start(quiet = false)
                        } else {
                            looking = launch {
                                // Let the new network settle; meanwhile the old address goes on being used.
                                delay(delay)
                                reselect(quiet = true)
                            }
                        }
                    }
                }
            }
        }
    }

    fun stop() {
        val running: Deferred<ConnectionState>?
        synchronized(lock) {
            stopped = true
            monitor?.cancel()
            monitor = null
            looking?.cancel()
            looking = null
            retryTask?.cancel()
            retryTask = null
            running = inflight
            for (channel in observers.values) channel.close()
            observers.clear()
            for (channel in signalObservers.values) channel.close()
            signalObservers.clear()
        }
        running?.cancel()
    }

    /** Called with the lock held. */
    private fun set(new: ConnectionState) {
        if (new == state) return
        if (new.endpoint != state.endpoint) lent = null
        state = new
        for (channel in observers.values) channel.trySend(new)
    }
}
