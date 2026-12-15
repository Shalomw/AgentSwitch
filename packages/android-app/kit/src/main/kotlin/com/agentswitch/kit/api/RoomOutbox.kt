package com.agentswitch.kit.api

import com.agentswitch.kit.connection.RetrySchedule
import java.util.UUID
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * A message the user sent that the Mac has not said back yet (user #2488, connection-2476 plan §4, Telegram's
 * `random_id`): in the room at once, Sending until the Mac has it, Not Sent when it could not be.
 */
data class RoomOutgoing(
    /** The app's own number for it, the same each time it is sent (`Idempotency-Key`). */
    val cid: String,
    val room: String,
    val text: String,
    val replyTo: Int? = null,
    /** Said in a topic (the number of the message it hangs from); `alsoRoom`: to the room as well. */
    val topic: Int? = null,
    val alsoRoom: Boolean = false,
    /** What it comes with, counted (the app keeps the pictures themselves by [cid] until they are put on the Mac). */
    val attachments: Int = 0,
    /** Milliseconds since 1970: when the user sent it. */
    val at: Long = System.currentTimeMillis(),
    val state: State = State.Sending,
    /** Why the Mac refused it (Not Sent); null: the way to it failed. */
    val why: String? = null,
) {
    enum class State { Sending, NotSent }

    /** It stands in the room's own talk (not only in a topic). */
    val inRoom: Boolean get() = topic == null || alsoRoom

    /** Its foot, as both phones say it (batch2-send.md). */
    val foot: String get() = when (state) {
        State.Sending -> "Sending…"
        State.NotSent -> "Not Sent · Tap to Retry"
    }

    companion object {
        /** A new number: 32 hex digits, which the Mac takes (8 to 64 letters, digits, `-`, `_`). */
        fun newCid(): String = UUID.randomUUID().toString().replace("-", "")
    }
}

/**
 * What the user sent and the Mac has not said back yet, for one Mac (user #2488, connection-2476 plan §4; agreed with
 * the iPhone in batch2-send.md and batch2-ios.md):
 * - One line per room, its page's and its topics' together, each in the order sent; one still Sending holds back those
 *   after it, one Not Sent does not. Retry puts it at the end.
 * - What never left the phone (no network, no address, refused, no such host: [APIError.Unreachable], an
 *   [APIError.Transport] that is `unsent`) stays Sending on any Mac: the Mac cannot have it.
 * - What may have reached the Mac (a wait run out, the line cut): on a Mac known to keep the numbers (its last answer
 *   came with one) it stays Sending and goes again with the same number; on any other it is Not Sent, sent again only
 *   when tapped.
 * - Sent again at once when the connection is back ([connected]); while connected but failing, at the retries' pace;
 *   behind ([leave]) not on a timer, only once the connection is checked in front again.
 * - The Mac refused it ([Refused], or an answer that is an error): Not Sent, with why.
 * - Gone once the Mac has it: from its answer, or a read of the room that holds its number ([seen]).
 */
