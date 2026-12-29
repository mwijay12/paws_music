import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Hardware DSP capabilities reported by Android's AudioEffectsManager.
@immutable
class AudioEffectsCapabilities {
  const AudioEffectsCapabilities({
    this.equalizerSupported = false,
    this.loudnessSupported = false,
    this.bassBoostSupported = false,
    this.virtualizerSupported = false,
    this.reverbSupported = false,
    this.isHardwareSupported = false,
    this.hasProbedHardware = false,
    this.eqMinDecibels,
    this.eqMaxDecibels,
    this.eqCenterFrequenciesHz = const [],
  });

  final bool equalizerSupported;
  final bool loudnessSupported;
  final bool bassBoostSupported;
  final bool virtualizerSupported;
  final bool reverbSupported;
  final bool isHardwareSupported;
  final bool hasProbedHardware;
  final double? eqMinDecibels;
  final double? eqMaxDecibels;
  final List<double> eqCenterFrequenciesHz;

  factory AudioEffectsCapabilities.fromMap(
    Map<dynamic, dynamic>? map, {
    bool hasProbedHardware = true,
  }) {
    if (map == null) {
      return AudioEffectsCapabilities(hasProbedHardware: hasProbedHardware);
    }
    final eq = map['equalizerSupported'] as bool? ?? false;
    final loudness = map['loudnessSupported'] as bool? ?? false;
    final bass = map['bassBoostSupported'] as bool? ?? false;
    final virt = map['virtualizerSupported'] as bool? ?? false;
    final rev = map['reverbSupported'] as bool? ?? false;
    final any = map['isHardwareSupported'] as bool? ??
        (eq || loudness || bass || virt || rev);
    final rawMinDb = map['eqMinDecibels'];
    final rawMaxDb = map['eqMaxDecibels'];
    final rawFreqs = map['eqCenterFrequenciesHz'];
    final freqs = rawFreqs is List
        ? rawFreqs
            .whereType<num>()
            .map((e) => e.toDouble())
            .toList(growable: false)
        : const <double>[];
    return AudioEffectsCapabilities(
      equalizerSupported: eq,
      loudnessSupported: loudness,
      bassBoostSupported: bass,
      virtualizerSupported: virt,
      reverbSupported: rev,
      isHardwareSupported: any,
      hasProbedHardware: hasProbedHardware,
      eqMinDecibels: rawMinDb is num ? rawMinDb.toDouble() : null,
      eqMaxDecibels: rawMaxDb is num ? rawMaxDb.toDouble() : null,
      eqCenterFrequenciesHz: freqs,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is AudioEffectsCapabilities &&
        other.equalizerSupported == equalizerSupported &&
        other.loudnessSupported == loudnessSupported &&
        other.bassBoostSupported == bassBoostSupported &&
        other.virtualizerSupported == virtualizerSupported &&
        other.reverbSupported == reverbSupported &&
        other.isHardwareSupported == isHardwareSupported &&
        other.hasProbedHardware == hasProbedHardware &&
        other.eqMinDecibels == eqMinDecibels &&
        other.eqMaxDecibels == eqMaxDecibels &&
        listEquals(other.eqCenterFrequenciesHz, eqCenterFrequenciesHz);
  }

  @override
  int get hashCode => Object.hash(
        equalizerSupported,
        loudnessSupported,
        bassBoostSupported,
        virtualizerSupported,
        reverbSupported,
        isHardwareSupported,
        hasProbedHardware,
        eqMinDecibels,
        eqMaxDecibels,
        Object.hashAll(eqCenterFrequenciesHz),
      );
}

/// Combined DSP status across AndroidEqualizer and native AudioEffect APIs.
@immutable
class AudioEffectsStatus {
  const AudioEffectsStatus({
    this.equalizerSupported = true,
    this.bassBoostSupported = true,
    this.virtualizerSupported = true,
    this.reverbSupported = true,
    this.isHardwareSupported = true,
    this.hasProbedHardware = false,
  });

