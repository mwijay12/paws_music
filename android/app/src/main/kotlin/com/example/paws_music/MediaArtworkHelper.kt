package com.example.paws_music

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.net.URI
import java.security.MessageDigest
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Safely checks whether Android MediaStore `content://` artwork URIs can be opened
 * on a dedicated background thread so the notification pipeline never blocks the UI thread
 * or passes unreadable `content://` URIs that have no embedded album art.
 */
class MediaArtworkHelper(
    private val context: Context,
    private val executor: ExecutorService = Executors.newSingleThreadExecutor(),
    private val mainHandler: Handler = Handler(Looper.getMainLooper())
) {
    companion object {
        const val CHANNEL_NAME = "com.example.paws_music/media_artwork"
        const val FILE_PROVIDER_AUTHORITY_SUFFIX = ".app_updater.fileprovider"
        const val NOTIFICATION_ARTWORK_DIR_NAME = "notification_artwork"
        const val NETWORK_ARTWORK_CACHE_DIR_NAME = "artwork_cache"
        const val CUSTOM_ARTWORK_DIR_NAME = "custom_artwork"
        const val DEFAULT_MAX_NOTIFICATION_ART_PX = 512
        const val MAX_NOTIFICATION_CACHE_FILES = 48
        const val MAX_NOTIFICATION_CACHE_BYTES = 8L * 1024L * 1024L

        val SYSTEM_UI_MEDIA_PACKAGES: List<String> = listOf(
            "com.android.systemui",
            "com.google.android.projection.gearhead",
            "com.google.android.gms",
        )

        /**
         * Returns the FileProvider authority for [packageName].
         */
        @JvmStatic
        fun fileProviderAuthority(packageName: String): String =
            "${packageName.trim()}$FILE_PROVIDER_AUTHORITY_SUFFIX"

        /**
         * Least-privilege artwork subdirectories allowed to be exposed via FileProvider.
         * Never exposes root `files/`, root `cache/`, `updates/`, or `app_flutter/paws_music.sqlite`.
         */
        @JvmStatic
        fun allowedArtworkDirectories(cacheDir: File, filesDir: File): List<File> = listOf(
            File(cacheDir, NOTIFICATION_ARTWORK_DIR_NAME),
            File(cacheDir, NETWORK_ARTWORK_CACHE_DIR_NAME),
            File(filesDir, NOTIFICATION_ARTWORK_DIR_NAME),
            File(filesDir, CUSTOM_ARTWORK_DIR_NAME),
        )

        /**
         * Validates that [rawPath] resolves to an existing, non-empty regular file strictly
         * contained inside one of [allowedDirs] after canonicalization (defense-in-depth
         * against `..` traversal, prefix confusion, and symlink escapes). Fails closed with `null`.
         */
        @JvmStatic
        fun resolveAllowedArtworkFile(rawPath: String?, allowedDirs: List<File>): File? {
            if (rawPath.isNullOrBlank() || allowedDirs.isEmpty()) return null
            val trimmed = rawPath.trim()
            if (trimmed.contains('\u0000')) return null

            val candidate = if (trimmed.startsWith("file:", ignoreCase = true)) {
                try {
                    val parsed = URI(trimmed)
                    if (!parsed.scheme.equals("file", ignoreCase = true)) return null
                    File(parsed)
                } catch (_: Exception) {
                    return null
                }
            } else if (trimmed.contains("://")) {
                return null
            } else {
                File(trimmed)
            }

            val canonicalFile = try {
                candidate.canonicalFile
            } catch (_: Exception) {
                return null
            }

            if (!canonicalFile.exists() || !canonicalFile.isFile || canonicalFile.length() <= 0L) {
                return null
            }

            val fileCanonicalPath = canonicalFile.path
            val isContained = allowedDirs.any { dir ->
                val dirCanonicalPath = try {
                    dir.canonicalFile.path
                } catch (_: Exception) {
                    return@any false
                }
                val requiredPrefix = if (dirCanonicalPath.endsWith(File.separator)) {
                    dirCanonicalPath
                } else {
                    dirCanonicalPath + File.separator
                }
                fileCanonicalPath.startsWith(requiredPrefix)
            }

            return if (isContained) canonicalFile else null
        }

        /**
         * Grants read-only URI permission for [contentUri] to each media UI consumer package in
         * [packages], isolating failures on optional/uninstalled packages so `com.android.systemui`
         * is always granted.
         */
        @JvmStatic
        fun grantReadPermissionToMediaPackages(
            contentUri: String?,
            packages: List<String> = SYSTEM_UI_MEDIA_PACKAGES,
            granter: (packageName: String, uri: String) -> Unit,
        ): List<String> {
            if (!isContentUri(contentUri)) return emptyList()
            val normalized = contentUri!!.trim()
            val granted = mutableListOf<String>()
            for (pkg in packages) {
                val targetPkg = pkg.trim()
                if (targetPkg.isEmpty()) continue
                try {
                    granter(targetPkg, normalized)
                    granted.add(targetPkg)
                } catch (_: Exception) {
                    // Optional packages (e.g. Android Auto) may not be installed on all devices.
                }
            }
            return granted
        }

        /**
         * Validates [rawPath] containment inside [allowedDirs], builds a FileProvider `content://`
         * URI bound to [packageName]'s authority, and grants read permission to system media UI
         * packages. Fails closed (`null`) if containment fails or [uriBuilder] does not return a
         * `content://` URI for the expected authority.
         */
        @JvmStatic
        fun shareArtworkFileAsContentUri(
            rawPath: String?,
            allowedDirs: List<File>,
            packageName: String,
            uriBuilder: (authority: String, canonicalFile: File) -> String?,
            packages: List<String> = SYSTEM_UI_MEDIA_PACKAGES,
            granter: (packageName: String, uri: String) -> Unit,
        ): String? {
            val trimmedPkg = packageName.trim()
            if (trimmedPkg.isEmpty()) return null
            val canonicalFile = resolveAllowedArtworkFile(rawPath, allowedDirs) ?: return null
            val authority = fileProviderAuthority(trimmedPkg)
            val contentUri = try {
                uriBuilder(authority, canonicalFile)?.trim()
            } catch (_: Exception) {
                null
            }
            val expectedPrefix = "content://$authority/"
            if (contentUri.isNullOrBlank() ||
                !contentUri.startsWith(expectedPrefix, ignoreCase = true)
            ) {
                return null
            }
            grantReadPermissionToMediaPackages(contentUri, packages, granter)
            return contentUri
        }

        /**
         * Returns true when [raw] uses the Android `content` URI scheme.
         */
        @JvmStatic
        fun isContentUri(raw: String?): Boolean {
            if (raw.isNullOrBlank()) return false
            return raw.trim().startsWith("content://", ignoreCase = true)
        }

        /**
         * Evaluates readability of a `content://` URI via an injectable [opener] callback,
         * catching any exception safely and returning false for null/blank or non-content URIs.
         */
        @JvmStatic
        fun canOpenContentUri(raw: String?, opener: (String) -> Boolean): Boolean {
            if (!isContentUri(raw)) return false
            val normalized = raw!!.trim()
            return try {
                opener(normalized)
            } catch (_: Exception) {
                false
            }
        }

        /**
         * Computes a power-of-2 `BitmapFactory.Options.inSampleSize` value so decoded dimensions
         * stay compact without sacrificing crispness up to [maxDim].
         */
        @JvmStatic
        fun computeSampleSize(width: Int, height: Int, maxDim: Int): Int {
            if (width <= 0 || height <= 0 || maxDim <= 0) return 1
            var inSampleSize = 1
            val longest = max(width, height)
            if (longest > maxDim) {
                val half = longest / 2
                while (half / inSampleSize >= maxDim) {
                    inSampleSize *= 2
                }
            }
            return max(1, inSampleSize)
        }

        /**
         * Computes proportional target dimensions bounded by [maxDim] on the longest edge.
         */
        @JvmStatic
        fun computeTargetDimensions(width: Int, height: Int, maxDim: Int): Pair<Int, Int> {
            if (width <= 0 || height <= 0 || maxDim <= 0) return Pair(width, height)
            val longest = max(width, height)
            if (longest <= maxDim) return Pair(width, height)
            val scale = maxDim.toDouble() / longest.toDouble()
            val outW = max(1, (width * scale).roundToInt())
            val outH = max(1, (height * scale).roundToInt())
            return Pair(outW, outH)
        }

        /**
         * Deterministic SHA-256 cache file name for a normalized artwork URI and target dimension.
         */
        @JvmStatic
        fun cacheFileNameFor(uri: String, maxDim: Int): String {
            val md = MessageDigest.getInstance("SHA-256")
            val digest = md.digest("${uri.trim()}|$maxDim".toByteArray(Charsets.UTF_8))
            val hex = digest.joinToString("") { "%02x".format(it) }
            return "$hex.jpg"
        }

        /**
         * Cleans leftover `.tmp` files and evicts oldest cached artwork files until [cacheDir]
         * satisfies both [maxFiles] and [maxBytes].
         */
        @JvmStatic
        fun pruneCacheDirectory(
            cacheDir: File,
            maxFiles: Int = MAX_NOTIFICATION_CACHE_FILES,
            maxBytes: Long = MAX_NOTIFICATION_CACHE_BYTES,
        ) {
            val entries = cacheDir.listFiles()?.toList().orEmpty()
            val kept = mutableListOf<File>()
            for (file in entries) {
                if (!file.isFile) continue
                if (file.name.endsWith(".tmp") || file.length() <= 0L) {
                    file.delete()
                } else {
                    kept.add(file)
                }
            }
            if (kept.isEmpty()) return

            var totalBytes = kept.sumOf { it.length() }
            if (kept.size <= maxFiles && totalBytes <= maxBytes) return

            kept.sortBy { it.lastModified() }
            var remainingCount = kept.size
            for (oldest in kept) {
                if (remainingCount <= maxFiles && totalBytes <= maxBytes) break
                val size = oldest.length()
                if (oldest.delete()) {
                    remainingCount--
                    totalBytes -= size
                }
            }
        }
    }

    private var channel: MethodChannel? = null
    private val artworkCacheLock = Any()

    fun register(flutterEngine: FlutterEngine) {
        register(flutterEngine.dartExecutor.binaryMessenger)
    }

    fun register(binaryMessenger: BinaryMessenger) {
        channel?.setMethodCallHandler(null)
        channel = MethodChannel(binaryMessenger, CHANNEL_NAME).also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "canOpenContentUri" -> {
                        val rawUri = call.argument<String>("uri")
                        if (!isContentUri(rawUri)) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        submitOrFallback(fallback = { result.success(false) }) {
                            val readable = canOpenContentUri(rawUri) { uriString ->
                                val parsed = Uri.parse(uriString)
                                context.contentResolver
                                    .openAssetFileDescriptor(parsed, "r")
                                    ?.use { true } ?: false
                            }
                            mainHandler.post {
                                result.success(readable)
                            }
                        }
                    }

                    "extractContentArtwork" -> {
                        val rawUri = call.argument<String>("uri")
                        if (!isContentUri(rawUri)) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        val normalized = rawUri!!.trim()
                        submitOrFallback(fallback = { result.success(null) }) {
                            val bytes = readContentArtworkBytes(normalized)
                            mainHandler.post {
                                result.success(bytes)
                            }
                        }
                    }

                    "extractNotificationArtworkFile" -> {
                        val rawUri = call.argument<String>("uri")
                        if (!isContentUri(rawUri)) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        val requestedMax = call.argument<Int>("maxSizePx") ?: DEFAULT_MAX_NOTIFICATION_ART_PX
                        val clampedMax = requestedMax.coerceIn(64, 1024)
                        val normalized = rawUri!!.trim()
                        submitOrFallback(fallback = { result.success(null) }) {
                            val shareableUri = extractAndCacheNotificationArtworkFile(normalized, clampedMax)
                            mainHandler.post {
                                result.success(shareableUri)
                            }
                        }
                    }

                    "shareNotificationArtworkFile" -> {
                        val filePath = call.argument<String>("filePath")
                        if (filePath.isNullOrBlank()) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        submitOrFallback(fallback = { result.success(null) }) {
                            val shareableUri = shareFileWithSystemUi(filePath)
                            mainHandler.post {
                                result.success(shareableUri)
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }
        }
    }

    private inline fun submitOrFallback(
        crossinline fallback: () -> Unit,
        crossinline task: () -> Unit
    ) {
        if (executor.isShutdown) {
            fallback()
            return
        }
        try {
            executor.execute { task() }
        } catch (_: RejectedExecutionException) {
            fallback()
        }
    }

    private fun shareFileWithSystemUi(rawPath: String): String? {
        val allowedDirs = allowedArtworkDirectories(
            cacheDir = context.cacheDir,
            filesDir = context.filesDir,
        )
        return shareArtworkFileAsContentUri(
            rawPath = rawPath,
            allowedDirs = allowedDirs,
            packageName = context.packageName,
            uriBuilder = { authority, canonicalFile ->
                FileProvider.getUriForFile(context, authority, canonicalFile).toString()
            },
            granter = { pkg, uriString ->
                context.grantUriPermission(
                    pkg,
                    Uri.parse(uriString),
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
            },
        )
    }

    private fun extractAndCacheNotificationArtworkFile(
        uriString: String,
        maxSizePx: Int,
    ): String? {
        val cacheDir = File(context.cacheDir, NOTIFICATION_ARTWORK_DIR_NAME)
        val fileName = cacheFileNameFor(uriString, maxSizePx)
        val target = File(cacheDir, fileName)

        val cachedPath = synchronized(artworkCacheLock) {
            if (target.exists() && target.isFile && target.length() > 0L) {
                target.setLastModified(System.currentTimeMillis())
                target.absolutePath
            } else {
                null
            }
        }
        if (cachedPath != null) {
            return shareFileWithSystemUi(cachedPath)
        }

        val rawBytes = readContentArtworkBytes(uriString) ?: return null
        var decoded: Bitmap? = null
        var scaled: Bitmap? = null
        try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

            val sampleOpts = BitmapFactory.Options().apply {
                inSampleSize = computeSampleSize(bounds.outWidth, bounds.outHeight, maxSizePx)
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            decoded = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, sampleOpts)
                ?: return null

            val (targetW, targetH) = computeTargetDimensions(
                decoded.width,
                decoded.height,
                maxSizePx,
            )
            val outputBitmap = if (targetW != decoded.width || targetH != decoded.height) {
                val resized = Bitmap.createScaledBitmap(decoded, targetW, targetH, true)
                scaled = resized
                resized
            } else {
                decoded
            }

            val writtenPath = synchronized(artworkCacheLock) {
                if (!cacheDir.exists() && !cacheDir.mkdirs()) {
                    return null
                }
                val tmp = File(cacheDir, "$fileName.tmp")
                FileOutputStream(tmp).use { out ->
                    if (!outputBitmap.compress(Bitmap.CompressFormat.JPEG, 88, out)) {
                        tmp.delete()
                        return null
                    }
                    out.flush()
                }
                if (target.exists()) {
                    target.delete()
                }
                if (!tmp.renameTo(target) || target.length() <= 0L) {
                    tmp.delete()
                    return null
                }
                target.setLastModified(System.currentTimeMillis())
                pruneCacheDirectory(cacheDir)
                target.absolutePath
            }
            return shareFileWithSystemUi(writtenPath)
        } catch (_: Exception) {
            return null
        } finally {
            if (scaled != null && scaled !== decoded) {
                scaled.recycle()
            }
            decoded?.recycle()
        }
    }

    private fun readContentArtworkBytes(uriString: String): ByteArray? {
        return try {
            val parsed = Uri.parse(uriString)
            val mimeType = context.contentResolver.getType(parsed)?.lowercase()
            if (mimeType != null && mimeType.startsWith("audio/")) {
                val retriever = MediaMetadataRetriever()
                try {
                    retriever.setDataSource(context, parsed)
                    return retriever.embeddedPicture
                } finally {
                    try {
                        retriever.release()
                    } catch (_: Exception) {}
                }
            }

            context.contentResolver.openInputStream(parsed)?.use { input ->
                val maxBytes = 2 * 1024 * 1024
                val out = ByteArrayOutputStream()
                val buf = ByteArray(8192)
                var total = 0
                while (total < maxBytes) {
                    val read = input.read(buf, 0, minOf(buf.size, maxBytes - total))
                    if (read <= 0) break
                    out.write(buf, 0, read)
                    total += read
                }
                val result = out.toByteArray()
                if (result.isEmpty()) null else result
            }
        } catch (_: Exception) {
            null
        }
    }

    fun release() {
        channel?.setMethodCallHandler(null)
        channel = null
        executor.shutdownNow()
    }
}
