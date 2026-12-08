import 'dart:async';
import '../../widgets/glass_blur.dart';
import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/track.dart';
import '../../providers/auto_backup_provider.dart';
import '../../providers/google_backup_provider.dart';
import '../../providers/providers.dart';
import '../../services/audio_handler.dart';
import '../../services/ghost_bubble_service.dart';
import '../../services/home_widget_service.dart';
import '../../services/storage_service.dart';
import '../../services/ui_gate.dart';
import '../../theme/app_theme.dart';
import '../../widgets/listen_reminder_host.dart';
import '../../widgets/mini_player.dart';
import '../foryou/for_you_screen.dart';
import '../library/library_screen.dart';
import '../profile/profile_screen.dart';
import '../mood/moods_screen.dart';

/// Coquille principale de l'app : quatre onglets (Bibliothèque, Découvertes,
/// Ambiances, Profil) plus le mini-lecteur, partagé entre les trois.
///
/// Les onglets sont gardés vivants par un [IndexedStack] : changer
/// d'onglet ne relance pas un scan de la bibliothèque et ne fait pas
/// perdre la position de défilement.
class MainShell extends ConsumerStatefulWidget {
  const MainShell({super.key});

  @override
  ConsumerState<MainShell> createState() => _MainShellState();
}

class _MainShellState extends ConsumerState<MainShell> with WidgetsBindingObserver {
  int _index = 0;

  /// Un onglet n'est construit qu'à sa première visite.
  final Set<int> _visited = {0};
  StreamSubscription<(int, bool)>? _likeChangedSub;
  bool _sessionRestoreAttempted = false;
  Timer? _widgetTimer;

  /// Première sauvegarde automatique, 30 s après le démarrage. Gardé pour
  /// pouvoir l'annuler à la fermeture (sinon il reste en attente).
  Timer? _firstBackupTimer;

  /// Sauvegardes déclenchées par la mise en arrière-plan : décalées de
  /// quelques secondes et annulées si l'utilisateur revient entre-temps
  /// (écran rallumé et déverrouillé), pour ne pas ramer à son retour.
  Timer? _pauseBackupTimer;

  static const _navigationChannel =
      MethodChannel('com.example.mood_player/navigation');

  static const List<Widget> _screens = [
    LibraryScreen(),
    ForYouScreen(),
    MoodsScreen(),
    ProfileScreen(embedded: true),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Relance la bulle flottante si elle était activée (ex. après un
    // redémarrage du téléphone).
    GhostBubbleService.restore();
    // The notification's own "like" button persists straight to storage
    // (it has no access to Riverpod), so mirror that change into the
    // track list/player state here - this is the one widget that's
    // guaranteed to live for the whole app session.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Si la bibliothèque est déjà chargée au premier build, `ref.listen`
      // (qui ne réagit qu'aux changements) ne déclencherait jamais la
      // reprise : on la tente une fois explicitement.
      _maybeRestoreSession(ref.read(trackProvider));
      ref.read(audioHandlerProvider).whenData((handler) {
        _likeChangedSub = handler.likeChangedStream.listen((event) {
          final (trackId, liked) = event;
          ref.read(trackProvider.notifier).syncLikedFromExternal(trackId, liked);
        });
      });
    });

    // Instancie le contrôleur de lecture intelligente pour toute la durée
    // de vie de l'app - MainShell est le seul widget garanti de rester
    // monté en permanence (voir commentaire au-dessus).
    ref.read(smartQueueControllerProvider);

