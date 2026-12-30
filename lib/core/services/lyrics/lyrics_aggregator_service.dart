import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'instrumental_filter.dart';
import 'lrclib_service.dart';
import 'ttml_parser.dart';

/// Aggregates word-synced and line-synced lyrics across multiple open providers:
/// 1. LyricsPlus (syllable JSON / TTML, official + mirror host)
/// 2. BetterLyrics (TTML word-synced)
/// 3. SimpMusic Lyrics (by YouTube `videoId`, prefers `richSyncLyrics`)
/// 4. LRCLib (exact + search fallback)
/// 5. lyrics.ovh (plain-text, last resort)
///
/// Results stream in parallel; the first word-synced (score 3) hit
/// returns immediately, otherwise the best (score, priority) wins
/// once every provider has answered or timed out.
class LyricsAggregatorService {
  LyricsAggregatorService({
    http.Client? client,
    LrcLibService? lrcLibService,
  })  : _ownsClient = client == null,
        _client = client ?? http.Client(),
        _ownsLrcLib = lrcLibService == null,
        _lrcLibService = lrcLibService ?? LrcLibService(client: client);

  final bool _ownsClient;
  final http.Client _client;
  final bool _ownsLrcLib;
  final LrcLibService _lrcLibService;

  static const Duration _providerTimeout = Duration(seconds: 4);
  static const List<String> _lyricsPlusHosts = <String>[
    'https://lyricsplus.prjktla.my.id',
    'https://lyricsplus.binimum.org',
  ];
  static const String _betterLyricsEndpoint =
      'https://api.betterlyrics.org/getLyrics';
  static const String _simpMusicBaseUrl =
      'https://api-lyrics.simpmusic.org/v1/';

  static const Map<String, String> _defaultHeaders = <String, String>{
    'User-Agent': 'Audentic/3.0.0',
    'Accept': 'application/json',
  };

  static final RegExp _wordTagRegex = RegExp(r'<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>');
  static final RegExp _lineTagRegex = RegExp(r'\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]');

  void close() {
    if (_ownsLrcLib) {
      _lrcLibService.close();
    }
    if (_ownsClient) {
      _client.close();
    }
  }

  /// Scores lyrics quality:
  /// - `3`: word-synced Enhanced LRC (`<mm:ss.xx>`)
  /// - `2`: line-synced LRC (`[mm:ss.xx]`)
  /// - `1`: non-empty plain text
  /// - `0`: empty or instrumental placeholder
  static int scoreLrcQuality(String? text) {
    if (text == null || text.trim().isEmpty) return 0;
    if (InstrumentalFilter.stripTimestamps(text).trim().isEmpty) return 0;
    if (InstrumentalFilter.isPlaceholder(text)) return 0;
    if (_wordTagRegex.hasMatch(text)) return 3;
    if (_lineTagRegex.hasMatch(text)) return 2;
    return 1;
  }

