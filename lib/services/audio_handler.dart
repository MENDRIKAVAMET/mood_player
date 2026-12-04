import 'dart:io';
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';
import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart';
import '../models/equalizer_settings.dart';
import '../models/track.dart';
import 'equalizer_service.dart';
import 'loudness_service.dart';
import 'storage_service.dart';
import '../utils/app_error.dart';

/// Repeat mode enum (renamed to avoid clashing with Flutter's own RepeatMode)
enum PlayerRepeatMode {
  off,
  all,
  one,
}

/// Description des bandes de l'égaliseur de l'appareil.
class EqualizerBands {
  final double minDb;
  final double maxDb;
  final List<double> centerFrequenciesHz;

  const EqualizerBands({
    required this.minDb,
    required this.maxDb,
    required this.centerFrequenciesHz,
  });
}

class MoodAudioHandler extends BaseAudioHandler with QueueHandler, SeekHandler {
  // Effets audio Android (égaliseur système + renforcement du volume). Ils
  // ne s'attachent à la session audio qu'au premier morceau chargé.
  final AndroidEqualizer _equalizer = AndroidEqualizer();
  final AndroidLoudnessEnhancer _loudness = AndroidLoudnessEnhancer();
  late final AudioPlayer _player = AudioPlayer(
    audioPipeline: AudioPipeline(
      androidAudioEffects: Platform.isAndroid ? [_equalizer, _loudness] : [],
    ),
  );
  EqualizerSettings _eqSettings = const EqualizerSettings();
  int _eqApplyToken = 0;

  /// Gain (dB) de « Volume uniforme » pour le morceau en cours.
  double _normalizationGainDb = 0;

  // --- Fondu entre les morceaux ---------------------------------------
  // Fondu simple (pas de chevauchement) : le volume baisse sur les
  // dernières secondes d'un morceau et remonte au début du suivant. Le
  // facteur est calculé à partir de la POSITION de lecture, donc pause,
  // seek et saut manuel restent justes sans cas particulier.

  /// Volume « de fond » : atténuation du volume uniforme, ou valeur de
  /// [setVolume]. Le volume réel du lecteur est ce volume × [_fadeFactor].
  double _baseVolume = 1.0;
  double _fadeFactor = 1.0;

  /// Durée du fondu en ms (0 = désactivé).
  int _fadeMs = 0;

  /// Vrai juste le temps de lancer le morceau suivant après une fin de
  /// morceau naturelle (seul cas où il démarre en fondu).
  bool _fadeInPending = false;

  /// Le morceau en cours démarre en fondu et n'a pas fini de remonter.
  bool _fadeInActive = false;

  /// Un morceau est en cours de chargement : la position lue serait celle
  /// de l'ancien morceau, on ne calcule rien.
  bool _transitioning = false;
  Timer? _fadeTimer;
  final List<MediaItem> _queue = [];
  final List<MediaItem> _originalQueue = []; // Store original order for unshuffle
  final _repeatModeController = StreamController<PlayerRepeatMode>.broadcast();
  final _shuffleModeController = StreamController<bool>.broadcast();
  final _likeChangedController =
      StreamController<(int trackId, bool liked)>.broadcast();
  final StorageService _storageService = StorageService();
  PlayerRepeatMode _repeatMode = PlayerRepeatMode.off;
  bool _shuffleMode = false;
  Timer? _persistTimer;

  /// Stream of repeat mode changes
  Stream<PlayerRepeatMode> get repeatModeStream => _repeatModeController.stream;

  /// Stream of shuffle mode changes
  Stream<bool> get shuffleModeStream => _shuffleModeController.stream;

  /// Fires whenever the "like" notification button toggles a track, so the
  /// rest of the app (track list, player screen heart icon) can stay in
  /// sync without polling.
  Stream<(int trackId, bool liked)> get likeChangedStream =>
      _likeChangedController.stream;

  /// Stream of the current track duration
  Stream<Duration> get durationStream =>
      _player.durationStream.map((d) => d ?? Duration.zero);

  /// Position du lecteur, ~5 fois par seconde. Réservée à l'interface
  /// (barre de progression, paroles) : elle ne passe PAS par playbackState,
  /// qui est aussi envoyé à la notification média d'Android.
  Stream<Duration> get livePositionStream => _player.positionStream;

  Duration get currentPosition => _player.position;

  /// Current repeat mode
  PlayerRepeatMode get repeatMode => _repeatMode;

  /// Current shuffle mode
  bool get shuffleMode => _shuffleMode;

  MoodAudioHandler() {
    _init();
    // Réglages sauvegardés : appliqués dès que le premier morceau est chargé.
    EqualizerService().load().then(applyEqualizerSettings);
  }

