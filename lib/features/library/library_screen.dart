import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../models/track.dart';
import '../../providers/providers.dart';
import '../../theme/app_theme.dart';
import '../../theme/mood_colors.dart';
import '../../utils/app_error.dart';
import '../../utils/playback_navigation.dart';
import '../../widgets/app_header.dart';
import '../../widgets/classify_progress_banner.dart';
import '../../widgets/header_actions.dart';
import '../../widgets/skeleton_loader.dart';
import '../../widgets/track_list_tools.dart';
import '../../widgets/track_options_sheet.dart';
import '../../widgets/track_tile.dart';

/// Onglet « Bibliothèque » : la liste complète des morceaux.
///
/// Structure, de haut en bas :
///  1. une carte de résumé (nombre, durée, Tout lire / Aléatoire) qui défile ;
///  2. une barre d'outils ÉPINGLÉE : recherche instantanée, tri, filtre de
///     durée — toujours à portée de pouce, même au milieu de 5 000 morceaux ;
///  3. une rangée de filtres rapides (Favoris, ambiances avec leur nombre de
///     morceaux, Non classés) ;
///  4. la liste.
///
/// La recherche et les filtres rapides sont locaux à cet écran : ils ne
/// touchent pas à l'état partagé du `trackProvider` (la liste d'accueil n'est
/// donc pas modifiée en passant ici). Tirer la liste vers le bas relance le
/// scan de la bibliothèque.
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

