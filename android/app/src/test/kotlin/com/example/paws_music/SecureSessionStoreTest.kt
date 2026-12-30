package com.example.paws_music

import android.content.SharedPreferences
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.security.InvalidAlgorithmParameterException
import java.security.InvalidKeyException
import java.security.KeyStoreException
import java.security.UnrecoverableKeyException
import java.util.Base64
import java.util.concurrent.Callable
import java.util.concurrent.Executors
import javax.crypto.BadPaddingException
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

class SecureSessionStoreTest {

    private class FakeSharedPreferences : SharedPreferences {
        private val backing = LinkedHashMap<String, Any?>()
        var commitShouldSucceed: Boolean = true
        var commitCallCount: Int = 0
            private set
        var applyCallCount: Int = 0
            private set
        var failOnApply: Boolean = true

        fun rawString(key: String): String? = backing[key] as? String

        fun putRawString(key: String, value: String) {
            backing[key] = value
        }

        fun containsRaw(key: String): Boolean = backing.containsKey(key)

        override fun getAll(): MutableMap<String, *> = LinkedHashMap(backing)

        override fun getString(key: String, defValue: String?): String? =
            (backing[key] as? String) ?: defValue

        @Suppress("UNCHECKED_CAST")
        override fun getStringSet(key: String, defValues: MutableSet<String>?): MutableSet<String>? =
            (backing[key] as? MutableSet<String>) ?: defValues

        override fun getInt(key: String, defValue: Int): Int =
            (backing[key] as? Int) ?: defValue

        override fun getLong(key: String, defValue: Long): Long =
            (backing[key] as? Long) ?: defValue

        override fun getFloat(key: String, defValue: Float): Float =
            (backing[key] as? Float) ?: defValue

        override fun getBoolean(key: String, defValue: Boolean): Boolean =
            (backing[key] as? Boolean) ?: defValue

        override fun contains(key: String): Boolean = backing.containsKey(key)

        override fun edit(): SharedPreferences.Editor = FakeEditor()

        override fun registerOnSharedPreferenceChangeListener(
            listener: SharedPreferences.OnSharedPreferenceChangeListener?
        ) = Unit

        override fun unregisterOnSharedPreferenceChangeListener(
            listener: SharedPreferences.OnSharedPreferenceChangeListener?
        ) = Unit

        private inner class FakeEditor : SharedPreferences.Editor {
            private val pending = LinkedHashMap<String, Any?>()
            private val removals = LinkedHashSet<String>()
            private var clearRequested = false

            override fun putString(key: String, value: String?): SharedPreferences.Editor {
                if (value == null) {
                    removals.add(key)
                    pending.remove(key)
                } else {
                    pending[key] = value
                    removals.remove(key)
                }
                return this
            }

            override fun putStringSet(
                key: String,
                values: MutableSet<String>?
            ): SharedPreferences.Editor {
                pending[key] = values
                return this
            }

            override fun putInt(key: String, value: Int): SharedPreferences.Editor {
                pending[key] = value
                return this
            }

            override fun putLong(key: String, value: Long): SharedPreferences.Editor {
                pending[key] = value
                return this
            }

            override fun putFloat(key: String, value: Float): SharedPreferences.Editor {
                pending[key] = value
                return this
            }

            override fun putBoolean(key: String, value: Boolean): SharedPreferences.Editor {
                pending[key] = value
                return this
            }

            override fun remove(key: String): SharedPreferences.Editor {
                removals.add(key)
                pending.remove(key)
                return this
            }

            override fun clear(): SharedPreferences.Editor {
                clearRequested = true
                pending.clear()
                removals.clear()
                return this
            }

            override fun commit(): Boolean {
                commitCallCount++
                if (!commitShouldSucceed) {
                    return false
                }
                if (clearRequested) {
                    backing.clear()
                }
                for (key in removals) {
                    backing.remove(key)
                }
                backing.putAll(pending)
                return true
            }

            override fun apply() {
                applyCallCount++
                if (failOnApply) {
                    throw AssertionError("SecureSessionStore must use synchronous commit(), never apply()")
                }
            }
        }
    }

