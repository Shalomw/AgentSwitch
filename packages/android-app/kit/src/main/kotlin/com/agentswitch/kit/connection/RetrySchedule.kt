package com.agentswitch.kit.connection

import kotlin.random.Random
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds

/**
 * When the Mac is looked for again after failed selections, in front (user #2488, connection-2476 plan §3; Telegram's
 * at once, 1 s, 1 s, 2 s, 4 s, then every 8 s): the first try is the moment the address is lost (or the network
 * changes, or the app comes back), then the [steps] in turn after each one that failed, the last one for as long as
 * it takes (agreed with the iPhone, #2500). Each wait is moved by up to ±[jitter] of itself (WeChat's), so phones that
 * lost the Mac together do not all come back at the same moment.
 */
data class RetrySchedule(
    val steps: List<Duration> = listOf(1.seconds, 1.seconds, 2.seconds, 4.seconds, 8.seconds),
    val jitter: Double = 0.2,
) {
    /** The wait after the `afterFailures`-th failed selection in a row; [random] is in [0, 1). */
    fun delay(afterFailures: Int, random: Double = Random.nextDouble()): Duration {
        if (afterFailures <= 0 || steps.isEmpty()) return Duration.ZERO
        val step = steps[minOf(afterFailures, steps.size) - 1]
        return step * (1 + jitter * (2 * random.coerceIn(0.0, 1.0) - 1))
    }

    companion object {
        val standard = RetrySchedule()
    }
}
