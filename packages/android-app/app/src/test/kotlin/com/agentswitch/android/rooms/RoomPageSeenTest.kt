package com.agentswitch.android.rooms

import com.agentswitch.kit.api.APIEndpoint
import com.agentswitch.kit.api.AgentSwitchAPI
import com.agentswitch.kit.api.EndpointKind
import com.agentswitch.kit.api.FixedEndpoint
import com.agentswitch.kit.api.HTTPRequest
import com.agentswitch.kit.api.HTTPResponse
import com.agentswitch.kit.api.HTTPTransport
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking

/**
 * What is in a room is marked read only while its page is seen — in front and not locked (review #3028): an action
 * begun in front whose answer comes under the lock reads the room again, but does not mark it.
 */
class RoomPageSeenTest {
    /** A Mac with one room, read to 1 of 3; answers a read that has its version with 304. */
    private class Mac : HTTPTransport {
        val reads = mutableListOf<String>()
        val marks = mutableListOf<String>()
        var unchanged = 0

        override suspend fun send(request: HTTPRequest): Pair<ByteArray, HTTPResponse> {
            val path = java.net.URI(request.url).path
            val json = mapOf("Content-Type" to "application/json")
            if (request.method == "POST") {
                marks += path + " " + String(request.body ?: ByteArray(0))
                return """{"readSeq":3}""".toByteArray() to HTTPResponse(200, json)
            }
            reads += path
            if (request.headers["If-None-Match"] == "E1") { unchanged += 1; return ByteArray(0) to HTTPResponse(304, mapOf("ETag" to "E1")) }
            val messages = (1..3).joinToString(",") { """{"seq":$it,"from":"web","text":"m$it","at":1}""" }
            val body = """{"room":{"id":"r","name":"dev","lastSeq":3,"readSeq":1},"messages":[$messages]}"""
            return body.toByteArray() to HTTPResponse(200, json + ("ETag" to "E1"))
        }

        override suspend fun <T> stream(request: HTTPRequest, read: suspend (HTTPResponse, Flow<ByteArray>) -> T): T = error("no streams")
    }

    private val lan = APIEndpoint(host = "192.168.1.5", port = 4713, kind = EndpointKind.Lan)

    @Test
    fun anActionsAnswerUnderTheLockReadsTheRoomButMarksNothingAndTheUnlockMarksIt() = runBlocking {
        val mac = Mac()
        val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = mac, token = "t")
        val model = RoomPageModel("r")
        var seen = true
        model.seen = { seen }
        // Something done in the room (its settings, say), its answer slow; the app is locked once it is on its way.
        val begun = CompletableDeferred<Unit>()
        val answer = CompletableDeferred<Unit>()
        val acting = launch { model.run(api) { begun.complete(Unit); answer.await() } }
        begun.await()
        seen = false
        answer.complete(Unit)
        acting.join()
        assertEquals(listOf("/rooms/r"), mac.reads, "the room read again after it")
        assertEquals(3, model.detail?.room?.lastSeq)
        assertEquals(emptyList(), mac.marks, "not marked under the lock")
        // Unlocked: the page's own read, whole as it is back on screen (RoomPage), though nothing changed (304), marks
        // what is there now.
        seen = true
        model.readWhole()
        model.refresh(api)
        assertEquals(2, mac.reads.size)
        assertEquals(1, mac.unchanged, "the Mac said unchanged")
        assertEquals(listOf("""/rooms/r/read {"seq":3}"""), mac.marks)
    }
}
