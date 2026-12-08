import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../models/track.dart';
import '../../models/lyric_line.dart';
import '../../providers/audio_provider.dart';
import '../../providers/lyrics_provider.dart';
import '../../providers/track_provider.dart' show trackProvider;
import '../../services/lyrics_service.dart';
import '../../services/lyrics_text_settings.dart';
import '../../theme/app_theme.dart';
import '../../theme/mood_colors.dart';
import '../../widgets/player_slider_shapes.dart';
import '../../widgets/track_artwork.dart';
import '../share/track_share.dart';
import 'lyrics_search_screen.dart';

/// How much one tap of the sync buttons shifts the lyrics. 300ms is small
/// enough to fine-tune without overshooting, big enough to feel like it
/// did something.
const _kOffsetStep = Duration(milliseconds: 300);

/// Délai sans toucher l'écran avant que le défilement automatique reprenne
/// après que l'utilisateur a fait défiler les paroles lui-même.
const _kAutoScrollResumeDelay = Duration(seconds: 3);

/// Paroles synchronisées, ligne par ligne : la ligne en cours est mise en
/// valeur en entier (pas mot par mot, pour que le décalage éventuel avec
/// le rythme réel ne se voie pas) et la liste défile automatiquement.
/// Quand seules des paroles non synchronisées existent, le texte défile
/// automatiquement en fonction de l'avancement du morceau.
class LyricsScreen extends ConsumerStatefulWidget {
  final Track track;

  const LyricsScreen({super.key, required this.track});

  @override
  ConsumerState<LyricsScreen> createState() => _LyricsScreenState();
}

class _LyricsScreenState extends ConsumerState<LyricsScreen> {
  final ScrollController _scrollController = ScrollController();
  int _lastActiveIndex = -1;

  /// Morceau dont on affiche les paroles. Part de `widget.track`, puis suit
  /// le morceau réellement en lecture (suivant / précédent, fin du morceau,
  /// clic dans la notification...) pour que les paroles changent sans
  /// avoir à quitter l'écran.
  late Track _track = widget.track;

  /// Une clé par ligne synchronisée, pour pouvoir centrer la ligne active
  /// même quand les lignes ont des hauteurs différentes (retours à la
  /// ligne, taille de texte réglable).
  final Map<int, GlobalKey> _lineKeys = {};

  /// Réglages du bouton « T » (alignement + taille).
  LyricsTextSettings _text = const LyricsTextSettings();

  /// Vrai tant que l'utilisateur touche/fait défiler les paroles : le
  /// défilement automatique se met alors en pause.
  bool _userInteracting = false;

  /// Position (ms) pendant que le doigt glisse sur la barre de progression.
  double? _dragMs;
  Timer? _resumeTimer;

  /// Offset the user has dialled in this session. Initialised from
  /// whatever was loaded with the lyrics, then edited by the +/- buttons.
  Duration? _offset;
  bool _showSyncControls = false;

  @override
  void initState() {
    super.initState();
    LyricsTextSettings.load().then((value) {
      if (mounted) {
        setState(() {
          _text = value;
          _lastActiveIndex = -1;
        });
      }
    });
  }

