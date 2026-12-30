import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../models/song.dart';
import '../media/artwork_disk_cache.dart';

/// Result of resolving album artwork for an Android Media Notification /
/// MediaSession [MediaItem].
@immutable
class ResolvedNotificationArtwork {
  const ResolvedNotificationArtwork({
    this.artUri,
    this.extras = const <String, dynamic>{},
    this.isFallback = false,
  });

  final Uri? artUri;
  final Map<String, dynamic> extras;
  final bool isFallback;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ResolvedNotificationArtwork &&
          artUri == other.artUri &&
          isFallback == other.isFallback &&
          mapEquals(extras, other.extras);

  @override
  int get hashCode => Object.hash(artUri, isFallback, extras['loadThumbnailUri']);
}

class _CachedContentArtwork {
  const _CachedContentArtwork({
    required this.uri,
    this.localFilePath,
  });

  final Uri uri;
  final String? localFilePath;
}

/// Resolves local, `content://`, network (`http`/`https`), and bundled
/// fallback artwork for Media Notifications without blocking the UI thread or
/// re-downloading artwork already stored in [ArtworkDiskCache].
///
/// On Android, app-private artwork files are exposed to SystemUI
/// `MediaDataManager` via least-privilege `FileProvider` `content://` URIs
/// granted with `FLAG_GRANT_READ_URI_PERMISSION`, avoiding cross-UID
/// `FileNotFoundException` errors on Android 14+.
class NotificationArtworkResolver {
  NotificationArtworkResolver({
    ArtworkDiskCache? artworkDiskCache,
    Future<bool> Function(String uri)? contentUriChecker,
    Future<String?> Function(String uri, {int maxSizePx})?
        contentArtworkFileExtractor,
    Future<String?> Function(String filePath)? shareArtworkFileUri,
    Future<File> Function()? fallbackFileProvider,
    Future<Uint8List> Function()? assetBytesLoader,
    this.maxContentCacheEntries = 256,
    this.maxNotificationArtworkSizePx = 512,
    @visibleForTesting this.isAndroidOverride,
  })  : _diskCache = artworkDiskCache ?? ArtworkDiskCache.instance,
        _useLegacyContentUriCheckerOnly =
            contentUriChecker != null && contentArtworkFileExtractor == null,
        _hasCustomShareArtworkCallback = shareArtworkFileUri != null,
        _contentUriChecker = contentUriChecker ?? _defaultContentUriChecker,
        _contentArtworkFileExtractor =
            contentArtworkFileExtractor ?? _defaultContentArtworkFileExtractor,
        _shareArtworkFileUri =
            shareArtworkFileUri ?? _defaultShareArtworkFileUri,
        _fallbackFileProvider =
            fallbackFileProvider ?? _defaultFallbackFileProvider,
        _assetBytesLoader = assetBytesLoader ?? _defaultAssetBytesLoader;

  static const MethodChannel _channel =
      MethodChannel('com.example.paws_music/media_artwork');
  static const String fallbackAssetPath = 'assets/images/app_logo.png';
  static const String notificationArtworkDirName = 'notification_artwork';
  static const String fallbackFileName = 'notification_fallback_artwork.png';

  static final NotificationArtworkResolver instance =
      NotificationArtworkResolver();

  final ArtworkDiskCache _diskCache;
  final bool _useLegacyContentUriCheckerOnly;
  final bool _hasCustomShareArtworkCallback;
  @visibleForTesting
  final bool? isAndroidOverride;
  final Future<bool> Function(String uri) _contentUriChecker;
  final Future<String?> Function(String uri, {int maxSizePx})
      _contentArtworkFileExtractor;
  final Future<String?> Function(String filePath) _shareArtworkFileUri;
  final Future<File> Function() _fallbackFileProvider;
  final Future<Uint8List> Function() _assetBytesLoader;
  final int maxContentCacheEntries;
  final int maxNotificationArtworkSizePx;

  final Map<String, bool> _contentUriReadableCache = <String, bool>{};
  final Map<String, _CachedContentArtwork?> _contentArtworkFileCache =
      <String, _CachedContentArtwork?>{};
  final Map<String, Uri> _sharedFileUriCache = <String, Uri>{};
  Future<Uri?>? _fallbackFuture;
  Uri? _cachedFallbackUri;
  File? _cachedFallbackFile;

  bool get _isRunningOnAndroid =>
      isAndroidOverride ??
      (!Platform.environment.containsKey('FLUTTER_TEST') && Platform.isAndroid);

  bool get _shouldPreferContentUri =>
      _hasCustomShareArtworkCallback || _isRunningOnAndroid;