    private class SimulatedKeyPermanentlyInvalidatedException(
        message: String = "Key permanently invalidated"
    ) : InvalidKeyException(message)

    private fun generateAes256Key(): SecretKey =
        KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()

    private fun createStore(
        prefs: FakeSharedPreferences,
        keyProvider: () -> SecretKey,
        isPermanentInvalidation: (Throwable) -> Boolean = {
            it is SimulatedKeyPermanentlyInvalidatedException
        }
    ): SecureSessionStore = SecureSessionStore(
        prefs = prefs,
        keyProvider = keyProvider,
        base64Encode = { Base64.getEncoder().encodeToString(it) },
        base64Decode = { Base64.getDecoder().decode(it) },
        isKeyPermanentlyInvalidated = isPermanentInvalidation
    )

    @Test
    fun aes256GcmRoundTripEncryptsAndDecryptsUnicodeAndLargeSessionPayloads() {
        val prefs = FakeSharedPreferences()
        val key = generateAes256Key()
        val store = createStore(prefs, { key })
        val payload = """{"cookie":"SAPISID=abc123; __Secure-3PAPISID=xyz","user":"Âm nhạc 🎵","pad":"${"x".repeat(4096)}"}"""

        assertTrue(store.write("ytm_session", payload))

        val storedRaw = prefs.rawString("ytm_session")
        assertNotNull(storedRaw)
        assertFalse(storedRaw!!.contains("SAPISID"))
        assertFalse(storedRaw.contains("Âm nhạc"))

        val parts = storedRaw.split(":")
        assertEquals(2, parts.size)
        val ivBytes = Base64.getDecoder().decode(parts[0])
        val ciphertextBytes = Base64.getDecoder().decode(parts[1])
        assertEquals(12, ivBytes.size)
        // GCM ciphertext length = plaintext UTF-8 bytes + 16-byte authentication tag.
        assertEquals(payload.toByteArray(Charsets.UTF_8).size + 16, ciphertextBytes.size)

        assertEquals(payload, store.read("ytm_session"))
    }

    @Test
    fun writeUsesUniqueRandomIvForIdenticalPlaintext() {
        val prefs = FakeSharedPreferences()
        val key = generateAes256Key()
        val store = createStore(prefs, { key })

        assertTrue(store.write("token", "same-secret-value"))
        val firstRaw = prefs.rawString("token")!!
        val firstIv = firstRaw.substringBefore(":")

        assertTrue(store.write("token", "same-secret-value"))
        val secondRaw = prefs.rawString("token")!!
        val secondIv = secondRaw.substringBefore(":")

        assertNotEquals(firstIv, secondIv)
        assertNotEquals(firstRaw, secondRaw)
        assertEquals("same-secret-value", store.read("token"))
    }

    @Test
    fun writeDeleteAndPurgeUseSynchronousCommitNeverApply() {
        val prefs = FakeSharedPreferences()
        val key = generateAes256Key()
        val store = createStore(prefs, { key })

        assertTrue(store.write("k1", "v1"))
        assertEquals(1, prefs.commitCallCount)
        assertEquals(0, prefs.applyCallCount)

        assertTrue(store.delete("k1"))
        assertEquals(2, prefs.commitCallCount)
        assertEquals(0, prefs.applyCallCount)
        assertNull(store.read("k1"))
        // Missing key read must not perform unnecessary commits.
        assertEquals(2, prefs.commitCallCount)

        prefs.putRawString("corrupt", "no_delimiter")
        assertNull(store.read("corrupt"))
        assertEquals(3, prefs.commitCallCount)
        assertEquals(0, prefs.applyCallCount)
    }