  final bool equalizerSupported;
  final bool bassBoostSupported;
  final bool virtualizerSupported;
  final bool reverbSupported;
  final bool isHardwareSupported;
  final bool hasProbedHardware;

  @override
  bool operator ==(Object other) {
    return other is AudioEffectsStatus &&
        other.equalizerSupported == equalizerSupported &&
        other.bassBoostSupported == bassBoostSupported &&
        other.virtualizerSupported == virtualizerSupported &&
        other.reverbSupported == reverbSupported &&
        other.isHardwareSupported == isHardwareSupported &&
        other.hasProbedHardware == hasProbedHardware;
  }

  @override
  int get hashCode => Object.hash(
        equalizerSupported,
        bassBoostSupported,
        virtualizerSupported,
        reverbSupported,
        isHardwareSupported,
        hasProbedHardware,
      );
}

/// Injectable delegate for native Android DSP effects so unit tests can mock
/// or intercept calls without triggering [MissingPluginException].
abstract class NativeAudioEffectsDelegate {
  Future<AudioEffectsCapabilities> attachSession(int audioSessionId);

  Future<AudioEffectsCapabilities> setEffects({
    required bool enabled,
    required double bassBoost,
    required double virtualizer,
    required int reverbPreset,
  });

  Future<AudioEffectsCapabilities> setEqualizer({
    required bool enabled,
    required List<double> bands,
  });

  Future<AudioEffectsCapabilities> setLoudnessGain({
    required bool enabled,
    required double targetGainDb,
  });

  Future<void> release();
}

class _MethodChannelAudioEffectsDelegate implements NativeAudioEffectsDelegate {
  static const MethodChannel _channel =
      MethodChannel('com.example.paws_music/audio_effects');

  @override
  Future<AudioEffectsCapabilities> attachSession(int audioSessionId) async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'attachSession',
        <String, dynamic>{'audioSessionId': audioSessionId},
      );
      return AudioEffectsCapabilities.fromMap(result);
    } on MissingPluginException {
      return const AudioEffectsCapabilities();
    } on PlatformException {
      return const AudioEffectsCapabilities(hasProbedHardware: true);
    }
  }

  @override
  Future<AudioEffectsCapabilities> setEffects({
    required bool enabled,
    required double bassBoost,
    required double virtualizer,
    required int reverbPreset,
  }) async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'setEffects',
        <String, dynamic>{
          'enabled': enabled,
          'bassBoost': bassBoost,
          'virtualizer': virtualizer,
          'reverbPreset': reverbPreset,
        },
      );
      return AudioEffectsCapabilities.fromMap(result);
    } on MissingPluginException {
      return const AudioEffectsCapabilities();
    } on PlatformException {
      return const AudioEffectsCapabilities(hasProbedHardware: true);
    }
  }

  @override
  Future<AudioEffectsCapabilities> setEqualizer({
    required bool enabled,
    required List<double> bands,
  }) async {
    try {
      final result = await _channel.invokeMethod<dynamic>(
        'setEqualizer',
        <String, dynamic>{
          'enabled': enabled,
          'bands': bands,
        },
      );
      if (result is Map) {
        return AudioEffectsCapabilities.fromMap(result);
      }
      return const AudioEffectsCapabilities();
    } on MissingPluginException {
      return const AudioEffectsCapabilities();
    } on PlatformException {
      return const AudioEffectsCapabilities(hasProbedHardware: true);
    }
  }

  @override
  Future<AudioEffectsCapabilities> setLoudnessGain({
    required bool enabled,
    required double targetGainDb,
  }) async {
    try {
      final result = await _channel.invokeMethod<dynamic>(
        'setLoudnessGain',
        <String, dynamic>{
          'enabled': enabled,
          'targetGainDb': targetGainDb,
        },
      );
      if (result is Map) {
        return AudioEffectsCapabilities.fromMap(result);
      }
      return const AudioEffectsCapabilities();
    } on MissingPluginException {
      return const AudioEffectsCapabilities();
    } on PlatformException {
      return const AudioEffectsCapabilities(hasProbedHardware: true);
    }
  }

  @override
  Future<void> release() async {
    try {
      await _channel.invokeMethod<void>('release');
    } on MissingPluginException {
      // Safe no-op when channel is unavailable (e.g. unit tests / non-Android).
    } on PlatformException {
      // Ignore release errors during teardown.
    }
  }
}