  /// Fetches the highest-quality lyrics available across providers in parallel,
  /// selecting by `(qualityScore, priority)` where word-synced (3) > line-synced
  /// (2) > plain (1), ignoring instrumental placeholders (0).
  Future<String?> fetchLyrics({
    required String title,
    required String artist,
    String? album,
    int? durationSeconds,
    String? videoId,
  }) async {
    final cleanTitle = _cleanMetadata(title);
    final cleanArtist = _cleanArtistName(artist);
    final cleanAlbum = _cleanAlbumName(album);
    if (cleanTitle.isEmpty) return null;

    final trimmedVideoId = videoId?.trim() ?? '';

    final futures = <Future<({int priority, String? text})>>[
      _fetchFromLyricsPlus(
        title: cleanTitle,
        artist: cleanArtist,
        album: cleanAlbum,
        durationSeconds: durationSeconds,
      ).then((text) => (priority: 4, text: text)).catchError(
            (_) => (priority: 4, text: null),
          ),
      if (cleanArtist.isNotEmpty)
        _fetchFromBetterLyrics(
          title: cleanTitle,
          artist: cleanArtist,
          album: cleanAlbum,
          durationSeconds: durationSeconds,
        ).then((text) => (priority: 3, text: text)).catchError(
              (_) => (priority: 3, text: null),
            ),
      if (trimmedVideoId.isNotEmpty)
        _fetchFromSimpMusic(trimmedVideoId)
            .then((text) => (priority: 2, text: text))
            .catchError((_) => (priority: 2, text: null)),
      _lrcLibService
          .fetchLyrics(
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSeconds,
          )
          .then((text) => (priority: 1, text: text))
          .catchError((_) => (priority: 1, text: null)),
      if (cleanArtist.isNotEmpty)
        _fetchFromLyricsOvh(title: cleanTitle, artist: cleanArtist)
            .then((text) => (priority: 0, text: text))
            .catchError((_) => (priority: 0, text: null)),
    ];

    // Fast path: return as soon as a word-synced (score 3) result
    // lands instead of waiting for every provider's timeout — the
    // remaining requests finish in the background and are discarded.
    // Otherwise wait for all and keep the best (score, priority).
    final completer = Completer<String?>();
    var pending = futures.length;
    String? bestLyrics;
    var bestScore = 0;
    var bestPriority = -1;

    void consider(({int priority, String? text}) entry) {
      final candidate = entry.text;
      final score = scoreLrcQuality(candidate);
      if (score == 3 && !completer.isCompleted) {
        completer.complete(candidate!.trim());
      } else if (score > 0 &&
          (score > bestScore ||
              (score == bestScore && entry.priority > bestPriority))) {
        bestScore = score;
        bestPriority = entry.priority;
        bestLyrics = candidate!.trim();
      }
      pending--;
      if (pending == 0 && !completer.isCompleted) {
        completer.complete(bestLyrics);
      }
    }

    for (final future in futures) {
      unawaited(future.then(consider));
    }
    return completer.future;
  }

  Future<String?> _fetchFromLyricsPlus({
    required String title,
    required String artist,
    String? album,
    int? durationSeconds,
  }) async {
    final query = <String, String>{
      'title': title,
      if (artist.isNotEmpty) 'artist': artist,
      if (album != null && album.isNotEmpty) 'album': album,
      if (durationSeconds != null && durationSeconds > 0)
        'duration': durationSeconds.toString(),
    };
    final queryStr = query.entries
        .map(
          (e) =>
              '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}',
        )
        .join('&');

    final mirrorResults = await Future.wait<String?>(
      _lyricsPlusHosts.map((host) async {
        try {
          final uri = Uri.parse('$host/v1/ttml/get?$queryStr');
          final response = await _client
              .get(uri, headers: _defaultHeaders)
              .timeout(_providerTimeout);
          if (response.statusCode != 200) return null;

          final decoded =
              jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
          if (decoded is! Map<String, dynamic>) return null;

          final ttml = decoded['ttml'];
          if (ttml is String && ttml.trim().isNotEmpty) {
            final converted = TtmlParser.toEnhancedLrc(ttml);
            if (converted != null && scoreLrcQuality(converted) > 0) {
              return converted;
            }
          }

          final lyricsArray = decoded['lyrics'];
          if (lyricsArray is List<dynamic> && lyricsArray.isNotEmpty) {
            final converted = _serializeLyricsPlusArray(lyricsArray);
            if (converted != null && scoreLrcQuality(converted) > 0) {
              return converted;
            }
          }
        } catch (_) {
          // Ignore transient mirror errors.
        }
        return null;
      }),
    );

    String? bestMirror;
    var bestScore = 0;
    for (final candidate in mirrorResults) {
      final score = scoreLrcQuality(candidate);
      if (score > bestScore) {
        bestScore = score;
        bestMirror = candidate;
      }
    }
    return bestMirror;
  }

