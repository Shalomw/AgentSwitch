package com.agentswitch.kit

import com.agentswitch.kit.api.RoomMentions
import com.agentswitch.kit.api.RoomSeat
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** `Mention` on a member's card, in a room's box or a topic's (review #3305; the iPhone's `mention`). */
class RoomMentionsTests {
    @Test
    fun aMemberIsNamedAtTheEnd() {
        assertEquals("@ios ", RoomMentions.added("", "ios"))
        assertEquals("看这个 @ios ", RoomMentions.added("看这个", "ios"))
        assertEquals("看这个 @ios ", RoomMentions.added("看这个 ", "ios"))
        assertEquals("看这个\n@ios ", RoomMentions.added("看这个\n", "ios"))
        assertEquals("@web @ios ", RoomMentions.added("@web ", "ios"))
    }

    @Test
    fun theUserIsNotNamed() {
        assertNull(RoomMentions.added("看这个", RoomSeat.you))
    }
}
