import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/app_constants.dart';
import '../../core/l10n/app_strings.dart';
import '../../core/services/radio/radio_browser_service.dart';
import '../../core/services/youtube/youtube_innertube_service.dart';
import '../../core/theme/app_theme.dart';
import '../../models/online_radio_station.dart';
import '../../models/song.dart';
import '../../providers/online_music_provider.dart';
import '../../providers/radio_browser_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/settings_provider.dart';
import '../../widgets/artwork_image.dart';
import '../../widgets/audio_visualizer_bars.dart';
import '../../widgets/error_state_view.dart';
import '../../widgets/loading_skeletons.dart';
import '../../widgets/ytm_feed_widgets.dart';

class RadioStation {
  const RadioStation({
    required this.id,
    required this.name,
    required this.genre,
    required this.streamUrl,
    this.logoUrl,
    this.isCustom = false,
  });

  final String id;
  final String name;
  final String genre;
  final String streamUrl;
  final String? logoUrl;
  final bool isCustom;

  Song toSong() {
    return Song(
      id: 'radio_$id',
      title: name,
      artist: genre,
      album: 'Internet Radio',
      albumArtist: 'Live Stream',
      genre: genre,
      year: 0,
      trackNumber: 0,
      discNumber: 0,
      duration: 0,
      filePath: streamUrl,
      fileName: '$id.stream',
      format: 'RADIO',
      bitrate: 128,
      sampleRate: 44100,
      fileSize: 0,
      artworkPath: logoUrl,
      dateAdded: DateTime.now(),
      lastPlayed: null,
      playCount: 0,
      isFavorite: false,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'genre': genre,
        'streamUrl': streamUrl,
        'logoUrl': logoUrl,
        'isCustom': isCustom,
      };

  factory RadioStation.fromJson(Map<String, dynamic> json) {
    return RadioStation(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? 'Radio Station',
      genre: json['genre'] as String? ?? 'Live Radio',
      streamUrl: json['streamUrl'] as String? ?? '',
      logoUrl: json['logoUrl'] as String?,
      isCustom: json['isCustom'] as bool? ?? true,
    );
  }
}

class _RadioMixPreset {
  const _RadioMixPreset({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.searchQuery,
    required this.icon,
  });

  final String id;
  final String title;
  final String subtitle;
  final String searchQuery;
  final IconData icon;
}

class RadioScreen extends ConsumerStatefulWidget {
  const RadioScreen({super.key});

  static const String customStationsPrefsKey = 'custom_radio_stations';

  static const List<RadioStation> builtInStations = [
    RadioStation(
      id: 'somafm_groovesalad',
      name: 'SomaFM: Groove Salad',
      genre: 'Ambient / Chillout',
      streamUrl: 'https://ice1.somafm.com/groovesalad-128-mp3',
    ),
    RadioStation(
      id: 'somafm_dronezone',
      name: 'SomaFM: Drone Zone',
      genre: 'Atmospheric Ambient',
      streamUrl: 'https://ice1.somafm.com/dronezone-128-mp3',
    ),
    RadioStation(
      id: 'somafm_defcon',
      name: 'SomaFM: DEF CON Radio',
      genre: 'Electronic / Focus',
      streamUrl: 'https://ice1.somafm.com/defcon-128-mp3',
    ),
    RadioStation(
      id: 'nightride_synthwave',
      name: 'Nightride FM',
      genre: 'Synthwave / Retrowave',
      streamUrl: 'https://stream.nightride.fm/nightride.m4a',
    ),
    RadioStation(
      id: 'radioparadise_main',
      name: 'Radio Paradise Main Mix',
      genre: 'Eclectic Rock / Indie',
      streamUrl: 'https://stream.radioparadise.com/aac-320',
    ),
  ];

