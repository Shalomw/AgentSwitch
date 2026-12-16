package com.agentswitch.kit.files

/**
 * What the phone says when pictures pasted or given by the keyboard did not all come into the box (lead #3171). One it
 * cannot read is most often another app's own address this one may not open (Gboard's clipboard panel can leave its
 * own on the clipboard): copied again in the app it came from, it reads.
 */
object PastedWords {
    /** `+` › Paste Image: `read` pictures taken, `unreadable` on the clipboard but not to be read; null when all came. */
    fun clipboard(read: Int, unreadable: Int): String? = when {
        unreadable > 0 -> unreadable(unreadable, all = read == 0)
        read == 0 -> "剪贴板中无图片"
        else -> null
    }

    /**
     * Pictures given by the keyboard or a long press: `unreadable` not to be read, `over` more than the message takes
     * (`most` at most); null when all came.
     */
    fun given(unreadable: Int, over: Int = 0, most: Int = 0): String? = listOfNotNull(
        if (unreadable > 0) unreadable(unreadable, all = false) else null,
        if (over > 0) "一条消息最多带 $most 个文件，多出的 $over 张没有添加" else null,
    ).joinToString("；").ifEmpty { null }

    private fun unreadable(count: Int, all: Boolean): String =
        (if (all) "剪贴板里的图片读不到" else "有 $count 张图片读不到，没有添加") + "，请回到原来的应用重新复制"
}
