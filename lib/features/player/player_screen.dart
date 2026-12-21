import 'dart:async';

import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_animate/flutter_animate.dart';
import '../../models/track.dart';
import '../../providers/providers.dart';
import '../../services/audio_handler.dart';
import '../../theme/app_theme.dart';
import '../../widgets/player_slider_shapes.dart';
import '../../widgets/track_artwork.dart';
import '../../theme/mood_colors.dart';
import 'equalizer_screen.dart';
import 'queue_screen.dart';
import 'lyrics_screen.dart';
import '../../widgets/track_options_sheet.dart';
import '../../widgets/mood_edit_sheet.dart';
import '../../widgets/mood_aura_backdrop.dart';
import '../../widgets/mood_image.dart';
import '../../utils/app_error.dart';
import '../share/track_share.dart';

class PlayerScreen extends ConsumerStatefulWidget {
  final Track track;
  final List<Track>? tracks;
  final int? initialIndex;

  const PlayerScreen({
    super.key,
    required this.track,
    this.tracks,
    this.initialIndex,
  });

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen>
    with SingleTickerProviderStateMixin {
  PlayerRepeatMode _repeatMode = PlayerRepeatMode.off;
  bool _shuffleMode = false;

  /// Incrémenté à chaque tap sur le coeur : sert de clé à la petite animation
  /// de "pop", pour qu'elle ne se rejoue que sur un tap (et pas quand on
  /// arrive sur un morceau déjà aimé).
  int _likeTapCount = 0;

  /// The track actually shown on screen. Starts as the track the user
  /// tapped, then follows whatever the audio handler is really playing
  /// (updated in build() below) so title/artist/cover stay in sync when
  /// skipping to next/previous.
  late Track _displayTrack = widget.track;

  /// Suivi du swipe par événements bruts (Listener) plutôt que par le
  /// système de gestes de Flutter : les boutons, le slider et la carte
  /// d'ambiance ne peuvent ainsi plus "voler" le geste quand les contrôles
  /// sont affichés. Seul le slider de progression est exclu (un drag dessus
  /// doit faire avancer la musique, pas changer de morceau).
  int? _swipePointer;
  bool _swipeIgnored = false;
  bool _pointerOnSlider = false;
  Axis? _swipeAxis;
  Offset _swipeDelta = Offset.zero;
  Offset _swipeBase = Offset.zero;

  /// Distance avant de considérer un mouvement comme un swipe (même valeur
  /// que le seuil de tap de Flutter, pour qu'un tap ne soit jamais pris pour
  /// un swipe ni l'inverse).
  static const double _swipeSlop = 18.0;

  /// Minimum distance (px) a drag needs to cover before it counts as a
  /// deliberate swipe rather than an accidental brush of the screen.
  static const double _swipeThreshold = 80.0;

  /// Live translation applied to the whole player content: follows the
  /// finger while dragging, then gets animated the rest of the way (either
  /// back to zero, or fully off-screen before completing the underlying
  /// navigation/skip) so next/prev/back/lyrics all feel like a real,
  /// physically-dragged page transition instead of an instant cut.
  Offset _contentOffset = Offset.zero;
  late final AnimationController _transitionController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
  );
  Animation<Offset>? _offsetAnimation;
  bool _isAnimatingTransition = false;

  /// Vitesse du doigt : un geste court mais rapide (« flick ») valide le
  /// swipe même sans atteindre la distance minimale.
  VelocityTracker? _velocity;
  static const double _flingVelocity = 700.0;

  /// Pendant un glissement vertical, la page du morceau suivant/précédent
  /// est dessinée juste derrière le bord et suit le doigt : on la voit
  /// arriver, au lieu de ne la voir qu'après avoir relâché.
  bool _neighborActive = false;
  bool _hasNext = false;
  bool _hasPrev = false;
  Track? _nextTrack;
  Track? _prevTrack;
  String _nextTitle = '';
  String _nextArtist = '';
  String _prevTitle = '';
  String _prevArtist = '';

  /// Après un swipe validé, on affiche tout de suite le nouveau morceau ;
  /// on ignore la synchro avec le service audio tant qu'il n'a pas rattrapé
  /// ce morceau (sinon l'ancien reviendrait une fraction de seconde).
  String? _expectedTrackId;
  Timer? _expectedTimer;

  void _expectTrack(String id) {
    _expectedTrackId = id;
    _expectedTimer?.cancel();
    _expectedTimer = Timer(const Duration(seconds: 2), () {
      _expectedTrackId = null;
      if (mounted) setState(() {});
    });
  }

  /// Reproduit la logique de `skipToNext/skipToPrevious` du service audio
  /// pour savoir quels morceaux sont voisins (et s'il y en a).
  void _resolveNeighbors() {
    _hasNext = _hasPrev = false;
    _nextTrack = _prevTrack = null;
    final handler = ref.read(audioHandlerProvider).valueOrNull;
    if (handler == null) return;
    final queue = handler.fullQueue;
    if (queue.isEmpty) return;
    final idx = queue.indexWhere((i) => i.id == handler.mediaItem.value?.id);
    final wrap = handler.repeatMode == PlayerRepeatMode.all;
    var n = idx + 1;
    if (n >= queue.length) n = wrap ? 0 : -1;
    var p = idx - 1;
    if (p < 0) p = wrap ? queue.length - 1 : -1;
    final tracks = ref.read(trackProvider).tracks;
    Track? find(String id) =>
        tracks.where((t) => t.id.toString() == id).firstOrNull;
    if (n >= 0) {
      _hasNext = true;
      _nextTrack = find(queue[n].id);
      _nextTitle = queue[n].title;
      _nextArtist = queue[n].artist ?? '';
    }
    if (p >= 0) {
      _hasPrev = true;
      _prevTrack = find(queue[p].id);
      _prevTitle = queue[p].title;
      _prevArtist = queue[p].artist ?? '';
    }
  }