  static String? _serializeLyricsPlusArray(List<dynamic> lyricsArray) {
    final lines = <({int startMs, String text})>[];

    for (final item in lyricsArray) {
      if (item is! Map<String, dynamic>) continue;
      final lineStartMs = _asInt(item['time']);
      final lineDurationMs = _asInt(item['duration']);
      if (lineStartMs == null || lineStartMs < 0) continue;

      final lineStartTag =
          '[${TtmlParser.formatLrcTime(Duration(milliseconds: lineStartMs))}]';
      final syllabus = item['syllabus'];
      if (syllabus is List<dynamic> && syllabus.isNotEmpty) {
        final wordBuf = StringBuffer(lineStartTag);
        var wroteWord = false;
        int? latestEndMs;

        for (var i = 0; i < syllabus.length; i++) {
          final syl = syllabus[i];
          if (syl is! Map<String, dynamic>) continue;
          final wStartMs = _asInt(syl['time']) ?? lineStartMs;
          final wDurMs = _asInt(syl['duration']) ?? 0;
          final rawText = TtmlParser.decodeHtmlEntities(
            (syl['text'] as String?) ?? '',
          );
          if (rawText.trim().isEmpty) continue;

          final cleanedWord = rawText.trimLeft();
          wordBuf.write(
            '<${TtmlParser.formatLrcTime(Duration(milliseconds: wStartMs))}>',
          );
          if (i < syllabus.length - 1 && !cleanedWord.endsWith(' ')) {
            wordBuf.write('$cleanedWord ');
          } else if (i == syllabus.length - 1) {
            wordBuf.write(cleanedWord.trimRight());
          } else {
            wordBuf.write(cleanedWord);
          }

          wroteWord = true;
          final endCandidate = wStartMs + (wDurMs > 0 ? wDurMs : 0);
          if (latestEndMs == null || endCandidate > latestEndMs) {
            latestEndMs = endCandidate;
          }
        }

        if (wroteWord) {
          final effectiveEnd =
              latestEndMs ?? (lineStartMs + (lineDurationMs ?? 0));
          if (effectiveEnd > lineStartMs) {
            wordBuf.write(
              '<${TtmlParser.formatLrcTime(Duration(milliseconds: effectiveEnd))}>',
            );
          }
          lines.add((startMs: lineStartMs, text: wordBuf.toString()));
          continue;
        }
      }

      final plainText = TtmlParser.decodeHtmlEntities(
        ((item['text'] as String?) ?? '').trim(),
      );
      if (plainText.isNotEmpty) {
        lines.add((startMs: lineStartMs, text: '$lineStartTag$plainText'));
      }
    }

    if (lines.isEmpty) return null;
    lines.sort((a, b) => a.startMs.compareTo(b.startMs));
    return lines.map((e) => e.text).join('\n');
  }

  Future<String?> _fetchFromBetterLyrics({
    required String title,
    required String artist,
    String? album,
    int? durationSeconds,
  }) async {
    try {
      final params = <String, String>{
        's': title,
        'a': artist,
        if (durationSeconds != null && durationSeconds > 0)
          'd': durationSeconds.toString(),
        if (album != null && album.isNotEmpty) 'al': album,
      };
      final uri = Uri.parse(_betterLyricsEndpoint).replace(
        queryParameters: params,
      );
      final response = await _client
          .get(uri, headers: _defaultHeaders)
          .timeout(_providerTimeout);
      if (response.statusCode != 200) return null;

      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
      if (decoded is! Map<String, dynamic>) return null;
      final ttml = decoded['ttml'];
      if (ttml is String && ttml.trim().isNotEmpty) {
        final converted = TtmlParser.toEnhancedLrc(ttml);
        if (converted != null && scoreLrcQuality(converted) > 0) {
          return converted;
        }
      }
    } catch (_) {}
    return null;
  }

