import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart' show SqliteException;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import 'app.dart';
import 'core/services/audio/paws_audio_handler.dart';
import 'core/services/diagnostics/crash_reporter.dart';
import 'core/services/music/music_library_service.dart';

/// Bounded Riverpod 3 retry policy:
/// - Never retries programming errors, DB/SQLite errors, permission/platform
///   failures, format errors, or local filesystem errors (so ErrorStateView
///   renders immediately instead of spinning on a skeleton for 38+ seconds).
/// - Retries transient network exceptions at most twice (300ms, 900ms).
Duration? pawsProviderRetry(int retryCount, Object error) {
  if (error is Error ||
      error is SqliteException ||
      error is FormatException ||
      error is FileSystemException ||
      error is PlatformException ||
      error is MusicLibraryException) {
    return null;
  }

  final isTransientNetwork = error is TimeoutException ||
      error is http.ClientException ||
      error is HandshakeException;
  if (!isTransientNetwork) {
    return null;
  }

  return switch (retryCount) {
    0 => const Duration(milliseconds: 300),
    1 => const Duration(milliseconds: 900),
    _ => null,
  };
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await CrashReporter.instance.install();

  // Performance: Limit image cache size to 100 images and 36MB to control PSS
  PaintingBinding.instance.imageCache.maximumSize = 100;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 36 << 20; // 36 MB

  await PawsMediaSessionService.init();

  runApp(
    const ProviderScope(
      retry: pawsProviderRetry,
      child: App(),
    ),
  );
}