  /// Bandes de l'égaliseur de l'appareil (fréquences + plage de gain), ou
  /// null si indisponible : hors Android, ou aucun morceau n'a encore été
  /// chargé (les effets ne sont attachés qu'à ce moment-là).
  Future<EqualizerBands?> equalizerBands() async {
    if (!Platform.isAndroid) return null;
    try {
      final p = await _equalizer.parameters.timeout(
        const Duration(milliseconds: 600),
      );
      return EqualizerBands(
        minDb: p.minDecibels,
        maxDb: p.maxDecibels,
        centerFrequenciesHz: [for (final b in p.bands) b.centerFrequency],
      );
    } catch (_) {
      return null;
    }
  }

  /// Règle le volume du morceau [item] pour « Volume uniforme » : une
  /// atténuation passe par le volume du lecteur, un renforcement (morceaux
  /// calmes) par le renforçateur de volume Android, ajouté à celui de
  /// l'égaliseur. Sans mesure connue pour ce morceau, rien n'est changé.
  Future<void> _applyNormalization(MediaItem item) async {
    var gainDb = 0.0;
    if (_eqSettings.normalizeVolume) {
      final key = LoudnessService.keyFor(
        item.extras?['filePath'] as String?,
        item.extras?['uri'] as String?,
      );
      final measured = await LoudnessService.measured(key);
      if (measured != null) gainDb = LoudnessService.gainFor(measured);
    }
    _normalizationGainDb = gainDb;
    _baseVolume = gainDb < 0 ? math.pow(10, gainDb / 20).toDouble() : 1.0;
    await _applyVolume();
    if (Platform.isAndroid) unawaited(_syncLoudnessEnhancer());
  }

  /// Envoie au lecteur le volume de fond multiplié par le facteur de fondu.
  Future<void> _applyVolume() async {
    try {
      await _player.setVolume((_baseVolume * _fadeFactor).clamp(0.0, 1.0));
    } catch (_) {}
  }

  /// Courbe du fondu (t de 0 à 1) : quadratique, plus proche de la
  /// perception du volume qu'une rampe linéaire.
  static double _fadeCurve(double t) {
    final c = t.clamp(0.0, 1.0);
    return c * c;
  }

  void _ensureFadeTimer() {
    _fadeTimer ??= Timer.periodic(
      const Duration(milliseconds: 80),
      (_) => _fadeTick(),
    );
  }

  void _stopFadeTimer() {
    _fadeTimer?.cancel();
    _fadeTimer = null;
  }

  void _fadeTick() {
    if (_fadeMs <= 0 || _transitioning || !_player.playing) return;

    final pos = _player.position.inMilliseconds;
    var factor = 1.0;

    if (_fadeInActive) {
      if (pos >= _fadeMs) {
        _fadeInActive = false;
      } else {
        factor = math.min(factor, _fadeCurve(pos / _fadeMs));
      }
    }

    // Baisse de fin de morceau, seulement si le morceau est assez long
    // pour que les deux fondus ne se chevauchent pas.
    final duration = _player.duration?.inMilliseconds;
    if (duration != null && duration > _fadeMs * 2) {
      final remaining = duration - pos;
      if (remaining < _fadeMs) {
        factor = math.min(factor, _fadeCurve(remaining / _fadeMs));
      }
    }

    // Évite un appel natif à chaque tick pour un écart inaudible, mais
    // applique toujours les valeurs extrêmes (0 et 1) exactement.
    if (factor != 0.0 && factor != 1.0 && (factor - _fadeFactor).abs() < 0.02) {
      return;
    }
    if (factor == _fadeFactor) return;
    _fadeFactor = factor;
    unawaited(_applyVolume());
  }

  /// Renforcement total (égaliseur + volume uniforme) du renforçateur de
  /// volume Android.
  Future<void> _syncLoudnessEnhancer() async {
    try {
      final eqBoost = _eqSettings.enabled ? _eqSettings.loudnessDb : 0.0;
      final normBoost =
          _eqSettings.normalizeVolume ? math.max(0.0, _normalizationGainDb) : 0.0;
      final total = eqBoost + normBoost;
      await _loudness.setEnabled(total > 0);
      await _loudness.setTargetGain(total);
    } catch (e) {
      // ignore: avoid_print
      print('_syncLoudnessEnhancer: $e');
    }
  }

  /// Applique [settings] à l'égaliseur. Si les effets ne sont pas encore
  /// prêts, l'application attend le premier morceau ; seul le dernier appel
  /// est pris en compte.
  Future<void> applyEqualizerSettings(EqualizerSettings settings) async {
    _eqSettings = settings;
    _fadeMs = settings.crossfadeSeconds * 1000;
    if (_fadeMs > 0) {
      _ensureFadeTimer();
    } else {
      // Désactivé en cours de route : volume normal tout de suite.
      _stopFadeTimer();
      _fadeInActive = false;
      _fadeFactor = 1.0;
    }
    // « Volume uniforme » activé/désactivé : s'applique tout de suite au
    // morceau en cours.
    final current = mediaItem.value;
    if (current != null) await _applyNormalization(current);
    if (!Platform.isAndroid) return;
    final token = ++_eqApplyToken;
    try {
      await _equalizer.setEnabled(settings.enabled);
      await _syncLoudnessEnhancer();
      final params = await _equalizer.parameters;
      if (token != _eqApplyToken) return;
      final gains = _eqSettings.gainsFor(params.bands.length);
      for (var i = 0; i < params.bands.length; i++) {
        await params.bands[i].setGain(
          gains[i].clamp(params.minDecibels, params.maxDecibels).toDouble(),
        );
        if (token != _eqApplyToken) return;
      }
    } catch (e) {
      // ignore: avoid_print
      print('applyEqualizerSettings: $e');
    }
  }

