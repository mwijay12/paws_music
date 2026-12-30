package com.example.paws_music

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

class ApkSignatureVerifierTest {

    companion object {
        private const val INSTALLED_PACKAGE = "com.example.paws_music"
        private const val SAMPLE_PRODUCTION_PIN_HEX =
            "1d8fce67ab08caaaa87795fafa38771acdcbcc7ca4c6d4428ecd35a385682274"
        private val CERT_A = "synthetic-release-cert-der-bytes-primary-v1".toByteArray(Charsets.UTF_8)
        private val CERT_B = "synthetic-release-cert-der-bytes-secondary-v2".toByteArray(Charsets.UTF_8)
        private val CERT_WRONG = "synthetic-attacker-cert-der-bytes-untrusted".toByteArray(Charsets.UTF_8)
    }

    private fun withTempApkFile(bytes: ByteArray = "PK\u0003\u0004synthetic-apk".toByteArray(), block: (File) -> Unit) {
        val dir = Files.createTempDirectory("apk_sig_verifier_test").toFile()
        try {
            val apk = File(dir, "update.apk").apply { writeBytes(bytes) }
            block(apk)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun verifyApkPassesForValidApkWithMatchingPackageAndSignatureOnApi28Plus() {
        withTempApkFile { apk ->
            val result = ApkSignatureVerifier.verifyApk(
                apkPath = apk.absolutePath,
                installedPackageName = INSTALLED_PACKAGE,
                sdkInt = 34,
                archiveInfoProvider = {
                    ApkSignatureVerifier.ParsedApkInfo(
                        packageName = INSTALLED_PACKAGE,
                        versionCode = 4026,
                        versionName = "2.0.5",
                        signingInfo = ApkSignatureVerifier.RawSigningInfo(
                            apkContentsSigners = listOf(CERT_A)
                        )
                    )
                },
                installedSigningInfoProvider = {
                    ApkSignatureVerifier.RawSigningInfo(
                        apkContentsSigners = listOf(CERT_A)
                    )
                }
            )

            assertEquals(true, result["isValid"])
            assertEquals(INSTALLED_PACKAGE, result["packageName"])
            assertEquals(4026, result["versionCode"])
            assertEquals("2.0.5", result["versionName"])
            assertEquals(true, result["packageNameMatches"])
            assertEquals(true, result["signatureCompatible"])
            assertNull(result["errorReason"])
            assertEquals(
                setOf(
                    "isValid",
                    "packageName",
                    "versionCode",
                    "versionName",
                    "packageNameMatches",
                    "signatureCompatible",
                    "errorReason"
                ),
                result.keys
            )
        }
    }

    @Test
    fun verifyApkPassesOnLegacyApi26And27UsingLegacySignatures() {
        withTempApkFile { apk ->
            for (sdkInt in listOf(26, 27)) {
                val result = ApkSignatureVerifier.verifyApk(
                    apkPath = apk.absolutePath,
                    installedPackageName = INSTALLED_PACKAGE,
                    sdkInt = sdkInt,
                    archiveInfoProvider = {
                        ApkSignatureVerifier.ParsedApkInfo(
                            packageName = INSTALLED_PACKAGE,
                            versionCode = 4026,
                            versionName = "2.0.5",
                            signingInfo = ApkSignatureVerifier.RawSigningInfo(
                                apkContentsSigners = null,
                                legacySignatures = listOf(CERT_A)
                            )
                        )
                    },
                    installedSigningInfoProvider = {
                        ApkSignatureVerifier.RawSigningInfo(
                            apkContentsSigners = null,
                            legacySignatures = listOf(CERT_A)
                        )
                    }
                )

                assertEquals("Expected valid APK on API $sdkInt", true, result["isValid"])
                assertEquals(true, result["packageNameMatches"])
                assertEquals(true, result["signatureCompatible"])
                assertNull(result["errorReason"])
            }
        }
    }

    @Test
    fun verifyApkFailsClosedOnWrongPackageNameEvenWhenSignatureMatches() {
        withTempApkFile { apk ->
            val badPackages = listOf(
                "com.evil.paws_music",
                "com.example.PAWS_MUSIC",
                " com.example.paws_music ",
                "com.example.paws_music.clone",
                "",
                null
            )
            for (badPackage in badPackages) {
                val result = ApkSignatureVerifier.verifyApk(
                    apkPath = apk.absolutePath,
                    installedPackageName = INSTALLED_PACKAGE,
                    sdkInt = 34,
                    archiveInfoProvider = {
                        ApkSignatureVerifier.ParsedApkInfo(
                            packageName = badPackage,
                            versionCode = 4026,
                            versionName = "2.0.5",
                            signingInfo = ApkSignatureVerifier.RawSigningInfo(
                                apkContentsSigners = listOf(CERT_A)
                            )
                        )
                    },
                    installedSigningInfoProvider = {
                        ApkSignatureVerifier.RawSigningInfo(
                            apkContentsSigners = listOf(CERT_A)
                        )
                    }
                )

                assertEquals("Expected rejection for package '$badPackage'", false, result["isValid"])
                assertEquals(false, result["packageNameMatches"])
                assertEquals(true, result["signatureCompatible"])
                assertEquals(badPackage, result["packageName"])
                assertEquals(
                    "Package name mismatch ($badPackage != $INSTALLED_PACKAGE)",
                    result["errorReason"]
                )
            }
        }
    }

    @Test
    fun verifyApkFailsClosedWhenBothPackageNameAndSignatureMismatch() {
        withTempApkFile { apk ->
            val result = ApkSignatureVerifier.verifyApk(
                apkPath = apk.absolutePath,
                installedPackageName = INSTALLED_PACKAGE,
                sdkInt = 34,
                archiveInfoProvider = {
                    ApkSignatureVerifier.ParsedApkInfo(
                        packageName = "com.attacker.spoof",
                        versionCode = 4026,
                        versionName = "2.0.5",
                        signingInfo = ApkSignatureVerifier.RawSigningInfo(
                            apkContentsSigners = listOf(CERT_WRONG)
                        )
                    )
                },
                installedSigningInfoProvider = {
                    ApkSignatureVerifier.RawSigningInfo(
                        apkContentsSigners = listOf(CERT_A)
                    )
                }
            )

            assertEquals(false, result["isValid"])
            assertEquals(false, result["packageNameMatches"])
            assertEquals(false, result["signatureCompatible"])
            assertEquals(
                "Package name mismatch (com.attacker.spoof != $INSTALLED_PACKAGE)",
                result["errorReason"]
            )
        }
    }

    @Test
    fun verifyApkFailsClosedWhenInstalledPackageNameIsBlank() {
        withTempApkFile { apk ->
            val result = ApkSignatureVerifier.verifyApk(
                apkPath = apk.absolutePath,
                installedPackageName = "   ",
                sdkInt = 34,
                archiveInfoProvider = {
                    ApkSignatureVerifier.ParsedApkInfo(
                        packageName = "   ",
                        versionCode = 4026,
                        versionName = "2.0.5",
                        signingInfo = ApkSignatureVerifier.RawSigningInfo(
                            apkContentsSigners = listOf(CERT_A)
                        )
                    )
                },
                installedSigningInfoProvider = {
                    ApkSignatureVerifier.RawSigningInfo(
                        apkContentsSigners = listOf(CERT_A)
                    )
                }
            )

            assertEquals(false, result["isValid"])
            assertEquals(false, result["packageNameMatches"])
            assertTrue((result["errorReason"] as String).startsWith("Package name mismatch"))
        }
    }

    @Test
    fun verifyApkFailsClosedOnWrongSigningCertificateAcrossApiLevels() {
        withTempApkFile { apk ->
            for (sdkInt in listOf(27, 28, 34)) {
                val result = ApkSignatureVerifier.verifyApk(
                    apkPath = apk.absolutePath,
                    installedPackageName = INSTALLED_PACKAGE,
                    sdkInt = sdkInt,
                    archiveInfoProvider = {
                        ApkSignatureVerifier.ParsedApkInfo(
                            packageName = INSTALLED_PACKAGE,
                            versionCode = 4026,
                            versionName = "2.0.5",
                            signingInfo = ApkSignatureVerifier.RawSigningInfo(
                                apkContentsSigners = listOf(CERT_WRONG),
                                legacySignatures = listOf(CERT_WRONG)
                            )
                        )
                    },
                    installedSigningInfoProvider = {
                        ApkSignatureVerifier.RawSigningInfo(
                            apkContentsSigners = listOf(CERT_A),
                            legacySignatures = listOf(CERT_A)
                        )
                    }
                )

                assertEquals("Expected signature failure on API $sdkInt", false, result["isValid"])
                assertEquals(true, result["packageNameMatches"])
                assertEquals(false, result["signatureCompatible"])
                assertEquals(ApkSignatureVerifier.ERROR_SIGNATURE_MISMATCH, result["errorReason"])
            }
        }
    }

    @Test
    fun verifyApkFailsClosedOnSingleBitCertificateTampering() {
        withTempApkFile { apk ->
            val tamperedCert = CERT_A.copyOf()
            tamperedCert[0] = (tamperedCert[0].toInt() xor 0x01).toByte()

            val result = ApkSignatureVerifier.verifyApk(
                apkPath = apk.absolutePath,
                installedPackageName = INSTALLED_PACKAGE,
                sdkInt = 34,
                archiveInfoProvider = {
                    ApkSignatureVerifier.ParsedApkInfo(
                        packageName = INSTALLED_PACKAGE,
                        versionCode = 4026,
                        versionName = "2.0.5",
                        signingInfo = ApkSignatureVerifier.RawSigningInfo(
                            apkContentsSigners = listOf(tamperedCert)
                        )
                    )
                },
                installedSigningInfoProvider = {
                    ApkSignatureVerifier.RawSigningInfo(
                        apkContentsSigners = listOf(CERT_A)
                    )
                }
            )

            assertEquals(false, result["isValid"])
            assertEquals(true, result["packageNameMatches"])
            assertEquals(false, result["signatureCompatible"])
            assertEquals(ApkSignatureVerifier.ERROR_SIGNATURE_MISMATCH, result["errorReason"])
        }
    }

    @Test
    fun verifyApkFailsClosedOnNullArchivePackageInfo() {
        withTempApkFile { apk ->
            val result = ApkSignatureVerifier.verifyApk(
                apkPath = apk.absolutePath,
                installedPackageName = INSTALLED_PACKAGE,
                sdkInt = 34,
                archiveInfoProvider = { null },
                installedSigningInfoProvider = {
                    ApkSignatureVerifier.RawSigningInfo(apkContentsSigners = listOf(CERT_A))
                }
            )

            assertEquals(false, result["isValid"])
            assertEquals(false, result["packageNameMatches"])
            assertEquals(false, result["signatureCompatible"])
            assertEquals(ApkSignatureVerifier.ERROR_UNPARSEABLE_APK, result["errorReason"])
        }
    }

    @Test
    fun verifyApkFailsClosedOnUnsignedApkWithNullEmptyOrZeroByteSigners() {
        withTempApkFile { apk ->
            val unsignedCases = listOf(
                34 to ApkSignatureVerifier.RawSigningInfo(apkContentsSigners = null),
                34 to ApkSignatureVerifier.RawSigningInfo(apkContentsSigners = emptyList()),
                34 to ApkSignatureVerifier.RawSigningInfo(apkContentsSigners = listOf(byteArrayOf())),
                27 to ApkSignatureVerifier.RawSigningInfo(legacySignatures = null),
                27 to ApkSignatureVerifier.RawSigningInfo(legacySignatures = emptyList()),
                27 to ApkSignatureVerifier.RawSigningInfo(legacySignatures = listOf(byteArrayOf()))
            )

            for ((sdkInt, unsignedInfo) in unsignedCases) {
                val result = ApkSignatureVerifier.verifyApk(
                    apkPath = apk.absolutePath,
                    installedPackageName = INSTALLED_PACKAGE,
                    sdkInt = sdkInt,
                    archiveInfoProvider = {
                        ApkSignatureVerifier.ParsedApkInfo(
                            packageName = INSTALLED_PACKAGE,
                            versionCode = 4026,
                            versionName = "2.0.5",
                            signingInfo = unsignedInfo
                        )
                    },
                    installedSigningInfoProvider = {
                        ApkSignatureVerifier.RawSigningInfo(
                            apkContentsSigners = listOf(CERT_A),
                            legacySignatures = listOf(CERT_A)
                        )
                    }
                )

                assertEquals(false, result["isValid"])
                assertEquals(true, result["packageNameMatches"])
                assertEquals(false, result["signatureCompatible"])
                assertEquals(ApkSignatureVerifier.ERROR_SIGNATURE_MISMATCH, result["errorReason"])
            }
        }
    }

    @Test
    fun verifyApkFailsClosedWhenInstalledSigningInfoIsNullOrBothAreEmpty() {
        withTempApkFile { apk ->
            val installedMissingCases = listOf(
                null to ApkSignatureVerifier.RawSigningInfo(apkContentsSigners = listOf(CERT_A)),
                ApkSignatureVerifier.RawSigningInfo(apkContentsSigners = emptyList()) to
                    ApkSignatureVerifier.RawSigningInfo(apkContentsSigners = emptyList()),
                ApkSignatureVerifier.RawSigningInfo(apkContentsSigners = listOf(byteArrayOf())) to
                    ApkSignatureVerifier.RawSigningInfo(apkContentsSigners = listOf(byteArrayOf()))
            )

            for ((installedInfo, archiveSigningInfo) in installedMissingCases) {
                val result = ApkSignatureVerifier.verifyApk(
                    apkPath = apk.absolutePath,
                    installedPackageName = INSTALLED_PACKAGE,
                    sdkInt = 34,
                    archiveInfoProvider = {
                        ApkSignatureVerifier.ParsedApkInfo(
                            packageName = INSTALLED_PACKAGE,
                            versionCode = 4026,
                            versionName = "2.0.5",
                            signingInfo = archiveSigningInfo
                        )
                    },
                    installedSigningInfoProvider = { installedInfo }
                )

                assertEquals(false, result["isValid"])
                assertEquals(true, result["packageNameMatches"])
                assertEquals(false, result["signatureCompatible"])
                assertEquals(ApkSignatureVerifier.ERROR_SIGNATURE_MISMATCH, result["errorReason"])
            }
        }
    }

    @Test
    fun verifyApkFailsClosedWhenPackageProviderThrowsException() {
        withTempApkFile { apk ->
            val withMessage = ApkSignatureVerifier.verifyApk(
                apkPath = apk.absolutePath,
                installedPackageName = INSTALLED_PACKAGE,
                sdkInt = 34,
                archiveInfoProvider = { throw SecurityException("Binder rejected archive read") },
                installedSigningInfoProvider = {
                    ApkSignatureVerifier.RawSigningInfo(apkContentsSigners = listOf(CERT_A))
                }
            )
            assertEquals(false, withMessage["isValid"])
            assertEquals(false, withMessage["packageNameMatches"])
            assertEquals(false, withMessage["signatureCompatible"])
            assertEquals("Binder rejected archive read", withMessage["errorReason"])

            val withoutMessage = ApkSignatureVerifier.verifyApk(
                apkPath = apk.absolutePath,
                installedPackageName = INSTALLED_PACKAGE,
                sdkInt = 34,
                archiveInfoProvider = {
                    ApkSignatureVerifier.ParsedApkInfo(
                        packageName = INSTALLED_PACKAGE,
                        versionCode = 4026,
                        versionName = "2.0.5",
                        signingInfo = ApkSignatureVerifier.RawSigningInfo(
                            apkContentsSigners = listOf(CERT_A)
                        )
                    )
                },
                installedSigningInfoProvider = { throw RuntimeException() }
            )
            assertEquals(false, withoutMessage["isValid"])
            assertEquals(false, withoutMessage["packageNameMatches"])
            assertEquals(false, withoutMessage["signatureCompatible"])
            assertEquals(ApkSignatureVerifier.ERROR_GENERIC_FAILURE, withoutMessage["errorReason"])
        }
    }

    @Test
    fun verifyApkMultiSignerRequiresExactSetEqualityAndRejectsPartialOrExtraSigners() {
        withTempApkFile { apk ->
            val installedTwoSigners = ApkSignatureVerifier.RawSigningInfo(
                apkContentsSigners = listOf(CERT_A, CERT_B)
            )

            // Same two signers in reverse order -> PASS.
            val matchingReversed = ApkSignatureVerifier.verifyApk(
                apkPath = apk.absolutePath,
                installedPackageName = INSTALLED_PACKAGE,
                sdkInt = 34,
                archiveInfoProvider = {
                    ApkSignatureVerifier.ParsedApkInfo(
                        packageName = INSTALLED_PACKAGE,
                        versionCode = 4026,
                        versionName = "2.0.5",
                        signingInfo = ApkSignatureVerifier.RawSigningInfo(
                            apkContentsSigners = listOf(CERT_B, CERT_A)
                        )
                    )
                },
                installedSigningInfoProvider = { installedTwoSigners }
            )
            assertEquals(true, matchingReversed["isValid"])
            assertEquals(true, matchingReversed["signatureCompatible"])
            assertNull(matchingReversed["errorReason"])

            // One signer differs / missing signer / extra untrusted signer / corrupt empty signer -> FAIL.
            val failingSignerLists = listOf(
                listOf(CERT_A, CERT_WRONG),
                listOf(CERT_A),
                listOf(CERT_A, CERT_B, CERT_WRONG),
                listOf(CERT_A, CERT_B, byteArrayOf())
            )
            for (archiveSigners in failingSignerLists) {
                val failed = ApkSignatureVerifier.verifyApk(
                    apkPath = apk.absolutePath,
                    installedPackageName = INSTALLED_PACKAGE,
                    sdkInt = 34,
                    archiveInfoProvider = {
                        ApkSignatureVerifier.ParsedApkInfo(
                            packageName = INSTALLED_PACKAGE,
                            versionCode = 4026,
                            versionName = "2.0.5",
                            signingInfo = ApkSignatureVerifier.RawSigningInfo(
                                apkContentsSigners = archiveSigners
                            )
                        )
                    },
                    installedSigningInfoProvider = { installedTwoSigners }
                )
                assertEquals(false, failed["isValid"])
                assertEquals(true, failed["packageNameMatches"])
                assertEquals(false, failed["signatureCompatible"])
                assertEquals(ApkSignatureVerifier.ERROR_SIGNATURE_MISMATCH, failed["errorReason"])
            }
        }
    }

    @Test
    fun verifyApkApi28PlusUsesApkContentsSignersAndIgnoresRotatedHistoryAndLegacyFallback() {
        withTempApkFile { apk ->
            // Archive signed by rotated CERT_B with CERT_A only in signingCertificateHistory:
            // API 28+ checks active apkContentsSigners only, so CERT_A != CERT_B fails closed.
            val rotatedArchive = ApkSignatureVerifier.RawSigningInfo(
                apkContentsSigners = listOf(CERT_B),
                signingCertificateHistory = listOf(CERT_A, CERT_B),
                legacySignatures = listOf(CERT_A)
            )
            val extracted = ApkSignatureVerifier.extractSignatureSha256Digests(28, rotatedArchive)
            assertEquals(setOf(ApkSignatureVerifier.computeSha256Digest(CERT_B)!!), extracted)

            val rotatedResult = ApkSignatureVerifier.verifyApk(
                apkPath = apk.absolutePath,
                installedPackageName = INSTALLED_PACKAGE,
                sdkInt = 28,
                archiveInfoProvider = {
                    ApkSignatureVerifier.ParsedApkInfo(
                        packageName = INSTALLED_PACKAGE,
                        versionCode = 4026,
                        versionName = "2.0.5",
                        signingInfo = rotatedArchive
                    )
                },
                installedSigningInfoProvider = {
                    ApkSignatureVerifier.RawSigningInfo(
                        apkContentsSigners = listOf(CERT_A),
                        signingCertificateHistory = listOf(CERT_A)
                    )
                }
            )
            assertEquals(false, rotatedResult["isValid"])
            assertEquals(true, rotatedResult["packageNameMatches"])
            assertEquals(false, rotatedResult["signatureCompatible"])
            assertEquals(ApkSignatureVerifier.ERROR_SIGNATURE_MISMATCH, rotatedResult["errorReason"])

            // API 28+ with null apkContentsSigners must NEVER silently fall back to legacySignatures.
            val legacyOnlyOnApi28 = ApkSignatureVerifier.RawSigningInfo(
                apkContentsSigners = null,
                signingCertificateHistory = listOf(CERT_A),
                legacySignatures = listOf(CERT_A)
            )
            assertTrue(ApkSignatureVerifier.extractSignatureSha256Digests(28, legacyOnlyOnApi28).isEmpty())
        }
    }

    @Test
    fun verifyApkLegacyApi27UsesLegacySignaturesAndIgnoresApkContentsSigners() {
        withTempApkFile { apk ->
            // On API 27, apkContentsSigners is ignored when legacySignatures is null -> fail closed.
            val api28OnlyOnLegacy = ApkSignatureVerifier.RawSigningInfo(
                apkContentsSigners = listOf(CERT_A),
                legacySignatures = null
            )
            assertTrue(ApkSignatureVerifier.extractSignatureSha256Digests(27, api28OnlyOnLegacy).isEmpty())

            // On API 27, legacySignatures is authoritative even if apkContentsSigners differs.
            val result = ApkSignatureVerifier.verifyApk(
                apkPath = apk.absolutePath,
                installedPackageName = INSTALLED_PACKAGE,
                sdkInt = 27,
                archiveInfoProvider = {
                    ApkSignatureVerifier.ParsedApkInfo(
                        packageName = INSTALLED_PACKAGE,
                        versionCode = 4026,
                        versionName = "2.0.5",
                        signingInfo = ApkSignatureVerifier.RawSigningInfo(
                            apkContentsSigners = listOf(CERT_WRONG),
                            legacySignatures = listOf(CERT_A)
                        )
                    )
                },
                installedSigningInfoProvider = {
                    ApkSignatureVerifier.RawSigningInfo(
                        apkContentsSigners = null,
                        legacySignatures = listOf(CERT_A)
                    )
                }
            )
            assertEquals(true, result["isValid"])
            assertEquals(true, result["signatureCompatible"])

            // API flag boundary checks.
            assertFalse(ApkSignatureVerifier.useSigningCertificatesFlag(26))
            assertFalse(ApkSignatureVerifier.useSigningCertificatesFlag(27))
            assertTrue(ApkSignatureVerifier.useSigningCertificatesFlag(28))
            assertTrue(ApkSignatureVerifier.useSigningCertificatesFlag(34))
            assertFalse(ApkSignatureVerifier.usePackageInfoFlagsApi(32))
            assertTrue(ApkSignatureVerifier.usePackageInfoFlagsApi(33))
            assertTrue(ApkSignatureVerifier.usePackageInfoFlagsApi(37))
        }
    }

    @Test
    fun verifyApkFailsClosedOnNullEmptyOrBlankPathWithoutCallingProviders() {
        var providerInvoked = false
        for (badPath in listOf(null, "", "   ", "\t\n")) {
            val result = ApkSignatureVerifier.verifyApk(
                apkPath = badPath,
                installedPackageName = INSTALLED_PACKAGE,
                sdkInt = 34,
                archiveInfoProvider = {
                    providerInvoked = true
                    null
                },
                installedSigningInfoProvider = {
                    providerInvoked = true
                    null
                }
            )

            assertEquals(false, result["isValid"])
            assertEquals(false, result["packageNameMatches"])
            assertEquals(false, result["signatureCompatible"])
            assertEquals(ApkSignatureVerifier.ERROR_EMPTY_APK_PATH, result["errorReason"])
        }
        assertFalse(providerInvoked)
    }

    @Test
    fun verifyApkFailsClosedOnMissingDirectoryEmptyOrUnreadableFile() {
        val dir = Files.createTempDirectory("apk_file_guard_test").toFile()
        try {
            val missing = File(dir, "does-not-exist.apk")
            val emptyFile = File(dir, "empty.apk").apply { writeBytes(ByteArray(0)) }
            val validFile = File(dir, "unreadable.apk").apply { writeBytes("apk".toByteArray()) }

            var providerCalls = 0
            fun runWith(path: String, validator: (File) -> Boolean = ApkSignatureVerifier::isReadableNonEmptyFile) =
                ApkSignatureVerifier.verifyApk(
                    apkPath = path,
                    installedPackageName = INSTALLED_PACKAGE,
                    sdkInt = 34,
                    archiveInfoProvider = {
                        providerCalls++
                        null
                    },
                    installedSigningInfoProvider = {
                        providerCalls++
                        null
                    },
                    fileValidator = validator
                )

            for (result in listOf(
                runWith(missing.absolutePath),
                runWith(dir.absolutePath),
                runWith(emptyFile.absolutePath),
                runWith(validFile.absolutePath) { false }
            )) {
                assertEquals(false, result["isValid"])
                assertEquals(false, result["packageNameMatches"])
                assertEquals(false, result["signatureCompatible"])
                assertEquals(ApkSignatureVerifier.ERROR_UNREADABLE_APK_FILE, result["errorReason"])
            }
            assertEquals(0, providerCalls)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun verifyApkFailsClosedOnNonPositiveVersionCode() {
        withTempApkFile { apk ->
            for (badVersion in listOf(0, -1, -4025)) {
                val result = ApkSignatureVerifier.verifyApk(
                    apkPath = apk.absolutePath,
                    installedPackageName = INSTALLED_PACKAGE,
                    sdkInt = 34,
                    archiveInfoProvider = {
                        ApkSignatureVerifier.ParsedApkInfo(
                            packageName = INSTALLED_PACKAGE,
                            versionCode = badVersion,
                            versionName = "2.0.5",
                            signingInfo = ApkSignatureVerifier.RawSigningInfo(
                                apkContentsSigners = listOf(CERT_A)
                            )
                        )
                    },
                    installedSigningInfoProvider = {
                        ApkSignatureVerifier.RawSigningInfo(
                            apkContentsSigners = listOf(CERT_A)
                        )
                    }
                )

                assertEquals(false, result["isValid"])
                assertEquals(true, result["packageNameMatches"])
                assertEquals(true, result["signatureCompatible"])
                assertEquals(badVersion, result["versionCode"])
                assertEquals("Invalid APK versionCode ($badVersion)", result["errorReason"])
            }
        }
    }

    @Test
    fun normalizeSha256FingerprintHandlesCaseColonsWhitespaceAndRejectsMalformed() {
        val colonUppercase = SAMPLE_PRODUCTION_PIN_HEX.uppercase().chunked(2).joinToString(":")
        val whitespacePadded = "  ${SAMPLE_PRODUCTION_PIN_HEX.uppercase().chunked(8).joinToString(" \t\n")}  "

        assertEquals(
            SAMPLE_PRODUCTION_PIN_HEX,
            ApkSignatureVerifier.normalizeSha256Fingerprint(SAMPLE_PRODUCTION_PIN_HEX)
        )
        assertEquals(
            SAMPLE_PRODUCTION_PIN_HEX,
            ApkSignatureVerifier.normalizeSha256Fingerprint(SAMPLE_PRODUCTION_PIN_HEX.uppercase())
        )
        assertEquals(
            SAMPLE_PRODUCTION_PIN_HEX,
            ApkSignatureVerifier.normalizeSha256Fingerprint(colonUppercase)
        )
        assertEquals(
            SAMPLE_PRODUCTION_PIN_HEX,
            ApkSignatureVerifier.normalizeSha256Fingerprint(whitespacePadded)
        )

        val invalidInputs = listOf(
            null,
            "",
            "   ",
            SAMPLE_PRODUCTION_PIN_HEX.dropLast(1),
            SAMPLE_PRODUCTION_PIN_HEX + "a",
            "g" + SAMPLE_PRODUCTION_PIN_HEX.drop(1),
            SAMPLE_PRODUCTION_PIN_HEX.chunked(2).joinToString("-"),
            "0x$SAMPLE_PRODUCTION_PIN_HEX"
        )
        for (invalid in invalidInputs) {
            assertNull("Expected null for invalid fingerprint '$invalid'", ApkSignatureVerifier.normalizeSha256Fingerprint(invalid))
        }
    }

    @Test
    fun areDigestsCompatibleNormalizesMixedFormatsAndFailsClosedOnMalformed() {
        val colonUppercase = SAMPLE_PRODUCTION_PIN_HEX.uppercase().chunked(2).joinToString(":")
        val secondDigest = ApkSignatureVerifier.computeSha256Digest(CERT_B)!!

        assertTrue(
            ApkSignatureVerifier.areDigestsCompatible(
                installedDigests = setOf(colonUppercase),
                apkDigests = setOf("  $SAMPLE_PRODUCTION_PIN_HEX  ")
            )
        )
        assertTrue(
            ApkSignatureVerifier.areDigestsCompatible(
                installedDigests = setOf(colonUppercase, secondDigest.uppercase()),
                apkDigests = setOf(secondDigest, SAMPLE_PRODUCTION_PIN_HEX)
            )
        )

        assertFalse(ApkSignatureVerifier.areDigestsCompatible(emptySet(), setOf(SAMPLE_PRODUCTION_PIN_HEX)))
        assertFalse(ApkSignatureVerifier.areDigestsCompatible(setOf(SAMPLE_PRODUCTION_PIN_HEX), emptySet()))
        assertFalse(ApkSignatureVerifier.areDigestsCompatible(emptySet(), emptySet()))
        assertFalse(
            ApkSignatureVerifier.areDigestsCompatible(
                installedDigests = setOf("not-a-valid-sha256"),
                apkDigests = setOf("not-a-valid-sha256")
            )
        )
        assertFalse(
            ApkSignatureVerifier.areDigestsCompatible(
                installedDigests = setOf(SAMPLE_PRODUCTION_PIN_HEX),
                apkDigests = setOf(SAMPLE_PRODUCTION_PIN_HEX, "bad-digest")
            )
        )
    }

    @Test
    fun computeSha256DigestMatchesStandardNistVectorAndRejectsEmptyBytes() {
        // NIST FIPS 180-4 test vector for "abc".
        assertEquals(
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            ApkSignatureVerifier.computeSha256Digest("abc".toByteArray(Charsets.UTF_8))
        )
        assertNull(ApkSignatureVerifier.computeSha256Digest(ByteArray(0)))
    }

    @Test
    fun verifyApkReturnPayloadMatchesDartMethodChannelContractAcrossAllBranches() {
        withTempApkFile { apk ->
            val failurePayloads = listOf(
                ApkSignatureVerifier.verifyApk(
                    apkPath = "",
                    installedPackageName = INSTALLED_PACKAGE,
                    sdkInt = 34,
                    archiveInfoProvider = { null },
                    installedSigningInfoProvider = { null }
                ) to ApkSignatureVerifier.ERROR_EMPTY_APK_PATH,
                ApkSignatureVerifier.verifyApk(
                    apkPath = File(apk.parentFile, "missing.apk").absolutePath,
                    installedPackageName = INSTALLED_PACKAGE,
                    sdkInt = 34,
                    archiveInfoProvider = { null },
                    installedSigningInfoProvider = { null }
                ) to ApkSignatureVerifier.ERROR_UNREADABLE_APK_FILE,
                ApkSignatureVerifier.verifyApk(
                    apkPath = apk.absolutePath,
                    installedPackageName = INSTALLED_PACKAGE,
                    sdkInt = 34,
                    archiveInfoProvider = { null },
                    installedSigningInfoProvider = { null }
                ) to ApkSignatureVerifier.ERROR_UNPARSEABLE_APK
            )

            for ((payload, expectedReason) in failurePayloads) {
                // MethodChannelAndroidUpdateBridge -> ApkVerificationResult.fromMap contract
                assertTrue(payload["isValid"] is Boolean)
                assertTrue(payload["packageNameMatches"] is Boolean)
                assertTrue(payload["signatureCompatible"] is Boolean)
                assertNotNull(payload["errorReason"] as? String)
                assertEquals(false, payload["isValid"])
                assertEquals(false, payload["packageNameMatches"])
                assertEquals(false, payload["signatureCompatible"])
                assertEquals(expectedReason, payload["errorReason"])
            }
        }
    }
}