class RoomOutbox(
    private val scope: CoroutineScope,
    /** One message to the Mac (its pictures put there first): the Mac's answer, or what went wrong. */
    private val send: suspend (RoomOutgoing) -> RoomSaid,
    /** The Mac has it: the page shows the message itself in its place. */
    private val said: (RoomOutgoing, RoomMessage) -> Unit = { _, _ -> },
    private val retry: RetrySchedule = RetrySchedule.standard,
) {
    /** The Mac would not take it (the app's words for why, a picture too large): Not Sent, not tried again by itself. */
    class Refused(val why: String) : Exception(why)

    private val all = MutableStateFlow<List<RoomOutgoing>>(emptyList())

    /** Every one not said back yet, in the order they go. */
    val items: StateFlow<List<RoomOutgoing>> = all.asStateFlow()

    /** This Mac keeps the numbers (sending again is safe): what its last answer said; null until one does. */
    @Volatile var dedupes: Boolean? = null
        private set

    /** The app is behind: nothing is sent again on a timer. */
    @Volatile private var behind = false

    private val lock = Any()
    private val draining = HashMap<String, Job>()
    private val wakes = HashMap<String, CompletableDeferred<Unit>>()

    /** Counts the wakings: one that comes while a send is out is not missed by the wait after it. */
    private var wakings = 0L

    /** The numbers being sent right now (a read that holds one before its answer is back leaves it to the answer). */
    private val sending = HashSet<String>()

    fun submit(outgoing: RoomOutgoing) {
        all.update { it + outgoing.copy(state = RoomOutgoing.State.Sending, why = null) }
        drain(outgoing.room)
    }

    /** Tapped: sent again, with its number, after those waiting now. */
    fun retry(cid: String) {
        val item = all.value.firstOrNull { it.cid == cid } ?: return
        all.update { list -> list.filterNot { it.cid == cid } + item.copy(state = RoomOutgoing.State.Sending, why = null) }
        drain(item.room)
    }

    /** Taken off the phone, Sending or Not Sent: not sent again (one on its way that the Mac takes is said as ever). */
    fun remove(cid: String) {
        val room = all.value.firstOrNull { it.cid == cid }?.room ?: return
        all.update { list -> list.filterNot { it.cid == cid } }
        wake(room)
    }

    /** The connection is back: what waits for it goes now. */
    fun connected() {
        val rooms = all.value.filter { it.state == RoomOutgoing.State.Sending }.map { it.room }.toSet()
        synchronized(lock) {
            wakings += 1
            for (wake in wakes.values) wake.complete(Unit)
        }
        for (room in rooms) drain(room)
    }

    /** Behind: what waits is sent again only once the app is back ([front]). */
    fun leave() {
        behind = true
    }

    /** In front again: the retries' pace again; what waits goes once the connection is checked ([connected]). */
    fun front() {
        behind = false
    }

    /** A read of [room]: those whose number it holds are said. */
    fun seen(room: String, messages: List<RoomMessage>) {
        val cids = messages.mapNotNullTo(HashSet()) { it.cid }
        if (cids.isEmpty()) return
        all.update { list -> list.filterNot { it.room == room && it.cid in cids && !onTheWay(it.cid) } }
    }

    /** The sample screens' (no Mac): these stand as they are, nothing is sent. */
    fun demo(items: List<RoomOutgoing>) {
        all.value = items
    }

    /** Another Mac, or none: nothing of the last one's goes to it. */
    fun reset() {
        synchronized(lock) {
            for (job in draining.values) job.cancel()
            draining.clear()
            for (wake in wakes.values) wake.complete(Unit)
            wakes.clear()
            sending.clear()
        }
        all.value = emptyList()
        dedupes = null
    }

    private fun onTheWay(cid: String): Boolean = synchronized(lock) { cid in sending }

    private fun wake(room: String) {
        synchronized(lock) {
            wakings += 1
            wakes[room]?.complete(Unit)
        }
    }

    private fun drain(room: String) {
        synchronized(lock) {
            if (draining[room]?.isActive == true) return
            draining[room] = scope.launch { run(room) }
        }
    }

    private suspend fun run(room: String) {
        var failures = 0
        while (true) {
            val next = all.value.firstOrNull { it.room == room && it.state == RoomOutgoing.State.Sending } ?: return
            val woken = synchronized(lock) { sending += next.cid; wakings }
            val outcome = try {
                Result.success(send(next))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Result.failure(e)
            } finally {
                synchronized(lock) { sending -= next.cid }
            }
            val answer = outcome.getOrNull()
            if (answer != null) {
                failures = 0
                // What this Mac does now (one put back to an older version keeps no numbers again; batch2-ios.md §6).
                dedupes = answer.message.cid != null
                // The page has the message itself before this one goes: no moment with neither.
                said(next, answer.message)
                all.update { list -> list.filterNot { it.cid == next.cid } }
                continue
            }
            val error = outcome.exceptionOrNull()
            val unsent = error == APIError.Unreachable || (error is APIError.Transport && error.unsent)
            if (unsent || (error is APIError && error.isNetworkFailure && dedupes == true)) {
                if (all.value.none { it.cid == next.cid && it.state == RoomOutgoing.State.Sending }) continue
                // Kept, and sent again with its number: when the connection is back; while it stands, at the retries' pace.
                failures += 1
                wait(room, if (error == APIError.Unreachable) null else retry.delay(failures), woken)
                continue
            }
            // A Mac that may not know it again, and it may have it: sending it twice could say it twice. It waits for a tap.
            val why = when {
                error is APIError && error.isNetworkFailure -> null
                error is Refused -> error.why
                else -> error?.message?.ifEmpty { null } ?: error?.javaClass?.simpleName
            }
            all.update { list -> list.map { if (it.cid == next.cid) it.copy(state = RoomOutgoing.State.NotSent, why = why) else it } }
        }
    }

    /** Until [room]'s line is woken ([connected], [remove]) — or was since [woken] — or [pace] has gone by in front. */
    private suspend fun wait(room: String, pace: kotlin.time.Duration?, woken: Long) {
        val wake = CompletableDeferred<Unit>()
        synchronized(lock) {
            if (wakings != woken) return
            wakes[room] = wake
        }
        try {
            if (pace == null || behind) {
                wake.await()
            } else if (withTimeoutOrNull(pace) { wake.await() } == null && behind) {
                wake.await()
            }
        } finally {
            synchronized(lock) { if (wakes[room] === wake) wakes.remove(room) }
        }
    }
}