    @Test
    fun writeAndDeleteReturnFalseAndFailClosedWhenCommitFails() {
        val prefs = FakeSharedPreferences()
        val key = generateAes256Key()
        val store = createStore(prefs, { key })

        // First persist a valid entry while commits succeed.
        assertTrue(store.write("ytm_cookie", "valid-cookie"))
        val persistedCiphertext = prefs.rawString("ytm_cookie")!!

        // Simulate disk-full / commit failure on subsequent write and delete.
        prefs.commitShouldSucceed = false
        assertFalse(store.write("ytm_cookie", "uncommitted-overwrite"))
        assertFalse(store.write("new_key", "uncommitted-new"))
        assertFalse(store.delete("ytm_cookie"))

        // Backing store must not contain uncommitted mutations.
        assertEquals(persistedCiphertext, prefs.rawString("ytm_cookie"))
        assertFalse(prefs.containsRaw("new_key"))
        assertEquals(0, prefs.applyCallCount)

        // Original persisted session remains intact once readable again.
        prefs.commitShouldSucceed = true
        assertEquals("valid-cookie", store.read("ytm_cookie"))
    }

    @Test
    fun deleteRemovesEntryAndSubsequentReadReturnsNull() {
        val prefs = FakeSharedPreferences()
        val key = generateAes256Key()
        val store = createStore(prefs, { key })

        assertTrue(store.write("session_a", "alpha"))
        assertTrue(store.write("session_b", "beta"))
        assertTrue(store.delete("session_a"))

        assertNull(store.read("session_a"))
        assertFalse(prefs.containsRaw("session_a"))
        assertEquals("beta", store.read("session_b"))
    }

    @Test
    fun readPurgesMalformedEnvelopeAndCorruptedBase64OrIv() {
        val prefs = FakeSharedPreferences()
        val key = generateAes256Key()
        val store = createStore(prefs, { key })

        val malformedEntries = listOf(
            "empty" to "",
            "missing_colon" to "not_delimited_payload",
            "extra_colons" to "aa:bb:cc",
            "invalid_base64" to "!!!not-base64!!!:also***bad",
            "empty_iv" to ":${Base64.getEncoder().encodeToString(ByteArray(32))}",
            "empty_ciphertext" to "${Base64.getEncoder().encodeToString(ByteArray(12))}:"
        )

        for ((entryKey, rawValue) in malformedEntries) {
            prefs.putRawString(entryKey, rawValue)
            val commitsBefore = prefs.commitCallCount

            assertNull("Expected null for malformed entry $entryKey", store.read(entryKey))
            assertFalse("Expected $entryKey to be purged", prefs.containsRaw(entryKey))
            assertEquals(commitsBefore + 1, prefs.commitCallCount)
        }

        // Explicit InvalidAlgorithmParameterException (e.g. OEM rejecting malformed GCM IV) also purges.
        assertTrue(store.write("bad_gcm_param", "secret"))
        val badParamStore = createStore(
            prefs = prefs,
            keyProvider = { throw InvalidAlgorithmParameterException("Unsupported GCM IV length") }
        )
        assertNull(badParamStore.read("bad_gcm_param"))
        assertFalse(prefs.containsRaw("bad_gcm_param"))
    }

    @Test
    fun handleMethodCallFailsClosedWithCommitErrorAndValidatesArgs() {
        val prefs = FakeSharedPreferences()
        val key = generateAes256Key()
        val store = createStore(prefs, { key })

        var lastSuccess: Any? = null
        var lastErrorCode: String? = null
        var notImplementedCount = 0

        fun dispatch(method: String, k: String?, v: String? = null) {
            lastSuccess = null
            lastErrorCode = null
            store.handleMethodCall(
                method = method,
                key = k,
                value = v,
                onSuccess = { lastSuccess = it },
                onError = { code, _, _ -> lastErrorCode = code },
                onNotImplemented = { notImplementedCount++ }
            )
        }

        // Happy path write -> read -> delete.
        dispatch("write", "ytm", "cookie-123")
        assertEquals(true, lastSuccess)
        assertNull(lastErrorCode)

        dispatch("read", "ytm")
        assertEquals("cookie-123", lastSuccess)
        assertNull(lastErrorCode)

        // Commit failure on write & delete MUST surface SECURE_STORAGE_COMMIT_FAILED.
        prefs.commitShouldSucceed = false
        dispatch("write", "ytm", "uncommitted")
        assertNull(lastSuccess)
        assertEquals("SECURE_STORAGE_COMMIT_FAILED", lastErrorCode)

        dispatch("delete", "ytm")
        assertNull(lastSuccess)
        assertEquals("SECURE_STORAGE_COMMIT_FAILED", lastErrorCode)

        // Commit restored -> delete succeeds.
        prefs.commitShouldSucceed = true
        dispatch("delete", "ytm")
        assertEquals(true, lastSuccess)
        assertNull(lastErrorCode)

        // Invalid arguments & unknown method.
        dispatch("read", "   ")
        assertEquals("INVALID_KEY", lastErrorCode)
        dispatch("write", "ytm", null)
        assertEquals("INVALID_ARGS", lastErrorCode)
        dispatch("delete", "")
        assertEquals("INVALID_KEY", lastErrorCode)
        dispatch("unknownMethod", "ytm")
        assertEquals(1, notImplementedCount)
    }