  /// Boutons "aimer" et "fermer" de la notification.
  ///
  /// IMPORTANT : ces icônes de boutons d'action doivent rester sous
  /// res/mipmap/ (PNG raster), PAS res/drawable/ (VectorDrawable).
  /// `Icon.createWithResource` rejette certains VectorDrawable au runtime
  /// sur pas mal de combinaisons Android/constructeur avec
  /// "Invalid notification (no valid small icon)" - c'est exactement pour
  /// ça que ic_notification (l'icône principale) est déjà en PNG raster.
  /// Un passage antérieur de ces 3 icônes de drawable/ vers mipmap/ avait
  /// réglé ce problème ; les repasser en drawable/ (même avec de bonnes
  /// intentions sur le rendu par constructeur) le réintroduit. Si un
  /// rendu spécifique à une surcouche pose un jour problème, la solution
  /// est un PNG mieux dimensionné, pas un retour au vecteur.
  static final _likeControl = MediaControl.custom(
    androidIcon: 'mipmap/ic_favorite_border',
    label: 'Aimer',
    name: 'toggleLike',
  );
  static final _likedControl = MediaControl.custom(
    androidIcon: 'mipmap/ic_favorite',
    label: 'Retirer des favoris',
    name: 'toggleLike',
  );
  static const _closeControl = MediaControl(
    androidIcon: 'mipmap/ic_close',
    label: 'Fermer',
    action: MediaAction.stop,
  );

  List<MediaControl> _buildControls(bool isPlaying, bool isLiked) {
    return [
      MediaControl.skipToPrevious,
      if (isPlaying) MediaControl.pause else MediaControl.play,
      MediaControl.skipToNext,
      // Aimer suit les boutons de lecture, fermer reste la toute
      // dernière icône de la rangée - la plus à droite que l'app puisse
      // contrôler (Android n'expose aucune API pour la coller au bord
      // physique de la notification au-delà de ça).
      isLiked ? _likedControl : _likeControl,
      _closeControl,
    ];
  }

  /// Re-pushes playbackState with fresh controls, e.g. after the like
  /// button changes the current track's liked state - the icon needs to
  /// flip immediately rather than waiting for the next player state event.
  void _pushControls() {
    final isPlaying = _player.playing;
    final isLiked = mediaItem.value?.extras?['isLiked'] == true;
    playbackState.add(playbackState.value.copyWith(
      controls: _buildControls(isPlaying, isLiked),
      androidCompactActionIndices: const [0, 1, 2],
    ));
  }

  @override
  Future<dynamic> customAction(String name, [Map<String, dynamic>? extras]) async {
    if (name == 'toggleLike') {
      await _toggleLikeCurrentTrack();
      return;
    }
    return super.customAction(name, extras);
  }

  /// Flips the current track's liked state from the notification button:
  /// persists it, updates the notification's own media item so the icon
  /// flips immediately, and broadcasts the change so any open screen
  /// (player, track list) can stay in sync without polling.
  Future<void> _toggleLikeCurrentTrack() async {
    final current = mediaItem.value;
    if (current == null) return;

    final trackId = int.tryParse(current.id);
    if (trackId == null) return;

    final wasLiked = current.extras?['isLiked'] == true;
    final newLiked = !wasLiked;

    try {
      await _storageService.setTrackLiked(trackId, newLiked);
    } catch (e) {
      // ignore: avoid_print
      print('MoodAudioHandler: failed to persist like for $trackId: $e');
      return;
    }

    final updatedExtras = {...?current.extras, 'isLiked': newLiked};
    final updatedItem = current.copyWith(extras: updatedExtras);
    mediaItem.add(updatedItem);

    final queueIndex = _queue.indexWhere((item) => item.id == current.id);
    if (queueIndex >= 0) {
      _queue[queueIndex] = updatedItem;
      queue.add(List.unmodifiable(_queue));
    }

    _pushControls();
    _likeChangedController.add((trackId, newLiked));
  }

  /// Vrai si [trackId] est le morceau en cours ET que le lecteur a bien un
  /// fichier chargé. Un morceau dont le chargement a échoué (ou un état
  /// remis à zéro après erreur) reste le `mediaItem` courant alors que le
  /// lecteur est à l'arrêt, durée 0 : se contenter de `play()` dessus ne
  /// fait alors rien. Dans ce cas il faut le recharger.
  bool isLoadedTrack(int trackId) =>
      mediaItem.value?.id == trackId.toString() &&
      playbackState.value.processingState != AudioProcessingState.idle;

