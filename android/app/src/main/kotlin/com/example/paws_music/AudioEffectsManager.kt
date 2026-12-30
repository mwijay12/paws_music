package com.example.paws_music

import android.media.audiofx.BassBoost
import android.media.audiofx.Equalizer
import android.media.audiofx.LoudnessEnhancer
import android.media.audiofx.PresetReverb
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

internal interface EqualizerHandle {
    val numberOfBands: Short
    val bandLevelRange: ShortArray?
    var enabled: Boolean
    fun setBandLevel(band: Short, level: Short)
    fun getCenterFreq(band: Short): Int
    fun release()
}

internal interface LoudnessEnhancerHandle {
    var enabled: Boolean
    fun setTargetGain(gainmB: Int)
    fun release()
}

internal interface BassBoostHandle {
    val strengthSupported: Boolean
    var enabled: Boolean
    fun setStrength(strength: Short)
    fun release()
}

internal interface VirtualizerHandle {
    val strengthSupported: Boolean
    var enabled: Boolean
    fun setStrength(strength: Short)
    fun release()
}

internal interface PresetReverbHandle {
    var preset: Short
    var enabled: Boolean
    fun release()
}

internal interface AudioEffectsFactory {
    fun createEqualizer(audioSessionId: Int): EqualizerHandle
    fun createLoudnessEnhancer(audioSessionId: Int): LoudnessEnhancerHandle
    fun createBassBoost(audioSessionId: Int): BassBoostHandle
    fun createVirtualizer(audioSessionId: Int): VirtualizerHandle
    fun createPresetReverb(audioSessionId: Int): PresetReverbHandle
}

private object AndroidAudioEffectsFactory : AudioEffectsFactory {
    override fun createEqualizer(audioSessionId: Int): EqualizerHandle {
        val delegate = Equalizer(0, audioSessionId)
        return object : EqualizerHandle {
            override val numberOfBands: Short
                get() = delegate.numberOfBands
            override val bandLevelRange: ShortArray?
                get() = delegate.bandLevelRange
            override var enabled: Boolean
                get() = delegate.enabled
                set(value) {
                    delegate.enabled = value
                }

            override fun setBandLevel(band: Short, level: Short) =
                delegate.setBandLevel(band, level)

            override fun getCenterFreq(band: Short): Int =
                delegate.getCenterFreq(band)

            override fun release() = delegate.release()
        }
    }

    override fun createLoudnessEnhancer(audioSessionId: Int): LoudnessEnhancerHandle {
        val delegate = LoudnessEnhancer(audioSessionId)
        return object : LoudnessEnhancerHandle {
            override var enabled: Boolean
                get() = delegate.enabled
                set(value) {
                    delegate.enabled = value
                }

            override fun setTargetGain(gainmB: Int) = delegate.setTargetGain(gainmB)

            override fun release() = delegate.release()
        }
    }

    override fun createBassBoost(audioSessionId: Int): BassBoostHandle {
        val delegate = BassBoost(0, audioSessionId)
        return object : BassBoostHandle {
            override val strengthSupported: Boolean
                get() = delegate.strengthSupported
            override var enabled: Boolean
                get() = delegate.enabled
                set(value) {
                    delegate.enabled = value
                }

            override fun setStrength(strength: Short) = delegate.setStrength(strength)

            override fun release() = delegate.release()
        }
    }

    @Suppress("DEPRECATION")
    override fun createVirtualizer(audioSessionId: Int): VirtualizerHandle {
        val delegate = android.media.audiofx.Virtualizer(0, audioSessionId)
        return object : VirtualizerHandle {
            override val strengthSupported: Boolean
                get() = delegate.strengthSupported
            override var enabled: Boolean
                get() = delegate.enabled
                set(value) {
                    delegate.enabled = value
                }

            override fun setStrength(strength: Short) = delegate.setStrength(strength)

            override fun release() = delegate.release()
        }
    }

    override fun createPresetReverb(audioSessionId: Int): PresetReverbHandle {
        val delegate = PresetReverb(0, audioSessionId)
        return object : PresetReverbHandle {
            override var preset: Short
                get() = delegate.preset
                set(value) {
                    delegate.preset = value
                }
            override var enabled: Boolean
                get() = delegate.enabled
                set(value) {
                    delegate.enabled = value
                }

            override fun release() = delegate.release()
        }
    }
}