    @Test
    fun readPurgesTamperedCiphertextAndTamperedGcmAuthTag() {
        val prefs = FakeSharedPreferences()
        val key = generateAes256Key()
        val store = createStore(prefs, { key })

        // Tamper ciphertext byte (first byte) -> AEADBadTagException -> purged.
        assertTrue(store.write("tamper_body", "secret-session-cookie"))
        val bodyParts = prefs.rawString("tamper_body")!!.split(":")
        val bodyBytes = Base64.getDecoder().decode(bodyParts[1])
        bodyBytes[0] = (bodyBytes[0].toInt() xor 0xFF).toByte()
        prefs.putRawString(
            "tamper_body",
            "${bodyParts[0]}:${Base64.getEncoder().encodeToString(bodyBytes)}"
        )

        assertNull(store.read("tamper_body"))
        assertFalse(prefs.containsRaw("tamper_body"))

        // Tamper GCM authentication tag byte (last byte) -> AEADBadTagException -> purged.
        assertTrue(store.write("tamper_tag", "secret-session-cookie"))
        val tagParts = prefs.rawString("tamper_tag")!!.split(":")
        val tagBytes = Base64.getDecoder().decode(tagParts[1])
        tagBytes[tagBytes.lastIndex] = (tagBytes[tagBytes.lastIndex].toInt() xor 0x01).toByte()
        prefs.putRawString(
            "tamper_tag",
            "${tagParts[0]}:${Base64.getEncoder().encodeToString(tagBytes)}"
        )

        assertNull(store.read("tamper_tag"))
        assertFalse(prefs.containsRaw("tamper_tag"))
    }

    @Test
    fun readPurgesEntryEncryptedWithDifferentAesKey() {
        val prefs = FakeSharedPreferences()
        val originalKey = generateAes256Key()
        val rotatedKey = generateAes256Key()

        val writerStore = createStore(prefs, { originalKey })
        assertTrue(writerStore.write("ytm_session", "cookie-for-key-A"))

        val readerStore = createStore(prefs, { rotatedKey })
        assertNull(readerStore.read("ytm_session"))
        assertFalse(prefs.containsRaw("ytm_session"))
    }

    @Test
    fun readPurgesEntryOnBadPaddingAndKeyPermanentlyInvalidatedExceptions() {
        val prefs = FakeSharedPreferences()
        val key = generateAes256Key()
        val writerStore = createStore(prefs, { key })

        // 1. BadPaddingException -> purged.
        assertTrue(writerStore.write("k_pad", "secret"))
        val badPaddingStore = createStore(prefs, { throw BadPaddingException("corrupted padding") })
        assertNull(badPaddingStore.read("k_pad"))
        assertFalse(prefs.containsRaw("k_pad"))

        // 2. KeyPermanentlyInvalidatedException -> purged.
        assertTrue(writerStore.write("k_inv", "secret"))
        val invalidatedStore = createStore(
            prefs,
            { throw SimulatedKeyPermanentlyInvalidatedException("Biometrics enrolled") }
        )
        assertNull(invalidatedStore.read("k_inv"))
        assertFalse(prefs.containsRaw("k_inv"))
    }