/// Filtre rapide actif (un seul à la fois).
enum _Quick { all, liked, unclassified, mood }

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  /// Hauteur de la barre d'outils épinglée.
  static const double _toolbarHeight = 56;

  final ScrollController _scrollController = ScrollController();
  final GlobalKey _headerKey = GlobalKey();
  final GlobalKey _toolbarKey = GlobalKey();
  final GlobalKey _chipsKey = GlobalKey();
  final GlobalKey _bannerKey = GlobalKey();

  // L'ordre doit suivre celui des slivers au-dessus de la liste.
  late final TrackListLocator _locator = TrackListLocator(
    controller: _scrollController,
    leadingKeys: [_headerKey, _toolbarKey, _chipsKey, _bannerKey],
  );

  // --- Recherche et filtres locaux -------------------------------------
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  Timer? _debounce;
  String _query = '';
  _Quick _quick = _Quick.all;
  MoodType? _mood;

  // --- Caches de calcul (jamais de setState depuis build) ---------------
  List<Track>? _source;
  Map<int, String> _haystack = {};
  Map<MoodType, int> _moodCounts = {};
  int _likedCount = 0;
  int _unclassifiedCount = 0;
  String _cachedQuery = '';
  _Quick _cachedQuick = _Quick.all;
  MoodType? _cachedMood;
  List<Track> _visible = const <Track>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Le scan de la bibliothèque audio est déjà fait à l'ouverture de
      // l'app, derrière l'écran de démarrage (StartupGate) : la liste est
      // donc prête dès le premier affichage. Les relances manuelles du scan
      // (tirer pour actualiser, menu) restent possibles.
      ref.read(customMoodProvider.notifier).loadMoods();

      // Démarre le suivi des écoutes réelles dès l'ouverture de l'app,
      // sans attendre que l'utilisateur visite « Découvertes ».
      ref.read(playbackStatsProvider);

      _requestNotificationPermission();
    });
  }

  Future<void> _requestNotificationPermission() async {
    try {
      final status = await Permission.notification.status;
      if (status.isGranted) return;

      if (status.isPermanentlyDenied) {
        // Après un refus définitif, Android ne réaffichera plus jamais la
        // boîte système : request() renverrait « denied » en silence. Le
        // seul chemin restant est la page de réglages de l'app.
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text(
                "La notification de lecture est désactivée. Active-la dans "
                "les paramètres de l'app pour la voir apparaître.",
              ),
              action: SnackBarAction(
                label: 'Paramètres',
                onPressed: openAppSettings,
              ),
            ),
          );
        }
        return;
      }

      await Permission.notification.request();
    } catch (_) {
      // Non critique : la lecture fonctionne quoi qu'il arrive.
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _searchFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  // ======================================================================
  // Recherche / filtres locaux
  // ======================================================================

  static const String _accFrom = 'àáâãäåçèéêëìíîïñòóôõöùúûüýÿœ';
  static const String _accTo = 'aaaaaaceeeeiiiinooooouuuuyyo';
  static final Map<int, String> _accMap = {
    for (var i = 0; i < _accFrom.length; i++)
      _accFrom.codeUnitAt(i): _accTo[i],
  };

  /// Minuscules sans accents : « eleve » trouve « Élève ».
  static String _fold(String input) {
    final lower = input.toLowerCase();
    final out = StringBuffer();
    for (final unit in lower.codeUnits) {
      out.write(_accMap[unit] ?? String.fromCharCode(unit));
    }
    return out.toString();
  }

  void _recount(List<Track> src) {
    final counts = <MoodType, int>{};
    var liked = 0;
    var unclassified = 0;
    for (final t in src) {
      if (t.isLiked) liked++;
      final m = t.mood;
      if (m == null || m == MoodType.unknown) {
        unclassified++;
      } else {
        counts[m] = (counts[m] ?? 0) + 1;
      }
      final s = t.effectiveSecondaryMood;
      if (s != null) counts[s] = (counts[s] ?? 0) + 1;
    }
    _moodCounts = counts;
    _likedCount = liked;
    _unclassifiedCount = unclassified;
  }

  /// Liste réellement affichée : [src] (déjà filtrée par durée et triée par
  /// le provider) passée dans la recherche et le filtre rapide. Résultat
  /// mémorisé : rien n'est recalculé tant que la source et les filtres ne
  /// bougent pas.
  List<Track> _computeVisible(List<Track> src) {
    var dirty = false;
    if (!identical(src, _source)) {
      _source = src;
      _haystack = {};
      _recount(src);
      dirty = true;
    }

    final q = _fold(_query.trim());
    if (!dirty &&
        q == _cachedQuery &&
        _quick == _cachedQuick &&
        _mood == _cachedMood) {
      return _visible;
    }
    _cachedQuery = q;
    _cachedQuick = _quick;
    _cachedMood = _mood;

    if (q.isEmpty && _quick == _Quick.all) {
      _visible = src;
      return _visible;
    }

    Iterable<Track> it = src;
    switch (_quick) {
      case _Quick.all:
        break;
      case _Quick.liked:
        it = it.where((t) => t.isLiked);
      case _Quick.unclassified:
        it = it.where((t) => t.mood == null || t.mood == MoodType.unknown);
      case _Quick.mood:
        final m = _mood;
        if (m != null) it = it.where((t) => t.hasMood(m));
    }

    if (q.isNotEmpty) {
      if (_haystack.isEmpty) {
        for (final t in src) {
          _haystack[t.id] = _fold('${t.title} ${t.artist} ${t.album ?? ''}');
        }
      }
      final tokens = q.split(' ').where((s) => s.isNotEmpty).toList();
      it = it.where((t) {
        final h = _haystack[t.id] ?? '';
        for (final token in tokens) {
          if (!h.contains(token)) return false;
        }
        return true;
      });
    }

    _visible = it.toList();
    return _visible;
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 180), () {
      if (mounted) setState(() => _query = value);
    });
  }

  void _clearSearch() {
    _debounce?.cancel();
    _searchController.clear();
    setState(() => _query = '');
  }

  void _resetLocalFilters() {
    _debounce?.cancel();
    _searchController.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _query = '';
      _quick = _Quick.all;
      _mood = null;
    });
  }

  void _selectQuick(_Quick quick, {MoodType? mood}) {
    setState(() {
      // Retoucher la pastille déjà active la désactive.
      final same = _quick == quick && _mood == mood;
      _quick = same ? _Quick.all : quick;
      _mood = same ? null : mood;
    });
  }

  Future<void> _refresh() async {
    await ref.read(trackProvider.notifier).scanAndLoadTracks();
  }

  // ======================================================================
  // Build
  // ======================================================================

  @override
  Widget build(BuildContext context) {
    ref.listen(trackProvider, (previous, next) {
      if (next.error != null && next.error != previous?.error) {
        showAppError(context, next.error!);
      }
    });

    // On ne s'abonne qu'aux champs réellement affichés par cet écran. Les
    // autres changements de l'état (progression du classement, erreur,
    // recherche gérée localement...) ne reconstruisent donc plus toute la
    // liste. Les valeurs (tracks, filteredTracks...) sont des listes
    // remplacées à chaque mise à jour : leur identité suffit à détecter un
    // changement. La progression du classement est suivie à part, dans le
    // bandeau lui-même (voir `_ClassifyBanner`).
    ref.watch(trackProvider.select((s) => (
          s.tracks,
          s.filteredTracks,
          s.isLoading,
          s.sortOption,
          s.minDurationSeconds,
          s.isClassifying,
        )));
    final trackState = ref.read(trackProvider);
    // Seul l'id compte ici : évite de reconstruire la liste à chaque mise à
    // jour des métadonnées du morceau en cours.
    final currentId =
        ref.watch(currentTrackProvider.select((v) => v.valueOrNull?.id));

    final source = trackState.filteredTracks;
    final visible = _computeVisible(source);
    final hasLocalFilters = _query.trim().isNotEmpty || _quick != _Quick.all;
    final showTools = trackState.tracks.isNotEmpty;

    return Scaffold(
      backgroundColor: AppTheme.backgroundPrimary,
      body: Container(
        decoration: BoxDecoration(gradient: AppTheme.screenGradient),
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              AppHeader.tab(
                title: 'Aura',
                actions: [
                  const HeaderActions(),
                  AppHeaderButton(
                    icon: Icons.more_horiz_rounded,
                    tooltip: 'Plus d\'options',
                    onTap: () => _showMenuSheet(context),
                  ),
                ],
              ),
              Expanded(
                child: Stack(
                  children: [
                    TrackListScrollbar(
                      controller: _scrollController,
                      child: RefreshIndicator(
                        onRefresh: _refresh,
                        color: AppTheme.accentPrimary,
                        backgroundColor: AppTheme.backgroundCardElevated,
                        child: CustomScrollView(
                          controller: _scrollController,
                          // Lignes (et pochettes) construites ~9 lignes avant
                          // leur entrée à l'écran (250 px par défaut) : les
                          // images ont le temps d'être décodées, plus de
                          // « pop-in » pendant un défilement rapide.
                          cacheExtent: 700,
                          physics: const BouncingScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(),
                          ),
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          slivers: [
                            SliverToBoxAdapter(
                              child: KeyedSubtree(
                                key: _headerKey,
                                child: _buildHero(
                                  trackState,
                                  visible,
                                  hasLocalFilters,
                                ),
                              ),
                            ),

                            if (showTools)
                              SliverPersistentHeader(
                                pinned: true,
                                delegate: _PinnedBarDelegate(
                                  extent: _toolbarHeight,
                                  child: KeyedSubtree(
                                    key: _toolbarKey,
                                    child: _buildToolbar(trackState),
                                  ),
                                ),
                              ),

                            if (showTools && !trackState.isLoading)
                              SliverToBoxAdapter(
                                child: KeyedSubtree(
                                  key: _chipsKey,
                                  child: _buildChips(trackState, source),
                                ),
                              ),

                            if (trackState.isClassifying)
                              SliverToBoxAdapter(
                                child: KeyedSubtree(
                                  key: _bannerKey,
                                  child: const _ClassifyBanner(),
                                ),
                              ),

                            if (trackState.isLoading)
                              SliverList(
                                delegate: SliverChildBuilderDelegate(
                                  (context, _) => SkeletonLoader.trackTile(),
                                  childCount: 5,
                                ),
                              )
                            else if (visible.isEmpty)
                              SliverToBoxAdapter(
                                child: _buildEmptyState(
                                  trackState,
                                  hasLocalFilters,
                                ),
                              )
                            else
                              SliverList(
                                delegate: SliverChildBuilderDelegate(
                                  (context, index) {
                                    final track = visible[index];
                                    final isPlaying =
                                        currentId == track.id.toString();
                                    return KeyedSubtree(
                                      key: _locator.keyFor(track.id),
                                      child: TrackTile(
                                        track: track,
                                        index: index,
                                        isPlaying: isPlaying,
                                        onTap: () {
                                          FocusManager.instance.primaryFocus
                                              ?.unfocus();
                                          openPlayer(
                                            context,
                                            track: track,
                                            tracks: visible,
                                          );
                                        },
                                        onPlay: () => togglePlayTrack(
                                            ref, track, visible),
                                        onMore: () => showTrackOptionsSheet(
                                            context, ref, track),
                                      ),
                                    );
                                  },
                                  childCount: visible.length,
                                  // Pas de KeepAlive ni d'index sémantique
                                  // par ligne : sur des milliers de
                                  // morceaux, c'est du travail inutile au
                                  // scroll.
                                  addAutomaticKeepAlives: false,
                                  addSemanticIndexes: false,
                                ),
                              ),

                            // Marge basse pour le mini-lecteur et la barre
                            // d'onglets.
                            const SliverToBoxAdapter(
                              child: SizedBox(height: 120),
                            ),
                          ],
                        ),
                      ),
                    ),
                    LocateTrackButton(
                      locator: _locator,
                      tracks: visible,
                      bottom: 100,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ======================================================================
  // Carte de résumé
  // ======================================================================

  String _formatTotal(int ms) {
    final totalMinutes = Duration(milliseconds: ms).inMinutes;
    final h = totalMinutes ~/ 60;
    final m = totalMinutes % 60;
    if (h == 0) return '$m min';
    return '$h h ${m.toString().padLeft(2, '0')} min';
  }

  IconData _sortIcon(TrackSortOption option) {
    switch (option) {
      case TrackSortOption.nameAsc:
      case TrackSortOption.nameDesc:
        return Icons.sort_by_alpha_rounded;
      case TrackSortOption.dateNewest:
      case TrackSortOption.dateOldest:
        return Icons.schedule_rounded;
    }
  }

  /// Carte de résumé : icône, titre, « n morceaux · durée · tri » et les
  /// deux actions de lecture. Elle porte sur la liste AFFICHÉE : avec une
  /// recherche ou un filtre actif, « Tout lire » joue les résultats.
  Widget _buildHero(
    TrackState trackState,
    List<Track> visible,
    bool filtered,
  ) {
    final hasTracks = visible.isNotEmpty;
    final total = trackState.filteredTracks.length;

    var totalMs = 0;
    for (final t in visible) {
      totalMs += t.duration ?? 0;
    }

    final String summary;
    if (trackState.isLoading && trackState.tracks.isEmpty) {
      summary = 'Chargement de la bibliothèque…';
    } else if (!hasTracks) {
      summary = 'Aucun morceau à afficher';
    } else {
      final count = filtered
          ? '${visible.length} sur $total morceaux'
          : '${visible.length} morceau${visible.length > 1 ? 'x' : ''}';
      summary = [
        count,
        if (totalMs > 0) _formatTotal(totalMs),
        trackState.sortOption.label,
      ].join(' · ');
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(
        AppTheme.spacingL,
        AppTheme.spacingS,
        AppTheme.spacingL,
        AppTheme.spacingS,
      ),
      padding: const EdgeInsets.all(AppTheme.spacingL),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppTheme.radiusXL),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppTheme.brandTop.withValues(alpha: 0.22),
            AppTheme.brandBottom.withValues(alpha: 0.08),
            AppTheme.backgroundCard,
          ],
        ),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  gradient: AppTheme.brandGradient,
                  boxShadow: AppTheme.coloredShadow(AppTheme.accentPrimary),
                ),
                child: Icon(
                  filtered
                      ? Icons.filter_list_rounded
                      : Icons.library_music_rounded,
                  size: 26,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: AppTheme.spacingM),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      filtered ? 'Sélection' : 'Tous les morceaux',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.headlineMedium.copyWith(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      summary,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.bodySmall
                          .copyWith(color: AppTheme.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTheme.spacingL),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: _LibraryActionButton(
                  label: 'Tout lire',
                  icon: Icons.play_arrow_rounded,
                  onTap: hasTracks ? () => playAll(context, visible) : null,
                ),
              ),
              const SizedBox(width: AppTheme.spacingM),
              Expanded(
                flex: 2,
                child: _LibraryActionButton(
                  label: 'Aléatoire',
                  icon: Icons.shuffle_rounded,
                  glass: true,
                  onTap:
                      hasTracks ? () => playShuffled(context, visible) : null,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ======================================================================
  // Barre d'outils épinglée : recherche, tri, filtre de durée
  // ======================================================================

  Widget _buildToolbar(TrackState trackState) {
    final hasDuration = trackState.minDurationSeconds != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppTheme.spacingL,
        AppTheme.spacingS,
        AppTheme.spacingXS,
        AppTheme.spacingS,
      ),
      child: Row(
        children: [
          Expanded(
            child: _SearchField(
              controller: _searchController,
              focusNode: _searchFocus,
              onChanged: _onQueryChanged,
              onClear: _clearSearch,
            ),
          ),
          const SizedBox(width: AppTheme.spacingXS),
          _ToolbarButton(
            icon: _sortIcon(trackState.sortOption),
            tooltip: 'Trier : ${trackState.sortOption.label}',
            onTap: () => _showSortMenu(trackState.sortOption),
          ),
          _ToolbarButton(
            icon: Icons.timer_outlined,
            tooltip: 'Masquer les morceaux courts',
            active: hasDuration,
            onTap: _showMinDurationSheet,
          ),
        ],
      ),
    );
  }

  // ======================================================================
  // Filtres rapides
  // ======================================================================

  Widget _buildChips(TrackState trackState, List<Track> source) {
    final minSeconds = trackState.minDurationSeconds;
    final moods = _moodCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final chips = <Widget>[
      if (minSeconds != null)
        _FilterChip(
          label: 'Courts masqués (< ${_formatSeconds(minSeconds)})',
          icon: Icons.timer_outlined,
          trailingIcon: Icons.close_rounded,
          selected: true,
          onTap: () =>
              ref.read(trackProvider.notifier).setMinDurationFilter(null),
        ),
      _FilterChip(
        label: 'Tous',
        count: source.length,
        selected: _quick == _Quick.all,
        onTap: () => setState(() {
          _quick = _Quick.all;
          _mood = null;
        }),
      ),
      if (_likedCount > 0)
        _FilterChip(
          label: 'Favoris',
          icon: Icons.favorite_rounded,
          color: AppTheme.accentWarm,
          count: _likedCount,
          selected: _quick == _Quick.liked,
          onTap: () => _selectQuick(_Quick.liked),
        ),
      for (final entry in moods)
        _FilterChip(
          label: entry.key.displayName,
          icon: entry.key.iconData,
          color: MoodColors.forMood(entry.key).primary,
          count: entry.value,
          selected: _quick == _Quick.mood && _mood == entry.key,
          onTap: () => _selectQuick(_Quick.mood, mood: entry.key),
        ),
      if (_unclassifiedCount > 0)
        _FilterChip(
          label: 'Non classés',
          icon: Icons.help_outline_rounded,
          count: _unclassifiedCount,
          selected: _quick == _Quick.unclassified,
          onTap: () => _selectQuick(_Quick.unclassified),
        ),
    ];

    return SizedBox(
      height: 56,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.symmetric(
          horizontal: AppTheme.spacingL,
          vertical: AppTheme.spacingS,
        ),
        itemCount: chips.length,
        itemBuilder: (_, i) => chips[i],
        separatorBuilder: (_, _) => const SizedBox(width: AppTheme.spacingS),
      ),
    );
  }

  // ======================================================================
  // Feuilles : tri, durée minimale, menu
  // ======================================================================

  void _showSortMenu(TrackSortOption current) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _SheetFrame(
        children: [
          Padding(
            padding:
                const EdgeInsets.symmetric(horizontal: AppTheme.spacingXL),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text('Trier par', style: AppTheme.headlineMedium),
            ),
          ),
          const SizedBox(height: AppTheme.spacingS),
          for (final option in TrackSortOption.values)
            ListTile(
              selected: option == current,
              selectedColor: AppTheme.accentPrimary,
              selectedTileColor: AppTheme.accentPrimary.withValues(alpha: 0.10),
              leading: Icon(
                _sortIcon(option),
                color: option == current
                    ? AppTheme.accentPrimary
                    : AppTheme.textSecondary,
              ),
              title: Text(
                option.label,
                style: AppTheme.bodyLarge.copyWith(
                  color: option == current
                      ? AppTheme.accentPrimary
                      : AppTheme.textPrimary,
                  fontWeight:
                      option == current ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
              trailing: option == current
                  ? Icon(Icons.check_rounded, color: AppTheme.accentPrimary)
                  : null,
              onTap: () {
                ref.read(trackProvider.notifier).setSortOption(option);
                Navigator.pop(sheetContext);
              },
            ),
        ],
      ),
    );
  }

  Future<void> _showMinDurationSheet() async {
    final current = ref.read(trackProvider).minDurationSeconds;
    final choice = await showModalBottomSheet<_DurationChoice>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => _SheetFrame(
        children: [_MinDurationContent(current: current)],
      ),
    );
    if (choice == null || !mounted) return;
    ref.read(trackProvider.notifier).setMinDurationFilter(choice.seconds);
  }

  void _showMenuSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _SheetFrame(
        children: [
          _buildMenuOption(
            icon: Icons.refresh_rounded,
            title: 'Rescanner la bibliothèque',
            subtitle: 'Cherche les nouveaux fichiers audio',
            onTap: () {
              Navigator.pop(sheetContext);
              ref.read(trackProvider.notifier).scanAndLoadTracks();
            },
          ),
          _buildMenuOption(
            icon: Icons.mood_rounded,
            title: 'Classifier tous les morceaux',
            subtitle: 'Attribue une ambiance aux morceaux non classés',
            onTap: () {
              Navigator.pop(sheetContext);
              _classifyAllTracks();
            },
          ),
          const Divider(color: AppTheme.divider),
          _buildMenuOption(
            icon: Icons.delete_sweep_rounded,
            title: 'Supprimer tout',
            color: AppTheme.accentError,
            onTap: () {
              Navigator.pop(sheetContext);
              _confirmClearAllTracks(context);
            },
          ),
        ],
      ),
    );
  }

  Widget _buildMenuOption({
    required IconData icon,
    required String title,
    String? subtitle,
    Color? color,
    required VoidCallback onTap,
  }) {
    return ListTile(
      leading: Icon(icon, color: color ?? AppTheme.textPrimary),
      title: Text(
        title,
        style: AppTheme.bodyLarge.copyWith(color: color ?? AppTheme.textPrimary),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              style: AppTheme.bodySmall.copyWith(color: AppTheme.textSecondary),
            ),
      onTap: onTap,
    );
  }

  void _classifyAllTracks() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.backgroundSecondary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusL),
        ),
        title:
            Text('Classifier tous les morceaux', style: AppTheme.headlineMedium),
        content: Text(
          'Voulez-vous classifier tous les morceaux non classifiés ? '
          'Cela peut prendre du temps selon le nombre de morceaux.',
          style: AppTheme.bodyMedium,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Annuler', style: TextStyle(color: AppTheme.textSecondary)),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              ref.read(trackProvider.notifier).classifyAllUnclassified();
            },
            child: Text('Classifier', style: TextStyle(color: AppTheme.accentPrimary)),
          ),
        ],
      ),
    );
  }

  void _confirmClearAllTracks(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.backgroundSecondary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusL),
        ),
        title:
            Text('Supprimer tous les morceaux', style: AppTheme.headlineMedium),
        content: Text(
          'Êtes-vous sûr de vouloir supprimer tous les morceaux ? '
          'Cette action est irréversible.',
          style: AppTheme.bodyMedium,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Annuler', style: TextStyle(color: AppTheme.textSecondary)),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              ref.read(trackProvider.notifier).clearAllTracks();
            },
            child: Text('Supprimer', style: TextStyle(color: AppTheme.accentError)),
          ),
        ],
      ),
    );
  }

  // ======================================================================
  // États vides
  // ======================================================================

  /// Quatre cas bien distincts :
  ///  * bibliothèque réellement vide → proposer un scan ;
  ///  * le filtre de durée cache tout → proposer de le retirer ;
  ///  * la recherche / le filtre rapide de cet écran ne donne rien →
  ///    proposer de les effacer ;
  ///  * la recherche de l'accueil (partagée) cache tout → la réinitialiser.
  Widget _buildEmptyState(TrackState trackState, bool hasLocalFilters) {
    final notifier = ref.read(trackProvider.notifier);
    final libraryEmpty = trackState.tracks.isEmpty;
    final durationHidesAll = !libraryEmpty &&
        trackState.filteredTracks.isEmpty &&
        trackState.minDurationSeconds != null;
    final localHidesAll = !libraryEmpty &&
        trackState.filteredTracks.isNotEmpty &&
        hasLocalFilters;

    final IconData icon;
    final String title;
    final String body;
    final String buttonLabel;
    final IconData buttonIcon;
    final VoidCallback onPressed;

    if (libraryEmpty) {
      icon = Icons.library_music_rounded;
      title = 'Rien à écouter pour l\'instant';
      body = 'Aura n\'a trouvé aucun morceau. Lancez un scan pour parcourir '
          'la musique de votre appareil.';
      buttonLabel = 'Scanner mon appareil';
      buttonIcon = Icons.refresh_rounded;
      onPressed = () => notifier.scanAndLoadTracks();
    } else if (durationHidesAll) {
      icon = Icons.timer_off_rounded;
      title = 'Tous vos morceaux sont masqués';
      body = 'Le filtre masque les morceaux de moins de '
          '${_formatSeconds(trackState.minDurationSeconds!)}, et aucun n\'est '
          'plus long.';
      buttonLabel = 'Retirer le filtre';
      buttonIcon = Icons.filter_alt_off_rounded;
      onPressed = () => notifier.setMinDurationFilter(null);
    } else if (localHidesAll) {
      final q = _query.trim();
      icon = Icons.search_off_rounded;
      title = 'Aucun résultat';
      body = q.isNotEmpty
          ? 'Aucun morceau ne correspond à « $q » avec les filtres actuels.'
          : 'Aucun morceau ne correspond à ce filtre.';
      buttonLabel = 'Effacer la recherche';
      buttonIcon = Icons.close_rounded;
      onPressed = _resetLocalFilters;
    } else {
      icon = Icons.search_off_rounded;
      title = 'Aucun morceau à afficher';
      body = 'Une recherche ou un filtre en cours masque toute la '
          'bibliothèque.';
      buttonLabel = 'Réinitialiser';
      buttonIcon = Icons.restart_alt_rounded;
      onPressed = () => notifier.searchTracks('');
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppTheme.spacingXL,
        AppTheme.spacingXL,
        AppTheme.spacingXL,
        AppTheme.spacingXL,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 88,
            height: 88,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(26),
              gradient: AppTheme.brandGradient,
              boxShadow: AppTheme.coloredShadow(AppTheme.accentPrimary),
            ),
            child: Icon(icon, size: 40, color: Colors.white),
          ),
          const SizedBox(height: AppTheme.spacingL),
          Text(
            title,
            style: AppTheme.headlineMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppTheme.spacingS),
          Text(
            body,
            style: AppTheme.bodyMedium.copyWith(color: AppTheme.textSecondary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppTheme.spacingL),
          SizedBox(
            width: 260,
            child: _LibraryActionButton(
              label: buttonLabel,
              icon: buttonIcon,
              onTap: onPressed,
            ),
          ),
          if (libraryEmpty) ...[
            const SizedBox(height: AppTheme.spacingM),
            Text(
              'Vous pouvez aussi importer des fichiers depuis votre profil.',
              style: AppTheme.bodySmall.copyWith(color: AppTheme.textTertiary),
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }
}

/// « 30 s », « 2 min ».
String _formatSeconds(int seconds) {
  if (seconds >= 60 && seconds % 60 == 0) return '${seconds ~/ 60} min';
  return '$seconds s';
}

// ========================================================================
// Widgets de l'écran
// ========================================================================

/// Barre épinglée : fond transparent tant que rien ne passe dessous, puis
/// opaque avec un filet quand la liste défile derrière.
class _PinnedBarDelegate extends SliverPersistentHeaderDelegate {
  final double extent;
  final Widget child;

  const _PinnedBarDelegate({required this.extent, required this.child});

  @override
  double get minExtent => extent;

  @override
  double get maxExtent => extent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: overlapsContent
            ? AppTheme.backgroundPrimary.withValues(alpha: 0.97)
            : Colors.transparent,
        border: Border(
          bottom: BorderSide(
            color: overlapsContent ? AppTheme.divider : Colors.transparent,
          ),
        ),
      ),
      child: child,
    );
  }

  @override
  bool shouldRebuild(covariant _PinnedBarDelegate oldDelegate) => true;
}

