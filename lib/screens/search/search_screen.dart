import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/constants/app_constants.dart';
import '../../core/l10n/app_strings.dart';
import '../../core/services/youtube/youtube_innertube_service.dart';
import '../../core/services/youtube/youtube_music_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../models/song.dart';
import '../../providers/discovery_provider.dart';
import '../../providers/library_provider.dart';
import '../../providers/online_music_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/settings_provider.dart';
import '../../repositories/album_repository.dart';
import '../../repositories/artist_repository.dart';
import '../../repositories/search_repository.dart';
import '../../widgets/artwork_image.dart';
import '../../widgets/empty_state_view.dart';
import '../../widgets/error_state_view.dart';
import '../../widgets/loading_skeletons.dart';
import '../../widgets/song_list_tile.dart';

enum _SearchFilter { all, songs, artists, albums }

enum _TopResultKind { ytm, artist, album, song }

class _TopResultEntry {
  const _TopResultEntry.ytm(this.ytmItem)
      : kind = _TopResultKind.ytm,
        artist = null,
        album = null,
        song = null;

  const _TopResultEntry.artist(this.artist)
      : kind = _TopResultKind.artist,
        ytmItem = null,
        album = null,
        song = null;

  const _TopResultEntry.album(this.album)
      : kind = _TopResultKind.album,
        ytmItem = null,
        artist = null,
        song = null;

  const _TopResultEntry.song(this.song)
      : kind = _TopResultKind.song,
        ytmItem = null,
        artist = null,
        album = null;

