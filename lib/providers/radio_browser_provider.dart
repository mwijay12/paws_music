import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/services/radio/radio_browser_service.dart';
import '../models/online_radio_station.dart';

final radioBrowserServiceProvider = Provider<RadioBrowserService>((ref) {
  final service = RadioBrowserService();
  ref.onDispose(service.close);
  return service;
});

/// Widget tests must never touch the real network — the same guard the
/// YTM feeds use. Providers resolve to empty lists instantly in tests.
bool get isRadioTestEnv => Platform.environment.containsKey('FLUTTER_TEST');

/// Immutable Explore Online query: free-text search + one facet of each
/// kind + sort order. Value equality makes it a safe `family` key, so
/// Riverpod caches per combination and rebuilds only on real changes.
class RadioBrowserQuery {
  const RadioBrowserQuery({
    this.searchText,
    this.tag,
    this.country,
    this.language,
    this.sort = RadioBrowserSort.topVoted,
    this.limit = 40,
  });

  final String? searchText;
  final String? tag;
  final String? country;
  final String? language;
  final RadioBrowserSort sort;
  final int limit;

  bool get hasFacets =>
      (searchText?.trim().isNotEmpty ?? false) ||
      (tag?.trim().isNotEmpty ?? false) ||
      (country?.trim().isNotEmpty ?? false) ||
      (language?.trim().isNotEmpty ?? false);

  RadioBrowserQuery copyWith({
    String? searchText,
    String? tag,
    String? country,
    String? language,
    RadioBrowserSort? sort,
    bool clearSearch = false,
    bool clearTag = false,
    bool clearCountry = false,
    bool clearLanguage = false,
  }) {
    return RadioBrowserQuery(
      searchText: clearSearch ? null : (searchText ?? this.searchText),
      tag: clearTag ? null : (tag ?? this.tag),
      country: clearCountry ? null : (country ?? this.country),
      language: clearLanguage ? null : (language ?? this.language),
      sort: sort ?? this.sort,
      limit: limit,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is RadioBrowserQuery &&
      other.searchText == searchText &&
      other.tag == tag &&
      other.country == country &&
      other.language == language &&
      other.sort == sort &&
      other.limit == limit;

  @override
  int get hashCode =>
      Object.hash(searchText, tag, country, language, sort, limit);
}

/// Live stations for the current Explore Online query: text search when
/// present, otherwise the faceted browse (top voted / most listened,
/// optionally narrowed by tag, country or language).
final onlineStationsProvider = FutureProvider.autoDispose
    .family<List<OnlineRadioStation>, RadioBrowserQuery>((ref, query) async {
  if (isRadioTestEnv) return const [];
  final service = ref.read(radioBrowserServiceProvider);
  final text = query.searchText?.trim() ?? '';
  if (text.isNotEmpty) {
    return service.search(
      name: text,
      tag: query.tag,
      country: query.country,
      language: query.language,
      sort: query.sort,
      limit: query.limit,
    );
  }
  return service.search(
    tag: query.tag,
    country: query.country,
    language: query.language,
    sort: query.sort,
    limit: query.limit,
  );
});

final radioTagsProvider =
    FutureProvider.autoDispose<List<RadioBrowserFacet>>((ref) async {
  if (isRadioTestEnv) return const [];
  return ref.read(radioBrowserServiceProvider).tags(limit: 90);
});

final radioCountriesProvider =
    FutureProvider.autoDispose<List<RadioBrowserFacet>>((ref) async {
  if (isRadioTestEnv) return const [];
  return ref.read(radioBrowserServiceProvider).countries(limit: 90);
});

final radioLanguagesProvider =
    FutureProvider.autoDispose<List<RadioBrowserFacet>>((ref) async {
  if (isRadioTestEnv) return const [];
  return ref.read(radioBrowserServiceProvider).languages(limit: 60);
});

/// Favorite live stations, persisted on-device as JSON so the heart on
/// any station tile survives restarts — no account, no server.
class RadioFavoritesNotifier extends Notifier<List<OnlineRadioStation>> {
  static const String prefsKey = 'audentic_radio_favorites_v1';

  @override
  List<OnlineRadioStation> build() {
    unawaited(_load());
    return const [];
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final loaded = decodeFavorites(prefs.getString(prefsKey));
      if (loaded.isNotEmpty) state = loaded;
    } catch (_) {
      // Malformed storage must never break the Radio tab.
    }
  }

  bool isFavorite(String uuid) => state.any((s) => s.uuid == uuid);

  Future<void> toggle(OnlineRadioStation station) async {
    final exists = state.any((s) => s.uuid == station.uuid);
    final updated = exists
        ? state.where((s) => s.uuid != station.uuid).toList(growable: false)
        : [station, ...state];
    state = updated;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefsKey, encodeFavorites(updated));
    } catch (_) {
      // Favorites already applied in-memory; persistence is best-effort.
    }
  }

  /// Pure encode — kept static so persistence format is unit-testable
  /// without a widget tree or SharedPreferences mock.
  static String encodeFavorites(List<OnlineRadioStation> stations) {
    return jsonEncode(stations.map((s) => s.toStoredJson()).toList());
  }

  /// Pure decode, tolerant of null/garbage payloads.
  static List<OnlineRadioStation> decodeFavorites(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final stations = <OnlineRadioStation>[];
      for (final entry in decoded) {
        if (entry is! Map) continue;
        final station = OnlineRadioStation.fromStoredJson(
          entry.map((key, value) => MapEntry(key.toString(), value)),
        );
        if (station.uuid.isNotEmpty && station.playableUrl.isNotEmpty) {
          stations.add(station);
        }
      }
      return stations;
    } catch (_) {
      return const [];
    }
  }
}

final radioFavoritesProvider =
    NotifierProvider<RadioFavoritesNotifier, List<OnlineRadioStation>>(
  RadioFavoritesNotifier.new,
);
