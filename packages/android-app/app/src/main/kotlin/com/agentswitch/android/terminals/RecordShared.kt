package com.agentswitch.android.terminals

import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import com.agentswitch.kit.api.RecordFile

// What a terminal's page and a session's record share without belonging to either.

/**
 * Where an answer's file opens (docs/simple-view-v0.md §5.16): the terminal page lays its Files browser over itself
 * with the file's preview on top; elsewhere (a past session's page) the Files tab goes to its folder. Null: nowhere
 * yet — the chip only copies its path.
 */
val LocalOpenMacFile = staticCompositionLocalOf<((RecordFile) -> Unit)?> { null }

/**
 * A terminal's reply being written: its words, the pictures and files its placeholders stand for, whether one is on its
 * way and how many lots of files are still read for it. One for each terminal ([ReplyDrafts]), kept while its page is
 * closed (lead #3171: the files went with the page, and the placeholders left in the words stood for nothing), and shared
 * by every page of it (lead #3314, the iPhone's review #3310): a page left open under another while the same terminal
 * is opened over it (from a notification) writes where the new one does, and what it does late (a command's answer)
 * takes off the files that went by which they are, not by the list it had.
 */
class TerminalReply(text: String = "") {
    /** The words: the reply box of every page of the terminal. */
    val box = TextFieldState(text)

    /** In the order they were added. */
    var files: List<TerminalPageModel.DraftFile> by mutableStateOf(emptyList())

    /** A reply or a command on its way, from any page of the terminal: no file joins and no other goes (lead #3182). */
    var sending: Boolean by mutableStateOf(false)

    /** Lots of files given and still read: no reply goes meanwhile (review #3135, #3179). */
    var reading: Int by mutableIntStateOf(0)
}

/** Each terminal's reply by its id, for as long as the app runs. */
object ReplyDrafts {
    private val replies = HashMap<String, TerminalReply>()

    /** Terminal [id]'s reply: the one its pages share, else a new one. */
    fun of(id: String): TerminalReply = replies.getOrPut(id) { TerminalReply() }

    /** What is kept for [id], if anything. */
    operator fun get(id: String): TerminalReply? = replies[id]

    /**
     * A terminal closed, or removed on the Mac: nothing of its reply is kept, and a page still holding it (it lingers as
     * it leaves; a command lands late) writes to one nobody opens again (review #3284).
     */
    fun forget(id: String) {
        replies.remove(id)
    }
}

/**
 * The conversation's text size on this phone (Settings › Appearance › Text Size): steps up or down from the size the
 * system is set to. The terminal's own size is its pinch.
 */
object RecordTextSize {
    const val key = "record.textStep"
    val steps = -3..4

    /** How much larger or smaller text is drawn at `step`: the iPhone's text sizes, from xSmall to the first of the larger ones. */
    fun factor(step: Int): Float = factors[(step.coerceIn(steps.first, steps.last)) - steps.first]

    private val factors = floatArrayOf(0.82f, 0.88f, 0.94f, 1f, 1.12f, 1.24f, 1.35f, 1.6f)
}

/** What is under this is read at the conversation's own text size. */
@Composable
fun RecordTextSized(step: Int, content: @Composable () -> Unit) {
    val density = LocalDensity.current
    if (step == 0) { content(); return }
    CompositionLocalProvider(LocalDensity provides Density(density.density, density.fontScale * RecordTextSize.factor(step)), content = content)
}