  final _TopResultKind kind;
  final YtmHomeItem? ytmItem;
  final ArtistInfo? artist;
  final AlbumInfo? album;
  final Song? song;
}

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  static bool get _isTestEnv => Platform.environment.containsKey('FLUTTER_TEST');

  final TextEditingController _searchController = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  Timer? _debounceTimer;
  _SearchFilter _selectedFilter = _SearchFilter.all;
  SearchResult? _cachedLocalResult;
  YtmSearchResult? _cachedYtmResult;
  String _cachedResultQuery = '';

  YtmSearchFilter _toYtmFilter(_SearchFilter filter) => switch (filter) {
        _SearchFilter.all => YtmSearchFilter.all,
        _SearchFilter.songs => YtmSearchFilter.songs,
        _SearchFilter.artists => YtmSearchFilter.artists,
        _SearchFilter.albums => YtmSearchFilter.albums,
      };

  @override
  void initState() {
    super.initState();
    final currentQuery = ref.read(searchQueryProvider);
    final ytmQuery = ref.read(ytmSearchQueryProvider);
    final initial = currentQuery.isNotEmpty ? currentQuery : ytmQuery;
    if (initial.isNotEmpty) {
      _searchController.text = initial;
    }
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _searchController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      final trimmed = value.trim();
      ref.read(searchQueryProvider.notifier).setQuery(value);
      ref.read(ytmSearchQueryProvider.notifier).setQuery(trimmed);
      if (trimmed.isNotEmpty) {
        ref.read(recentSearchesProvider.notifier).addQuery(trimmed);
      }
    });
  }

  void _clearSearch() {
    _searchController.clear();
    _debounceTimer?.cancel();
    _cachedLocalResult = null;
    _cachedYtmResult = null;
    _cachedResultQuery = '';
    ref.read(searchQueryProvider.notifier).clear();
    ref.read(ytmSearchQueryProvider.notifier).setQuery('');
  }

  void _applySearchQuery(String query) {
    _debounceTimer?.cancel();
    _searchController.text = query;
    _searchController.selection = TextSelection.fromPosition(
      TextPosition(offset: query.length),
    );
    final trimmed = query.trim();
    ref.read(searchQueryProvider.notifier).setQuery(query);
    ref.read(ytmSearchQueryProvider.notifier).setQuery(trimmed);
    if (trimmed.isNotEmpty) {
      ref.read(recentSearchesProvider.notifier).addQuery(trimmed);
    }
  }

  void _selectFilter(_SearchFilter filter, String currentQuery) {
    HapticFeedback.selectionClick();
    setState(() => _selectedFilter = filter);
    final trimmed = _searchController.text.trim().isNotEmpty
        ? _searchController.text.trim()
        : currentQuery.trim();
    if (trimmed.isNotEmpty) {
      ref.read(ytmSearchQueryProvider.notifier).setQuery(trimmed);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String>(ytmSearchQueryProvider, (prev, next) {
      if (!mounted) return;
      final trimmedNext = next.trim();
      if (trimmedNext.isEmpty) {
        if (_searchController.text.isNotEmpty ||
            ref.read(searchQueryProvider).isNotEmpty) {
          _searchController.clear();
          ref.read(searchQueryProvider.notifier).clear();
        }
      } else if (_searchController.text.trim() != trimmedNext) {
        _searchController.text = trimmedNext;
        _searchController.selection = TextSelection.fromPosition(
          TextPosition(offset: trimmedNext.length),
        );
        ref.read(searchQueryProvider.notifier).setQuery(trimmedNext);
      }
    });

    final query = ref.watch(searchQueryProvider);
    final searchResultsAsync = ref.watch(searchResultsProvider);
    final recentSearchesAsync = ref.watch(recentSearchesProvider);
    final strings = ref.watch(appStringsProvider);
    final isVi = strings.language == AppLanguage.vi;
    final theme = Theme.of(context);
    final semantic = AppSemanticColors.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final filters = <(_SearchFilter, String)>[
      (_SearchFilter.all, strings.filterAll),
      (_SearchFilter.songs, strings.filterSongs),
      (_SearchFilter.artists, strings.filterArtists),
      (_SearchFilter.albums, strings.filterAlbums),
    ];

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Square Bold Header
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
              child: Text(
                strings.searchTitle,
                style: theme.textTheme.headlineLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                ),
              ),
            ),

            // Pill Search Bar (keeps TextField for widget tests)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Container(
                height: 48,
                decoration: BoxDecoration(
                  color: semantic.surfaceElevated,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: isDark
                        ? semantic.borderSubtle
                        : theme.colorScheme.outlineVariant
                            .withValues(alpha: 0.45),
                  ),
                ),
                child: TextField(
                  controller: _searchController,
                  focusNode: _focusNode,
                  autofocus: false,
                  textInputAction: TextInputAction.search,
                  onChanged: _onSearchChanged,
                  onSubmitted: _applySearchQuery,
                  decoration: InputDecoration(
                    hintText: strings.searchHint,
                    hintStyle: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 14,
                    ),
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    suffixIcon: query.isNotEmpty
                        ? Semantics(
                            button: true,
                            label: isVi ? 'Xóa tìm kiếm' : 'Clear search',
                            excludeSemantics: true,
                            child: IconButton(
                              icon: const Icon(Icons.close_rounded, size: 20),
                              tooltip: strings.cancel,
                              constraints: const BoxConstraints(
                                minWidth: 48,
                                minHeight: 48,
                              ),
                              onPressed: _clearSearch,
                            ),
                          )
                        : null,
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                  ),
                ),
              ),
            ),

            // Horizontal Filter Pills
            const SizedBox(height: 8),
            SizedBox(
              height: 48,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: filters.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final (filter, label) = filters[index];
                  final isSelected = _selectedFilter == filter;
                  return Semantics(
                    button: true,
                    selected: isSelected,
                    label: label,
                    excludeSemantics: true,
                    child: ChoiceChip(
                      label: Text(label),
                      selected: isSelected,
                      showCheckmark: false,
                      materialTapTargetSize: MaterialTapTargetSize.padded,
                      backgroundColor: semantic.surfaceElevated,
                      selectedColor: theme.colorScheme.onSurface,
                      labelStyle: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                        color: isSelected
                            ? theme.colorScheme.surface
                            : theme.colorScheme.onSurface,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                      side: BorderSide(
                        color: isSelected
                            ? Colors.transparent
                            : (isDark
                                ? semantic.borderSubtle
                                : theme.colorScheme.outlineVariant
                                    .withValues(alpha: 0.4)),
                      ),
                      onSelected: (_) => _selectFilter(filter, query),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 4),

            // Body
            Expanded(
              child: query.trim().isEmpty
                  ? _buildDefaultView(context, recentSearchesAsync, strings)
                  : _buildSearchResultsView(
                      context,
                      searchResultsAsync,
                      query,
                      strings,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDefaultView(
    BuildContext context,
    AsyncValue<List<String>> recentSearchesAsync,
    AppStrings strings,
  ) {
    final genresAsync = ref.watch(genresListProvider);
    final theme = Theme.of(context);
    final semantic = AppSemanticColors.of(context);
    final isVi = strings.language == AppLanguage.vi;
    final isDark = theme.brightness == Brightness.dark;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 185),
      children: [
        // Recent Searches
        recentSearchesAsync.when(
          data: (recentSearches) {
            if (recentSearches.isEmpty) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      strings.recentSearches,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        ref.read(recentSearchesProvider.notifier).clearAll();
                      },
                      child: Text(strings.clearAll),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: recentSearches.map((searchTerm) {
                    return InputChip(
                      label: Text(searchTerm),
                      materialTapTargetSize: MaterialTapTargetSize.padded,
                      avatar: Icon(
                        Icons.history_rounded,
                        size: 16,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      backgroundColor: semantic.surfaceElevated,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                      side: BorderSide(
                        color: isDark
                            ? semantic.borderSubtle
                            : theme.colorScheme.outlineVariant
                                .withValues(alpha: 0.4),
                      ),
                      onPressed: () => _applySearchQuery(searchTerm),
                      onDeleted: () {
                        ref
                            .read(recentSearchesProvider.notifier)
                            .removeQuery(searchTerm);
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 24),
              ],
            );
          },
          loading: () => const SizedBox.shrink(),
          error: (_, _) => const SizedBox.shrink(),
        ),

        // Quick Browse Genres
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
            strings.browseGenres,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        genresAsync.when(
          data: (genresMap) {
            if (genresMap.isEmpty) {
              return Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: isDark
                        ? semantic.borderSubtle
                        : theme.colorScheme.outlineVariant
                            .withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.library_music_outlined,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        strings.noGenresYet,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }

            const genreAccents = [
              Color(0xFF7C5CFF),
              Color(0xFF38BDF8),
              Color(0xFFA78BFA),
              Color(0xFFF59E0B),
              Color(0xFFF472B6),
              Color(0xFF2DD4BF),
              Color(0xFFFB7185),
              Color(0xFF60A5FA),
            ];

            return GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                childAspectRatio: 2.3,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
              ),
              itemCount: genresMap.length,
              itemBuilder: (context, index) {
                final genre = genresMap.keys.elementAt(index);
                final count = genresMap[genre]!;
                final accent = genreAccents[index % genreAccents.length];

                return Material(
                  color: theme.colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(18),
                  child: InkWell(
                    onTap: () => _applySearchQuery(genre),
                    borderRadius: BorderRadius.circular(18),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: isDark
                              ? semantic.borderSubtle
                              : theme.colorScheme.outlineVariant
                                  .withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 6,
                            height: 36,
                            decoration: BoxDecoration(
                              color: accent,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  genre,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '$count ${strings.filterSongs.toLowerCase()}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            );
          },
          loading: () => const Center(
            child: Padding(
              padding: EdgeInsets.all(24.0),
              child: CircularProgressIndicator(),
            ),
          ),
          error: (_, _) => Center(
            child: Text(
              isVi
                  ? 'Không thể tải danh sách thể loại.'
                  : 'Unable to load genres right now.',
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSearchResultsView(
    BuildContext context,
    AsyncValue<SearchResult> searchResultsAsync,
    String query,
    AppStrings strings,
  ) {
    final trimmedQuery = query.trim();
    final ytmFilter = _toYtmFilter(_selectedFilter);
    final ytmArgs = (query: trimmedQuery, filter: ytmFilter);
    final ytmAsync = ref.watch(ytmUnifiedSearchProvider(ytmArgs));

    final isVi = strings.language == AppLanguage.vi;
    final hasFreshLocal = searchResultsAsync.hasValue;
    final hasFreshYtm = ytmAsync.hasValue;
    if (hasFreshLocal) {
      _cachedLocalResult = searchResultsAsync.value;
      _cachedResultQuery = query;
    }
    if (hasFreshYtm) {
      _cachedYtmResult = ytmAsync.value;
      _cachedResultQuery = query;
    }

    final isLoading = searchResultsAsync.isLoading ||
        searchResultsAsync.isRefreshing ||
        ytmAsync.isLoading ||
        ytmAsync.isRefreshing;
    final retainedLocal = searchResultsAsync.value ?? _cachedLocalResult;
    final retainedYtm = ytmAsync.value ?? _cachedYtmResult;
    final retainedQuery =
        (hasFreshLocal || hasFreshYtm) ? query : _cachedResultQuery;

    final bothEmpty = (retainedLocal == null || retainedLocal.isEmpty) &&
        (retainedYtm == null || retainedYtm.isEmpty);

    if (ytmAsync.hasError && searchResultsAsync.hasError && bothEmpty) {
      final error = ytmAsync.error;
      return Center(
        child: ErrorStateView(
          title: isVi ? 'Lỗi tìm kiếm' : 'Search Error',
          message: error is SocketException
              ? (isVi
                  ? 'Không có kết nối mạng. Vui lòng thử lại.'
                  : 'You appear to be offline. Check your connection and try again.')
              : (isVi
                  ? 'Không thể thực hiện tìm kiếm lúc này. Vui lòng thử lại.'
                  : 'Unable to complete your search right now. Please try again.'),
          onRetry: () {
            ref.invalidate(ytmUnifiedSearchProvider(ytmArgs));
            ref.invalidate(searchResultsProvider);
          },
        ),
      );
    }

    if (retainedLocal == null && retainedYtm == null) {
      if (isLoading) {
        return const SingleChildScrollView(
          padding: EdgeInsets.symmetric(vertical: 16),
          child: SongListSkeleton(itemCount: 8),
        );
      }
      if (ytmAsync.hasError) {
        final error = ytmAsync.error;
        return Center(
          child: ErrorStateView(
            title: isVi
                ? 'YouTube Music không khả dụng'
                : 'YouTube Music Unavailable',
            message: error is SocketException
                ? (isVi
                    ? 'Bạn đang ngoại tuyến. Hãy kiểm tra kết nối mạng và thử lại.'
                    : 'You appear to be offline. Check your connection and try again.')
                : (isVi
                    ? 'Không thể tải kết quả tìm kiếm lúc này. Vui lòng thử lại.'
                    : 'Unable to load search results right now. Please try again.'),
            onRetry: () => ref.invalidate(ytmUnifiedSearchProvider(ytmArgs)),
          ),
        );
      }
    }

    final effectiveLocal = retainedLocal ?? const SearchResult();
    final effectiveYtm = retainedYtm ?? const YtmSearchResult();

    final sections = _buildCategorySections(
      context,
      effectiveLocal,
      effectiveYtm,
      strings,
      query: retainedQuery.isNotEmpty ? retainedQuery : query,
    );

    Widget content;
    if (sections.isEmpty) {
      if (ytmAsync.hasError && !_isTestEnv) {
        final error = ytmAsync.error;
        content = Center(
          child: ErrorStateView(
            title: isVi
                ? 'YouTube Music không khả dụng'
                : 'YouTube Music Unavailable',
            message: error is SocketException
                ? (isVi
                    ? 'Bạn đang ngoại tuyến. Hãy kiểm tra kết nối mạng và thử lại.'
                    : 'You appear to be offline. Check your connection and try again.')
                : (isVi
                    ? 'Không thể tải kết quả YouTube Music lúc này. Vui lòng thử lại.'
                    : 'Unable to load YouTube Music results right now. Please try again.'),
            onRetry: () => ref.invalidate(ytmUnifiedSearchProvider(ytmArgs)),
          ),
        );
      } else {
        content = Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 185),
            child: EmptyStateView.search(
              query: query,
              onClear: _clearSearch,
            ),
          ),
        );
      }
    } else {
      content = ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 185),
        children: [
          if (ytmAsync.hasError && !_isTestEnv)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.wifi_off_rounded,
                      size: 16,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        isVi
                            ? 'Đang hiển thị kết quả trong thư viện máy (YouTube Music tạm lỗi).'
                            : 'Showing library results (YouTube Music unavailable).',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    TextButton(
                      onPressed: () =>
                          ref.invalidate(ytmUnifiedSearchProvider(ytmArgs)),
                      child: Text(isVi ? 'Thử lại' : 'Retry'),
                    ),
                  ],
                ),
              ),
            ),
          ...sections,
        ],
      );
    }

    return Column(
      children: [
        if (isLoading)
          const LinearProgressIndicator(
            key: ValueKey('search_loading_indicator'),
            minHeight: 2,
          ),
        Expanded(child: content),
      ],
    );
  }

  _TopResultEntry? _resolveTopResult(
    SearchResult localResult,
    YtmSearchResult ytmResult,
    String query,
  ) {
    // 1. Prefer YouTube Music's own Top Result card when available.
    if (ytmResult.topResult != null) {
      return _TopResultEntry.ytm(ytmResult.topResult!);
    }

    final q = query.trim().toLowerCase();
    if (q.isEmpty) return null;

    // 2. Fallback to YouTube Music songs/artists/albums when local is empty.
    if (localResult.isEmpty) {
      if (ytmResult.artists.isNotEmpty) {
        return _TopResultEntry.ytm(ytmResult.artists.first);
      }
      if (ytmResult.songs.isNotEmpty) {
        return _TopResultEntry.song(ytmResult.songs.first);
      }
      if (ytmResult.albums.isNotEmpty) {
        return _TopResultEntry.ytm(ytmResult.albums.first);
      }
      return null;
    }

    // 3. Exact/prefix local Artist -> Album -> Song match
    for (final a in localResult.artists) {
      if (a.name.toLowerCase() == q) return _TopResultEntry.artist(a);
    }
    for (final a in localResult.artists) {
      if (a.name.toLowerCase().startsWith(q)) return _TopResultEntry.artist(a);
    }
    for (final al in localResult.albums) {
      if (al.name.toLowerCase() == q) return _TopResultEntry.album(al);
    }
    for (final al in localResult.albums) {
      if (al.name.toLowerCase().startsWith(q)) return _TopResultEntry.album(al);
    }
    for (final s in localResult.songs) {
      if (s.title.toLowerCase() == q) return _TopResultEntry.song(s);
    }
    for (final s in localResult.songs) {
      if (s.title.toLowerCase().startsWith(q)) return _TopResultEntry.song(s);
    }

    if (ytmResult.songs.isNotEmpty && localResult.artists.isEmpty) {
      return _TopResultEntry.song(ytmResult.songs.first);
    }
    if (localResult.artists.isNotEmpty) {
      return _TopResultEntry.artist(localResult.artists.first);
    }
    if (localResult.albums.isNotEmpty) {
      return _TopResultEntry.album(localResult.albums.first);
    }
    if (localResult.songs.isNotEmpty) {
      return _TopResultEntry.song(localResult.songs.first);
    }
    return null;
  }

  void _openYtmItem(YtmHomeItem item, List<Song> queueContext) {
    if (item.song != null) {
      final playerService = ref.read(audioPlayerServiceProvider);
      final queue = queueContext.isNotEmpty ? queueContext : [item.song!];
      final idx = queue.indexWhere((s) => s.id == item.song!.id);
      if (idx >= 0) {
        unawaited(playerService.playQueue(queue, startIndex: idx));
      } else {
        unawaited(playerService.playQueue([item.song!, ...queue], startIndex: 0));
      }
      context.push(AppRoutes.player);
      return;
    }
    if (item.type == YtmHomeItemType.artist) {
      _applySearchQuery(item.title);
      return;
    }
    final playlist = item.playlist ??
        (item.browseId != null && item.browseId!.isNotEmpty
            ? YtmPlaylistInfo(
                id: YouTubeInnerTubeService.normalizeRawPlaylistId(
                  item.browseId!,
                ),
                browseId: item.browseId!,
                title: item.title,
                subtitle: item.subtitle,
                thumbnailUrl: item.thumbnailUrl,
              )
            : null);
    if (playlist != null) {
      context.push(AppRoutes.ytmPlaylist, extra: playlist);
    }
  }

  Widget _buildTopResultCard(
    BuildContext context,
    _TopResultEntry entry,
    List<Song> combinedSongs,
    AppStrings strings,
  ) {
    final theme = Theme.of(context);
    final semantic = AppSemanticColors.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isVi = strings.language == AppLanguage.vi;

    final Widget leading;
    final String title;
    final String subtitle;
    final IconData actionIcon;
    final String actionTooltip;
    final VoidCallback onOpen;

    switch (entry.kind) {
      case _TopResultKind.ytm:
        final item = entry.ytmItem!;
        final isArtist = item.type == YtmHomeItemType.artist;
        final isSong = item.song != null;
        leading = isArtist
            ? _buildArtistAvatar(
                context: context,
                artworkPath: item.thumbnailUrl,
                backgroundColor: isDark
                    ? theme.colorScheme.surfaceContainerHighest
                    : theme.colorScheme.primaryContainer,
                radius: 30,
              )
            : ArtworkImage(
                artworkPath: item.thumbnailUrl,
                size: 60,
                borderRadius: BorderRadius.circular(14),
              );
        title = item.title;
        subtitle = item.subtitle.isNotEmpty ? item.subtitle : 'YouTube Music';
        actionIcon =
            isSong ? Icons.play_arrow_rounded : Icons.arrow_forward_rounded;
        actionTooltip = isSong
            ? (isVi ? 'Phát ngay' : 'Play')
            : (isVi ? 'Mở' : 'Open');
        onOpen = () => _openYtmItem(item, combinedSongs);
        break;
      case _TopResultKind.artist:
        final artist = entry.artist!;
        leading = _buildArtistAvatar(
          context: context,
          artworkPath: artist.artworkPath,
          backgroundColor: isDark
              ? theme.colorScheme.surfaceContainerHighest
              : theme.colorScheme.primaryContainer,
          radius: 30,
        );
        title = artist.name;
        subtitle =
            '${isVi ? 'Nghệ sĩ' : 'Artist'} • ${artist.songCount} ${strings.filterSongs.toLowerCase()}';
        actionIcon = Icons.arrow_forward_rounded;
        actionTooltip = isVi ? 'Mở nghệ sĩ' : 'Open artist';
        onOpen = () => context.push(
              '${AppRoutes.artist}?artistName=${Uri.encodeComponent(artist.name)}',
            );
        break;
      case _TopResultKind.album:
        final album = entry.album!;
        leading = ArtworkImage(
          artworkPath: album.artworkPath,
          size: 60,
          borderRadius: BorderRadius.circular(14),
        );
        title = album.name;
        subtitle = '${isVi ? 'Album' : 'Album'} • ${album.artist}';
        actionIcon = Icons.arrow_forward_rounded;
        actionTooltip = isVi ? 'Mở album' : 'Open album';
        onOpen = () => context.push(
              '${AppRoutes.album}?albumName=${Uri.encodeComponent(album.name)}',
            );
        break;
      case _TopResultKind.song:
        final song = entry.song!;
        leading = ArtworkImage(
          artworkPath: song.artworkPath,
          size: 60,
          borderRadius: BorderRadius.circular(14),
        );
        title = song.title;
        subtitle = '${isVi ? 'Bài hát' : 'Song'} • ${song.artist}';
        actionIcon = Icons.play_arrow_rounded;
        actionTooltip = isVi ? 'Phát ngay' : 'Play';
        onOpen = () {
          final playerService = ref.read(audioPlayerServiceProvider);
          final index = combinedSongs.indexWhere((s) => s.id == song.id);
          unawaited(
            playerService.playQueue(
              combinedSongs.isNotEmpty ? combinedSongs : [song],
              startIndex: index >= 0 ? index : 0,
            ),
          );
          context.push(AppRoutes.player);
        };
        break;
    }

    return Material(
      key: const ValueKey('search_top_result_card'),
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onOpen,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: isDark
                  ? semantic.borderSubtle
                  : theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Row(
            children: [
              leading,
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Semantics(
                button: true,
                label: actionTooltip,
                excludeSemantics: true,
                child: Tooltip(
                  message: actionTooltip,
                  child: Material(
                    color: theme.colorScheme.primary,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: onOpen,
                      child: SizedBox(
                        width: kMinInteractiveDimension,
                        height: kMinInteractiveDimension,
                        child: Icon(
                          actionIcon,
                          color: theme.colorScheme.onPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildCategorySections(
    BuildContext context,
    SearchResult localResult,
    YtmSearchResult ytmResult,
    AppStrings strings, {
    String query = '',
  }) {
    final widgets = <Widget>[];
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isVi = strings.language == AppLanguage.vi;

    // Combine YouTube Music songs (primary) + non-duplicate local songs.
    final combinedSongs = <Song>[];
    final seenSongKeys = <String>{};
    String songDedupKey(Song s) {
      final vid = YouTubeMusicService.extractVideoId(s.filePath);
      if (vid != null && vid.isNotEmpty) return 'ytm:$vid';
      return '${s.title.trim().toLowerCase()}|${s.artist.trim().toLowerCase()}';
    }

    for (final s in ytmResult.songs) {
      if (seenSongKeys.add(songDedupKey(s))) combinedSongs.add(s);
    }
    for (final s in localResult.songs) {
      if (seenSongKeys.add(songDedupKey(s))) combinedSongs.add(s);
    }

    final topResult = _selectedFilter == _SearchFilter.all
        ? _resolveTopResult(localResult, ytmResult, query)
        : null;

    if (topResult != null) {
      widgets.add(
        _buildSectionHeader(isVi ? 'Kết quả hàng đầu' : 'Top Result'),
      );
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _buildTopResultCard(context, topResult, combinedSongs, strings),
        ),
      );
    }

    final topSongId = topResult?.kind == _TopResultKind.song
        ? topResult!.song?.id
        : (topResult?.kind == _TopResultKind.ytm
            ? topResult!.ytmItem?.song?.id
            : null);
    final remainingSongs = topSongId != null
        ? combinedSongs.where((s) => s.id != topSongId).toList()
        : combinedSongs;

    final topLocalArtistName =
        topResult?.kind == _TopResultKind.artist ? topResult!.artist!.name : null;
    final remainingLocalArtists = topLocalArtistName != null
        ? localResult.artists.where((a) => a.name != topLocalArtistName).toList()
        : localResult.artists;
    final topYtmArtistId = (topResult?.kind == _TopResultKind.ytm &&
            topResult!.ytmItem?.type == YtmHomeItemType.artist)
        ? topResult.ytmItem!.id
        : null;
    final remainingYtmArtists = topYtmArtistId != null
        ? ytmResult.artists.where((a) => a.id != topYtmArtistId).toList()
        : ytmResult.artists;

    final topLocalAlbumName =
        topResult?.kind == _TopResultKind.album ? topResult!.album!.name : null;
    final remainingLocalAlbums = topLocalAlbumName != null
        ? localResult.albums.where((al) => al.name != topLocalAlbumName).toList()
        : localResult.albums;
    final topYtmAlbumId = (topResult?.kind == _TopResultKind.ytm &&
            topResult!.ytmItem?.type == YtmHomeItemType.album)
        ? topResult.ytmItem!.id
        : null;
    final remainingYtmAlbums = topYtmAlbumId != null
        ? ytmResult.albums.where((al) => al.id != topYtmAlbumId).toList()
        : ytmResult.albums;

    final topYtmPlaylistId = (topResult?.kind == _TopResultKind.ytm &&
            topResult!.ytmItem?.type == YtmHomeItemType.playlist)
        ? topResult.ytmItem!.id
        : null;
    final remainingYtmPlaylists = topYtmPlaylistId != null
        ? ytmResult.playlists.where((p) => p.id != topYtmPlaylistId).toList()
        : ytmResult.playlists;

    // Songs Section (YouTube Music primary + local deduplicated)
    if ((_selectedFilter == _SearchFilter.all ||
            _selectedFilter == _SearchFilter.songs) &&
        remainingSongs.isNotEmpty) {
      widgets.add(
        _buildSectionHeader('${strings.filterSongs} (${remainingSongs.length})'),
      );
      for (final song in remainingSongs) {
        final isYtm = YouTubeMusicService.isYouTubeSong(song);
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: isYtm
                ? _SquareResultCard(
                    isDark: isDark,
                    leading: ArtworkImage(
                      artworkPath: song.artworkPath,
                      size: 50,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    title: song.title,
                    subtitle: song.duration > 0
                        ? '${song.artist} • ${AppUtils.formatDuration(song.duration)}'
                        : song.artist,
                    trailingIcon: Icons.play_arrow_rounded,
                    onTap: () {
                      final playerService =
                          ref.read(audioPlayerServiceProvider);
                      final index =
                          combinedSongs.indexWhere((s) => s.id == song.id);
                      unawaited(
                        playerService.playQueue(
                          combinedSongs,
                          startIndex: index >= 0 ? index : 0,
                        ),
                      );
                      context.push(AppRoutes.player);
                    },
                  )
                : Material(
                    color: theme.colorScheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(16),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: SongListTile(
                        song: song,
                        showFavoriteButton: true,
                        onTap: () {
                          final playerService =
                              ref.read(audioPlayerServiceProvider);
                          final index =
                              combinedSongs.indexWhere((s) => s.id == song.id);
                          playerService.playQueue(
                            combinedSongs,
                            startIndex: index >= 0 ? index : 0,
                          );
                          context.push(AppRoutes.player);
                        },
                        onFavoriteToggle: () async {
                          await ref
                              .read(favoritesRepositoryProvider)
                              .toggleFavorite(song.id);
                          ref.invalidate(favoriteSongsProvider);
                          ref.invalidate(searchResultsProvider);
                        },
                      ),
                    ),
                  ),
          ),
        );
      }
    }

    // Artists Section (YouTube Music + local)
    final totalArtists =
        remainingYtmArtists.length + remainingLocalArtists.length;
    if ((_selectedFilter == _SearchFilter.all ||
            _selectedFilter == _SearchFilter.artists) &&
        totalArtists > 0) {
      widgets.add(
        _buildSectionHeader('${strings.filterArtists} ($totalArtists)'),
      );
      for (final artist in remainingYtmArtists) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _SquareResultCard(
              isDark: isDark,
              leading: _buildArtistAvatar(
                context: context,
                artworkPath: artist.thumbnailUrl,
                backgroundColor: isDark
                    ? theme.colorScheme.surfaceContainerHighest
                    : theme.colorScheme.primaryContainer,
              ),
              title: artist.title,
              subtitle: artist.subtitle.isNotEmpty
                  ? artist.subtitle
                  : 'YouTube Music',
              onTap: () => _openYtmItem(artist, combinedSongs),
            ),
          ),
        );
      }
      for (final artist in remainingLocalArtists) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _SquareResultCard(
              isDark: isDark,
              leading: _buildArtistAvatar(
                context: context,
                artworkPath: artist.artworkPath,
                backgroundColor: isDark
                    ? theme.colorScheme.surfaceContainerHighest
                    : theme.colorScheme.primaryContainer,
              ),
              title: artist.name,
              subtitle:
                  '${artist.songCount} ${strings.filterSongs.toLowerCase()} • ${artist.albumCount} ${strings.filterAlbums.toLowerCase()}',
              onTap: () {
                context.push(
                  '${AppRoutes.artist}?artistName=${Uri.encodeComponent(artist.name)}',
                );
              },
            ),
          ),
        );
      }
    }

    // Albums Section (YouTube Music + local)
    final totalAlbums = remainingYtmAlbums.length + remainingLocalAlbums.length;
    if ((_selectedFilter == _SearchFilter.all ||
            _selectedFilter == _SearchFilter.albums) &&
        totalAlbums > 0) {
      widgets.add(
        _buildSectionHeader('${strings.filterAlbums} ($totalAlbums)'),
      );
      for (final album in remainingYtmAlbums) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _SquareResultCard(
              isDark: isDark,
              leading: ArtworkImage(
                artworkPath: album.thumbnailUrl,
                size: 50,
                borderRadius: BorderRadius.circular(12),
              ),
              title: album.title,
              subtitle: album.subtitle.isNotEmpty
                  ? album.subtitle
                  : 'YouTube Music',
              onTap: () => _openYtmItem(album, combinedSongs),
            ),
          ),
        );
      }
      for (final album in remainingLocalAlbums) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _SquareResultCard(
              isDark: isDark,
              leading: ArtworkImage(
                artworkPath: album.artworkPath,
                size: 50,
                borderRadius: BorderRadius.circular(12),
              ),
              title: album.name,
              subtitle:
                  '${album.artist}${album.year > 0 ? ' • ${album.year}' : ''} • ${album.songCount} ${strings.filterSongs.toLowerCase()}',
              onTap: () {
                context.push(
                  '${AppRoutes.album}?albumName=${Uri.encodeComponent(album.name)}',
                );
              },
            ),
          ),
        );
      }
    }

    // Playlists Section (under All — YouTube Music + local)
    final totalPlaylists =
        remainingYtmPlaylists.length + localResult.playlists.length;
    if (_selectedFilter == _SearchFilter.all && totalPlaylists > 0) {
      widgets.add(
        _buildSectionHeader('${strings.filterPlaylists} ($totalPlaylists)'),
      );
      for (final playlist in remainingYtmPlaylists) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _SquareResultCard(
              isDark: isDark,
              leading: ArtworkImage(
                artworkPath: playlist.thumbnailUrl,
                size: 50,
                borderRadius: BorderRadius.circular(12),
              ),
              title: playlist.title,
              subtitle: playlist.subtitle.isNotEmpty
                  ? playlist.subtitle
                  : 'YouTube Music',
              onTap: () => _openYtmItem(playlist, combinedSongs),
            ),
          ),
        );
      }
      for (final playlist in localResult.playlists) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _SquareResultCard(
              isDark: isDark,
              leading: Container(
                width: 50,
                height: 50,
                decoration: BoxDecoration(
                  color: isDark
                      ? theme.colorScheme.surfaceContainerHighest
                      : theme.colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.queue_music_rounded),
              ),
              title: playlist.name,
              subtitle: playlist.description.isNotEmpty
                  ? playlist.description
                  : 'Playlist',
              onTap: () {
                context.push(
                  '${AppRoutes.playlistDetail}?playlistId=${playlist.id}',
                );
              },
            ),
          ),
        );
      }
    }

    // Genres Section (under All)
    if (_selectedFilter == _SearchFilter.all && localResult.genres.isNotEmpty) {
      widgets.add(
        _buildSectionHeader(
          '${strings.browseGenres} (${localResult.genres.length})',
        ),
      );
      for (final genre in localResult.genres) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _SquareResultCard(
              isDark: isDark,
              leading: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: isDark
                      ? theme.colorScheme.surfaceContainerHighest
                      : theme.colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.category_rounded, size: 20),
              ),
              title: genre,
              subtitle: strings.browseGenres,
              trailingIcon: Icons.search_rounded,
              onTap: () => _applySearchQuery(genre),
            ),
          ),
        );
      }
    }

    return widgets;
  }

  Widget _buildArtistAvatar({
    required BuildContext context,
    required String? artworkPath,
    required Color backgroundColor,
    double radius = 24,
  }) {
    final trimmed = artworkPath?.trim();
    ImageProvider? imageProvider;
    if (trimmed != null && trimmed.isNotEmpty) {
      final pixelRatio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
      final cachePx = ((radius * 2) * pixelRatio).round().clamp(64, 256);
      final ImageProvider baseProvider =
          (trimmed.startsWith('http://') || trimmed.startsWith('https://'))
              ? NetworkImage(trimmed)
              : FileImage(File(trimmed));
      imageProvider = ResizeImage(baseProvider, width: cachePx, height: cachePx);
    }

    return CircleAvatar(
      radius: radius,
      backgroundColor: backgroundColor,
      backgroundImage: imageProvider,
      onBackgroundImageError: imageProvider != null ? (_, _) {} : null,
      child: imageProvider == null ? const Icon(Icons.person_rounded) : null,
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 8),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: 0.4,
              color: Theme.of(context).colorScheme.primary,
            ),
      ),
    );
  }
}

class _SquareResultCard extends StatelessWidget {
  const _SquareResultCard({
    required this.isDark,
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.trailingIcon = Icons.chevron_right_rounded,
  });

  final bool isDark;
  final Widget leading;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final IconData trailingIcon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = AppSemanticColors.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isDark
                  ? semantic.borderSubtle
                  : theme.colorScheme.outlineVariant.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            children: [
              leading,
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                trailingIcon,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