    @Test
    fun v203TransientKeystoreGuardPreservesStoredCredentialsAndRecoversAfterward() {
        val prefs = FakeSharedPreferences()
        val key = generateAes256Key()
        var injectedFailure: Throwable? = null
        val store = createStore(
            prefs = prefs,
            keyProvider = {
                injectedFailure?.let { throw it }
                key
            }
        )

        val expectedSession = "SAPISID=keep-me-signed-in; __Secure-3PAPISID=v203"
        assertTrue(store.write("ytm_session", expectedSession))
        val originalCiphertext = prefs.rawString("ytm_session")!!
        val commitsAfterWrite = prefs.commitCallCount

        val transientErrors = listOf<Exception>(
            IOException("Keystore binder temporarily unavailable during Doze"),
            KeyStoreException("AndroidKeyStore daemon busy"),
            UnrecoverableKeyException("Transient keystore lock"),
            RuntimeException("Transient TEE timeout"),
            SecurityException("Locked screen background wake"),
            // Non-permanent InvalidKeyException (e.g. UserNotAuthenticatedException while locked)
            // MUST NOT wipe the session; only KeyPermanentlyInvalidatedException purges.
            InvalidKeyException("User not authenticated while screen locked")
        )

        for (transientError in transientErrors) {
            injectedFailure = transientError
            assertNull(
                "Expected null during transient ${transientError.javaClass.simpleName}",
                store.read("ytm_session")
            )
            assertTrue(
                "Stored session must survive ${transientError.javaClass.simpleName}",
                prefs.containsRaw("ytm_session")
            )
            assertEquals(originalCiphertext, prefs.rawString("ytm_session"))
            assertEquals(commitsAfterWrite, prefs.commitCallCount)
        }

        // Once the transient keystore error clears, the untouched session decrypts cleanly.
        injectedFailure = null
        assertEquals(expectedSession, store.read("ytm_session"))
    }

    @Test
    fun readPreservesEntryWhenPermanentInvalidationPredicateIsFalse() {
        val prefs = FakeSharedPreferences()
        val key = generateAes256Key()
        val writerStore = createStore(prefs, { key })
        assertTrue(writerStore.write("k_api_guard", "stay-intact"))

        val preApi23Store = createStore(
            prefs = prefs,
            keyProvider = { throw SimulatedKeyPermanentlyInvalidatedException() },
            isPermanentInvalidation = { false }
        )
        assertNull(preApi23Store.read("k_api_guard"))
        assertTrue(prefs.containsRaw("k_api_guard"))
    }

    private class FakeKeystoreBackend : KeystoreBackend {
        private val keys = LinkedHashMap<String, SecretKey>()
        var containsAliasFailure: Throwable? = null
        var getKeyFailure: Throwable? = null
        var returnNullKey: Boolean = false
        var deleteCallCount: Int = 0
            private set
        var generateCallCount: Int = 0
            private set

        override fun containsAlias(alias: String): Boolean {
            containsAliasFailure?.let { throw it }
            return keys.containsKey(alias)
        }

        override fun getKey(alias: String): SecretKey? {
            getKeyFailure?.let { throw it }
            if (returnNullKey) return null
            return keys[alias]
        }

        override fun deleteEntry(alias: String) {
            deleteCallCount++
            keys.remove(alias)
        }

        override fun generateKey(alias: String): SecretKey {
            generateCallCount++
            val created = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
            keys[alias] = created
            return created
        }

        fun currentKey(alias: String): SecretKey? = keys[alias]
    }

    private fun createBackendStore(
        prefs: FakeSharedPreferences,
        backend: KeystoreBackend,
        isPermanentInvalidation: (Throwable) -> Boolean = {
            it is SimulatedKeyPermanentlyInvalidatedException
        }
    ): SecureSessionStore = SecureSessionStore(
        prefs = prefs,
        keystoreBackend = backend,
        base64Encode = { Base64.getEncoder().encodeToString(it) },
        base64Decode = { Base64.getDecoder().decode(it) },
        isKeyPermanentlyInvalidated = isPermanentInvalidation
    )

