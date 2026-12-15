package com.agentswitch.kit

import com.agentswitch.kit.api.RoomAttachTokens
import com.agentswitch.kit.api.RoomMarkdown
import com.agentswitch.kit.api.RoomRun
import com.agentswitch.kit.api.RoomSessionSearch
import com.agentswitch.kit.api.TerminalInfo
import com.agentswitch.kit.api.TerminalProfile
import com.agentswitch.kit.api.TerminalStatus
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** The box's attachment tokens, the add-sessions search and a message's Markdown (the Mac's 2026-11-23 change). The iPhone's RoomTests. */
class RoomComposeTests {
    @Test
    fun attachTokensStandForFilesInTheBox() {
        val t = RoomAttachTokens()
        assertEquals("[Image #1]", t.add("1", "photo-1.jpg"))
        assertEquals("[Image #2]", t.add("2", "photo-2.PNG"))
        assertEquals("[File notes.md]", t.add("/a/notes.md"))
        assertEquals("[File notes.md #2]", t.add("/b/notes.md"))
        assertEquals("[Image #1]", t.add("1", "photo-1.jpg"))
        assertEquals(emptyList(), t.gone(""))
        assertEquals(emptyList(), t.gone("看 [Image #1] [Image #2] [File notes.md] [File notes.md #2]"))
        assertEquals(listOf("2"), t.gone("看 [Image #1] [File notes.md] [File notes.md #2]"))
        assertEquals("[File notes.md]", t.forget("/a/notes.md"))
        assertEquals("[Image #2]", t.add("3", "x.heic"))
        assertEquals("看 [Image #1] ", RoomAttachTokens.appended(listOf("[Image #1]"), "看"))
        assertEquals("[Image #1] [Image #2] ", RoomAttachTokens.appended(listOf("[Image #1]", "[Image #2]"), ""))
        assertEquals("看 这个", RoomAttachTokens.removing("[Image #1]", "看 [Image #1] 这个"))
    }

    @Test
    fun addSessionsSearch() {
        val a = TerminalInfo(id = "t1", harness = "claude-code", cwd = "/Users/u/Work/api", model = "claude-opus-5-5", name = "修复登录", status = TerminalStatus.Idle,
            createdAt = 1, lastOutputAt = 1, profile = TerminalProfile(name = "Work"))
        val b = TerminalInfo(id = "t2", harness = "codex", cwd = "/Users/u/Play/site", model = "gpt-6-luna", name = "Site", status = TerminalStatus.Idle, createdAt = 1, lastOutputAt = 1)
        val all = listOf(a, b)
        fun ids(q: String) = RoomSessionSearch.filter(all, q).map { it.id }
        assertEquals(listOf("t1", "t2"), ids("  "))
        assertEquals(listOf("t1"), ids("登录"))
        assertEquals(listOf("t2"), ids("CODEX"))
        assertEquals(listOf("t1"), ids("claude code"))
        assertEquals(listOf("t1"), ids("opus 5.5"))
        assertEquals(listOf("t2"), ids("luna"))
        assertEquals(listOf("t1"), ids("work"))
        assertEquals(listOf("t2"), ids("play/site"))
        assertEquals(emptyList(), ids("nothing"))
    }

    @Test
    fun markdownOfAMessage() {
        val cjk = RoomMarkdown.runs("**原因**：dpsk", lineStart = true)
        assertEquals("原因：dpsk", cjk.text)
        assertEquals(listOf("原因"), cjk.runs.filter { it.bold }.map { it.text })
        val list = RoomMarkdown.runs("# 结果\n- *过期*的令牌\n  * 二级\n+ ~~旧~~\n2 * 3 = 6", lineStart = true)
        assertEquals("结果\n• 过期的令牌\n  • 二级\n• 旧\n2 * 3 = 6", list.text)
        assertEquals(listOf("结果"), list.runs.filter { it.bold }.map { it.text })
        assertTrue(list.runs.any { it.italic && it.text == "过期" })
        assertTrue(list.runs.any { it.strikethrough && it.text == "旧" })
        val link = RoomMarkdown.runs("看 [文档](https://example.com/a)", lineStart = true)
        assertEquals("看 文档", link.text)
        assertEquals("https://example.com/a", link.runs.firstNotNullOf { it.link })
        // A stretch after a mention does not start a line: its `-` stays; the spaces around it stay too.
        assertEquals("- x", RoomMarkdown.runs("- x", lineStart = false).text)
        assertEquals(" 你好 ", RoomMarkdown.runs(" 你好 ", lineStart = false).text)
        // An attachment token stays as typed.
        assertEquals("看 [Image #1] ", RoomMarkdown.runs("看 [Image #1] ", lineStart = true).text)
    }

    /** Lead #2553: a `**` before a `code` or an @name, its pair after it — bold all through, not stars as typed. */
    @Test
    fun boldAroundCodeOrAMentionCloses() {
        fun shown(runs: List<RoomRun>) = runs.joinToString("") {
            when (it) {
                is RoomRun.Words -> it.run.text
                is RoomRun.Code -> "`${it.text}`"
                is RoomRun.Mention -> "@${it.name}"
            }
        }
        val code = RoomMarkdown.message("**2. `env_start_failed` (abc)：「x 未收到启动请求」。**", handles = null)
        assertEquals("2. `env_start_failed` (abc)：「x 未收到启动请求」。", shown(code))
        assertTrue(code.all { (it as? RoomRun.Words)?.run?.bold ?: (it as? RoomRun.Code)?.bold ?: false }, "$code")
        assertEquals(RoomRun.Code("env_start_failed", bold = true), code[1])

        val mention = RoomMarkdown.message("**@ios 看一下**", handles = setOf("ios"))
        assertEquals(listOf(RoomRun.Mention("ios", bold = true), RoomRun.Words(com.agentswitch.kit.feed.InlineRun(" 看一下", bold = true))), mention)
        // Not a seat of the room: just words, bold too.
        assertEquals(listOf(RoomRun.Words(com.agentswitch.kit.feed.InlineRun("@ios 看一下", bold = true))), RoomMarkdown.message("**@ios 看一下**", handles = setOf("lead")))

        // Chinese punctuation before the closing `**` and a letter after it (the agents' answers' fix, in rooms too).
        val cjk = RoomMarkdown.message("**未解决。**本次 `x` 再看", handles = null)
        assertEquals("未解决。本次 `x` 再看", shown(cjk))
        assertEquals(listOf("未解决。"), cjk.mapNotNull { (it as? RoomRun.Words)?.run?.takeIf { r -> r.bold }?.text })
        assertEquals(RoomRun.Code("x"), cjk.first { it is RoomRun.Code })

        // Lines, bullets and a heading as before, with names and code among them.
        val lines = RoomMarkdown.message("# 给 @lead\n- `a` 和 *@ios*\n@ios 你看", handles = setOf("lead", "ios"))
        assertEquals("给 @lead\n• `a` 和 @ios\n@ios 你看", shown(lines))
        assertEquals(RoomRun.Mention("lead", bold = true), lines[1])
        assertTrue(lines.contains(RoomRun.Mention("ios", italic = true)))
        assertEquals(RoomRun.Mention("ios"), lines.last { it is RoomRun.Mention })
        // Stars inside the code stay in the code.
        assertEquals(listOf(RoomRun.Words(com.agentswitch.kit.feed.InlineRun("看 ")), RoomRun.Code("**x**")), RoomMarkdown.message("看 `**x**`", handles = null))
    }

    /** Review #2576–#2578: links keep their targets whole and their labels' names and code; what writes a stand-in itself is read as before. */
    @Test
    fun linksAndEntitiesAroundNamesAndCode() {
        val ios = setOf("ios", "docs", "you")
        fun links(runs: List<RoomRun>) = runs.mapNotNull {
            when (it) {
                is RoomRun.Words -> it.run.link
                is RoomRun.Code -> it.link
                is RoomRun.Mention -> it.link
            }
        }
        // A name in a link's target is part of the address, not a name.
        assertEquals(listOf("https://example.org/@ios/doc"), links(RoomMarkdown.message("[docs](https://example.org/@ios/doc)", ios)))
        assertEquals(listOf(RoomRun.Words(com.agentswitch.kit.feed.InlineRun("docs", link = "https://example.org/@ios/doc"))),
            RoomMarkdown.message("[docs](https://example.org/@ios/doc)", ios))
        // Code or a name as a link's label: still the link.
        assertEquals(listOf(RoomRun.Code("abc", link = "https://example.org/")), RoomMarkdown.message("[`abc`](https://example.org/)", ios))
        assertEquals(listOf(RoomRun.Mention("ios", link = "https://example.org/")), RoomMarkdown.message("[@ios](https://example.org/)", ios))
        // A bare address with an @name in it is one link, whole.
        val bare = RoomMarkdown.message("看 https://example.org/@ios/doc 和 @ios", ios)
        assertEquals(listOf("https://example.org/@ios/doc"), links(bare).distinct())
        assertEquals(RoomRun.Mention("ios"), bare.last())
        // Review #2614: wherever the Markdown links, a link goes to the same place whoever sits in the room.
        val written = listOf(
            "[docs](https://example.org/a(b)/@ios/doc)",
            "[docs](https://example.org/a\\)/@ios/doc)",
            "[docs](<https://example.org/a b/@ios/doc>)",
            "[docs](https://example.org/@ios/doc \"@ios\")",
            "[a [b] c](https://example.org/@ios/doc)",
            "<https://example.org/@ios/doc>",
            "www.example.org/@ios/doc",
            "看 www.example.org/@ios/doc 吧",
            "看https://example.org/@ios/doc",
            "看https://example.org/@ios/doc。然后",
            "(https://example.org/@ios/doc)",
            "**https://example.org/@ios/doc**",
            "`x` [docs](https://example.org/`@ios`/doc)",
            // Review #2644: written with escapes or entities, read as the Markdown reads it.
            "https://example.org/a\\_b/@ios/doc",
            "https://example.org/a\\)/@ios/doc",
            "https://example.org/a\\(/@ios/doc",
            "https://example.org/a\\*b/@ios/doc",
            "https://example.org/a\\[b\\]/@ios/doc",
            "https&#58;//example.org/@ios",
            "https\\://example.org/@ios",
            "www&#46;example.org/@ios",
            "看 https://example.org/a&amp;b/@ios/doc",
        )
        // Review #2713: with a stand-in of its own before it (read stretch by stretch), the same.
        val withStandIn = listOf("\uE000 ", "&#xE000; ", "&#057344; ").flatMap { lead -> written.map { lead + it } }
        for (text in written + withStandIn) {
            val alone = links(RoomMarkdown.message(text, setOf("lead")))
            assertTrue(alone.isNotEmpty(), text)
            assertEquals(alone, links(RoomMarkdown.message(text, ios)), text)
            assertEquals(alone, links(RoomMarkdown.message(text, null)), text)
            assertTrue(alone.none { it.contains("%EE%80") }, "$text: $alone")
        }
        assertEquals(listOf("https://example.org/a(b)/@ios/doc"), links(RoomMarkdown.message(written[0], ios)))
        assertEquals(listOf("https://example.org/@ios/doc"), links(RoomMarkdown.message(written[8], ios)).distinct())
        // A name after an address (not in it) is still a name: `。` ends an address, a space ends `www.`.
        assertEquals(RoomRun.Mention("ios"), RoomMarkdown.message("看https://example.org/a。@ios 看一下", ios).first { it is RoomRun.Mention })
        assertEquals(RoomRun.Mention("ios"), RoomMarkdown.message("www.example.org/a @ios", ios).last())
        assertEquals(RoomRun.Mention("ios"), RoomMarkdown.message("[docs](https://example.org/a) @ios", ios).last())
        assertEquals(RoomRun.Mention("ios"), RoomMarkdown.message("看 ](https://x/) [a](b @ios", ios).first { it is RoomRun.Mention })
        // Only what the Markdown makes a link: a `](…)` with no `[` before it, or one inside code, is not a target.
        assertTrue(RoomMarkdown.message("改好了](@ios) 看", ios).contains(RoomRun.Mention("ios")))
        assertTrue(RoomMarkdown.message("[见 `a\n](@ios) b`", ios).any { it is RoomRun.Mention })
        // A stand-in written as an entity: read stretch by stretch, nothing drawn twice.
        fun shown(runs: List<RoomRun>) = runs.joinToString("") {
            when (it) {
                is RoomRun.Words -> it.run.text
                is RoomRun.Code -> "`${it.text}`"
                is RoomRun.Mention -> "@${it.name}"
            }
        }
        assertEquals(1, Regex("example").findAll(shown(RoomMarkdown.message("&#xE000; **`example`**", ios))).count())
        assertEquals(1, Regex("@you").findAll(shown(RoomMarkdown.message("&#057344; **@you ping**", ios))).count())
        // More names and code than there are stand-ins (read stretch by stretch): the same.
        val many = "`a` ".repeat(0x1900) + "https://example.org/a\\_b/@ios/doc"
        assertEquals(links(RoomMarkdown.message(many, setOf("lead"))), links(RoomMarkdown.message(many, ios)))
        assertEquals(listOf("https://example.org/a_b/@ios/doc"), links(RoomMarkdown.message(many, ios)))
        // Struck through all along.
        assertEquals(RoomRun.Mention("docs", strikethrough = true), RoomMarkdown.message("~~@docs 看一下~~", ios).first())
    }
}