  /// Reflète dans la notification un « j'aime » fait DANS l'app (lecteur,
  /// mini-lecteur, menu du morceau) : sans ça, le cœur de la notification
  /// resterait sur l'ancien état jusqu'au prochain changement de morceau.
  /// Ne diffuse rien sur [likeChangedStream] (c'est l'app qui est à l'origine
  /// du changement), donc pas de boucle.
  void syncLikedFromApp(int trackId, bool liked) {
    final id = trackId.toString();

    MediaItem withLiked(MediaItem item) =>
        item.copyWith(extras: {...?item.extras, 'isLiked': liked});

    final queueIndex = _queue.indexWhere((item) => item.id == id);
    if (queueIndex >= 0) {
      _queue[queueIndex] = withLiked(_queue[queueIndex]);
      queue.add(List.unmodifiable(_queue));
    }
    final originalIndex = _originalQueue.indexWhere((item) => item.id == id);
    if (originalIndex >= 0) {
      _originalQueue[originalIndex] = withLiked(_originalQueue[originalIndex]);
    }

    final current = mediaItem.value;
    if (current != null && current.id == id) {
      mediaItem.add(withLiked(current));
      _pushControls();
    }
  }

  Duration? _lastPublishedPosition;

  void _init() {
    // Listen to player state changes
    _player.playerStateStream.listen((playerState) {
      final isPlaying = playerState.playing;
      final processingState = _mapProcessingState(playerState.processingState);
      final isLiked = mediaItem.value?.extras?['isLiked'] == true;

      playbackState.add(playbackState.value.copyWith(
        controls: _buildControls(isPlaying, isLiked),
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        // Previous / play-pause / next stay in the compact (collapsed)
        // notification view; "aimer" et "fermer" n'apparaissent que dans
        // la vue étendue.
        androidCompactActionIndices: const [0, 1, 2],
        processingState: processingState,
        playing: isPlaying,
        updatePosition: _player.position,
        bufferedPosition: _player.bufferedPosition,
        speed: _player.speed,
      ));
    }, onError: _handlePlaybackError);

    // Listen to position changes. playbackState nourrit la notification
    // média d'Android et plusieurs providers : on n'y publie la position
    // qu'une fois par seconde (les consommateurs — file intelligente à 50 %,
    // compteur d'écoutes — n'ont pas besoin de plus). Un retour en arrière
    // ou un saut (seek, changement de morceau) est publié tout de suite.
    // L'interface, elle, lit livePositionStream.
    _player.positionStream.listen((position) {
      final last = _lastPublishedPosition;
      if (last != null &&
          position >= last &&
          position - last < const Duration(seconds: 1)) {
        return;
      }
      _lastPublishedPosition = position;
      playbackState.add(playbackState.value.copyWith(
        updatePosition: position,
      ));
    }, onError: _handlePlaybackError);

    // Listen to sequence state for auto-advance
    _player.processingStateStream.listen((processingState) {
      if (processingState == ProcessingState.completed) {
        _handleTrackComplete();
      }
    }, onError: _handlePlaybackError);

    // Sur MIUI/EMUI (et d'autres surcouches agressives sur la gestion de
    // batterie), le processus peut être tué complètement même après un
    // simple `pause()` (voir onTaskRemoved) - ce qui efface tout l'état en
    // mémoire. Un instantané régulier sur disque permet de retrouver le
    // même morceau à la même position au prochain lancement.
    _persistTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (_player.playing) persistPlaybackState();
    });

    // just_audio/ExoPlayer surfaces genuine playback failures (corrupt file,
    // revoked content:// permission, unsupported codec, network hiccup for
    // streamed sources, etc.) here rather than as a synchronous throw. Left
    // unhandled this is an uncaught stream error that kills the isolate -
    // exactly the crash-on-play bug. Treat it as non-fatal: log it, reset
    // to an idle/stopped state, and let the user try another track.
    _player.playbackEventStream.listen((_) {}, onError: _handlePlaybackError);
  }

  /// Handle a playback error surfaced asynchronously by just_audio. Never
  /// lets a bad track take down the whole app - just stops cleanly so the
  /// user can pick something else.
  void _handlePlaybackError(Object error, StackTrace stackTrace) {
    // ignore: avoid_print
    print('MoodAudioHandler: playback stream error: $error\n$stackTrace');
    playbackState.add(playbackState.value.copyWith(
      processingState: AudioProcessingState.idle,
      playing: false,
    ));
  }

  /// Handle track completion based on repeat mode
  void _handleTrackComplete() {
    switch (_repeatMode) {
      case PlayerRepeatMode.one:
        // Restart the same track
        _player.seek(Duration.zero);
        _player.play();
        break;
      case PlayerRepeatMode.all:
      case PlayerRepeatMode.off:
        // Use skipToNext which already handles wrap-around logic.
        // Le morceau suivant démarre en fondu : le drapeau est lu par
        // _playMediaItem dans la partie synchrone de son corps (avant son
        // premier await), donc dès le retour de l'appel ci-dessous. On le
        // remet à faux juste après, pour que le cas « fin de file, rien à
        // lancer » ne laisse pas un drapeau périmé (skipToNext, lui, ne
        // rend la main qu'à la fin du morceau suivant).
        _fadeInPending = _fadeMs > 0;
        unawaited(skipToNext());
        _fadeInPending = false;
        break;
    }
  }

  AudioProcessingState _mapProcessingState(ProcessingState state) {
    switch (state) {
      case ProcessingState.idle:
        return AudioProcessingState.idle;
      case ProcessingState.loading:
        return AudioProcessingState.loading;
      case ProcessingState.buffering:
        return AudioProcessingState.buffering;
      case ProcessingState.ready:
        return AudioProcessingState.ready;
      case ProcessingState.completed:
        return AudioProcessingState.completed;
    }
  }

  @override
  Future<void> play() async {
    try {
      await _player.play();
    } catch (e, st) {
      _handlePlaybackError(e, st);
    }
  }

  @override
  Future<void> pause() async {
    await _player.pause();
    // Capture la position exacte à l'instant de la mise en pause - c'est
    // le moment le plus probable d'une mise en arrière-plan juste avant
    // qu'EMUI/MIUI ne tue le processus.
    unawaited(persistPlaybackState());
  }

  /// Sauvegarde sur disque le morceau en cours, sa position et la file,
  /// pour pouvoir reprendre pile où on en était si le processus est tué
  /// par le système pendant que l'app est en arrière-plan.
  Future<void> persistPlaybackState() async {
    final current = mediaItem.value;
    if (current == null) return;
    final index = queue.value.indexWhere((e) => e.id == current.id);
    if (index < 0) return;

    final trackIds = <int>[];
    for (final item in queue.value) {
      final id = int.tryParse(item.id);
      if (id == null) return; // File incohérente : on n'écrit rien de faux.
      trackIds.add(id);
    }

    await _storageService.saveLastPlaybackState(
      trackIds: trackIds,
      index: index,
      positionMs: _player.position.inMilliseconds,
      shuffle: _shuffleMode,
      repeatMode: _repeatMode.name,
    );
  }

  /// Recharge la file et la position sauvegardées, sans démarrer la
  /// lecture (l'utilisateur retrouve le morceau prêt, juste en pause).
  /// [tracks] doit déjà être dans le même ordre que la file sauvegardée.
  Future<void> restoreSession({
    required List<Track> tracks,
    required int index,
    required Duration position,
    bool shuffle = false,
    PlayerRepeatMode repeatMode = PlayerRepeatMode.off,
  }) async {
    if (tracks.isEmpty || index < 0 || index >= tracks.length) return;

    _queue
      ..clear()
      ..addAll(tracks.map(_trackToMediaItem));
    _originalQueue
      ..clear()
      ..addAll(_queue);
    queue.add(List.unmodifiable(_queue));

    _shuffleMode = shuffle;
    _shuffleModeController.add(shuffle);
    _repeatMode = repeatMode;
    _repeatModeController.add(repeatMode);

    final item = _queue[index];
    mediaItem.add(item);

    final uri = item.extras?['uri'] as String?;
    final filePath = item.extras?['filePath'] as String?;
    if (uri == null && filePath == null) return;

    try {
      Duration? duration;
      if (uri != null) {
        duration = await _player.setAudioSource(AudioSource.uri(Uri.parse(uri)));
      } else {
        duration = await _player.setFilePath(filePath!);
      }
      await _applyNormalization(item);
      if (duration != null) mediaItem.add(item.copyWith(duration: duration));

      await _player.seek(position);
      playbackState.add(playbackState.value.copyWith(
        controls: _buildControls(false, item.extras?['isLiked'] == true),
        processingState: AudioProcessingState.ready,
        playing: false,
        updatePosition: position,
      ));
    } catch (e, st) {
      // Pas grave : l'utilisateur repart juste sans reprise, comme avant.
      // ignore: avoid_print
      print('MoodAudioHandler: failed to restore session: $e\n$st');
    }
  }

  @override
  Future<void> stop() async {
    await _player.stop();
    await super.stop();
  }

  @override
  Future<void> seek(Duration position) async {
    await _player.seek(position);
  }

  /// Set repeat mode (renamed: BaseAudioHandler already has a setRepeatMode)
  void setPlayerRepeatMode(PlayerRepeatMode mode) {
    _repeatMode = mode;
    _repeatModeController.add(mode);
  }

  /// Cycle through repeat modes: off -> all -> one -> off
  void cycleRepeatMode() {
    switch (_repeatMode) {
      case PlayerRepeatMode.off:
        setPlayerRepeatMode(PlayerRepeatMode.all);
        break;
      case PlayerRepeatMode.all:
        setPlayerRepeatMode(PlayerRepeatMode.one);
        break;
      case PlayerRepeatMode.one:
        setPlayerRepeatMode(PlayerRepeatMode.off);
        break;
    }
  }

  /// Toggle shuffle mode
  void toggleShuffle() {
    _shuffleMode = !_shuffleMode;
    _shuffleModeController.add(_shuffleMode);
    
    if (_shuffleMode) {
      _shuffleQueue();
    } else {
      _unshuffleQueue();
    }
  }

  /// Shuffle the queue while keeping current track as first
  void _shuffleQueue() {
    if (_queue.isEmpty) return;
    
    // Find current track
    final currentItem = mediaItem.value;
    final currentIndex = _queue.indexWhere(
      (item) => item.id == currentItem?.id,
    );
    
    // Remove current track from queue, shuffle the rest
    final currentTrack = currentIndex >= 0 ? _queue.removeAt(currentIndex) : null;
    _queue.shuffle();
    
    // Put current track at the beginning
    if (currentTrack != null) {
      _queue.insert(0, currentTrack);
    }
    
    queue.add(List.unmodifiable(_queue));
  }

  /// Restore original queue order
  void _unshuffleQueue() {
    if (_originalQueue.isEmpty) return;
    
    // Find current track to keep it playing
    final currentItem = mediaItem.value;
    
    // Restore original order
    _queue.clear();
    _queue.addAll(_originalQueue);
    _originalQueue.clear();
    
    // If we have a current track, ensure the reference is updated
    if (currentItem != null) {
      final newIndex = _queue.indexWhere(
        (item) => item.id == currentItem.id,
      );
      if (newIndex >= 0) {
        // Just update the reference without replaying
        mediaItem.add(_queue[newIndex]);
      }
    }
    
    queue.add(List.unmodifiable(_queue));
  }

  @override
  Future<void> skipToNext() async {
    final currentIndex = queue.value.indexWhere(
      (item) => item.id == mediaItem.value?.id,
    );
    
    int nextIndex = currentIndex + 1;
    
    if (nextIndex >= queue.value.length) {
      if (_repeatMode == PlayerRepeatMode.all && queue.value.isNotEmpty) {
        nextIndex = 0; // Wrap to beginning
      } else {
        return; // End of queue
      }
    }
    
    final nextItem = queue.value[nextIndex];
    await _playMediaItem(nextItem);
  }

  @override
  Future<void> skipToPrevious() async {
    final currentIndex = queue.value.indexWhere(
      (item) => item.id == mediaItem.value?.id,
    );
    
    int prevIndex = currentIndex - 1;
    
    if (prevIndex < 0) {
      if (_repeatMode == PlayerRepeatMode.all && queue.value.isNotEmpty) {
        prevIndex = queue.value.length - 1; // Wrap to end
      } else {
        return; // Beginning of queue
      }
    }
    
    final previousItem = queue.value[prevIndex];
    await _playMediaItem(previousItem);
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    if (index >= 0 && index < queue.value.length) {
      final item = queue.value[index];
      await _playMediaItem(item);
    }
  }

  @override
  Future<void> setSpeed(double speed) async {
    await _player.setSpeed(speed);
  }

  Future<void> setVolume(double volume) async {
    _baseVolume = volume;
    await _applyVolume();
  }

  /// Add a track to the queue and play it
  Future<void> addAndPlayTrack(Track track) async {
    final mediaItem = _trackToMediaItem(track);
    
    // Add to queue if not already present
    if (!_queue.contains(mediaItem)) {
      _queue.add(mediaItem);
      queue.add(List.unmodifiable(_queue));
    }
    
    // Play the track
    await _playMediaItem(mediaItem);
  }

  /// Replace the queue and play a track from a list at a given index
  Future<void> playTrackFromList(List<Track> tracks, int index) async {
    if (tracks.isEmpty || index < 0 || index >= tracks.length) return;
    
    // Replace the queue with the new list
    _queue.clear();
    _queue.addAll(tracks.map(_trackToMediaItem));
    
    // Always store the original order for unshuffle
    _originalQueue.clear();
    _originalQueue.addAll(_queue);
    
    queue.add(List.unmodifiable(_queue));
    
    // Play the track at the given index
    final mediaItem = _queue[index];
    await _playMediaItem(mediaItem);
  }

  /// Add multiple tracks to the queue
  Future<void> addTracksToQueue(List<Track> tracks) async {
    final mediaItems = tracks.map(_trackToMediaItem).toList();
    
    for (final item in mediaItems) {
      if (!_queue.contains(item)) {
        _queue.add(item);
      }
    }
    
    queue.add(List.unmodifiable(_queue));
  }

  /// Insère [track] juste après le morceau en cours de lecture, pour une
  /// lecture immédiate au morceau suivant sans perturber le reste de la
  /// file. Si rien ne joue, revient à un simple ajout en fin de file.
  Future<void> playNext(Track track) async {
    final item = _trackToMediaItem(track);

    // Un même morceau ne doit pas apparaître deux fois dans la file :
    // s'il y est déjà, on le déplace plutôt que de le dupliquer.
    _queue.removeWhere((existing) => existing.id == item.id);

    final currentItem = mediaItem.value;
    final currentIndex =
        currentItem != null ? _queue.indexWhere((e) => e.id == currentItem.id) : -1;

    if (currentIndex >= 0) {
      _queue.insert(currentIndex + 1, item);
    } else {
      _queue.add(item);
    }

    queue.add(List.unmodifiable(_queue));
  }

  /// Retire de la file les morceaux d'[ids] situés APRÈS le morceau en
  /// cours (ceux déjà passés et le morceau en cours ne bougent pas, pour
  /// que « précédent » continue de marcher). Utilisé par la lecture
  /// intelligente pour ne jamais rejouer un morceau déjà écouté.
  Future<void> removeUpcomingByIds(Set<String> ids) async {
    if (ids.isEmpty) return;
    final currentId = mediaItem.value?.id;
    if (currentId == null) return;
    final currentIndex = _queue.indexWhere((e) => e.id == currentId);
    if (currentIndex < 0) return;

    final kept = <MediaItem>[
      for (var i = 0; i < _queue.length; i++)
        if (i <= currentIndex || !ids.contains(_queue[i].id)) _queue[i],
    ];
    if (kept.length == _queue.length) return;

    _queue
      ..clear()
      ..addAll(kept);
    queue.add(List.unmodifiable(_queue));
  }

  /// Clear the queue
  Future<void> clearQueue() async {
    await _player.stop();
    _queue.clear();
    queue.add([]);
    mediaItem.add(null);
  }

  /// Remove a track from the queue by index
  Future<void> removeFromQueue(int index) async {
    if (index < 0 || index >= _queue.length) return;

    final item = _queue[index];
    final currentItem = mediaItem.value;
    final wasPlaying = currentItem?.id == item.id;

    // Remove the item
    _queue.removeAt(index);

    // Update the queue stream
    queue.add(List.unmodifiable(_queue));

    // If the removed item was playing, play the next one or stop
    if (wasPlaying) {
      if (_queue.isEmpty) {
        // Queue is empty, stop playback
        await _player.stop();
        mediaItem.add(null);
      } else {
        // Play the next item at the same index (or first if at end)
        final nextIndex = index < _queue.length ? index : 0;
        await _playMediaItem(_queue[nextIndex]);
      }
    }
  }

  /// Reorder the queue
  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    if (oldIndex < 0 || oldIndex >= _queue.length) return;
    if (newIndex < 0 || newIndex >= _queue.length) return;
    if (oldIndex == newIndex) return;

    // Find the current playing track to update reference if needed
    final currentItem = mediaItem.value;
    final wasPlayingId = currentItem?.id;

    // Remove the item from old position
    final item = _queue.removeAt(oldIndex);

    // Insert at new position
    _queue.insert(newIndex, item);

    // Update the queue stream
    queue.add(List.unmodifiable(_queue));

    // If the moved item is the currently playing track, update the reference
    if (wasPlayingId == item.id) {
      mediaItem.add(item);
    }
  }

  /// Play a specific media item
  Future<void> _playMediaItem(MediaItem item) async {
    mediaItem.add(item);

    final uri = item.extras?['uri'] as String?;
    final filePath = item.extras?['filePath'] as String?;

    if (uri == null && filePath == null) {
      // Rien de jouable : on signale l'erreur au lieu de faire silence.
      playbackState.add(playbackState.value.copyWith(
        processingState: AudioProcessingState.error,
        playing: false,
        errorMessage: 'Fichier introuvable (ni URI ni chemin local).',
      ));
      return;
    }

    // Fondu : un morceau lancé par l'enchaînement naturel démarre à volume 0
    // et remonte ; tout autre départ (choix manuel, saut) repart à volume
    // normal, même si le morceau précédent était en plein fondu.
    final fadeIn = _fadeInPending && _fadeMs > 0;
    _fadeInPending = false;
    _fadeInActive = fadeIn;
    _fadeFactor = fadeIn ? 0.0 : 1.0;
    _transitioning = true;

    Duration? duration;
    Object? lastError;

    // On essaie d'abord l'URI MediaStore (requis Android 10+ pour l'accès
    // scoped storage). Si ça échoue (permission révoquée, fichier déplacé),
    // on retente avec le chemin brut — utile pour les fichiers importés
    // manuellement qui n'ont pas d'URI MediaStore.
    if (uri != null) {
      try {
        duration = await _player.setAudioSource(AudioSource.uri(Uri.parse(uri)));
      } catch (e) {
        lastError = e;
        // ignore: avoid_print
        print('MoodAudioHandler: URI failed for "${item.title}", trying filePath: $e');
      }
    }

    if (duration == null && filePath != null) {
      try {
        duration = await _player.setFilePath(filePath);
      } catch (e) {
        lastError = e;
        // ignore: avoid_print
        print('MoodAudioHandler: filePath also failed for "${item.title}": $e');
      }
    }

    if (duration == null) {
      // Les deux ont échoué : on propage l'erreur à l'UI.
      _transitioning = false;
      final msg = 'Lecture impossible : ${friendlyError(lastError)}';
      playbackState.add(playbackState.value.copyWith(
        processingState: AudioProcessingState.error,
        playing: false,
        errorMessage: msg,
      ));
      return;
    }

    await _applyNormalization(item);

    // Reflect the real duration on the media item as soon as it's known,
    // so the UI (queue, notification) has it immediately rather than
    // waiting on the duration stream alone.
    mediaItem.add(item.copyWith(duration: duration));

    // Avant play() : sa Future ne se termine qu'à la fin du morceau.
    _transitioning = false;
    if (fadeIn) {
      // Filet de sécurité : si les ticks étaient suspendus (économie
      // d'énergie), le morceau ne doit pas rester muet.
      Timer(Duration(milliseconds: _fadeMs + 1000), () {
        if (_fadeInActive && mediaItem.value?.id == item.id) {
          _fadeInActive = false;
          _fadeTick();
        }
      });
    }
    await _player.play();
  }

  /// Convertit une pochette (chemin local ou URL) en URI exploitable par
  /// la notification média.
  Uri? _artUriFor(String? cover) {
    if (cover == null || cover.isEmpty) return null;
    if (cover.startsWith('http://') || cover.startsWith('https://')) {
      return Uri.tryParse(cover);
    }
    final file = File(cover);
    return file.existsSync() ? Uri.file(cover) : null;
  }

  MediaItem _trackToMediaItem(Track track) {
    return MediaItem(
      id: track.id.toString(),
      title: track.title,
      artist: track.artist,
      album: track.album ?? '',
      duration: track.duration != null
          ? Duration(milliseconds: track.duration!)
          : null,
      // C'est ce champ, et lui seul, qui met la pochette sur l'écran
      // verrouillé et dans la notification de lecture. Android exige une
      // URI : le chemin local extrait des tags devient donc file://…,
      // une URL http passe telle quelle.
      artUri: _artUriFor(track.coverUrl),
      extras: {
        'filePath': track.filePath,
        'uri': track.uri,
        // Transporté ici aussi : le mini-lecteur reconstruit un Track à
        // partir du MediaItem, et artUri seul ne suffit pas à le lui
        // redonner.
        'coverUrl': track.coverUrl,
        'mood': track.mood?.displayName,
        'moodConfidence': track.moodConfidence,
        // Used by the notification's "like" button to persist/reflect the
        // right track's favorite state.
        'trackId': track.id,
        'isLiked': track.isLiked,
      },
    );
  }

  @override
  Future<void> onTaskRemoved() async {
    // Fermer l'app depuis les tâches récentes (swipe) ne doit pas couper
    // la lecture net : au retour dans l'app, l'utilisateur doit retrouver
    // le même morceau, juste en pause - pas un lecteur vide. `stop()`
    // décharge complètement la source audio ; `pause()` garde le morceau
    // (et sa position) chargés, ce qui est ce qu'on veut ici.
    await pause();
    await super.onTaskRemoved();
  }

  Future<void> close() async {
    _persistTimer?.cancel();
    _stopFadeTimer();
    await _repeatModeController.close();
    await _shuffleModeController.close();
    await _likeChangedController.close();
    await _player.dispose();
  }
}

/// Initialize audio service
Future<MoodAudioHandler> initAudioService() async {
  return await AudioService.init<MoodAudioHandler>(
    builder: () => MoodAudioHandler(),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'com.example.mood_player.audio',
      androidNotificationChannelName: 'Aura',
      androidNotificationOngoing: true,
      androidStopForegroundOnPause: true,
      // A white-silhouette icon dedicated to the notification (Android
      // masks/tints small icons in the status bar - a full-color icon
      // like the launcher one renders as an ugly solid blob there).
      // Protected from ever being resource-shrunk away by
      // android/app/src/main/res/raw/keep.xml, since it's the underlying
      // resource resolving to a null/0 id that caused
      // "Invalid notification (no valid small icon)" here before.
      androidNotificationIcon: 'mipmap/ic_notification',
      notificationColor: Color(0xFF1ABF8A),
      // Les pochettes extraites font 512 px ; les redescendre à 256 évite
      // qu'Android recharge et redimensionne une grosse bitmap à chaque
      // mise à jour de la notification.
      artDownscaleWidth: 256,
      artDownscaleHeight: 256,
      fastForwardInterval: Duration(seconds: 10),
      rewindInterval: Duration(seconds: 10),
    ),
  );
}