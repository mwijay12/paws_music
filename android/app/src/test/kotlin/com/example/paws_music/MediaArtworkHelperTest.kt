package com.example.paws_music

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.FileNotFoundException
import java.nio.file.Files

class MediaArtworkHelperTest {
    @Test
    fun isContentUriRecognizesValidContentSchemeOnly() {
        assertTrue(MediaArtworkHelper.isContentUri("content://media/external/audio/albumart/12"))
        assertTrue(MediaArtworkHelper.isContentUri("  CONTENT://media/external/audio/media/5/albumart "))
        assertFalse(MediaArtworkHelper.isContentUri(null))
        assertFalse(MediaArtworkHelper.isContentUri(""))
        assertFalse(MediaArtworkHelper.isContentUri("   "))
        assertFalse(MediaArtworkHelper.isContentUri("file:///storage/emulated/0/cover.jpg"))
        assertFalse(MediaArtworkHelper.isContentUri("https://example.com/art.png"))
    }

    @Test
    fun canOpenContentUriHandlesReadableMissingAndThrowingCases() {
        assertTrue(
            MediaArtworkHelper.canOpenContentUri("content://media/external/audio/albumart/99") { true }
        )
        assertFalse(
            MediaArtworkHelper.canOpenContentUri("content://media/external/audio/albumart/99") { false }
        )
        assertFalse(
            MediaArtworkHelper.canOpenContentUri("content://media/external/audio/albumart/99") {
                throw FileNotFoundException("No album art")
            }
        )
        assertFalse(
            MediaArtworkHelper.canOpenContentUri("content://media/external/audio/albumart/99") {
                throw SecurityException("Permission denied")
            }
        )
        assertFalse(
            MediaArtworkHelper.canOpenContentUri("/storage/emulated/0/Music/cover.jpg") { true }
        )
    }

    @Test
    fun computeSampleSizeAndTargetDimensionsDownscaleProportionally() {
        assertEquals(1, MediaArtworkHelper.computeSampleSize(400, 400, 512))
        assertEquals(2, MediaArtworkHelper.computeSampleSize(2000, 1500, 512))
        assertEquals(Pair(512, 256), MediaArtworkHelper.computeTargetDimensions(1024, 512, 512))
        assertEquals(Pair(300, 200), MediaArtworkHelper.computeTargetDimensions(300, 200, 512))
    }

    @Test
    fun cacheFileNameForIsDeterministicAndUniquePerSize() {
        val a = MediaArtworkHelper.cacheFileNameFor("content://media/external/audio/media/10", 512)
        val b = MediaArtworkHelper.cacheFileNameFor("content://media/external/audio/media/10", 512)
        val c = MediaArtworkHelper.cacheFileNameFor("content://media/external/audio/media/10", 256)
        assertEquals(a, b)
        assertTrue(a.endsWith(".jpg"))
        assertNotEquals(a, c)
    }

