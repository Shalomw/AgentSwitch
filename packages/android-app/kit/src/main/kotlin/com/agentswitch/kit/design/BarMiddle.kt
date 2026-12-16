package com.agentswitch.kit.design

import kotlin.math.roundToInt

/**
 * Where a bar's middle (the title and what is under it) goes between the bar's two sides, in pixels (lead #3395: at 200%
 * `Cancel` ran into the title, which was held 96dp from each edge whatever the sides took). It gets the width the sides
 * leave; it is centred on the bar where that keeps it clear of both, else moved toward the narrower side, as the
 * iPhone's bar does. The sides' own padding keeps them apart from it.
 */
object BarMiddle {
    /** The most the middle may take: the bar less both sides. */
    fun room(bar: Int, start: Int, end: Int): Int = (bar - start - end).coerceAtLeast(0)

    /**
     * Where it goes on a line of its own under the sides instead (the Files page, Add to Reply; lead #3400: `Cancel` ran
     * into the title): as wide as it wants (`natural`), it would not stay centred clear of both sides.
     */
    fun below(bar: Int, start: Int, end: Int, natural: Int): Boolean = natural > bar - 2 * maxOf(start, end)

    /** Its left edge. Halves round as Compose's `Alignment.Center` rounds them, so a middle that fits moves no pixel. */
    fun x(bar: Int, start: Int, end: Int, middle: Int): Int =
        ((bar - middle) / 2f).roundToInt().coerceAtMost(bar - end - middle).coerceAtLeast(start)

    /**
     * Which of a bar's ways of drawing its sides it takes (`sides`: each way's start and end widths, from the widest to
     * the narrowest): the first that leaves the middle the least it asks (`least`: the title whole), else the narrowest.
     * The topic page's: back with its word; back's arrow alone; that and `…` for the words at the end (lead #3422).
     */
    fun way(bar: Int, least: Int, sides: List<Pair<Int, Int>>): Int =
        sides.indexOfFirst { (start, end) -> least <= room(bar, start, end) }.takeIf { it >= 0 } ?: sides.lastIndex
}
