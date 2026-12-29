package com.example.paws_music

import android.media.audiofx.BassBoost
import android.media.audiofx.Equalizer
import android.media.audiofx.LoudnessEnhancer
import android.media.audiofx.PresetReverb
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

/**
 * Manages hardware-backed Android AudioEffect instances (Equalizer,
 * LoudnessEnhancer, BassBoost, Virtualizer, and PresetReverb) bound safely
 * to ExoPlayer's active audioSessionId without crashing when sessionId is unset.
 */
class AudioEffectsManager {
    companion object {
        const val CHANNEL_NAME = "com.example.paws_music/audio_effects"

        internal fun normalizeEffectStrength(level: Double): Short =
            (level.coerceIn(0.0, 1.0) * 1000.0).roundToInt().coerceIn(0, 1000).toShort()

        internal fun clampReverbPreset(preset: Int): Int = preset.coerceIn(0, 6)

        internal fun interpolateBands(source: List<Double>, targetCount: Int): List<Double> {
            if (targetCount <= 0) return emptyList()
            if (source.isEmpty()) return List(targetCount) { 0.0 }
            if (source.size == targetCount) return source
            if (source.size == 1) return List(targetCount) { source[0] }
            if (targetCount == 1) return listOf(source.average())
            return List(targetCount) { i ->
                val pos = i.toDouble() * (source.size - 1) / (targetCount - 1)
                val low = pos.toInt().coerceIn(0, source.size - 1)
                val high = (low + 1).coerceIn(0, source.size - 1)
                val frac = pos - low
                source[low] + (source[high] - source[low]) * frac
            }
        }
    }

    private var equalizer: Equalizer? = null
    private var loudnessEnhancer: LoudnessEnhancer? = null
    private var bassBoost: BassBoost? = null

    // Retained for Android API < 34 compatibility; guarded by @Suppress("DEPRECATION").
    @Suppress("DEPRECATION")
    private var virtualizer: android.media.audiofx.Virtualizer? = null
    private var presetReverb: PresetReverb? = null

    private var equalizerSupported = false
    private var loudnessSupported = false
    private var bassBoostSupported = false
    private var virtualizerSupported = false
    private var reverbSupported = false
    private var currentSessionId = -1

    private var lastEnabled = true
    private var lastBassBoost = 0.0
    private var lastVirtualizer = 0.0
    private var lastReverbPreset = 0

    private var lastEqEnabled = false
    private var lastEqBands: List<Double> = emptyList()
    private var lastLoudnessEnabled = false
    private var lastLoudnessGainDb = 0.0

    fun register(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "attachSession" -> {
                        val sessionId = call.argument<Number>("audioSessionId")?.toInt() ?: 0
                        result.success(attachSession(sessionId))
                    }

                    "setEffects" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: true
                        val bass = call.argument<Number>("bassBoost")?.toDouble() ?: 0.0
                        val virt = call.argument<Number>("virtualizer")?.toDouble() ?: 0.0
                        val reverbPreset = call.argument<Number>("reverbPreset")?.toInt() ?: 0
                        result.success(setEffects(enabled, bass, virt, reverbPreset))
                    }

