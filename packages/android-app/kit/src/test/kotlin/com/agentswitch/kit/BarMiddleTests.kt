package com.agentswitch.kit

import com.agentswitch.kit.design.BarMiddle
import kotlin.test.Test
import kotlin.test.assertEquals

/** A bar's title between its two sides (lead #3395). */
class BarMiddleTests {
    @Test
    fun itTakesWhatTheSidesLeave() {
        assertEquals(700, BarMiddle.room(1080, 230, 150))
        assertEquals(0, BarMiddle.room(300, 200, 150))
    }

    @Test
    fun centredWhereThatKeepsItClearOfBothSides() {
        assertEquals(440, BarMiddle.x(1080, 230, 290, 200))
        // Halves round up, as `Alignment.Center` places them.
        assertEquals(441, BarMiddle.x(1080, 230, 290, 199))
    }

    @Test
    fun movedTowardTheNarrowerSideWhereCentredWouldRunIntoTheOther() {
        // Centred it would end at 790, past the trailing side's start (1080 - 330 = 750).
        assertEquals(250, BarMiddle.x(1080, 230, 330, 500))
        // The wider side at the start: moved toward the end.
        assertEquals(330, BarMiddle.x(1080, 330, 230, 500))
    }

    @Test
    fun aMiddleThatFillsTheRoomStartsWhereTheLeadingSideEnds() {
        assertEquals(230, BarMiddle.x(1080, 230, 330, BarMiddle.room(1080, 230, 330)))
        // Even one measured wider than its room never goes over the leading side.
        assertEquals(230, BarMiddle.x(1080, 230, 330, 600))
    }

    @Test
    fun underTheSidesWhereCentredItWouldRunIntoTheWiderOne() {
        // 1080 less twice the wider side (330): 420 stays centred between them.
        assertEquals(false, BarMiddle.below(1080, 230, 330, 420))
        assertEquals(true, BarMiddle.below(1080, 230, 330, 421))
        assertEquals(true, BarMiddle.below(1080, 330, 230, 421))
        assertEquals(false, BarMiddle.below(1080, 0, 0, 1080))
    }

    @Test
    fun theWidestWayOfTheSidesThatLeavesTheTitleWhole() {
        // Back with its word, its arrow alone, that and `…` at the end (lead #3422).
        val ways = listOf(300 to 400, 120 to 400, 120 to 130)
        assertEquals(0, BarMiddle.way(1080, 380, ways))
        assertEquals(1, BarMiddle.way(1080, 381, ways))
        assertEquals(1, BarMiddle.way(1080, 560, ways))
        assertEquals(2, BarMiddle.way(1080, 561, ways))
        assertEquals(2, BarMiddle.way(1080, 830, ways))
        // None does: the narrowest, its title cut.
        assertEquals(2, BarMiddle.way(1080, 831, ways))
        assertEquals(0, BarMiddle.way(1080, 0, listOf(300 to 400)))
    }
}
