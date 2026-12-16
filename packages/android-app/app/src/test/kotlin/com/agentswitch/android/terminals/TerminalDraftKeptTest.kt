package com.agentswitch.android.terminals

import androidx.compose.foundation.text.input.setTextAndPlaceCursorAtEnd
import com.agentswitch.kit.api.MacPick
import com.agentswitch.kit.api.TerminalInfo
import com.agentswitch.kit.api.TerminalStatus
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel

/**
 * A terminal's reply keeps its files while its page is closed (lead #3171): the page opened again, its model made anew,
 * has them, its placeholders stand for them, and the next one picked counts on; sent or closed, nothing is kept.
 */
class TerminalDraftKeptTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)

    @BeforeTest fun clean() { ReplyDrafts.forget("t1"); ReplyDrafts.forget("t2") }
    @AfterTest fun stop() { scope.cancel(); clean() }

    private fun terminal(id: String) = TerminalInfo(id = id, harness = "claude", cwd = "/tmp/demo", name = "demo", status = TerminalStatus.Idle, createdAt = 0, lastOutputAt = 0)
    private fun page(id: String = "t1") = TerminalPageModel(terminal(id), 12f, showsScreen = false, screenId = "phone-test", scope = scope)

    @Test
    fun aPageOpenedAgainHasItsFiles() {
        val first = page()
        assertEquals(listOf("[File #1]"), first.addMacFiles(listOf(MacPick("/tmp/demo/a.txt", isFolder = false))))

        // Left, and opened again: the page makes its model anew.
        val again = page()
        assertEquals(listOf("a.txt"), again.draftFiles.map { it.name })
        assertEquals(listOf("[File #2]"), again.addMacFiles(listOf(MacPick("/tmp/demo/b.txt", isFolder = false))))
        // Another terminal has its own.
        assertTrue(page("t2").draftFiles.isEmpty())

        // Its placeholder deleted from the box: gone from what is kept too.
        again.keepDraftFiles("看 [File #2]")
        assertEquals(listOf("b.txt"), page().draftFiles.map { it.name })
        again.keepDraftFiles("")
        assertEquals(emptyList(), ReplyDrafts["t1"]?.files)
    }

    @Test
    fun aClosedTerminalKeepsNothing() {
        page().addMacFiles(listOf(MacPick("/tmp/demo/a.txt", isFolder = false)))
        ReplyDrafts.of("t1").box.setTextAndPlaceCursorAtEnd("看 [File #1]")
        ReplyDrafts.forget("t1")
        assertNull(ReplyDrafts["t1"])
        val again = page()
        assertTrue(again.draftFiles.isEmpty())
        assertEquals("", again.reply.box.text.toString())
    }
}
