package com.agentswitch.android.platform

import android.app.Activity
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * The app lock's turns (user #2945): it locks when the app goes behind, the phone's question is put once each time it
 * locks and only with the app in front, and the button asks again.
 */
class AppLockTest {
    /** The phone's questions, answered by the test: each a reason and how to answer it. */
    private class Phone {
        val asked = mutableListOf<String>()
        val answers = mutableListOf<(Boolean, String?) -> Unit>()
        fun prompt(@Suppress("UNUSED_PARAMETER") activity: Activity?, reason: String, fail: (String?) -> Unit, done: (Boolean) -> Unit) {
            asked += reason
            answers += { ok, why -> if (!ok) fail(why); done(ok) }
        }
        fun answer(ok: Boolean, why: String? = null) = answers.removeAt(0)(ok, why)
    }

    private fun lock(on: Boolean, phone: Phone, saved: MutableList<Boolean> = mutableListOf()) =
        AppLock(on, { saved += it }, phone::prompt)

    @Test
    fun onAtLaunchItIsLockedAndAsksOnceInFront() {
        val phone = Phone()
        val lock = lock(true, phone)
        assertTrue(lock.locked)
        lock.ask(null)
        lock.ask(null)
        assertEquals(listOf("解锁 AgentSwitch"), phone.asked, "one question for one lock")
        phone.answer(true)
        assertFalse(lock.locked)
        lock.ask(null)
        assertEquals(1, phone.asked.size, "open: nothing to ask")
    }

    @Test
    fun cancelledItStaysLockedAndOnlyTheButtonAsksUntilItGoesBehindAgain() {
        val phone = Phone()
        val lock = lock(true, phone)
        lock.ask(null)
        phone.answer(false)
        assertTrue(lock.locked)
        assertNull(lock.lastError, "cancelled by the owner: nothing to say")
        // Back in front (the prompt's own pause and resume): not asked again by itself.
        lock.ask(null)
        assertEquals(1, phone.asked.size)
        // The button asks.
        lock.unlock(null)
        assertEquals(2, phone.asked.size)
        phone.answer(false, "Too many attempts")
        assertEquals("Too many attempts", lock.lastError)
        // Behind while locked, then in front: asked once more.
        lock.lockIfEnabled()
        lock.ask(null)
        assertEquals(3, phone.asked.size)
        phone.answer(true)
        assertFalse(lock.locked)
        assertNull(lock.lastError)
    }

    @Test
    fun goingBehindWhileTheQuestionIsOutDoesNotPutItTwice() {
        val phone = Phone()
        val lock = lock(true, phone)
        lock.ask(null)
        // The phone's PIN screen in front of the app: the app is behind for a moment, still locked.
        lock.lockIfEnabled()
        lock.ask(null)
        assertEquals(1, phone.asked.size)
        phone.answer(true)
        assertFalse(lock.locked)
    }

    @Test
    fun turningItOffBehindThePhonesPinScreenDoesNotLockItButLeavingMeanwhileDoes() {
        val phone = Phone()
        val lock = lock(true, phone)
        lock.ask(null)
        phone.answer(true)
        // Its PIN screen puts the app behind; passed: off, and open.
        lock.setEnabled(false, null)
        lock.lockIfEnabled()
        phone.answer(true)
        assertFalse(lock.enabled)
        assertFalse(lock.locked)
        // On again; then the question to turn it off is cancelled by the app going behind: locked as it would have been.
        lock.setEnabled(true, null)
        phone.answer(true)
        lock.setEnabled(false, null)
        lock.lockIfEnabled()
        phone.answer(false, "Authentication canceled")
        assertTrue(lock.enabled)
        assertTrue(lock.locked)
        lock.ask(null)
        assertEquals("解锁 AgentSwitch", phone.asked.last())
    }

    @Test
    fun oneQuestionAtATime() {
        val phone = Phone()
        val lock = lock(true, phone)
        lock.ask(null)
        lock.unlock(null)
        assertEquals(1, phone.asked.size)
        phone.answer(false)
        lock.unlock(null)
        assertEquals(2, phone.asked.size)
    }

    @Test
    fun openItLocksWhenItGoesBehindAndAsksWhenInFront() {
        val phone = Phone()
        val lock = lock(true, phone)
        lock.ask(null)
        phone.answer(true)
        lock.lockIfEnabled()
        assertTrue(lock.locked)
        lock.ask(null)
        assertEquals(2, phone.asked.size)
    }

    @Test
    fun offItNeverLocksAndTurningItOnOrOffNeedsTheOwner() {
        val phone = Phone()
        val saved = mutableListOf<Boolean>()
        val lock = lock(false, phone, saved)
        assertFalse(lock.locked)
        lock.lockIfEnabled()
        lock.ask(null)
        assertFalse(lock.locked)
        assertEquals(emptyList(), phone.asked)
        lock.setEnabled(true, null)
        phone.answer(false)
        assertFalse(lock.enabled)
        lock.setEnabled(true, null)
        phone.answer(true)
        assertTrue(lock.enabled)
        assertFalse(lock.locked, "turned on: locks the next time it goes behind")
        lock.setEnabled(false, null)
        phone.answer(true)
        assertFalse(lock.enabled)
        assertEquals(listOf("开启解锁保护", "开启解锁保护", "关闭解锁保护"), phone.asked)
        assertEquals(listOf(true, false), saved)
    }
}
