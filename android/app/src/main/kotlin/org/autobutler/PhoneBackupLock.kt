package org.autobutler

/**
 * The one lock every phone backup run holds (#4165). It lives in the app's
 * process, so the app's engine and a background wake's engine, each with an
 * isolate of its own, see the same lock and never run at once.
 */
object PhoneBackupLock {
    private var owner: String? = null

    /** Takes the lock for [who]. False while anyone holds it. */
    @Synchronized
    fun tryAcquire(who: String): Boolean {
        if (owner != null) return false
        owner = who
        return true
    }

    /** Gives the lock back if [who] holds it, as an engine going away does. */
    @Synchronized
    fun release(who: String) {
        if (owner == who) owner = null
    }
}
