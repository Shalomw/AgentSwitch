package com.agentswitch.kit.files

/**
 * Pictures given by their addresses (the clipboard's, the keyboard's): which read as pictures, and how many did not
 * (review #3255). Each address's kind is asked once and what that throws is taken as not told; its bytes are read with
 * nothing thrown let out; and only bytes that read as a picture are taken for one, so nothing is counted as come that
 * the box then drops without a word. A GIF or SVG said to be one is taken as it is (they are not shrunk).
 */
object GivenPictures {
    class Read(val files: List<UploadFile>, val unreadable: Int)

    /**
     * `addresses` read: `typeOf` says an address's kind (null: not told), `bytesOf` reads it, `pictureType` says what
     * picture bytes are (null: none), `extension` a kind's file extension. One said to be something else than a picture
     * is passed over, or, when `othersUnreadable` (the keyboard offered it as a picture), counted as not read. Each is
     * named `name(i)` (its place among `addresses`) and its extension.
     */
    fun <A> read(
        addresses: List<A>,
        typeOf: (A) -> String?,
        bytesOf: (A) -> ByteArray?,
        pictureType: (ByteArray) -> String?,
        extension: (String) -> String?,
        name: (Int) -> String,
        othersUnreadable: Boolean = false,
    ): Read {
        val files = ArrayList<UploadFile>()
        var unreadable = 0
        addresses.forEachIndexed { i, address ->
            val told = try { typeOf(address) } catch (_: Exception) { null }
            if (told != null && !told.startsWith("image/")) {
                if (othersUnreadable) unreadable += 1
                return@forEachIndexed
            }
            val data = try { bytesOf(address) } catch (_: Exception) { null }
            val kept = told != null && (told == "image/gif" || told.startsWith("image/svg"))
            val kind = when {
                data == null || data.isEmpty() -> null
                kept -> told
                else -> pictureType(data)
            }
            if (data == null || kind == null) {
                unreadable += 1
                return@forEachIndexed
            }
            files += UploadFile(name = "${name(i)}.${extension(kind) ?: "jpg"}", type = kind, data = data)
        }
        return Read(files, unreadable)
    }
}
