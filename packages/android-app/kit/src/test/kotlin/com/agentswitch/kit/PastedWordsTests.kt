package com.agentswitch.kit

import com.agentswitch.kit.files.PastedWords
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull

/** What the phone says when pasted pictures did not all come (lead #3171): one that cannot be read says to copy it again. */
class PastedWordsTests {
    @Test
    fun testTheClipboard() {
        assertNull(PastedWords.clipboard(read = 2, unreadable = 0))
        assertEquals("剪贴板中无图片", PastedWords.clipboard(read = 0, unreadable = 0))
        assertEquals("剪贴板里的图片读不到，请回到原来的应用重新复制", PastedWords.clipboard(read = 0, unreadable = 1))
        assertEquals("有 1 张图片读不到，没有添加，请回到原来的应用重新复制", PastedWords.clipboard(read = 2, unreadable = 1))
    }

    @Test
    fun testWhatTheKeyboardGave() {
        assertNull(PastedWords.given(unreadable = 0))
        assertEquals("有 2 张图片读不到，没有添加，请回到原来的应用重新复制", PastedWords.given(unreadable = 2))
        assertEquals("一条消息最多带 10 个文件，多出的 3 张没有添加", PastedWords.given(unreadable = 0, over = 3, most = 10))
        assertEquals("有 1 张图片读不到，没有添加，请回到原来的应用重新复制；一条消息最多带 10 个文件，多出的 3 张没有添加", PastedWords.given(unreadable = 1, over = 3, most = 10))
    }

    @Test
    fun testNoFullStop() {
        val all = listOf(PastedWords.clipboard(0, 0), PastedWords.clipboard(0, 1), PastedWords.clipboard(1, 1), PastedWords.given(1, 2, 10))
        for (words in all) assertFalse(words.orEmpty().contains("。"), words)
    }
}