  /// Contrôle l'affichage des boutons/barre de progression par-dessus la
  /// pochette plein écran : visible à l'ouverture, se cache tout seul
  /// après [_hideDelay] (5 s) d'inactivité, et un tap sur l'écran bascule l'état
  /// (le retoucher relance le minuteur, le recacher l'annule).
  bool _controlsVisible = true;
  Timer? _hideTimer;
  static const Duration _hideDelay = Duration(seconds: 5);

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(_hideDelay, () {
      if (mounted) setState(() => _controlsVisible = false);
    });
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) {
      _scheduleHide();
    } else {
      _hideTimer?.cancel();
    }
  }

  void _onPointerDown(PointerDownEvent e) {
    final onSlider = _pointerOnSlider;
    _pointerOnSlider = false;
    if (_swipePointer != null) return; // un seul doigt suivi
    _swipePointer = e.pointer;
    _swipeIgnored = onSlider || _isAnimatingTransition;
    _swipeAxis = null;
    _swipeDelta = Offset.zero;
    _swipeBase = Offset.zero;
    _velocity = VelocityTracker.withKind(e.kind)
      ..addPosition(e.timeStamp, e.position);
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (e.pointer != _swipePointer || _swipeIgnored) return;
    _swipeDelta += e.delta;
    _velocity?.addPosition(e.timeStamp, e.position);

    // Verrouille l'axe dès que le doigt a assez bougé : le contenu ne suit
    // plus que horizontalement OU verticalement (pas de diagonale bancale).
    if (_swipeAxis == null) {
      if (_swipeDelta.distance < _swipeSlop) return;
      _swipeAxis = _swipeDelta.dx.abs() > _swipeDelta.dy.abs()
          ? Axis.horizontal
          : Axis.vertical;
      _swipeBase = _swipeDelta; // évite un saut de 18px au démarrage
      if (_swipeAxis == Axis.vertical) {
        _resolveNeighbors();
        _neighborActive = true;
      }
    }

    final moved = _swipeDelta - _swipeBase;
    setState(() {
      if (_swipeAxis == Axis.horizontal) {
        _contentOffset = Offset(moved.dx, 0);
      } else {
        // Pas de morceau dans cette direction (début/fin de file) : la page
        // résiste au doigt au lieu de partir.
        final hasTarget = moved.dy < 0 ? _hasNext : _hasPrev;
        _contentOffset = Offset(0, hasTarget ? moved.dy : moved.dy * 0.3);
      }
    });
  }

  void _onPointerUp(PointerUpEvent e) {
    if (e.pointer != _swipePointer) return;
    final axis = _swipeAxis;
    final swiping = axis != null && !_swipeIgnored;
    final velocity = _velocity?.getVelocity().pixelsPerSecond ?? Offset.zero;
    _swipePointer = null;
    _swipeAxis = null;
    _velocity = null;
    if (swiping) _finishSwipe(axis, velocity);
  }

  void _onPointerCancel(PointerCancelEvent e) {
    if (e.pointer != _swipePointer) return;
    final swiping = _swipeAxis != null && !_swipeIgnored;
    _swipePointer = null;
    _swipeAxis = null;
    _velocity = null;
    if (swiping) _snapContentBack();
  }

  void _finishSwipe(Axis axis, Offset velocity) {
    if (_isAnimatingTransition) return;
    final size = MediaQuery.of(context).size;

    if (axis == Axis.horizontal) {
      final dx = _contentOffset.dx;
      final fling = velocity.dx.abs() > _flingVelocity &&
          dx.abs() > 12 &&
          (velocity.dx < 0) == (dx < 0);
      if (dx.abs() < _swipeThreshold && !fling) {
        _snapContentBack();
        return;
      }
      if (dx < 0) {
        // Swipe gauche -> paroles : le contenu finit de sortir de l'écran,
        // puis la page des paroles arrive depuis la droite.
        _runOffsetAnimation(
          target: Offset(-size.width, 0),
          curve: Curves.easeInCubic,
          onComplete: () {
            Navigator.of(context)
                .push(_buildSlideRoute(LyricsScreen(track: _displayTrack)))
                .then((_) => _resetContentOffset());
          },
        );
      } else {
        // Swipe droite -> retour à la liste.
        _animatedPop(direction: Offset(size.width, 0));
      }
    } else {
      final dy = _contentOffset.dy;
      final goingNext = dy < 0;
      final hasTarget = goingNext ? _hasNext : _hasPrev;
      final fling = velocity.dy.abs() > _flingVelocity &&
          dy.abs() > 12 &&
          (velocity.dy < 0) == goingNext;
      if (!hasTarget || (dy.abs() < _swipeThreshold && !fling)) {
        _snapContentBack();
        return;
      }
      // Swipe haut -> morceau suivant, swipe bas -> précédent.
      final target = goingNext ? _nextTrack : _prevTrack;
      if (target != null) {
        _commitToNeighbor(goingNext: goingNext, target: target, size: size);
      } else {
        // Morceau voisin hors bibliothèque (pas de page à afficher) :
        // ancienne animation, sortie puis entrée.
        _neighborActive = false;
        _slideToTrack(goingNext: goingNext, size: size);
      }
    }
  }

  /// Termine le glissement : la page courante finit de sortir pendant que la
  /// voisine (déjà visible sous le doigt) finit d'arriver, puis on change
  /// vraiment de morceau sans deuxième animation.
  Future<void> _commitToNeighbor({
    required bool goingNext,
    required Track target,
    required Size size,
  }) async {
    await _runOffsetAnimation(
      target: Offset(0, goingNext ? -size.height : size.height),
      curve: Curves.easeOutCubic,
    );
    if (!mounted) return;
    _expectTrack(target.id.toString());
    setState(() {
      _displayTrack = target;
      _contentOffset = Offset.zero;
      _neighborActive = false;
    });
    if (goingNext) {
      _skipToNext();
    } else {
      _skipToPrevious();
    }
  }

  /// Eases the dragged content back to its resting position - used when a
  /// drag didn't cross the swipe threshold.
  void _snapContentBack() {
    _runOffsetAnimation(
      target: Offset.zero,
      curve: Curves.easeOutCubic,
      onComplete: () {
        if (mounted) setState(() => _neighborActive = false);
      },
    );
  }

  void _resetContentOffset() {
    if (mounted) setState(() => _contentOffset = Offset.zero);
  }

  /// Drives [_contentOffset] from its current value to [target] over the
  /// transition controller, optionally running [onComplete] once it lands -
  /// this is what makes both the cancelled (snap-back) and committed
  /// (finish leaving the screen) cases feel like one continuous gesture.
  Future<void> _runOffsetAnimation({
    required Offset target,
    required Curve curve,
    VoidCallback? onComplete,
  }) async {
    setState(() => _isAnimatingTransition = true);
    _offsetAnimation = Tween<Offset>(begin: _contentOffset, end: target).animate(
      CurvedAnimation(parent: _transitionController, curve: curve),
    );
    void listener() {
      setState(() => _contentOffset = _offsetAnimation!.value);
    }

    _offsetAnimation!.addListener(listener);
    await _transitionController.forward(from: 0);
    _offsetAnimation!.removeListener(listener);
    if (mounted) setState(() => _isAnimatingTransition = false);
    onComplete?.call();
  }

  /// Slides the whole player content off-screen (in [direction]) before
  /// popping, so the back gesture and the top-bar back button both get the
  /// same dragged-away transition instead of an instant pop.
  Future<void> _animatedPop({Offset? direction}) async {
    if (_isAnimatingTransition) return;
    final size = MediaQuery.of(context).size;
    // Default: slide down, matching the down-chevron back button. A swipe
    // to the right passes its own horizontal target instead.
    final target = direction ?? Offset(0, size.height);
    await _runOffsetAnimation(target: target, curve: Curves.easeInCubic);
    if (mounted) Navigator.of(context).pop();
  }

  /// Slides the current track's artwork/title out toward [goingNext]'s edge
  /// of the screen, performs the actual skip once it's off, then slides the
  /// (by then updated) content back in from the opposite edge - a manual
  /// version of the classic "next page" scroll transition, since next/prev
  /// stay on this same route rather than pushing a new one.
  Future<void> _slideToTrack({required bool goingNext, required Size size}) async {
    if (_isAnimatingTransition) return;
    final exitOffset = Offset(0, goingNext ? -size.height : size.height);
    await _runOffsetAnimation(target: exitOffset, curve: Curves.easeInCubic);

    if (goingNext) {
      _skipToNext();
    } else {
      _skipToPrevious();
    }

    // Position the (about to appear) next track just off the opposite edge,
    // then ease it in to zero - continuing the same motion the finger/tap
    // started rather than popping straight to the final frame.
    setState(() => _contentOffset = Offset(0, goingNext ? size.height : -size.height));
    await _runOffsetAnimation(target: Offset.zero, curve: Curves.easeOutCubic);
  }

  /// A push/pop transition where the new page slides in from the right and
  /// the current one slides out underneath it, matching the direction of
  /// the left-swipe that opens it.
  Route<T> _buildSlideRoute<T>(Widget page) {
    return PageRouteBuilder<T>(
      transitionDuration: const Duration(milliseconds: 320),
      reverseTransitionDuration: const Duration(milliseconds: 280),
      pageBuilder: (context, animation, secondaryAnimation) => page,
      transitionsBuilder: (context, animation, secondaryAnimation, child) {
        final incoming = Tween<Offset>(
          begin: const Offset(1, 0),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic));
        final outgoing = Tween<Offset>(
          begin: Offset.zero,
          end: const Offset(-0.25, 0),
        ).animate(CurvedAnimation(parent: secondaryAnimation, curve: Curves.easeInCubic));
        return SlideTransition(
          position: outgoing,
          child: SlideTransition(position: incoming, child: child),
        );
      },
    );
  }

  StreamSubscription<dynamic>? _repeatSub;
  StreamSubscription<dynamic>? _shuffleSub;

  @override
  void initState() {
    super.initState();
    _playTrack();
    _scheduleHide();
    // Listen to repeat and shuffle mode changes
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // L'écran a pu être fermé avant ce premier frame : ne rien écouter.
      if (!mounted) return;
      final audioHandlerAsync = ref.read(audioHandlerProvider);
      audioHandlerAsync.whenData((handler) {
        _repeatMode = handler.repeatMode;
        _shuffleMode = handler.shuffleMode;
        _repeatSub = handler.repeatModeStream.listen((mode) {
          if (mounted) {
            setState(() {
              _repeatMode = mode;
            });
          }
        });
        _shuffleSub = handler.shuffleModeStream.listen((shuffle) {
          if (mounted) {
            setState(() {
              _shuffleMode = shuffle;
            });
          }
        });
      });
    });
  }

  @override
  void dispose() {
    // Le handler audio est un singleton : sans annulation, chaque ouverture
    // du lecteur laissait un écouteur qui retenait l'écran en mémoire.
    _expectedTimer?.cancel();
    _repeatSub?.cancel();
    _shuffleSub?.cancel();
    _hideTimer?.cancel();
    _transitionController.dispose();
    super.dispose();
  }

  Future<void> _playTrack() async {
    final audioHandlerAsync = ref.read(audioHandlerProvider);
    audioHandlerAsync.when(
      data: (handler) async {
        try {
          final alreadyCurrent = handler.isLoadedTrack(_displayTrack.id);
          if (widget.tracks != null && widget.initialIndex != null) {
            if (alreadyCurrent) {
              // Le morceau touché dans la liste est déjà celui en cours :
              // on ouvre simplement le lecteur, sans rien relancer.
              // (Remplacer la file avec playTrackFromList() le rejouerait
              // depuis le début.) On ne fait que reprendre s'il était en
              // pause.
              if (!handler.playbackState.value.playing) {
                await handler.play();
              }
            } else {
              // Play with queue context - replace queue
              await handler.playTrackFromList(widget.tracks!, widget.initialIndex!);
            }
          } else {
            // If this is already the track that's currently loaded (e.g.
            // tapping the mini player to open the full player while a
            // song is mid-playback), don't touch the queue position at
            // all - skipToQueueItem() seeks back to 0, which is exactly
            // the "restarts from the beginning" bug. Just make sure it's
            // playing (in case it was paused) and leave position alone.
            if (handler.isLoadedTrack(_displayTrack.id)) {
              if (!handler.playbackState.value.playing) {
                await handler.play();
              }
            } else {
              // Check if there's an existing queue
              final currentQueue = handler.fullQueue;
              if (currentQueue.isNotEmpty) {
                // Find the tapped track in queue and just play it
                final index = currentQueue.indexWhere(
                  (item) => item.id == _displayTrack.id.toString(),
                );
                if (index >= 0) {
                  await handler.skipToQueueItem(index);
                } else {
                  // Track not in queue, add and play
                  await handler.addAndPlayTrack(_displayTrack);
                }
              } else {
                // No queue, just play single track
                await handler.addAndPlayTrack(_displayTrack);
              }
            }
          }
        } catch (e) {
          if (mounted) {
            showAppError(
              context,
              'Impossible de lire ce morceau. Il a peut-être été déplacé ou supprimé.',
            );
            debugPrint('[erreur] lecture : $e');
          }
        }
      },
      loading: () {
        // Audio service still starting up (e.g. very first launch): retry
        // once it's ready instead of silently doing nothing.
        ref.read(audioHandlerProvider.future).then((_) {
          if (mounted) _playTrack();
        });
      },
      error: (e, st) {
        if (mounted) {
          showAppError(
            context,
            'Le lecteur audio est indisponible. Ferme puis relance l\'app.',
          );
          debugPrint('[erreur] lecteur audio : $e');
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // Keep the displayed track in sync with whatever the audio handler is
    // really playing (changes on skip/next/previous), falling back to the
    // initially-tapped track if we can't resolve a match yet. Always watch
    // trackProvider (not just inside the id-mismatch branch) so this screen
    // also rebuilds when the *same* track's data changes in place - e.g.
    // its mood/confidence being edited from the sheet below.
    final knownTracks = ref.watch(trackProvider.select((s) => s.tracks));
    final currentMediaItem = ref.watch(currentTrackProvider).valueOrNull;
    if (_expectedTrackId != null && currentMediaItem?.id == _expectedTrackId) {
      _expectedTrackId = null;
      _expectedTimer?.cancel();
    }
    if (_expectedTrackId == null &&
        currentMediaItem != null &&
        currentMediaItem.id != _displayTrack.id.toString()) {
      final matched = knownTracks.where((t) => t.id.toString() == currentMediaItem.id);
      if (matched.isNotEmpty) {
        _displayTrack = matched.first;
      }
    }

    final moodColors = MoodColors.forMood(_displayTrack.mood);
    final isPlaying = ref.watch(isPlayingProvider);
    final duration = ref.watch(durationProvider).valueOrNull ?? Duration.zero;

    // Page du morceau voisin, collée au bord de la page qui glisse.
    Widget? neighborPage;
    final dyOffset = _contentOffset.dy;
    if (_neighborActive && dyOffset != 0) {
      final goingNext = dyOffset < 0;
      if (goingNext ? _hasNext : _hasPrev) {
        final h = MediaQuery.of(context).size.height;
        neighborPage = Transform.translate(
          offset: Offset(0, (goingNext ? h : -h) + dyOffset),
          child: _buildNeighborPage(
            goingNext ? _nextTrack : _prevTrack,
            goingNext ? _nextTitle : _prevTitle,
            goingNext ? _nextArtist : _prevArtist,
          ),
        );
      }
    }

    return Scaffold(
      backgroundColor: Colors.black,
      body: Listener(
        // Swipes (next/prev/lyrics/back) : événements bruts, valables que
        // les boutons soient affichés ou non.
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: GestureDetector(
        // Un tap simple sur l'écran bascule l'affichage des boutons.
        behavior: HitTestBehavior.opaque,
        onTap: _toggleControls,
        child: ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Transform.translate(
            offset: _contentOffset,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Pochette centrée à la largeur de l'écran, fond flou autour.
                TrackArtworkFitBlur(
                  track: _displayTrack,
                  // Aura de l'ambiance en fond : image floutée qui dérive
                  // pendant la lecture, aux couleurs de l'ambiance.
                  backdrop: _displayTrack.mood == null
                      ? null
                      : MoodAuraBackdrop(
                          mood: _displayTrack.mood!,
                          animate: isPlaying,
                        ),
                ),
                // Voile sombre en haut et en bas pour que le titre et les
                // boutons restent lisibles quelle que soit la pochette.
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color.fromRGBO(0, 0, 0, 0.65),
                        Color.fromRGBO(0, 0, 0, 0.05),
                        Color.fromRGBO(0, 0, 0, 0.05),
                        Color.fromRGBO(0, 0, 0, 0.8),
                      ],
                      stops: [0, 0.28, 0.5, 1],
                    ),
                  ),
                ),
                SafeArea(
                  child: Column(
                    children: [
                      // Titre + artiste : toujours visibles, comme sur la
                      // référence. Seuls les boutons qui les entourent (retour,
                      // options) apparaissent/disparaissent avec les contrôles.
                      _buildTopBar(moodColors),
                      // Message d'erreur de lecture (fichier introuvable,
                      // permission révoquée...) : sans ça, un morceau qui
                      // refuse de jouer passait inaperçu à 00:00.
                      _buildErrorBanner(),
                      const Spacer(),
                      // Barre de progression + contrôles de lecture : se
                      // cachent en glissant vers le bas et en s'effaçant après
                      // 3s d'inactivité, ou dès qu'on retape sur l'écran.
                      AnimatedSlide(
                        duration: const Duration(milliseconds: 260),
                        curve: Curves.easeInOut,
                        offset: _controlsVisible ? Offset.zero : const Offset(0, 0.12),
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 220),
                          opacity: _controlsVisible ? 1 : 0,
                          child: IgnorePointer(
                            ignoring: !_controlsVisible,
                            child: Padding(
                              padding: const EdgeInsets.only(bottom: AppTheme.spacingL),
                              child: Column(
                                children: [
                                  _buildMoodLikeRow(moodColors),
                                  const SizedBox(height: AppTheme.spacingS),
                                  // La position change ~5 fois par seconde : seule la
                                  // barre de progression doit se reconstruire, pas tout
                                  // l'écran (swipes, pochette, boutons).
                                  Consumer(
                                    builder: (context, ref, _) {
                                      final position =
                                          ref.watch(currentPositionProvider);
                                      return _buildProgressBar(
                                          moodColors, position, duration);
                                    },
                                  ),
                                  const SizedBox(height: AppTheme.spacingL),
                                  _buildControls(moodColors, isPlaying),
                                  const SizedBox(height: AppTheme.spacingS),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
              if (neighborPage != null) neighborPage,
            ],
          ),
        ),
      ),
      ),
    );
  }

  /// Haut de l'écran : une rangée de boutons (retour à gauche, actions à
  /// droite) qui s'efface avec les contrôles, puis le titre et l'artiste,
  /// toujours affichés. Les boutons gardent leur place une fois masqués,
  /// donc le texte ne bouge jamais.
  /// Version légère de la page d'un morceau (pochette, voile, titre,
  /// artiste), affichée sous le doigt pendant un glissement vertical. Les
  /// boutons et la barre de progression apparaissent une fois le morceau
  /// réellement changé.
  Widget _buildNeighborPage(Track? track, String title, String artist) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (track != null)
          TrackArtworkFitBlur(track: track)
        else
          const ColoredBox(color: Colors.black),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color.fromRGBO(0, 0, 0, 0.65),
                Color.fromRGBO(0, 0, 0, 0.05),
                Color.fromRGBO(0, 0, 0, 0.05),
                Color.fromRGBO(0, 0, 0, 0.8),
              ],
              stops: [0, 0.28, 0.5, 1],
            ),
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppTheme.spacingM,
              AppTheme.spacingS,
              AppTheme.spacingM,
              AppTheme.spacingS,
            ),
            child: Column(
              children: [
                // Même hauteur que la rangée de boutons de la vraie page.
                const SizedBox(height: 44),
                const SizedBox(height: AppTheme.spacingS),
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: AppTheme.spacingM),
                  child: Column(
                    children: [
                      Text(
                        title,
                        style: AppTheme.headlineLarge.copyWith(
                          fontSize: 22,
                          height: 1.2,
                          color: AppTheme.textPrimary,
                        ),
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: AppTheme.spacingXS),
                      Text(
                        artist,
                        style: AppTheme.bodyLarge.copyWith(
                          color: AppTheme.textSecondary,
                          fontWeight: FontWeight.w500,
                        ),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTopBar(MoodColors moodColors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppTheme.spacingM,
        AppTheme.spacingS,
        AppTheme.spacingM,
        AppTheme.spacingS,
      ),
      child: Column(
        children: [
          AnimatedOpacity(
            duration: const Duration(milliseconds: 220),
            opacity: _controlsVisible ? 1 : 0,
            child: IgnorePointer(
              ignoring: !_controlsVisible,
              child: Row(
                children: [
                  _glassCircleButton(
                    icon: Icons.keyboard_arrow_down_rounded,
                    iconSize: 28,
                    onTap: () => _animatedPop(),
                  ),
                  const Spacer(),
                  _buildActionsPill(),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppTheme.spacingS),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppTheme.spacingM),
            child: Column(
              children: [
                Text(
                  _displayTrack.title,
                  style: AppTheme.headlineLarge.copyWith(
                    fontSize: 22,
                    height: 1.2,
                    color: AppTheme.textPrimary,
                    shadows: [
                      Shadow(
                        color: Colors.black.withValues(alpha: 0.45),
                        blurRadius: 12,
                      ),
                    ],
                  ),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: AppTheme.spacingXS),
                Text(
                  _displayTrack.artist,
                  style: AppTheme.bodyLarge.copyWith(
                    color: AppTheme.textSecondary,
                    fontWeight: FontWeight.w500,
                    shadows: [
                      Shadow(
                        color: Colors.black.withValues(alpha: 0.45),
                        blurRadius: 10,
                      ),
                    ],
                  ),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Fond commun des boutons "verre" posés sur la pochette : voile sombre
  /// translucide + fin liseré clair. Volontairement sans flou (BackdropFilter)
  /// : le contenu glisse pendant les swipes et un flou y laisserait des
  /// artefacts (voir TrackArtworkFitBlur).
  BoxDecoration _glassDecoration({bool circle = false}) {
    return BoxDecoration(
      color: Colors.black.withValues(alpha: 0.30),
      shape: circle ? BoxShape.circle : BoxShape.rectangle,
      borderRadius: circle ? null : BorderRadius.circular(AppTheme.radiusFull),
      border: Border.all(
        color: Colors.white.withValues(alpha: 0.12),
        width: 1,
      ),
    );
  }

  Widget _glassCircleButton({
    required IconData icon,
    required VoidCallback onTap,
    double iconSize = 22,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        alignment: Alignment.center,
        decoration: _glassDecoration(circle: true),
        child: Icon(icon, size: iconSize, color: AppTheme.textPrimary),
      ),
    );
  }

  /// Partager, égaliseur et options regroupés dans une seule pastille.
  Widget _buildActionsPill() {
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: AppTheme.spacingXS),
      decoration: _glassDecoration(),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _pillAction(Icons.share_rounded, _shareCurrentTrack),
          _pillAction(
            Icons.equalizer_rounded,
            () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const EqualizerScreen()),
            ),
          ),
          _pillAction(Icons.more_vert_rounded, _showOptionsSheet),
        ],
      ),
    );
  }

  Widget _pillAction(IconData icon, VoidCallback onTap) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 40,
        height: 44,
        child: Icon(icon, size: 21, color: AppTheme.textPrimary),
      ),
    );
  }

  /// Bandeau d'erreur de lecture, affiché juste sous le titre quand le
  /// morceau en cours ne peut pas être lu (fichier introuvable, permission
  /// révoquée, codec non supporté). Disparaît dès que la lecture reprend.
  Widget _buildErrorBanner() {
    final error = ref.watch(playbackErrorProvider);
    if (error == null || error.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppTheme.spacingM),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(
          horizontal: AppTheme.spacingM,
          vertical: AppTheme.spacingS,
        ),
        decoration: BoxDecoration(
          color: Colors.redAccent.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(AppTheme.radiusM),
          border: Border.all(
            color: Colors.redAccent.withValues(alpha: 0.45),
            width: 1,
          ),
        ),
        child: Row(
          children: [
            const Icon(Icons.error_outline_rounded,
                color: Colors.redAccent, size: 18),
            const SizedBox(width: AppTheme.spacingS),
            Expanded(
              child: Text(
                error,
                style: AppTheme.bodySmall.copyWith(color: Colors.redAccent),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Rangée au-dessus de la barre de progression : l'ambiance du morceau
  /// (pastille compacte, un tap ouvre l'édition) à gauche, le coeur à droite.
  Widget _buildMoodLikeRow(MoodColors moodColors) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTheme.spacingXL + AppTheme.spacingS,
      ),
      child: Row(
        children: [
          Expanded(
            child: _displayTrack.isClassified
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: _buildMoodChip(moodColors),
                  )
                : const SizedBox.shrink(),
          ),
          const SizedBox(width: AppTheme.spacingM),
          _buildLikeButton(moodColors),
        ],
      ),
    );
  }

  Widget _buildLikeButton(MoodColors moodColors) {
    final liked = _displayTrack.isLiked;
    // Zone tactile de 48x48 (le cercle visible), retour haptique au tap et
    // petit effet de rebond sur le coeur.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.mediumImpact();
        ref.read(trackProvider.notifier).toggleLike(_displayTrack);
        setState(() => _likeTapCount++);
      },
      child: TweenAnimationBuilder<double>(
        key: ValueKey(_likeTapCount),
        tween: Tween<double>(
          begin: _likeTapCount == 0 ? 1.0 : 0.7,
          end: 1.0,
        ),
        duration: const Duration(milliseconds: 420),
        curve: Curves.elasticOut,
        builder: (context, scale, child) =>
            Transform.scale(scale: scale, child: child),
        child: AnimatedContainer(
          duration: AppTheme.animNormal,
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: liked
                ? moodColors.primary.withValues(alpha: 0.18)
                : Colors.black.withValues(alpha: 0.30),
            border: Border.all(
              color: liked
                  ? moodColors.primary.withValues(alpha: 0.55)
                  : Colors.white.withValues(alpha: 0.12),
              width: 1,
            ),
          ),
          child: Icon(
            liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            color: liked ? moodColors.primary : AppTheme.textPrimary,
            size: 24,
          ),
        ),
      ),
    );
  }

  Widget _buildProgressBar(MoodColors moodColors, Duration position, Duration duration) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppTheme.spacingXXL),
      child: Column(
        children: [
          // Slider (exclu du swipe : un drag dessus = seek)
          Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => _pointerOnSlider = true,
            child: SliderTheme(
            data: SliderThemeData(
              activeTrackColor: AppTheme.accentPrimary,
              inactiveTrackColor: Colors.white.withValues(alpha: 0.18),
              thumbColor: Colors.white,
              thumbShape: GlowThumbShape(glow: AppTheme.accentPrimary),
              overlayShape: const RoundSliderOverlayShape(
                overlayRadius: 18,
              ),
              overlayColor: AppTheme.accentPrimary.withValues(alpha: 0.2),
              trackHeight: 6,
              trackShape: GradientTrackShape(
                gradient: LinearGradient(
                  colors: [
                    AppTheme.accentPrimary,
                    AppTheme.accentSecondary,
                  ],
                ),
              ),
            ),
            child: Slider(
              value: position.inSeconds.toDouble().clamp(
                    0.0,
                    duration.inSeconds.toDouble(),
                  ),
              max: duration.inSeconds.toDouble() > 0
                  ? duration.inSeconds.toDouble()
                  : 1,
              onChanged: (value) {
                _seekTo(Duration(seconds: value.toInt()));
              },
            ),
          ),
          ),
          // Time labels
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppTheme.spacingS),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _formatDuration(position),
                  style: AppTheme.bodySmall.copyWith(
                    color: AppTheme.textSecondary,
                    fontFeatures: [const FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  _formatDuration(duration),
                  style: AppTheme.bodySmall.copyWith(
                    color: AppTheme.textSecondary,
                    fontFeatures: [const FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildControls(MoodColors moodColors, bool isPlaying) {
    // Shuffle + répétition : un seul bouton qui fait défiler les états
    // (désactivé -> aléatoire -> répéter tout -> répéter un -> désactivé).
    final shuffle = _buildShuffleRepeatButton(moodColors);
    // File d'attente.
    final queue = _buildQueueButton(moodColors);
    final transport = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Previous track
        _buildControlButton(
          icon: Icons.skip_previous_rounded,
          size: 32,
          onTap: () {
            _slideToTrack(goingNext: false, size: MediaQuery.of(context).size);
          },
        ),
        const SizedBox(width: AppTheme.spacingM),
        // Play/Pause (main button)
        _buildPlayButton(moodColors, isPlaying),
        const SizedBox(width: AppTheme.spacingM),
        // Next track
        _buildControlButton(
          icon: Icons.skip_next_rounded,
          size: 32,
          onTap: () {
            _slideToTrack(goingNext: true, size: MediaQuery.of(context).size);
          },
        ),
      ],
    );

    // Disposition choisie dans Profil > Thème.
    final Widget content;
    switch (AppTheme.controlsLayout) {
      case ControlsLayout.classic:
        content = Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [shuffle, transport, queue],
        );
      case ControlsLayout.grouped:
        content = Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            shuffle,
            const SizedBox(width: AppTheme.spacingS),
            transport,
            const SizedBox(width: AppTheme.spacingS),
            queue,
          ],
        );
      case ControlsLayout.split:
        content = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            transport,
            const SizedBox(height: AppTheme.spacingS),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [shuffle, queue],
            ),
          ],
        );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppTheme.spacingXL),
      child: content,
    );
  }

  Widget _buildControlButton({
    required IconData icon,
    required double size,
    required VoidCallback onTap,
  }) {
    // Icône visuellement inchangée, mais zone tactile de 48x48 (taille
    // recommandée) centrée dessus - pas besoin de viser pile les 32px de
    // l'icône pour que le tap soit pris en compte.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: SizedBox(
        width: 48,
        height: 48,
        child: Center(
          child: Icon(
            icon,
            size: size,
            color: AppTheme.textPrimary,
          ),
        ),
      ),
    );
  }

  Widget _buildPlayButton(MoodColors moodColors, bool isPlaying) {
    return GestureDetector(
      onTap: () {
        _togglePlayPause(isPlaying);
      },
      // RepaintBoundary : la pulsation de 2 % ne fait plus redessiner la
      // lueur floue (blur 28) à chaque image, seul le calque est agrandi.
      child: RepaintBoundary(
      child: AnimatedContainer(
        duration: AppTheme.animNormal,
        width: AppTheme.btn(72),
        height: AppTheme.btn(72),
        decoration: AppTheme.primaryButton(
          size: AppTheme.btn(72),
          glowBlur: 28,
          glowAlpha: 0.55,
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.25),
            width: 1,
          ),
        ),
        child: Icon(
          isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
          color: Colors.white,
          size: AppTheme.btn(40),
        ),
      ),
      ),
    ).animate(onPlay: (controller) => isPlaying ? controller.repeat(reverse: true) : controller.stop())
      .scale(
        duration: const Duration(milliseconds: 200),
        begin: const Offset(1, 1),
        end: const Offset(1.02, 1.02),
      );
  }

  void _togglePlayPause(bool isPlaying) {
    HapticFeedback.lightImpact();
    final audioHandlerAsync = ref.read(audioHandlerProvider);
    audioHandlerAsync.whenData((handler) {
      if (isPlaying) {
        handler.pause();
      } else {
        handler.play();
      }
    });
  }

  void _seekTo(Duration position) {
    final audioHandlerAsync = ref.read(audioHandlerProvider);
    audioHandlerAsync.whenData((handler) {
      handler.seek(position);
    });
  }

  void _skipToPrevious() {
    final audioHandlerAsync = ref.read(audioHandlerProvider);
    audioHandlerAsync.whenData((handler) {
      handler.skipToPrevious();
    });
  }

  void _skipToNext() {
    final audioHandlerAsync = ref.read(audioHandlerProvider);
    audioHandlerAsync.whenData((handler) {
      handler.skipToNext();
    });
  }

  /// Fait avancer le bouton fusionné shuffle/répétition d'un cran :
  /// désactivé -> aléatoire -> répéter tout -> répéter un -> désactivé.
  /// Un seul de ces trois états peut être actif à la fois, puisqu'ils
  /// partagent maintenant un seul bouton.
  void _cycleShuffleRepeat() {
    final audioHandlerAsync = ref.read(audioHandlerProvider);
    audioHandlerAsync.whenData((handler) {
      if (_shuffleMode) {
        handler.toggleShuffle();
        handler.setPlayerRepeatMode(PlayerRepeatMode.all);
      } else if (_repeatMode == PlayerRepeatMode.all) {
        handler.setPlayerRepeatMode(PlayerRepeatMode.one);
      } else if (_repeatMode == PlayerRepeatMode.one) {
        handler.setPlayerRepeatMode(PlayerRepeatMode.off);
      } else {
        handler.toggleShuffle();
      }
    });
  }

  Widget _buildShuffleRepeatButton(MoodColors moodColors) {
    final IconData icon;
    final bool active;
    if (_shuffleMode) {
      icon = Icons.shuffle_rounded;
      active = true;
    } else if (_repeatMode == PlayerRepeatMode.all) {
      icon = Icons.repeat_rounded;
      active = true;
    } else if (_repeatMode == PlayerRepeatMode.one) {
      icon = Icons.repeat_one_rounded;
      active = true;
    } else {
      icon = Icons.shuffle_rounded;
      active = false;
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _cycleShuffleRepeat,
      child: SizedBox(
        width: 48,
        height: 48,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Icon(
              icon,
              size: 24,
              color: active ? moodColors.primary : AppTheme.textSecondary,
            ),
            // Petit point sous l'icône : l'état actif se voit même quand
            // la couleur de l'ambiance est proche de celle de la pochette.
            Positioned(
              bottom: 5,
              child: AnimatedContainer(
                duration: AppTheme.animFast,
                width: 4,
                height: 4,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: active ? moodColors.primary : Colors.transparent,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQueueButton(MoodColors moodColors) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _showQueueScreen,
      child: const SizedBox(
        width: 48,
        height: 48,
        child: Center(
          child: Icon(
            Icons.queue_music_rounded,
            size: 24,
            color: AppTheme.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _moodIconFallback(MoodColors moodColors) {
    return Center(
      child: Icon(
        _displayTrack.mood?.iconData ?? Icons.music_note_rounded,
        size: 24,
        color: moodColors.primary,
      ),
    );
  }

  /// Pastille compacte de l'ambiance : image ronde, nom, ambiance
  /// secondaire et confiance. Un tap ouvre la feuille d'édition.
  Widget _buildMoodChip(MoodColors moodColors) {
    final mood = _displayTrack.mood;
    final secondary = _displayTrack.effectiveSecondaryMood;
    final secondaryColor = MoodColors.forMood(secondary).primary;
    final confidence = _displayTrack.moodConfidence;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => showMoodEditSheet(context, ref, _displayTrack),
      child: Container(
        padding: const EdgeInsets.fromLTRB(6, 6, 14, 6),
        decoration: BoxDecoration(
          color: Color.alphaBlend(
            moodColors.primary.withValues(alpha: 0.16),
            Colors.black.withValues(alpha: 0.35),
          ),
          borderRadius: BorderRadius.circular(AppTheme.radiusFull),
          border: Border.all(
            color: moodColors.primary.withValues(alpha: 0.35),
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Même image que sur la carte de « Ambiances » (photo, animé ou
            // image importée) ; l'icône ne sert que de secours.
            Container(
              width: 36,
              height: 36,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: moodColors.primary.withValues(alpha: 0.2),
                border: Border.all(
                  color: moodColors.primary.withValues(alpha: 0.45),
                  width: 1,
                ),
              ),
              child: mood == null
                  ? _moodIconFallback(moodColors)
                  : MoodImage(
                      mood: mood,
                      cacheWidth: 108,
                      fallback: (_) => _moodIconFallback(moodColors),
                    ),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _displayTrack.moodDisplayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.labelLarge.copyWith(
                      color: moodColors.primary,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.2,
                    ),
                  ),
                  if (secondary != null || confidence != null)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (secondary != null) ...[
                          Icon(secondary.iconData,
                              size: 12, color: secondaryColor),
                          const SizedBox(width: 3),
                          Flexible(
                            child: Text(
                              '+ ${secondary.displayName}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.bodySmall.copyWith(
                                color: secondaryColor,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                        if (secondary != null && confidence != null)
                          Padding(
                            padding:
                                const EdgeInsets.symmetric(horizontal: 5),
                            child: Text('·', style: AppTheme.bodySmall),
                          ),
                        if (confidence != null)
                          Text(
                            secondary == null
                                ? 'Confiance ${(confidence * 100).toStringAsFixed(0)}%'
                                : '${(confidence * 100).toStringAsFixed(0)}%',
                            style: AppTheme.bodySmall,
                          ),
                      ],
                    ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Icon(
              Icons.edit_rounded,
              size: 14,
              color: moodColors.primary.withValues(alpha: 0.7),
            ),
          ],
        ),
      ),
    ).animate().fadeIn(
          duration: AppTheme.animSlow,
          delay: const Duration(milliseconds: 300),
        );
  }

  String _formatDuration(Duration duration) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final hours = twoDigits(duration.inHours);
    final minutes = twoDigits(duration.inMinutes.remainder(60));
    final seconds = twoDigits(duration.inSeconds.remainder(60));

    return duration.inHours > 0
        ? '$hours:$minutes:$seconds'
        : '$minutes:$seconds';
  }

  void _showQueueScreen() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => const QueueScreen(),
      ),
    );
  }

  Future<void> _shareCurrentTrack() async {
    try {
      await startTrackShare(context, _displayTrack);
    } catch (e) {
      if (mounted) {
        showAppError(context, 'Partage impossible. ${friendlyError(e)}');
      }
    }
  }

  void _showOptionsSheet() {
    showTrackOptionsSheet(
      context,
      ref,
      _displayTrack,
      onShowQueue: _showQueueScreen,
    );
  }
}
