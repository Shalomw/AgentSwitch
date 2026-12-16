package com.agentswitch.android.rooms

import androidx.compose.foundation.text.input.insert
import androidx.compose.ui.text.TextRange
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * A room's or a topic's box over its draft's field (lead #3144): what the user types goes into the field itself, what
 * the app writes is put into what is there then, and a token the user deletes takes its file off.
 */
class RoomDraftFieldTest {
    private fun picked(vararg names: String) = names.map { it to byteArrayOf(1) }

    @Test
    fun tokensJoinWhatIsTypedAndNothingTypedIsLost() {
        val draft = RoomDraft { }
        // Typed, and the page has not yet been told (it is told a frame later).
        draft.input.edit { insert(0, "看这张") }
        draft.attach(picked("a.png")) { null }
        assertEquals("看这张 [Image #1] ", draft.text)
        assertEquals(TextRange(draft.text.length), draft.input.selection)
        draft.input.edit { insert(length, "和那张") }
        draft.attach(picked("b.png")) { null }
        assertEquals("看这张 [Image #1] 和那张 [Image #2] ", draft.text)
        assertEquals(listOf("a.png", "b.png"), draft.attachments.map { it.name })
    }

    @Test
    fun aTokenDeletedInTheFieldTakesItsFileOff() {
        val draft = RoomDraft { }
        draft.attach(picked("a.png", "b.png")) { null }
        draft.input.edit { replace(0, "[Image #1] ".length, "") }
        draft.typedInto()
        assertEquals(listOf("b.png"), draft.attachments.map { it.name })
        // Deleted just before Send, before the page is told: it does not go.
        draft.input.edit { replace(0, length, "hi") }
        val (words, going) = draft.take()!!
        assertEquals("hi", words)
        assertTrue(going.isEmpty(), going.map { it.name }.toString())
        assertEquals("", draft.text)
    }

    @Test
    fun theOnlyTokenDeletedWithNothingWrittenSendsNothing() {
        val draft = RoomDraft { }
        draft.attach(picked("a.png")) { null }
        draft.input.edit { replace(0, length, "") }
        assertNull(draft.take())
        assertTrue(draft.attachments.isEmpty())
    }
}