  static Future<bool> _defaultContentUriChecker(String uri) async {
    if (Platform.environment.containsKey('FLUTTER_TEST') || !Platform.isAndroid) {
      return true;
    }
    try {
      final result = await _channel.invokeMethod<bool>(
        'canOpenContentUri',
        <String, dynamic>{'uri': uri},
      );
      return result == true;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> _defaultContentArtworkFileExtractor(
    String uri, {
    int maxSizePx = 512,
  }) async {
    if (Platform.environment.containsKey('FLUTTER_TEST') || !Platform.isAndroid) {
      return null;
    }
    try {
      return await _channel.invokeMethod<String>(
        'extractNotificationArtworkFile',
        <String, dynamic>{
          'uri': uri,
          'maxSizePx': maxSizePx,
        },
      );
    } catch (_) {
      return null;
    }
  }

  static Future<String?> _defaultShareArtworkFileUri(String filePath) async {
    if (Platform.environment.containsKey('FLUTTER_TEST') || !Platform.isAndroid) {
      return null;
    }
    try {
      return await _channel.invokeMethod<String>(
        'shareNotificationArtworkFile',
        <String, dynamic>{'filePath': filePath},
      );
    } catch (_) {
      return null;
    }
  }

  static Future<File> _defaultFallbackFileProvider() async {
    final supportDir = await getApplicationSupportDirectory();
    return File(
      p.join(supportDir.path, notificationArtworkDirName, fallbackFileName),
    );
  }

  static Future<Uint8List> _defaultAssetBytesLoader() async {
    final data = await rootBundle.load(fallbackAssetPath);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  /// Clears cached readability/URI entries for [artworkPath] (e.g. after user
  /// edits tags or replaces custom artwork).
  void invalidate(String? artworkPath) {
    final trimmed = artworkPath?.trim();
    if (trimmed == null || trimmed.isEmpty) return;
    _contentUriReadableCache.remove(trimmed);
    final removedContent = _contentArtworkFileCache.remove(trimmed);
    if (removedContent?.localFilePath != null) {
      _sharedFileUriCache.remove(removedContent!.localFilePath);
    }
    if (ArtworkDiskCache.isNetworkUrl(trimmed)) {
      final cachedFile = _diskCache.getCachedFileIfPresent(trimmed);
      if (cachedFile != null) {
        _sharedFileUriCache.remove(cachedFile.path);
      }
    } else {
      final localPath = _extractLocalFilePath(trimmed);
      if (localPath != null && localPath.isNotEmpty) {
        _sharedFileUriCache.remove(localPath);
      }
    }
    _sharedFileUriCache.remove(trimmed);
  }

  /// Clears all cached `content://` readability decisions and fallback state.
  @visibleForTesting
  void clearCacheForTest() {
    _contentUriReadableCache.clear();
    _contentArtworkFileCache.clear();
    _sharedFileUriCache.clear();
    _fallbackFuture = null;
    _cachedFallbackUri = null;
    _cachedFallbackFile = null;
  }

  /// Fast synchronous resolution used immediately upon track switch so UI /
  /// MediaSession updates are never delayed by I/O.
  ResolvedNotificationArtwork? resolveCachedSync(Song song) {
    final raw = song.artworkPath?.trim();
    if (raw == null || raw.isEmpty) {
      if (_cachedFallbackUri != null) {
        return ResolvedNotificationArtwork(
          artUri: _cachedFallbackUri,
          isFallback: true,
        );
      }
      return null;
    }

    if (ArtworkDiskCache.isNetworkUrl(raw)) {
      final cachedFile = _diskCache.getCachedFileIfPresent(raw);
      if (cachedFile != null) {
        final sharedUri = _sharedFileUriCache[cachedFile.path];
        if (sharedUri != null) {
          return ResolvedNotificationArtwork(
            artUri: sharedUri,
            isFallback: false,
          );
        }
        // Defer until async resolve() converts app-private cached artwork to a
        // granted FileProvider content:// URI on Android.
        if (_shouldPreferContentUri) {
          return null;
        }
        return ResolvedNotificationArtwork(
          artUri: Uri.file(cachedFile.path),
          isFallback: false,
        );
      }
      return null;
    }

    if (_isContentUri(raw)) {
      if (_useLegacyContentUriCheckerOnly) {
        final cachedReadable = _contentUriReadableCache[raw];
        if (cachedReadable == true) {
          return ResolvedNotificationArtwork(
            artUri: Uri.parse(raw),
            extras: <String, dynamic>{'loadThumbnailUri': raw},
            isFallback: false,
          );
        }
        if (cachedReadable == false && _cachedFallbackUri != null) {
          return ResolvedNotificationArtwork(
            artUri: _cachedFallbackUri,
            isFallback: true,
          );
        }
        return null;
      }

      if (_contentArtworkFileCache.containsKey(raw)) {
        final cachedEntry = _contentArtworkFileCache[raw];
        if (cachedEntry != null) {
          return ResolvedNotificationArtwork(
            artUri: cachedEntry.uri,
            isFallback: false,
          );
        }
        if (_cachedFallbackUri != null) {
          return ResolvedNotificationArtwork(
            artUri: _cachedFallbackUri,
            isFallback: true,
          );
        }
      }
      return null;
    }

    final localPath = _extractLocalFilePath(raw);
    if (localPath != null && localPath.isNotEmpty) {
      final sharedUri = _sharedFileUriCache[localPath];
      if (sharedUri != null) {
        return ResolvedNotificationArtwork(
          artUri: sharedUri,
          isFallback: false,
        );
      }
    }

    return null;
  }

  /// Resolves the notification artwork for [song] off the UI thread, falling
  /// back to the bundled Pawse logo PNG whenever the source is missing, empty,
  /// unreadable, or fails to download.
  Future<ResolvedNotificationArtwork> resolve(Song song) async {
    final raw = song.artworkPath?.trim();
    if (raw == null || raw.isEmpty) {
      return resolveFallback();
    }

    if (ArtworkDiskCache.isNetworkUrl(raw)) {
      try {
        final file = await _diskCache.getOrFetch(raw);
        if (file != null && await file.exists() && await file.length() > 0) {
          final artUri = await _shareLocalFileUri(file);
          if (artUri != null) {
            return ResolvedNotificationArtwork(
              artUri: artUri,
              isFallback: false,
            );
          }
        }
      } catch (_) {}
      return resolveFallback();
    }

    if (_isContentUri(raw)) {
      if (_useLegacyContentUriCheckerOnly) {
        final readable = await _isContentUriReadable(raw);
        if (readable) {
          return ResolvedNotificationArtwork(
            artUri: Uri.parse(raw),
            extras: <String, dynamic>{'loadThumbnailUri': raw},
            isFallback: false,
          );
        }
        return resolveFallback();
      }

      final extractedUri = await _resolveContentArtworkFileUri(raw);
      if (extractedUri != null) {
        return ResolvedNotificationArtwork(
          artUri: extractedUri,
          isFallback: false,
        );
      }
      return resolveFallback();
    }

    final filePath = _extractLocalFilePath(raw);
    if (filePath != null && filePath.isNotEmpty) {
      try {
        final file = File(filePath);
        if (await file.exists() && await file.length() > 0) {
          final artUri = await _shareLocalFileUri(file);
          if (artUri != null) {
            return ResolvedNotificationArtwork(
              artUri: artUri,
              isFallback: false,
            );
          }
        }
      } catch (_) {}
    }

    return resolveFallback();
  }

  /// Materializes and returns a shareable `content://` (or `file://` off
  /// Android) URI pointing to the bundled Pawse artwork PNG so Android Media
  /// Notification & Lock Screen always show clean artwork even when a track
  /// has no embedded cover.
  Future<ResolvedNotificationArtwork> resolveFallback() async {
    final cachedUri = _cachedFallbackUri;
    final cachedFile = _cachedFallbackFile;
    if (cachedUri != null && cachedFile != null) {
      try {
        if (await cachedFile.exists() && await cachedFile.length() > 0) {
          return ResolvedNotificationArtwork(
            artUri: cachedUri,
            isFallback: true,
          );
        }
      } catch (_) {}
      _cachedFallbackUri = null;
      _cachedFallbackFile = null;
      _sharedFileUriCache.remove(cachedFile.path);
    }

    final pending = _fallbackFuture ??= _ensureFallbackFileUri();
    Uri? resolved;
    try {
      resolved = await pending;
    } finally {
      if (identical(_fallbackFuture, pending)) {
        _fallbackFuture = null;
      }
    }
    return ResolvedNotificationArtwork(
      artUri: resolved,
      isFallback: true,
    );
  }

  Future<Uri?> _ensureFallbackFileUri() async {
    try {
      final file = await _fallbackFileProvider();
      if (!await file.exists() || await file.length() <= 0) {
        final bytes = await _assetBytesLoader();
        if (bytes.isEmpty) return null;
        if (!await file.parent.exists()) {
          await file.parent.create(recursive: true);
        }
        await file.writeAsBytes(bytes, flush: true);
      }
      final uri = await _shareLocalFileUri(file);
      if (uri == null) return null;
      _cachedFallbackFile = file;
      _cachedFallbackUri = uri;
      return uri;
    } catch (_) {
      return null;
    }
  }

  Future<Uri?> _shareLocalFileUri(File file) async {
    final path = file.path;
    final cached = _sharedFileUriCache.remove(path);
    if (cached != null) {
      _sharedFileUriCache[path] = cached;
      return cached;
    }

    Uri? resolved;
    try {
      final shared = await _shareArtworkFileUri(path);
      final trimmed = shared?.trim();
      if (trimmed != null && _isContentUri(trimmed)) {
        final parsed = Uri.tryParse(trimmed);
        if (parsed != null && parsed.scheme.toLowerCase() == 'content') {
          resolved = parsed;
        }
      }
    } catch (_) {
      resolved = null;
    }

    if (resolved == null) {
      // On Android, never emit an unreadable app-private `/data/...` file:// URI
      // that causes SystemUI MediaDataManager FileNotFoundException across UIDs.
      if (_isRunningOnAndroid && isAndroidAppPrivatePath(path)) {
        return null;
      }
      resolved = Uri.file(path);
    }

    _cacheSharedFileUri(path, resolved);
    return resolved;
  }

  void _cacheSharedFileUri(String filePath, Uri uri) {
    _sharedFileUriCache.remove(filePath);
    _sharedFileUriCache[filePath] = uri;
    while (_sharedFileUriCache.length > maxContentCacheEntries) {
      _sharedFileUriCache.remove(_sharedFileUriCache.keys.first);
    }
  }

  Future<Uri?> _resolveContentArtworkFileUri(String uri) async {
    if (_contentArtworkFileCache.containsKey(uri)) {
      final cached = _contentArtworkFileCache.remove(uri);
      if (cached == null) {
        _contentArtworkFileCache[uri] = null;
        return null;
      }
      final localPath = cached.localFilePath;
      if (localPath == null) {
        _contentArtworkFileCache[uri] = cached;
        return cached.uri;
      }
      try {
        final file = File(localPath);
        if (await file.exists() && await file.length() > 0) {
          _contentArtworkFileCache[uri] = cached;
          return cached.uri;
        }
      } catch (_) {}
      _sharedFileUriCache.remove(localPath);
    }

    _CachedContentArtwork? resolvedEntry;
    try {
      final extracted = await _contentArtworkFileExtractor(
        uri,
        maxSizePx: maxNotificationArtworkSizePx,
      );
      final trimmed = extracted?.trim();
      if (trimmed != null && trimmed.isNotEmpty) {
        if (_isContentUri(trimmed)) {
          final parsed = Uri.tryParse(trimmed);
          if (parsed != null && parsed.scheme.toLowerCase() == 'content') {
            resolvedEntry = _CachedContentArtwork(uri: parsed);
          }
        } else {
          final localPath = _extractLocalFilePath(trimmed);
          if (localPath != null && localPath.isNotEmpty) {
            final file = File(localPath);
            if (await file.exists() && await file.length() > 0) {
              final sharedUri = await _shareLocalFileUri(file);
              if (sharedUri != null) {
                resolvedEntry = _CachedContentArtwork(
                  uri: sharedUri,
                  localFilePath: file.path,
                );
              }
            }
          }
        }
      }
    } catch (_) {
      resolvedEntry = null;
    }

    _contentArtworkFileCache[uri] = resolvedEntry;
    while (_contentArtworkFileCache.length > maxContentCacheEntries) {
      _contentArtworkFileCache.remove(_contentArtworkFileCache.keys.first);
    }
    return resolvedEntry?.uri;
  }

  Future<bool> _isContentUriReadable(String uri) async {
    final cached = _contentUriReadableCache.remove(uri);
    if (cached != null) {
      _contentUriReadableCache[uri] = cached;
      return cached;
    }
    var readable = false;
    try {
      readable = await _contentUriChecker(uri);
    } catch (_) {
      readable = false;
    }
    _contentUriReadableCache[uri] = readable;
    while (_contentUriReadableCache.length > maxContentCacheEntries) {
      _contentUriReadableCache.remove(_contentUriReadableCache.keys.first);
    }
    return readable;
  }

  static bool _isContentUri(String raw) =>
      raw.toLowerCase().startsWith('content://');

  @visibleForTesting
  static bool isAndroidAppPrivatePath(String filePath) {
    final normalized = filePath.replaceAll('\\', '/');
    return normalized.startsWith('/data/user/') ||
        normalized.startsWith('/data/data/');
  }

  static String? _extractLocalFilePath(String raw) {
    if (raw.toLowerCase().startsWith('file://')) {
      final parsed = Uri.tryParse(raw);
      if (parsed == null) return null;
      try {
        return parsed.toFilePath();
      } catch (_) {
        return null;
      }
    }
    if (raw.contains('://')) return null;
    return raw;
  }
}
