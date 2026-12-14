package com.agentswitch.kit

import com.agentswitch.kit.support.OpenSourceLicenses
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * Settings › About › 开源许可 (#1124): the list the app ships, read the way its page reads it. That it is what a release
 * carries is the build's check (`:app:checkOpenSourceLicenses`); here, that every text it names is there, and in full.
 */
class OpenSourceLicensesTests {
    private val folder = File("../app/src/main/assets/licenses")
    private val libraries = OpenSourceLicenses.parse(File(folder, "libraries.txt").readText())
    private val bundled = OpenSourceLicenses.parseBundled(File(folder, "bundled.txt").readText())

    @Test
    fun theListReadsAsTheBuildChecksIt() {
        // Every line that is not a comment is a library: none dropped by the page that the build counted.
        val lines = File(folder, "libraries.txt").readLines().map { it.trim() }.filter { it.isNotEmpty() && !it.startsWith("#") }
        assertEquals(lines.size, libraries.size)
        assertEquals(libraries.size, libraries.map { it.coordinate }.toSet().size, "each library once")
        assertTrue(libraries.all { it.licenses.isNotEmpty() }, "each library has a license, not only a notice")
    }

    @Test
    fun everyTextNamedIsShippedAndTheApacheLicenseIsWhole() {
        val named = (libraries.flatMap { it.texts } + bundled.flatMap { it.texts }).toSet()
        for (text in named) assertTrue(File(folder, "$text.txt").isFile, "$text.txt")
        // The whole of the license (apache.org's LICENSE-2.0.txt), not its short header.
        val apache = File(folder, "Apache-2.0.txt").readText()
        assertEquals(11358, apache.length)
        assertTrue(apache.contains("TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION") && apache.contains("END OF TERMS AND CONDITIONS"))
        // And no file there that nothing names.
        assertEquals(named + "libraries" + "bundled", folder.listFiles()!!.map { it.name.removeSuffix(".txt") }.toSet())
    }

    @Test
    fun theTerminalOpensThePageWithItsLicenseAndNotice() {
        val sections = OpenSourceLicenses.sections(libraries)
        val terminal = sections.first()
        assertTrue(terminal.termux)
        assertEquals("Termux terminal-view", terminal.title)
        assertEquals(listOf("Apache-2.0"), terminal.licenses)
        assertEquals(listOf("NOTICE-android-terminal-emulator"), terminal.notices)
        assertEquals(listOf("terminal-emulator, terminal-view · v0.118.3"), terminal.packages.map { it.line })
        // Each library in one section only, and all of them somewhere.
        assertEquals(libraries.size, sections.sumOf { it.count })
        assertEquals(1, sections.count { it.termux })
        val titles = sections.drop(1).map { it.title }
        assertEquals("Apache License 2.0", titles.first(), "most libraries first")
        assertTrue("Apache License 2.0 + BSD 3-Clause · libyuv" in titles)
        assertTrue("BSD 3-Clause · Protocol Buffers" in titles)
        assertTrue("MIT · Checker Framework" in titles)
        assertEquals(listOf("NOTICE-jakarta-inject"), sections[1].notices)
    }

    @Test
    fun theMonospaceFontEndsThePageWithItsLicense() {
        // review #1168 ①: the font in res/font is the app's own file, from JetBrains Mono, under the SIL OFL.
        assertEquals(listOf("res/font/jetbrains_mono.ttf"), bundled.map { it.path })
        assertTrue(File("../app/src/main/res/font/jetbrains_mono.ttf").isFile)
        val last = OpenSourceLicenses.sections(libraries, bundled).last()
        assertEquals("SIL Open Font License 1.1 · JetBrains Mono", last.title)
        assertEquals(listOf("JetBrains Mono"), last.files.map { it.name })
        assertTrue(last.packages.isEmpty())
        val ofl = File(folder, "OFL-1.1-jetbrains-mono.txt").readText()
        assertTrue(ofl.contains("Copyright 2020 The JetBrains Mono Project Authors") && ofl.contains("SIL OPEN FONT LICENSE Version 1.1"))
        // A line of the wrong shape is left out by the page (the build refuses it first).
        assertEquals(emptyList(), OpenSourceLicenses.parseBundled("a\tb\tc\nres/x\tX\t1\t\nres/y\tY\tOFL"))
    }

    @Test
    fun aGroupReadsAsOneLine() {
        val libs = OpenSourceLicenses.parse(
            """
            # a comment
            g.a:x:1.0	Apache-2.0
            g.a:y:1.0	Apache-2.0
            g.b:z:2.0	MIT-checker-qual NOTICE-x
            g.b:w:3.0	MIT-checker-qual
            not a line
            g.c:v	Apache-2.0
            g.c:u:1.0
            """.trimIndent(),
        )
        assertEquals(listOf("g.a:x:1.0", "g.a:y:1.0", "g.b:z:2.0", "g.b:w:3.0"), libs.map { it.coordinate })
        val sections = OpenSourceLicenses.sections(libs)
        assertEquals(listOf("Apache License 2.0", "MIT · Checker Framework"), sections.map { it.title })
        assertEquals(listOf("x, y · 1.0"), sections[0].packages.map { it.line })
        assertEquals(listOf("w 3.0, z 2.0"), sections[1].packages.map { it.line })
        assertEquals(listOf("NOTICE-x"), sections[1].notices)
    }
}
