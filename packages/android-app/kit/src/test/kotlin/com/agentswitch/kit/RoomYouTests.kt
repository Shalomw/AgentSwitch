package com.agentswitch.kit

import com.agentswitch.kit.api.RoomDetail
import com.agentswitch.kit.api.RoomSeat
import com.agentswitch.kit.api.RoomSummary
import com.agentswitch.kit.api.RoomYou
import com.agentswitch.kit.support.KitJson
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** The user's own name (user #591) and a member's answer relayed from its terminal (user #586). */
class RoomYouTests {
    @AfterTest fun forget() { RoomYou.name = null }

    @Test
    fun theUsersSeatSaysTheNameTheyGoBy() {
        val d = KitJson.decodeFromString(RoomDetail.serializer(), """{"room":{"id":"r"},"seats":[
            {"handle":"you","kind":"user","name":"Ada Lin"},{"handle":"bo","terminal":"t-1"}],
            "messages":[{"seq":1,"from":"bo","to":["you"],"text":"done","at":1,"relayed":true},{"seq":2,"from":"you","text":"ok","at":2}]}""")
        assertEquals("Ada Lin", d.seat(RoomSeat.you)?.name)
        assertNull(d.seat("bo")?.name)
        assertTrue(d.messages[0].relayed)
        assertFalse(d.messages[1].relayed)
        // Null: "You".
        assertNull(KitJson.decodeFromString(RoomSeat.serializer(), """{"handle":"you","kind":"user","name":null}""").name)
    }

    @Test
    fun youIsShownByNameWhereOneIsGiven() {
        assertEquals("You", RoomYou.word)
        assertEquals("bo", RoomYou.who("bo"))
        RoomYou.name = "Ada Lin"
        assertEquals("Ada Lin", RoomYou.who(RoomSeat.you))
        assertEquals("Ada Lin: 好", RoomSummary(id = "r", last = RoomSummary.Last(from = "you", text = "好")).lastLine)
        RoomYou.name = " "
        assertEquals("You", RoomYou.word)
    }

    @Test
    fun aBlankNameIsSentAsOneSpace() {
        assertEquals("Ada", RoomYou.sent("  Ada "))
        assertEquals(" ", RoomYou.sent("   "))
        assertEquals(" ", RoomYou.sent(""))
    }
}
