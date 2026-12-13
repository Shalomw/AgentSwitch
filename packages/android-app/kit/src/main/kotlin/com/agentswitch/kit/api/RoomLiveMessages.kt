package com.agentswitch.kit.api

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull

/**
 * The rooms of `GET /live` (the island's feed): each with its last message, and whether that one is for the user —
 * naming the user, answering what the user said, or said by another in a topic the user follows (user #782). Only what
 * the phones' notifications read; the rest of the snapshot is left.
 */
@Serializable
data class LiveRooms(
    val rooms: List<Room> = emptyList(),
    /** The service's clock when it answered. */
    val now: Long = 0,
) {
    @Serializable
    data class Room(
        val id: String,
        val name: String = "",
        val last: Last? = null,
        /** Set on a room of another node the Mac uses (not sent to a phone, but kept out if it is). */
        val node: JsonElement? = null,
    ) {
        val own: Boolean get() = node == null || node is JsonNull
    }

    @Serializable
    data class Last(val seq: Int = 0, val from: String = "", val text: String = "", val at: Long = 0, val toYou: Boolean = false)

    /** This Mac's own rooms. */
    val ownRooms: List<Room> get() = rooms.filter { it.own }
}

/**
 * A room's new message for the user, picked out of each `GET /live` (iOS `LiveMessages`, the Mac's `LivePresenter`,
 * user #340, #782): the last message of a room, newer than the one seen before, for the user, and not in the room on
 * screen. The first read after the phone starts (or changes Mac) takes what is there as seen; after it, a room seen for
 * the first time says its message only when it was just said.
 */
class RoomLiveMessages {
    private val seen = HashMap<String, Int>()
    private var started = false

    /** The rooms whose new message for the user is to be told. `watching`: the room on screen, if any. */
    fun receive(feed: LiveRooms, watching: String?): List<LiveRooms.Room> {
        val said = ArrayList<LiveRooms.Room>()
        for (room in feed.ownRooms) {
            val last = room.last ?: continue
            val was = seen[room.id]
            seen[room.id] = maxOf(last.seq, was ?: 0)
            if (!started || !last.toYou || last.seq <= (was ?: 0) || room.id == watching) continue
            if (was != null || feed.now - last.at < freshMs) said += room
        }
        started = true
        return said
    }

    /** Another Mac, or the same one paired again: nothing is seen yet. */
    fun reset() {
        seen.clear()
        started = false
    }

    companion object {
        /** A message first seen this long after it was said is not told. */
        const val freshMs: Long = 10_000
    }
}

/** `GET /live`'s rooms; null from a service without it. */
suspend fun AgentSwitchAPI.liveRooms(): LiveRooms? =
    try { get(listOf("live"), LiveRooms.serializer()) }
    catch (e: APIError.Http) { if (e.status == 404) null else throw e }

/** What a room's notification says: `@daemon：好了` (the room's name is its title). */
fun LiveRooms.Last.notice(): String = "${if (from == RoomSeat.you) RoomYou.word else "@$from"}：$text"