  @override
  ConsumerState<RadioScreen> createState() => _RadioScreenState();
}

class _RadioScreenState extends ConsumerState<RadioScreen>
    with WidgetsBindingObserver {
  static bool get _isTestEnv => Platform.environment.containsKey('FLUTTER_TEST');

  final ScrollController _scrollController = ScrollController();
  final GlobalKey _liveRadioSectionKey = GlobalKey();
  double _lastScrollOffset = 0;

  List<RadioStation> _customStations = const [];
  String? _selectedMixId;
  String? _loadingMixId;

  // Audentic Explore Online (Radio Browser API) state.
  final TextEditingController _radioSearchCtrl = TextEditingController();
  Timer? _radioSearchDebounce;
  String _radioQuery = '';
  RadioBrowserSort _radioSort = RadioBrowserSort.topVoted;
  String? _radioTag;
  String? _radioCountry;
  String? _radioLanguage;

  RadioBrowserQuery get _onlineQuery => RadioBrowserQuery(
        searchText: _radioQuery.isEmpty ? null : _radioQuery,
        tag: _radioTag,
        country: _radioCountry,
        language: _radioLanguage,
        sort: _radioSort,
      );

  bool get _hasRadioFilters =>
      _radioQuery.isNotEmpty ||
      _radioTag != null ||
      _radioCountry != null ||
      _radioLanguage != null;

  static const List<String> _fallbackTags = [
    'pop',
    'rock',
    'jazz',
    'electronic',
    'dance',
    'chillout',
    'hits',
    'classical',
    'news',
    'talk',
  ];

  static const List<String> _fallbackCountries = [
    'Tanzania',
    'Kenya',
    'Uganda',
    'Nigeria',
    'South Africa',
    'United States',
    'United Kingdom',
    'Germany',
    'France',
    'Brazil',
  ];

  static const List<String> _fallbackLanguages = [
    'english',
    'swahili',
    'spanish',
    'french',
    'german',
    'portuguese',
    'arabic',
    'hindi',
  ];

  static const List<_RadioMixPreset> _mixPresets = [
    _RadioMixPreset(
      id: 'mix_focus',
      title: 'Focus & Lo-Fi',
      subtitle: 'Lo-Fi Chill Radio',
      searchQuery: 'Lo-Fi Chill Radio Mix',
      icon: Icons.headphones_rounded,
    ),
    _RadioMixPreset(
      id: 'mix_vpop',
      title: 'V-Pop Essentials',
      subtitle: 'Artist & Hit Mix',
      searchQuery: 'V-Pop Essentials Radio',
      icon: Icons.graphic_eq_rounded,
    ),
    _RadioMixPreset(
      id: 'mix_energize',
      title: 'Energize Boost',
      subtitle: 'Upbeat & EDM',
      searchQuery: 'Upbeat EDM Workout Mix',
      icon: Icons.bolt_rounded,
    ),
    _RadioMixPreset(
      id: 'mix_acoustic',
      title: 'Late Night Acoustic',
      subtitle: 'Unplugged & Calm',
      searchQuery: 'Late Night Acoustic Mix',
      icon: Icons.nightlight_round,
    ),
    _RadioMixPreset(
      id: 'mix_indie_chill',
      title: 'Indie Chill',
      subtitle: 'Relaxed Vibes',
      searchQuery: 'Indie Chill Radio Mix',
      icon: Icons.waves_rounded,
    ),
    _RadioMixPreset(
      id: 'mix_top_hits',
      title: 'Global Top Hits',
      subtitle: 'Trending Mix',
      searchQuery: 'Global Top Hits Mix',
      icon: Icons.trending_up_rounded,
    ),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(shellNavCollapsedProvider.notifier).setCollapsed(false);
    });
    _loadCustomStations();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    _radioSearchDebounce?.cancel();
    _radioSearchCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_isTestEnv) {
      unawaited(
        ref
            .read(ytmRadioFeedProvider.notifier)
            .syncIfStale(maxAge: const Duration(minutes: 10)),
      );
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final pixels = pos.pixels;

    if (!_isTestEnv && pixels >= pos.maxScrollExtent - 420) {
      unawaited(ref.read(ytmRadioFeedProvider.notifier).loadMore());
    }

    final navCollapsed = ref.read(shellNavCollapsedProvider);
    if (pixels <= 40) {
      if (navCollapsed) {
        ref.read(shellNavCollapsedProvider.notifier).setCollapsed(false);
      }
    } else if (pixels > 120 && pixels - _lastScrollOffset > 12) {
      if (!navCollapsed) {
        ref.read(shellNavCollapsedProvider.notifier).setCollapsed(true);
      }
    } else if (_lastScrollOffset - pixels > 24 && navCollapsed) {
      ref.read(shellNavCollapsedProvider.notifier).setCollapsed(false);
    }
    _lastScrollOffset = pixels;
  }

  Future<void> _loadCustomStations() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(RadioScreen.customStationsPrefsKey);
      if (raw == null || raw.isEmpty) return;

      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final loaded = <RadioStation>[];
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          final station = RadioStation.fromJson(item);
          if (station.streamUrl.trim().isNotEmpty) {
            loaded.add(station);
          }
        }
      }
      if (mounted) {
        setState(() => _customStations = loaded);
      }
    } catch (_) {
      // Ignore malformed prefs in storage.
    }
  }

  Future<void> _saveCustomStations(List<RadioStation> stations) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        RadioScreen.customStationsPrefsKey,
        jsonEncode(stations.map((s) => s.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<void> _addCustomStation(RadioStation station) async {
    final updated = [station, ..._customStations];
    setState(() => _customStations = updated);
    await _saveCustomStations(updated);
  }

  Future<void> _removeCustomStation(String id) async {
    final updated = _customStations.where((s) => s.id != id).toList();
    setState(() => _customStations = updated);
    await _saveCustomStations(updated);
  }

  Future<void> _playStation(RadioStation station) async {
    HapticFeedback.lightImpact();
    final playerSvc = ref.read(audioPlayerServiceProvider);
    final currentSong = ref.read(currentSongProvider).asData?.value;
    final isPlaying = ref.read(isPlayingProvider).asData?.value ?? false;

    if (currentSong?.id == 'radio_${station.id}') {
      if (isPlaying) {
        await playerSvc.pause();
      } else {
        await playerSvc.play();
      }
      return;
    }

    await playerSvc.playQueue([station.toSong()], startIndex: 0);
  }

  /// Plays a Radio Browser station through the same queue/player the
  /// built-in stations use. Click registration runs in the background
  /// (API etiquette) so playback never waits on the network.
  Future<void> _playOnlineStation(OnlineRadioStation station) async {
    HapticFeedback.lightImpact();
    final playerSvc = ref.read(audioPlayerServiceProvider);
    final currentSong = ref.read(currentSongProvider).asData?.value;
    final isPlaying = ref.read(isPlayingProvider).asData?.value ?? false;

    if (currentSong?.id == 'radio_${station.uuid}') {
      if (isPlaying) {
        await playerSvc.pause();
      } else {
        await playerSvc.play();
      }
      return;
    }

    await playerSvc.playQueue([station.toSong()], startIndex: 0);
    unawaited(
      ref.read(radioBrowserServiceProvider).resolveStreamUrl(station.uuid),
    );
  }

  Future<void> _voteForStation(OnlineRadioStation station) async {
    HapticFeedback.selectionClick();
    final isVi = ref.read(appStringsProvider).language == AppLanguage.vi;
    final ok =
        await ref.read(radioBrowserServiceProvider).vote(station.uuid);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? (isVi
                  ? 'Đã bình chọn cho ${station.name}'
                  : 'Thanks! Voted for ${station.name}')
              : (isVi
                  ? 'Không thể bình chọn lúc này'
                  : 'Could not vote right now'),
        ),
      ),
    );
  }

  void _clearRadioFilters() {
    HapticFeedback.selectionClick();
    _radioSearchDebounce?.cancel();
    _radioSearchCtrl.clear();
    setState(() {
      _radioQuery = '';
      _radioTag = null;
      _radioCountry = null;
      _radioLanguage = null;
    });
  }

  void _onRadioSearchChanged(String value) {
    _radioSearchDebounce?.cancel();
    _radioSearchDebounce = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      final trimmed = value.trim();
      if (trimmed != _radioQuery) {
        setState(() => _radioQuery = trimmed);
      }
    });
  }

  Future<void> _showRadioFacetSheet({
    required String title,
    required String allLabel,
    required List<RadioBrowserFacet> facets,
    required List<String> fallbackNames,
    required String? selected,
    required ValueChanged<String?> onSelected,
  }) async {
    HapticFeedback.lightImpact();
    final names = facets.isNotEmpty
        ? facets.map((f) => f.name).toList(growable: false)
        : fallbackNames;
    final counts = <String, int>{
      for (final facet in facets) facet.name: facet.stationCount,
    };
    final picked = await showModalBottomSheet<String?>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    tooltip: 'Close',
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    minTileHeight: 52,
                    leading: const Icon(Icons.all_inclusive_rounded),
                    title: Text(allLabel),
                    trailing: selected == null
                        ? const Icon(Icons.check_rounded)
                        : null,
                    onTap: () => Navigator.pop(ctx, ''),
                  ),
                  for (final name in names)
                    ListTile(
                      minTileHeight: 52,
                      title: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: counts[name] != null
                          ? Text(
                              '${formatCompactCount(counts[name]!)} stations',
                            )
                          : null,
                      trailing: selected == name
                          ? const Icon(Icons.check_rounded)
                          : null,
                      onTap: () => Navigator.pop(ctx, name),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (picked == null) return;
    onSelected(picked.isEmpty ? null : picked);
  }

  void _playSongAndOpenPlayer(Song song, List<Song> queue) {
    HapticFeedback.lightImpact();
    final playerService = ref.read(audioPlayerServiceProvider);
    final startIndex = queue.indexWhere((s) => s.id == song.id);
    unawaited(
      playerService.playQueue(
        queue,
        startIndex: startIndex >= 0 ? startIndex : 0,
      ),
    );
    context.push(AppRoutes.player);
  }

  void _openPlaylistDetail(YtmPlaylistInfo playlist) {
    HapticFeedback.lightImpact();
    context.push(AppRoutes.ytmPlaylist, extra: playlist);
  }

  Future<void> _startMix(_RadioMixPreset mix) async {
    HapticFeedback.selectionClick();
    setState(() {
      _selectedMixId = mix.id;
      _loadingMixId = _isTestEnv ? null : mix.id;
    });

    if (_isTestEnv) return;

    final isVi = ref.read(appStringsProvider).language == AppLanguage.vi;
    try {
      final songs =
          await ref.read(youtubeBackendProvider).searchTracks(mix.searchQuery);
      if (!mounted) return;
      if (songs.isNotEmpty) {
        final shuffled = List<Song>.from(songs)..shuffle();
        await ref
            .read(audioPlayerServiceProvider)
            .playQueue(shuffled, startIndex: 0);
        if (mounted) {
          context.push(AppRoutes.player);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(formatYtmFeedError(e, isVi: isVi))),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _loadingMixId = null);
      }
    }
  }

  Future<void> _openAddStreamDialog(AppStrings strings) async {
    final result = await showDialog<RadioStation>(
      context: context,
      builder: (_) => _AddCustomStreamDialog(strings: strings),
    );
    if (result == null) return;
    await _addCustomStation(result);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${strings.radioStationAdded}: ${result.name}')),
      );
    }
  }

  /// Premium Audentic gradient hero introducing Explore Online radio.
  Widget _buildAudenticRadioHero(ThemeData theme, bool isVi) {
    final scheme = theme.colorScheme;
    Widget heroPill(String label) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
        ),
        child: Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: Colors.white,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [scheme.primary, scheme.secondary],
          ),
          boxShadow: [
            BoxShadow(
              color: scheme.primary.withValues(alpha: 0.35),
              blurRadius: 24,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.radio_rounded,
                        size: 14,
                        color: Colors.white,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'LIVE',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.2,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                Icon(
                  Icons.graphic_eq_rounded,
                  size: 22,
                  color: Colors.white.withValues(alpha: 0.85),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              isVi ? 'Đài trực tiếp miễn phí' : 'Free Live Radio',
              style: theme.textTheme.headlineSmall?.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              isVi
                  ? 'Khám phá hơn 30.000 đài trên toàn thế giới với Audenic Music — Tanzania, pop, jazz, tin tức & hơn nữa. Không cần tài khoản, không quảng cáo.'
                  : 'Explore 30,000+ stations worldwide with Audenic Music — Tanzania, pop, jazz, news & more. No account, no ads.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: Colors.white.withValues(alpha: 0.92),
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                heroPill('100% FREE'),
                heroPill('Radio Browser API'),
                heroPill(isVi ? 'Phát trực tiếp' : 'Live streaming'),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Color _presetAccent(ThemeData theme, int index) {
    final scheme = theme.colorScheme;
    return switch (index % 4) {
      0 => scheme.primary,
      1 => scheme.secondary,
      2 => scheme.tertiary,
      _ => scheme.primaryContainer,
    };
  }

  void _scrollToLiveRadio() {
    HapticFeedback.selectionClick();
    final ctx = _liveRadioSectionKey.currentContext;
    if (ctx != null) {
      unawaited(
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 380),
          curve: Curves.easeOutCubic,
          alignment: 0.05,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final isVi = strings.language == AppLanguage.vi;
    final theme = Theme.of(context);
    final semantic = AppSemanticColors.of(context);
    final bgColor = semantic.surfaceBase;
    final topPad = MediaQuery.paddingOf(context).top;

    final ytmAccount = ref.watch(ytmAccountProvider).asData?.value;
    final radioFeedAsync = ref.watch(ytmRadioFeedProvider);
    final currentSong = ref.watch(currentSongProvider).asData?.value;
    final isPlaying = ref.watch(isPlayingProvider).asData?.value ?? false;

    final favoriteStations = ref.watch(radioFavoritesProvider);
    final onlineAsync = ref.watch(onlineStationsProvider(_onlineQuery));
    final onlineStations =
        onlineAsync.asData?.value ?? const <OnlineRadioStation>[];
    final tagFacets = ref.watch(radioTagsProvider).asData?.value ??
        const <RadioBrowserFacet>[];
    final countryFacets = ref.watch(radioCountriesProvider).asData?.value ??
        const <RadioBrowserFacet>[];
    final languageFacets =
        ref.watch(radioLanguagesProvider).asData?.value ??
            const <RadioBrowserFacet>[];
    final radioFeed = radioFeedAsync.asData?.value;
    final categories = radioFeed?.categories ?? const <YtmMoodCategory>[];
    final shelves = radioFeed?.shelves ?? const <YtmHomeShelf>[];
    final selectedCat = radioFeed?.selectedCategory;
    final isInitialLoading = radioFeedAsync.isLoading && radioFeed == null;
    final isRefreshing = radioFeed?.isRefreshing ?? false;

    final allStations = [..._customStations, ...RadioScreen.builtInStations];
    final leadingShelves = shelves.length > 2 ? shelves.sublist(0, 2) : shelves;
    final trailingShelves =
        shelves.length > 2 ? shelves.sublist(2) : const <YtmHomeShelf>[];
    final textScaler = MediaQuery.textScalerOf(context);
    final mixCardHeight = (108.0 +
            textScaler.scale(14.0) * 2.5 +
            textScaler.scale(11.0) * 1.4)
        .ceilToDouble();

    return Scaffold(
      backgroundColor: bgColor,
      body: RefreshIndicator(
        color: theme.colorScheme.primary,
        backgroundColor: semantic.surfaceElevated,
        onRefresh: () async {
          ref.invalidate(onlineStationsProvider(_onlineQuery));
          await ref.read(ytmRadioFeedProvider.notifier).refresh(force: true);
        },
        child: CustomScrollView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPersistentHeader(
              pinned: true,
              delegate: PinnedBrandHeaderDelegate(
                topPadding: topPad,
                backgroundColor: bgColor,
                appTitle: strings.radioTitle,
                uppercaseTitle: false,
                ytmAccount: ytmAccount,
                initials: ytmInitialsFromName(ytmAccount?.accountName),
                notSignedInLabel: strings.notSignedIn,
                signedInAsLabel: strings.ytmSignedInAs,
                settingsLabel: strings.settingsTitle,
                onAccountTap: () => showYtmAccountQuickSheet(
                  context,
                  session: ytmAccount,
                  strings: strings,
                ),
                onProfileTap: () {
                  HapticFeedback.lightImpact();
                  context.push(AppRoutes.settings);
                },
                trailingAction: Tooltip(
                  message: strings.addCustomStream,
                  child: Semantics(
                    label: strings.addCustomStream,
                    button: true,
                    child: SizedBox(
                      width: 48,
                      height: 48,
                      child: InkWell(
                        key: const Key('radio_add_stream_button'),
                        borderRadius: BorderRadius.circular(24),
                        onTap: () => _openAddStreamDialog(strings),
                        child: Center(
                          child: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: theme.colorScheme.surfaceContainerHigh,
                              border: Border.all(color: semantic.borderSubtle),
                            ),
                            child: Icon(
                              Icons.add_rounded,
                              size: 20,
                              color: semantic.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // ── Audentic Explore Online · Radio Browser API ───────────
            SliverToBoxAdapter(
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: const Duration(milliseconds: 550),
                curve: Curves.easeOutCubic,
                builder: (context, value, child) => Opacity(
                  opacity: value,
                  child: Transform.translate(
                    offset: Offset(0, (1 - value) * 16),
                    child: child,
                  ),
                ),
                child: _buildAudenticRadioHero(theme, isVi),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                child: TextField(
                  key: const Key('radio_online_search_field'),
                  controller: _radioSearchCtrl,
                  textInputAction: TextInputAction.search,
                  onChanged: _onRadioSearchChanged,
                  onSubmitted: (value) {
                    _radioSearchDebounce?.cancel();
                    setState(() => _radioQuery = value.trim());
                  },
                  decoration: InputDecoration(
                    hintText: isVi
                        ? 'Tìm đài trực tiếp…'
                        : 'Search 30,000+ live stations…',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _radioQuery.isEmpty
                        ? null
                        : IconButton(
                            key: const Key('radio_online_clear_search'),
                            icon: const Icon(Icons.close_rounded),
                            tooltip: isVi ? 'Xóa tìm kiếm' : 'Clear search',
                            onPressed: () {
                              _radioSearchCtrl.clear();
                              setState(() => _radioQuery = '');
                            },
                          ),
                    filled: true,
                    fillColor: semantic.surfaceElevated,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(28),
                      borderSide: BorderSide(color: semantic.borderSubtle),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(28),
                      borderSide: BorderSide(color: semantic.borderSubtle),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(28),
                      borderSide: BorderSide(
                        color: theme.colorScheme.primary.withValues(alpha: 0.7),
                      ),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 14,
                    ),
                  ),
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: 60,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  children: [
                    _RadioQuickChip(
                      label: isVi ? 'Bình chọn cao nhất' : 'Top Rated',
                      isSelected: _radioSort == RadioBrowserSort.topVoted,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _radioSort = RadioBrowserSort.topVoted);
                      },
                    ),
                    _RadioQuickChip(
                      label: isVi ? 'Nghe nhiều nhất' : 'Most Listened',
                      isSelected: _radioSort == RadioBrowserSort.topClicked,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(
                          () => _radioSort = RadioBrowserSort.topClicked,
                        );
                      },
                    ),
                    _RadioQuickChip(
                      label: '🇹🇿 Tanzania',
                      isSelected: _radioCountry == 'Tanzania',
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() {
                          _radioCountry =
                              _radioCountry == 'Tanzania' ? null : 'Tanzania';
                        });
                      },
                    ),
                    for (final tag in const [
                      'pop',
                      'jazz',
                      'rock',
                      'electronic',
                      'chillout',
                      'dance',
                    ])
                      _RadioQuickChip(
                        label: tag[0].toUpperCase() + tag.substring(1),
                        isSelected: _radioTag == tag,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() {
                            _radioTag = _radioTag == tag ? null : tag;
                          });
                        },
                      ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: Row(
                  children: [
                    _RadioFilterPill(
                      icon: Icons.public_rounded,
                      label: _radioCountry ?? (isVi ? 'Quốc gia' : 'Country'),
                      isSelected: _radioCountry != null,
                      onTap: () => _showRadioFacetSheet(
                        title: isVi ? 'Chọn quốc gia' : 'Choose country',
                        allLabel: isVi ? 'Tất cả quốc gia' : 'All countries',
                        facets: countryFacets,
                        fallbackNames: _fallbackCountries,
                        selected: _radioCountry,
                        onSelected: (value) =>
                            setState(() => _radioCountry = value),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _RadioFilterPill(
                      icon: Icons.tag_rounded,
                      label: _radioTag ?? (isVi ? 'Thể loại' : 'Genre'),
                      isSelected: _radioTag != null,
                      onTap: () => _showRadioFacetSheet(
                        title: isVi ? 'Chọn thể loại' : 'Choose genre',
                        allLabel: isVi ? 'Tất cả thể loại' : 'All genres',
                        facets: tagFacets,
                        fallbackNames: _fallbackTags,
                        selected: _radioTag,
                        onSelected: (value) =>
                            setState(() => _radioTag = value),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _RadioFilterPill(
                      icon: Icons.language_rounded,
                      label: _radioLanguage != null
                          ? _radioLanguage![0].toUpperCase() +
                              _radioLanguage!.substring(1)
                          : (isVi ? 'Ngôn ngữ' : 'Language'),
                      isSelected: _radioLanguage != null,
                      onTap: () => _showRadioFacetSheet(
                        title: isVi ? 'Chọn ngôn ngữ' : 'Choose language',
                        allLabel: isVi ? 'Mọi ngôn ngữ' : 'All languages',
                        facets: languageFacets,
                        fallbackNames: _fallbackLanguages,
                        selected: _radioLanguage,
                        onSelected: (value) =>
                            setState(() => _radioLanguage = value),
                      ),
                    ),
                    if (_hasRadioFilters)
                      TextButton.icon(
                        onPressed: _clearRadioFilters,
                        icon: const Icon(Icons.filter_alt_off_rounded, size: 18),
                        label: Text(isVi ? 'Xóa bộ lọc' : 'Clear all'),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (favoriteStations.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 22, 16, 12),
                  child: Text(
                    isVi ? 'Đài yêu thích của bạn' : 'Your Favorite Stations',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                      color: semantic.textPrimary,
                    ),
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverList.separated(
                  itemCount: favoriteStations.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final station = favoriteStations[index];
                    final isCurrent = currentSong?.id == 'radio_${station.uuid}';
                    return _OnlineStationTile(
                      station: station,
                      entranceIndex: index,
                      isCurrent: isCurrent,
                      isStreaming: isCurrent && isPlaying,
                      isFavorite: true,
                      isVi: isVi,
                      strings: strings,
                      onTap: () => _playOnlineStation(station),
                      onFavorite: () => unawaited(
                        ref.read(radioFavoritesProvider.notifier).toggle(station),
                      ),
                      onVote: () => unawaited(_voteForStation(station)),
                    );
                  },
                ),
              ),
            ],
            if (!_isTestEnv) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 24, 16, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _radioQuery.isNotEmpty
                              ? '${isVi ? 'Kết quả cho' : 'Results for'} "$_radioQuery"'
                              : (isVi
                                  ? 'Đài trực tuyến hàng đầu'
                                  : 'Top Online Stations'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                            color: semantic.textPrimary,
                          ),
                        ),
                      ),
                      if (_hasRadioFilters)
                        TextButton(
                          onPressed: _clearRadioFilters,
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            padding:
                                const EdgeInsets.symmetric(horizontal: 10),
                          ),
                          child: Text(isVi ? 'Xóa' : 'Clear'),
                        ),
                    ],
                  ),
                ),
              ),
              if (onlineAsync.isLoading && onlineAsync.asData?.value == null)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: SongListSkeleton(itemCount: 5),
                  ),
                )
              else if (onlineAsync.hasError &&
                  onlineAsync.asData?.value == null)
                SliverToBoxAdapter(
                  child: ErrorStateView(
                    title: isVi
                        ? 'Radio trực tuyến không khả dụng'
                        : 'Online radio unavailable',
                    message: isVi
                        ? 'Không thể kết nối tới Radio Browser. Kiểm tra kết nối và thử lại — Audenic Picks ở dưới vẫn phát offline.'
                        : 'Could not reach the Radio Browser index. Check your connection and try again — Audenic Picks below still play.',
                    retryLabel: strings.retry,
                    onRetry: () =>
                        ref.invalidate(onlineStationsProvider(_onlineQuery)),
                  ),
                )
              else if (onlineStations.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Column(
                      children: [
                        Text(
                          isVi
                              ? 'Không tìm thấy đài. Thử tìm kiếm khác hoặc xóa bộ lọc.'
                              : 'No stations found. Try another search or clear the filters.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: semantic.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextButton(
                          onPressed: _clearRadioFilters,
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          child: Text(isVi ? 'Xóa bộ lọc' : 'Clear filters'),
                        ),
                      ],
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverList.separated(
                    itemCount: onlineStations.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final station = onlineStations[index];
                      final isCurrent =
                          currentSong?.id == 'radio_${station.uuid}';
                      final isFav =
                          favoriteStations.any((s) => s.uuid == station.uuid);
                      return _OnlineStationTile(
                        station: station,
                        entranceIndex: index,
                        isCurrent: isCurrent,
                        isStreaming: isCurrent && isPlaying,
                        isFavorite: isFav,
                        isVi: isVi,
                        strings: strings,
                        onTap: () => _playOnlineStation(station),
                        onFavorite: () => unawaited(
                          ref
                              .read(radioFavoritesProvider.notifier)
                              .toggle(station),
                        ),
                        onVote: () => unawaited(_voteForStation(station)),
                      );
                    },
                  ),
                ),
            ],

            // Live YTM Mood & Genre Chips Bar (+ quick jump to Live Radio)
            SliverToBoxAdapter(
              child: YtmFeedChipsBar(
                isLoading: isInitialLoading,
                items: [
                  ...categories.take(2).map(
                        (cat) => YtmFeedChipItem(
                          label: cat.title,
                          isSelected: selectedCat?.key == cat.key,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            unawaited(
                              ref
                                  .read(ytmRadioFeedProvider.notifier)
                                  .selectMood(cat),
                            );
                          },
                        ),
                      ),
                  YtmFeedChipItem(
                    label: isVi ? 'Đài trực tiếp' : 'Live Radio',
                    isSelected: false,
                    onTap: _scrollToLiveRadio,
                  ),
                  ...categories.skip(2).map(
                        (cat) => YtmFeedChipItem(
                          label: cat.title,
                          isSelected: selectedCat?.key == cat.key,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            unawaited(
                              ref
                                  .read(ytmRadioFeedProvider.notifier)
                                  .selectMood(cat),
                            );
                          },
                        ),
                      ),
                ],
              ),
            ),
            if (isRefreshing)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: LinearProgressIndicator(
                    minHeight: 2,
                    backgroundColor: Colors.transparent,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),

            // Top Half: Live YTM Radio/Mood Shelves or fallback Mix Presets
            if (isInitialLoading)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: SongListSkeleton(itemCount: 4),
                ),
              )
            else if (radioFeedAsync.hasError && shelves.isEmpty)
              SliverToBoxAdapter(
                child: ErrorStateView(
                  title: isVi
                      ? 'Không thể tải Radio YouTube Music'
                      : 'Unable to Load YouTube Music Radio',
                  message: formatYtmFeedError(radioFeedAsync.error, isVi: isVi),
                  retryLabel: strings.retry,
                  onRetry: () => ref.invalidate(ytmRadioFeedProvider),
                ),
              )
            else if (leadingShelves.isNotEmpty)
              SliverList.builder(
                itemCount: leadingShelves.length,
                itemBuilder: (context, index) => buildYtmFeedShelf(
                  shelf: leadingShelves[index],
                  onSongTap: _playSongAndOpenPlayer,
                  onPlaylistTap: _openPlaylistDetail,
                ),
              )
            else ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        strings.ytmRadioMixes,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                          color: semantic.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        strings.ytmRadioMixesSub,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: semantic.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: mixCardHeight,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: _mixPresets.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 12),
                    itemBuilder: (context, index) {
                      final mix = _mixPresets[index];
                      final isSelected = _selectedMixId == mix.id;
                      final isLoading = _loadingMixId == mix.id;
                      return _MixCard(
                        mix: mix,
                        accentColor: _presetAccent(theme, index),
                        isSelected: isSelected,
                        isLoading: isLoading,
                        onTap: () => _startMix(mix),
                      );
                    },
                  ),
                ),
              ),
            ],

            // Live Internet Radio Stations (surfaced right after top 2 YTM shelves)
            SliverToBoxAdapter(
              key: _liveRadioSectionKey,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 24, 16, 12),
                child: LayoutBuilder(
                  builder: (context, constraints) => Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: constraints.maxWidth),
                        child: Text(
                          strings.liveInternetRadio,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                            color: semantic.textPrimary,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () => _openAddStreamDialog(strings),
                        icon: const Icon(Icons.add_link_rounded, size: 18),
                        label: Text(strings.addCustomStream),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverList.separated(
                itemCount: allStations.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  final station = allStations[index];
                  final isCurrent = currentSong?.id == 'radio_${station.id}';
                  final isStreaming = isCurrent && isPlaying;

                  return _StationTile(
                    station: station,
                    isCurrent: isCurrent,
                    isStreaming: isStreaming,
                    strings: strings,
                    onTap: () => _playStation(station),
                    onDelete: station.isCustom
                        ? () => _removeCustomStation(station.id)
                        : null,
                  );
                },
              ),
            ),

            // Remaining YTM Radio/Mood browse shelves below Live Radio
            if (trailingShelves.isNotEmpty)
              SliverList.builder(
                itemCount: trailingShelves.length,
                itemBuilder: (context, index) => buildYtmFeedShelf(
                  shelf: trailingShelves[index],
                  onSongTap: _playSongAndOpenPlayer,
                  onPlaylistTap: _openPlaylistDetail,
                ),
              ),

            if (radioFeed?.isLoadingMore == true)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                ),
              ),

            const SliverToBoxAdapter(
              child: SizedBox(height: kYtmFeedBottomClearance),
            ),
          ],
        ),
      ),
    );
  }
}

