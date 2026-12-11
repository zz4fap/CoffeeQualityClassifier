package com.example.coffe_class

/** Owns a single capture on the Camera2 handler thread. */
internal class CaptureDeadline<T : Any>(
    private val timeoutMs: Long,
    private val schedule: (Runnable, Long) -> Unit,
    private val cancel: (Runnable) -> Unit,
) {
    var current: T? = null
        private set
    private var task: Runnable? = null

    fun start(request: T, onTimeout: (T) -> Unit) {
        check(current == null)
        current = request
        val deadline = object : Runnable {
            override fun run() {
                if (task === this) onTimeout(request)
            }
        }
        task = deadline
        schedule(deadline, timeoutMs)
    }

    fun finish(request: T): Boolean {
        if (current !== request) return false
        current = null
        task?.let(cancel)
        task = null
        return true
    }
}
