package com.agentswitch.android.rooms

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.agentswitch.android.design.LocalLook
import com.agentswitch.android.design.Theme
import com.agentswitch.android.design.mono
import com.agentswitch.kit.api.RoomLife
import com.agentswitch.kit.api.RoomSeat
import com.agentswitch.kit.api.RoomTitleLine
import com.agentswitch.kit.api.SeatState
import com.agentswitch.kit.api.dot

/**
 * The line under the room's name (user #3113; concept #2470; the iPhone's `RoomTitleFaces`): `seats`
 * ([com.agentswitch.kit.api.strip]) as faces overlapping, four at most, round in the classic look and square in the
 * pixel one, each ringed in its state's colour (amber waits for the user, red went wrong, the working colour at work,
 * none otherwise), then the one word that matters most ([RoomTitleMembers]), whether the room is paused and when it
 * dissolves; `n Sessions` while none is seated. Where the bar is narrow (review #3320), the first of
 * [RoomTitleLine.ways] that fits: fewer faces, shorter words, never without the pause nor the time. Read out as one,
 * whatever is shown: Members, and all of it.
 */
@Composable
fun RoomTitleFaces(seats: List<RoomSeat>, sessions: Int, paused: Boolean, endsAt: Long?, now: Long, modifier: Modifier = Modifier) {
    val classic = LocalLook.current.isClassic
    val style = mono(11)
    val life = RoomLife.says(endsAt, now)
    val ways = remember(seats, sessions, paused, life) {
        RoomTitleLine.ways(seats, sessions, paused, life, RoomLife.saysShort(endsAt, now))
    }
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    BoxWithConstraints(modifier.clearAndSetSemantics { contentDescription = "Members"; stateDescription = ways.first().text }) {
        // In pixels as the rows lay them out: each face its own rounded side, each step over and the gap rounded
        // (review #3335: 18dp rounded once came a pixel short of three faces' sides).
        val room = constraints.maxWidth
        val (face, over, apart) = with(density) { Triple(faceSide.roundToPx(), (-faceOverlap).roundToPx(), gap.roundToPx()) }
        val way = ways.firstOrNull { way ->
            val faces = if (way.faces == 0) 0 else face * way.faces + over * (way.faces - 1) + (if (way.text.isEmpty()) 0 else apart)
            val text = if (way.text.isEmpty()) 0 else measurer.measure(way.text, style, maxLines = 1, softWrap = false).size.width
            faces + text <= room
        } ?: ways.last()
        Row(horizontalArrangement = Arrangement.spacedBy(gap), verticalAlignment = Alignment.CenterVertically) {
            if (way.faces > 0) Row(horizontalArrangement = Arrangement.spacedBy(-faceOverlap)) {
                for (seat in seats.take(way.faces)) TitleFace(seat, classic)
            }
            if (way.text.isNotEmpty()) Text(way.text, color = Theme.secondaryInk, style = style, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** A face's side under the name with the ground around it, fixed ([TitleFace]); how far the next one lies over it; the gap to the words. */
private val faceSide = 18.dp
private val faceOverlap = 4.dp
private val gap = 4.dp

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
        Modifier.size(faceSide).background(Theme.base, shape)
            .then(if (ring != null) Modifier.border(1.5.dp, ring, shape) else Modifier)
            .padding(1.5.dp),
        contentAlignment = Alignment.Center,
    ) {
        RoomAvatarView(seat, Modifier.clip(shape), side = faceSide - 3.dp)
    }
}
