package com.agentswitch.kit

import com.agentswitch.kit.api.RoomDetail
import com.agentswitch.kit.api.RoomFollowedFilter
import com.agentswitch.kit.api.RoomFollowedTopic
import com.agentswitch.kit.api.RoomFollowedTopics
import com.agentswitch.kit.api.RoomFollowedWords
import com.agentswitch.kit.api.RoomInfo
import com.agentswitch.kit.api.RoomMessage
import com.agentswitch.kit.api.RoomSeat
import com.agentswitch.kit.api.RoomTask
import com.agentswitch.kit.api.RoomTaskState
import com.agentswitch.kit.api.RoomTopicEntry
import com.agentswitch.kit.api.RoomTopicFilter
import com.agentswitch.kit.api.RoomTopicInfo
import com.agentswitch.kit.api.RoomTopicList
import com.agentswitch.kit.api.RoomTopicTask
import com.agentswitch.kit.api.RoomYou
import com.agentswitch.kit.support.KitJson
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class RoomTopicListTests {
    @AfterTest fun forget() { RoomYou.name = null }

    @Test
    fun aFollowedTopicSaysItsLastRepliesAndItsTaskAndOneBeforeNeither() {
        // f78060d4 (user #833): recent, the older first, and the task; a service before: [] and null.
        val got = KitJson.decodeFromString(RoomFollowedTopics.serializer(), """{"topics":[
            {"room":"r1","roomName":"重构登录模块","n":5,"title":"Mac 的模型","replies":5,"last":{"seq":12,"from":"mac-app","at":9,"text":"好了"},"unseen":true,"closed":false,
             "recent":[{"seq":11,"from":"mac-app","text":"改完了","at":8,"files":0},{"seq":12,"from":"mac-app","text":"","at":9,"files":1}],
             "task":{"n":2,"title":"Mac 的模型跟着改","state":"doing","owner":"mac-app"}},
            {"room":"r2","roomName":"发布","n":3,"title":"1.6 的发布清单","replies":2,"last":{"seq":4,"from":"web","at":5,"text":"x"},"unseen":false,"closed":false,"task":null}]}""").topics
        val (a, b) = got
        assertEquals(listOf(11, 12), a.recent.map { it.seq })
        val task = RoomTopicTask.of(a.task)!!
        assertEquals(RoomTaskState.Doing, task.state)
        assertEquals("mac-app", task.owner)
        assertEquals("T2 Mac 的模型跟着改", RoomFollowedWords.title(a))
        assertEquals("…前面还有 3 条", RoomFollowedWords.earlier(a))
        assertTrue(b.recent.isEmpty())
        assertNull(b.task)
        assertEquals("1.6 的发布清单", RoomFollowedWords.title(b))
        assertNull(RoomFollowedWords.earlier(b))
        assertEquals("进行中", RoomTopicTask.word(task.state))
    }

    @Test
    fun theTopicsPageFiltersWhatHasNewsWhatIsFollowedAndWhatIsClosed() {
        fun t(n: Int, unseen: Boolean, closed: Boolean) = RoomFollowedTopic(room = "r", n = n, unseen = unseen, closed = closed)
        val all = listOf(t(1, true, false), t(2, false, false), t(3, true, true), t(4, false, true))
        assertEquals(listOf(1), RoomFollowedFilter.News.pick(all).map { it.n })
        assertEquals(listOf(1, 2), RoomFollowedFilter.All.pick(all).map { it.n })
        assertEquals(listOf(3, 4), RoomFollowedFilter.Closed.pick(all).map { it.n })
        assertEquals(1, RoomFollowedWords.news(all))
        assertEquals(RoomFollowedFilter.All, RoomFollowedFilter.first)
    }

    @Test
    fun aRoomsTopicsAreListedByTheirTaskTheirFirstMessageOrTheirTitle() {
        val msgs = listOf(
            RoomMessage(seq = 3, from = "web", text = "首页登录后跳回原页面的问题，\n根因在回调地址", at = 1),
            RoomMessage(seq = 7, from = "daemon", text = "接口定了", at = 2, task = 1),
            RoomMessage(seq = 9, from = "web", text = "", at = 3, deletion = kotlinx.serialization.json.JsonPrimitive(true)),
        ).associateBy { it.seq }
        val tasks = listOf(
            RoomTask(n = 1, title = "定登录接口", stateName = "done", owner = "daemon"),
            RoomTask(n = 2, title = "Mac 的模型跟着改", stateName = "doing", owner = "mac-app", topic = 20),
        )
        val topics = mapOf(
            "3" to RoomTopicInfo(replies = 6, last = RoomTopicInfo.Last(30, "daemon", 300), following = true, seen = 1),
            "7" to RoomTopicInfo(replies = 2, last = RoomTopicInfo.Last(8, "daemon", 100), closed = RoomTopicInfo.Closed(110, "daemon", "/login 返回 expiresAt")),
            "9" to RoomTopicInfo(replies = 1, last = RoomTopicInfo.Last(10, "web", 50), title = "（已删除）"),
            "20" to RoomTopicInfo(replies = 5, last = RoomTopicInfo.Last(25, "mac-app", 400), following = false, seen = 0),
            "40" to RoomTopicInfo(replies = 1, last = RoomTopicInfo.Last(41, "web", 10), title = "不在本页的那条"),
            "50" to RoomTopicInfo(replies = 1, last = RoomTopicInfo.Last(51, "web", 5)),
        )
        val detail = RoomDetail(room = RoomInfo(id = "r"), rawTopics = topics)
            .copy(tasks = tasks)
        val items = RoomTopicList.items(detail) { msgs[it] }
        // The latest reply first; titles: the task's (by its topic, or the message it hangs from), the first words, the service's, #n.
        assertEquals(listOf(20, 3, 7, 9, 40, 50), items.map { it.n })
        assertEquals(listOf("T2 Mac 的模型跟着改", "首页登录后跳回原页面的问题， 根因在回调地址", "T1 定登录接口", "（已删除）", "不在本页的那条", "#50"), items.map { it.title })
        // Filters, and the two parts.
        assertEquals(listOf(20, 7), items.filter(RoomTopicFilter.Tasks::passes).map { it.n })
        assertEquals(listOf(3), items.filter(RoomTopicFilter.Following::passes).map { it.n }.filter { it == 3 })
        assertFalse(RoomTopicFilter.Following.passes(items.first { it.n == 20 }))
        val (open, closed) = RoomTopicList.sections(items, RoomTopicFilter.All)
        assertEquals(listOf(20, 3, 9, 40, 50), open.map { it.n })
        assertEquals(listOf(7), closed.map { it.n })
        assertEquals(listOf(7), RoomTopicList.sections(items, RoomTopicFilter.Closed).let { it.first + it.second }.map { it.n })
        // The bar: those open, and a dot while a followed one has something unread (3: followed, daemon's after 1).
        assertEquals(5, RoomTopicList.open(detail))
        assertTrue(RoomTopicList.news(detail))
        // The second line.
        assertEquals("6 条回复 · 最后 @daemon · t300", RoomTopicList.line(topics.getValue("3")) { "t$it" })
        assertEquals("结论：/login 返回 expiresAt", RoomTopicList.line(topics.getValue("7")) { "t$it" })
        assertEquals("还没有回复", RoomTopicList.line(RoomTopicInfo()) { "t$it" })
        assertEquals("1 条回复 · 最后 You · t1", RoomTopicList.line(RoomTopicInfo(replies = 1, last = RoomTopicInfo.Last(2, RoomSeat.you, 1))) { "t$it" })
    }

    @Test
    fun aTopicSaysItsTitleAndOneBeforeDoesNot() {
        assertEquals("回调地址", KitJson.decodeFromString(RoomTopicInfo.serializer(), """{"replies":1,"title":"回调地址"}""").title)
        assertNull(KitJson.decodeFromString(RoomTopicInfo.serializer(), """{"replies":1}""").title)
    }

    @Test
    fun whereTheTopicsAreFoundIsKeptAndBothAtFirst() {
        assertEquals(RoomTopicEntry.Both, RoomTopicEntry.load(null))
        assertEquals(RoomTopicEntry.Both, RoomTopicEntry.load("x"))
        val list = RoomTopicEntry.load("sidebar")
        assertTrue(list.inList); assertFalse(list.inBar)
        val bar = RoomTopicEntry.load("header")
        assertFalse(bar.inList); assertTrue(bar.inBar)
        assertTrue(RoomTopicEntry.Both.inList && RoomTopicEntry.Both.inBar)
    }
}