    @Test
    fun keystoreSeamTransientGetKeyFailureDuringReadNeverDeletesAliasOrWipesSession() {
        val prefs = FakeSharedPreferences()
        val backend = FakeKeystoreBackend()
        val store = createBackendStore(prefs, backend)

        val expectedSession = "SAPISID=b1_regression_token; __Secure-3PAPISID=b1_stay_signed_in"
        assertTrue(store.write("ytm_session", expectedSession))
        assertEquals(1, backend.generateCallCount)
        assertEquals(0, backend.deleteCallCount)
        val originalKey = backend.currentKey(SecureSessionStore.KEY_ALIAS)!!
        val originalCiphertext = prefs.rawString("ytm_session")!!

        val transientErrors = listOf<Throwable>(
            KeyStoreException("AndroidKeyStore daemon temporarily unavailable"),
            UnrecoverableKeyException("Transient keystore lock during Doze"),
            IOException("Keystore binder disconnected"),
            SecurityException("Locked screen background wake"),
            RuntimeException("Transient TEE timeout"),
            InvalidKeyException("UserNotAuthenticatedException while device locked")
        )

        // Transient getKey() failures MUST NEVER delete KEY_ALIAS, regenerate key, or wipe ciphertext.
        for (error in transientErrors) {
            backend.getKeyFailure = error
            assertNull(
                "Expected null during transient getKey ${error.javaClass.simpleName}",
                store.read("ytm_session")
            )
            assertEquals(0, backend.deleteCallCount)
            assertEquals(1, backend.generateCallCount)
            assertEquals(originalKey, backend.currentKey(SecureSessionStore.KEY_ALIAS))
            assertTrue(prefs.containsRaw("ytm_session"))
            assertEquals(originalCiphertext, prefs.rawString("ytm_session"))
        }
        backend.getKeyFailure = null

        // Transient containsAlias() failure also preserves KEY_ALIAS and stored ciphertext.
        backend.containsAliasFailure = KeyStoreException("Keystore service restarting")
        assertNull(store.read("ytm_session"))
        assertEquals(0, backend.deleteCallCount)
        assertEquals(1, backend.generateCallCount)
        assertTrue(prefs.containsRaw("ytm_session"))
        backend.containsAliasFailure = null

        // Once the transient Keystore error clears, the original session decrypts cleanly!
        assertEquals(expectedSession, store.read("ytm_session"))
        assertEquals(0, backend.deleteCallCount)
        assertEquals(1, backend.generateCallCount)
    }

    @Test
    fun keystoreSeamTransientGetKeyFailureDuringWriteNeverDeletesExistingAlias() {
        val prefs = FakeSharedPreferences()
        val backend = FakeKeystoreBackend()
        val store = createBackendStore(prefs, backend)

        assertTrue(store.write("ytm_session", "original-session"))
        val originalKey = backend.currentKey(SecureSessionStore.KEY_ALIAS)!!
        val originalCiphertext = prefs.rawString("ytm_session")!!

        backend.getKeyFailure = UnrecoverableKeyException("Transient TEE busy")
        var caughtError: Throwable? = null
        try {
            store.write("ytm_session", "new-session")
        } catch (e: Exception) {
            caughtError = e
        }

        assertTrue(caughtError is UnrecoverableKeyException)
        assertEquals(0, backend.deleteCallCount)
        assertEquals(1, backend.generateCallCount)
        assertEquals(originalKey, backend.currentKey(SecureSessionStore.KEY_ALIAS))
        assertEquals(originalCiphertext, prefs.rawString("ytm_session"))

        // Recovery after transient write error leaves existing encrypted session intact.
        backend.getKeyFailure = null
        assertEquals("original-session", store.read("ytm_session"))
    }

