import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../diagnostics/app_logger.dart';
import 'youtube_music_service.dart';

typedef StreamRefreshCallback = Future<ResolvedAudioStream?> Function(String key);
typedef FailoverUrlResolver = String? Function(String url);
typedef UpstreamUriMapper = Uri Function(Uri upstreamUri);

class _RegisteredStreamEntry {
  const _RegisteredStreamEntry({
    required this.stream,
    required this.registrationId,
    this.onRefreshStream,
  });

  final ResolvedAudioStream stream;
  final int registrationId;
  final StreamRefreshCallback? onRefreshStream;
}

class _ActiveProxyRequest {
  bool aborted = false;
  HttpClientRequest? _currentUpstreamRequest;
  final List<VoidCallback> _abortListeners = [];

  void attachRequest(HttpClientRequest req) {
    if (aborted) {
      try {
        req.abort();
      } catch (_) {}
      return;
    }
    _currentUpstreamRequest = req;
  }

  void detachRequest(HttpClientRequest req) {
    if (identical(_currentUpstreamRequest, req)) {
      _currentUpstreamRequest = null;
    }
  }

  void onAbort(VoidCallback listener) {
    if (aborted) {
      try {
        listener();
      } catch (_) {}
      return;
    }
    _abortListeners.add(listener);
  }

  void abort() {
    if (aborted) return;
    aborted = true;
    final req = _currentUpstreamRequest;
    _currentUpstreamRequest = null;
    if (req != null) {
      try {
        req.abort();
      } catch (_) {}
    }
    final listeners = List<VoidCallback>.from(_abortListeners);
    _abortListeners.clear();
    for (final listener in listeners) {
      try {
        listener();
      } catch (_) {}
    }
  }
}

/// Local loopback HTTP proxy that translates ExoPlayer unbounded or large
/// requests into bounded Range-chunk requests accepted by YouTube CDN streams.
class YouTubeStreamProxy {
  YouTubeStreamProxy({
    this.chunkSizeBytes = 256 * 1024,
    this.firstChunkSizeBytes = 64 * 1024,
    this.maxChunkRetries = 2,
    this.retryBaseDelay = const Duration(milliseconds: 250),
    this.chunkReadTimeout = const Duration(seconds: 20),
    this.chunkWriteTimeout = const Duration(seconds: 20),
    this.upstreamRequestTimeout = const Duration(seconds: 15),
    this.failoverUrlResolver = computeSecondHostUrl,
    this.upstreamUriMapper,
  }) : _sessionToken = _generateSessionToken();

  static final YouTubeStreamProxy instance = YouTubeStreamProxy();

  static const int maxRegisteredStreams = 16;
  static final RegExp _clusterPattern = RegExp(r'^sn-[A-Za-z0-9-]+$');
  static final RegExp _fvipPattern = RegExp(r'^[0-9]+$');

  /// Computes a secondary `.googlevideo.com` CDN host URL from the `mn`
  /// cluster pair and `fvip` parameter (in either query params or `/mn/<v>/`
  /// and `/fvip/<v>/` path segments).
  ///
  /// Returns `null` when [url] is not a `.googlevideo.com` URL, lacks valid
  /// secondary `mn`/`fvip` values, or is already targeting the computed host.
  static String? computeSecondHostUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return null;
    final currentHost = uri.host.toLowerCase();
    if (!currentHost.endsWith('.googlevideo.com')) return null;

    final rawMn = _extractQueryOrPathParam(uri, 'mn');
    if (rawMn == null || rawMn.isEmpty) return null;
    final normalizedMn = rawMn.replaceAll('%2C', ',').replaceAll('%2c', ',');
    final mnParts = normalizedMn.split(',');
    if (mnParts.length < 2) return null;
    final cluster = mnParts[1].trim();
    if (!_clusterPattern.hasMatch(cluster)) return null;

    final fvip = _extractQueryOrPathParam(uri, 'fvip');
    if (fvip == null || !_fvipPattern.hasMatch(fvip)) return null;

    final secondHost = 'rr$fvip---$cluster.googlevideo.com';
    if (secondHost.toLowerCase() == currentHost) return null;