/**
 * Manages hardware-backed Android AudioEffect instances (Equalizer,
 * LoudnessEnhancer, BassBoost, Virtualizer, and PresetReverb) bound safely
 * to ExoPlayer's active audioSessionId without crashing when sessionId is unset.
 */
class AudioEffectsManager internal constructor(
    private val factory: AudioEffectsFactory
) {
    constructor() : this(AndroidAudioEffectsFactory)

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

    private var equalizer: EqualizerHandle? = null
    private var loudnessEnhancer: LoudnessEnhancerHandle? = null
    private var bassBoost: BassBoostHandle? = null
    private var virtualizer: VirtualizerHandle? = null
    private var presetReverb: PresetReverbHandle? = null

    private var equalizerSupported = false
    private var loudnessSupported = false
    private var bassBoostSupported = false
    private var virtualizerSupported = false
    private var reverbSupported = false
    private var currentSessionId = -1
    private var channel: MethodChannel? = null

    internal val activeSessionId: Int
        get() = currentSessionId

    private var lastEnabled = true
    private var lastBassBoost = 0.0
    private var lastVirtualizer = 0.0
    private var lastReverbPreset = 0

    private var lastEqEnabled = false
    private var lastEqBands: List<Double> = emptyList()
    private var lastLoudnessEnabled = false
    private var lastLoudnessGainDb = 0.0

    fun register(flutterEngine: FlutterEngine) {
        register(flutterEngine.dartExecutor.binaryMessenger)
    }

    fun register(binaryMessenger: BinaryMessenger) {
        channel?.setMethodCallHandler(null)
        channel = MethodChannel(binaryMessenger, CHANNEL_NAME).also { ch ->
            ch.setMethodCallHandler { call, result ->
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
    }

    fun unregister() {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    internal fun attachSession(audioSessionId: Int): Map<String, Any> {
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
            val eq = factory.createEqualizer(audioSessionId)
            equalizer = eq
            equalizerSupported = eq.numberOfBands > 0
        } catch (_: Throwable) {
            equalizer = null
            equalizerSupported = false
        }

        try {
            val le = factory.createLoudnessEnhancer(audioSessionId)
            loudnessEnhancer = le
            loudnessSupported = true
        } catch (_: Throwable) {
            loudnessEnhancer = null
            loudnessSupported = false
        }

        try {
            val bb = factory.createBassBoost(audioSessionId)
            bassBoost = bb
            bassBoostSupported = bb.strengthSupported
        } catch (_: Throwable) {
            bassBoost = null
            bassBoostSupported = false
        }

        attachVirtualizer(audioSessionId)

        try {
            val rev = factory.createPresetReverb(audioSessionId)
            presetReverb = rev
            reverbSupported = true
        } catch (_: Throwable) {
            presetReverb = null
            reverbSupported = false
        }

        applyCurrentEffectParameters()
        return buildCapabilitiesMap()
    }

    internal fun setEffects(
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

    internal fun setEqualizer(
        enabled: Boolean,
        bands: List<Double>
    ): Map<String, Any> {
        lastEqEnabled = enabled
        lastEqBands = bands
        applyEqualizerParameters()
        return buildCapabilitiesMap()
    }

    internal fun setLoudnessGain(
        enabled: Boolean,
        targetGainDb: Double
    ): Map<String, Any> {
        lastLoudnessEnabled = enabled
        lastLoudnessGainDb = if (targetGainDb.isFinite()) targetGainDb.coerceIn(0.0, 15.0) else 0.0
        applyLoudnessParameters()
        return buildCapabilitiesMap()
    }

    private fun attachVirtualizer(audioSessionId: Int) {
        try {
            val virt = factory.createVirtualizer(audioSessionId)
            virtualizer = virt
            virtualizerSupported = virt.strengthSupported
        } catch (_: Throwable) {
            virtualizer = null
            virtualizerSupported = false
        }
    }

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

    private fun releaseVirtualizer() {
        try {
            virtualizer?.release()
        } catch (_: Throwable) {
        }
        virtualizer = null
    }

    internal fun buildCapabilitiesMap(): Map<String, Any> {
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
                ),
            "hasProbedHardware" to (currentSessionId > 0)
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
