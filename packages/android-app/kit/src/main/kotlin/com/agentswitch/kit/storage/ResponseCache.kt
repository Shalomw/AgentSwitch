package com.agentswitch.kit.storage

import com.agentswitch.kit.api.HTTPResponse
import com.agentswitch.kit.api.URLQueryItem
import java.io.File
import java.security.MessageDigest
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive

/**
 * The last answers to the reads a page opens with (docs/app-v0.md §5, 慢网络; user #804): the terminals, the
 * sessions, the rooms, a room with its latest messages, a session's latest record. Kept as the Mac sent them, one file
 * each, under the app's cache folder and the Mac's fingerprint, so a page shows the last copy at once — marked as old
 * — and takes the new one when it comes, and can still be read with no network. Other Macs' copies are not mixed in;
 * the system may clear the cache folder, which only costs the first paint. Swift's `ResponseCache`.
 */
class ResponseCache(val folder: File) {
    companion object {
        /** The Mac's own folder under [caches] (the app's cache directory). */
        fun forMac(caches: File, fingerprint: String): ResponseCache =
            ResponseCache(File(File(caches, "responses"), fingerprint.take(16).lowercase()))

        /** Whether a read is kept: a page's first read, not a later page of it (`before`) nor anything else. */
        fun keeps(path: List<String>, query: List<URLQueryItem>): Boolean {
            if (query.any { it.name == "before" || it.name == "q" }) return false
            return when (path.size) {
                1 -> path[0] in setOf("terminals", "sessions", "rooms")
                2 -> path[0] == "rooms" && path[1] !in setOf("attention", "search", "avatars")
                4 -> path[0] == "sessions" && path[3] == "record"
                else -> false
            }
        }
    }

    private fun file(path: List<String>): File {
        val digest = MessageDigest.getInstance("SHA-256").digest(path.joinToString("/").toByteArray()).joinToString("") { "%02x".format(it) }
        return File(folder, digest.take(32) + ".json")
    }

    /** Written whole (a temporary file renamed over the old one). */
    fun save(data: ByteArray, path: List<String>) {
        try {
            folder.mkdirs()
            val target = file(path)
            val temp = File.createTempFile(".${target.name}", ".tmp", folder)
            temp.writeBytes(data)
            if (!temp.renameTo(target)) temp.delete()
        } catch (_: Exception) { }
    }

    /** The bytes kept for [path] and when they came (ms since 1970). */
    fun load(path: List<String>): Pair<ByteArray, Long>? = try {
        val f = file(path)
        if (f.exists()) f.readBytes() to f.lastModified() else null
    } catch (_: Exception) { null }

    /** A Mac removed or paired again: nothing of it stays. */
    fun clear() {
        folder.deleteRecursively()
    }
}

/**
 * Reads asked for again while the same one is on its way share its answer (user #804: 同一请求合并). And the reads of
 * the same thing are taken in the order they were sent (review #2590, #2593): one sent before and answered after a
 * later one (it went out on the network before, which was slow to give up) is not let over that later answer — its
 * caller gets the later one, and the cache keeps that; its failure is the later answer too, not an error to show.
 */
class ReadCoalescer {
    private val lock = Any()
    private val running = HashMap<String, CompletableDeferred<Pair<ByteArray, HTTPResponse>>>()

    /** Counts the reads sent. */
    private var sent = 0L

    /** For each thing read: the latest read of it whose answer was taken. */
    private val taken = HashMap<String, Long>()

    /** That answer, and when it was taken (ms), for a while (a late one comes within a request's longest wait). */
    private val answers = LinkedHashMap<String, Pair<Pair<ByteArray, HTTPResponse>, Long>>()

    /** A read about to go out: its place in the order. */
    fun ticket(): Long = synchronized(lock) { ++sent }

    /**
     * The answer [ticket]'s read of [resource] is to give: its own when no read of it sent later has been answered —
     * then it is the one taken, and [keep] is told (under the lock, so a late one cannot write over it) — else that
     * later answer.
     */
    fun take(resource: String, ticket: Long, answer: Pair<ByteArray, HTTPResponse>, keep: (Pair<ByteArray, HTTPResponse>) -> Unit = {}): Pair<ByteArray, HTTPResponse> =
        synchronized(lock) {
            later(resource, ticket)?.let { return it }
            val status = answer.second.statusCode
            if (status in 200..299 || status == 304) {
                taken[resource] = ticket
                answers.remove(resource)
                answers[resource] = answer to System.currentTimeMillis()
                trim()
                keep(answer)
            }
            answer
        }

    /** The answer of a read of [resource] sent after [ticket] and already taken; null when there is none (or it is forgotten). */
    fun later(resource: String, ticket: Long): Pair<ByteArray, HTTPResponse>? = synchronized(lock) {
        if ((taken[resource] ?: 0L) <= ticket) return null
        answers[resource]?.first
    }

    /** Called with the lock held. */
    private fun trim() {
        val old = System.currentTimeMillis() - keptFor
        val it = answers.entries.iterator()
        while (it.hasNext()) {
            val (_, kept) = it.next()
            if (kept.second < old || answers.size > keptMost) it.remove() else break
        }
    }

    companion object {
        /** What is read, wherever from: the path and the query (not the address, not the headers). */
        fun resource(path: List<String>, query: List<URLQueryItem>): String =
            path.joinToString("/") + "?" + query.joinToString("&") { "${it.name}=${it.value ?: ""}" }

        private const val keptFor = 3 * 60_000L
        private const val keptMost = 48
    }

    suspend fun run(key: String, body: suspend () -> Pair<ByteArray, HTTPResponse>): Pair<ByteArray, HTTPResponse> {
        val (deferred, mine) = synchronized(lock) {
            running[key]?.let { it to false } ?: CompletableDeferred<Pair<ByteArray, HTTPResponse>>().also { running[key] = it }.let { it to true }
        }
        if (!mine) {
            return try {
                deferred.await()
            } catch (e: CancellationException) {
                // The one who asked first gave up (left its page): ask it ourselves, unless we are going too.
                if (!currentCoroutineContext().isActive) throw e
                run(key, body)
            }
        }
        try {
            val answer = body()
            deferred.complete(answer)
            return answer
        } catch (e: CancellationException) {
            deferred.cancel(e)
            throw e
        } catch (e: Throwable) {
            deferred.completeExceptionally(e)
            throw e
        } finally {
            synchronized(lock) { if (running[key] === deferred) running.remove(key) }
        }
    }
}

/** The sessions list as last read (ResponseCache). */
fun com.agentswitch.kit.api.AgentSwitchAPI.cachedSessions(): List<com.agentswitch.kit.api.SessionSummary>? =
    cached(listOf("sessions"), com.agentswitch.kit.api.SessionList.serializer())?.first?.sessions
