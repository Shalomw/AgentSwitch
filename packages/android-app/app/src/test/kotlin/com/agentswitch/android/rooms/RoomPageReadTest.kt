package com.agentswitch.android.rooms

import com.agentswitch.kit.api.APIEndpoint
import com.agentswitch.kit.api.APIError
import com.agentswitch.kit.api.AgentSwitchAPI
import com.agentswitch.kit.api.EndpointKind
import com.agentswitch.kit.api.FixedEndpoint
import com.agentswitch.kit.api.HTTPRequest
import com.agentswitch.kit.api.HTTPResponse
import com.agentswitch.kit.api.HTTPTransport
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.runBlocking

/** The room's page reads only what is new, the room whole now and then (batch2-item5.md; #2711, #2718). */
class RoomPageReadTest {
    /** A Mac that answers each read of the room by what it asks: with `after`, or whole. */
    private class Mac : HTTPTransport {
        val asked = mutableListOf<String>()
        var fails = false
        var whole: IntRange = 1..3
        var new: IntRange = IntRange.EMPTY

        override suspend fun send(request: HTTPRequest): Pair<ByteArray, HTTPResponse> {
            val query = java.net.URI(request.url).rawQuery ?: ""
            asked += query
            if (fails) throw APIError.Transport("timed out")
            val seqs = if ("after=" in query) new else whole
            val messages = seqs.joinToString(",") { """{"seq":$it,"from":"web","text":"m$it","at":1}""" }
            val body = """{"room":{"id":"r","name":"dev"},"messages":[$messages]}"""
            return body.toByteArray() to HTTPResponse(200, mapOf("Content-Type" to "application/json", "ETag" to "E${asked.size}"))
        }

        override suspend fun <T> stream(request: HTTPRequest, read: suspend (HTTPResponse, Flow<ByteArray>) -> T): T = error("no streams")
    }

    private val lan = APIEndpoint(host = "192.168.1.5", port = 4713, kind = EndpointKind.Lan)

    @Test
    fun theNewOnlyThenWholeWhenThereMayBeMoreAfterAFailureAndBackOnScreen() = runBlocking {
        val mac = Mac()
        val api = AgentSwitchAPI(endpoints = FixedEndpoint(lan), transport = mac, token = "t")
        val model = RoomPageModel("r")
        model.refresh(api)
        assertEquals(listOf("main=1"), mac.asked)
        mac.new = 4..5
        model.refresh(api)
        assertEquals("main=1&after=3", mac.asked.last())
        assertEquals((1..5).toList(), model.allMessages.map { it.seq })
        assertEquals((1..5).toList(), model.detail?.messages?.map { it.seq })
        // Exactly as many as come at most: what the page had is let go, the room read whole at once.
        mac.new = 6..1005
        mac.whole = 1006..1205
        model.refresh(api)
        assertEquals(listOf("main=1&after=5", "main=1"), mac.asked.takeLast(2))
        assertEquals((1006..1205).toList(), model.allMessages.map { it.seq })
        // A read that failed (the connection gone): said, and the next is whole.
        mac.new = IntRange.EMPTY
        mac.fails = true
        model.refresh(api)
        assertNotNull(model.error)
        mac.fails = false
        model.refresh(api)
        assertEquals("main=1", mac.asked.last())
        assertNull(model.error)
        model.refresh(api)
        assertEquals("main=1&after=1205", mac.asked.last())
        // Back on screen: whole.
        model.readWhole()
        model.refresh(api)
        assertEquals("main=1", mac.asked.last())
        // Long gone, the last 200 all after what the page has: what lies between is not known, the page starts again.
        mac.whole = 2000..2199
        model.readWhole()
        model.refresh(api)
        assertEquals((2000..2199).toList(), model.allMessages.map { it.seq })
    }
}