class _MixCard extends StatelessWidget {
  const _MixCard({
    required this.mix,
    required this.accentColor,
    required this.isSelected,
    required this.isLoading,
    required this.onTap,
  });

  final _RadioMixPreset mix;
  final Color accentColor;
  final bool isSelected;
  final bool isLoading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = AppSemanticColors.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final resolvedAccent =
        accentColor == theme.colorScheme.primaryContainer
            ? theme.colorScheme.primary
            : accentColor;

    return SizedBox(
      width: 156,
      child: Semantics(
        label: '${mix.title}, ${mix.subtitle}',
        button: true,
        selected: isSelected,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(20),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    resolvedAccent.withValues(alpha: isDark ? 0.22 : 0.16),
                    semantic.surfaceElevated,
                  ],
                ),
                border: Border.all(
                  color: isSelected ? resolvedAccent : semantic.borderSubtle,
                  width: isSelected ? 1.5 : 1,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: resolvedAccent.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: isLoading
                            ? Padding(
                                padding: const EdgeInsets.all(10),
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: resolvedAccent,
                                ),
                              )
                            : Icon(
                                mix.icon,
                                color: resolvedAccent,
                                size: 22,
                              ),
                      ),
                      const Spacer(),
                      Icon(
                        Icons.play_circle_fill_rounded,
                        color: isSelected
                            ? resolvedAccent
                            : semantic.textSecondary,
                        size: 24,
                      ),
                    ],
                  ),
                  const Spacer(),
                  Text(
                    mix.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      height: 1.2,
                      color: semantic.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    mix.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: semantic.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StationTile extends StatelessWidget {
  const _StationTile({
    required this.station,
    required this.isCurrent,
    required this.isStreaming,
    required this.strings,
    required this.onTap,
    this.onDelete,
  });

  final RadioStation station;
  final bool isCurrent;
  final bool isStreaming;
  final AppStrings strings;
  final VoidCallback onTap;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = AppSemanticColors.of(context);
    final accent = theme.colorScheme.primary;
    final cardColor = isCurrent
        ? accent.withValues(alpha: 0.12)
        : semantic.surfaceElevated;

    return Semantics(
      label: '${station.name}, ${station.genre}',
      button: true,
      child: Material(
        color: cardColor,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: isCurrent
                    ? accent.withValues(alpha: 0.65)
                    : semantic.borderSubtle,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 50,
                  height: 50,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Center(
                    child: isStreaming
                        ? AudioVisualizerBars(
                            isPlaying: true,
                            barCount: 4,
                            height: 22,
                            color: accent,
                          )
                        : Icon(
                            Icons.radio_rounded,
                            color: isCurrent
                                ? accent
                                : semantic.textSecondary,
                            size: 24,
                          ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              station.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: isCurrent
                                    ? accent
                                    : semantic.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: station.isCustom
                                  ? theme.colorScheme.secondaryContainer
                                  : accent.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              station.isCustom
                                  ? strings.customBadge
                                  : strings.liveBadge,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.5,
                                color: station.isCustom
                                    ? theme.colorScheme.onSecondaryContainer
                                    : accent,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        isStreaming
                            ? '${strings.nowStreaming} • ${station.genre}'
                            : station.genre,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: semantic.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (onDelete != null)
                  IconButton(
                    icon: const Icon(Icons.delete_outline_rounded, size: 20),
                    tooltip: strings.cancel,
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    onPressed: onDelete,
                  ),
                IconButton(
                  icon: Icon(
                    isStreaming
                        ? Icons.pause_circle_filled_rounded
                        : Icons.play_circle_fill_rounded,
                    size: 32,
                    color: isCurrent ? accent : semantic.textPrimary,
                  ),
                  tooltip: isStreaming ? 'Pause' : strings.playNow,
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  onPressed: onTap,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Pill chip for the Audentic quick filters (Top Rated / Most Listened /
/// Tanzania / genres). Minimum 48dp tall for comfortable tapping.
class _RadioQuickChip extends StatelessWidget {
  const _RadioQuickChip({
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = AppSemanticColors.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Semantics(
        label: label,
        button: true,
        selected: isSelected,
        child: Material(
          color: isSelected ? scheme.primary : semantic.surfaceElevated,
          borderRadius: BorderRadius.circular(999),
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: onTap,
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: isSelected ? Colors.transparent : semantic.borderSubtle,
                ),
              ),
              child: Text(
                label,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: isSelected ? scheme.onPrimary : semantic.textPrimary,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Facet selector pill (Country / Genre / Language) that opens the
/// Radio Browser facet sheet.
class _RadioFilterPill extends StatelessWidget {
  const _RadioFilterPill({
    required this.icon,
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = AppSemanticColors.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      label: label,
      button: true,
      selected: isSelected,
      child: Material(
        color: isSelected
            ? scheme.primary.withValues(alpha: 0.16)
            : semantic.surfaceElevated,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: isSelected
                    ? scheme.primary.withValues(alpha: 0.65)
                    : semantic.borderSubtle,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 18,
                  color: isSelected ? scheme.primary : semantic.textSecondary,
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: isSelected ? scheme.primary : semantic.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  Icons.expand_more_rounded,
                  size: 18,
                  color: isSelected ? scheme.primary : semantic.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Premium station tile for live Radio Browser stations: favicon art,
/// LIVE badge, location/genre subtitle, votes·plays·quality meta,
/// favorite heart and play/pause. Long-press votes for the station.
class _OnlineStationTile extends StatelessWidget {
  const _OnlineStationTile({
    required this.station,
    required this.isCurrent,
    required this.isStreaming,
    required this.isFavorite,
    required this.isVi,
    required this.strings,
    required this.onTap,
    required this.onFavorite,
    required this.onVote,
    this.entranceIndex = 0,
  });

  final OnlineRadioStation station;
  final bool isCurrent;
  final bool isStreaming;
  final bool isFavorite;
  final bool isVi;
  final AppStrings strings;
  final VoidCallback onTap;
  final VoidCallback onFavorite;
  final VoidCallback onVote;

  /// Position in the list, used only to stagger the entrance fade
  /// (capped in the builder so deep lists never lag).
  final int entranceIndex;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = AppSemanticColors.of(context);
    final accent = theme.colorScheme.primary;
    final cardColor = isCurrent
        ? accent.withValues(alpha: 0.12)
        : semantic.surfaceElevated;
    final subtitle = station.locationLabel.isEmpty
        ? station.genreLabel
        : '${station.locationLabel} • ${station.genreLabel}';
    final meta = isVi
        ? '${formatCompactCount(station.clickCount)} lượt nghe • ${station.qualityLabel}'
        : '${formatCompactCount(station.clickCount)} plays • ${station.qualityLabel}';

    final tile = Semantics(
      label: '${station.name}, $subtitle',
      hint: isVi ? 'Nhấn giữ để bình chọn' : 'Long press to vote',
      button: true,
      child: Material(
        color: cardColor,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          onTap: onTap,
          onLongPress: onVote,
          borderRadius: BorderRadius.circular(18),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: isCurrent
                    ? accent.withValues(alpha: 0.65)
                    : semantic.borderSubtle,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 50,
                  height: 50,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: isStreaming
                      ? Center(
                          child: AudioVisualizerBars(
                            isPlaying: true,
                            barCount: 4,
                            height: 22,
                            color: accent,
                          ),
                        )
                      : ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: ArtworkImage(
                            artworkPath:
                                station.favicon.trim().isEmpty
                                    ? null
                                    : station.favicon.trim(),
                            width: 50,
                            height: 50,
                          ),
                        ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              station.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: isCurrent
                                    ? accent
                                    : semantic.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              strings.liveBadge,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.5,
                                color: accent,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        isStreaming
                            ? '${strings.nowStreaming} • ${station.genreLabel}'
                            : subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: semantic.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          IconButton(
                            key: ValueKey('radio_vote_${station.uuid}'),
                            icon: const Icon(
                              Icons.thumb_up_outlined,
                              size: 15,
                            ),
                            tooltip: isVi
                                ? 'Bình chọn cho đài này'
                                : 'Vote for this station',
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 40,
                              minHeight: 40,
                            ),
                            color: semantic.textMuted,
                            onPressed: onVote,
                          ),
                          Text(
                            '${formatCompactCount(station.votes)} ${isVi ? 'bình chọn' : 'votes'}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: semantic.textMuted,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              meta,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: semantic.textMuted,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: ValueKey('radio_favorite_${station.uuid}'),
                  icon: Icon(
                    isFavorite
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    size: 22,
                    color: isFavorite ? accent : semantic.textSecondary,
                  ),
                  tooltip: isFavorite
                      ? (isVi ? 'Xóa khỏi yêu thích' : 'Remove from favorites')
                      : (isVi ? 'Thêm vào yêu thích' : 'Add to favorites'),
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  onPressed: onFavorite,
                ),
                IconButton(
                  icon: Icon(
                    isStreaming
                        ? Icons.pause_circle_filled_rounded
                        : Icons.play_circle_fill_rounded,
                    size: 32,
                    color: isCurrent ? accent : semantic.textPrimary,
                  ),
                  tooltip: isStreaming ? 'Pause' : strings.playNow,
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  onPressed: onTap,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // Premium entrance: tiles rise + fade in with a short stagger by
    // list position (capped, finite — scrolling stays settle-friendly).
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 380),
      curve: Curves.easeOutCubic,
      builder: (context, value, child) {
        final delayFraction = (entranceIndex.clamp(0, 8) * 0.09).toDouble();
        final local = delayFraction == 0
            ? value
            : ((value - delayFraction) / (1 - delayFraction)).clamp(0.0, 1.0).toDouble();
        return Opacity(
          opacity: local,
          child: Transform.translate(
            offset: Offset(0, (1 - local) * 14),
            child: child,
          ),
        );
      },
      child: tile,
    );
  }
}

class _AddCustomStreamDialog extends StatefulWidget {
  const _AddCustomStreamDialog({required this.strings});

  final AppStrings strings;

  @override
  State<_AddCustomStreamDialog> createState() => _AddCustomStreamDialogState();
}

class _AddCustomStreamDialogState extends State<_AddCustomStreamDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _genreCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();

  @override
  void dispose() {
    _nameCtrl.dispose();
    _genreCtrl.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    final name = _nameCtrl.text.trim();
    final genre = _genreCtrl.text.trim().isEmpty
        ? 'Live Radio'
        : _genreCtrl.text.trim();
    final url = _urlCtrl.text.trim();

    Navigator.of(context).pop(
      RadioStation(
        id: 'custom_${DateTime.now().millisecondsSinceEpoch}',
        name: name,
        genre: genre,
        streamUrl: url,
        isCustom: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    return AlertDialog(
      title: Text(strings.customStreamDialogTitle),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _nameCtrl,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: strings.stationNameLabel,
                  hintText: 'Lofi Beats 24/7',
                ),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return strings.stationNameRequired;
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _genreCtrl,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: strings.stationGenreLabel,
                  hintText: 'Chill / Electronic',
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _urlCtrl,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: strings.streamUrlLabel,
                  hintText: 'https://stream.example.com/live.mp3',
                ),
                validator: (value) {
                  final raw = value?.trim() ?? '';
                  final uri = Uri.tryParse(raw);
                  final isValid = uri != null &&
                      (uri.scheme == 'http' || uri.scheme == 'https') &&
                      uri.host.isNotEmpty;
                  if (!isValid) {
                    return strings.invalidStreamUrl;
                  }
                  return null;
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(strings.cancel),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(strings.addStationAction),
        ),
      ],
    );
  }
}
