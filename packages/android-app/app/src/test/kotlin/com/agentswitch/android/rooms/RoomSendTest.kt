package com.agentswitch.android.rooms

import com.agentswitch.kit.api.APIEndpoint
import com.agentswitch.kit.api.APIError
import com.agentswitch.kit.api.AgentSwitchAPI
import com.agentswitch.kit.api.EndpointKind
import com.agentswitch.kit.api.FixedEndpoint
import com.agentswitch.kit.api.HTTPRequest
import com.agentswitch.kit.api.HTTPResponse
import com.agentswitch.kit.api.HTTPTransport
import com.agentswitch.kit.api.RoomMessage
import com.agentswitch.kit.api.RoomOutgoing
import com.agentswitch.kit.api.RoomSeat
import java.util.Collections
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout

/**
 * What the user sent, as the Rooms tab sends it (review #2687): once it is off the line nothing more of it goes, and
 * what it came with is let go however it left.
 */
class RoomSendTest {
    /** A Mac whose answers each wait for their gate, by the order asked; `lost`: the answer never comes back. */
    private class Mac : HTTPTransport {
        val asked: MutableList<String> = Collections.synchronizedList(mutableListOf())
        /** What each request carried, by the order asked. */
        val bodies: MutableList<String> = Collections.synchronizedList(mutableListOf())
        val gates = HashMap<Int, CompletableDeferred<Unit>>()
        val lost = HashSet<Int>()

        override suspend fun send(request: HTTPRequest): Pair<ByteArray, HTTPResponse> {
            val n = synchronized(asked) {
                asked += request.method + " " + request.url.substringAfter(":4713").substringBefore("?")
                bodies += request.body?.decodeToString() ?: ""
                asked.size - 1
            }
            gates[n]?.await()
            if (n in lost) throw APIError.Transport("timed out")
            val body = if (request.method == "PUT") {
                """{"path":"p$n.png"}"""
            } else {
                """{"message":{"seq":${n + 1},"from":"you","text":"x","at":1,"cid":"${request.headers["Idempotency-Key"]}"}}"""
            }
            return body.toByteArray() to HTTPResponse(200, mapOf("Content-Type" to "application/json"))
        }

        override suspend fun <T> stream(request: HTTPRequest, read: suspend (HTTPResponse, Flow<ByteArray>) -> T): T = error("no streams")
    }

    private val lan = APIEndpoint(host = "192.168.1.5", port = 4713, kind = EndpointKind.Lan)

    private fun picture(id: Long) = RoomAttachment(id = id, name = "p$id.png", data = byteArrayOf(1, 2, 3), thumbnail = null)

    private fun out(cid: String, attachments: Int = 0) = RoomOutgoing(cid = cid, room = "r", text = cid, attachments = attachments, at = 0)

