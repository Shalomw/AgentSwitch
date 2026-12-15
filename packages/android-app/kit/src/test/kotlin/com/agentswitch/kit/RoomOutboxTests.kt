package com.agentswitch.kit

import com.agentswitch.kit.api.*
import com.agentswitch.kit.connection.RetrySchedule
import com.agentswitch.kit.support.KitJson
import kotlin.test.*
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest

/**
 * Sending that does not mind the connection going (user #2488, connection-2476 plan §4; batch2-send.md, the service's
 * 6cbd4bdc): each message with the app's own number, Sending until the Mac has it, sent again by itself only to a Mac
 * that keeps the numbers, Not Sent otherwise.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class RoomOutboxTests {
    private val lan = APIEndpoint(host = "192.168.1.5", port = 4713, kind = EndpointKind.Lan)

    private fun message(seq: Int, text: String, cid: String?) = RoomMessage(seq = seq, from = RoomSeat.you, text = text, at = 1, cid = cid)

    /** A Mac whose answers are scripted: each call gets the next of [script] (a message's seq, or an error). */
    private class Mac(var keepsNumbers: Boolean = true) {
        val sent = mutableListOf<RoomOutgoing>()
        val script = ArrayDeque<Any>()
        var seq = 10
        suspend fun send(o: RoomOutgoing): RoomSaid {
            sent += o
            when (val next = script.removeFirstOrNull()) {
                is Exception -> throw next
                else -> Unit
            }
            seq += 1
            return RoomSaid(RoomMessage(seq = seq, from = RoomSeat.you, text = o.text, at = 1, cid = if (keepsNumbers) o.cid else null))
        }
    }

    private fun TestScope.outbox(mac: Mac, said: MutableList<RoomMessage> = mutableListOf()) =
        RoomOutbox(backgroundScope, send = { mac.send(it) }, said = { _, m -> said += m }, retry = RetrySchedule(jitter = 0.0))

    private fun out(cid: String, text: String = cid, room: String = "r") = RoomOutgoing(cid = cid, room = room, text = text, at = 0)

    @Test
    fun aMessageGoesWithItsNumberInAHeader() = runTest {
        val transport = FakeTransport({ req, _ ->
            """{"message":{"seq":7,"from":"you","text":"hi","at":1,"cid":"abcdef0123456789"},"receipts":{},"repeated":true}""".toByteArray() to httpResponse(req.url)
        })
        val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = transport, token = "tok")
        val said = api.say("hi", "r1", cid = "abcdef0123456789")
        assertEquals("abcdef0123456789", transport.requests.single().headers["Idempotency-Key"])
        assertEquals("/rooms/r1/messages", transport.requests.single().path)
        assertEquals("hi", transport.requests.single().jsonBody?.get("text")?.toString()?.trim('"'))
        assertEquals("abcdef0123456789", said.message.cid)
        assertTrue(said.repeated)
        // Without a number: no header, as before.
        api.say("hi", "r1")
        assertNull(transport.requests.last().headers["Idempotency-Key"])
        // A number the Mac takes: 8 to 64 letters, digits, - or _.
        val cid = RoomOutgoing.newCid()
        assertTrue(Regex("^[A-Za-z0-9_-]{8,64}$").matches(cid), cid)
        assertNotEquals(cid, RoomOutgoing.newCid())
        // A Mac of before: no number in what it says back.
        assertNull(KitJson.decodeFromString(RoomMessage.serializer(), """{"seq":1,"from":"you","text":"x","at":1}""").cid)
    }

    private val timedOut get() = APIError.Transport("timed out")
    private val refused get() = APIError.Transport("Failed to connect", unsent = true)

    @Test
    fun onAMacThatKeepsTheNumbersALostAnswerStaysSendingAndGoesAgainWithTheSameNumberOnceConnected() = runTest {
        val mac = Mac()
        val said = mutableListOf<RoomMessage>()
        val box = outbox(mac, said)
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        assertEquals(true, box.dedupes, "its answer came with the number")
        mac.script.addLast(timedOut)
        box.submit(out("bbbbbbbb2"))
        runCurrent()
        assertEquals(listOf(RoomOutgoing.State.Sending), box.items.value.map { it.state }, "kept, still Sending")
        box.connected()
        runCurrent()
        assertTrue(box.items.value.isEmpty())
        assertEquals(listOf("aaaaaaaa1", "bbbbbbbb2", "bbbbbbbb2"), mac.sent.map { it.cid }, "the same number again, once")
        assertEquals(2, said.size)
    }

    @Test
    fun withoutTheConnectionComingBackItIsTriedAgainAtTheRetriesPace() = runTest {
        val mac = Mac()
        val box = outbox(mac)
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        repeat(3) { mac.script.addLast(timedOut) }
        box.submit(out("bbbbbbbb2"))
        runCurrent()
        advanceTimeBy(1_100)    // 1 s
        runCurrent()
        assertEquals(3, mac.sent.size)
        advanceTimeBy(1_000)    // 1 s
        runCurrent()
        assertEquals(4, mac.sent.size)
        advanceTimeBy(2_000)    // 2 s, and the Mac answers
        runCurrent()
        assertEquals(5, mac.sent.size)
        assertTrue(box.items.value.isEmpty())
    }

    /** batch2-ios.md §1: what never left the phone, the Mac cannot have — Sending on any Mac, sent once the connection is back. */
    @Test
    fun whatNeverLeftThePhoneStaysSendingOnAnyMac() = runTest {
        val mac = Mac(keepsNumbers = false)
        val box = outbox(mac)
        mac.script.addLast(APIError.Unreachable)
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        assertNull(box.dedupes, "nothing known of this Mac yet")
        assertEquals(RoomOutgoing.State.Sending, box.items.value.single().state)
        advanceTimeBy(60_000)
        runCurrent()
        assertEquals(1, mac.sent.size, "no connection: nothing on a timer")
        box.connected()
        runCurrent()
        assertTrue(box.items.value.isEmpty())
        assertEquals(false, box.dedupes)
        // Refused while connected: again at the retries' pace, on a Mac that keeps no numbers too.
        mac.script.addLast(refused)
        box.submit(out("bbbbbbbb2"))
        runCurrent()
        assertEquals(RoomOutgoing.State.Sending, box.items.value.single().state)
        advanceTimeBy(1_100)
        runCurrent()
        assertTrue(box.items.value.isEmpty())
        assertEquals(listOf("aaaaaaaa1", "aaaaaaaa1", "bbbbbbbb2", "bbbbbbbb2"), mac.sent.map { it.cid })
    }

    @Test
    fun onAMacThatMayNotKnowItAgainWhatMayHaveReachedItIsNotSentAndWaitsForATap() = runTest {
        val mac = Mac(keepsNumbers = false)
        val box = outbox(mac)
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        assertEquals(false, box.dedupes, "its answer came without the number")
        mac.script.addLast(timedOut)
        box.submit(out("bbbbbbbb2"))
        box.submit(out("cccccccc3"))
        runCurrent()
        assertEquals(listOf("bbbbbbbb2"), box.items.value.map { it.cid }, "the one after it is not held back")
        assertEquals(RoomOutgoing.State.NotSent, box.items.value.single().state)
        assertNull(box.items.value.single().why)
        assertEquals("Not Sent · Tap to Retry", box.items.value.single().foot)
        box.connected()
        advanceTimeBy(60_000)
        runCurrent()
        assertEquals(listOf("aaaaaaaa1", "bbbbbbbb2", "cccccccc3"), mac.sent.map { it.cid }, "never sent again by itself")
        box.retry("bbbbbbbb2")
        runCurrent()
        assertTrue(box.items.value.isEmpty())
        assertEquals("bbbbbbbb2", mac.sent.last().cid)
    }

    @Test
    fun beforeAnyAnswerSaysWhatMayHaveReachedTheMacIsNotSent() = runTest {
        val mac = Mac()
        val box = outbox(mac)
        mac.script.addLast(timedOut)
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        assertNull(box.dedupes)
        assertEquals(RoomOutgoing.State.NotSent, box.items.value.single().state)
    }

    /** batch2-ios.md §6: a Mac put back to a version that keeps no numbers is known as such from its next answer. */
    @Test
    fun whatTheLastAnswerSaysIsWhatCounts() = runTest {
        val mac = Mac()
        val box = outbox(mac)
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        assertEquals(true, box.dedupes)
        mac.keepsNumbers = false
        box.submit(out("bbbbbbbb2"))
        runCurrent()
        assertEquals(false, box.dedupes)
        mac.script.addLast(timedOut)
        box.submit(out("cccccccc3"))
        runCurrent()
        assertEquals(RoomOutgoing.State.NotSent, box.items.value.single().state)
    }

    @Test
    fun whatTheMacRefusesIsNotSentWithWhyAndTheNextGoes() = runTest {
        val mac = Mac()
        val box = outbox(mac)
        mac.script.addLast(APIError.Http(400, "文件不存在：/tmp/x"))
        box.submit(out("aaaaaaaa1"))
        box.submit(out("bbbbbbbb2"))
        runCurrent()
        val left = box.items.value.single()
        assertEquals("aaaaaaaa1", left.cid)
        assertEquals(RoomOutgoing.State.NotSent, left.state)
        assertNotNull(left.why)
        mac.script.addLast(RoomOutbox.Refused("图片超过 25 MB，没有发送。"))
        box.submit(out("cccccccc3"))
        runCurrent()
        assertEquals("图片超过 25 MB，没有发送。", box.items.value.last().why)
        assertEquals(listOf("aaaaaaaa1", "bbbbbbbb2", "cccccccc3"), mac.sent.map { it.cid })
    }

    @Test
    fun aRoomsMessagesGoInTheOrderSentAndNoneAheadOfOneOnItsWay() = runTest {
        val mac = Mac()
        val box = outbox(mac)
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        mac.script.addLast(APIError.Unreachable)
        box.submit(out("bbbbbbbb2"))
        box.submit(out("cccccccc3"))
        box.submit(out("dddddddd4", room = "other"))
        runCurrent()
        assertEquals(listOf("bbbbbbbb2", "cccccccc3"), box.items.value.filter { it.room == "r" }.map { it.cid }, "c waits behind b")
        assertEquals(listOf("aaaaaaaa1", "bbbbbbbb2", "dddddddd4"), mac.sent.map { it.cid }, "another room's is not held up")
        box.connected()
        runCurrent()
        assertEquals(listOf("aaaaaaaa1", "bbbbbbbb2", "dddddddd4", "bbbbbbbb2", "cccccccc3"), mac.sent.map { it.cid })
    }

    /** batch2-ios.md §2: Retry puts it at the end, after those waiting now. */
    @Test
    fun aRetryGoesAfterThoseWaiting() = runTest {
        val mac = Mac(keepsNumbers = false)
        val box = outbox(mac)
        mac.script.addLast(timedOut)
        mac.script.addLast(APIError.Unreachable)
        box.submit(out("aaaaaaaa1"))
        box.submit(out("bbbbbbbb2"))
        runCurrent()
        assertEquals(listOf(RoomOutgoing.State.NotSent, RoomOutgoing.State.Sending), box.items.value.map { it.state })
        box.retry("aaaaaaaa1")
        assertEquals(listOf("bbbbbbbb2", "aaaaaaaa1"), box.items.value.map { it.cid })
        box.connected()
        runCurrent()
        assertEquals(listOf("aaaaaaaa1", "bbbbbbbb2", "bbbbbbbb2", "aaaaaaaa1"), mac.sent.map { it.cid })
        assertTrue(box.items.value.isEmpty())
    }

    /** batch2-ios.md §3: one Sending taken off is not sent again. */
    @Test
    fun oneSendingCanBeTakenOff() = runTest {
        val mac = Mac()
        val box = outbox(mac)
        mac.script.addLast(APIError.Unreachable)
        box.submit(out("aaaaaaaa1"))
        box.submit(out("bbbbbbbb2"))
        runCurrent()
        mac.script.addLast(APIError.Unreachable)
        box.remove("aaaaaaaa1")
        runCurrent()
        assertEquals(listOf("aaaaaaaa1", "bbbbbbbb2"), mac.sent.map { it.cid }, "the next one goes")
        box.connected()
        runCurrent()
        assertEquals(listOf("aaaaaaaa1", "bbbbbbbb2", "bbbbbbbb2"), mac.sent.map { it.cid })
        assertTrue(box.items.value.isEmpty())
    }

    /** batch2-ios.md §4: behind, nothing is sent again on a timer; back in front, it goes. */
    @Test
    fun behindNothingGoesAgainOnATimer() = runTest {
        val mac = Mac()
        val box = outbox(mac)
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        box.leave()
        mac.script.addLast(timedOut)
        box.submit(out("bbbbbbbb2"))
        runCurrent()
        advanceTimeBy(60_000)
        runCurrent()
        assertEquals(2, mac.sent.size)
        box.front()
        box.connected()
        runCurrent()
        assertEquals(3, mac.sent.size)
        assertTrue(box.items.value.isEmpty())
        // A timer set in front that runs out behind waits too.
        mac.script.addLast(timedOut)
        box.submit(out("cccccccc3"))
        runCurrent()
        box.leave()
        advanceTimeBy(60_000)
        runCurrent()
        assertEquals(4, mac.sent.size)
        box.front()
        box.connected()
        runCurrent()
        assertEquals(5, mac.sent.size)
    }

    /** The connection back while the send was still out: the wait after it does not miss that. */
    @Test
    fun aConnectionBackWhileItWasOutIsNotMissed() = runTest {
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
        var calls = 0
        val box = RoomOutbox(backgroundScope, send = { o ->
            calls += 1
            if (calls == 1) { gate.await(); throw APIError.Unreachable }
            RoomSaid(RoomMessage(seq = 1, from = RoomSeat.you, text = o.text, at = 1, cid = o.cid))
        }, retry = RetrySchedule(jitter = 0.0))
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        box.connected()
        gate.complete(Unit)
        runCurrent()
        assertEquals(2, calls)
        assertTrue(box.items.value.isEmpty())
    }

    @Test
    fun aReadOfTheRoomThatHoldsItsNumberSaysItWasSaid() = runTest {
        val mac = Mac()
        val box = outbox(mac)
        mac.script.addLast(timedOut)
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        assertEquals(RoomOutgoing.State.NotSent, box.items.value.single().state, "nothing known of this Mac yet")
        // The Mac had it all along: the room read again holds its number. Gone.
        box.seen("other", listOf(message(5, "x", "aaaaaaaa1")))
        assertEquals(1, box.items.value.size, "another room's read says nothing of this one")
        box.seen("r", listOf(message(4, "before", null), message(5, "aaaaaaaa1", "aaaaaaaa1")))
        assertTrue(box.items.value.isEmpty())
        assertNull(box.dedupes, "only an answer says what the Mac does (batch2-ios.md §6)")
    }

    @Test
    fun anotherMacStartsFromNothing() = runTest {
        val mac = Mac()
        val box = outbox(mac)
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        mac.script.addLast(APIError.Unreachable)
        box.submit(out("bbbbbbbb2"))
        runCurrent()
        box.reset()
        box.connected()
        advanceTimeBy(30.seconds)
        runCurrent()
        assertTrue(box.items.value.isEmpty())
        assertNull(box.dedupes)
        assertEquals(2, mac.sent.size, "nothing of the last Mac's goes to the next")
    }
}
