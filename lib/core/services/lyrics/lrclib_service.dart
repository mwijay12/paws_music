import 'dart:convert';

import 'package:http/http.dart' as http;

class LrcLibService {
  LrcLibService({http.Client? client})
      : _ownsClient = client == null,
        _client = client ?? http.Client();

  final bool _ownsClient;
  final http.Client _client;

  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }

  static const Map<String, String> _headers = {
    'User-Agent': 'PawsMusic/1.0 (https://github.com/paws-music)',
  };

  Future<String?> fetchLyrics({
    required String title,
    required String artist,
    String? album,
    int? durationSeconds,
  }) async {
    final cleanTitle = _cleanMetadata(title);
    final cleanArtist = _cleanArtistName(artist);
    if (cleanTitle.isEmpty) return null;

    // Build ordered lookup candidates: primary metadata first, followed by
    // inferred "Artist - Track" split when YouTube uploads embed artist in title.
    final candidates = <({String title, String artist})>[
      (title: cleanTitle, artist: cleanArtist),
    ];

    final dashSplit = _splitArtistDashTitle(title);
    if (dashSplit != null) {
      final inferredArtist = _cleanArtistName(dashSplit.artist);
      final inferredTitle = _cleanMetadata(dashSplit.title);
      if (inferredTitle.isNotEmpty &&
          (inferredTitle != cleanTitle || inferredArtist != cleanArtist)) {
        candidates.add((title: inferredTitle, artist: inferredArtist));
      }
    }

    for (final candidate in candidates) {
      final result = await _lookupCandidate(
        title: candidate.title,
        artist: candidate.artist,
        album: album,
        durationSeconds: durationSeconds,
      );
      if (result != null) {
        return result;
      }
    }

    return null;
  }

  static const List<String> _versionKeywords = <String>[
    'remix',
    'live',
    'acoustic',
    'slowed',
    'sped up',
    'karaoke',
    'instrumental',
    'cover',
  ];

  static String _normalizeForMatch(String input) {
    return input
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static int _scoreSearchItem(
    Map<String, dynamic> item, {
    required String targetTitle,
    required String targetArtist,
    int? durationSeconds,
  }) {
    final synced = (item['syncedLyrics'] as String?)?.trim() ?? '';
    final plain = (item['plainLyrics'] as String?)?.trim() ?? '';
    if (synced.isEmpty && plain.isEmpty) return -1 << 20;

    var score = synced.isNotEmpty ? 100 : 10;

    final rawItemDuration = item['duration'];
    final itemDuration = rawItemDuration is num ? rawItemDuration.round() : 0;
    if (durationSeconds != null && durationSeconds > 0 && itemDuration > 0) {
      final diff = (itemDuration - durationSeconds).abs();
      if (diff <= 2) {
        score += 100;
      } else if (diff <= 5) {
        score += 65;
      } else if (diff <= 10) {
        score += 25;
      } else if (diff <= 15) {
        score -= 20;
      } else {
        score -= 150;
      }
    }

    final normTargetTitle = _normalizeForMatch(targetTitle);
    final normTargetArtist = _normalizeForMatch(targetArtist);
    final itemTitle = _normalizeForMatch(
      (item['trackName'] as String?) ?? (item['name'] as String?) ?? '',
    );
    final itemArtist = _normalizeForMatch(
      (item['artistName'] as String?) ?? '',
    );

    if (normTargetTitle.isNotEmpty && itemTitle == normTargetTitle) {
      score += 30;
    } else if (normTargetTitle.isNotEmpty &&
        itemTitle.contains(normTargetTitle)) {
      score += 12;
    }

    if (normTargetArtist.isNotEmpty &&
        itemArtist.isNotEmpty &&
        (itemArtist == normTargetArtist ||
            itemArtist.contains(normTargetArtist) ||
            normTargetArtist.contains(itemArtist))) {
      score += 20;
    }

    for (final keyword in _versionKeywords) {
      final inItem = itemTitle.contains(keyword);
      final inTarget = normTargetTitle.contains(keyword);
      if (inItem && !inTarget) {
        score -= 80;
        break;
      }
    }

    return score;
  }

  Future<String?> _lookupCandidate({
    required String title,
    required String artist,
    String? album,
    int? durationSeconds,
  }) async {
    final hasArtist =
        artist.isNotEmpty && artist.toLowerCase() != 'unknown artist';
    String? exactFallback;

    // 1. Exact lookup via /api/get
    if (hasArtist) {
      try {
        final queryParams = <String, String>{
          'track_name': title,
          'artist_name': artist,
          if (album != null &&
              album.trim().isNotEmpty &&
              album.toLowerCase() != 'unknown album' &&
              album.toLowerCase() != 'youtube music')
            'album_name': album.trim(),
          if (durationSeconds != null && durationSeconds > 0)
            'duration': durationSeconds.toString(),
        };

        final uri = Uri.https('lrclib.net', '/api/get', queryParams);
        final response = await _client
            .get(uri, headers: _headers)
            .timeout(const Duration(seconds: 6));
        if (response.statusCode == 200) {
          final data = jsonDecode(response.body) as Map<String, dynamic>;
          final extracted = _extractLyricsFromItem(data);
          if (extracted != null) {
            final rawDur = data['duration'];
            final itemDur = rawDur is num ? rawDur.round() : 0;
            final durationMismatch = durationSeconds != null &&
                durationSeconds > 0 &&
                itemDur > 0 &&
                (itemDur - durationSeconds).abs() > 15;
            if (!durationMismatch) {
              return extracted;
            }
            exactFallback = extracted;
          }
        }
      } catch (_) {}
    }

    // 2. Scored fallback search via /api/search
    try {
      final q = hasArtist ? '$title $artist' : title;
      final uri = Uri.https('lrclib.net', '/api/search', {'q': q});
      final response = await _client
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 6));

      if (response.statusCode == 200) {
        final list = jsonDecode(response.body) as List<dynamic>;
        String? bestSynced;
        var bestSyncedScore = -1 << 20;
        String? bestPlain;
        var bestPlainScore = -1 << 20;

        for (final rawItem in list) {
          if (rawItem is! Map<String, dynamic>) continue;
          final score = _scoreSearchItem(
            rawItem,
            targetTitle: title,
            targetArtist: hasArtist ? artist : '',
            durationSeconds: durationSeconds,
          );
          final synced = (rawItem['syncedLyrics'] as String?)?.trim() ?? '';
          final plain = (rawItem['plainLyrics'] as String?)?.trim() ?? '';
          if (synced.isNotEmpty) {
            if (score > bestSyncedScore) {
              bestSyncedScore = score;
              bestSynced = synced;
            }
          } else if (plain.isNotEmpty) {
            if (score > bestPlainScore) {
              bestPlainScore = score;
              bestPlain = plain;
            }
          }
        }

        if (bestSynced != null && bestSyncedScore > 0) {
          return bestSynced;
        }
        return bestPlain ?? exactFallback ?? bestSynced;
      }
    } catch (_) {}

    return exactFallback;
  }

  ({String artist, String title})? _splitArtistDashTitle(String rawTitle) {
    final withoutPipe = rawTitle.split('|').first.trim();
    final match = RegExp(r'^(.+?)\s+[-–—]\s+(.+)$').firstMatch(withoutPipe);
    if (match == null) return null;
    final left = match.group(1)?.trim() ?? '';
    final right = match.group(2)?.trim() ?? '';
    if (left.isEmpty || right.isEmpty) return null;
    return (artist: left, title: right);
  }

  String? _extractLyricsFromItem(Map<String, dynamic> data) {
    final synced = data['syncedLyrics'] as String?;
    if (synced != null && synced.trim().isNotEmpty) {
      return synced.trim();
    }
    final plain = data['plainLyrics'] as String?;
    if (plain != null && plain.trim().isNotEmpty) {
      return plain.trim();
    }
    return null;
  }

  String _cleanArtistName(String input) {
    final cleaned = _cleanMetadata(input)
        .replaceAll(RegExp(r'\s*-\s*Topic$', caseSensitive: false), '')
        .trim();
    if (cleaned.toLowerCase() == 'youtube music') return '';
    return cleaned;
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
