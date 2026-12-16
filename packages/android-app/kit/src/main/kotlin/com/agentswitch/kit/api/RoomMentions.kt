package com.agentswitch.kit.api

/**
 * A member named from its card (`Mention`), in the box being written: `@handle ` at the end, a space before it unless
 * the words already end in one or a new line. Null for the user, who is not named (the room's page and a topic's).
 */
object RoomMentions {
    fun added(draft: String, handle: String): String? {
        if (handle == RoomSeat.you) return null
        val gap = if (draft.isEmpty() || draft.endsWith(" ") || draft.endsWith("\n")) "" else " "
        return "$draft$gap@$handle "
    }
}
