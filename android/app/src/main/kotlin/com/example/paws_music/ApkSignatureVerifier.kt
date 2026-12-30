package com.example.paws_music

import java.io.File
import java.security.MessageDigest

internal object ApkSignatureVerifier {
    internal const val API_P = 28
    internal const val API_TIRAMISU = 33

    internal const val ERROR_EMPTY_APK_PATH = "Empty APK path"
    internal const val ERROR_UNREADABLE_APK_FILE = "APK file is missing, unreadable, or empty"
    internal const val ERROR_UNPARSEABLE_APK = "Unable to parse APK package archive"
    internal const val ERROR_SIGNATURE_MISMATCH =
        "APK signing certificate does not match the installed app"
    internal const val ERROR_GENERIC_FAILURE = "APK verification failed"

    private val HEX_SHA256_REGEX = Regex("^[0-9a-f]{64}$")

    internal data class RawSigningInfo(
        val apkContentsSigners: List<ByteArray>? = null,
        val signingCertificateHistory: List<ByteArray>? = null,
        val legacySignatures: List<ByteArray>? = null
    )

    internal data class ParsedApkInfo(
        val packageName: String?,
        val versionCode: Int,
        val versionName: String,
        val signingInfo: RawSigningInfo
    )

    internal fun useSigningCertificatesFlag(sdkInt: Int): Boolean = sdkInt >= API_P

    internal fun usePackageInfoFlagsApi(sdkInt: Int): Boolean = sdkInt >= API_TIRAMISU

    internal fun isReadableNonEmptyFile(file: File): Boolean =
        file.exists() && file.isFile && file.canRead() && file.length() > 0L

    internal fun normalizeSha256Fingerprint(raw: String?): String? {
        if (raw.isNullOrBlank()) return null
        val cleaned = buildString(raw.length) {
            for (ch in raw) {
                if (ch == ':' || ch.isWhitespace()) continue
                append(ch.lowercaseChar())
            }
        }
        return cleaned.takeIf { HEX_SHA256_REGEX.matches(it) }
    }

    internal fun computeSha256Digest(certBytes: ByteArray): String? {
        if (certBytes.isEmpty()) return null
        val digest = MessageDigest.getInstance("SHA-256").digest(certBytes)
        return digest.joinToString("") { "%02x".format(it) }
    }

    internal fun selectSignerCertificates(
        sdkInt: Int,
        signingInfo: RawSigningInfo?
    ): List<ByteArray> {
        if (signingInfo == null) return emptyList()
        val selected = if (useSigningCertificatesFlag(sdkInt)) {
            // API 28+: trust active apkContentsSigners only (never rotated-out
            // signingCertificateHistory entries or legacy signatures).
            signingInfo.apkContentsSigners
        } else {
            signingInfo.legacySignatures
        }
        if (selected.isNullOrEmpty() || selected.any { it.isEmpty() }) {
            return emptyList()
        }
        return selected
    }

    internal fun extractSignatureSha256Digests(
        sdkInt: Int,
        signingInfo: RawSigningInfo?
    ): Set<String> {
        val signers = selectSignerCertificates(sdkInt, signingInfo)
        if (signers.isEmpty()) return emptySet()
        val digests = LinkedHashSet<String>(signers.size)
        for (certBytes in signers) {
            val digest = computeSha256Digest(certBytes) ?: return emptySet()
            digests.add(digest)
        }
        return digests
    }

    internal fun areDigestsCompatible(
        installedDigests: Set<String>,
        apkDigests: Set<String>
    ): Boolean {
        if (installedDigests.isEmpty() || apkDigests.isEmpty()) return false
        val normalizedInstalled = HashSet<String>(installedDigests.size)
        for (raw in installedDigests) {
            val normalized = normalizeSha256Fingerprint(raw) ?: return false
            normalizedInstalled.add(normalized)
        }
        val normalizedApk = HashSet<String>(apkDigests.size)
        for (raw in apkDigests) {
            val normalized = normalizeSha256Fingerprint(raw) ?: return false
            normalizedApk.add(normalized)
        }
        return normalizedInstalled.isNotEmpty() && normalizedApk == normalizedInstalled
    }

    internal fun verifyApk(
        apkPath: String?,
        installedPackageName: String,
        sdkInt: Int,
        archiveInfoProvider: (String) -> ParsedApkInfo?,
        installedSigningInfoProvider: () -> RawSigningInfo?,
        fileValidator: (File) -> Boolean = ::isReadableNonEmptyFile
    ): Map<String, Any?> {
        if (apkPath.isNullOrBlank()) {
            return failureResult(ERROR_EMPTY_APK_PATH)
        }

        return try {
            val file = File(apkPath)
            if (!fileValidator(file)) {
                return failureResult(ERROR_UNREADABLE_APK_FILE)
            }

            val archiveInfo = archiveInfoProvider(apkPath)
                ?: return failureResult(ERROR_UNPARSEABLE_APK)

            val apkPkgName = archiveInfo.packageName
            val apkVersionCode = archiveInfo.versionCode
            val apkVersionName = archiveInfo.versionName
            val pkgMatches = installedPackageName.isNotBlank() && apkPkgName == installedPackageName

            val installedDigests = extractSignatureSha256Digests(
                sdkInt = sdkInt,
                signingInfo = installedSigningInfoProvider()
            )
            val apkDigests = extractSignatureSha256Digests(
                sdkInt = sdkInt,
                signingInfo = archiveInfo.signingInfo
            )

            val signatureCompatible = areDigestsCompatible(
                installedDigests = installedDigests,
                apkDigests = apkDigests
            )

            val isValid = pkgMatches && signatureCompatible && apkVersionCode > 0

            val errorReason = when {
                !pkgMatches -> "Package name mismatch ($apkPkgName != $installedPackageName)"
                !signatureCompatible -> ERROR_SIGNATURE_MISMATCH
                apkVersionCode <= 0 -> "Invalid APK versionCode ($apkVersionCode)"
                else -> null
            }

            mapOf(
                "isValid" to isValid,
                "packageName" to apkPkgName,
                "versionCode" to apkVersionCode,
                "versionName" to apkVersionName,
                "packageNameMatches" to pkgMatches,
                "signatureCompatible" to signatureCompatible,
                "errorReason" to errorReason
            )
        } catch (e: Exception) {
            failureResult(e.message ?: ERROR_GENERIC_FAILURE)
        }
    }

    private fun failureResult(errorReason: String): Map<String, Any?> = mapOf(
        "isValid" to false,
        "packageNameMatches" to false,
        "signatureCompatible" to false,
        "errorReason" to errorReason
    )
}
