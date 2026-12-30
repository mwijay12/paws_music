import 'song.dart';

/// A live internet-radio station from the free
/// [Radio Browser](https://www.radio-browser.info) API — the same open
/// community index Audentic's Explore Online radio is built on.
///
/// The JSON shape mirrors `GET /json/stations/...` responses exactly
/// (`stationuuid`, `url_resolved`, `clickcount`, …) so parsing stays a
/// thin, testable mapping with no network code involved.
class OnlineRadioStation {
  const OnlineRadioStation({
    required this.uuid,
    required this.name,
    required this.streamUrl,
    this.resolvedUrl = '',
    this.homepage = '',
    this.favicon = '',
    this.tags = const [],
    this.country = '',
    this.countryCode = '',
    this.state = '',
    this.languages = const [],
    this.codec = '',
    this.bitrate = 0,
    this.votes = 0,
    this.clickCount = 0,
    this.isHls = false,
  });

  /// Radio Browser `stationuuid` — stable forever, used as the Audentic
  /// song id (`radio_<uuid>`) so the existing player, mini-player and
  /// media notification highlight the station tile while it streams.
  final String uuid;
  final String name;
  final String streamUrl;

  /// `url_resolved` — the real stream after redirects. Preferred for
  /// playback whenever the API provides it.
  final String resolvedUrl;
  final String homepage;
  final String favicon;
  final List<String> tags;
  final String country;
  final String countryCode;
  final String state;
  final List<String> languages;
  final String codec;
  final int bitrate;
  final int votes;
  final int clickCount;
  final bool isHls;

  /// Best playable URL: resolved stream first, raw url as fallback.
  String get playableUrl =>
      resolvedUrl.trim().isNotEmpty ? resolvedUrl.trim() : streamUrl.trim();

  bool get isSecure => playableUrl.startsWith('https://');

  String? get primaryTag => tags.isEmpty ? null : tags.first;

  String get genreLabel {
    final tag = primaryTag;
    if (tag != null && tag.isNotEmpty) return _titleCase(tag);
    if (country.isNotEmpty) return country;
    return 'Live Radio';
  }

  /// One-line subtitle shown under the station name, e.g.
  /// `Catania, Italy • Pop` or simply `Italy • Pop`.
  String get locationLabel {
    final parts = <String>[
      if (state.trim().isNotEmpty) state.trim(),
      if (country.trim().isNotEmpty) country.trim(),
    ];
    return parts.join(', ');
  }

  /// Quality summary e.g. `320 kbps • MP3`, `128 kbps • AAC`, or `Live`.
  String get qualityLabel {
    final codecLabel = codec.trim().toUpperCase();
    if (bitrate > 0 && codecLabel.isNotEmpty) {
      return '$bitrate kbps • $codecLabel';
    }
    if (bitrate > 0) return '$bitrate kbps';
    if (codecLabel.isNotEmpty) return codecLabel;
    return 'Live';
  }

  static String _titleCase(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return value;
    return value[0].toUpperCase() + value.substring(1).toLowerCase();
  }

  /// Converts this station into the shared [Song] model so it flows
  /// through the exact same queue / player / notification pipeline as
  /// local files and YouTube Music tracks. Radio streams have no fixed
  /// duration, hence `duration: 0` (live), matching the curated
  /// built-in stations.
  Song toSong() {
    final subtitle = [
      if (locationLabel.isNotEmpty) locationLabel,
      genreLabel,
    ].join(' • ');
    return Song(
      id: 'radio_$uuid',
      title: name.trim().isNotEmpty ? name.trim() : 'Live Radio',
      artist: subtitle.isEmpty ? 'Live Radio' : subtitle,
      album: 'Live Radio • Radio Browser',
      albumArtist: country.isNotEmpty ? country : 'Live Radio',
      genre: genreLabel,
      year: 0,
      trackNumber: 0,
      discNumber: 0,
      duration: 0,
      filePath: playableUrl,
      fileName: '$uuid.stream',
      format: codec.trim().isEmpty ? 'RADIO' : codec.trim().toUpperCase(),
      bitrate: bitrate > 0 ? bitrate : 128,
      sampleRate: 44100,
      fileSize: 0,
      artworkPath: favicon.trim().isNotEmpty ? favicon.trim() : null,
      dateAdded: DateTime.now(),
      lastPlayed: null,
      playCount: 0,
      isFavorite: false,
    );
  }

