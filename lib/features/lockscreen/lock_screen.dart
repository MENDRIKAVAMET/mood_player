import 'dart:async';

import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/lyric_line.dart';
import '../../models/track.dart';
import '../../providers/lyrics_provider.dart';
import '../../providers/providers.dart';
import '../../services/lock_screen_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/track_artwork.dart';

const _weekdays = [
  'lundi',
  'mardi',
  'mercredi',
  'jeudi',
  'vendredi',
  'samedi',
  'dimanche',
];
const _months = [
  'janvier',
  'février',
  'mars',
  'avril',
  'mai',
  'juin',
  'juillet',
  'août',
  'septembre',
  'octobre',
  'novembre',
  'décembre',
];

String _two(int n) => n.toString().padLeft(2, '0');

String _fmt(Duration d) {
  final total = d.inSeconds < 0 ? 0 : d.inSeconds;
  return '${total ~/ 60}:${_two(total % 60)}';
}

/// Écran verrouillé d'Aura : notifications en haut, pochette et paroles
/// (lecture seule) au milieu, commandes tout en bas. Glisser vers le haut
/// demande à Android son propre déverrouillage (code, schéma, empreinte).
///
/// Tout le style vient de [AppTheme] : fond, couleur principale, style /
/// forme / taille des boutons, disposition des contrôles et taille du texte
/// suivent donc les réglages du thème, comme le reste de l'app.
class LockScreen extends ConsumerStatefulWidget {
  const LockScreen({super.key});

