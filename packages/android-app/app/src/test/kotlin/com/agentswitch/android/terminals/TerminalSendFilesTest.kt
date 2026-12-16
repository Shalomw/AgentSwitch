package com.agentswitch.android.terminals

import com.agentswitch.kit.api.APIEndpoint
import com.agentswitch.kit.api.AgentSwitchAPI
import com.agentswitch.kit.api.EndpointKind
import com.agentswitch.kit.api.FixedEndpoint
import com.agentswitch.kit.api.HTTPRequest
import com.agentswitch.kit.api.HTTPResponse
import com.agentswitch.kit.api.HTTPTransport
import com.agentswitch.kit.api.MacPick
import com.agentswitch.kit.api.TerminalInfo
import com.agentswitch.kit.api.TerminalStatus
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
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout

/**
 * A terminal's reply with files in it (review #3175): a file added while the reply is on its way (the keyboard gives
 * pictures while it is) stays for the next one when the reply's answer comes; only the reply's own leave. And while
 * one is on its way, another does not go.
 */
class TerminalSendFilesTest {
    /** A Mac whose replies wait for `gate`; the stream never says anything. */
    private class Mac : HTTPTransport {
        val asked: MutableList<String> = Collections.synchronizedList(mutableListOf())
        val bodies: MutableList<String> = Collections.synchronizedList(mutableListOf())
        val gate = CompletableDeferred<Unit>()

        override suspend fun send(request: HTTPRequest): Pair<ByteArray, HTTPResponse> {
            val path = request.url.substringAfter(":4713").substringBefore("?")
            if (path.endsWith("/commands")) return """{"commands":[]}""".toByteArray() to HTTPResponse(200, mapOf("Content-Type" to "application/json"))
            asked += request.method + " " + path
            bodies += request.body?.decodeToString() ?: ""
            gate.await()
            return """{"sealed":0,"attached":1}""".toByteArray() to HTTPResponse(200, mapOf("Content-Type" to "application/json"))
        }

        override suspend fun <T> stream(request: HTTPRequest, read: suspend (HTTPResponse, Flow<ByteArray>) -> T): T = awaitCancellation()
    }

    private val terminal = TerminalInfo(id = "t1", harness = "claude", cwd = "/tmp/demo", name = "demo", status = TerminalStatus.Idle, createdAt = 0, lastOutputAt = 0)

    @Test
    fun aFileAddedWhileTheReplyGoesStaysForTheNext() = runBlocking {
        val mac = Mac()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            withTimeout(5_000) {
                val api = AgentSwitchAPI(endpoints = FixedEndpoint(APIEndpoint(host = "192.168.1.5", port = 4713, kind = EndpointKind.Lan)), transport = mac, token = "tok")
                val page = TerminalPageModel(terminal, 12f, showsScreen = false, screenId = "phone-test", scope = scope)
                page.start(api, null)
                val first = page.addMacFiles(listOf(MacPick("/tmp/demo/a.txt", isFolder = false))).single()
                val going = async(start = CoroutineStart.UNDISPATCHED) { page.send("看 $first", sealed = false) }
                assertEquals(listOf("POST /terminals/t1/input"), mac.asked.toList())
                assertTrue(page.sending)
                // On its way: another does not go, and a file added now is kept.
                assertFalse(page.send("again", sealed = false))
                assertEquals(1, mac.asked.size)
                val second = page.addMacFiles(listOf(MacPick("/tmp/demo/b.txt", isFolder = false))).single()
                assertEquals("[File #2]", second)
                mac.gate.complete(Unit)
                assertTrue(going.await())
                assertEquals(listOf("b.txt"), page.draftFiles.map { it.name }, "only what went leaves")
                assertTrue("/tmp/demo/a.txt" in mac.bodies[0] && "/tmp/demo/b.txt" !in mac.bodies[0], mac.bodies[0])
                // The next takes the one kept.
                assertTrue(page.send(second, sealed = false))
                assertTrue("/tmp/demo/b.txt" in mac.bodies[1], mac.bodies[1])
                assertTrue(page.draftFiles.isEmpty())
            }
        } finally {
            scope.cancel()
        }
    }
}
