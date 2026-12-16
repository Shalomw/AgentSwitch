package com.agentswitch.kit

import com.agentswitch.kit.files.GivenPictures
import kotlin.test.Test
import kotlin.test.assertEquals

/**
 * Pictures given by their addresses (review #3255): each kind asked once, what that throws taken as not told, what
 * reading throws counted as not read, and only bytes that read as a picture taken for one.
 */
class GivenPicturesTests {
    private val png = byteArrayOf(0x89.toByte(), 'P'.code.toByte(), 'N'.code.toByte(), 'G'.code.toByte())
    private val bad = byteArrayOf(1, 2, 3)

    /** Made-up addresses: their told kinds, their bytes, and how often each kind was asked. */
    private class Given(val kinds: Map<String, () -> String?>, val bytes: Map<String, () -> ByteArray?>) {
        val asked = HashMap<String, Int>()
        fun read(addresses: List<String>, othersUnreadable: Boolean = false) = GivenPictures.read(
            addresses,
            typeOf = { a -> asked[a] = (asked[a] ?: 0) + 1; kinds[a]?.invoke() },
            bytesOf = { a -> bytes[a]?.invoke() },
            pictureType = { data -> if (data.size == 4 && data[1] == 'P'.code.toByte()) "image/png" else null },
            extension = { kind -> mapOf("image/png" to "png", "image/gif" to "gif")[kind] },
            name = { i -> "pasted-${i + 1}" },
            othersUnreadable = othersUnreadable,
        )
    }

    @Test
    fun aKindThatThrowsIsAskedOnceAndTakenAsNotTold() {
        val given = Given(
            kinds = mapOf("a" to { throw SecurityException("no") }, "b" to { throw SecurityException("no") }),
            bytes = mapOf("a" to { png }, "b" to { throw SecurityException("no") }),
        )
        val read = given.read(listOf("a", "b"))
        assertEquals(listOf("pasted-1.png"), read.files.map { it.name })
        assertEquals("image/png", read.files.single().type)
        assertEquals(1, read.unreadable)
        assertEquals(mapOf("a" to 1, "b" to 1), given.asked)
    }

    @Test
    fun bytesThatAreNoPictureAreNotTaken() {
        val given = Given(
            kinds = mapOf("a" to { "image/png" }, "b" to { "image/png" }, "c" to { null }, "d" to { "image/jpeg" }),
            bytes = mapOf("a" to { bad }, "b" to { png }, "c" to { ByteArray(0) }, "d" to { null }),
        )
        val read = given.read(listOf("a", "b", "c", "d"))
        // Only the one that reads as a picture, named by its place among all given.
        assertEquals(listOf("pasted-2.png"), read.files.map { it.name })
        assertEquals(3, read.unreadable)
    }

    @Test
    fun anotherKindIsPassedOverOrCountedWhenOfferedAsAPicture() {
        val given = Given(kinds = mapOf("t" to { "text/plain" }, "p" to { "image/png" }), bytes = mapOf("t" to { png }, "p" to { png }))
        // The clipboard's: a text's address is no picture, and nothing to say.
        val clip = given.read(listOf("t", "p"))
        assertEquals(listOf("pasted-2.png"), clip.files.map { it.name })
        assertEquals(0, clip.unreadable)
        // The keyboard's: it offered each as a picture, so one that is not is said.
        val offered = given.read(listOf("t", "p"), othersUnreadable = true)
        assertEquals(1, offered.files.size)
        assertEquals(1, offered.unreadable)
    }

    @Test
    fun aGifIsTakenAsItIs() {
        val gif = byteArrayOf('G'.code.toByte(), 'I'.code.toByte(), 'F'.code.toByte())
        val given = Given(kinds = mapOf("g" to { "image/gif" }), bytes = mapOf("g" to { gif }))
        val read = given.read(listOf("g"))
        assertEquals(listOf("pasted-1.gif"), read.files.map { it.name })
        assertEquals("image/gif", read.files.single().type)
        assertEquals(0, read.unreadable)
    }
}
