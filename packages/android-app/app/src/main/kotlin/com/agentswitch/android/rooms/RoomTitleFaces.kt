package com.agentswitch.android.rooms

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import com.agentswitch.android.design.LocalLook
import com.agentswitch.android.design.Theme
import com.agentswitch.android.design.mono
import com.agentswitch.kit.api.RoomSeat
import com.agentswitch.kit.api.RoomTitleMembers
import com.agentswitch.kit.api.SeatState
import com.agentswitch.kit.api.dot

/**
 * The members under the room's name, in place of `n Sessions` (user #3113; concept #2470; the iPhone's
 * `RoomTitleFaces`): `seats` ([com.agentswitch.kit.api.strip]) as faces overlapping, four at most, round in the classic
 * look and square in the pixel one, each ringed in its state's colour (amber waits for the user, red went wrong, the
 * working colour at work, none otherwise), then the one word that matters most ([RoomTitleMembers]). Read out as one:
 * Members, and the words.
 */
@Composable
fun RoomTitleFaces(seats: List<RoomSeat>, modifier: Modifier = Modifier) {
    val words = RoomTitleMembers.words(seats)
    val classic = LocalLook.current.isClassic
    Row(
        modifier.clearAndSetSemantics { contentDescription = "Members"; stateDescription = words },
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy((-4).dp)) {
            for (seat in seats.take(RoomTitleMembers.faces)) TitleFace(seat, classic)
        }
        Text(words, color = Theme.secondaryInk, style = mono(11), maxLines = 1)
    }
}

/** One face: the page's ground around it keeps it off the one before; its ring, its state's colour. */
@Composable
private fun TitleFace(seat: RoomSeat, classic: Boolean) {
    val ring = when (seat.dot) {
        SeatState.Mark.Amber -> Theme.waiting
        SeatState.Mark.Red -> Theme.failed
        SeatState.Mark.Spinner -> Theme.busy
        else -> null
    }
    val shape = if (classic) CircleShape else RectangleShape
    Box(
        Modifier.background(Theme.base, shape)
            .then(if (ring != null) Modifier.border(1.5.dp, ring, shape) else Modifier)
            .padding(1.5.dp),
    ) {
        RoomAvatarView(seat, Modifier.clip(shape), side = 15.dp)
    }
}