    return uri.replace(host: secondHost).toString();
  }

  static String? _extractQueryOrPathParam(Uri uri, String name) {
    final fromQuery = uri.queryParameters[name]?.trim();
    if (fromQuery != null && fromQuery.isNotEmpty) {
      return fromQuery;
    }
    final segments = uri.pathSegments;
    for (var i = 0; i < segments.length - 1; i++) {
      if (segments[i] == name) {
        final value = segments[i + 1].trim();
        if (value.isNotEmpty) return value;
      }
    }
    return null;
  }

  static ResolvedAudioStream _withStreamUrl(
    ResolvedAudioStream stream,
    String newUrl,
  ) {
    return ResolvedAudioStream(
      url: newUrl,
      format: stream.format,
      bitrateKbps: stream.bitrateKbps,
      headers: stream.headers,
      contentLength: stream.contentLength,
      mimeType: stream.mimeType,
      requiresProxy: stream.requiresProxy,
      loudnessDb: stream.loudnessDb,
      expiresAt: stream.expiresAt,
    );
  }

  @visibleForTesting
  static String redactSensitiveParams(String input) {
    return AppLogger.scrub(input);
  }

  static String _generateSessionToken() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  static bool _constantTimeEquals(String? a, String b) {
    if (a == null || a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < b.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  final int chunkSizeBytes;
  final int firstChunkSizeBytes;
  final int maxChunkRetries;
  final Duration retryBaseDelay;
  final Duration chunkReadTimeout;
  final Duration chunkWriteTimeout;
  final Duration upstreamRequestTimeout;
  final FailoverUrlResolver failoverUrlResolver;
  final UpstreamUriMapper? upstreamUriMapper;
  final String _sessionToken;

  final Map<String, _RegisteredStreamEntry> _streams = {};
  final Map<String, Set<_ActiveProxyRequest>> _activeRequestsByKey = {};
  final Map<String, ({int registrationId, Future<_RegisteredStreamEntry?> future})>
      _inflightRefreshes = {};
  HttpServer? _server;
  Future<void>? _startFuture;
  HttpClient? _client;
  int _registrationSeq = 0;

  bool get isRunning => _server != null;
  int? get port => _server?.port;
  int get registeredStreamCount => _streams.length;
  @visibleForTesting
  String get sessionTokenForTest => _sessionToken;
  @visibleForTesting
  bool hasRegisteredStreamForTest(String key) => _streams.containsKey(key);
  @visibleForTesting
  int get activeRequestCountForTest => _activeRequestsByKey.values
      .fold<int>(0, (sum, set) => sum + set.length);
  @visibleForTesting
  int activeRequestCountForKeyForTest(String key) =>
      _activeRequestsByKey[key]?.length ?? 0;

  void _abortActiveRequestsForKey(String key) {
    final active = _activeRequestsByKey.remove(key);
    if (active == null || active.isEmpty) return;
    for (final req in List<_ActiveProxyRequest>.from(active)) {
      req.abort();
    }
  }

  /// Unregisters [key], cancels any coalesced refresh state for it, and aborts
  /// all in-flight upstream requests currently serving [key].
  void unregisterStream(String key) {
    _streams.remove(key);
    _inflightRefreshes.remove(key);
    _abortActiveRequestsForKey(key);
  }

  void clearAllStreams() {
    _streams.clear();
    _inflightRefreshes.clear();
    final keys = List<String>.from(_activeRequestsByKey.keys);
    for (final key in keys) {
      _abortActiveRequestsForKey(key);
    }
    _activeRequestsByKey.clear();
  }

  /// Closes and recreates the upstream [HttpClient] pool so stale keep-alive
  /// sockets are discarded cleanly after network transitions (e.g. Wi-Fi <->
  /// cellular). Registered streams remain active for immediate recovery.
  void resetConnections() {
    final previousClient = _client;
    if (previousClient == null) return;
    _client = HttpClient()
      ..autoUncompress = false
      ..connectionTimeout = upstreamRequestTimeout;
    previousClient.close(force: true);
    AppLogger.instance.debug(
      'Reset upstream HTTP connection pool',
      tag: 'YTM-Proxy',
    );
  }

  Future<void> ensureStarted() {
    if (_server != null) return Future.value();
    return _startFuture ??= _start().catchError((Object e) {
      _startFuture = null;
      throw e;
    });
  }

  Future<void> _start() async {
    _client ??= HttpClient()
      ..autoUncompress = false
      ..connectionTimeout = upstreamRequestTimeout;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    unawaited(server.forEach(_handleRequest));
    AppLogger.instance.debug(
      'Listening on 127.0.0.1:${server.port}',
      tag: 'YTM-Proxy',
    );
  }

  /// Registers [stream] under [key] and returns its authenticated loopback URI.
  Future<Uri> registerStream({
    required String key,
    required ResolvedAudioStream stream,
    StreamRefreshCallback? onRefreshStream,
  }) async {
    await ensureStarted();
    _registrationSeq++;
    final regId = _registrationSeq;
    _streams.remove(key);
    _inflightRefreshes.remove(key);
    _streams[key] = _RegisteredStreamEntry(
      stream: stream,
      registrationId: regId,
      onRefreshStream: onRefreshStream,
    );
    while (_streams.length > maxRegisteredStreams) {
      final evictedKey = _streams.keys.first;
      unregisterStream(evictedKey);
    }
    return Uri.http(
      '127.0.0.1:${_server!.port}',
      '/stream/${Uri.encodeComponent(key)}',
      {
        'v': '$regId',
        'token': _sessionToken,
      },
    );
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    var headersSent = false;
    var forceDestroyOnClose = false;
    String? trackedKey;
    _ActiveProxyRequest? activeReq;
    try {
      final path = request.uri.path;
      if (!path.startsWith('/stream/')) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final requestToken = request.uri.queryParameters['token'];
      if (!_constantTimeEquals(requestToken, _sessionToken)) {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }

      final String key;
      try {
        key = Uri.decodeComponent(path.substring('/stream/'.length));
      } on ArgumentError {
        response.statusCode = HttpStatus.badRequest;
        await response.close();
        return;
      } on FormatException {
        response.statusCode = HttpStatus.badRequest;
        await response.close();
        return;
      }

      final initialEntry = _streams[key];
      if (initialEntry == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      var activeEntry = initialEntry;
      var stream = activeEntry.stream;

      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }

      trackedKey = key;
      activeReq = _ActiveProxyRequest();
      _activeRequestsByKey
          .putIfAbsent(key, () => <_ActiveProxyRequest>{})
          .add(activeReq);

      var clientDisconnected = false;
      activeReq.onAbort(() {
        clientDisconnected = true;
        forceDestroyOnClose = true;
      });
      unawaited(
        response.done.then(
          (_) {
            clientDisconnected = true;
          },
          onError: (_) {
            clientDisconnected = true;
          },
        ),
      );

      void applyFailoverUrl(String failoverUrl) {
        if (failoverUrl == stream.url) return;
        stream = _withStreamUrl(stream, failoverUrl);
        final updatedEntry = _RegisteredStreamEntry(
          stream: stream,
          registrationId: activeEntry.registrationId,
          onRefreshStream: activeEntry.onRefreshStream,
        );
        activeEntry = updatedEntry;
        final live = _streams[key];
        if (live != null && live.registrationId == activeEntry.registrationId) {
          _streams[key] = updatedEntry;
        }
      }

      var totalLength = await _resolveTotalLength(
        stream,
        onFailoverUrl: applyFailoverUrl,
        activeRequest: activeReq,
      );
      if (clientDisconnected || activeReq.aborted) {
        await _closeResponseSafely(response, forceDestroy: true);
        return;
      }
      if ((totalLength == null || totalLength <= 0) &&
          activeEntry.onRefreshStream != null) {
        final refreshed = await _tryRefreshStream(key, activeEntry);
        if (clientDisconnected || activeReq.aborted) {
          await _closeResponseSafely(response, forceDestroy: true);
          return;
        }
        if (refreshed != null) {
          stream = refreshed.stream;
          activeEntry = refreshed;
          totalLength = await _resolveTotalLength(
            stream,
            onFailoverUrl: applyFailoverUrl,
            activeRequest: activeReq,
          );
        }
      }
      if (clientDisconnected || activeReq.aborted) {
        await _closeResponseSafely(response, forceDestroy: true);
        return;
      }
      if (totalLength == null || totalLength <= 0) {
        response.statusCode = HttpStatus.badGateway;
        await response.close();
        return;
      }

      final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      final parsedRange = _parseRangeHeader(rangeHeader, totalLength);
      if (parsedRange == null) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$totalLength');
        await response.close();
        return;
      }

      final start = parsedRange.start;
      final end = parsedRange.end;
      final isPartial = rangeHeader != null;
      final contentLength = end - start + 1;

      if (request.method == 'HEAD') {
        _writeSuccessHeaders(
          response,
          stream: stream,
          start: start,
          end: end,
          totalLength: totalLength,
          contentLength: contentLength,
          isPartial: isPartial,
        );
        await response.close();
        return;
      }

      // Fetch first chunk before committing response headers so an expired/403
      // upstream URL surfaces cleanly as HTTP 502 to ExoPlayer.
      var cursor = start;
      var activeChunkSize = chunkSizeBytes;
      var chunkRetries = 0;
      var refreshedForRange = false;

      while (cursor <= end && !clientDisconnected && !activeReq.aborted) {
        final isFirstChunkFromZero =
            start == 0 && cursor == 0 && firstChunkSizeBytes > 0;
        final effectiveChunkSize = isFirstChunkFromZero
            ? min(firstChunkSizeBytes, activeChunkSize)
            : activeChunkSize;
        final chunkEnd = min(cursor + effectiveChunkSize - 1, end);
        final upRes = await _fetchUpstreamRange(
          stream,
          cursor,
          chunkEnd,
          onFailoverUrl: applyFailoverUrl,
          activeRequest: activeReq,
        );
        if (clientDisconnected || activeReq.aborted) {
          if (upRes != null) {
            await _abortResponseBody(upRes);
          }
          break;
        }
        if (upRes == null ||
            (upRes.statusCode != HttpStatus.partialContent &&
                upRes.statusCode != HttpStatus.ok)) {
          final status = upRes?.statusCode;
          final retryAfterHeader = upRes?.headers.value(HttpHeaders.retryAfterHeader);
          if (upRes != null) {
            await _abortResponseBody(upRes);
          }

          if ((status == HttpStatus.forbidden || status == HttpStatus.gone) &&
              activeChunkSize > 65536) {
            activeChunkSize = max(65536, activeChunkSize ~/ 2);
            continue;
          }

          if ((status == HttpStatus.forbidden || status == HttpStatus.gone) &&
              activeEntry.onRefreshStream != null &&
              !refreshedForRange) {
            refreshedForRange = true;
            final refreshed = await _tryRefreshStream(key, activeEntry);
            if (clientDisconnected || activeReq.aborted) {
              break;
            }
            if (refreshed != null) {
              if (headersSent) {
                final mimeChanged = refreshed.stream.mimeType
                        .trim()
                        .toLowerCase() !=
                    stream.mimeType.trim().toLowerCase();
                final lengthChanged = refreshed.stream.contentLength > 0 &&
                    refreshed.stream.contentLength != totalLength;
                if (mimeChanged || lengthChanged) {
                  AppLogger.instance.warn(
                    'Aborting mid-stream refresh for $key due to framing mismatch '
                    '(mime: ${stream.mimeType} -> ${refreshed.stream.mimeType}, '
                    'len: $totalLength -> ${refreshed.stream.contentLength})',
                    tag: 'YTM-Proxy',
                  );
                  await _closeResponseSafely(response, forceDestroy: true);
                  return;
                }
              }
              activeEntry = refreshed;
              stream = refreshed.stream;
              continue;
            }
          }

          final isRetryableFailure = upRes == null ||
              status == 429 ||
              (status != null && status >= 500 && status < 600);
          if (isRetryableFailure &&
              chunkRetries < maxChunkRetries &&
              !clientDisconnected &&
              !activeReq.aborted) {
            final delay = _computeRetryDelay(chunkRetries, retryAfterHeader);
            chunkRetries++;
            AppLogger.instance.warn(
              'Retrying chunk [$cursor-$chunkEnd] (attempt $chunkRetries/$maxChunkRetries, status=$status)',
              tag: 'YTM-Proxy',
            );
            if (delay > Duration.zero) {
              await Future<void>.delayed(delay);
            }
            continue;
          }

          AppLogger.instance.warn(
            'Upstream failed ($status) for $key [$cursor-$chunkEnd]',
            tag: 'YTM-Proxy',
          );
          if (!headersSent) {
            response.statusCode = HttpStatus.badGateway;
            await response.close();
          } else {
            await _closeResponseSafely(response, forceDestroy: true);
          }
          return;
        }

        if (headersSent && upRes.statusCode == HttpStatus.partialContent) {
          final crTotal = _parseTotalFromContentRange(
            upRes.headers.value(HttpHeaders.contentRangeHeader),
          );
          if (crTotal != null && crTotal != totalLength) {
            await _abortResponseBody(upRes);
            AppLogger.instance.warn(
              'Aborting mid-stream chunk for $key due to Content-Range total mismatch ($totalLength -> $crTotal)',
              tag: 'YTM-Proxy',
            );
            await _closeResponseSafely(response, forceDestroy: true);
            return;
          }
        }

        if (!headersSent) {
          _writeSuccessHeaders(
            response,
            stream: stream,
            start: start,
            end: end,
            totalLength: totalLength,
            contentLength: contentLength,
            isPartial: isPartial,
          );
          headersSent = true;
        }

        final piped = await _pipeChunkWithBackpressure(
          upRes,
          response,
          isClientDisconnected: () => clientDisconnected,
          onClientDisconnected: () => clientDisconnected = true,
          activeRequest: activeReq,
        );

        cursor += piped.bytesWritten;
        if (piped.writeStalled) {
          forceDestroyOnClose = true;
        }
        if (clientDisconnected || activeReq.aborted) {
          break;
        }
        if (piped.error != null) {
          final failoverUrl = failoverUrlResolver(stream.url);
          if (failoverUrl != null &&
              failoverUrl.isNotEmpty &&
              failoverUrl != stream.url) {
            AppLogger.instance.warn(
              'Failing over mid-chunk for $key to ${Uri.tryParse(failoverUrl)?.host ?? 'secondary'} at offset $cursor',
              tag: 'YTM-Proxy',
            );
            applyFailoverUrl(failoverUrl);
            continue;
          }
          if (chunkRetries < maxChunkRetries) {
            final delay = _computeRetryDelay(chunkRetries, null);
            chunkRetries++;
            AppLogger.instance.warn(
              'Recovering mid-chunk error for $key at offset $cursor (attempt $chunkRetries/$maxChunkRetries)',
              tag: 'YTM-Proxy',
              error: piped.error,
            );
            if (delay > Duration.zero) {
              await Future<void>.delayed(delay);
            }
            continue;
          }
          AppLogger.instance.error(
            'Upstream chunk stream error',
            tag: 'YTM-Proxy',
            error: piped.error,
          );
          await _closeResponseSafely(response, forceDestroy: true);
          return;
        }

        chunkRetries = 0;
        refreshedForRange = false;
        if (piped.bytesWritten == 0) break;
      }

      await _closeResponseSafely(
        response,
        forceDestroy: forceDestroyOnClose || activeReq.aborted,
      );
    } on SocketException {
      // Client closed socket mid-stream (normal during seek/track switch).
    } on HttpException {
      // Client disconnected before response completed.
    } catch (e) {
      AppLogger.instance.error(
        'Error serving request',
        tag: 'YTM-Proxy',
        error: e,
      );
      if (!headersSent) {
        try {
          response.statusCode = HttpStatus.badGateway;
        } catch (_) {}
      }
      await _closeResponseSafely(response, forceDestroy: forceDestroyOnClose);
    } finally {
      if (trackedKey != null && activeReq != null) {
        final set = _activeRequestsByKey[trackedKey];
        set?.remove(activeReq);
        if (set != null && set.isEmpty) {
          _activeRequestsByKey.remove(trackedKey);
        }
      }
    }
  }

  Future<({int bytesWritten, Object? error, bool writeStalled})>
      _pipeChunkWithBackpressure(
    HttpClientResponse upRes,
    HttpResponse response, {
    required bool Function() isClientDisconnected,
    required VoidCallback onClientDisconnected,
    _ActiveProxyRequest? activeRequest,
  }) async {
    var receivedInChunk = 0;
    var writeStalled = false;
    final sub = upRes.listen(null);
    final completer = Completer<void>();
    Timer? readTimer;
    Timer? writeTimer;

    void cancelTimers() {
      readTimer?.cancel();
      readTimer = null;
      writeTimer?.cancel();
      writeTimer = null;
    }

    void abortForDisconnect() {
      cancelTimers();
      onClientDisconnected();
      unawaited(sub.cancel().catchError((_) {}));
      if (!completer.isCompleted) completer.complete();
    }

    void resetReadTimer() {
      readTimer?.cancel();
      readTimer = Timer(chunkReadTimeout, () {
        if (!completer.isCompleted) {
          completer.completeError(
            TimeoutException(
              'Upstream stream chunk read timed out after ${chunkReadTimeout.inMilliseconds}ms',
            ),
          );
        }
      });
    }

    activeRequest?.onAbort(abortForDisconnect);

    if (isClientDisconnected() || (activeRequest?.aborted ?? false)) {
      abortForDisconnect();
      await sub.cancel().catchError((_) {});
      return (bytesWritten: 0, error: null, writeStalled: false);
    }

    resetReadTimer();

    sub.onData((List<int> data) {
      if (isClientDisconnected() || (activeRequest?.aborted ?? false)) {
        abortForDisconnect();
        return;
      }

      sub.pause();
      readTimer?.cancel();
      readTimer = null;
      receivedInChunk += data.length;

      try {
        response.add(data);
      } catch (_) {
        abortForDisconnect();
        return;
      }

      writeTimer?.cancel();
      writeTimer = Timer(chunkWriteTimeout, () {
        writeStalled = true;
        AppLogger.instance.warn(
          'Downstream response flush timed out after ${chunkWriteTimeout.inMilliseconds}ms; aborting stalled consumer',
          tag: 'YTM-Proxy',
        );
        abortForDisconnect();
        try {
          response.addError(
            TimeoutException(
              'Downstream response flush timed out after ${chunkWriteTimeout.inMilliseconds}ms',
            ),
          );
        } catch (_) {}
        _closeResponseFireAndForget(response);
      });

      unawaited(
        response.flush().then((_) {
          writeTimer?.cancel();
          writeTimer = null;
          if (writeStalled) {
            _closeResponseFireAndForget(response);
            return;
          }
          if (isClientDisconnected() ||
              (activeRequest?.aborted ?? false) ||
              completer.isCompleted) {
            return;
          }
          resetReadTimer();
          sub.resume();
        }).catchError((_) {
          if (writeStalled) {
            _closeResponseFireAndForget(response);
          }
          abortForDisconnect();
        }),
      );
    });
    sub.onError((Object e) {
      cancelTimers();
      if (!completer.isCompleted) completer.completeError(e);
    });
    sub.onDone(() {
      cancelTimers();
      if (!completer.isCompleted) completer.complete();
    });

    Object? streamError;
    try {
      await completer.future;
    } catch (e) {
      streamError = e;
    } finally {
      cancelTimers();
      await sub.cancel().catchError((_) {});
    }
    return (
      bytesWritten: receivedInChunk,
      error: streamError,
      writeStalled: writeStalled,
    );
  }

  Future<_RegisteredStreamEntry?> _tryRefreshStream(
    String key,
    _RegisteredStreamEntry current,
  ) async {
    final cb = current.onRefreshStream;
    if (cb == null) return null;

    final liveBefore = _streams[key];
    if (liveBefore == null ||
        liveBefore.registrationId != current.registrationId) {
      return null;
    }

    final inflight = _inflightRefreshes[key];
    if (inflight != null && inflight.registrationId == current.registrationId) {
      return inflight.future;
    }

    final refreshFuture = () async {
      try {
        final refreshed = await cb(key);
        if (refreshed == null) return null;
        final liveAfter = _streams[key];
        if (liveAfter == null ||
            liveAfter.registrationId != current.registrationId) {
          return null;
        }
        final updated = _RegisteredStreamEntry(
          stream: refreshed,
          registrationId: current.registrationId,
          onRefreshStream: cb,
        );
        _streams[key] = updated;
        return updated;
      } catch (_) {
        return null;
      }
    }();

    _inflightRefreshes[key] = (
      registrationId: current.registrationId,
      future: refreshFuture,
    );
    try {
      return await refreshFuture;
    } finally {
      if (identical(_inflightRefreshes[key]?.future, refreshFuture)) {
        _inflightRefreshes.remove(key);
      }
    }
  }

  Duration _computeRetryDelay(int attempt, String? retryAfterHeader) {
    if (retryAfterHeader != null && retryAfterHeader.trim().isNotEmpty) {
      final seconds = int.tryParse(retryAfterHeader.trim());
      if (seconds != null) {
        if (seconds <= 0) return Duration.zero;
        final d = Duration(seconds: seconds);
        return d > const Duration(seconds: 5) ? const Duration(seconds: 5) : d;
      }
    }
    final scaledMs = retryBaseDelay.inMilliseconds * (1 << attempt);
    return Duration(milliseconds: min(scaledMs, 5000));
  }

  void _closeResponseFireAndForget(HttpResponse response) {
    try {
      unawaited(response.close().catchError((_) {}));
    } catch (_) {
      // response.close() throws synchronously (StateError: StreamSink is bound
      // to a stream) if a previous response.flush() is still pending.
    }
  }

  Future<void> _closeResponseSafely(
    HttpResponse response, {
    bool forceDestroy = false,
  }) async {
    if (forceDestroy) {
      try {
        final socket = await response.detachSocket(writeHeaders: false);
        socket.destroy();
        return;
      } catch (_) {
        // detachSocket throws synchronously if headers were already sent;
        // signal error and close asynchronously so stalled flushes never hang.
        try {
          response.addError(const HttpException('Proxy stream aborted'));
        } catch (_) {}
        _closeResponseFireAndForget(response);
        return;
      }
    }
    try {
      await response.close().timeout(const Duration(seconds: 2));
    } catch (_) {
      try {
        final socket = await response.detachSocket(writeHeaders: false);
        socket.destroy();
      } catch (_) {
        try {
          response.addError(
            const HttpException('Proxy response close timed out'),
          );
        } catch (_) {}
        _closeResponseFireAndForget(response);
      }
    }
  }

  static int? _parseTotalFromContentRange(String? cr) {
    if (cr == null) return null;
    final slash = cr.lastIndexOf('/');
    if (slash == -1) return null;
    final parsed = int.tryParse(cr.substring(slash + 1).trim());
    return (parsed != null && parsed > 0) ? parsed : null;
  }

  Future<void> _abortResponseBody(HttpClientResponse res) async {
    try {
      final sub = res.listen((_) {}, cancelOnError: true);
      await sub.cancel();
    } catch (_) {}
  }

  void _writeSuccessHeaders(
    HttpResponse response, {
    required ResolvedAudioStream stream,
    required int start,
    required int end,
    required int totalLength,
    required int contentLength,
    required bool isPartial,
  }) {
    response.statusCode =
        isPartial ? HttpStatus.partialContent : HttpStatus.ok;
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    response.headers.set(HttpHeaders.contentTypeHeader, stream.mimeType);
    response.headers.set(HttpHeaders.contentLengthHeader, '$contentLength');
    if (isPartial) {
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$totalLength',
      );
    }
  }

  Future<int?> _resolveTotalLength(
    ResolvedAudioStream stream, {
    void Function(String failoverUrl)? onFailoverUrl,
    _ActiveProxyRequest? activeRequest,
  }) async {
    if (stream.contentLength > 0) return stream.contentLength;
    final probe = await _fetchUpstreamRange(
      stream,
      0,
      0,
      onFailoverUrl: onFailoverUrl,
      activeRequest: activeRequest,
    );
    if (probe == null) return null;
    try {
      if (probe.statusCode != HttpStatus.ok &&
          probe.statusCode != HttpStatus.partialContent) {
        return null;
      }
      final crTotal = _parseTotalFromContentRange(
        probe.headers.value(HttpHeaders.contentRangeHeader),
      );
      if (crTotal != null) return crTotal;
      if (probe.contentLength > 0) return probe.contentLength;
      return null;
    } finally {
      await _abortResponseBody(probe);
    }
  }

  static bool _isFailoverEligibleStatus(int statusCode) =>
      statusCode == 429 || (statusCode >= 500 && statusCode < 600);

  Future<HttpClientResponse?> _fetchUpstreamRange(
    ResolvedAudioStream stream,
    int start,
    int end, {
    void Function(String failoverUrl)? onFailoverUrl,
    _ActiveProxyRequest? activeRequest,
  }) async {
    if (activeRequest?.aborted ?? false) return null;
    final primaryRes = await _fetchSingleUpstreamRange(
      stream,
      stream.url,
      start,
      end,
      activeRequest: activeRequest,
    );
    if (activeRequest?.aborted ?? false) {
      if (primaryRes != null) {
        await _abortResponseBody(primaryRes);
      }
      return null;
    }
    if (primaryRes != null &&
        (primaryRes.statusCode == HttpStatus.partialContent ||
            primaryRes.statusCode == HttpStatus.ok)) {
      return primaryRes;
    }

    final shouldFailover =
        primaryRes == null || _isFailoverEligibleStatus(primaryRes.statusCode);
    if (shouldFailover) {
      final secondUrl = failoverUrlResolver(stream.url);
      if (secondUrl != null &&
          secondUrl.isNotEmpty &&
          secondUrl != stream.url) {
        if (primaryRes != null) {
          await _abortResponseBody(primaryRes);
        }
        AppLogger.instance.warn(
          'Primary CDN failed (${primaryRes?.statusCode ?? 'network/timeout'}); failing over to ${Uri.tryParse(secondUrl)?.host ?? 'secondary'}',
          tag: 'YTM-Proxy',
        );
        final secondRes = await _fetchSingleUpstreamRange(
          stream,
          secondUrl,
          start,
          end,
          activeRequest: activeRequest,
        );
        if (secondRes != null &&
            (secondRes.statusCode == HttpStatus.partialContent ||
                secondRes.statusCode == HttpStatus.ok)) {
          onFailoverUrl?.call(secondUrl);
        }
        return secondRes;
      }
    }

    return primaryRes;
  }

  Future<HttpClientResponse?> _fetchSingleUpstreamRange(
    ResolvedAudioStream stream,
    String targetUrl,
    int start,
    int end, {
    _ActiveProxyRequest? activeRequest,
  }) async {
    if (activeRequest?.aborted ?? false) return null;
    final client = _client;
    if (client == null) return null;
    HttpClientRequest? req;
    try {
      final parsedUri = Uri.parse(targetUrl);
      final effectiveUri = upstreamUriMapper?.call(parsedUri) ?? parsedUri;
      req = await client.getUrl(effectiveUri).timeout(upstreamRequestTimeout);
      if (activeRequest != null) {
        activeRequest.attachRequest(req);
        if (activeRequest.aborted) {
          return null;
        }
      }
      stream.headers.forEach((k, v) {
        final lower = k.toLowerCase();
        if (lower == 'range' ||
            lower == 'host' ||
            lower == 'accept-encoding') {
          return;
        }
        req!.headers.set(k, v);
      });
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final res = await req.close().timeout(upstreamRequestTimeout);
      if (activeRequest?.aborted ?? false) {
        await _abortResponseBody(res);
        return null;
      }
      return res;
    } catch (e) {
      try {
        req?.abort();
      } catch (_) {}
      if (!(activeRequest?.aborted ?? false)) {
        AppLogger.instance.warn(
          'Upstream request error',
          tag: 'YTM-Proxy',
          error: e,
        );
      }
      return null;
    } finally {
      if (req != null) {
        activeRequest?.detachRequest(req);
      }
    }
  }

  _ByteRange? _parseRangeHeader(String? header, int totalLength) {
    if (header == null || header.trim().isEmpty) {
      return _ByteRange(0, totalLength - 1);
    }
    final trimmed = header.trim();
    if (!trimmed.startsWith('bytes=')) return null;
    final spec = trimmed.substring(6).split(',').first.trim();
    final dash = spec.indexOf('-');
    if (dash == -1) return null;

    final startPart = spec.substring(0, dash).trim();
    final endPart = spec.substring(dash + 1).trim();

    if (startPart.isEmpty) {
      final suffix = int.tryParse(endPart);
      if (suffix == null || suffix <= 0) return null;
      final start = max(0, totalLength - suffix);
      return _ByteRange(start, totalLength - 1);
    }

    final start = int.tryParse(startPart);
    if (start == null || start < 0 || start >= totalLength) return null;

    if (endPart.isEmpty) {
      return _ByteRange(start, totalLength - 1);
    }

    final parsedEnd = int.tryParse(endPart);
    if (parsedEnd == null || parsedEnd < start) return null;
    final end = min(parsedEnd, totalLength - 1);
    return _ByteRange(start, end);
  }

  Future<void> close() async {
    clearAllStreams();
    _client?.close(force: true);
    _client = null;
    await _server?.close(force: true);
    _server = null;
    _startFuture = null;
  }
}

class _ByteRange {
  const _ByteRange(this.start, this.end);
  final int start;
  final int end;
}