  @override
  ConsumerState<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends ConsumerState<LockScreen> {
  Timer? _clockTimer;
  Timer? _notifTimer;
  DateTime _now = DateTime.now();
  List<LockNotification> _notifs = const [];
  bool _notifAccess = true;
  double _dragDy = 0;

  /// Taille de la carte de paroles : 0 petit, 1 moyen, 2 grand (mémorisée).
  int _lyricsSize = 1;

  /// Notification élargie (clé Android), une seule à la fois.
  String? _expandedKey;

  /// Notifications retirées par glissement : évite qu'elles réapparaissent
  /// au prochain rafraîchissement avant qu'Android les ait annulées.
  final Set<String> _dismissed = {};

  @override
  void initState() {
    super.initState();
    LockScreenService.lyricsSize().then((v) {
      if (mounted) setState(() => _lyricsSize = v);
    });
    _clockTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
    _loadNotifications();
    _notifTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => _loadNotifications(),
    );
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _notifTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadNotifications() async {
    final status = await LockScreenService.status();
    final list = status.notifAccess
        ? await LockScreenService.notifications()
        : <LockNotification>[];
    if (!mounted) return;
    // Une clé retirée côté Android n'a plus besoin d'être mémorisée.
    _dismissed.retainAll(list.map((n) => n.key));
    setState(() {
      _notifAccess = status.notifAccess;
      _notifs = list.where((n) => !_dismissed.contains(n.key)).toList();
    });
  }

  void _removeNotification(LockNotification n) {
    _dismissed.add(n.key);
    setState(() {
      _notifs = _notifs.where((x) => x.key != n.key).toList();
      if (_expandedKey == n.key) _expandedKey = null;
    });
    LockScreenService.dismissNotification(n.key);
  }

  void _setLyricsSize(int v) {
    final size = v.clamp(0, 2).toInt();
    if (size == _lyricsSize) return;
    setState(() => _lyricsSize = size);
    LockScreenService.setLyricsSize(size);
  }

  double _lyricsHeight(BuildContext context) {
    const base = [160.0, 230.0, 340.0];
    final cap = MediaQuery.sizeOf(context).height * 0.42;
    final h = base[_lyricsSize];
    return h > cap ? cap : h;
  }

  Track? _findTrack(MediaItem? media) {
    if (media == null) return null;
    final tracks = ref.watch(trackProvider.select((s) => s.tracks));
    for (final t in tracks) {
      if (t.id.toString() == media.id) return t;
    }
    return null;
  }

  void _onDragEnd(DragEndDetails d) {
    final v = d.primaryVelocity;
    final unlock = _dragDy < -120 || (v != null && v < -800);
    setState(() => _dragDy = 0);
    if (unlock) LockScreenService.dismissKeyguard();
  }

  @override
  Widget build(BuildContext context) {
    final media = ref.watch(currentTrackProvider).valueOrNull;
    final isPlaying = ref.watch(isPlayingProvider);
    final track = _findTrack(media);

    return Material(
      color: AppTheme.backgroundPrimary,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: (d) => setState(
          () => _dragDy = (_dragDy + d.delta.dy).clamp(-240.0, 0.0),
        ),
        onVerticalDragEnd: _onDragEnd,
        child: DecoratedBox(
          decoration: BoxDecoration(gradient: AppTheme.screenGradient),
          child: SafeArea(
            child: Transform.translate(
              offset: Offset(0, _dragDy * 0.5),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeader(),
                    const SizedBox(height: AppTheme.spacingM),
                    _buildTrackRow(media, track),
                    const SizedBox(height: AppTheme.spacingM),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      child: SizedBox(
                        height: _lyricsHeight(context),
                        child: _LyricsCard(
                          track: track,
                          size: _lyricsSize,
                          onSize: _setLyricsSize,
                        ),
                      ),
                    ),
                    const SizedBox(height: AppTheme.spacingM),
                    Expanded(child: _buildNotifications()),
                    const SizedBox(height: AppTheme.spacingM),
                    _Progress(duration: media?.duration),
                    const SizedBox(height: AppTheme.spacingM),
                    _Controls(isPlaying: isPlaying),
                    const SizedBox(height: AppTheme.spacingM),
                    _buildUnlockHandle(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final date =
        '${_weekdays[_now.weekday - 1]} ${_now.day} ${_months[_now.month - 1]}';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${_two(_now.hour)}:${_two(_now.minute)}',
                style: AppTheme.headlineLarge.copyWith(
                  fontSize: 44,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textPrimary,
                  height: 1.05,
                ),
              ),
              Text(
                date,
                style: AppTheme.bodyMedium
                    .copyWith(color: AppTheme.textSecondary),
              ),
            ],
          ),
        ),
        Icon(Icons.lock_rounded, size: 20, color: AppTheme.textTertiary),
      ],
    );
  }

  Widget _buildNotifications() {
    if (!_notifAccess) {
      return Center(
        child: Text(
          'Autorise l’accès aux notifications dans Profil pour les voir ici.',
          textAlign: TextAlign.center,
          style: AppTheme.bodySmall.copyWith(color: AppTheme.textTertiary),
        ),
      );
    }
    if (_notifs.isEmpty) return const SizedBox.shrink();

    // Seulement 2 notifications visibles ; les suivantes apparaissent quand
    // on en supprime une.
    final shown = _notifs.take(2).toList();
    final count = _notifs.length;
    final more = count - shown.length;
    final hint = AppTheme.bodySmall.copyWith(color: AppTheme.textTertiary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                more > 0
                    ? '2 sur $count notifications'
                    : '$count notification${count > 1 ? 's' : ''}',
                style: hint,
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.arrow_back_rounded,
                      size: 14, color: AppTheme.textTertiary),
                  const SizedBox(width: 4),
                  Text('glisse pour supprimer', style: hint),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView.separated(
            padding: EdgeInsets.zero,
            itemCount: shown.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (context, i) {
              final n = shown[i];
              return Dismissible(
                key: ValueKey<String>(n.key),
                direction: DismissDirection.endToStart,
                onDismissed: (_) => _removeNotification(n),
                background: Container(
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 20),
                  decoration: BoxDecoration(
                    color: AppTheme.accentError.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(AppTheme.radiusL),
                  ),
                  child: Icon(Icons.delete_outline_rounded,
                      color: AppTheme.accentError),
                ),
                child: _NotificationCard(
                  n: n,
                  expanded: _expandedKey == n.key,
                  onTap: () => setState(() {
                    _expandedKey = _expandedKey == n.key ? null : n.key;
                  }),
                  onRemove: () => _removeNotification(n),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildTrackRow(MediaItem? media, Track? track) {
    final mood = track?.mood?.displayName;
    return Row(
      children: [
        if (track != null)
          TrackArtwork(
            track: track,
            size: 64,
            radius: 14,
            placeholderFontSize: 24,
          )
        else
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: AppTheme.accentPrimary.withValues(alpha: 0.25),
            ),
            child: Icon(Icons.music_note_rounded,
                color: AppTheme.accentPrimary, size: 28),
          ),
        const SizedBox(width: AppTheme.spacingM),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                media?.title ?? 'Aucun morceau',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.titleMedium.copyWith(
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                ),
              ),
              Text(
                media?.artist ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.bodyMedium
                    .copyWith(color: AppTheme.textSecondary),
              ),
            ],
          ),
        ),
        if (mood != null) ...[
          const SizedBox(width: AppTheme.spacingS),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: AppTheme.accentPrimary.withValues(alpha: 0.22),
              borderRadius: BorderRadius.circular(AppTheme.radiusFull),
            ),
            child: Text(
              mood,
              style: AppTheme.bodySmall.copyWith(color: AppTheme.textPrimary),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildUnlockHandle() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: LockScreenService.dismissKeyguard,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.25),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Glisse vers le haut pour déverrouiller',
            style: AppTheme.bodySmall.copyWith(color: AppTheme.textTertiary),
          ),
        ],
      ),
    );
  }
}

