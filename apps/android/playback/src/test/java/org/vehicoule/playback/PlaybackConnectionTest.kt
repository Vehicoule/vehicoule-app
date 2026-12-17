package org.vehicoule

import com.google.common.util.concurrent.MoreExecutors
import com.google.common.util.concurrent.SettableFuture
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Test

class PlaybackConnectionTest {
    @Test
    fun cancellingOwnerInterruptsThePendingConnection() = runBlocking {
        withTimeout(1_000) {
            val waiting = CompletableDeferred<Unit>()
            val future = SettableFuture.create<Int>()
            var attempts = 0
            val owner = launch {
                maintainSession {
                    attempts++
                    waiting.complete(Unit)
                    future.awaitController(MoreExecutors.directExecutor())
                }
            }
            waiting.await()
            owner.cancelAndJoin()
            assertEquals(1, attempts)
        }
    }

    @Test
    fun cancelledControllerRetriesWhileTheOwnerIsAlive() = assertRetry { it.cancel(false) }

    @Test
    fun stalledControllerRetriesWithoutWaitingForAStartCommand() = assertRetry { }

    private fun assertRetry(firstAttempt: (SettableFuture<Int>) -> Unit) = runBlocking {
        withTimeout(3_000) {
            val connected = CompletableDeferred<Int>()
            var attempts = 0
            val owner = launch {
                maintainSession {
                    val future = SettableFuture.create<Int>()
                    attempts++
                    if (attempts == 1) firstAttempt(future) else future.set(attempts)
                    connected.complete(future.awaitController(MoreExecutors.directExecutor(), timeoutMs = 50))
                    awaitCancellation()
                }
            }
            try {
                assertEquals(2, connected.await())
            } finally {
                owner.cancelAndJoin()
            }
            assertEquals(2, attempts)
        }
    }
}
