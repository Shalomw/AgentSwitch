package com.agentswitch.android.design

import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.insert
import androidx.compose.ui.text.TextRange
import com.agentswitch.android.terminals.putTokens
import kotlin.test.Test
import kotlin.test.assertEquals

/**
 * What the app writes into a field over a state (lead #3144): only what differs changes, the caret where it is said to
 * go, and what the user typed stays.
 */
class FieldEditTest {
    @Test
    fun onlyWhatDiffersChangesAndTheCaretGoesAfterIt() {
        val state = TextFieldState("abcdef", TextRange(1))
        state.become("abXYef")
        assertEquals("abXYef", state.text.toString())
        assertEquals(TextRange(4), state.selection, "after what changed")
        state.become("abXYef!", caret = 2)
        assertEquals(TextRange(2), state.selection)
        // The same text: nothing changes, the caret stays where the user put it.
        state.edit { selection = TextRange(5) }
        state.become("abXYef!")
        assertEquals(TextRange(5), state.selection)
        state.become("")
        assertEquals("", state.text.toString())
        assertEquals(TextRange(0), state.selection)
    }

    @Test
    fun aTerminalsTokensGoWhereTheCaretIsWhenTheBoxHasTheKeyboard() {
        val state = TextFieldState("look here", TextRange(4))
        state.putTokens(listOf("[Image #1]"), focused = true)
        assertEquals("look [Image #1] here", state.text.toString())
        assertEquals(TextRange(15), state.selection, "after the token, the space there not doubled")
        // Typed on where the caret is, as the user would.
        state.edit { insert(selection.end, " and") }
        assertEquals("look [Image #1] and here", state.text.toString())
        // Without the keyboard: at the end.
        state.putTokens(listOf("[Image #2]"), focused = false)
        assertEquals("look [Image #1] and here [Image #2] ", state.text.toString())
        assertEquals(TextRange(state.text.length), state.selection)
    }
}
