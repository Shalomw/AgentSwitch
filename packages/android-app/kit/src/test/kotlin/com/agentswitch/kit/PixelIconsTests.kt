package com.agentswitch.kit

import com.agentswitch.kit.design.PixelArt
import com.agentswitch.kit.design.PixelIcon
import com.agentswitch.kit.live.ShadedSprite
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

class PixelIconsTests {
    @Test
    fun testAll92IconsHaveValidRectangularGridsAndAllowedGlyphs() {
        assertEquals(92, PixelIcon.all.size, "Expected 92 PixelIcon entries (78 Mac v2 + 14 mobile)")
        val allowed = setOf('.', '#', ':')
        for ((name, icon) in PixelIcon.all) {
            assertTrue(icon.rows.isNotEmpty(), "$name must not be empty")
            val w = icon.width
            val h = icon.height
            assertTrue(w in 7..13 && h in 7..13, "$name dimensions out of range ($w x $h)")
            assertTrue(icon.rows.all { it.length == w }, "$name must be rectangular")
            assertTrue(icon.rows.all { row -> row.all { it in allowed } }, "$name must use only '.', '#', ':'")
            assertTrue(icon.cells.isNotEmpty(), "$name must have at least one lit cell")
        }
    }

    @Test
    fun testAllSixAgentsMapToMonochromeCLIMarks() {
        val harnesses = listOf("claude-code", "codex", "opencode", "pi", "grok", "agy")
        val marks = harnesses.map { h -> assertNotNull(PixelIcon.agent(h), "Missing mark for $h") }
        assertEquals(6, marks.toSet().size, "Each CLI agent must have a distinct pixel mark")
        for (h in harnesses) {
            assertEquals(PixelIcon.agent(h), PixelIcon.standing(PixelArt.agents.getValue(h)))
            assertEquals(PixelIcon.agent(h), PixelIcon.forShaded(ShadedSprite.agents.getValue(h)))
        }
    }

    @Test
    fun testMobileSymbolsAndShadedSpritesMapCleanly() {
        for (sym in listOf("wifi.slash", "camera", "photo", "qrcode", "trash", "square.and.arrow.up", "keyboard", "keyboard.chevron.compact.down", "pause.fill", "hand.raised.fill")) {
            assertNotNull(PixelIcon.forSymbol(sym), "Missing symbol mapping for $sym")
        }
        assertEquals(PixelIcon.terminals, PixelIcon.forShaded(ShadedSprite.terminals))
        assertEquals(PixelIcon.dispatch, PixelIcon.forShaded(ShadedSprite.dispatch))
        assertEquals(PixelIcon.browser, PixelIcon.forShaded(ShadedSprite.browser))
        assertEquals(PixelIcon.settings, PixelIcon.forShaded(ShadedSprite.settings))
        assertEquals(PixelIcon.lock, PixelIcon.forShaded(ShadedSprite.lock))
        assertEquals(PixelIcon.share, PixelIcon.standing(PixelArt.share))
        assertEquals(PixelIcon.trash, PixelIcon.standing(PixelArt.trash))
    }

    @Test
    fun testPhysicalPixelSnappingIsWholePositivePixels() {
        for (density in listOf(1f, 2f, 2.625f, 3f, 3.5f)) {
            for (tier in PixelIcon.Tier.entries) {
                val px = PixelIcon.cellPx(density, tier.targetDp)
                assertTrue(px >= 1f && px == kotlin.math.floor(px), "Expected integer px >= 1 at density=$density tier=$tier, got $px")
            }
        }
    }
}
