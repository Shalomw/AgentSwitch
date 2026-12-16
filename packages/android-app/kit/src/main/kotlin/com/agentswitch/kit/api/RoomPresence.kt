package com.agentswitch.kit.api

// Who is in a room and what each is at, under the room's name (user #3113; concept #2470): the members' faces, each
// ringed in its state's colour, and the one word that matters most. The iPhone's `RoomPresence.swift`.

/** The mark on its face: what it is at, as [SeatState.mark]; red once its last turn failed, at work while it retries. */
val RoomSeat.dot: SeatState.Mark
    get() {
        if (!here) return SeatState.Mark.Ended
        if (failed != null && state != SeatState.Exited) return SeatState.Mark.Red
        if (retrying && state == SeatState.Busy) return SeatState.Mark.Spinner
        return state?.mark ?: SeatState.Mark.Ended
    }

/**
 * The faces under the room's name: the members seated here, not the user; those that need the user first, then those
 * at work, then the rest as they sat down.
 */
val RoomDetail.strip: List<RoomSeat>
    get() {
        fun rank(seat: RoomSeat) = when (seat.dot) {
            SeatState.Mark.Amber, SeatState.Mark.Red -> 0
            SeatState.Mark.Spinner -> 1
            else -> 2
        }
        return seats.filter { !it.isUser && it.here }.withIndex()
            .sortedWith(compareBy({ rank(it.value) }, { it.index }))
            .map { it.value }
    }

/**
 * The members under the room's name, in place of `n Sessions` (user #2462, #3113; concept #2470): [strip]'s faces,
 * four at most, then what is left of them and what matters most: how many wait for the user (one that went wrong
 * needs the user too), else how many are at work, else how many there are: `+2 · 2 个等你`.
 */
object RoomTitleMembers {
    const val faces = 4

    fun words(seats: List<RoomSeat>): String {
        val needs = seats.count { it.dot == SeatState.Mark.Amber || it.dot == SeatState.Mark.Red }
        val busy = seats.count { it.dot == SeatState.Mark.Spinner }
        val word = when {
            needs > 0 -> "$needs 个等你"
            busy > 0 -> "$busy 个工作中"
            else -> "${seats.size} 位成员"
        }
        val more = seats.size - faces
        return if (more > 0) "+$more · $word" else word
    }
}
