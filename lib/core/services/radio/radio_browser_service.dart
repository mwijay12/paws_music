import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../../models/online_radio_station.dart';

/// Sort orders understood by the Radio Browser `/json/stations/search`
/// endpoint (`order` + `reverse` query params).
enum RadioBrowserSort {
  /// Most community votes first — the API default "top stations".
  topVoted('votes'),

  /// Most clicks first — what the world is actually listening to now.
  topClicked('clickcount');

  const RadioBrowserSort(this.apiOrder);

  final String apiOrder;
}

/// One entry of `GET /json/tags` / `/json/countries` / `/json/languages`:
/// a filter name plus how many stations carry it.
class RadioBrowserFacet {
  const RadioBrowserFacet({required this.name, this.stationCount = 0});

  final String name;
  final int stationCount;

  factory RadioBrowserFacet.fromJson(Map<String, dynamic> json) {
    final rawCount = json['stationcount'];
    return RadioBrowserFacet(
      name: (json['name'] ?? '').toString().trim(),
      stationCount: rawCount is num
          ? rawCount.toInt()
          : int.tryParse((rawCount ?? '').toString()) ?? 0,
    );
  }
}

/// Client for the free, key-less [Radio Browser](https://www.radio-browser.info)
/// community API — 30,000+ live radio stations worldwide.
///
/// Audentic follows the API's own etiquette:
/// * a descriptive `User-Agent` ("Audentic/3.0.0 …") on every request —
///   the API asks apps to identify themselves instead of impersonating
///   a browser;
/// * server discovery via `https://all.api.radio-browser.info/json/servers`
///   with well-known mirror hosts as fallback, cached after first success;
/// * `hidebroken=true` so dead streams never reach the player;
/// * HTTPS-resolved streams surface first (http-only stations remain as
///   fallback because many community radios are http-only).
///
/// All parsing helpers are pure static functions so the wire mapping is
/// unit-testable without any network access.
class RadioBrowserService {
  RadioBrowserService({http.Client? client, this.hostOverride})
      : _ownsClient = client == null,
        _client = client ?? http.Client();

  final bool _ownsClient;
  final http.Client _client;

  /// Pins every request to a single API host. Used by tests and as a
  /// manual escape hatch; production leaves this null.
  final String? hostOverride;

  static const String userAgent =
      'Audentic/3.0.0 (Android) RadioBrowser/0.6';

  static const Duration _timeout = Duration(seconds: 12);

  /// `all.api.radio-browser.info` is the discovery index itself.
  static const String _discoveryHost = 'all.api.radio-browser.info';

  /// Well-known mirrors used when discovery is unreachable.
  static const List<String> fallbackHosts = [
    'de1.api.radio-browser.info',
    'de2.api.radio-browser.info',
    'nl1.api.radio-browser.info',
    'at1.api.radio-browser.info',
  ];

  String? _activeHost;
  List<String>? _knownHosts;

  void close() {
    if (_ownsClient) _client.close();
  }

  Map<String, String> get _headers => const {
        'User-Agent': userAgent,
        'Accept': 'application/json',
      };

  // ── Public API ──────────────────────────────────────────────────────

  /// Highest-voted stations in the whole index.
  Future<List<OnlineRadioStation>> topVoted({int limit = 40}) {
    return search(limit: limit, sort: RadioBrowserSort.topVoted);
  }

  /// Most-listened stations right now.
  Future<List<OnlineRadioStation>> topClicked({int limit = 40}) {
    return search(limit: limit, sort: RadioBrowserSort.topClicked);
  }

  /// Full-text / faceted station search. Every parameter is optional;
  /// combine freely (e.g. tag `pop` + country `Tanzania`).
  Future<List<OnlineRadioStation>> search({
    String? name,
    String? tag,
    String? country,
    String? language,
    required RadioBrowserSort sort,
    int limit = 40,
  }) async {
    final stations = await _getStations(
      '/json/stations/search',
      buildSearchParams(
        name: name,
        tag: tag,
        country: country,
        language: language,
        sort: sort,
        limit: limit,
      ),
    );
    return _preferSecure(stations);
  }

