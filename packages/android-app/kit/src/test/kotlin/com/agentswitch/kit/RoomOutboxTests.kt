package com.agentswitch.kit

import com.agentswitch.kit.api.*
import com.agentswitch.kit.connection.RetrySchedule
import com.agentswitch.kit.support.KitJson
import kotlin.test.*
import kotlin.time.Duration.Companion.seconds
import com.agentswitch.kit.connection.ConnectionState
import com.agentswitch.kit.connection.NetworkPathSnapshot
import com.agentswitch.kit.connection.ProbeOutcome
import com.agentswitch.kit.pairing.*
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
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

    /** Review #2688 ③: a read that holds one on its way takes it at once; how that send ends is nothing to it then. */
    @Test
    fun aReadThatHoldsOneOnItsWayTakesItAtOnceAndItsLateFailureIsNothing() = runTest {
        for (keeps in listOf(null, true)) {
            val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
            val sent = mutableListOf<String>()
            val gone = mutableListOf<String>()
            val box = RoomOutbox(backgroundScope, send = { o ->
                sent += o.cid
                if (o.cid == "aaaaaaaa1") { gate.await(); throw timedOut }
                RoomSaid(RoomMessage(seq = 9, from = RoomSeat.you, text = o.text, at = 1, cid = o.cid))
            }, gone = { gone += it.cid }, retry = RetrySchedule(jitter = 0.0))
            if (keeps == true) {
                box.submit(out("cccccccc0"))
                runCurrent()
                assertEquals(true, box.dedupes)
            }
            box.submit(out("aaaaaaaa1"))
            box.submit(out("bbbbbbbb2"))
            runCurrent()
            box.seen("r", listOf(message(5, "aaaaaaaa1", "aaaaaaaa1")))
            assertEquals(listOf("aaaaaaaa1"), gone)
            // Its send stopped (review #2733): the next goes now, not when that one's answer comes.
            runCurrent()
            assertEquals(listOf("aaaaaaaa1", "bbbbbbbb2"), sent.filter { it != "cccccccc0" }, "$keeps")
            assertTrue(box.items.value.isEmpty(), "$keeps: ${box.items.value}")
            // Whatever that one's way ends in: not Not Sent, not sent again.
            gate.complete(Unit)
            runCurrent()
            advanceTimeBy(30.seconds)
            runCurrent()
            assertTrue(box.items.value.isEmpty(), "$keeps: ${box.items.value}")
            assertEquals(1, sent.count { it == "aaaaaaaa1" }, "$keeps: $sent")
            assertEquals(1, sent.count { it == "bbbbbbbb2" }, "$keeps: $sent")
        }
    }

    /** Review #2688 ③: one waiting for the connection that a read holds lets the next go at once. */
    @Test
    fun aReadThatHoldsOneWaitingLetsTheNextGo() = runTest {
        val mac = Mac()
        val box = outbox(mac)
        mac.script.addLast(APIError.Unreachable)
        box.submit(out("aaaaaaaa1"))
        box.submit(out("bbbbbbbb2"))
        runCurrent()
        assertEquals(listOf("aaaaaaaa1"), mac.sent.map { it.cid }, "B waits behind A")
        box.seen("r", listOf(message(5, "aaaaaaaa1", "aaaaaaaa1")))
        runCurrent()
        assertEquals(listOf("aaaaaaaa1", "bbbbbbbb2"), mac.sent.map { it.cid })
        assertTrue(box.items.value.isEmpty())
    }

    /** Review #2688 ④: only the user's own messages say one sent from here is there. */
    @Test
    fun aMembersMessageWithTheSameNumberIsNotTheUsers() = runTest {
        val mac = Mac()
        val gone = mutableListOf<String>()
        val box = RoomOutbox(backgroundScope, send = { mac.send(it) }, gone = { gone += it.cid }, retry = RetrySchedule(jitter = 0.0))
        mac.script.addLast(APIError.Unreachable)
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        val members = listOf(RoomMessage(seq = 5, from = "web", text = "x", at = 1, cid = "aaaaaaaa1"))
        box.seen("r", members)
        assertEquals(listOf("aaaaaaaa1"), box.items.value.map { it.cid })
        assertTrue(gone.isEmpty())
        assertEquals(emptySet(), RoomOutgoing.numbers(members), "the pages count it as the read does")
        assertEquals(setOf("aaaaaaaa1"), RoomOutgoing.numbers(members + message(6, "y", "aaaaaaaa1")))
    }

    /** Review #2687 ①②: Delete says it is off the line (a send of it stops) and lets what it came with go. */
    @Test
    fun deleteTakesItOffTheLineAndLetsItsPicturesGo() = runTest {
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
        val gone = mutableListOf<String>()
        val steps = mutableListOf<String>()
        lateinit var box: RoomOutbox
        box = RoomOutbox(backgroundScope, send = { o ->
            if (o.cid == "aaaaaaaa1") {
                steps += "put"
                gate.await()
                if (!box.holds(o.cid)) throw RoomOutbox.Withdrawn()
                steps += "post"
            }
            RoomSaid(RoomMessage(seq = 9, from = RoomSeat.you, text = o.text, at = 1, cid = o.cid))
        }, gone = { gone += it.cid }, retry = RetrySchedule(jitter = 0.0))
        box.submit(out("aaaaaaaa1"))
        box.submit(out("bbbbbbbb2"))
        runCurrent()
        assertTrue(box.holds("aaaaaaaa1"))
        box.remove("aaaaaaaa1")
        assertFalse(box.holds("aaaaaaaa1"))
        assertEquals(listOf("aaaaaaaa1"), gone)
        // Its send stopped (review #2733): the next goes now.
        runCurrent()
        assertTrue(box.items.value.isEmpty(), "the next went: ${box.items.value}")
        gate.complete(Unit)
        runCurrent()
        assertEquals(listOf("put"), steps)
    }

    /** Review #2733: taking off one Not Sent leaves the one on its way alone. */
    @Test
    fun takingOffOneNotSentLeavesTheOneOnItsWayAlone() = runTest {
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
        val sent = mutableListOf<String>()
        val said = mutableListOf<RoomMessage>()
        val box = RoomOutbox(backgroundScope, send = { o ->
            sent += o.cid
            if (o.cid == "aaaaaaaa1") throw timedOut
            gate.await()
            RoomSaid(RoomMessage(seq = 9, from = RoomSeat.you, text = o.text, at = 1, cid = o.cid))
        }, said = { _, m -> said += m }, retry = RetrySchedule(jitter = 0.0))
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        assertEquals(RoomOutgoing.State.NotSent, box.items.value.single().state)
        box.submit(out("bbbbbbbb2"))
        runCurrent()
        box.remove("aaaaaaaa1")
        runCurrent()
        gate.complete(Unit)
        runCurrent()
        assertEquals(listOf("aaaaaaaa1", "bbbbbbbb2"), sent)
        assertEquals(1, said.size, "B was said back")
        assertTrue(box.items.value.isEmpty())
    }

    /**
     * Review #2772: one taken off wakes only a wait for it — another room's message, or another in the same room, that
     * waits for the connection goes on waiting.
     */
    @Test
    fun takingOneOffWakesOnlyAWaitForIt() = runTest {
        for (end in listOf<Exception>(APIError.Unreachable, refused)) {
            val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
            val sent = mutableListOf<String>()
            val box = RoomOutbox(backgroundScope, send = { o ->
                sent += o.cid
                when (o.cid) {
                    "aaaaaaaa1" -> throw timedOut
                    "cccccccc3" -> { gate.await(); throw end }
                    else -> RoomSaid(RoomMessage(seq = 9, from = RoomSeat.you, text = o.text, at = 1, cid = o.cid))
                }
            }, retry = RetrySchedule(jitter = 0.0))
            box.submit(out("aaaaaaaa1", room = "one"))
            runCurrent()
            assertEquals(RoomOutgoing.State.NotSent, box.items.value.single().state)
            // Another room's, on its way while A is taken off; it never left the phone.
            box.submit(out("cccccccc3", room = "two"))
            runCurrent()
            box.remove("aaaaaaaa1")
            gate.complete(Unit)
            runCurrent()
            assertEquals(listOf("aaaaaaaa1", "cccccccc3"), sent, "$end")
            // The same room: B waits for the connection; A beside it, Not Sent, taken off.
            box.submit(out("aaaaaaaa1", room = "two"))
            runCurrent()
            box.remove("aaaaaaaa1")
            runCurrent()
            assertEquals(1, sent.count { it == "cccccccc3" }, "$end: $sent")
            // The connection back: it goes again.
            box.connected()
            runCurrent()
            assertEquals(2, sent.count { it == "cccccccc3" }, "$end: $sent")
        }
    }

    /**
     * Review #2783: one taken off the line after its failure but before its wait begins (here, as its pace is worked
     * out) does not wait: the next goes at once.
     */
    @Test
    fun oneTakenOffBeforeItsWaitBeginsLetsTheNextGo() = runTest {
        for (how in listOf("remove", "seen")) {
            val mac = Mac()
            mac.script.addLast(refused)
            var box: RoomOutbox? = null
            val pace = object : AbstractList<kotlin.time.Duration>() {
                override val size = 1
                override fun get(index: Int): kotlin.time.Duration {
                    if (how == "remove") box!!.remove("aaaaaaaa1") else box!!.seen("r", listOf(message(5, "aaaaaaaa1", "aaaaaaaa1")))
                    return 8.seconds
                }
            }
            box = RoomOutbox(backgroundScope, send = { mac.send(it) }, retry = RetrySchedule(steps = pace, jitter = 0.0))
            box.submit(out("aaaaaaaa1"))
            box.submit(out("bbbbbbbb2"))
            runCurrent()
            assertEquals(listOf("aaaaaaaa1", "bbbbbbbb2"), mac.sent.map { it.cid }, how)
            assertTrue(box.items.value.isEmpty(), how)
        }
    }

    /** Review #2690 ⑥: a send to the last Mac that ends after the switch (it did not stop when told) is nothing to this one. */
    @Test
    fun aSendToTheLastMacThatEndsAfterTheSwitchIsNothingToThisOne() = runTest {
        val first = kotlinx.coroutines.CompletableDeferred<Unit>()
        val second = kotlinx.coroutines.CompletableDeferred<Unit>()
        val said = mutableListOf<RoomMessage>()
        val sent = mutableListOf<String>()
        val box = RoomOutbox(backgroundScope, send = { o ->
            sent += o.cid
            if (o.cid == "aaaaaaaa1") {
                // Deaf to being cancelled: it comes back when it does.
                kotlin.coroutines.suspendCoroutine<Unit> { c -> first.invokeOnCompletion { c.resumeWith(Result.success(Unit)) } }
                RoomSaid(RoomMessage(seq = 9, from = RoomSeat.you, text = o.text, at = 1, cid = o.cid))
            } else {
                second.await()
                // The next Mac keeps no numbers.
                RoomSaid(RoomMessage(seq = 3, from = RoomSeat.you, text = o.text, at = 1, cid = null))
            }
        }, said = { _, m -> said += m }, retry = RetrySchedule(jitter = 0.0))
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        box.reset()
        box.submit(out("bbbbbbbb2"))
        runCurrent()
        first.complete(Unit)
        runCurrent()
        assertNull(box.dedupes, "the last Mac's answer says nothing of this one")
        assertTrue(said.isEmpty())
        assertEquals(listOf("aaaaaaaa1", "bbbbbbbb2"), sent, "the next Mac's message goes once, by its own line")
        second.complete(Unit)
        runCurrent()
        assertEquals(false, box.dedupes)
        assertEquals(listOf(3), said.map { it.seq })
        assertTrue(box.items.value.isEmpty())
    }

    /** What wakes the line (AppModel's): an address where there was none or another; a network back with one kept. */
    @Test
    fun theLineIsWokenWhenTheConnectionSaysItCanGo() {
        val tailnet = APIEndpoint(host = "100.101.102.103", port = 4713, kind = EndpointKind.Tailnet)
        var woken = 0
        val wakes = OutboxWakes { woken += 1 }
        wakes.signals(com.agentswitch.kit.connection.LinkSignals(offline = true))
        wakes.signals(com.agentswitch.kit.connection.LinkSignals())
        wakes.state(ConnectionState.Selecting)
        assertEquals(0, woken, "a network back with no address: nothing to send to")
        wakes.state(ConnectionState.Connected(lan))
        assertEquals(1, woken)
        wakes.state(ConnectionState.Connected(lan))
        assertEquals(1, woken, "the same address again")
        wakes.state(ConnectionState.Connected(tailnet))
        assertEquals(2, woken, "another address")
        wakes.signals(com.agentswitch.kit.connection.LinkSignals(slow = true))
        wakes.signals(com.agentswitch.kit.connection.LinkSignals(offline = true))
        assertEquals(2, woken)
        wakes.signals(com.agentswitch.kit.connection.LinkSignals(updating = true))
        assertEquals(3, woken, "the network back, the address kept")
        wakes.reset()
        wakes.signals(com.agentswitch.kit.connection.LinkSignals(offline = true))
        wakes.signals(com.agentswitch.kit.connection.LinkSignals())
        assertEquals(3, woken, "another connection: its address is not known yet")
        wakes.state(ConnectionState.Connected(tailnet))
        assertEquals(4, woken)
    }

    /**
     * Review #2689 ⑤: the same Wi-Fi gone and back in front keeps the address (the state says Connected once), and
     * what was sent meanwhile goes once the network is back — woken as AppModel wakes it.
     */
    @Test
    fun theSameWiFiBackInFrontSendsWhatWaits() = runTest {
        val wifi = NetworkPathSnapshot(satisfied = true, interfaces = listOf("wifi:wlan0"))
        val none = NetworkPathSnapshot(satisfied = false, interfaces = emptyList())
        val prober = FakeProber(mapOf(lan.host to ProbeOutcome.Ok))
        val manager = manager(PairingPayload.sample().addressBook, prober)
        val paths = ScriptedPaths(now = wifi)
        manager.startMonitoring(paths)
        paths.emit(wifi)
        val sent = mutableListOf<String>()
        val box = RoomOutbox(backgroundScope, send = { o ->
            manager.endpoint()
            sent += o.cid
            RoomSaid(RoomMessage(seq = 9, from = RoomSeat.you, text = o.text, at = 1, cid = o.cid))
        }, retry = RetrySchedule(jitter = 0.0))
        val wakes = OutboxWakes { box.connected() }
        val states = mutableListOf<ConnectionState>()
        backgroundScope.launch { manager.states().collect { states += it; wakes.state(it) } }
        backgroundScope.launch { manager.signals().collect { wakes.signals(it) } }
        manager.reselect()
        runCurrent()
        assertEquals(ConnectionState.Connected(lan), manager.current)
        paths.emit(none)
        runCurrent()
        box.submit(out("aaaaaaaa1"))
        runCurrent()
        assertTrue(sent.isEmpty(), "no network: nothing goes")
        paths.emit(wifi)
        runCurrent()
        advanceTimeBy(30.seconds)
        runCurrent()
        assertEquals(listOf("aaaaaaaa1"), sent)
        assertTrue(box.items.value.isEmpty())
        assertEquals(1, states.count { it.endpoint != null }, "the address kept all along: $states")
        assertTrue(states.none { it == ConnectionState.Unreachable }, "$states")
        manager.stop()
    }
}
