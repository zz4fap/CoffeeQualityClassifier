package com.example.coffe_class

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class CaptureDeadlineTest {
    private class Fixture {
        val pending = mutableListOf<Runnable>()
        val scheduled = mutableListOf<Runnable>()
        val timedOut = mutableListOf<Any>()
        val deadline = CaptureDeadline<Any>(
            8000L,
            { task, delay ->
                assertEquals(8000L, delay)
                pending.add(task)
                scheduled.add(task)
            },
            { pending.remove(it) },
        )

        fun start(request: Any) = deadline.start(request) {
            timedOut.add(it)
            assertTrue(deadline.finish(it))
        }
    }

    @Test
    fun completedPhotoCancelsItsOwnDeadlineAndCannotFailLaterPhotos() {
        val fixture = Fixture()
        val first = Any()
        val second = Any()
        val third = Any()
        fixture.start(first)
        assertTrue(fixture.deadline.finish(first))
        assertTrue(fixture.pending.isEmpty())

        fixture.start(second)
        assertTrue(fixture.deadline.finish(second))
        fixture.start(third)

        // Simulate callbacks already dequeued when the first two shots ended.
        fixture.scheduled[0].run()
        fixture.scheduled[1].run()
        assertSame(third, fixture.deadline.current)
        assertTrue(fixture.timedOut.isEmpty())
        assertFalse(fixture.deadline.finish(first))
        assertEquals(listOf(fixture.scheduled[2]), fixture.pending)

        assertTrue(fixture.deadline.finish(third))
        assertTrue(fixture.pending.isEmpty())
    }

    @Test
    fun realTimeoutCompletesOnlyTheCurrentRequestOnce() {
        val fixture = Fixture()
        val timedOut = Any()
        fixture.start(timedOut)
        val deadline = fixture.pending.single()
        deadline.run()
        deadline.run()
        assertEquals(listOf(timedOut), fixture.timedOut)
        assertNull(fixture.deadline.current)
        assertTrue(fixture.pending.isEmpty())

        val next = Any()
        fixture.start(next)
        deadline.run()
        assertSame(next, fixture.deadline.current)
        assertEquals(listOf(timedOut), fixture.timedOut)
    }

    @Test
    fun callbackFromReleasedSessionCannotExpireAReusedRequest() {
        val fixture = Fixture()
        val request = Any()
        fixture.start(request)
        val releasedSessionDeadline = fixture.pending.single()
        assertTrue(fixture.deadline.finish(request))
        fixture.start(request)
        releasedSessionDeadline.run()
        assertSame(request, fixture.deadline.current)
        assertTrue(fixture.timedOut.isEmpty())
    }
}