  @override
  void dispose() {
    _resumeTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  // --- Changement de morceau ---------------------------------------------

  /// Appelé quand le morceau en lecture change (hors de cet écran : next /
  /// prev, notification, fin du morceau). Repart de zéro : nouvelles
  /// paroles, décalage de synchro, clés de lignes et position de défilement.
  void _onCurrentTrackChanged(String? id) {
    if (!mounted || id == null || id == _track.id.toString()) return;
    final matched = ref
        .read(trackProvider)
        .tracks
        .where((t) => t.id.toString() == id)
        .toList();
    if (matched.isEmpty) return;

    _resumeTimer?.cancel();
    setState(() {
      _track = matched.first;
      _offset = null;
      _userInteracting = false;
      _lastActiveIndex = -1;
      _lineKeys.clear();
    });
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  // --- Défilement automatique ------------------------------------------

  void _onUserTouchStart() {
    _resumeTimer?.cancel();
    _userInteracting = true;
  }

  void _onUserTouchEnd() {
    _resumeTimer?.cancel();
    _resumeTimer = Timer(_kAutoScrollResumeDelay, () {
      if (!mounted) return;
      setState(() {
        _userInteracting = false;
        // Force le recentrage sur la ligne active au prochain build.
        _lastActiveIndex = -1;
      });
    });
  }

  int _activeIndex(List<LyricLine> lines, Duration position) {
    if (lines.isEmpty) return -1;
    var index = -1;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].timestamp <= position) {
        index = i;
      } else {
        break;
      }
    }
    return index;
  }

  /// Paroles synchronisées : centre la ligne active (à ~40 % de la hauteur)
  /// à chaque changement de ligne.
  void _maybeAutoScroll(int activeIndex) {
    if (activeIndex < 0 || _userInteracting) return;
    if (activeIndex == _lastActiveIndex) return;
    final ctx = _lineKeys[activeIndex]?.currentContext;
    if (ctx == null || !_scrollController.hasClients) return;
    _lastActiveIndex = activeIndex;
    Scrollable.ensureVisible(
      ctx,
      alignment: 0.4,
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeOutCubic,
    );
  }

  /// Paroles NON synchronisées : pas de timestamps, donc on fait défiler
  /// le texte proportionnellement à l'avancement du morceau. Approximatif,
  /// mais ça évite de devoir faire défiler à la main ; un léger décalage
  /// au début/à la fin laisse la place à l'intro et à l'outro.
  void _autoScrollPlain(Duration position, Duration total) {
    if (_userInteracting || !_scrollController.hasClients) return;
    if (total <= Duration.zero) return;
    final max = _scrollController.position.maxScrollExtent;
    if (max <= 0) return;

    final t = position.inMilliseconds / total.inMilliseconds;
    final progress = ((t - 0.06) / 0.86).clamp(0.0, 1.0);
    final target = max * progress;
    final gap = (target - _scrollController.offset).abs();
    if (gap < 2) return;

    _scrollController.animateTo(
      target,
      duration: Duration(milliseconds: gap > 300 ? 500 : 250),
      curve: gap > 300 ? Curves.easeOutCubic : Curves.linear,
    );
  }

  // --- Actions -----------------------------------------------------------

  Future<void> _adjustOffset(LyricsResult result, Duration delta) async {
    final next = (_offset ?? result.offset) + delta;
    setState(() => _offset = next);

    await ref.read(lyricsServiceProvider).saveOffset(
          trackKey: '${_track.artist} - ${_track.title}',
          offset: next,
          localPath: result.localPath,
        );
  }

  Future<void> _openSearch() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => LyricsSearchScreen(track: _track),
      ),
    );
    // Au retour, même sans import (l'utilisateur a juste regardé), pas de
    // souci à revalider : le provider garde son cache si rien n'a changé.
    if (mounted) ref.invalidate(lyricsProvider(lyricsKeyFor(_track)));
  }

  Future<void> _openTextSettings(Color color) async {
    final initial = _text;
    final saved = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: AppTheme.backgroundCardElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.radiusXL),
        ),
      ),
      builder: (_) => _LyricsTextSheet(
        initial: _text,
        color: color,
        // Aperçu en direct derrière la feuille.
        onChanged: (value) => setState(() {
          _text = value;
          _lastActiveIndex = -1;
        }),
      ),
    );

    if (saved == true) {
      await _text.save();
    } else if (mounted) {
      // Fermée sans « Sauvegarder » : on revient aux réglages d'avant.
      setState(() {
        _text = initial;
        _lastActiveIndex = -1;
      });
    }
  }

  TextAlign get _textAlign => _text.alignment == LyricsAlignment.start
      ? TextAlign.start
      : TextAlign.center;

  TextStyle get _lyricStyle => AppTheme.bodyLarge.copyWith(
        fontSize: _text.fontSize,
        height: 1.4,
        fontWeight: FontWeight.w600,
      );

  @override
  Widget build(BuildContext context) {
    ref.listen<String?>(
      currentTrackIdProvider,
      (_, next) => _onCurrentTrackChanged(next),
    );
    final moodColors = MoodColors.forMood(_track.mood);
    final totalDuration = ref.watch(durationProvider).valueOrNull ??
        Duration(milliseconds: _track.duration ?? 0);
    final lyricsAsync = ref.watch(lyricsProvider(lyricsKeyFor(_track)));
    final hasText = lyricsAsync.valueOrNull != null &&
        !lyricsAsync.valueOrNull!.instrumental &&
        (lyricsAsync.valueOrNull!.hasSynced ||
            (lyricsAsync.valueOrNull!.plain?.isNotEmpty ?? false));

    final isPlaying = ref.watch(isPlayingProvider);
    final synced = lyricsAsync.valueOrNull?.hasSynced == true;

    return Container(
      decoration: BoxDecoration(gradient: AppTheme.screenGradient),
      // Lueur aurora : la couleur du mood éclaire le haut de l'écran.
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -0.25),
            radius: 1.0,
            colors: [
              moodColors.primary.withValues(alpha: 0.22),
              Colors.transparent,
            ],
          ),
        ),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: SafeArea(
            child: Column(
              children: [
                _buildTopBar(hasText, synced, moodColors.primary),
                _buildTrackHeader(moodColors),
                Expanded(
                  child: GestureDetector(
                          // Horizontal only (not a full Pan) so it never competes with the
                          // lyrics list's own vertical scroll - swiping up/down here keeps
                          // scrolling through the lyrics as normal.
                          behavior: HitTestBehavior.translucent,
                          onHorizontalDragEnd: (details) {
                            final velocity = details.primaryVelocity ?? 0;
                            if (velocity > 200) {
                              // Swipe right -> back to Now Playing
                              Navigator.of(context).pop();
                            }
                          },
                          // Le Listener voit les doigts sans les consommer : il sert
                          // uniquement à mettre le défilement automatique en pause.
                          child: Listener(
                            behavior: HitTestBehavior.translucent,
                            onPointerDown: (_) => _onUserTouchStart(),
                            onPointerUp: (_) => _onUserTouchEnd(),
                            onPointerCancel: (_) => _onUserTouchEnd(),
                            child: lyricsAsync.when(
                              loading: () => const Center(
                                child: CircularProgressIndicator(strokeWidth: 2),
                              ),
                              error: (_, _) => const _EmptyState(
                                icon: Icons.wifi_off_rounded,
                                message: "Impossible de récupérer les paroles pour l'instant.",
                              ),
                              data: (result) {
                                if (result.instrumental) {
                                  return const _EmptyState(
                                    icon: Icons.piano_off_outlined,
                                    message: 'Ce morceau est instrumental.',
                                  );
                                }
                  
                                if (result.hasSynced) {
                                  return Consumer(
                                    builder: (_, ref, _) {
                                      // On ne surveille que l'index de la
                                      // ligne active : la position change
                                      // ~5 fois par seconde, mais les lignes
                                      // ne sont reconstruites que lorsqu'on
                                      // passe à la ligne suivante.
                                      final lines = result.synced!;
                                      final offset = _offset ?? result.offset;
                                      final activeIndex = ref.watch(
                                        currentPositionProvider.select(
                                          (p) => _activeIndex(
                                              lines, p - offset),
                                        ),
                                      );
                                      return _buildSynced(result, activeIndex,
                                          moodColors.primary);
                                    },
                                  );
                                }
                  
                                if (result.plain != null && result.plain!.isNotEmpty) {
                                  return Consumer(
                                    builder: (_, ref, _) => _buildPlain(
                                        result.plain!,
                                        ref.watch(currentPositionProvider),
                                        totalDuration),
                                  );
                                }
                  
                                return _EmptyState(
                                  icon: Icons.lyrics_outlined,
                                  message: 'Paroles introuvables pour ce morceau.',
                                  action: _EmptyStateAction(
                                    label: 'Rechercher les paroles',
                                    onPressed: _openSearch,
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                ),
                Consumer(
                  builder: (_, ref, _) => _buildBottomPanel(
                  position: ref.watch(currentPositionProvider),
                  total: totalDuration,
                  isPlaying: isPlaying,
                  hasText: hasText,
                  synced: synced,
                  color: moodColors.primary,
                ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Interface « Stitch » : barre du haut, en-tête compact, panneau du bas.
  // ---------------------------------------------------------------------

  /// Bouton rond en verre (44 px, zone tactile conforme).
  Widget _glassCircle({
    required Widget child,
    double size = 44,
  }) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: child,
    );
  }

  Widget _buildTopBar(bool hasText, bool synced, Color color) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppTheme.spacingM,
        AppTheme.spacingS,
        AppTheme.spacingM,
        AppTheme.spacingS,
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          GestureDetector(
            onTap: () => Navigator.pop(context),
            child: _glassCircle(
              child: const Icon(Icons.keyboard_arrow_down_rounded, size: 28),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.28),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: const BoxDecoration(
                    color: Color(0xFF22D3EE),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'PAROLES',
                  style: AppTheme.labelMedium.copyWith(
                    letterSpacing: 2.4,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'Plus d\'options',
            color: AppTheme.backgroundCardElevated,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppTheme.radiusM),
            ),
            onSelected: (value) {
              switch (value) {
                case 'text':
                  _openTextSettings(color);
                case 'search':
                  _openSearch();
                case 'sync':
                  setState(() => _showSyncControls = !_showSyncControls);
              }
            },
            itemBuilder: (_) => [
              if (hasText)
                const PopupMenuItem(value: 'text', child: Text('Style du texte')),
              const PopupMenuItem(
                value: 'search',
                child: Text('Rechercher les paroles'),
              ),
              if (synced)
                const PopupMenuItem(
                  value: 'sync',
                  child: Text('Régler la synchronisation'),
                ),
            ],
            child: _glassCircle(child: const Icon(Icons.more_vert_rounded)),
          ),
        ],
      ),
    );
  }

  Widget _buildTrackHeader(MoodColors moodColors) {
    final mood = _track.mood;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppTheme.spacingL,
        AppTheme.spacingXS,
        AppTheme.spacingL,
        AppTheme.spacingS,
      ),
      child: Row(
        children: [
          TrackArtwork(track: _track, size: 56, radius: 12),
          const SizedBox(width: AppTheme.spacingM),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _track.title,
                  style: AppTheme.titleMedium.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  _track.artist,
                  style: AppTheme.bodyMedium.copyWith(
                    color: AppTheme.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (mood != null) ...[
            const SizedBox(width: AppTheme.spacingS),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: moodColors.primary.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: moodColors.primary.withValues(alpha: 0.5),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.bolt_rounded, size: 14, color: moodColors.primary),
                  const SizedBox(width: 3),
                  Text(
                    mood.displayName.toUpperCase(),
                    style: TextStyle(
                      color: moodColors.primary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final sec = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$sec';
  }

  void _withHandler(void Function(dynamic handler) action) {
    ref.read(audioHandlerProvider).whenData(action);
  }

  Widget _buildBottomPanel({
    required Duration position,
    required Duration total,
    required bool isPlaying,
    required bool hasText,
    required bool synced,
    required Color color,
  }) {
    final totalMs = total.inMilliseconds <= 0 ? 1.0 : total.inMilliseconds.toDouble();
    final posMs = (_dragMs ?? position.inMilliseconds.toDouble()).clamp(0.0, totalMs);

    Widget roundAction({
      required Widget child,
      required VoidCallback? onTap,
      required String tooltip,
      bool active = false,
    }) {
      return Tooltip(
        message: tooltip,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Opacity(
            opacity: onTap == null ? 0.4 : 1,
            child: Container(
              width: 56,
              height: 56,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: active
                    ? color.withValues(alpha: 0.25)
                    : Colors.white.withValues(alpha: 0.08),
                shape: BoxShape.circle,
                border: Border.all(
                  color: active
                      ? color.withValues(alpha: 0.7)
                      : Colors.white.withValues(alpha: 0.14),
                ),
              ),
              child: child,
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppTheme.spacingL,
        AppTheme.spacingS,
        AppTheme.spacingL,
        AppTheme.spacingM,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Barre de progression (dégradé + curseur lumineux)
          SliderTheme(
            data: SliderThemeData(
              trackHeight: 6,
              inactiveTrackColor: Colors.white.withValues(alpha: 0.18),
              activeTrackColor: AppTheme.accentPrimary,
              thumbColor: Colors.white,
              overlayColor: AppTheme.accentPrimary.withValues(alpha: 0.2),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
              thumbShape: GlowThumbShape(glow: AppTheme.accentPrimary),
              trackShape: GradientTrackShape(
                gradient: LinearGradient(
                  colors: [
                    AppTheme.accentPrimary,
                    AppTheme.accentSecondary,
                    const Color(0xFF22D3EE),
                  ],
                ),
              ),
            ),
            child: Slider(
              value: posMs,
              min: 0,
              max: totalMs,
              onChanged: (v) => setState(() => _dragMs = v),
              onChangeEnd: (v) {
                _withHandler(
                  (h) => h.seek(Duration(milliseconds: v.round())),
                );
                setState(() => _dragMs = null);
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppTheme.spacingS),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _fmt(Duration(milliseconds: posMs.round())),
                  style: AppTheme.labelSmall.copyWith(
                    color: AppTheme.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  _fmt(total),
                  style: AppTheme.labelSmall.copyWith(
                    color: AppTheme.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppTheme.spacingS),

          // Contrôles de lecture
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              IconButton(
                iconSize: 38,
                tooltip: 'Précédent',
                onPressed: () => _withHandler((h) => h.skipToPrevious()),
                icon: const Icon(Icons.skip_previous_rounded),
              ),
              GestureDetector(
                onTap: () => _withHandler(
                  (h) => isPlaying ? h.pause() : h.play(),
                ),
                child: Container(
                  width: AppTheme.btn(76),
                  height: AppTheme.btn(76),
                  decoration: AppTheme.primaryButton(
                    size: AppTheme.btn(76),
                    glowBlur: 26,
                    glowAlpha: 0.5,
                  ),
                  child: Icon(
                    isPlaying
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: AppTheme.btn(40),
                    color: Colors.white,
                  ),
                ),
              ),
              IconButton(
                iconSize: 38,
                tooltip: 'Suivant',
                onPressed: () => _withHandler((h) => h.skipToNext()),
                icon: const Icon(Icons.skip_next_rounded),
              ),
            ],
          ),
          const SizedBox(height: AppTheme.spacingM),

          // Trois actions : style du texte, recherche, synchronisation
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              roundAction(
                tooltip: 'Style du texte',
                onTap: hasText ? () => _openTextSettings(color) : null,
                child: Text(
                  'Aa',
                  style: AppTheme.titleMedium.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              roundAction(
                tooltip: 'Rechercher les paroles',
                onTap: _openSearch,
                child: const Icon(Icons.search_rounded),
              ),
              roundAction(
                tooltip: 'Partager',
                onTap: () => startTrackShare(context, _track),
                child: const Icon(Icons.share_rounded),
              ),
              roundAction(
                tooltip: 'Régler la synchronisation',
                active: _showSyncControls,
                onTap: synced
                    ? () => setState(() => _showSyncControls = !_showSyncControls)
                    : null,
                child: const Icon(Icons.swap_horiz_rounded),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Version karaoké : la ligne en cours est mise en valeur en entier.
  Widget _buildSynced(LyricsResult result, int activeIndex, Color color) {
    final lines = result.synced!;
    final offset = _offset ?? result.offset;

    WidgetsBinding.instance
        .addPostFrameCallback((_) => _maybeAutoScroll(activeIndex));

    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              return SingleChildScrollView(
                controller: _scrollController,
                // Marges haute/basse ~ une demi-hauteur d'écran pour que
                // même la première et la dernière ligne puissent être
                // amenées au point de focus.
                padding: EdgeInsets.fromLTRB(
                  AppTheme.spacingL,
                  constraints.maxHeight * 0.4,
                  AppTheme.spacingL,
                  constraints.maxHeight * 0.5,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < lines.length; i++)
                      _KaraokeLine(
                        key: _lineKeys.putIfAbsent(i, () => GlobalKey()),
                        text: lines[i].text,
                        isActive: i == activeIndex,
                        isPast: i < activeIndex,
                        distance: (i - activeIndex).abs(),
                        color: color,
                        style: _lyricStyle,
                        textAlign: _textAlign,
                      ),
                  ],
                ),
              );
            },
          ),
        ),
        if (_showSyncControls)
          _SyncControls(
            offset: offset,
            color: color,
            onEarlier: () => _adjustOffset(result, -_kOffsetStep),
            onLater: () => _adjustOffset(result, _kOffsetStep),
            onReset: () async {
              setState(() => _offset = Duration.zero);
              await ref.read(lyricsServiceProvider).saveOffset(
                    trackKey: '${_track.artist} - ${_track.title}',
                    offset: Duration.zero,
                    localPath: result.localPath,
                  );
            },
          ),
      ],
    );
  }

  /// Paroles sans timestamps : texte simple qui défile tout seul selon
  /// l'avancement du morceau (mis en pause dès qu'on le touche).
  Widget _buildPlain(String plain, Duration position, Duration total) {
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _autoScrollPlain(position, total));

    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          controller: _scrollController,
          padding: const EdgeInsets.all(AppTheme.spacingL),
          child: ConstrainedBox(
            // Force le contenu à occuper au moins toute la hauteur
            // visible : un texte court est alors vraiment centré
            // verticalement ; un texte long défile normalement.
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight - (AppTheme.spacingL * 2),
            ),
            child: Align(
              alignment: _text.alignment == LyricsAlignment.start
                  ? Alignment.centerLeft
                  : Alignment.center,
              child: SizedBox(
                width: double.infinity,
                child: Text(
                  plain,
                  textAlign: _textAlign,
                  style: _lyricStyle.copyWith(
                    color: AppTheme.textPrimary.withValues(alpha: 0.85),
                    fontWeight: FontWeight.w500,
                    height: 1.8,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Une ligne de paroles. La ligne active est simplement colorée en entier
/// (pas de remplissage mot par mot) : plus fiable quand les timestamps ne
/// collent pas parfaitement au rythme.
class _KaraokeLine extends StatelessWidget {
  final String text;
  final bool isActive;
  final bool isPast;

  /// Éloignement par rapport à la ligne active (0 = active) : plus la ligne
  /// est loin, plus elle s'estompe.
  final int distance;
  final Color color;
  final TextStyle style;
  final TextAlign textAlign;

  const _KaraokeLine({
    super.key,
    required this.text,
    required this.isActive,
    required this.isPast,
    this.distance = 1,
    required this.color,
    required this.style,
    required this.textAlign,
  });

  @override
  Widget build(BuildContext context) {
    // Ligne active : blanche, grasse, avec une lueur de la couleur du mood.
    // Les autres s'estompent progressivement (mais restent lisibles : on
    // ne descend pas sous ~45 % d'opacité pour le contraste).
    final fade = distance <= 1 ? 0.75 : (distance == 2 ? 0.6 : 0.45);
    final lineColor =
        isActive ? Colors.white : AppTheme.textPrimary.withValues(alpha: fade);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      // Agrandissement par transformation (et non par taille de police) :
      // la mise en page ne bouge pas, donc le défilement automatique vers
      // la ligne active reste exact.
      child: AnimatedScale(
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
        scale: isActive ? 1.05 : 1.0,
        alignment: textAlign == TextAlign.start
            ? Alignment.centerLeft
            : Alignment.center,
        child: AnimatedDefaultTextStyle(
          duration: const Duration(milliseconds: 250),
          style: style.copyWith(
            color: lineColor,
            fontWeight: isActive ? FontWeight.w800 : style.fontWeight,
            shadows: isActive
                ? [
                    Shadow(
                      color: color.withValues(alpha: 0.7),
                      blurRadius: 18,
                    ),
                  ]
                : const [],
          ),
          textAlign: textAlign,
          child: Text(text, textAlign: textAlign),
        ),
      ),
    );
  }
}

/// Feuille du bouton « T » : alignement du texte + taille du texte.
class _LyricsTextSheet extends StatefulWidget {
  final LyricsTextSettings initial;
  final Color color;
  final ValueChanged<LyricsTextSettings> onChanged;

  const _LyricsTextSheet({
    required this.initial,
    required this.color,
    required this.onChanged,
  });

  @override
  State<_LyricsTextSheet> createState() => _LyricsTextSheetState();
}

class _LyricsTextSheetState extends State<_LyricsTextSheet> {
  late LyricsTextSettings _s = widget.initial;

  void _update(LyricsTextSettings value) {
    setState(() => _s = value);
    widget.onChanged(value);
  }

  Widget _alignmentRow(String label, LyricsAlignment value) {
    final selected = _s.alignment == value;
    return InkWell(
      onTap: () => _update(_s.copyWith(alignment: value)),
      borderRadius: BorderRadius.circular(AppTheme.radiusM),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppTheme.spacingS),
        child: Row(
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              color: selected ? widget.color : AppTheme.textSecondary,
            ),
            const SizedBox(width: AppTheme.spacingM),
            Text(
              label,
              style: AppTheme.bodyMedium.copyWith(color: AppTheme.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppTheme.spacingL,
          AppTheme.spacingM,
          AppTheme.spacingL,
          AppTheme.spacingL,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppTheme.textTertiary.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: AppTheme.spacingL),
            Text('Alignement du texte', style: AppTheme.titleMedium),
            const SizedBox(height: AppTheme.spacingS),
            _alignmentRow('Début de l\'alignement du texte', LyricsAlignment.start),
            _alignmentRow('Centre de l\'alignement du texte', LyricsAlignment.center),
            const SizedBox(height: AppTheme.spacingL),
            Text('Taille du texte', style: AppTheme.titleMedium),
            const SizedBox(height: AppTheme.spacingS),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: widget.color,
                inactiveTrackColor: AppTheme.textTertiary.withValues(alpha: 0.4),
                thumbColor: Colors.white,
                activeTickMarkColor: Colors.transparent,
                inactiveTickMarkColor: Colors.transparent,
                overlayColor: widget.color.withValues(alpha: 0.15),
              ),
              child: Slider(
                min: 0,
                max: 3,
                divisions: 3,
                value: _s.sizeIndex.toDouble(),
                onChanged: (v) => _update(_s.copyWith(sizeIndex: v.round())),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppTheme.spacingS),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (final label in LyricsTextSettings.sizeLabels)
                    Text(
                      label,
                      style: AppTheme.labelSmall
                          .copyWith(color: AppTheme.textTertiary),
                    ),
                ],
              ),
            ),
            const SizedBox(height: AppTheme.spacingXL),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () => Navigator.pop(context, true),
                style: FilledButton.styleFrom(
                  backgroundColor: widget.color,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: const StadiumBorder(),
                ),
                child: const Text('Sauvegarder'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Bottom bar letting the user nudge the lyrics earlier or later when a
/// .lrc's timings don't quite line up with their copy of the song.
class _SyncControls extends StatelessWidget {
  final Duration offset;
  final Color color;
  final VoidCallback onEarlier;
  final VoidCallback onLater;
  final VoidCallback onReset;

  const _SyncControls({
    required this.offset,
    required this.color,
    required this.onEarlier,
    required this.onLater,
    required this.onReset,
  });

  String get _label {
    final ms = offset.inMilliseconds;
    if (ms == 0) return 'Synchronisé';
    final seconds = (ms / 1000).toStringAsFixed(1);
    return ms > 0 ? 'Retardé de ${seconds}s' : 'Avancé de ${seconds.substring(1)}s';
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTheme.spacingL,
        vertical: AppTheme.spacingM,
      ),
      decoration: BoxDecoration(
        color: AppTheme.backgroundCardElevated,
        border: Border(
          top: BorderSide(color: AppTheme.border.withValues(alpha: 0.3)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _label,
              style: AppTheme.labelSmall.copyWith(color: AppTheme.textTertiary),
            ),
            const SizedBox(height: AppTheme.spacingS),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _SyncButton(
                  icon: Icons.fast_rewind_rounded,
                  label: '-0,3 s',
                  color: color,
                  onTap: onEarlier,
                ),
                const SizedBox(width: AppTheme.spacingM),
                TextButton(
                  onPressed: onReset,
                  child: Text(
                    'Réinitialiser',
                    style: AppTheme.labelSmall
                        .copyWith(color: AppTheme.textSecondary),
                  ),
                ),
                const SizedBox(width: AppTheme.spacingM),
                _SyncButton(
                  icon: Icons.fast_forward_rounded,
                  label: '+0,3 s',
                  color: color,
                  onTap: onLater,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SyncButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _SyncButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppTheme.spacingM,
          vertical: AppTheme.spacingS,
        ),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(AppTheme.radiusFull),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: AppTheme.spacingXS),
            Text(label, style: AppTheme.labelSmall.copyWith(color: color)),
          ],
        ),
      ),
    );
  }
}

/// Bouton optionnel affiché sous un message d'état vide.
class _EmptyStateAction {
  final String label;
  final VoidCallback onPressed;

  const _EmptyStateAction({required this.label, required this.onPressed});
}

class _EmptyState extends StatelessWidget {
  final IconData icon;
  final String message;
  final _EmptyStateAction? action;

  const _EmptyState({required this.icon, required this.message, this.action});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spacingXL),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: AppTheme.textTertiary),
            const SizedBox(height: AppTheme.spacingM),
            Text(
              message,
              textAlign: TextAlign.center,
              style: AppTheme.bodyMedium.copyWith(color: AppTheme.textTertiary),
            ),
            if (action != null) ...[
              const SizedBox(height: AppTheme.spacingL),
              FilledButton(
                onPressed: action!.onPressed,
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.accentPrimary,
                  foregroundColor: AppTheme.textPrimary,
                ),
                child: Text(action!.label),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
