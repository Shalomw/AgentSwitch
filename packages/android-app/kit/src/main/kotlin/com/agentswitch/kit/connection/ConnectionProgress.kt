package com.agentswitch.kit.connection

import com.agentswitch.kit.api.APIEndpoint
import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds

/**
 * What the connection line says (control-v0 §5; user #2488, Telegram's and WeChat's): Waiting for Network when the
 * phone itself has none, Connecting while the Mac is looked for, Updating until it answers on the address just chosen,
 * nothing when all is well; Mac Not Found, Unpaired and Certificate Changed, which need the user, as before. Agreed
 * word for word with the iPhone (#2496, #2500; room-files connection-2476/batch1-words.md).
 */
sealed class ConnectionPhase {
    data class Connected(val endpoint: APIEndpoint) : ConnectionPhase()

    /** Connected, but answers come late or one was lost (LinkHealth): the same address is kept. Not on the line; Settings › Mac says it. */
    data class Slow(val endpoint: APIEndpoint) : ConnectionPhase()

    /** An address was just chosen (or checked again, back in front) and nothing has answered on it yet. */
    data class Updating(val endpoint: APIEndpoint) : ConnectionPhase()

    /** The phone itself has no network: nothing is tried until it has one. */
    data object WaitingForNetwork : ConnectionPhase()

    /** No address in use: the Mac is being looked for, or will be again in a moment (the first time, again, the Nth). */
    data object Connecting : ConnectionPhase()

    /** Connecting for `ConnectionProgress.lostAfter` or longer. */
    data object Lost : ConnectionPhase()

    /** The Mac refused the device token: pair again. */
    data object Unpaired : ConnectionPhase()
    data object CertificateChanged : ConnectionPhase()

    val text: String
        get() = when (this) {
            is Connected -> "Connected · ${endpoint.kind.lineTitle}"
            is Slow -> "Slow · ${endpoint.kind.lineTitle}"
            is Updating -> "Updating"
            WaitingForNetwork -> "Waiting for Network"
            Connecting -> "Connecting"
            Lost -> "Mac Not Found"
            Unpaired -> "Unpaired"
            CertificateChanged -> "Certificate Changed · Refused"
        }

    /** All is well: the line says nothing. */
    val isWell: Boolean get() = this is Connected || this is Slow

    /** Still being seen to on its own: the line waits [ConnectionLine.grace] before it says so. */
    val isTransient: Boolean get() = this == WaitingForNetwork || this == Connecting || this is Updating

    /** A Retry makes sense (the phone keeps retrying anyway). */
    val canRetry: Boolean get() = this == Lost
}

/** The history the phase needs, updated on every state change (a new copy each time). Times in milliseconds since 1970. */
data class ConnectionProgress(
    val everConnected: Boolean = false,
    /** Failed selections since the last connection. */
    val failures: Int = 0,
    /** Milliseconds since 1970. */
    val failingSince: Long? = null,
) {
    companion object {
        /** About six minutes of failures: long enough that the Mac is off, asleep or out of reach, not a network blip. */
        val lostAfter: Duration = 6.minutes
    }

    fun after(state: ConnectionState, at: Long = System.currentTimeMillis()): ConnectionProgress = when (state) {
        is ConnectionState.Connected -> ConnectionProgress(everConnected = true)
        ConnectionState.Unreachable -> ConnectionProgress(everConnected = everConnected, failures = failures + 1, failingSince = failingSince ?: at)
        ConnectionState.Idle, ConnectionState.Selecting, ConnectionState.Unauthorized, is ConnectionState.PinMismatch -> this
    }

    /** The phone has a network again: what failed while it had none says nothing of the Mac (the six minutes start over). */
    fun online(): ConnectionProgress = copy(failures = 0, failingSince = null)

    fun phase(state: ConnectionState, signals: LinkSignals = LinkSignals(), now: Long = System.currentTimeMillis()): ConnectionPhase = when (state) {
        ConnectionState.Unauthorized -> ConnectionPhase.Unpaired
        is ConnectionState.PinMismatch -> ConnectionPhase.CertificateChanged
        // No network on the phone comes first: it is not the Mac that cannot be found.
        else -> if (signals.offline) ConnectionPhase.WaitingForNetwork else when (state) {
            is ConnectionState.Connected -> when {
                signals.updating -> ConnectionPhase.Updating(state.value)
                signals.slow -> ConnectionPhase.Slow(state.value)
                else -> ConnectionPhase.Connected(state.value)
            }
            else -> {
                val since = failingSince
                if (since != null && now - since >= lostAfter.inWholeMilliseconds) ConnectionPhase.Lost else ConnectionPhase.Connecting
            }
        }
    }
}

/**
 * When the line shows the phase (user #2488, agreed with the iPhone #2500): what needs the user at once; what is still
 * being seen to (Waiting for Network, Connecting, Updating) only once things have not been well for [grace] — counted
 * from the moment they stopped being well, whichever of the three came after — so a blip says nothing; gone the
 * moment all is well again.
 */
data class ConnectionLine(
    /** When things stopped being well (milliseconds since 1970); null while they are. */
    val since: Long? = null,
) {
    companion object {
        val grace: Duration = 1.seconds
    }

    /** The phase is now [phase]. */
    fun after(phase: ConnectionPhase, now: Long): ConnectionLine = when {
        phase.isWell -> ConnectionLine()
        since != null -> this
        else -> ConnectionLine(since = now)
    }

    fun shows(phase: ConnectionPhase, now: Long): Boolean = when {
        phase.isWell -> false
        !phase.isTransient -> true
        else -> since != null && now - since >= grace.inWholeMilliseconds
    }

    /** Milliseconds until [shows] may change on its own (the grace running out); null: not until the phase changes. */
    fun due(phase: ConnectionPhase, now: Long): Long? {
        val since = since ?: return null
        if (!phase.isTransient) return null
        return (since + grace.inWholeMilliseconds - now).takeIf { it > 0 }
    }
}