    private fun <T> sending(mac: Mac, body: suspend (RoomsStore) -> T): T = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = mac, token = "tok")
        try {
            withTimeout(5_000) { body(RoomsStore(scope) { api }) }
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun deletedWhileItsFirstPictureGoesNothingMoreOfItGoesAndTheNextDoes() {
        val mac = Mac()
        val gate = CompletableDeferred<Unit>().also { mac.gates[0] = it }
        sending(mac) { store ->
            store.say(out("aaaaaaaa1", attachments = 2), listOf(picture(1), picture(2)))
            store.say(out("bbbbbbbb2"))
            assertEquals(listOf("PUT /rooms/r/files/content"), mac.asked.toList())
            store.forget("aaaaaaaa1")
            assertTrue(store.holding().isEmpty(), "${store.holding()}")
            // The next goes now, not when that picture's answer comes (review #2733).
            assertEquals(listOf("PUT /rooms/r/files/content", "POST /rooms/r/messages"), mac.asked.toList(), "no second picture, no words; the next went")
            gate.complete(Unit)
            assertEquals(2, mac.asked.size)
            assertTrue(store.outbox.items.value.isEmpty())
        }
        // Deleted while its last picture goes: its words do not.
        val last = Mac()
        val second = CompletableDeferred<Unit>().also { last.gates[1] = it }
        sending(last) { store ->
            store.say(out("aaaaaaaa1", attachments = 2), listOf(picture(1), picture(2)))
            assertEquals(2, last.asked.size)
            store.forget("aaaaaaaa1")
            second.complete(Unit)
            assertEquals(listOf("PUT /rooms/r/files/content", "PUT /rooms/r/files/content"), last.asked.toList())
            assertTrue(store.holding().isEmpty())
        }
    }

    @Test
    fun oneARefreshHoldsLetsItsPicturesGo() {
        // Its answer lost (a Mac not known to keep the numbers: Not Sent); a read then holds it.
        val mac = Mac().apply { lost += 1 }
        sending(mac) { store ->
            store.say(out("aaaaaaaa1", attachments = 1), listOf(picture(1)))
            assertEquals(RoomOutgoing.State.NotSent, store.outbox.items.value.single().state)
            assertEquals(setOf("aaaaaaaa1"), store.holding())
            store.outbox.seen("r", listOf(RoomMessage(seq = 2, from = RoomSeat.you, text = "x", at = 1, cid = "aaaaaaaa1")))
            assertTrue(store.outbox.items.value.isEmpty())
            assertTrue(store.holding().isEmpty(), "${store.holding()}")
        }
        // Held by a read while its words are still out: let go at once, and nothing more of it goes when they fail.
        val slow = Mac().apply { lost += 1 }
        val gate = CompletableDeferred<Unit>().also { slow.gates[1] = it }
        sending(slow) { store ->
            store.say(out("aaaaaaaa1", attachments = 1), listOf(picture(1)))
            store.say(out("bbbbbbbb2"))
            assertEquals(2, slow.asked.size, "B waits behind A")
            store.outbox.seen("r", listOf(RoomMessage(seq = 2, from = RoomSeat.you, text = "x", at = 1, cid = "aaaaaaaa1")))
            assertTrue(store.holding().isEmpty())
            // B goes now, not when A's words come back (review #2733).
            assertEquals(3, slow.asked.size)
            assertTrue(store.outbox.items.value.isEmpty())
            gate.complete(Unit)
            assertTrue(store.outbox.items.value.isEmpty())
            assertEquals(3, slow.asked.size)
        }
    }

    /**
     * A topic's box takes pictures as the room's does (user #3113): each stands in the box as its token, one whose token
     * is deleted is taken off, and the reply goes into the topic with the rest, put into the room's shared folder first.
     */
    @Test
    fun aTopicsReplyTakesPicturesAsTheRoomsDoes() {
        val mac = Mac()
        sending(mac) { store ->
            val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = mac, token = "tok")
            val topic = RoomTopicModel(RoomPageModel("r", outbox = store.outbox), 5)
            topic.writing.attach(listOf("a.png" to byteArrayOf(1), "b.png" to byteArrayOf(2))) { null }
            assertEquals(listOf("a.png", "b.png"), topic.writing.attachments.map { it.name })
            assertEquals("[Image #1] [Image #2] ", topic.draft)
            topic.draft = "[Image #2] look"
            assertEquals(listOf("b.png"), topic.writing.attachments.map { it.name }, "a's token deleted: a is off")
            topic.alsoRoom = true
            topic.send(store, api)
            assertEquals("", topic.draft)
            assertTrue(topic.writing.attachments.isEmpty())
            assertEquals(listOf("PUT /rooms/r/files/content", "POST /rooms/r/messages"), mac.asked.toList())
            val said = mac.bodies[1]
            assertTrue("\"files\":[\"p0.png\"]" in said && "\"topic\":5" in said && "\"alsoRoom\":true" in said, said)
            assertTrue(store.outbox.items.value.isEmpty())
            assertTrue(store.holding().isEmpty())
        }
    }

    /**
     * Pictures still being read when Send is tapped (review #3135): nothing goes, not the words alone, and the box, the
     * checkbox and what is read stay for when it is all in the box. Two batches at once (#3136): one done does not let
     * it go while the other is still read; the room's own box, reading nothing, sends meanwhile.
     */
    @Test
    fun nothingGoesWhilePicturesAreStillRead() {
        val mac = Mac()
        sending(mac) { store ->
            val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = mac, token = "tok")
            val page = RoomPageModel("r", outbox = store.outbox)
            val topic = RoomTopicModel(page, 5)
            coroutineScope {
                val a = CompletableDeferred<Unit>()
                val b = CompletableDeferred<Unit>()
                fun batch(name: String, gate: CompletableDeferred<Unit>) = launch(start = CoroutineStart.UNDISPATCHED) {
                    topic.writing.whileReading {
                        gate.await()
                        topic.writing.attach(listOf(name to byteArrayOf(1))) { null }
                    }
                }
                topic.draft = "look"
                topic.alsoRoom = true
                val first = batch("a.png", a)
                assertTrue(topic.writing.preparing)
                assertFalse(topic.writing.canSend)
                topic.send(store, api)
                assertTrue(mac.asked.isEmpty(), "nothing goes while a is read: ${mac.asked}")
                assertEquals("look", topic.draft)
                assertTrue(topic.alsoRoom, "the checkbox stays")

                val second = batch("b.png", b)
                a.complete(Unit)
                first.join()
                assertEquals(listOf("a.png"), topic.writing.attachments.map { it.name })
                assertTrue(topic.writing.preparing, "b is still read")
                assertFalse(topic.writing.canSend)
                topic.send(store, api)
                assertTrue(mac.asked.isEmpty(), "a done, b not: still nothing goes: ${mac.asked}")

                // The room's box reads nothing of the topic's: it goes.
                page.draft = "hi"
                assertTrue(page.canSend)
                page.send(store, api)
                assertEquals(listOf("POST /rooms/r/messages"), mac.asked.toList())
                assertTrue("\"topic\"" !in mac.bodies[0], mac.bodies[0])

                b.complete(Unit)
                second.join()
                assertFalse(topic.writing.preparing)
                assertEquals(listOf("a.png", "b.png"), topic.writing.attachments.map { it.name })
                assertTrue(topic.writing.canSend)
                topic.send(store, api)
                assertEquals(
                    listOf("POST /rooms/r/messages", "PUT /rooms/r/files/content", "PUT /rooms/r/files/content", "POST /rooms/r/messages"),
                    mac.asked.toList(),
                )
                val said = mac.bodies[3]
                assertTrue("\"files\":[\"p1.png\",\"p2.png\"]" in said && "\"topic\":5" in said && "\"alsoRoom\":true" in said, said)
                assertTrue("look" in said, said)
                assertEquals("", topic.draft)
                assertFalse(topic.alsoRoom)
            }
            assertTrue(store.outbox.items.value.isEmpty())
            assertTrue(store.holding().isEmpty())
        }
    }

    /** A batch that fails or is given up is not counted as being read any more: the box can send again. */
    @Test
    fun aBatchThatFailsStopsCounting() {
        val mac = Mac()
        sending(mac) { store ->
            val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = mac, token = "tok")
            val page = RoomPageModel("r", outbox = store.outbox)
            page.draft = "hi"
            val failed = runCatching { page.writing.whileReading { error("unreadable") } }
            assertTrue(failed.isFailure)
            assertFalse(page.writing.preparing)
            assertTrue(page.canSend)
            page.send(store, api)
            assertEquals(listOf("POST /rooms/r/messages"), mac.asked.toList())
        }
    }
}
