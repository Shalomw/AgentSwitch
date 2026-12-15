package com.agentswitch.kit.api

/**
 * How a room's page reads the room again and again (user #2488, connection-2476 plan §5; batch2-item5.md, agreed with
 * the iPhone and lead in #2711, #2718): only what is new, most of the time, the room read whole now and then.
 * - With messages read already, a read asks for those after the last ([Ask.after]: `GET /rooms/:id?main=1&after=N`);
 *   what comes is added to what the page has, and the rest (the room, its seats, receipts, reads, stage) stands in
 *   place of what was.
 * - Whole (no `after`, the last [whole] messages), what an `after` cannot see (one deleted, taken back, rewound): the
 *   first read, the first after [again] (the page back on screen, another address), the first after one that failed
 *   (the connection back), and every [wholeEvery] milliseconds.
 * - Exactly [most] new ones: there may be more after them (the Mac gives the earliest [most]), so the page lets go of
 *   what it has and reads the room whole at once. A whole read whose [whole] messages all come after what the page has
 *   may not reach it either: the page starts again from it.
 * - The versions (`ETag`) of the two kinds are kept apart, an `after`'s only for the same `after`.
 * - Answers are taken in the order the reads were sent, whole or not (one number for both): one that comes after a
 *   later one was taken is let go.
 * - What [Ask.after] counts from is the last message an answer brought, not one the page put in itself (the user's own,
 *   said back as it was sent): others' that came before it would be skipped.
 */
class RoomReads(
    private val now: () -> Long = System::currentTimeMillis,
    private val wholeEvery: Long = 30_000,
) {
    /** One read: its number, what it asks for (`after`: those after it; null: the room whole), with what version. */
    data class Ask(val ticket: Long, val after: Int?, val etag: String?)

    /** What the page does with an answer. */
    sealed class Take {
        /** Late (a later one was taken), or unchanged: nothing. */
        data object Nothing : Take()

        /**
         * The room as it is now: [detail] in place of the last (its messages: those the last had, with [detail]'s
         * added); [startOver]: what the page had is let go first.
         */
        data class Room(val detail: RoomDetail, val startOver: Boolean) : Take()

        /** There may be more than came: the page lets go of what it has and reads the room whole at once. */
        data object Again : Take()
    }

    private var tickets = 0L
    private var taken = 0L
    private var wholeAt: Long? = null
    private var wholeEtag: String? = null
    private var afterEtag: Pair<Int, String>? = null

    /** The last message an answer brought; null: none yet. */
    private var last: Int? = null

    /** The last whole read taken (unchanged or not), by its number; and the number after which one is wanted. */
    private var wholeTaken = 0L
    private var wholeWanted = 0L

    /** What the next read asks for. */
    @Synchronized
    fun next(): Ask {
        val ticket = ++tickets
        val from = last
        val since = wholeAt
        return if (from == null || wholeTaken <= wholeWanted || since == null || now() - since >= wholeEvery) {
            Ask(ticket, null, wholeEtag)
        } else {
            Ask(ticket, from, afterEtag?.takeIf { it.first == from }?.second)
        }
    }

    /** [ask]'s answer ([answer] null: unchanged since its version), to be put on [before] (the room the page has). */
    @Synchronized
    fun took(ask: Ask, answer: Pair<RoomDetail, String?>?, before: RoomDetail?): Take {
        if (ask.ticket < taken) return Take.Nothing
        taken = ask.ticket
        val after = ask.after
        if (after == null) {
            wholeAt = now()
            wholeTaken = ask.ticket
        }
        if (answer == null) return Take.Nothing
        val (detail, etag) = answer
        if (after == null) {
            wholeEtag = etag
            val first = detail.messages.minOfOrNull { it.seq }
            val had = last
            val startOver = had != null && first != null && detail.messages.size >= whole && first > had
            last = maxOf(if (startOver) null else had, detail.messages.maxOfOrNull { it.seq })
            return Take.Room(detail, startOver)
        }
        afterEtag = etag?.let { after to it }
        if (detail.messages.size >= most) {
            // The rest of what came is as good as ever; the messages are read whole.
            wholeWanted = tickets
            last = null
            afterEtag = null
            return Take.Again
        }
        last = maxOf(last, detail.messages.maxOfOrNull { it.seq })
        val kept = before?.messages.orEmpty().associateBy { it.seq }.toMutableMap()
        for (m in detail.messages) kept[m.seq] = m
        return Take.Room(detail.copy(messages = kept.values.sortedBy { it.seq }.takeLast(whole)), startOver = false)
    }

    /** [ask] failed: the next read is whole (the connection back, what changed meanwhile is seen). */
    @Synchronized
    fun failed(ask: Ask) {
        if (ask.ticket > taken) wholeWanted = tickets
    }

    /** The next read is whole: the page back on screen, another address. */
    @Synchronized
    fun again() {
        wholeWanted = tickets
    }

    /** The page put a message in itself (its own, said back): the next answer is a whole one, not "unchanged". */
    @Synchronized
    fun forget() {
        wholeEtag = null
        afterEtag = null
    }

    private fun maxOf(a: Int?, b: Int?): Int? = if (a == null) b else if (b == null) a else kotlin.math.max(a, b)

    companion object {
        /** How many messages a whole read brings (the Mac's `PAGE`). */
        const val whole = 200

        /** How many an `after` brings at most (the Mac's `PAGE * 5`). */
        const val most = 1000
    }
}