  /// lyrics.ovh (free, no API key): plain-text last-resort source.
  /// Scores 1 (no timestamps) so it only wins when every synced
  /// provider misses — still far better than no lyrics at all, and
  /// its simple endpoint answers fast.
  Future<String?> _fetchFromLyricsOvh({
    required String title,
    required String artist,
  }) async {
    try {
      final uri = Uri.parse(
        'https://api.lyrics.ovh/v1/${Uri.encodeComponent(artist)}/${Uri.encodeComponent(title)}',
      );
      final response = await _client
          .get(uri, headers: _defaultHeaders)
          .timeout(_providerTimeout);
      if (response.statusCode != 200) return null;

      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
      if (decoded is! Map<String, dynamic>) return null;
      final lyrics = decoded['lyrics'];
      if (lyrics is String && lyrics.trim().isNotEmpty) {
        return lyrics.trim();
      }
    } catch (_) {}
    return null;
  }

  Future<String?> _fetchFromSimpMusic(String videoId) async {
    try {
      final uri = Uri.parse('$_simpMusicBaseUrl${Uri.encodeComponent(videoId)}');
      final response = await _client
          .get(
            uri,
            headers: const <String, String>{
              'User-Agent': 'SimpMusicLyrics/1.0',
              'Accept': 'application/json',
            },
          )
          .timeout(_providerTimeout);
      if (response.statusCode != 200) return null;

      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['success'] != true) return null;
      final data = decoded['data'];
      if (data is! List<dynamic> || data.isEmpty) return null;

      String? bestCandidate;
      var bestQuality = 0;
      var bestVote = -1 << 30;

      for (final rawEntry in data) {
        if (rawEntry is! Map<String, dynamic>) continue;
        final vote = _asInt(rawEntry['vote']) ?? 0;

        String? candidate;
        final richSync = rawEntry['richSyncLyrics'] as String?;
        final synced = rawEntry['syncedLyrics'] as String?;
        final plain = rawEntry['plainLyric'] as String?;

        if (richSync != null && richSync.trim().isNotEmpty) {
          candidate = richSync.trim();
        } else if (synced != null && synced.trim().isNotEmpty) {
          candidate = synced.trim();
        } else if (plain != null && plain.trim().isNotEmpty) {
          candidate = plain.trim();
        }
        if (candidate == null) continue;

        final quality = scoreLrcQuality(candidate);
        if (quality == 0) continue;
        if (quality > bestQuality ||
            (quality == bestQuality && vote > bestVote)) {
          bestQuality = quality;
          bestVote = vote;
          bestCandidate = candidate;
        }
      }
      return bestCandidate;
    } catch (_) {}
    return null;
  }

  static int? _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.round();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  String _cleanArtistName(String input) {
    final cleaned = _cleanMetadata(input)
        .replaceAll(RegExp(r'\s*-\s*Topic$', caseSensitive: false), '')
        .trim();
    final lower = cleaned.toLowerCase();
    if (lower == 'youtube music' || lower == 'unknown artist') return '';
    return cleaned;
  }

  String? _cleanAlbumName(String? album) {
    if (album == null) return null;
    final trimmed = album.trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (lower == 'unknown album' || lower == 'youtube music') return null;
    return trimmed;
  }

  String _cleanMetadata(String input) {
    return input
        .split('|')
        .first
        .replaceAll(RegExp(r'\(Official.*?\)', caseSensitive: false), '')
        .replaceAll(RegExp(r'\[Official.*?\]', caseSensitive: false), '')
        .replaceAll(RegExp(r'\(Lyrics.*?\)', caseSensitive: false), '')
        .replaceAll(RegExp(r'\[Lyrics.*?\]', caseSensitive: false), '')
        .replaceAll(RegExp(r'\(Audio.*?\)', caseSensitive: false), '')
        .replaceAll(RegExp(r'\[Audio.*?\]', caseSensitive: false), '')
        .replaceAll(RegExp(r'\(Visualizer.*?\)', caseSensitive: false), '')
        .replaceAll(RegExp(r'\[Visualizer.*?\]', caseSensitive: false), '')
        .replaceAll(RegExp(r'\(Music Video.*?\)', caseSensitive: false), '')
        .replaceAll(RegExp(r'\bprod\.?\s+by\b.*$', caseSensitive: false), '')
        .replaceAll(RegExp(r'\bprod\.\s*.*$', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