  Future<List<OnlineRadioStation>> byTag(String tag, {int limit = 40}) {
    return search(tag: tag, sort: RadioBrowserSort.topVoted, limit: limit);
  }

  Future<List<OnlineRadioStation>> byCountry(
    String country, {
    int limit = 40,
  }) {
    return search(
      country: country,
      sort: RadioBrowserSort.topClicked,
      limit: limit,
    );
  }

  Future<List<OnlineRadioStation>> byLanguage(
    String language, {
    int limit = 40,
  }) {
    return search(
      language: language,
      sort: RadioBrowserSort.topVoted,
      limit: limit,
    );
  }

  Future<List<RadioBrowserFacet>> tags({int limit = 80}) =>
      _getFacets('/json/tags', limit);

  Future<List<RadioBrowserFacet>> countries({int limit = 80}) =>
      _getFacets('/json/countries', limit);

  Future<List<RadioBrowserFacet>> languages({int limit = 80}) =>
      _getFacets('/json/languages', limit);

  /// Registers a click and returns the resolved stream URL
  /// (`GET /json/url/{stationuuid}` → `{ok, url, …}`). This is the
  /// endpoint the API expects apps to call on every play so click
  /// counters (and therefore "most listened" ranking) stay honest.
  /// Returns null on any failure — callers fall back to the station's
  /// own `url_resolved`.
  Future<String?> resolveStreamUrl(String stationUuid) async {
    if (stationUuid.trim().isEmpty) return null;
    try {
      final decoded = await _getJson('/json/url/$stationUuid');
      if (decoded is Map<String, dynamic>) {
        final url = (decoded['url'] ?? '').toString().trim();
        if (url.isNotEmpty) return url;
      }
    } catch (_) {
      // Click registration is best-effort; playback must never wait on it.
    }
    return null;
  }

  /// Casts a community vote (`GET /json/vote/{stationuuid}` → `{ok:true}`).
  /// Best-effort: returns whether the API confirmed the vote.
  Future<bool> vote(String stationUuid) async {
    if (stationUuid.trim().isEmpty) return false;
    try {
      final decoded = await _getJson('/json/vote/$stationUuid');
      if (decoded is Map<String, dynamic>) {
        return decoded['ok'] == true;
      }
    } catch (_) {
      // Voting is a nice-to-have; failures stay silent in the UI.
    }
    return false;
  }

  // ── Pure helpers (unit tested, no I/O) ──────────────────────────────

  /// Query parameters for `/json/stations/search`, including hygiene
  /// flags that keep broken/dead stations out of Audentic.
  static Map<String, String> buildSearchParams({
    String? name,
    String? tag,
    String? country,
    String? language,
    required RadioBrowserSort sort,
    required int limit,
  }) {
    final params = <String, String>{
      'order': sort.apiOrder,
      'reverse': 'true',
      'hidebroken': 'true',
      'limit': limit.clamp(1, 200).toString(),
    };
    if (name != null && name.trim().isNotEmpty) params['name'] = name.trim();
    if (tag != null && tag.trim().isNotEmpty) params['tag'] = tag.trim();
    if (country != null && country.trim().isNotEmpty) {
      params['country'] = country.trim();
    }
    if (language != null && language.trim().isNotEmpty) {
      params['language'] = language.trim();
    }
    return params;
  }

  static Uri buildUri(String host, String path, Map<String, String> params) {
    return Uri.https(host, path, params.isEmpty ? null : params);
  }

  /// Parses a `/json/stations/...` payload. Accepts both the documented
  /// top-level array and a bare object, skipping entries without a uuid
  /// or a playable URL (user-submitted index data can be messy).
  static List<OnlineRadioStation> parseStations(Object? decoded) {
    final List<dynamic> entries;
    if (decoded is List) {
      entries = decoded;
    } else if (decoded is Map) {
      entries = [decoded];
    } else {
      return const [];
    }

    final stations = <OnlineRadioStation>[];
    for (final entry in entries) {
      if (entry is! Map) continue;
      final station = OnlineRadioStation.fromRadioBrowserJson(
        entry.map((key, value) => MapEntry(key.toString(), value)),
      );
      if (station.uuid.isEmpty || station.playableUrl.isEmpty) continue;
      stations.add(station);
    }
    return stations;
  }

