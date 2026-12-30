import 'package:flutter_test/flutter_test.dart';
import 'package:paws_music/core/services/audio/native_audio_effects_service.dart';

void main() {
  group('Phase 1.6 MediaSession regressions', () {
    test('M6 preserves an explicit pre-session hardware probe=false', () {
      final capabilities = AudioEffectsCapabilities.fromMap(
        const <String, Object>{
          'hasProbedHardware': false,
          'equalizerSupported': false,
          'bassBoostSupported': false,
          'virtualizerSupported': false,
          'reverbSupported': false,
          'isHardwareSupported': false,
        },
      );

      expect(capabilities.hasProbedHardware, isFalse);
      expect(capabilities.isHardwareSupported, isFalse);
    });

    test('M6 retains legacy probed default when key is absent', () {
      final capabilities = AudioEffectsCapabilities.fromMap(
        const <String, Object>{'equalizerSupported': false},
      );

      expect(capabilities.hasProbedHardware, isTrue);
    });

    test('M6 respects explicit probed=true after session attach', () {
      final capabilities = AudioEffectsCapabilities.fromMap(
        const <String, Object>{
          'hasProbedHardware': true,
          'equalizerSupported': true,
          'isHardwareSupported': true,
        },
      );

      expect(capabilities.hasProbedHardware, isTrue);
      expect(capabilities.equalizerSupported, isTrue);
    });
  });
}
