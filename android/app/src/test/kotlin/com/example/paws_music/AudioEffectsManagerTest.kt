package com.example.paws_music

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AudioEffectsManagerTest {

    private class FakeEqualizer(
        override val numberOfBands: Short = 5,
        override val bandLevelRange: ShortArray? = shortArrayOf(-1500, 1500),
        private val centerFreqsMilliHz: IntArray = intArrayOf(60_000, 230_000, 910_000, 3_600_000, 14_000_000),
        var throwOnSetBandLevel: Throwable? = null,
        var throwOnGetCenterFreq: Throwable? = null,
        var throwOnRelease: Throwable? = null
    ) : EqualizerHandle {
        override var enabled: Boolean = false
        val bandLevels = LinkedHashMap<Short, Short>()
        var releaseCount: Int = 0

        override fun setBandLevel(band: Short, level: Short) {
            throwOnSetBandLevel?.let { throw it }
            bandLevels[band] = level
        }

        override fun getCenterFreq(band: Short): Int {
            throwOnGetCenterFreq?.let { throw it }
            return centerFreqsMilliHz[band.toInt()]
        }

        override fun release() {
            releaseCount++
            throwOnRelease?.let { throw it }
        }
    }

    private class FakeLoudnessEnhancer(
        var throwOnSetTargetGain: Throwable? = null,
        var throwOnRelease: Throwable? = null
    ) : LoudnessEnhancerHandle {
        override var enabled: Boolean = false
        var lastTargetGainMb: Int? = null
        var releaseCount: Int = 0

        override fun setTargetGain(gainmB: Int) {
            throwOnSetTargetGain?.let { throw it }
            lastTargetGainMb = gainmB
        }

        override fun release() {
            releaseCount++
            throwOnRelease?.let { throw it }
        }
    }

    private class FakeBassBoost(
        override val strengthSupported: Boolean = true,
        var throwOnSetStrength: Throwable? = null,
        var throwOnRelease: Throwable? = null
    ) : BassBoostHandle {
        override var enabled: Boolean = false
        var lastStrength: Short? = null
        var releaseCount: Int = 0

        override fun setStrength(strength: Short) {
            throwOnSetStrength?.let { throw it }
            lastStrength = strength
        }

        override fun release() {
            releaseCount++
            throwOnRelease?.let { throw it }
        }
    }

    private class FakeVirtualizer(
        override val strengthSupported: Boolean = true,
        var throwOnSetStrength: Throwable? = null,
        var throwOnRelease: Throwable? = null
    ) : VirtualizerHandle {
        override var enabled: Boolean = false
        var lastStrength: Short? = null
        var releaseCount: Int = 0

        override fun setStrength(strength: Short) {
            throwOnSetStrength?.let { throw it }
            lastStrength = strength
        }

        override fun release() {
            releaseCount++
            throwOnRelease?.let { throw it }
        }
    }

    private class FakePresetReverb(
        var throwOnSetPreset: Throwable? = null,
        var throwOnRelease: Throwable? = null
    ) : PresetReverbHandle {
        private var currentPreset: Short = 0
        override var preset: Short
            get() = currentPreset
            set(value) {
                throwOnSetPreset?.let { throw it }
                currentPreset = value
            }
        override var enabled: Boolean = false
        var releaseCount: Int = 0

        override fun release() {
            releaseCount++
            throwOnRelease?.let { throw it }
        }
    }

    private class FakeAudioEffectsFactory(
        var equalizerFactory: (Int) -> EqualizerHandle = { FakeEqualizer() },
        var loudnessFactory: (Int) -> LoudnessEnhancerHandle = { FakeLoudnessEnhancer() },
        var bassBoostFactory: (Int) -> BassBoostHandle = { FakeBassBoost() },
        var virtualizerFactory: (Int) -> VirtualizerHandle = { FakeVirtualizer() },
        var reverbFactory: (Int) -> PresetReverbHandle = { FakePresetReverb() }
    ) : AudioEffectsFactory {
        val attachedSessions = mutableListOf<Int>()

        override fun createEqualizer(audioSessionId: Int): EqualizerHandle {
            attachedSessions.add(audioSessionId)
            return equalizerFactory(audioSessionId)
        }

        override fun createLoudnessEnhancer(audioSessionId: Int): LoudnessEnhancerHandle =
            loudnessFactory(audioSessionId)

        override fun createBassBoost(audioSessionId: Int): BassBoostHandle =
            bassBoostFactory(audioSessionId)

        override fun createVirtualizer(audioSessionId: Int): VirtualizerHandle =
            virtualizerFactory(audioSessionId)

        override fun createPresetReverb(audioSessionId: Int): PresetReverbHandle =
            reverbFactory(audioSessionId)
    }

    @Test
    fun normalizeEffectStrengthClampsAndScales() {
        assertEquals(0.toShort(), AudioEffectsManager.normalizeEffectStrength(-0.5))
        assertEquals(0.toShort(), AudioEffectsManager.normalizeEffectStrength(0.0))
        assertEquals(500.toShort(), AudioEffectsManager.normalizeEffectStrength(0.5))
        assertEquals(1000.toShort(), AudioEffectsManager.normalizeEffectStrength(1.0))
        assertEquals(1000.toShort(), AudioEffectsManager.normalizeEffectStrength(2.4))
    }

    @Test
    fun clampReverbPresetBoundsRange() {
        assertEquals(0, AudioEffectsManager.clampReverbPreset(-3))
        assertEquals(0, AudioEffectsManager.clampReverbPreset(0))
        assertEquals(4, AudioEffectsManager.clampReverbPreset(4))
        assertEquals(6, AudioEffectsManager.clampReverbPreset(6))
        assertEquals(6, AudioEffectsManager.clampReverbPreset(99))
    }

    @Test
    fun interpolateBandsHandlesEdgeAndResamplingCases() {
        assertEquals(emptyList<Double>(), AudioEffectsManager.interpolateBands(listOf(1.0, 2.0), 0))
        assertEquals(emptyList<Double>(), AudioEffectsManager.interpolateBands(listOf(1.0, 2.0), -2))
        assertEquals(listOf(0.0, 0.0, 0.0), AudioEffectsManager.interpolateBands(emptyList(), 3))
        assertEquals(listOf(1.0, -2.0, 3.0), AudioEffectsManager.interpolateBands(listOf(1.0, -2.0, 3.0), 3))
        assertEquals(listOf(4.5, 4.5, 4.5), AudioEffectsManager.interpolateBands(listOf(4.5), 3))
        assertEquals(listOf(2.0), AudioEffectsManager.interpolateBands(listOf(0.0, 2.0, 4.0), 1))

        val upsampled = AudioEffectsManager.interpolateBands(listOf(0.0, 4.0), 5)
        assertEquals(listOf(0.0, 1.0, 2.0, 3.0, 4.0), upsampled)

        val downsampled = AudioEffectsManager.interpolateBands(listOf(-4.0, -2.0, 0.0, 2.0, 4.0), 3)
        assertEquals(listOf(-4.0, 0.0, 4.0), downsampled)
    }

    @Test
    fun attachSessionRejectsZeroAndNegativeIdsAndReleasesPreviousSession() {
        val eq = FakeEqualizer()
        val le = FakeLoudnessEnhancer()
        val bb = FakeBassBoost()
        val virt = FakeVirtualizer()
        val rev = FakePresetReverb()
        val factory = FakeAudioEffectsFactory(
            equalizerFactory = { eq },
            loudnessFactory = { le },
            bassBoostFactory = { bb },
            virtualizerFactory = { virt },
            reverbFactory = { rev }
        )
        val manager = AudioEffectsManager(factory)

        // Invalid session 0 before attach -> safe, all unsupported.
        val zeroCaps = manager.attachSession(0)
        assertFalse(zeroCaps["isHardwareSupported"] as Boolean)
        assertFalse(zeroCaps["equalizerSupported"] as Boolean)
        assertTrue(factory.attachedSessions.isEmpty())

        // Attach valid session 42.
        val activeCaps = manager.attachSession(42)
        assertTrue(activeCaps["isHardwareSupported"] as Boolean)
        assertTrue(activeCaps["equalizerSupported"] as Boolean)

        // Attach negative session -7 -> releases all 5 handles cleanly.
        val releasedCaps = manager.attachSession(-7)
        assertFalse(releasedCaps["isHardwareSupported"] as Boolean)
        assertFalse(releasedCaps["equalizerSupported"] as Boolean)
        assertFalse(releasedCaps["loudnessSupported"] as Boolean)
        assertFalse(releasedCaps["bassBoostSupported"] as Boolean)
        assertFalse(releasedCaps["virtualizerSupported"] as Boolean)
        assertFalse(releasedCaps["reverbSupported"] as Boolean)
        assertEquals(1, eq.releaseCount)
        assertEquals(1, le.releaseCount)
        assertEquals(1, bb.releaseCount)
        assertEquals(1, virt.releaseCount)
        assertEquals(1, rev.releaseCount)
    }

    @Test
    fun attachSessionIsIdempotentForSameIdAndReappliesPersistedParamsOnNewSession() {
        val createdEqs = mutableListOf<FakeEqualizer>()
        val createdLoudness = mutableListOf<FakeLoudnessEnhancer>()
        val createdBass = mutableListOf<FakeBassBoost>()
        val createdVirts = mutableListOf<FakeVirtualizer>()
        val createdReverbs = mutableListOf<FakePresetReverb>()
        val factory = FakeAudioEffectsFactory(
            equalizerFactory = { FakeEqualizer().also { createdEqs.add(it) } },
            loudnessFactory = { FakeLoudnessEnhancer().also { createdLoudness.add(it) } },
            bassBoostFactory = { FakeBassBoost().also { createdBass.add(it) } },
            virtualizerFactory = { FakeVirtualizer().also { createdVirts.add(it) } },
            reverbFactory = { FakePresetReverb().also { createdReverbs.add(it) } }
        )
        val manager = AudioEffectsManager(factory)

        manager.attachSession(101)
        assertEquals(1, createdEqs.size)

        // Configure parameters before re-attaching.
        manager.setEqualizer(true, listOf(3.0, 1.5, 0.0, -1.5, -3.0))
        manager.setLoudnessGain(true, 6.5)
        manager.setEffects(enabled = true, bassBoostLevel = 0.6, virtualizerLevel = 0.4, reverbPreset = 3)

        // Same sessionId should NOT recreate handles.
        manager.attachSession(101)
        assertEquals(1, createdEqs.size)
        assertEquals(0, createdEqs[0].releaseCount)

        // New sessionId releases old handles and re-applies persisted settings to new handles.
        manager.attachSession(202)
        assertEquals(2, createdEqs.size)
        assertEquals(1, createdEqs[0].releaseCount)
        assertEquals(1, createdLoudness[0].releaseCount)
        assertEquals(1, createdBass[0].releaseCount)
        assertEquals(1, createdVirts[0].releaseCount)
        assertEquals(1, createdReverbs[0].releaseCount)

        val newEq = createdEqs[1]
        assertTrue(newEq.enabled)
        assertEquals(300.toShort(), newEq.bandLevels[0])
        assertEquals((-300).toShort(), newEq.bandLevels[4])
        assertTrue(createdLoudness[1].enabled)
        assertEquals(650, createdLoudness[1].lastTargetGainMb)
        assertTrue(createdBass[1].enabled)
        assertEquals(600.toShort(), createdBass[1].lastStrength)
        assertTrue(createdVirts[1].enabled)
        assertEquals(400.toShort(), createdVirts[1].lastStrength)
        assertTrue(createdReverbs[1].enabled)
        assertEquals(3.toShort(), createdReverbs[1].preset)
    }

    @Test
    fun attachSessionDegradesGracefullyWhenAllConstructorsThrowMixedErrors() {
        val factory = FakeAudioEffectsFactory(
            equalizerFactory = { throw NullPointerException("OEM Equalizer NPE") },
            loudnessFactory = { throw UnsupportedOperationException("No LoudnessEnhancer") },
            bassBoostFactory = { throw RuntimeException("AudioFlinger init error") },
            virtualizerFactory = { throw IllegalStateException("Virtualizer unavailable") },
            reverbFactory = { throw RuntimeException("PresetReverb rejected session") }
        )
        val manager = AudioEffectsManager(factory)

        val caps = manager.attachSession(55)
        assertFalse(caps["equalizerSupported"] as Boolean)
        assertFalse(caps["loudnessSupported"] as Boolean)
        assertFalse(caps["bassBoostSupported"] as Boolean)
        assertFalse(caps["virtualizerSupported"] as Boolean)
        assertFalse(caps["reverbSupported"] as Boolean)
        assertFalse(caps["isHardwareSupported"] as Boolean)
        assertNull(caps["eqMinDecibels"])
        assertNull(caps["eqMaxDecibels"])
        assertNull(caps["eqCenterFrequenciesHz"])

        // Parameter mutations remain safe when no hardware effect attached.
        manager.setEqualizer(true, listOf(2.0, 2.0))
        manager.setLoudnessGain(true, 8.0)
        manager.setEffects(true, 0.8, 0.8, 4)
        manager.release()
    }

    @Test
    fun attachSessionDegradesPartiallyAndReportsExactCapabilityFlags() {
        val factory = FakeAudioEffectsFactory(
            equalizerFactory = { throw NullPointerException("EQ broken on ROM") },
            loudnessFactory = { FakeLoudnessEnhancer() },
            bassBoostFactory = { FakeBassBoost(strengthSupported = false) },
            virtualizerFactory = { throw UnsupportedOperationException("No virtualizer") },
            reverbFactory = { FakePresetReverb() }
        )
        val manager = AudioEffectsManager(factory)

        val caps = manager.attachSession(77)
        assertFalse(caps["equalizerSupported"] as Boolean)
        assertTrue(caps["loudnessSupported"] as Boolean)
        assertFalse(caps["bassBoostSupported"] as Boolean)
        assertFalse(caps["virtualizerSupported"] as Boolean)
        assertTrue(caps["reverbSupported"] as Boolean)
        assertTrue(caps["isHardwareSupported"] as Boolean)
    }

    @Test
    fun equalizerCapabilitiesReportMetadataAndSurviveZeroBandsNullRangeOrNpe() {
        // 1. Happy path: 5-band metadata converted from mB/mHz to dB/Hz.
        val healthyManager = AudioEffectsManager(
            FakeAudioEffectsFactory(
                equalizerFactory = {
                    FakeEqualizer(
                        numberOfBands = 5,
                        bandLevelRange = shortArrayOf(-1200, 1200),
                        centerFreqsMilliHz = intArrayOf(60_000, 230_000, 910_000, 3_600_000, 14_000_000)
                    )
                }
            )
        )
        val caps = healthyManager.attachSession(10)
        assertTrue(caps["equalizerSupported"] as Boolean)
        assertEquals(-12.0, caps["eqMinDecibels"] as Double, 0.001)
        assertEquals(12.0, caps["eqMaxDecibels"] as Double, 0.001)
        assertEquals(
            listOf(60.0, 230.0, 910.0, 3600.0, 14000.0),
            caps["eqCenterFrequenciesHz"]
        )

        // 2. Zero bands -> equalizerSupported = false, no EQ metadata.
        val zeroBandManager = AudioEffectsManager(
            FakeAudioEffectsFactory(equalizerFactory = { FakeEqualizer(numberOfBands = 0) })
        )
        val zeroBandCaps = zeroBandManager.attachSession(11)
        assertFalse(zeroBandCaps["equalizerSupported"] as Boolean)
        assertNull(zeroBandCaps["eqCenterFrequenciesHz"])

        // 3. Null bandLevelRange -> does not crash, omits EQ range metadata.
        val nullRangeManager = AudioEffectsManager(
            FakeAudioEffectsFactory(equalizerFactory = { FakeEqualizer(bandLevelRange = null) })
        )
        val nullRangeCaps = nullRangeManager.attachSession(12)
        assertTrue(nullRangeCaps["equalizerSupported"] as Boolean)
        assertNull(nullRangeCaps["eqMinDecibels"])
        assertNull(nullRangeCaps["eqCenterFrequenciesHz"])

        // 4. getCenterFreq throws NullPointerException -> caught safely, omits EQ metadata.
        val throwingFreqManager = AudioEffectsManager(
            FakeAudioEffectsFactory(
                equalizerFactory = {
                    FakeEqualizer(throwOnGetCenterFreq = NullPointerException("OEM band table NPE"))
                }
            )
        )
        val throwingFreqCaps = throwingFreqManager.attachSession(13)
        assertTrue(throwingFreqCaps["equalizerSupported"] as Boolean)
        assertNull(throwingFreqCaps["eqCenterFrequenciesHz"])
    }

    @Test
    fun setEqualizerClampsBandGainsHandlesNonFiniteFallbackRangeAndSetterFailure() {
        // 1. Hardware range [-1000, 1000] + non-finite values + 2->5 interpolation.
        val eq = FakeEqualizer(
            numberOfBands = 5,
            bandLevelRange = shortArrayOf(-1000, 1000)
        )
        val manager = AudioEffectsManager(FakeAudioEffectsFactory(equalizerFactory = { eq }))
        manager.attachSession(20)

        manager.setEqualizer(
            enabled = true,
            bands = listOf(-25.0, Double.NaN, Double.POSITIVE_INFINITY, Double.NEGATIVE_INFINITY, 30.0)
        )
        assertTrue(eq.enabled)
        assertEquals((-1000).toShort(), eq.bandLevels[0])
        assertEquals(0.toShort(), eq.bandLevels[1])
        assertEquals(0.toShort(), eq.bandLevels[2])
        assertEquals(0.toShort(), eq.bandLevels[3])
        assertEquals(1000.toShort(), eq.bandLevels[4])

        // 2. Null bandLevelRange falls back to [-1500, 1500].
        val nullRangeEq = FakeEqualizer(numberOfBands = 2, bandLevelRange = null)
        val fallbackManager = AudioEffectsManager(
            FakeAudioEffectsFactory(equalizerFactory = { nullRangeEq })
        )
        fallbackManager.attachSession(21)
        fallbackManager.setEqualizer(enabled = true, bands = listOf(-99.0, 99.0))
        assertEquals((-1500).toShort(), nullRangeEq.bandLevels[0])
        assertEquals(1500.toShort(), nullRangeEq.bandLevels[1])

        // 3. Throwing setBandLevel degrades equalizerSupported to false cleanly.
        eq.throwOnSetBandLevel = RuntimeException("AudioFlinger dead")
        val degradedCaps = manager.setEqualizer(enabled = true, bands = listOf(1.0, 2.0, 3.0, 4.0, 5.0))
        assertFalse(degradedCaps["equalizerSupported"] as Boolean)
    }

    @Test
    fun setLoudnessGainClampsRangeEnforcesThresholdAndDegradesOnFailure() {
        val le = FakeLoudnessEnhancer()
        val manager = AudioEffectsManager(FakeAudioEffectsFactory(loudnessFactory = { le }))
        manager.attachSession(30)

        // Gain <= 0.05 keeps loudness disabled even when enabled=true.
        manager.setLoudnessGain(enabled = true, targetGainDb = 0.05)
        assertEquals(5, le.lastTargetGainMb)
        assertFalse(le.enabled)

        // Gain > 0.05 enables loudness and converts dB -> mB.
        manager.setLoudnessGain(enabled = true, targetGainDb = 7.25)
        assertEquals(725, le.lastTargetGainMb)
        assertTrue(le.enabled)

        // Clamps above 15.0 dB -> 1500 mB.
        manager.setLoudnessGain(enabled = true, targetGainDb = 42.0)
        assertEquals(1500, le.lastTargetGainMb)
        assertTrue(le.enabled)

        // Clamps negative and non-finite inputs -> 0 mB and disabled.
        manager.setLoudnessGain(enabled = true, targetGainDb = -8.0)
        assertEquals(0, le.lastTargetGainMb)
        assertFalse(le.enabled)

        manager.setLoudnessGain(enabled = true, targetGainDb = Double.NaN)
        assertEquals(0, le.lastTargetGainMb)
        assertFalse(le.enabled)

        manager.setLoudnessGain(enabled = true, targetGainDb = Double.POSITIVE_INFINITY)
        assertEquals(0, le.lastTargetGainMb)
        assertFalse(le.enabled)

        // Explicit enabled=false disables even with high gain.
        manager.setLoudnessGain(enabled = false, targetGainDb = 10.0)
        assertEquals(1000, le.lastTargetGainMb)
        assertFalse(le.enabled)

        // Runtime failure marks loudnessSupported = false without crashing.
        le.throwOnSetTargetGain = RuntimeException("LoudnessEnhancer binder failed")
        val caps = manager.setLoudnessGain(enabled = true, targetGainDb = 5.0)
        assertFalse(caps["loudnessSupported"] as Boolean)
    }

    @Test
    fun setEffectsRespectsMasterSwitchClampsAndDegradesIndividuallyOnFailure() {
        val bb = FakeBassBoost(strengthSupported = true)
        val virt = FakeVirtualizer(strengthSupported = true)
        val rev = FakePresetReverb()
        val manager = AudioEffectsManager(
            FakeAudioEffectsFactory(
                bassBoostFactory = { bb },
                virtualizerFactory = { virt },
                reverbFactory = { rev }
            )
        )
        manager.attachSession(40)

        // Out-of-bounds positive levels clamp cleanly.
        manager.setEffects(enabled = true, bassBoostLevel = 2.0, virtualizerLevel = 0.75, reverbPreset = 99)
        assertTrue(bb.enabled)
        assertEquals(1000.toShort(), bb.lastStrength)
        assertTrue(virt.enabled)
        assertEquals(750.toShort(), virt.lastStrength)
        assertTrue(rev.enabled)
        assertEquals(6.toShort(), rev.preset)

        // Master disabled turns off all three and resets reverb preset to PRESET_NONE (0).
        manager.setEffects(enabled = false, bassBoostLevel = 0.9, virtualizerLevel = 0.9, reverbPreset = 5)
        assertFalse(bb.enabled)
        assertFalse(virt.enabled)
        assertFalse(rev.enabled)
        assertEquals(0.toShort(), rev.preset)

        // Individual failure degrades only that capability while keeping others active.
        bb.throwOnSetStrength = RuntimeException("BassBoost failed")
        virt.throwOnSetStrength = UnsupportedOperationException("Virtualizer failed")
        rev.throwOnSetPreset = RuntimeException("Reverb failed")
        val degradedCaps = manager.setEffects(enabled = true, bassBoostLevel = 0.5, virtualizerLevel = 0.5, reverbPreset = 2)
        assertFalse(degradedCaps["bassBoostSupported"] as Boolean)
        assertFalse(degradedCaps["virtualizerSupported"] as Boolean)
        assertFalse(degradedCaps["reverbSupported"] as Boolean)
        assertTrue(degradedCaps["equalizerSupported"] as Boolean)
        assertTrue(degradedCaps["loudnessSupported"] as Boolean)
    }

    @Test
    fun releaseIsIdempotentSurvivesThrowingHandleReleasesAndAllowsSameSessionReattach() {
        val createdEqs = mutableListOf<FakeEqualizer>()
        val createdLoudness = mutableListOf<FakeLoudnessEnhancer>()
        val createdBass = mutableListOf<FakeBassBoost>()
        val createdVirts = mutableListOf<FakeVirtualizer>()
        val createdReverbs = mutableListOf<FakePresetReverb>()
        val factory = FakeAudioEffectsFactory(
            equalizerFactory = {
                FakeEqualizer(throwOnRelease = RuntimeException("eq release boom")).also {
                    createdEqs.add(it)
                }
            },
            loudnessFactory = {
                FakeLoudnessEnhancer(throwOnRelease = IllegalStateException("le release boom")).also {
                    createdLoudness.add(it)
                }
            },
            bassBoostFactory = {
                FakeBassBoost(throwOnRelease = RuntimeException("bb release boom")).also {
                    createdBass.add(it)
                }
            },
            virtualizerFactory = {
                FakeVirtualizer(throwOnRelease = RuntimeException("virt release boom")).also {
                    createdVirts.add(it)
                }
            },
            reverbFactory = {
                FakePresetReverb(throwOnRelease = RuntimeException("rev release boom")).also {
                    createdReverbs.add(it)
                }
            }
        )
        val manager = AudioEffectsManager(factory)

        // Release before any attach is safe.
        manager.release()

        manager.attachSession(88)
        manager.release()
        // Calling release() repeatedly must not re-invoke release on already-cleared handles.
        manager.release()
        manager.release()

        assertEquals(1, createdEqs[0].releaseCount)
        assertEquals(1, createdLoudness[0].releaseCount)
        assertEquals(1, createdBass[0].releaseCount)
        assertEquals(1, createdVirts[0].releaseCount)
        assertEquals(1, createdReverbs[0].releaseCount)

        val capsAfterRelease = manager.buildCapabilitiesMap()
        assertFalse(capsAfterRelease["isHardwareSupported"] as Boolean)
        assertFalse(capsAfterRelease["hasProbedHardware"] as Boolean)

        // Re-attaching the exact same sessionId after release() creates fresh handles.
        val reattachedCaps = manager.attachSession(88)
        assertTrue(reattachedCaps["isHardwareSupported"] as Boolean)
        assertTrue(reattachedCaps["hasProbedHardware"] as Boolean)
        assertEquals(2, createdEqs.size)
    }

    @Test
    fun hasProbedHardwareIsFalseBeforeSessionTrueAfterAttachAndFalseAfterRelease() {
        val manager = AudioEffectsManager(FakeAudioEffectsFactory())

        // Cold start before any audio session attaches.
        val initialCaps = manager.buildCapabilitiesMap()
        assertFalse(initialCaps["hasProbedHardware"] as Boolean)
        assertFalse(initialCaps["isHardwareSupported"] as Boolean)
        assertEquals(-1, manager.activeSessionId)

        // Pre-session parameter mutations must still report hasProbedHardware = false
        // so Dart does not display a false "Hardware DSP Not Supported" banner.
        val preEqCaps = manager.setEqualizer(enabled = true, bands = listOf(1.0, 2.0, 0.0, -1.0, 1.5))
        assertFalse(preEqCaps["hasProbedHardware"] as Boolean)
        assertFalse(preEqCaps["isHardwareSupported"] as Boolean)

        val preEffectsCaps = manager.setEffects(
            enabled = true,
            bassBoostLevel = 0.5,
            virtualizerLevel = 0.3,
            reverbPreset = 2
        )
        assertFalse(preEffectsCaps["hasProbedHardware"] as Boolean)

        val preLoudnessCaps = manager.setLoudnessGain(enabled = true, targetGainDb = 4.0)
        assertFalse(preLoudnessCaps["hasProbedHardware"] as Boolean)

        // Non-positive session IDs do not count as probed.
        assertFalse(manager.attachSession(0)["hasProbedHardware"] as Boolean)
        assertFalse(manager.attachSession(-5)["hasProbedHardware"] as Boolean)
        assertEquals(-1, manager.activeSessionId)

        // Positive session ID probes hardware and flips hasProbedHardware to true.
        val attachedCaps = manager.attachSession(473)
        assertTrue(attachedCaps["hasProbedHardware"] as Boolean)
        assertTrue(attachedCaps["isHardwareSupported"] as Boolean)
        assertEquals(473, manager.activeSessionId)

        // Post-attach mutations keep hasProbedHardware = true.
        val postEqCaps = manager.setEqualizer(enabled = true, bands = listOf(0.0, 1.0, 2.0, 1.0, 0.0))
        assertTrue(postEqCaps["hasProbedHardware"] as Boolean)

        // Releasing clears currentSessionId and resets hasProbedHardware to false.
        manager.release()
        assertEquals(-1, manager.activeSessionId)
        assertFalse(manager.buildCapabilitiesMap()["hasProbedHardware"] as Boolean)
    }

    @Test
    fun hasProbedHardwareIsTrueWhenPositiveSessionProbesUnsupportedHardware() {
        val failingFactory = FakeAudioEffectsFactory(
            equalizerFactory = { throw UnsupportedOperationException("No EQ") },
            loudnessFactory = { throw UnsupportedOperationException("No Loudness") },
            bassBoostFactory = { throw UnsupportedOperationException("No BassBoost") },
            virtualizerFactory = { throw UnsupportedOperationException("No Virtualizer") },
            reverbFactory = { throw UnsupportedOperationException("No Reverb") }
        )
        val manager = AudioEffectsManager(failingFactory)

        // Before session -> not probed yet.
        assertFalse(manager.buildCapabilitiesMap()["hasProbedHardware"] as Boolean)

        // After positive session attaches and all constructors fail -> probed = true, supported = false.
        val caps = manager.attachSession(909)
        assertTrue(caps["hasProbedHardware"] as Boolean)
        assertFalse(caps["isHardwareSupported"] as Boolean)
        assertEquals(909, manager.activeSessionId)

        // After release -> probed resets back to false.
        manager.release()
        assertFalse(manager.buildCapabilitiesMap()["hasProbedHardware"] as Boolean)
    }
}