/// Service bridging Dart EqualizerState to Android's native BassBoost,
/// Virtualizer, and PresetReverb AudioEffect APIs.
class NativeAudioEffectsService {
  NativeAudioEffectsService({NativeAudioEffectsDelegate? delegate})
      : _delegate = delegate ?? _MethodChannelAudioEffectsDelegate();

  static final NativeAudioEffectsService instance = NativeAudioEffectsService();

  NativeAudioEffectsDelegate _delegate;
  AudioEffectsCapabilities _lastCapabilities = const AudioEffectsCapabilities();

  AudioEffectsCapabilities get lastCapabilities => _lastCapabilities;

  bool get _supportsChannelCalls =>
      (!kIsWeb && Platform.isAndroid) ||
      Platform.environment.containsKey('FLUTTER_TEST');

  /// Replaces the underlying delegate for unit testing; pass `null` to restore
  /// the default [MethodChannel] delegate.
  void setDelegateForTesting(NativeAudioEffectsDelegate? delegate) {
    _delegate = delegate ?? _MethodChannelAudioEffectsDelegate();
    _lastCapabilities = const AudioEffectsCapabilities();
  }

  Future<AudioEffectsCapabilities> attachSession(int audioSessionId) async {
    if (audioSessionId <= 0 || !_supportsChannelCalls) {
      return _lastCapabilities;
    }
    _lastCapabilities = await _delegate.attachSession(audioSessionId);
    return _lastCapabilities;
  }

  Future<AudioEffectsCapabilities> setEffects({
    required bool enabled,
    required double bassBoost,
    required double virtualizer,
    required int reverbPreset,
  }) async {
    if (!_supportsChannelCalls) {
      return _lastCapabilities;
    }
    final safeBass = bassBoost.isFinite ? bassBoost.clamp(0.0, 1.0) : 0.0;
    final safeVirt = virtualizer.isFinite ? virtualizer.clamp(0.0, 1.0) : 0.0;
    final safeReverb = reverbPreset.clamp(0, 6);
    _lastCapabilities = await _delegate.setEffects(
      enabled: enabled,
      bassBoost: safeBass,
      virtualizer: safeVirt,
      reverbPreset: safeReverb,
    );
    return _lastCapabilities;
  }

  Future<AudioEffectsCapabilities> setEqualizer({
    required bool enabled,
    required List<double> bands,
  }) async {
    if (!_supportsChannelCalls) {
      return _lastCapabilities;
    }
    final safeBands = bands
        .map((b) => b.isFinite ? b.clamp(-15.0, 15.0).toDouble() : 0.0)
        .toList(growable: false);
    _lastCapabilities = await _delegate.setEqualizer(
      enabled: enabled,
      bands: safeBands,
    );
    return _lastCapabilities;
  }

  Future<AudioEffectsCapabilities> setLoudnessGain({
    required bool enabled,
    required double targetGainDb,
  }) async {
    if (!_supportsChannelCalls) {
      return _lastCapabilities;
    }
    final safeGain =
        targetGainDb.isFinite ? targetGainDb.clamp(0.0, 15.0).toDouble() : 0.0;
    _lastCapabilities = await _delegate.setLoudnessGain(
      enabled: enabled,
      targetGainDb: safeGain,
    );
    return _lastCapabilities;
  }

  Future<void> release() async {
    if (!_supportsChannelCalls) return;
    await _delegate.release();
    _lastCapabilities = const AudioEffectsCapabilities();
  }
}
