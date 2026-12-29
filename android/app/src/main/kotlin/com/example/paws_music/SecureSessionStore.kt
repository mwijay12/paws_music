package com.example.paws_music

import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.InvalidAlgorithmParameterException
import java.security.KeyStore
import javax.crypto.AEADBadTagException
import javax.crypto.BadPaddingException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class SecureSessionStore internal constructor(
    private val prefs: SharedPreferences,
    private val keyProvider: () -> SecretKey,
    private val base64Encode: (ByteArray) -> String = {
        Base64.encodeToString(it, Base64.NO_WRAP)
    },
    private val base64Decode: (String) -> ByteArray = {
        Base64.decode(it, Base64.NO_WRAP)
    },
    private val isKeyPermanentlyInvalidated: (Throwable) -> Boolean = { e ->
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            e is KeyPermanentlyInvalidatedException
    }
) {
    constructor(context: Context) : this(
        prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE),
        keyProvider = { getOrCreateSecretKey() }
    )

    companion object {
        const val CHANNEL_NAME = "com.example.paws_music/secure_storage"
        private const val PREFS_NAME = "paws_secure_session"
        private const val KEY_ALIAS = "paws_music_ytm_session_key"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_TAG_LENGTH_BITS = 128
        private const val KEY_SIZE_BITS = 256

        private fun getOrCreateSecretKey(): SecretKey {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                throw UnsupportedOperationException(
                    "AndroidKeyStore AES-GCM requires Android 6.0 (API 23) or higher"
                )
            }

            val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
            if (keyStore.containsAlias(KEY_ALIAS)) {
                val existing = try {
                    keyStore.getKey(KEY_ALIAS, null) as? SecretKey
                } catch (_: Exception) {
                    null
                }
                if (existing != null) {
                    return existing
                }
                try {
                    keyStore.deleteEntry(KEY_ALIAS)
                } catch (_: Exception) {
                }
            }

            val keyGenerator = KeyGenerator.getInstance(
                KeyProperties.KEY_ALGORITHM_AES,
                ANDROID_KEYSTORE
            )
            val spec = KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(KEY_SIZE_BITS)
                .setRandomizedEncryptionRequired(true)
                .build()

            keyGenerator.init(spec)
            return keyGenerator.generateKey()
        }
    }

    private val lock = Any()

    fun register(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
            .setMethodCallHandler { call, result ->
                handleMethodCall(
                    method = call.method,
                    key = call.argument<String>("key"),
                    value = call.argument<String>("value"),
                    onSuccess = { result.success(it) },
                    onError = { code, message, details -> result.error(code, message, details) },
                    onNotImplemented = { result.notImplemented() }
                )
            }
    }

    internal fun handleMethodCall(
        method: String,
        key: String?,
        value: String?,
        onSuccess: (Any?) -> Unit,
        onError: (String, String?, Any?) -> Unit,
        onNotImplemented: () -> Unit
    ) {
        when (method) {
            "read" -> {
                if (key.isNullOrBlank()) {
                    onError("INVALID_KEY", "Storage key must not be empty", null)
                    return
                }
                try {
                    onSuccess(read(key))
                } catch (e: Exception) {
                    onError("SECURE_STORAGE_READ_ERROR", e.message, null)
                }
            }

            "write" -> {
                if (key.isNullOrBlank() || value == null) {
                    onError("INVALID_ARGS", "Storage key and value are required", null)
                    return
                }
                try {
                    if (write(key, value)) {
                        onSuccess(true)
                    } else {
                        onError(
                            "SECURE_STORAGE_COMMIT_FAILED",
                            "Failed to synchronously persist encrypted session value",
                            null
                        )
                    }
                } catch (e: Exception) {
                    onError("SECURE_STORAGE_WRITE_ERROR", e.message, null)
                }
            }

            "delete" -> {
                if (key.isNullOrBlank()) {
                    onError("INVALID_KEY", "Storage key must not be empty", null)
                    return
                }
                try {
                    if (delete(key)) {
                        onSuccess(true)
                    } else {
                        onError(
                            "SECURE_STORAGE_COMMIT_FAILED",
                            "Failed to synchronously delete encrypted session value",
                            null
                        )
                    }
                } catch (e: Exception) {
                    onError("SECURE_STORAGE_DELETE_ERROR", e.message, null)
                }
            }

            else -> onNotImplemented()
        }
    }

    fun read(key: String): String? = synchronized(lock) {
        val stored = prefs.getString(key, null) ?: return null
        val parts = stored.split(":")
        if (parts.size != 2) {
            prefs.edit().remove(key).commit()
            return null
        }

        return try {
            val iv = base64Decode(parts[0])
            val ciphertext = base64Decode(parts[1])
            if (iv.isEmpty() || ciphertext.isEmpty()) {
                prefs.edit().remove(key).commit()
                return null
            }
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(
                Cipher.DECRYPT_MODE,
                keyProvider(),
                GCMParameterSpec(GCM_TAG_LENGTH_BITS, iv)
            )
            val plaintext = cipher.doFinal(ciphertext)
            String(plaintext, Charsets.UTF_8)
        } catch (_: AEADBadTagException) {
            // Ciphertext corrupted or encrypted with a different key.
            prefs.edit().remove(key).commit()
            null
        } catch (_: BadPaddingException) {
            prefs.edit().remove(key).commit()
            null
        } catch (_: IllegalArgumentException) {
            prefs.edit().remove(key).commit()
            null
        } catch (_: InvalidAlgorithmParameterException) {
            // Corrupted or unsupported IV/GCM parameters cannot ever decrypt.
            prefs.edit().remove(key).commit()
            null
        } catch (e: Exception) {
            if (isKeyPermanentlyInvalidated(e)) {
                prefs.edit().remove(key).commit()
            }
            // Do NOT delete stored session on transient Keystore errors
            // (e.g. during Doze / locked-screen background wake).
            null
        }
    }

    fun write(key: String, value: String) = synchronized(lock) {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, keyProvider())
        val iv = cipher.iv
        val ciphertext = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        val encoded = "${base64Encode(iv)}:${base64Encode(ciphertext)}"
        prefs.edit().putString(key, encoded).commit()
    }

    fun delete(key: String) = synchronized(lock) {
        prefs.edit().remove(key).commit()
    }
}
