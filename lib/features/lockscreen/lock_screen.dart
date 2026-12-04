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

  @override
  void initState() {
    super.initState();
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
    setState(() {
      _notifAccess = status.notifAccess;
      _notifs = list;
    });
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
                    _buildNotifications(),
                    const SizedBox(height: AppTheme.spacingM),
                    _buildTrackRow(media, track),
                    const SizedBox(height: AppTheme.spacingM),
                    Expanded(child: _LyricsCard(track: track)),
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
                  color: Colors.white,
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
      return Text(
        'Autorise l\u2019accès aux notifications dans Profil pour les voir ici.',
        style: AppTheme.bodySmall.copyWith(color: AppTheme.textTertiary),
      );
    }
    if (_notifs.isEmpty) return const SizedBox.shrink();

    final shown = _notifs.take(3).toList();
    final more = _notifs.length - shown.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final n in shown)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: _NotificationCard(n: n),
          ),
        if (more > 0)
          Center(
            child: Text(
              '+ $more autre${more > 1 ? 's' : ''} notification${more > 1 ? 's' : ''}',
              style: AppTheme.bodySmall.copyWith(color: AppTheme.textTertiary),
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
                  color: Colors.white,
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
              style: AppTheme.bodySmall.copyWith(color: Colors.white),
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

  const _NotificationCard({required this.n});

  @override
  Widget build(BuildContext context) {
    final time = '${_two(n.time.hour)}:${_two(n.time.minute)}';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: AppTheme.cardDecoration,
      child: Row(
        children: [
          Icon(Icons.notifications_rounded,
              color: AppTheme.accentPrimary, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${n.app} \u00b7 $time',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      AppTheme.bodySmall.copyWith(color: AppTheme.textTertiary),
                ),
                Text.rich(
                  TextSpan(
                    children: [
                      if (n.title.isNotEmpty)
                        TextSpan(
                          text: n.title,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      if (n.title.isNotEmpty && n.text.isNotEmpty)
                        const TextSpan(text: '  '),
                      if (n.text.isNotEmpty)
                        TextSpan(
                          text: n.text,
                          style: TextStyle(color: AppTheme.textSecondary),
                        ),
                    ],
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Paroles du morceau en cours, en lecture seule : la ligne chantée est mise
/// en valeur, avec celle d'avant et celle d'après. Aucune saisie possible.
class _LyricsCard extends ConsumerWidget {
  final Track? track;

  const _LyricsCard({required this.track});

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

  Widget _shell(Widget child) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: AppTheme.cardDecoration,
      child: Center(child: child),
    );
  }

  Widget _hint(String text) => Text(
        text,
        textAlign: TextAlign.center,
        style: AppTheme.bodyMedium.copyWith(color: AppTheme.textTertiary),
      );

  Widget _threeLines(int idx, String? prev, String cur, String? next) {
    final dim = AppTheme.bodyMedium.copyWith(
      color: AppTheme.textTertiary,
      height: 1.3,
    );
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      child: Column(
        key: ValueKey<int>(idx),
        mainAxisSize: MainAxisSize.min,
        children: [
          if (prev != null)
            Text(prev,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: dim),
          if (prev != null) const SizedBox(height: 10),
          Text(
            cur,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: AppTheme.titleMedium.copyWith(
              fontSize: 19,
              fontWeight: FontWeight.w700,
              color: Colors.white,
              height: 1.3,
            ),
          ),
          if (next != null) const SizedBox(height: 10),
          if (next != null)
            Text(next,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: dim),
        ],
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
      loading: () => _shell(_hint('Recherche des paroles\u2026')),
      error: (error, stack) => _shell(_hint('Paroles indisponibles.')),
      data: (r) {
        if (r.instrumental) return _shell(_hint('Morceau instrumental.'));

        final synced = r.synced;
        if (synced != null && synced.isNotEmpty) {
          final idx = _activeIndex(synced, position - r.offset);
          if (idx < 0) {
            return _shell(_threeLines(-1, null, '\u266a', synced.first.text));
          }
          return _shell(_threeLines(
            idx,
            idx > 0 ? synced[idx - 1].text : null,
            synced[idx].text,
            idx + 1 < synced.length ? synced[idx + 1].text : null,
          ));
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
            return _shell(_threeLines(
              idx,
              idx > 0 ? lines[idx - 1] : null,
              lines[idx],
              idx + 1 < lines.length ? lines[idx + 1] : null,
            ));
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
