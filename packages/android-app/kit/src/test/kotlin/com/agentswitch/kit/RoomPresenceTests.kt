package com.agentswitch.kit

import com.agentswitch.kit.api.RoomDetail
import com.agentswitch.kit.api.RoomInfo
import com.agentswitch.kit.api.RoomSeat
import com.agentswitch.kit.api.RoomTitleLine
import com.agentswitch.kit.api.RoomTitleLine.Way
import com.agentswitch.kit.api.RoomTitleMembers
import com.agentswitch.kit.api.SeatState
import com.agentswitch.kit.api.dot
import com.agentswitch.kit.api.strip
import com.agentswitch.kit.support.KitJson
import kotlinx.serialization.json.JsonNull
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** The members under the room's name (user #3113; concept #2470; the iPhone's `RoomPresenceTests`). */
class RoomPresenceTests {
    private fun seat(json: String): RoomSeat = KitJson.decodeFromString(RoomSeat.serializer(), json)

    private fun seats(states: List<String>): List<RoomSeat> = states.mapIndexed { i, s ->
        if (s == "failed") seat("""{"handle":"m$i","kind":"session","state":"idle","failed":{"at":1,"line":"x"}}""")
        else seat("""{"handle":"m$i","kind":"session","state":"$s"}""")
    }

    @Test
    fun theMacsWordsOfASeatAreRead() {
        val failed = seat("""{"handle":"a","state":"idle","failed":{"at":5,"line":"API Error: 500"},"retrying":{"at":9},"elsewhere":true,"compacting":true}""")
        assertEquals(5L, failed.failed?.at)
        assertEquals("API Error: 500", failed.failed?.line)
        assertTrue(failed.retrying)
        assertTrue(failed.elsewhere)
        assertTrue(failed.compacting)
        // None said, or said as null: none.
        val plain = seat("""{"handle":"b","state":"busy","failed":null,"retrying":null,"elsewhere":null}""")
        assertNull(plain.failed)
        assertFalse(plain.retrying)
        assertFalse(plain.elsewhere)
        assertFalse(seat("""{"handle":"c"}""").retrying)
        // Whatever the Mac says of retrying, given, counts; a null made here does not.
        assertTrue(seat("""{"handle":"d","retrying":true}""").retrying)
        assertFalse(RoomSeat(handle = "e", retryingSaid = JsonNull).retrying)
    }

    @Test
    fun theMarkOnAFace() {
        assertEquals(SeatState.Mark.Red, seats(listOf("failed")).single().dot)
        // An ended one that once failed is ended.
        assertEquals(SeatState.Mark.Ended, seat("""{"handle":"a","state":"exited","failed":{"at":1,"line":"x"}}""").dot)
        assertEquals(SeatState.Mark.Spinner, seat("""{"handle":"a","state":"busy","retrying":{"at":1}}""").dot)
        assertEquals(SeatState.Mark.Amber, seat("""{"handle":"a","state":"waiting"}""").dot)
        assertEquals(SeatState.Mark.Ready, seat("""{"handle":"a","state":"idle"}""").dot)
        // Gone from the room, or a state this app does not know: ended.
        assertEquals(SeatState.Mark.Ended, seat("""{"handle":"a","state":"waiting","left":5}""").dot)
        assertEquals(SeatState.Mark.Ended, seat("""{"handle":"a","state":"dreaming"}""").dot)
    }

    @Test
    fun theFacesAreTheMembersHereThoseThatNeedTheUserFirst() {
        val all = seats(listOf("idle", "busy", "waiting", "failed")) +
            seat("""{"handle":"you","kind":"user"}""") +
            seat("""{"handle":"gone","state":"waiting","left":5}""") +
            seat("""{"handle":"m9","state":"idle"}""")
        val strip = RoomDetail(room = RoomInfo(id = "r", name = "编的群"), seats = all).strip
        assertEquals(listOf("m2", "m3", "m1", "m0", "m9"), strip.map { it.handle })
    }

