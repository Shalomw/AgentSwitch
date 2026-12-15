package com.agentswitch.android.rooms

import com.agentswitch.kit.api.RoomFollowedTopic
import com.agentswitch.kit.api.RoomFollowedWords
import com.agentswitch.kit.api.RoomSeat
import com.agentswitch.kit.api.RoomYou
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** The name the user goes by is the Mac's (user #2355): known from its topics or rooms, forgotten when the Mac changes. */
class RoomYouNameTest {
    @AfterTest fun forget() = RoomWords.forgetYou()

    private fun topic(name: String?) = RoomFollowedTopic(room = "r", n = 1, faces = listOf(RoomSeat(handle = RoomSeat.you, kind = "user", name = name)))

    @Test
    fun aMacsNameIsNotTheNextMacs() {
        // Mac A's topics say the user is Ada: the rooms list and the topics' lines say so before any room is opened.
        RoomFollowedWords.you(listOf(topic("Ada")))?.let(RoomWords::knowYou)
        assertEquals("Ada", RoomWords.you)
        assertEquals("Ada", RoomWords.who(RoomSeat.you))
        assertEquals("Ada", RoomYou.word)
        // To Mac B, a service before faces: You, not A's name.
        RoomsStore().reset()
        assertNull(RoomYou.name)
        assertEquals("You", RoomWords.you)
        assertEquals("You", RoomYou.word)
        // B says a name, then none: as it says.
        RoomFollowedWords.you(listOf(topic("Bo")))?.let(RoomWords::knowYou)
        assertEquals("Bo", RoomWords.who(RoomSeat.you))
        RoomFollowedWords.you(listOf(topic(null)))?.let(RoomWords::knowYou)
        assertEquals("You", RoomWords.you)
        assertNull(RoomYou.name)
    }
}
