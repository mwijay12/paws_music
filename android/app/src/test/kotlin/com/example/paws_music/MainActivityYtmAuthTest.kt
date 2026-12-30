package com.example.paws_music

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MainActivityYtmAuthTest {

    @Test
    fun startLoginClearsPendingStateAndReportsErrorWhenActivityLaunchThrows() {
        val state = YtmAuthChannelState<String>()
        var alreadyInProgressCalls = 0
        var failedMessage: String? = null

        state.startLogin(
            token = "req-1",
            onAlreadyInProgress = { alreadyInProgressCalls++ },
            launchActivity = { throw IllegalStateException("WebView activity unavailable") },
            onLaunchFailed = { failedMessage = it.message }
        )

        assertEquals(0, alreadyInProgressCalls)
        assertEquals("WebView activity unavailable", failedMessage)
        assertFalse(state.hasPendingLogin())
        assertNull(state.consumePendingLogin())

        // Subsequent login attempt must NOT be blocked by stale LOGIN_IN_PROGRESS state.
        var secondLaunched = false
        state.startLogin(
            token = "req-2",
            onAlreadyInProgress = { alreadyInProgressCalls++ },
            launchActivity = { secondLaunched = true },
            onLaunchFailed = { throw AssertionError("Unexpected launch failure") }
        )
        assertTrue(secondLaunched)
        assertEquals(0, alreadyInProgressCalls)
        assertTrue(state.hasPendingLogin())
        assertEquals("req-2", state.consumePendingLogin())
        assertFalse(state.hasPendingLogin())
    }

    @Test
    fun startLoginRejectsConcurrentAttemptWhilePendingIsActive() {
        val state = YtmAuthChannelState<String>()
        var alreadyInProgressCalls = 0
        var launchCount = 0

        state.startLogin(
            token = "req-1",
            onAlreadyInProgress = { alreadyInProgressCalls++ },
            launchActivity = { launchCount++ },
            onLaunchFailed = { throw AssertionError("Unexpected failure") }
        )
        state.startLogin(
            token = "req-2",
            onAlreadyInProgress = { alreadyInProgressCalls++ },
            launchActivity = { launchCount++ },
            onLaunchFailed = { throw AssertionError("Unexpected failure") }
        )

        assertEquals(1, launchCount)
        assertEquals(1, alreadyInProgressCalls)
        assertEquals("req-1", state.consumePendingLogin())
    }

    @Test
    fun cancelPendingOnDestroyClearsPendingLoginAndSurvivesCallbackException() {
        val state = YtmAuthChannelState<String>()
        state.startLogin(
            token = "req-destroy",
            onAlreadyInProgress = {},
            launchActivity = {},
            onLaunchFailed = {}
        )

        var cancelledToken: String? = null
        state.cancelPendingOnDestroy { token ->
            cancelledToken = token
            throw IllegalStateException("Flutter engine already detached")
        }

        assertEquals("req-destroy", cancelledToken)
        assertFalse(state.hasPendingLogin())

        // Second destroy call is a safe no-op.
        var secondCancelCalled = false
        state.cancelPendingOnDestroy { secondCancelCalled = true }
        assertFalse(secondCancelCalled)
    }

    @Test
    fun clearCookiesSafelyReturnsFalseWithoutCrashingOrHangingWhenCookieManagerThrows() {
        val state = YtmAuthChannelState<String>()
        val results = mutableListOf<Boolean>()

        // Simulates Android device with disabled System WebView where all WebView/CookieManager APIs throw.
        state.clearCookiesSafely(
            deleteWebStorage = { throw RuntimeException("WebStorage disabled") },
            clearTempWebView = { throw RuntimeException("WebView disabled") },
            removeAllCookies = { throw RuntimeException("MissingWebViewPackageException") },
            flushCookies = { throw AssertionError("flush should not run when removeAllCookies threw") },
            onComplete = { results.add(it) }
        )

        assertEquals(listOf(false), results)
    }

    @Test
    fun clearCookiesSafelyCompletesTrueOnceEvenWhenStorageOrFlushThrows() {
        val state = YtmAuthChannelState<String>()
        val results = mutableListOf<Boolean>()
        var flushAttempted = false

        state.clearCookiesSafely(
            deleteWebStorage = { throw RuntimeException("storage busy") },
            clearTempWebView = { throw RuntimeException("webview init failed") },
            removeAllCookies = { onRemoved ->
                onRemoved()
                // Guard against buggy OEM double-callback invoking MethodChannel.Result twice.
                onRemoved()
            },
            flushCookies = {
                flushAttempted = true
                throw RuntimeException("flush warning")
            },
            onComplete = { results.add(it) }
        )

        assertTrue(flushAttempted)
        assertEquals(listOf(true), results)
    }
}
