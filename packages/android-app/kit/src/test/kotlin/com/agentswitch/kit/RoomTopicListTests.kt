package com.agentswitch.kit

import com.agentswitch.kit.api.AgentSwitchAPI
import com.agentswitch.kit.api.APIEndpoint
import com.agentswitch.kit.api.EndpointKind
import com.agentswitch.kit.api.FixedEndpoint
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
import com.agentswitch.kit.api.RoomStatusBody
import com.agentswitch.kit.api.addRoomTask
import com.agentswitch.kit.api.addTopicStatus
import com.agentswitch.kit.support.KitJson
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class RoomTopicListTests {
    @AfterTest fun forget() { RoomYou.name = null }

    private val lan = APIEndpoint(host = "192.168.1.5", port = 4713, kind = EndpointKind.Lan)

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
        assertEquals("Mac 的模型跟着改", RoomFollowedWords.title(a))
        assertEquals("…前面还有 3 条", RoomFollowedWords.earlier(a))
        assertTrue(b.recent.isEmpty())
        assertNull(b.task)
        assertEquals("1.6 的发布清单", RoomFollowedWords.title(b))
        assertNull(RoomFollowedWords.earlier(b))
        assertEquals("进行中", RoomTopicTask.word(task.state))
    }

    @Test
    fun aFollowedTopicGivesTheSeatsOfWhoWroteItsRepliesTheUsersWithTheirName() {
        // c7ab29bb (user #2355): faces as the daemon's roomWork.test has them; a service before: none, drawn as before.
        val got = KitJson.decodeFromString(RoomFollowedTopics.serializer(), """{"topics":[
            {"room":"r1","n":1,"recent":[{"seq":2,"from":"you","text":"好","at":1},{"seq":3,"from":"api","text":"收到","at":2}],"task":null,
             "faces":[{"handle":"you","kind":"user","face":null,"avatar":{"pixel":null,"classic":{"kind":"emoji","emoji":"🦊","bg":3}},"name":"Ada"},
                      {"handle":"api","kind":"session","face":{"rows":["#...#",".#.#.","#####",".#.#.","#...#"],"color":4},"avatar":null}]},
            {"room":"r2","n":5,"recent":[{"seq":6,"from":"you","text":"x","at":3}],"faces":[{"handle":"you","kind":"user","face":null,"avatar":null,"name":null}]},
            {"room":"r3","n":7,"recent":[{"seq":8,"from":"you","text":"y","at":4}]}]}""").topics
        val (a, b, old) = got
        val you = a.face(RoomSeat.you)!!
        assertTrue(you.isUser)
        assertEquals("🦊", you.avatar?.classic?.emoji)
        assertEquals("Ada", RoomFollowedWords.name(a, RoomSeat.you))
        val api = a.face("api")!!
        assertEquals(4, api.face?.color)
        assertNull(api.avatar)
        // A member is named by its handle, never the user's name; one not given has no seat.
        assertNull(RoomFollowedWords.name(a, "api"))
        assertNull(a.face("web"))
        // No name set, a blank one, or a service before: the name as the rooms last said it.
        assertNull(RoomFollowedWords.name(b, RoomSeat.you))
        assertNull(RoomFollowedWords.name(b.copy(faces = listOf(b.faces[0].copy(name = " "))), RoomSeat.you))
        assertTrue(old.faces.isEmpty())
        assertNull(old.face(RoomSeat.you))
        assertNull(RoomFollowedWords.name(old, RoomSeat.you))
        // The user's seat for the rest of the app: the first topic that gives one.
        assertEquals("Ada", RoomFollowedWords.you(got)?.name)
        assertEquals(b.faces[0], RoomFollowedWords.you(listOf(old, b, a)))
        assertNull(RoomFollowedWords.you(listOf(old)))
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
        assertEquals(listOf("Mac 的模型跟着改", "首页登录后跳回原页面的问题， 根因在回调地址", "定登录接口", "（已删除）", "不在本页的那条", "#50"), items.map { it.title })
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

    // No tasks, only topics (user #837, topics-merge-spec.md).

    @Test
    fun aTopicIsGivenAStatusByItsNumberWithNoTitle() = runTest {
        fun json(text: String) = KitJson.parseToJsonElement(text).jsonObject
        assertEquals(JsonObject(mapOf("topic" to JsonPrimitive(3))), json(RoomStatusBody.json(3, null)))
        assertEquals(JsonObject(mapOf("topic" to JsonPrimitive(3), "owner" to JsonPrimitive("web"))), json(RoomStatusBody.json(3, "web")))
        val transport = FakeTransport({ req, _ ->
            """{"task":{"n":6,"title":"首页登录后跳回原页面","state":"todo","owner":"web","topic":3}}""".toByteArray() to httpResponse(req.url, status = 201)
        })
        val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = transport, token = "tok")
        val got = api.addTopicStatus("r", 3, owner = "web")
        assertEquals("POST", transport.requests.last().method)
        assertEquals("/rooms/r/tasks", transport.paths.last())
        val sent = json(String(transport.requests.last().body!!))
        assertEquals(setOf("topic", "owner"), sent.keys)
        assertEquals(3, got.topic)
        // A new topic with a status: its title, no topic.
        api.addRoomTask("r", "发一版")
        assertEquals(JsonObject(mapOf("title" to JsonPrimitive("发一版"))), json(String(transport.requests.last().body!!)))
    }

    @Test
    fun aMessageSaidInTheRoomAboutATopicWithAStatusIsTaggedWithIt() {
        val tasks = listOf(
            RoomTask(n = 2, title = "Mac 的模型跟着改", stateName = "doing", topic = 20),
            RoomTask(n = 5, title = "从前的任务", stateName = "todo"),
        )
        // In the room, about topic 20: tagged, and the tap opens 20.
        assertEquals(20, RoomTopicTask.about(RoomMessage(seq = 31, from = "mac-app", task = 2), tasks)?.topic)
        // The topic's own first message, a reply in a topic, one about a status with no topic, one about nothing: none.
        assertNull(RoomTopicTask.about(RoomMessage(seq = 20, from = "daemon", task = 2), tasks))
        assertNull(RoomTopicTask.about(RoomMessage(seq = 32, from = "mac-app", task = 2, topic = 20), tasks))
        assertNull(RoomTopicTask.about(RoomMessage(seq = 33, from = "web", task = 5), tasks))
        assertNull(RoomTopicTask.about(RoomMessage(seq = 34, from = "web"), tasks))
        assertNull(RoomTopicTask.about(RoomMessage(seq = 35, from = "web", task = 9), tasks))
        // Its words: `↗ 标题`, cut to fit.
        assertEquals("↗ Mac 的模型跟着改", RoomTopicTask.tag("Mac 的模型跟着改"))
        assertEquals("↗ abcdefghijklmnopqrs…", RoomTopicTask.tag("abcdefghijklmnopqrstuvwxyz"))
        assertEquals("↗ 话题", RoomTopicTask.tag(""))
    }

    @Test
    fun aTopicsStatusIsTheOneGivenToItNotAnothersAndTheFilterSaysSo() {
        val tasks = listOf(
            RoomTask(n = 2, title = "Mac 的模型跟着改", stateName = "blocked", owner = "mac-app", topic = 20),
            RoomTask(n = 3, title = "从前的任务", stateName = "todo"),
        )
        assertEquals(2, RoomTopicTask.status(20, tasks)?.n)
        assertNull(RoomTopicTask.status(8, tasks))
        // A first message about another topic's status does not give this one that status; one from before topics had them does.
        assertNull(RoomTopicTask.of(8, RoomMessage(seq = 8, from = "web", task = 2), tasks))
        assertEquals(3, RoomTopicTask.of(9, RoomMessage(seq = 9, from = "web", task = 3), tasks)?.n)
        // Titles have no numbers any more.
        assertEquals("Mac 的模型跟着改", RoomTopicTask.of(20, null, tasks)?.label)
        assertEquals("卡住", RoomTopicTask.word(RoomTaskState.Blocked))
        assertEquals(listOf("全部", "我关注的", "有状态", "已结"), RoomTopicFilter.entries.map { it.word })
    }
}