  static List<RadioBrowserFacet> parseFacets(Object? decoded) {
    if (decoded is! List) return const [];
    final facets = <RadioBrowserFacet>[];
    for (final entry in decoded) {
      if (entry is! Map) continue;
      final facet = RadioBrowserFacet.fromJson(
        entry.map((key, value) => MapEntry(key.toString(), value)),
      );
      if (facet.name.isNotEmpty) facets.add(facet);
    }
    return facets;
  }

  /// HTTPS-playable stations first, preserving API ranking inside each
  /// group. http-only community stations stay reachable as fallback.
  static List<OnlineRadioStation> preferSecure(
    List<OnlineRadioStation> stations,
  ) {
    return _preferSecure(stations);
  }

  static List<OnlineRadioStation> _preferSecure(
    List<OnlineRadioStation> stations,
  ) {
    if (stations.length < 2) return stations;
    final secure = <OnlineRadioStation>[];
    final plain = <OnlineRadioStation>[];
    for (final station in stations) {
      (station.isSecure ? secure : plain).add(station);
    }
    if (secure.isEmpty || plain.isEmpty) return stations;
    return [...secure, ...plain];
  }

  // ── Networking with mirror failover ─────────────────────────────────

  Future<List<OnlineRadioStation>> _getStations(
    String path,
    Map<String, String> params,
  ) async {
    final decoded = await _getJson(path, params);
    return _preferSecure(parseStations(decoded));
  }

  Future<List<RadioBrowserFacet>> _getFacets(String path, int limit) async {
    final decoded = await _getJson(path, {
      'order': 'stationcount',
      'reverse': 'true',
      'limit': limit.clamp(1, 500).toString(),
      'hidebroken': 'true',
    });
    return parseFacets(decoded);
  }

  /// GETs [path] as decoded JSON, walking mirror hosts until one answers
  /// with a 2xx. Throws the last error when every host fails so Riverpod
  /// surfaces a proper error state (with retry) instead of hanging.
  Future<Object?> _getJson(String path, [Map<String, String>? params]) async {
    final hosts = await _hostCandidates();
    Object? lastError;
    for (final host in hosts) {
      try {
        final uri = buildUri(host, path, params ?? const {});
        final response = await _client.get(uri, headers: _headers).timeout(
              _timeout,
            );
        if (response.statusCode < 200 || response.statusCode >= 300) {
          lastError = http.ClientException(
            'Radio Browser ${response.statusCode} from $host',
            uri,
          );
          continue;
        }
        _activeHost = host;
        final body = utf8.decode(response.bodyBytes);
        if (body.trim().isEmpty) return const [];
        return jsonDecode(body);
      } catch (error) {
        lastError = error;
      }
    }
    throw lastError ?? StateError('Radio Browser API unreachable');
  }

  /// Cached active host first, then every known mirror. Discovery is
  /// attempted once via `all.api.radio-browser.info/json/servers`
  /// (`[{"name":"de1",…}]` → `de1.api.radio-browser.info`).
  Future<List<String>> _hostCandidates() async {
    final pinned = hostOverride;
    if (pinned != null && pinned.trim().isNotEmpty) {
      return [pinned.trim()];
    }

    final known = _knownHosts ??= await _discoverHosts();
    final candidates = <String>[
      if (_activeHost != null) _activeHost!,
      ...known,
      ...fallbackHosts,
    ];
    return candidates.toSet().toList(growable: false);
  }

  Future<List<String>> _discoverHosts() async {
    try {
      final uri = Uri.https(_discoveryHost, '/json/servers');
      final response = await _client.get(uri, headers: _headers).timeout(
            _timeout,
          );
      if (response.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        if (decoded is List) {
          final hosts = <String>[];
          for (final entry in decoded) {
            if (entry is! Map) continue;
            final name = (entry['name'] ?? '').toString().trim();
            if (name.isNotEmpty) hosts.add('$name.api.radio-browser.info');
          }
          if (hosts.isNotEmpty) return hosts;
        }
      }
    } catch (_) {
      // Discovery is an optimization — fallbacks below always apply.
    }
    return fallbackHosts;
  }
}
