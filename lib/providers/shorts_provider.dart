import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/services/shorts/shorts_service.dart';
import '../models/short_video.dart';

final shortsServiceProvider = Provider<ShortsService>((ref) {
  return ShortsService();
});

/// Portrait videos downloaded on this phone, for the Library Shorts
/// feed. Requests the videos permission first (best-effort — the
/// native scan returns empty when it is denied). Auto-disposed so
/// returning to Library re-scans and picks up newly added clips.
final shortsProvider = FutureProvider.autoDispose<List<ShortVideoItem>>(
  (ref) async {
    if (ShortsService.isTestEnv) return const [];
    try {
      await Permission.videos.request();
    } catch (_) {
      // Permission flow is best-effort; the scan degrades to empty.
    }
    return ref.read(shortsServiceProvider).scanVerticalVideos();
  },
);