                    "setEqualizer" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        val rawBands = call.argument<List<*>>("bands") ?: emptyList<Any>()
                        val bands = rawBands.mapNotNull { (it as? Number)?.toDouble() }
                        result.success(setEqualizer(enabled, bands))
                    }

                    "setLoudnessGain" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        val gainDb = call.argument<Number>("targetGainDb")?.toDouble() ?: 0.0
                        result.success(setLoudnessGain(enabled, gainDb))
                    }

                    "release" -> {
                        release()
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun attachSession(audioSessionId: Int): Map<String, Any> {
        if (audioSessionId <= 0) {
            release()
            return buildCapabilitiesMap()
        }

        if (audioSessionId == currentSessionId &&
            (equalizer != null ||
                loudnessEnhancer != null ||
                bassBoost != null ||
                virtualizer != null ||
                presetReverb != null)
        ) {
            return buildCapabilitiesMap()
        }

        release()
        currentSessionId = audioSessionId

        try {
            val eq = Equalizer(0, audioSessionId)
            equalizer = eq
            equalizerSupported = eq.numberOfBands > 0
        } catch (_: Throwable) {
            equalizer = null
            equalizerSupported = false
        }

        try {
            val le = LoudnessEnhancer(audioSessionId)
            loudnessEnhancer = le
            loudnessSupported = true
        } catch (_: Throwable) {
            loudnessEnhancer = null
            loudnessSupported = false
        }

        try {
            val bb = BassBoost(0, audioSessionId)
            bassBoost = bb
            bassBoostSupported = bb.strengthSupported
        } catch (_: Throwable) {
            bassBoost = null
            bassBoostSupported = false
        }

        attachVirtualizer(audioSessionId)

        try {
            val rev = PresetReverb(0, audioSessionId)
            presetReverb = rev
            reverbSupported = true
        } catch (_: Throwable) {
            presetReverb = null
            reverbSupported = false
        }

        applyCurrentEffectParameters()
        return buildCapabilitiesMap()
    }

    private fun setEffects(
        enabled: Boolean,
        bassBoostLevel: Double,
        virtualizerLevel: Double,
        reverbPreset: Int
    ): Map<String, Any> {
        lastEnabled = enabled
        lastBassBoost = bassBoostLevel.coerceIn(0.0, 1.0)
        lastVirtualizer = virtualizerLevel.coerceIn(0.0, 1.0)
        lastReverbPreset = clampReverbPreset(reverbPreset)

        applyCurrentEffectParameters()
        return buildCapabilitiesMap()
    }

    private fun setEqualizer(
        enabled: Boolean,
        bands: List<Double>
    ): Map<String, Any> {
        lastEqEnabled = enabled
        lastEqBands = bands
        applyEqualizerParameters()
        return buildCapabilitiesMap()
    }

    private fun setLoudnessGain(
        enabled: Boolean,
        targetGainDb: Double
    ): Map<String, Any> {
        lastLoudnessEnabled = enabled
        lastLoudnessGainDb = if (targetGainDb.isFinite()) targetGainDb.coerceIn(0.0, 15.0) else 0.0
        applyLoudnessParameters()
        return buildCapabilitiesMap()
    }

    @Suppress("DEPRECATION")
    private fun attachVirtualizer(audioSessionId: Int) {
        try {
            val virt = android.media.audiofx.Virtualizer(0, audioSessionId)
            virtualizer = virt
            virtualizerSupported = virt.strengthSupported
        } catch (_: Throwable) {
            virtualizer = null
            virtualizerSupported = false
        }
    }

    @Suppress("DEPRECATION")
    private fun applyVirtualizerParameters() {
        val virt = virtualizer ?: return
        try {
            val shouldEnable = lastEnabled && lastVirtualizer > 0.0
            if (virtualizerSupported) {
                virt.setStrength(normalizeEffectStrength(lastVirtualizer))
            }
            virt.enabled = shouldEnable
        } catch (_: Throwable) {
            virtualizerSupported = false
        }
    }

    private fun applyEqualizerParameters() {
        val eq = equalizer ?: return
        try {
            val numBands = eq.numberOfBands.toInt()
            if (numBands <= 0) {
                equalizerSupported = false
                return
            }
            val range = eq.bandLevelRange
            val minMb = if (range != null && range.size >= 2) range[0].toInt() else -1500
            val maxMb = if (range != null && range.size >= 2) range[1].toInt() else 1500
            if (lastEqBands.isNotEmpty()) {
                val targetBands = interpolateBands(lastEqBands, numBands)
                for (i in 0 until numBands) {
                    val rawDb = targetBands[i]
                    val safeDb = if (rawDb.isFinite()) rawDb else 0.0
                    val targetMb = (safeDb * 100.0).roundToInt().coerceIn(minMb, maxMb).toShort()
                    eq.setBandLevel(i.toShort(), targetMb)
                }
            }
            eq.enabled = lastEqEnabled
        } catch (_: Throwable) {
            equalizerSupported = false
        }
    }

    private fun applyLoudnessParameters() {
        val le = loudnessEnhancer ?: return
        try {
            val safeGainDb = if (lastLoudnessGainDb.isFinite()) {
                lastLoudnessGainDb.coerceIn(0.0, 15.0)
            } else {
                0.0
            }
            val shouldEnable = lastLoudnessEnabled && safeGainDb > 0.05
            le.setTargetGain((safeGainDb * 100.0).roundToInt().coerceIn(0, 1500))
            le.enabled = shouldEnable
        } catch (_: Throwable) {
            loudnessSupported = false
        }
    }

    private fun applyCurrentEffectParameters() {
        applyEqualizerParameters()
        applyLoudnessParameters()

        val bb = bassBoost
        if (bb != null) {
            try {
                val shouldEnable = lastEnabled && lastBassBoost > 0.0
                if (bassBoostSupported) {
                    bb.setStrength(normalizeEffectStrength(lastBassBoost))
                }
                bb.enabled = shouldEnable
            } catch (_: Throwable) {
                bassBoostSupported = false
            }
        }

        applyVirtualizerParameters()

        val rev = presetReverb
        if (rev != null) {
            try {
                val shouldEnable = lastEnabled && lastReverbPreset > 0
                val preset = if (shouldEnable) {
                    lastReverbPreset.toShort()
                } else {
                    PresetReverb.PRESET_NONE
                }
                rev.preset = preset
                rev.enabled = shouldEnable
            } catch (_: Throwable) {
                reverbSupported = false
            }
        }
    }

    fun release() {
        try {
            equalizer?.release()
        } catch (_: Throwable) {
        }
        equalizer = null

        try {
            loudnessEnhancer?.release()
        } catch (_: Throwable) {
        }
        loudnessEnhancer = null

        try {
            bassBoost?.release()
        } catch (_: Throwable) {
        }
        bassBoost = null

        releaseVirtualizer()

        try {
            presetReverb?.release()
        } catch (_: Throwable) {
        }
        presetReverb = null

        equalizerSupported = false
        loudnessSupported = false
        bassBoostSupported = false
        virtualizerSupported = false
        reverbSupported = false
        currentSessionId = -1
    }

    @Suppress("DEPRECATION")
    private fun releaseVirtualizer() {
        try {
            virtualizer?.release()
        } catch (_: Throwable) {
        }
        virtualizer = null
    }

    private fun buildCapabilitiesMap(): Map<String, Any> {
        val map = mutableMapOf<String, Any>(
            "equalizerSupported" to equalizerSupported,
            "loudnessSupported" to loudnessSupported,
            "bassBoostSupported" to bassBoostSupported,
            "virtualizerSupported" to virtualizerSupported,
            "reverbSupported" to reverbSupported,
            "isHardwareSupported" to (
                equalizerSupported ||
                    loudnessSupported ||
                    bassBoostSupported ||
                    virtualizerSupported ||
                    reverbSupported
                )
        )
        val eq = equalizer
        if (eq != null && equalizerSupported) {
            try {
                val numBands = eq.numberOfBands.toInt()
                val range = eq.bandLevelRange
                if (numBands > 0 && range != null && range.size >= 2) {
                    val centerFreqs = (0 until numBands).map { i ->
                        eq.getCenterFreq(i.toShort()) / 1000.0
                    }
                    map["eqMinDecibels"] = range[0] / 100.0
                    map["eqMaxDecibels"] = range[1] / 100.0
                    map["eqCenterFrequenciesHz"] = centerFreqs
                }
            } catch (_: Throwable) {
            }
        }
        return map
    }
}
