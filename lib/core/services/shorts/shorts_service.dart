import 'dart:io';

import 'package:flutter/services.dart';

import '../../../models/short_video.dart';

/// Reads portrait videos from the device MediaStore via the native
/// media scanner channel (`scanDeviceVideos` in
/// PawsEngineServicesPlugin). Widget tests short-circuit to an empty
/// list so no platform channel is ever touched under `flutter test`.
class ShortsService {
  ShortsService({MethodChannel? channel})
      : _channel = channel ??
            const MethodChannel('com.example.paws_music/media_scanner');

  final MethodChannel _channel;

  static bool get isTestEnv =>
      Platform.environment.containsKey('FLUTTER_TEST');

  /// All portrait videos on the device, newest first (native order).
  /// Returns an empty list when permission is missing, the platform
  /// is unavailable, or anything goes wrong — the Shorts UI surfaces
  /// its empty state instead of crashing.
  Future<List<ShortVideoItem>> scanVerticalVideos() async {
    if (isTestEnv) return const [];
    try {
      final raw = await _channel.invokeListMethod<dynamic>('scanDeviceVideos');
      if (raw == null) return const [];
      final videos = raw
          .whereType<Map<dynamic, dynamic>>()
          .map(ShortVideoItem.fromMap)
          .where((v) => v.isPortrait && v.playableSource.isNotEmpty)
          .toList(growable: false);
      return videos;
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    } catch (_) {
      return const [];
    }
  }
}