    @Test
    fun keystoreSeamReadWithMissingAliasDoesNotGenerateOrDeleteKey() {
        val prefs = FakeSharedPreferences()
        val backend = FakeKeystoreBackend()
        val store = createBackendStore(prefs, backend)

        // Pre-populate a syntactically valid IV:ciphertext without creating KEY_ALIAS.
        val fakeIv = Base64.getEncoder().encodeToString(ByteArray(12) { 1 })
        val fakeCt = Base64.getEncoder().encodeToString(ByteArray(32) { 2 })
        prefs.putRawString("ytm_session", "$fakeIv:$fakeCt")

        assertNull(store.read("ytm_session"))
        assertEquals(0, backend.generateCallCount)
        assertEquals(0, backend.deleteCallCount)
        assertNull(backend.currentKey(SecureSessionStore.KEY_ALIAS))
        assertTrue(prefs.containsRaw("ytm_session"))
    }

    @Test
    fun keystoreSeamNullKeyForExistingAliasDoesNotDeleteAliasOnReadOrWrite() {
        val prefs = FakeSharedPreferences()
        val backend = FakeKeystoreBackend()
        val store = createBackendStore(prefs, backend)

        assertTrue(store.write("ytm_session", "session-before-null"))
        val originalCiphertext = prefs.rawString("ytm_session")!!
        backend.returnNullKey = true

        assertNull(store.read("ytm_session"))
        assertEquals(0, backend.deleteCallCount)
        assertEquals(1, backend.generateCallCount)
        assertEquals(originalCiphertext, prefs.rawString("ytm_session"))

        var writeException: Throwable? = null
        try {
            store.write("ytm_session", "overwrite")
        } catch (e: Exception) {
            writeException = e
        }
        assertTrue(writeException is IllegalStateException)
        assertEquals(0, backend.deleteCallCount)
        assertEquals(1, backend.generateCallCount)

        backend.returnNullKey = false
        assertEquals("session-before-null", store.read("ytm_session"))
    }

    @Test
    fun keystoreSeamPermanentKeyInvalidationPurgesOnReadAndRotatesKeyOnWrite() {
        val prefs = FakeSharedPreferences()
        val backend = FakeKeystoreBackend()
        val store = createBackendStore(prefs, backend)

        assertTrue(store.write("ytm_session", "before-biometric-reset"))
        val oldKey = backend.currentKey(SecureSessionStore.KEY_ALIAS)!!

        // 1. Permanent invalidation during read() purges undecryptable ciphertext
        //    without deleting or regenerating KEY_ALIAS inside read().
        backend.getKeyFailure = SimulatedKeyPermanentlyInvalidatedException("Biometrics changed")
        assertNull(store.read("ytm_session"))
        assertFalse(prefs.containsRaw("ytm_session"))
        assertEquals(0, backend.deleteCallCount)
        assertEquals(1, backend.generateCallCount)

        // 2. Subsequent write() detects permanent invalidation, deletes invalidated alias once,
        //    generates a fresh key, and persists the new session cleanly.
        assertTrue(store.write("ytm_session", "after-relogin"))
        assertEquals(1, backend.deleteCallCount)
        assertEquals(2, backend.generateCallCount)
        val newKey = backend.currentKey(SecureSessionStore.KEY_ALIAS)!!
        assertNotEquals(oldKey, newKey)

        backend.getKeyFailure = null
        assertEquals("after-relogin", store.read("ytm_session"))
    }

    @Test
    fun concurrentReadsAndWritesRemainConsistentUnderLock() {
        val prefs = FakeSharedPreferences()
        val key = generateAes256Key()
        val store = createStore(prefs, { key })
        assertTrue(store.write("shared_session", "initial-value"))

        val pool = Executors.newFixedThreadPool(4)
        try {
            val tasks = (1..24).map { idx ->
                Callable {
                    if (idx % 2 == 0) {
                        assertTrue(store.write("shared_session", "value-$idx"))
                    }
                    val value = store.read("shared_session")
                    assertNotNull(value)
                    assertTrue(value == "initial-value" || value!!.startsWith("value-"))
                }
            }
            val futures = pool.invokeAll(tasks)
            for (f in futures) {
                f.get()
            }
        } finally {
            pool.shutdownNow()
        }
    }
}