/// Champ de recherche en pilule, avec bouton d'effacement.
class _SearchField extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 40,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(AppTheme.radiusFull),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Row(
        children: [
          const SizedBox(width: 14),
          Icon(Icons.search_rounded, size: 20, color: AppTheme.textTertiary),
          const SizedBox(width: AppTheme.spacingS),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              onChanged: onChanged,
              onSubmitted: (_) => focusNode.unfocus(),
              textInputAction: TextInputAction.search,
              cursorColor: AppTheme.accentPrimary,
              style: AppTheme.bodyMedium,
              decoration: InputDecoration(
                isCollapsed: true,
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                hintText: 'Titre, artiste, album…',
                hintStyle:
                    AppTheme.bodyMedium.copyWith(color: AppTheme.textTertiary),
              ),
            ),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (_, value, _) {
              if (value.text.isEmpty) return const SizedBox(width: 14);
              return Tooltip(
                message: 'Effacer la recherche',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onClear,
                  child: SizedBox(
                    width: 40,
                    height: 40,
                    child: Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

/// Bouton-icône de la barre d'outils (zone tactile 44 x 44) ; un point
/// d'accent indique qu'un réglage est actif.
class _ToolbarButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;

  const _ToolbarButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: SizedBox(
          width: 44,
          height: 44,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(
                icon,
                size: 22,
                color:
                    active ? AppTheme.accentPrimary : AppTheme.textSecondary,
              ),
              if (active)
                Positioned(
                  top: 10,
                  right: 10,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: AppTheme.accentPrimary,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Pastille de filtre : icône, libellé et nombre de morceaux. Teintée de la
/// couleur de l'ambiance quand elle est active.
class _FilterChip extends StatelessWidget {
  final String label;
  final IconData? icon;
  final IconData? trailingIcon;
  final Color? color;
  final int? count;
  final bool selected;
  final VoidCallback onTap;

  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.trailingIcon,
    this.color,
    this.count,
  });

  @override
  Widget build(BuildContext context) {
    final base = color ?? AppTheme.accentPrimary;
    final fg =
        selected ? Color.lerp(base, Colors.white, 0.3)! : AppTheme.textSecondary;

    return Semantics(
      button: true,
      selected: selected,
      label: count == null ? label : '$label, $count',
      child: ExcludeSemantics(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: AnimatedContainer(
            duration: AppTheme.animFast,
            constraints: const BoxConstraints(minHeight: 40),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: selected
                  ? base.withValues(alpha: 0.18)
                  : Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(AppTheme.radiusFull),
              border: Border.all(
                color: selected
                    ? base.withValues(alpha: 0.5)
                    : Colors.white.withValues(alpha: 0.12),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 16, color: fg),
                  const SizedBox(width: 6),
                ],
                Text(
                  label,
                  style: AppTheme.bodySmall.copyWith(
                    color: fg,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (count != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    '$count',
                    style: AppTheme.labelSmall.copyWith(
                      color: fg.withValues(alpha: 0.7),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
                if (trailingIcon != null) ...[
                  const SizedBox(width: 6),
                  Icon(trailingIcon, size: 14, color: fg),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Cadre commun des feuilles du bas : fond, coins arrondis, poignée, zone
/// sûre, et remontée au-dessus du clavier.
class _SheetFrame extends StatelessWidget {
  final List<Widget> children;

  const _SheetFrame({required this.children});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.backgroundSecondary,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppTheme.radiusXL),
          ),
        ),
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(top: AppTheme.spacingM),
                decoration: BoxDecoration(
                  color: AppTheme.textTertiary,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: AppTheme.spacingL),
              ...children,
              const SizedBox(height: AppTheme.spacingM),
            ],
          ),
        ),
      ),
    );
  }
}

/// Résultat de la feuille « Masquer les morceaux courts » : [seconds] null
/// = retirer le filtre. (Fermer la feuille sans choix renvoie null, donc
/// ne change rien.)
class _DurationChoice {
  final int? seconds;
  const _DurationChoice(this.seconds);
}

/// Contenu de la feuille du filtre de durée : préréglages en un geste, ou
/// valeur personnalisée en secondes.
class _MinDurationContent extends StatefulWidget {
  final int? current;

  const _MinDurationContent({required this.current});

  @override
  State<_MinDurationContent> createState() => _MinDurationContentState();
}

class _MinDurationContentState extends State<_MinDurationContent> {
  static const List<int> _presets = [10, 30, 60, 120];

  late final TextEditingController _controller = TextEditingController(
    text: widget.current != null && !_presets.contains(widget.current)
        ? '${widget.current}'
        : '',
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _apply() {
    final seconds = int.tryParse(_controller.text.trim());
    if (seconds != null && seconds > 0) {
      Navigator.pop(context, _DurationChoice(seconds));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppTheme.spacingXL),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Masquer les morceaux courts', style: AppTheme.headlineMedium),
          const SizedBox(height: AppTheme.spacingS),
          Text(
            'Les fichiers plus courts que la durée choisie disparaissent de '
            'la liste (sonneries, notifications importées avec le scan…).',
            style: AppTheme.bodySmall.copyWith(color: AppTheme.textSecondary),
          ),
          const SizedBox(height: AppTheme.spacingL),
          Wrap(
            spacing: AppTheme.spacingS,
            runSpacing: AppTheme.spacingS,
            children: [
              _FilterChip(
                label: 'Aucun',
                selected: widget.current == null,
                onTap: () => Navigator.pop(context, const _DurationChoice(null)),
              ),
              for (final s in _presets)
                _FilterChip(
                  label: _formatSeconds(s),
                  selected: widget.current == s,
                  onTap: () => Navigator.pop(context, _DurationChoice(s)),
                ),
            ],
          ),
          const SizedBox(height: AppTheme.spacingL),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _apply(),
                  style: AppTheme.bodyMedium,
                  decoration: InputDecoration(
                    hintText: 'Autre durée',
                    hintStyle: AppTheme.bodySmall
                        .copyWith(color: AppTheme.textTertiary),
                    suffixText: 'secondes',
                    filled: true,
                    fillColor: AppTheme.backgroundCard,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: AppTheme.spacingL,
                      vertical: AppTheme.spacingM,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(AppTheme.radiusFull),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppTheme.spacingM),
              SizedBox(
                width: 130,
                child: _LibraryActionButton(
                  label: 'Appliquer',
                  icon: Icons.check_rounded,
                  onTap: _apply,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Bouton d'action de la bibliothèque (Tout lire, Aléatoire, Scanner…).
/// La version principale suit le style de bouton choisi par l'utilisateur ;
/// la version [glass] reste un bouton secondaire en verre.
class _LibraryActionButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool glass;
  final VoidCallback? onTap;

  const _LibraryActionButton({
    required this.label,
    required this.icon,
    this.glass = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: ExcludeSemantics(
        child: Opacity(
          opacity: enabled ? 1 : 0.4,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(
                horizontal: AppTheme.spacingM,
                vertical: AppTheme.spacingS,
              ),
              decoration: AppTheme.primaryButton(
                pill: true,
                glowBlur: 16,
                glowAlpha: 0.35,
                style: glass ? ButtonStyleKind.glass : null,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 20, color: AppTheme.textPrimary),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.labelLarge
                          .copyWith(color: AppTheme.textPrimary),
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

/// Bandeau de progression du classement, isolé : c'est lui seul qui suit
/// `classifyProgress` / `classifyTotal`, pour que chaque avancée du
/// classement ne reconstruise pas toute la bibliothèque.
class _ClassifyBanner extends ConsumerWidget {
  const _ClassifyBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (progress, total) = ref.watch(
      trackProvider.select((s) => (s.classifyProgress, s.classifyTotal)),
    );
    if (progress == null || total == null) return const SizedBox.shrink();
    return ClassifyProgressBanner(progress: progress, total: total);
  }
}