    // Sauvegarde automatique : une première passe un peu après le démarrage
    // (laisse le temps au scan de la bibliothèque).
    _firstBackupTimer = Timer(const Duration(seconds: 30), () async {
      // Jamais pendant un défilement : on attend que l'écran soit calme.
      await UiGate.instance.idle();
      if (!mounted) return;
      ref.read(autoBackupProvider.notifier).backupIfDue();
      ref.read(googleBackupProvider.notifier).backupIfDue();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _likeChangedSub?.cancel();
    _widgetTimer?.cancel();
    _firstBackupTimer?.cancel();
    _pauseBackupTimer?.cancel();
    super.dispose();
  }

  /// Met à jour le widget d'écran d'accueil (morceau, mood, lecture). Court
  /// délai pour regrouper les changements rapprochés (morceau + état).
  void _scheduleWidgetSync() {
    _widgetTimer?.cancel();
    _widgetTimer = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      final item = ref.read(currentTrackProvider).valueOrNull;
      final playing = ref.read(isPlayingProvider);
      final moodName = item?.extras?['mood'] as String?;
      HomeWidgetService.update(
        title: item?.title,
        artist: item?.artist ?? '',
        mood: moodName == null ? null : MoodTypeExtension.fromString(moodName),
        playing: playing,
      );
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Filet de sécurité en plus de la sauvegarde périodique et de celle
    // déclenchée par `pause()` : capture l'état dès que l'app passe en
    // arrière-plan, juste avant le moment où MIUI/EMUI est le plus
    // susceptible de tuer le processus.
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      // Léger : on le garde immédiat.
      ref.read(audioHandlerProvider).whenData((h) => h.persistPlaybackState());
      // Les sauvegardes, elles, lisent toute la bibliothèque : on les décale
      // de quelques secondes. Si l'écran se rallume avant, `resumed` les
      // annule (elles repartiront à la prochaine mise en arrière-plan, ou
      // via le minuteur du démarrage) au lieu de ramer au déverrouillage.
      _pauseBackupTimer?.cancel();
      _pauseBackupTimer = Timer(const Duration(seconds: 8), () {
        if (!mounted) return;
        // Sauvegarde automatique des données (dossier choisi par l'utilisateur).
        ref.read(autoBackupProvider.notifier).backupIfDue();
        // Sauvegarde sur le compte Google (si connecté et activée).
        ref.read(googleBackupProvider.notifier).backupIfDue();
      });
    } else if (state == AppLifecycleState.resumed) {
      _pauseBackupTimer?.cancel();
      // Retour au premier plan : Android redonne la surface de dessin et
      // tout se redessine. On laisse ~3 s de calme aux tâches de fond
      // (pochettes, volume, sauvegardes) pour que le premier défilement
      // soit fluide.
      UiGate.instance.quietFor(const Duration(seconds: 3));
    }
  }

  /// Au premier lancement après un redémarrage du processus, recharge le
  /// morceau et la position sauvegardés (voir `persistPlaybackState` /
  /// `onTaskRemoved` dans [MoodAudioHandler]) - sans démarrer la lecture,
  /// l'utilisateur la relance lui-même.
  Future<void> _maybeRestoreSession(TrackState trackState) async {
    if (_sessionRestoreAttempted || trackState.isLoading) return;
    _sessionRestoreAttempted = true;
    if (trackState.tracks.isEmpty) return;

    final saved = await StorageService().loadLastPlaybackState();
    if (saved == null) return;

    try {
      final rawIds = saved['trackIds'] as List<dynamic>?;
      final index = saved['index'] as int?;
      final positionMs = saved['positionMs'] as int?;
      if (rawIds == null || index == null || positionMs == null) return;
      if (index < 0 || index >= rawIds.length) return;

      final byId = {for (final t in trackState.tracks) t.id: t};
      final restoredTracks = [
        for (final id in rawIds) byId[id as int],
      ];
      // Un morceau supprimé depuis la dernière session ferait planter la
      // reprise à un mauvais index : on renonce plutôt que de deviner.
      if (restoredTracks.any((t) => t == null)) return;

      final handler = await ref.read(audioHandlerProvider.future);
      // L'utilisateur a déjà lancé un morceau pendant le chargement :
      // on ne l'écrase pas.
      if (handler.mediaItem.value != null) return;
      await handler.restoreSession(
        tracks: restoredTracks.cast<Track>(),
        index: index,
        position: Duration(milliseconds: positionMs),
        shuffle: saved['shuffle'] as bool? ?? false,
        repeatMode: PlayerRepeatMode.values.firstWhere(
          (m) => m.name == saved['repeatMode'],
          orElse: () => PlayerRepeatMode.off,
        ),
      );
    } catch (_) {
      // Pas grave : l'utilisateur repart juste sans reprise.
    }
  }

