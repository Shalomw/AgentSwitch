package com.agentswitch.kit

import com.agentswitch.kit.api.RoomDetail
import com.agentswitch.kit.api.RoomMessage
import com.agentswitch.kit.api.RoomTopicInfo
import com.agentswitch.kit.api.RoomTopicWords
import com.agentswitch.kit.api.RoomYou
import com.agentswitch.kit.support.KitJson
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Topics (user #568; topic-design/phones.md): what the room says of them, and how they are drawn. */
class RoomTopicTests {
    @AfterTest fun forget() { RoomYou.name = null }

    @Test
    fun aRoomSaysItsTopicsAndAMessageWhereItWasSaid() {
        val d = KitJson.decodeFromString(RoomDetail.serializer(), """{"room":{"id":"r"},
            "messages":[{"seq":3,"from":"web","text":"根因在回调地址","at":1},{"seq":9,"from":"daemon","text":"改好了","at":2,"topic":3,"alsoRoom":true}],
            "topics":{"3":{"replies":5,"last":{"seq":9,"from":"daemon","at":2},"people":["web","daemon"],"followers":["you"],"seen":7},
                      "12":{"replies":2,"last":{"seq":14,"from":"you","at":5},"closed":{"at":6,"by":"you","text":"/login 返回加 expiresAt"}}}}""")
        val t = d.topic(3)!!
        assertEquals(5, t.replies)
        assertEquals(listOf("web", "daemon"), t.people)
        assertTrue(t.followed)
        assertTrue(t.unseen)
        assertNull(t.closed)
        assertEquals("/login 返回加 expiresAt", d.topics.getValue(12).closed?.text)
        assertNull(d.topic(4))
        val m = d.messages[1]
        assertEquals(3, m.topic)
        assertTrue(m.alsoRoom)
        assertNull(d.messages[0].topic)
        assertFalse(d.messages[0].alsoRoom)
    }

    @Test
    fun aMessagesFootCountsItsTopicAndItsAnswersInTheRoom() {
        // user #724: the answers to a message said in the room and its topic's replies are one panel, one count.
        val root = RoomMessage(seq = 3, from = "web", text = "根因在回调地址", at = 1)
        val answer = RoomMessage(seq = 9, from = "ios-app", text = "iPhone 上也是", at = 5, replyTo = 3)
        val rows = com.agentswitch.kit.api.RoomRow.rows(listOf(root, RoomMessage(seq = 4, from = "daemon", text = "x", at = 2), answer))
        assertEquals(listOf(1, 0, 0), rows.map { it.answers })
        val info = RoomTopicInfo(replies = 2, last = RoomTopicInfo.Last(8, "daemon", 4), people = listOf("web", "daemon"), seen = 7)
        val foot = RoomTopicWords.foot(info, listOf(answer))!!
        assertEquals(3, foot.replies)
        assertEquals(9, foot.last?.seq)
        assertEquals(listOf("web", "daemon", "ios-app"), foot.people)
        // Answers alone make a foot; nothing makes none.
        assertEquals(1, RoomTopicWords.foot(null, listOf(answer))?.replies)
        assertNull(RoomTopicWords.foot(null, emptyList()))
        assertNull(RoomTopicWords.foot(RoomTopicInfo(), emptyList()))
    }

    @Test
    fun answersAllStraightUnderWhatTheyAnswerAreNotCounted() {
        // user #669 (the Mac's rule): "1 条回复" under a message its answer sits right beneath says nothing.
        fun msg(seq: Int, replyTo: Int? = null, topic: Int? = null) = RoomMessage(seq = seq, from = "web", text = "x", at = seq.toLong(), replyTo = replyTo, topic = topic)
        val rows = { ms: List<RoomMessage> -> com.agentswitch.kit.api.RoomRow.rows(ms).associate { it.message.seq to it.answers } }
        // Two answers straight under 1: none counted.
        assertEquals(0, rows(listOf(msg(1), msg(2, replyTo = 1), msg(3, replyTo = 1), msg(4)))[1])
        // One straight under, one after something else: both counted.
        assertEquals(2, rows(listOf(msg(1), msg(2, replyTo = 1), msg(3), msg(4, replyTo = 1)))[1])
        // Only one, further down: counted.
        assertEquals(1, rows(listOf(msg(1), msg(2), msg(3, replyTo = 1)))[1])
        // A topic's own reply that quotes its root is the topic's count, not an answer.
        assertEquals(0, rows(listOf(msg(1), msg(2), msg(3, replyTo = 1, topic = 1)))[1])
        // user #765: a message with a topic counts every answer, those straight under it too, as its panel shows them.
        val withTopic = com.agentswitch.kit.api.RoomRow.rows(listOf(msg(1), msg(2, replyTo = 1), msg(3)), topics = mapOf(1 to RoomTopicInfo(replies = 2)))
        assertEquals(1, withTopic.first().answers)
        assertEquals(3, RoomTopicWords.foot(RoomTopicInfo(replies = 2), listOf(msg(2, replyTo = 1)))?.replies)
        // A topic nobody has answered yet is none: the rule holds.
        assertEquals(0, com.agentswitch.kit.api.RoomRow.rows(listOf(msg(1), msg(2, replyTo = 1)), topics = mapOf(1 to RoomTopicInfo())).first().answers)
    }

    @Test
    fun aTasksTalkIsItsTopic() {
        // c3827f79: a task keeps the message its topic hangs from; a Mac before says none.
        assertEquals(33, KitJson.decodeFromString(com.agentswitch.kit.api.RoomTask.serializer(), """{"n":2,"title":"卡片","state":"doing","topic":33}""").topic)
        assertNull(KitJson.decodeFromString(com.agentswitch.kit.api.RoomTask.serializer(), """{"n":2,"title":"卡片","state":"doing"}""").topic)
    }

    @Test
    fun newMeansAnothersReplyPastWhereTheUserRead() {
        val last = RoomTopicInfo.Last(seq = 9, from = "daemon", at = 1)
        assertTrue(RoomTopicInfo(replies = 2, last = last).unseen)
        assertTrue(RoomTopicInfo(replies = 2, last = last, seen = 8).unseen)
        assertFalse(RoomTopicInfo(replies = 2, last = last, seen = 9).unseen)
        assertFalse(RoomTopicInfo(replies = 2, last = last.copy(from = "you")).unseen)
        assertFalse(RoomTopicInfo(replies = 0, last = last).unseen)
    }

    @Test
    fun theWordsOfAFootAClosedLineAndAReplyFromATopic() {
        val info = RoomTopicInfo(replies = 6, last = RoomTopicInfo.Last(9, "daemon", 1))
        assertEquals("6 条回复", RoomTopicWords.replies(6))
        assertEquals("最后 @daemon · 16:15", RoomTopicWords.last(info) { "16:15" })
        RoomYou.name = "Ada"
        assertEquals("最后 Ada · 16:15", RoomTopicWords.last(info.copy(last = info.last!!.copy(from = "you"))) { "16:15" })
        assertNull(RoomTopicWords.last(info.copy(replies = 0)) { "16:15" })
        val closed = info.copy(closed = RoomTopicInfo.Closed(at = 2, by = "you", text = " /login 返回加 expiresAt "))
        assertEquals("✓ /login 返回加 expiresAt · 6 条回复 · 已结", RoomTopicWords.closedLine(closed))
        assertEquals("✓ · 已结", RoomTopicWords.closedLine(RoomTopicInfo(closed = RoomTopicInfo.Closed())))
        val root = RoomMessage(seq = 3, from = "web", text = "首页登录后跳回原页面的问题，根因在回调地址，我开个话题单独说，免得刷屏。", at = 1)
        assertEquals("回复了话题「首页登录后跳回原页面的问题，根因在回调地址，我开…」", RoomTopicWords.fromTopic(3, root))
        assertEquals("回复了话题「#3」", RoomTopicWords.fromTopic(3, null))
    }
}