    @Test
    fun theWordsUnderTheRoomsName() {
        assertEquals("1 个等你", RoomTitleMembers.words(seats(listOf("waiting", "busy", "idle"))))
        assertEquals("+2 · 2 个等你", RoomTitleMembers.words(seats(listOf("waiting", "failed", "busy", "busy", "idle", "idle"))))
        assertEquals("2 个工作中", RoomTitleMembers.words(seats(listOf("busy", "busy", "idle"))))
        assertEquals("4 位成员", RoomTitleMembers.words(seats(listOf("idle", "idle", "idle", "idle"))), "four: no +0")
        assertEquals("+1 · 5 位成员", RoomTitleMembers.words(seats(listOf("idle", "idle", "idle", "idle", "idle"))))
        assertFalse(RoomTitleMembers.words(seats(listOf("waiting"))).contains("。"))
    }

    @Test
    fun narrowerTheLineLosesFacesAndWordsButNeitherThePauseNorTheTime() {
        val six = seats(listOf("waiting", "failed", "busy", "busy", "idle", "idle"))
        assertEquals(
            listOf(
                Way(4, "+2 · 2 个等你 · Paused · 5 小时后解散"),
                Way(4, "+2 · 2 个等你 · Paused · 5h后解散"),
                Way(4, "2 个等你 · Paused · 5h后解散"),
                Way(3, "2 个等你 · Paused · 5h后解散"),
                Way(2, "2 个等你 · Paused · 5h后解散"),
                Way(1, "2 个等你 · Paused · 5h后解散"),
                Way(1, "Paused · 5h后解散"),
                Way(0, "Paused · 5h后解散"),
                Way(0, "‖ 5h后解散"),
            ),
            RoomTitleLine.ways(six, 6, paused = true, life = "5 小时后解散", lifeShort = "5h后解散"),
        )
        // Neither paused nor dissolving: the one face and its word last; four or fewer, no `+n` to leave out.
        assertEquals(
            listOf(Way(3, "1 个工作中"), Way(2, "1 个工作中"), Way(1, "1 个工作中")),
            RoomTitleLine.ways(seats(listOf("busy", "idle", "idle")), 3, paused = false, life = null, lifeShort = null),
        )
        // Only paused: nothing shorter to say of it.
        assertEquals(
            listOf(Way(1, "1 位成员 · Paused"), Way(1, "Paused"), Way(0, "Paused"), Way(0, "‖")),
            RoomTitleLine.ways(seats(listOf("idle")), 1, paused = true, life = null, lifeShort = null),
        )
        // None seated: how many sessions, then without them.
        assertEquals(
            listOf(Way(0, "3 Sessions · 23 分钟后解散"), Way(0, "3 Sessions · 23m后解散"), Way(0, "23m后解散")),
            RoomTitleLine.ways(emptyList(), 3, paused = false, life = "23 分钟后解散", lifeShort = "23m后解散"),
        )
        assertEquals(listOf(Way(0, "1 Session")), RoomTitleLine.ways(emptyList(), 1, paused = false, life = null, lifeShort = null))
        // None seated and paused: the same last.
        assertEquals(Way(0, "‖ 23m后解散"), RoomTitleLine.ways(emptyList(), 3, paused = true, life = "23 分钟后解散", lifeShort = "23m后解散").last())
        // Every way keeps the pause and the time; the screen reader hears the widest.
        for (way in RoomTitleLine.ways(six, 6, paused = true, life = "5 小时后解散", lifeShort = "5h后解散")) {
            assertTrue((way.text.contains("Paused") || way.text.startsWith("‖")) && way.text.contains("后解散"), way.toString())
        }
        assertEquals("+2 · 2 个等你 · Paused · 5 小时后解散", RoomTitleLine.spoken(six, 6, paused = true, life = "5 小时后解散"))
    }
}
