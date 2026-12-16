package com.agentswitch.android.rooms

import com.agentswitch.kit.api.RoomFilePath
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

/**
 * A topic's box is kept by the room's page (lead #3171): the topic left and opened again, its page's model made anew,
 * has what was written, the pictures picked and 同时发送到群 as they were; another topic has its own; what the box says
 * goes to the page open now.
 */
class RoomTopicKeptTest {
    private fun picked(vararg names: String) = names.map { it to byteArrayOf(1) }

    @Test
    fun aTopicOpenedAgainHasItsBoxAsItWasLeft() {
        val room = RoomPageModel("r")
        val first = RoomTopicModel(room, 5)
        first.draft = "看这张"
        first.writing.attach(picked("a.png")) { null }
        first.alsoRoom = true

        // Left, and opened again: the page makes its model anew.
        val again = RoomTopicModel(room, 5)
        assertSame(first.writing, again.writing)
        assertEquals("看这张 [Image #1] ", again.draft)
        assertEquals(listOf("a.png"), again.writing.attachments.map { it.name })
        assertTrue(again.alsoRoom)

        // Another topic, and the room's own box, have theirs.
        val other = RoomTopicModel(room, 6)
        assertEquals("", other.draft)
        assertTrue(other.writing.attachments.isEmpty())
        assertFalse(other.alsoRoom)
        assertEquals("", room.draft)

        // What the box says goes to the page open now, not the one left.
        again.writing.attach(picked(*Array(20) { "p$it.png" })) { null }
        assertNull(first.error)
        assertTrue(again.error.orEmpty().startsWith("一条消息最多带"), again.error)
    }

    @Test
    fun aTopicLeftIsLetGoOf() {
        val room = RoomPageModel("r")
        val first = RoomTopicModel(room, 5)
        first.leave()
        // Nothing the box says reaches the page left (it no longer holds it), and the box is still the topic's.
        first.writing.attach(picked(*Array(20) { "p$it.png" })) { null }
        assertNull(first.error)
        assertEquals(RoomFilePath.maxPerMessage, RoomTopicModel(room, 5).writing.attachments.size)

        // A page left after another opened on the topic lets go of nothing of the new one's.
        val second = RoomTopicModel(room, 5)
        val third = RoomTopicModel(room, 5)
        second.leave()
        third.writing.attach(picked("q.png")) { null }
        assertTrue(third.error.orEmpty().startsWith("一条消息最多带"), third.error)
        assertNull(second.error)
    }

    @Test
    fun aRoomOpenedAgainStartsEmpty() {
        RoomTopicModel(RoomPageModel("r"), 5).draft = "看这张"
        // The room's page made anew (the room left): its topics' boxes went with it, as its own box does.
        assertEquals("", RoomTopicModel(RoomPageModel("r"), 5).draft)
    }
}