class _NotificationCard extends StatelessWidget {
  final LockNotification n;
  final bool expanded;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  const _NotificationCard({
    required this.n,
    required this.expanded,
    required this.onTap,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final time = '${_two(n.time.hour)}:${_two(n.time.minute)}';
    final initial = n.app.isEmpty ? '?' : n.app.characters.first.toUpperCase();
    final body = expanded ? n.long : n.text;
    return Semantics(
      button: true,
      expanded: expanded,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            decoration: AppTheme.cardDecoration,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AppTheme.accentPrimary.withValues(alpha: 0.28),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        initial,
                        style: AppTheme.bodyMedium.copyWith(
                          color: AppTheme.textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${n.app} · $time',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.bodySmall
                                .copyWith(color: AppTheme.textTertiary),
                          ),
                          if (n.title.isNotEmpty)
                            Text(
                              n.title,
                              maxLines: expanded ? 3 : 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.bodyMedium.copyWith(
                                color: AppTheme.textPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          if (body.isNotEmpty)
                            Text(
                              body,
                              maxLines: expanded ? null : 1,
                              overflow: expanded
                                  ? TextOverflow.visible
                                  : TextOverflow.ellipsis,
                              style: AppTheme.bodySmall.copyWith(
                                color: AppTheme.textSecondary,
                                height: 1.4,
                              ),
                            ),
                        ],
                      ),
                    ),
                    Icon(
                      expanded
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      size: 20,
                      color: AppTheme.textTertiary,
                    ),
                  ],
                ),
                if (expanded)
                  Padding(
                    padding: const EdgeInsets.only(top: 8, left: 46),
                    child: TextButton.icon(
                      onPressed: onRemove,
                      icon: Icon(Icons.delete_outline_rounded,
                          size: 18, color: AppTheme.accentPrimary),
                      label: Text(
                        'Supprimer',
                        style: AppTheme.bodySmall.copyWith(
                          color: AppTheme.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(44, 44),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        backgroundColor:
                            AppTheme.accentPrimary.withValues(alpha: 0.16),
                        shape: const StadiumBorder(),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Paroles du morceau en cours, en lecture seule. La carte a trois tailles
/// (S / M / L) : boutons en haut, ou glisser la poignée du bas. Plus la carte
/// est grande, plus il y a de lignes visibles autour de la ligne chantée.
class _LyricsCard extends ConsumerWidget {
  final Track? track;
  final int size;
  final ValueChanged<int> onSize;

  const _LyricsCard({
    required this.track,
    required this.size,
    required this.onSize,
  });

  int _activeIndex(List<LyricLine> lines, Duration position) {
    var idx = -1;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].timestamp <= position) {
        idx = i;
      } else {
        break;
      }
    }
    return idx;
  }

  Widget _sizeChip(String label, int value) {
    final selected = size == value;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onSize(value),
      child: Container(
        constraints: const BoxConstraints(minWidth: 40, minHeight: 32),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected
              ? AppTheme.accentPrimary
              : AppTheme.accentPrimary.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(AppTheme.radiusFull),
        ),
        child: Text(
          label,
          style: AppTheme.bodySmall.copyWith(
            color: selected ? AppTheme.textInverse : AppTheme.textPrimary,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _shell(Widget child) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      decoration: AppTheme.cardDecoration,
      child: Column(
        children: [
          Row(
            children: [
              Text(
                'PAROLES',
                style: AppTheme.bodySmall.copyWith(
                  color: AppTheme.textTertiary,
                  letterSpacing: 1,
                ),
              ),
              const Spacer(),
              _sizeChip('S', 0),
              const SizedBox(width: 4),
              _sizeChip('M', 1),
              const SizedBox(width: 4),
              _sizeChip('L', 2),
            ],
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) => SingleChildScrollView(
                physics: const NeverScrollableScrollPhysics(),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: box.maxHeight),
                  child: Center(child: child),
                ),
              ),
            ),
          ),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragEnd: (d) {
              final v = d.primaryVelocity ?? 0;
              if (v > 200) onSize(size + 1);
              if (v < -200) onSize(size - 1);
            },
            onTap: () => onSize(size >= 2 ? 0 : size + 1),
            child: SizedBox(
              height: 24,
              width: double.infinity,
              child: Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppTheme.textTertiary.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _hint(String text) => Text(
        text,
        textAlign: TextAlign.center,
        style: AppTheme.bodyMedium.copyWith(color: AppTheme.textTertiary),
      );

  /// Ligne active au centre ; selon la taille, 0 / 1 / 2 lignes avant et
  /// 1 / 1 / 3 lignes après.
  Widget _window(int idx, List<String> all) {
    final before = const [0, 1, 2][size];
    final after = const [1, 1, 3][size];
    final from = (idx - before).clamp(0, all.length - 1).toInt();
    final to = (idx + after).clamp(0, all.length - 1).toInt();

    final children = <Widget>[];
    for (var i = from; i <= to; i++) {
      final distance = (i - idx).abs();
      final active = i == idx;
      children.add(
        Padding(
          padding: EdgeInsets.only(top: children.isEmpty ? 0 : 8),
          child: Text(
            all[i],
            textAlign: TextAlign.center,
            maxLines: active ? (size == 0 ? 2 : 3) : (size == 2 ? 1 : 2),
            overflow: TextOverflow.ellipsis,
            style: active
                ? AppTheme.titleMedium.copyWith(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                    height: 1.3,
                  )
                : AppTheme.bodyMedium.copyWith(
                    color: AppTheme.textTertiary
                        .withValues(alpha: distance >= 3 ? 0.55 : 1.0),
                    height: 1.3,
                  ),
          ),
        ),
      );
    }
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      child: Column(
        key: ValueKey<int>(idx),
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = track;
    if (t == null) return _shell(_hint('Lance un morceau dans Aura.'));

    final lyrics = ref.watch(lyricsProvider(lyricsKeyFor(t)));
    final position = ref.watch(currentPositionProvider);
    final total = Duration(milliseconds: t.duration ?? 0);

    return lyrics.when(
      loading: () => _shell(_hint('Recherche des paroles…')),
      error: (error, stack) => _shell(_hint('Paroles indisponibles.')),
      data: (r) {
        if (r.instrumental) return _shell(_hint('Morceau instrumental.'));

        final synced = r.synced;
        if (synced != null && synced.isNotEmpty) {
          final texts = synced.map((l) => l.text).toList();
          final idx = _activeIndex(synced, position - r.offset);
          if (idx < 0) {
            // Avant la première ligne : une note de musique fait office de ligne active.
            return _shell(_window(0, ['♪', ...texts]));
          }
          return _shell(_window(idx, texts));
        }

        final plain = r.plain;
        if (plain != null && plain.trim().isNotEmpty) {
          final lines = plain
              .split('\n')
              .map((l) => l.trim())
              .where((l) => l.isNotEmpty)
              .toList();
          if (lines.isNotEmpty) {
            // Paroles non synchronisées : on estime la ligne d'après la
            // progression du morceau, comme l'écran Paroles.
            final ratio = total.inMilliseconds > 0
                ? position.inMilliseconds / total.inMilliseconds
                : 0.0;
            final idx = (ratio * lines.length)
                .floor()
                .clamp(0, lines.length - 1)
                .toInt();
            return _shell(_window(idx, lines));
          }
        }

        return _shell(_hint('Pas de paroles pour ce morceau.'));
      },
    );
  }
}

class _Progress extends ConsumerWidget {
  final Duration? duration;

  const _Progress({required this.duration});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final position = ref.watch(currentPositionProvider);
    final total = duration ?? Duration.zero;
    final ratio = total.inMilliseconds > 0
        ? (position.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final labelStyle =
        AppTheme.bodySmall.copyWith(color: AppTheme.textTertiary);
    return Column(
      children: [
        Container(
          height: 4,
          width: double.infinity,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(2),
          ),
          alignment: Alignment.centerLeft,
          child: FractionallySizedBox(
            widthFactor: ratio.toDouble(),
            child: Container(
              decoration: BoxDecoration(
                gradient: AppTheme.brandGradient,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(_fmt(position), style: labelStyle),
            Text(_fmt(total), style: labelStyle),
          ],
        ),
      ],
    );
  }
}

/// Précédent / lecture-pause / suivant. Style, forme, taille et disposition
/// viennent du thème choisi dans Profil.
class _Controls extends ConsumerWidget {
  final bool isPlaying;

  const _Controls({required this.isPlaying});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final handler = ref.read(audioHandlerProvider).valueOrNull;
    final scale = AppTheme.buttonSize.scale;
    final playSize = 64.0 * scale;
    final sideSize = 48.0 * scale;

    final playIconColor = AppTheme.buttonStyle == ButtonStyleKind.outline
        ? AppTheme.accentPrimary
        : Colors.white;

    Widget side(IconData icon, Future<void>? Function() action) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => action(),
        child: Container(
          width: sideSize,
          height: sideSize,
          decoration: AppTheme.subtleButton(size: sideSize),
          child: Icon(icon, color: Colors.white, size: sideSize * 0.55),
        ),
      );
    }

    final prev = side(
      Icons.skip_previous_rounded,
      () => handler?.skipToPrevious(),
    );
    final next = side(
      Icons.skip_next_rounded,
      () => handler?.skipToNext(),
    );
    final play = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => isPlaying ? handler?.pause() : handler?.play(),
      child: Container(
        width: playSize,
        height: playSize,
        decoration: AppTheme.primaryButton(size: playSize),
        child: Icon(
          isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
          color: playIconColor,
          size: playSize * 0.55,
        ),
      ),
    );

    switch (AppTheme.controlsLayout) {
      case ControlsLayout.classic:
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            prev,
            const SizedBox(width: 24),
            play,
            const SizedBox(width: 24),
            next,
          ],
        );
      case ControlsLayout.grouped:
        return Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(AppTheme.radiusFull),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [prev, const SizedBox(width: 12), play, const SizedBox(width: 12), next],
            ),
          ),
        );
      case ControlsLayout.split:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            play,
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [prev, const SizedBox(width: 48), next],
            ),
          ],
        );
    }
  }
}