    @Test
    fun pruneCacheDirectoryRemovesTmpAndEnforcesCountAndByteCaps() {
        val dir = Files.createTempDirectory("media_artwork_cache_test").toFile()
        try {
            val tmp = File(dir, "stale.tmp").apply { writeBytes(ByteArray(32)) }
            val old1 = File(dir, "1.jpg").apply {
                writeBytes(ByteArray(120))
                setLastModified(1000L)
            }
            val mid2 = File(dir, "2.jpg").apply {
                writeBytes(ByteArray(120))
                setLastModified(2000L)
            }
            val new3 = File(dir, "3.jpg").apply {
                writeBytes(ByteArray(120))
                setLastModified(3000L)
            }

            MediaArtworkHelper.pruneCacheDirectory(dir, maxFiles = 2, maxBytes = 250L)

            assertFalse(tmp.exists())
            assertFalse(old1.exists())
            assertTrue(mid2.exists())
            assertTrue(new3.exists())
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun resolveAllowedArtworkFileAcceptsOnlyAllowedSubdirectoriesAndRejectsSecrets() {
        val root = Files.createTempDirectory("media_artwork_scope_test").toFile()
        try {
            val cacheDir = File(root, "cache").apply { mkdirs() }
            val filesDir = File(root, "files").apply { mkdirs() }
            val appFlutterDir = File(root, "app_flutter").apply { mkdirs() }

            val notifCacheArt = File(cacheDir, "notification_artwork/abc123.jpg").apply {
                parentFile!!.mkdirs()
                writeBytes(byteArrayOf(1, 2, 3, 4))
            }
            val netCacheArt = File(cacheDir, "artwork_cache/def456.img").apply {
                parentFile!!.mkdirs()
                writeBytes(byteArrayOf(5, 6, 7, 8))
            }
            val fallbackFilesArt = File(filesDir, "notification_artwork/notification_fallback_artwork.png").apply {
                parentFile!!.mkdirs()
                writeBytes(byteArrayOf(9, 10, 11, 12))
            }
            val customFilesArt = File(filesDir, "custom_artwork/song_1.jpg").apply {
                parentFile!!.mkdirs()
                writeBytes(byteArrayOf(13, 14, 15, 16))
            }

            val rootDb = File(filesDir, "paws_music.sqlite").apply { writeBytes(byteArrayOf(1, 2, 3)) }
            val flutterDb = File(appFlutterDir, "paws_music.sqlite").apply { writeBytes(byteArrayOf(1, 2, 3)) }
            val apkUpdate = File(cacheDir, "updates/pawse.apk").apply {
                parentFile!!.mkdirs()
                writeBytes(byteArrayOf(1, 2, 3))
            }
            val siblingPrefixDir = File(filesDir, "notification_artwork_evil/leak.jpg").apply {
                parentFile!!.mkdirs()
                writeBytes(byteArrayOf(1, 2, 3))
            }
            val zeroByteArt = File(cacheDir, "notification_artwork/empty.jpg").apply { createNewFile() }

            val allowedDirs = MediaArtworkHelper.allowedArtworkDirectories(cacheDir, filesDir)

            // Valid files inside the 4 least-privilege artwork subdirectories succeed
            assertEquals(
                notifCacheArt.canonicalFile,
                MediaArtworkHelper.resolveAllowedArtworkFile(notifCacheArt.absolutePath, allowedDirs),
            )
            assertEquals(
                netCacheArt.canonicalFile,
                MediaArtworkHelper.resolveAllowedArtworkFile(netCacheArt.absolutePath, allowedDirs),
            )
            assertEquals(
                fallbackFilesArt.canonicalFile,
                MediaArtworkHelper.resolveAllowedArtworkFile(fallbackFilesArt.absolutePath, allowedDirs),
            )
            assertEquals(
                customFilesArt.canonicalFile,
                MediaArtworkHelper.resolveAllowedArtworkFile(customFilesArt.toURI().toString(), allowedDirs),
            )

            // Fail closed on databases, updates, traversal, sibling prefix, empty, missing, and non-file schemes
            assertNull(MediaArtworkHelper.resolveAllowedArtworkFile(rootDb.absolutePath, allowedDirs))
            assertNull(MediaArtworkHelper.resolveAllowedArtworkFile(flutterDb.absolutePath, allowedDirs))
            assertNull(MediaArtworkHelper.resolveAllowedArtworkFile(apkUpdate.absolutePath, allowedDirs))
            assertNull(MediaArtworkHelper.resolveAllowedArtworkFile(siblingPrefixDir.absolutePath, allowedDirs))
            assertNull(MediaArtworkHelper.resolveAllowedArtworkFile(zeroByteArt.absolutePath, allowedDirs))
            assertNull(
                MediaArtworkHelper.resolveAllowedArtworkFile(
                    "${fallbackFilesArt.parentFile!!.absolutePath}${File.separator}..${File.separator}paws_music.sqlite",
                    allowedDirs,
                )
            )
            assertNull(
                MediaArtworkHelper.resolveAllowedArtworkFile(
                    File(cacheDir, "notification_artwork/does_not_exist.jpg").absolutePath,
                    allowedDirs,
                )
            )
            assertNull(MediaArtworkHelper.resolveAllowedArtworkFile(notifCacheArt.parentFile!!.absolutePath, allowedDirs))
            assertNull(MediaArtworkHelper.resolveAllowedArtworkFile("https://example.com/cover.jpg", allowedDirs))
            assertNull(MediaArtworkHelper.resolveAllowedArtworkFile("content://media/external/audio/albumart/1", allowedDirs))
            assertNull(MediaArtworkHelper.resolveAllowedArtworkFile("${notifCacheArt.absolutePath}\u0000.jpg", allowedDirs))
            assertNull(MediaArtworkHelper.resolveAllowedArtworkFile("   ", allowedDirs))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun shareArtworkFileAsContentUriBuildsExpectedAuthorityAndGrantsSystemUiDespiteOptionalFailures() {
        val root = Files.createTempDirectory("media_artwork_share_test").toFile()
        try {
            val cacheDir = File(root, "cache").apply { mkdirs() }
            val filesDir = File(root, "files").apply { mkdirs() }
            val artFile = File(cacheDir, "notification_artwork/track_cover.jpg").apply {
                parentFile!!.mkdirs()
                writeBytes(byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte()))
            }
            val allowedDirs = MediaArtworkHelper.allowedArtworkDirectories(cacheDir, filesDir)

            val grantedPairs = mutableListOf<Pair<String, String>>()
            val sharedUri = MediaArtworkHelper.shareArtworkFileAsContentUri(
                rawPath = artFile.absolutePath,
                allowedDirs = allowedDirs,
                packageName = "com.example.paws_music",
                uriBuilder = { authority, canonicalFile ->
                    assertEquals("com.example.paws_music.app_updater.fileprovider", authority)
                    assertEquals(artFile.canonicalFile, canonicalFile)
                    "content://$authority/notification_artwork/${canonicalFile.name}"
                },
                granter = { pkg, uri ->
                    if (pkg == "com.google.android.projection.gearhead") {
                        throw SecurityException("Android Auto not installed")
                    }
                    grantedPairs.add(pkg to uri)
                },
            )

            assertNotNull(sharedUri)
            assertEquals(
                "content://com.example.paws_music.app_updater.fileprovider/notification_artwork/track_cover.jpg",
                sharedUri,
            )
            assertTrue(sharedUri!!.startsWith("content://"))
            assertFalse(sharedUri.startsWith("file://"))
            assertTrue(grantedPairs.any { it.first == "com.android.systemui" && it.second == sharedUri })
            assertTrue(grantedPairs.any { it.first == "com.google.android.gms" && it.second == sharedUri })
            assertEquals(2, grantedPairs.size)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun shareArtworkFileAsContentUriFailsClosedOnDisallowedFileMissingFileOrNonContentUri() {
        val root = Files.createTempDirectory("media_artwork_failclosed_test").toFile()
        try {
            val cacheDir = File(root, "cache").apply { mkdirs() }
            val filesDir = File(root, "files").apply { mkdirs() }
            val artFile = File(cacheDir, "artwork_cache/cover.img").apply {
                parentFile!!.mkdirs()
                writeBytes(byteArrayOf(1, 2, 3, 4))
            }
            val secretDb = File(filesDir, "paws_music.sqlite").apply {
                writeBytes(byteArrayOf(9, 9, 9))
            }
            val allowedDirs = MediaArtworkHelper.allowedArtworkDirectories(cacheDir, filesDir)

            var grantCount = 0
            // 1. Secret DB rejected before uriBuilder/granter ever run
            assertNull(
                MediaArtworkHelper.shareArtworkFileAsContentUri(
                    rawPath = secretDb.absolutePath,
                    allowedDirs = allowedDirs,
                    packageName = "com.example.paws_music",
                    uriBuilder = { authority, file -> "content://$authority/leak/${file.name}" },
                    granter = { _, _ -> grantCount++ },
                )
            )
            // 2. Missing file returns null without granting
            assertNull(
                MediaArtworkHelper.shareArtworkFileAsContentUri(
                    rawPath = File(cacheDir, "artwork_cache/missing.img").absolutePath,
                    allowedDirs = allowedDirs,
                    packageName = "com.example.paws_music",
                    uriBuilder = { authority, file -> "content://$authority/artwork_cache/${file.name}" },
                    granter = { _, _ -> grantCount++ },
                )
            )
            // 3. file:// URI returned by buggy builder is rejected and never granted
            assertNull(
                MediaArtworkHelper.shareArtworkFileAsContentUri(
                    rawPath = artFile.absolutePath,
                    allowedDirs = allowedDirs,
                    packageName = "com.example.paws_music",
                    uriBuilder = { _, file -> file.toURI().toString() },
                    granter = { _, _ -> grantCount++ },
                )
            )
            // 4. Wrong authority content:// URI is rejected and never granted
            assertNull(
                MediaArtworkHelper.shareArtworkFileAsContentUri(
                    rawPath = artFile.absolutePath,
                    allowedDirs = allowedDirs,
                    packageName = "com.example.paws_music",
                    uriBuilder = { _, file -> "content://other.pkg.provider/artwork_cache/${file.name}" },
                    granter = { _, _ -> grantCount++ },
                )
            )
            // 5. Exception thrown by FileProvider returns null gracefully
            assertNull(
                MediaArtworkHelper.shareArtworkFileAsContentUri(
                    rawPath = artFile.absolutePath,
                    allowedDirs = allowedDirs,
                    packageName = "com.example.paws_music",
                    uriBuilder = { _, _ -> throw IllegalArgumentException("Unconfigured path") },
                    granter = { _, _ -> grantCount++ },
                )
            )
            assertEquals(0, grantCount)
        } finally {
            root.deleteRecursively()
        }
    }
}