  OnlineRadioStation copyWith({
    String? resolvedUrl,
    int? votes,
    int? clickCount,
  }) {
    return OnlineRadioStation(
      uuid: uuid,
      name: name,
      streamUrl: streamUrl,
      resolvedUrl: resolvedUrl ?? this.resolvedUrl,
      homepage: homepage,
      favicon: favicon,
      tags: tags,
      country: country,
      countryCode: countryCode,
      state: state,
      languages: languages,
      codec: codec,
      bitrate: bitrate,
      votes: votes ?? this.votes,
      clickCount: clickCount ?? this.clickCount,
      isHls: isHls,
    );
  }

  /// Parses one station object from the Radio Browser API. Tolerant of
  /// missing/null fields — the community index is user-submitted data.
  factory OnlineRadioStation.fromRadioBrowserJson(
    Map<String, dynamic> json,
  ) {
    return OnlineRadioStation(
      uuid: _string(json['stationuuid']),
      name: _string(json['name']),
      streamUrl: _string(json['url']),
      resolvedUrl: _string(json['url_resolved']),
      homepage: _string(json['homepage']),
      favicon: _string(json['favicon']),
      tags: _csvList(json['tags']),
      country: _string(json['country']),
      countryCode: _string(json['countrycode']),
      state: _string(json['state']),
      languages: _csvList(json['language']),
      codec: _string(json['codec']),
      bitrate: _int(json['bitrate']),
      votes: _int(json['votes']),
      clickCount: _int(json['clickcount']),
      isHls: _int(json['hls']) == 1,
    );
  }

  /// Short-key JSON used for the on-device favorites store. Deliberately
  /// independent of the API wire format so stored favorites survive any
  /// future API field renames.
  Map<String, dynamic> toStoredJson() => {
        'uuid': uuid,
        'name': name,
        'streamUrl': streamUrl,
        'resolvedUrl': resolvedUrl,
        'homepage': homepage,
        'favicon': favicon,
        'tags': tags,
        'country': country,
        'countryCode': countryCode,
        'state': state,
        'languages': languages,
        'codec': codec,
        'bitrate': bitrate,
        'votes': votes,
        'clickCount': clickCount,
        'isHls': isHls,
      };

  factory OnlineRadioStation.fromStoredJson(Map<String, dynamic> json) {
    return OnlineRadioStation(
      uuid: _string(json['uuid']),
      name: _string(json['name']),
      streamUrl: _string(json['streamUrl']),
      resolvedUrl: _string(json['resolvedUrl']),
      homepage: _string(json['homepage']),
      favicon: _string(json['favicon']),
      tags: _stringList(json['tags']),
      country: _string(json['country']),
      countryCode: _string(json['countryCode']),
      state: _string(json['state']),
      languages: _stringList(json['languages']),
      codec: _string(json['codec']),
      bitrate: _int(json['bitrate']),
      votes: _int(json['votes']),
      clickCount: _int(json['clickCount']),
      isHls: json['isHls'] == true,
    );
  }

  static String _string(Object? value) =>
      value == null ? '' : value.toString().trim();

  static int _int(Object? value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  static List<String> _csvList(Object? value) {
    if (value is! String) return const [];
    return value
        .split(',')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList(growable: false);
  }

  static List<String> _stringList(Object? value) {
    if (value is! List) return const [];
    return value
        .map((part) => part.toString().trim())
        .where((part) => part.isNotEmpty)
        .toList(growable: false);
  }

  @override
  bool operator ==(Object other) =>
      other is OnlineRadioStation && other.uuid == uuid && uuid.isNotEmpty;

  @override
  int get hashCode => uuid.hashCode;

  @override
  String toString() =>
      'OnlineRadioStation($uuid, $name, $country, votes=$votes)';
}

/// Shared compact counter formatting for station meta rows
/// (`3478` → `3.5k`, `1229000` → `1.2M`).
String formatCompactCount(int value) {
  if (value < 0) return '0';
  if (value < 1000) return value.toString();
  if (value < 1000000) {
    final scaled = value / 1000;
    return scaled >= 100
        ? '${scaled.toStringAsFixed(0)}k'
        : '${scaled.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')}k';
  }
  final scaled = value / 1000000;
  return '${scaled.toStringAsFixed(scaled >= 100 ? 0 : 1).replaceFirst(RegExp(r'\.0$'), '')}M';
}