  /// Renvoie la tâche en arrière-plan (comme le bouton Accueil) au lieu
  /// de laisser le bouton retour tuer l'app depuis cet écran racine.
  Future<void> _moveToBackground() async {
    try {
      await _navigationChannel.invokeMethod('moveTaskToBack');
    } catch (_) {
      // Si l'appel natif échoue pour une raison ou une autre, mieux vaut
      // ne rien faire (l'app reste ouverte) que risquer une fermeture
      // brutale non maîtrisée.
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentTrack = ref.watch(currentTrackProvider);
    final mediaItem = currentTrack.valueOrNull;

    ref.listen(trackProvider, (previous, next) => _maybeRestoreSession(next));
    ref.listen(currentTrackProvider, (_, _) => _scheduleWidgetSync());
    ref.listen(isPlayingProvider, (_, _) => _scheduleWidgetSync());

    return PopScope(
      // MainShell est la racine de l'app : il n'y a rien "en dessous" à
      // afficher si on laisse le pop se faire, ça fermerait l'app. On
      // intercepte donc systématiquement et on redirige vers un simple
      // retour en arrière-plan.
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _moveToBackground();
      },
      child: Scaffold(
      backgroundColor: AppTheme.backgroundPrimary,
      body: Stack(
        children: [
          // TickerMode coupé sur les onglets cachés : ils restent vivants
          // (position de scroll conservée) mais n'animent plus rien, et
          // Riverpod met en pause leurs écoutes de providers : un scan ou une
          // classification ne reconstruit plus 4 écrans à la fois.
          IndexedStack(
            index: _index,
            children: [
              for (var i = 0; i < _screens.length; i++)
                TickerMode(
                  enabled: i == _index,
                  child: _visited.contains(i)
                      ? _screens[i]
                      : const SizedBox.shrink(),
                ),
            ],
          ),

          // Pop-up « tu écoutais ça à cette heure » (invisible sinon).
          const ListenReminderHost(),

          // Mini-lecteur posé juste au-dessus de la barre d'onglets, quel
          // que soit l'onglet affiché.
          if (mediaItem != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: MiniPlayer(currentTrack: _mediaItemToTrack(mediaItem)),
            ),
        ],
      ),
      // Barre translucide posée sur un léger voile de marque plutôt qu'un
      // aplat opaque : le dégradé de l'écran continue derrière elle.
      bottomNavigationBar: GlassBlur(
        child: Container(
        decoration: BoxDecoration(
          // Suit la couleur principale choisie (et plus un violet figé).
          // Thème Verre : voile blanc translucide + liseré lumineux.
          color: AppTheme.glass ? Colors.white.withValues(alpha: 0.10) : null,
          gradient: AppTheme.glass
              ? null
              : LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    AppTheme.brandBottom.withValues(alpha: 0.0),
                    AppTheme.brandBottom.withValues(alpha: 0.22),
                  ],
                ),
          border: Border(
            top: BorderSide(
              color: AppTheme.glass
                  ? Colors.white.withValues(alpha: 0.30)
                  : AppTheme.divider,
            ),
          ),
        ),
        child: NavigationBar(
          selectedIndex: _index,
          onDestinationSelected: (i) {
            if (i != _index) HapticFeedback.selectionClick();
            setState(() {
              _index = i;
              _visited.add(i);
            });
          },
          backgroundColor: Colors.transparent,
          indicatorColor: AppTheme.accentPrimary.withValues(alpha: 0.26),
          indicatorShape: const StadiumBorder(),
          labelTextStyle: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            return AppTheme.bodySmall.copyWith(
              fontSize: 11.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? AppTheme.textPrimary : AppTheme.textTertiary,
            );
          }),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          height: 64,
          labelBehavior: switch (AppTheme.navLabels) {
            NavLabelsKind.always =>
              NavigationDestinationLabelBehavior.alwaysShow,
            NavLabelsKind.selected =>
              NavigationDestinationLabelBehavior.onlyShowSelected,
            NavLabelsKind.none =>
              NavigationDestinationLabelBehavior.alwaysHide,
          },
          destinations: [
            NavigationDestination(
              icon: Icon(Icons.library_music_outlined),
              selectedIcon: Icon(Icons.library_music_rounded, color: AppTheme.accentPrimary),
              label: 'Bibliothèque',
            ),
            NavigationDestination(
              icon: Icon(Icons.explore_outlined),
              selectedIcon: Icon(Icons.explore_rounded, color: AppTheme.accentPrimary),
              label: 'Découvertes',
            ),
            NavigationDestination(
              icon: Icon(Icons.graphic_eq_outlined),
              selectedIcon: Icon(Icons.graphic_eq_rounded, color: AppTheme.accentPrimary),
              label: 'Ambiances',
            ),
            NavigationDestination(
              icon: Icon(Icons.person_outline_rounded),
              selectedIcon: Icon(Icons.person_rounded, color: AppTheme.accentPrimary),
              label: 'Profil',
            ),
          ],
        ),
      ),
      ),
      ),
    );
  }

  /// Convertit un MediaItem du service audio en Track pour l'UI.
  Track _mediaItemToTrack(MediaItem item) {
    return Track()
      ..id = int.tryParse(item.id) ?? 0
      ..title = item.title
      ..artist = item.artist ?? 'Artiste inconnu'
      ..album = (item.album?.isNotEmpty ?? false) ? item.album : null
      ..filePath = item.extras?['filePath'] as String?
      ..coverUrl = item.extras?['coverUrl'] as String?
      ..moodIndex = item.extras?['mood'] != null
          ? MoodTypeExtension.fromString(item.extras!['mood'] as String).index
          : null
      ..moodConfidence = (item.extras?['moodConfidence'] as num?)?.toDouble();
  }
}
