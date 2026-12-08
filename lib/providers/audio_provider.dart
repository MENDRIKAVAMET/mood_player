import 'package:audio_service/audio_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/audio_handler.dart';

// Audio handler provider
final audioHandlerProvider = FutureProvider<MoodAudioHandler>((ref) async {
  try {
    return await initAudioService();
  } catch (e, st) {
    // ignore: avoid_print
    print('audioHandlerProvider: failed to initialize audio service: $e\n$st');
    rethrow;
  }
});

// Current track provider
final currentTrackProvider = StreamProvider.autoDispose<MediaItem?>((ref) async* {
  final audioHandler = await ref.watch(audioHandlerProvider.future);
  yield* audioHandler.mediaItem;
});

// Id (String) du morceau actuellement chargé dans le lecteur, ou null.
// Les listes comparent cet id à `track.id.toString()` pour mettre en
// évidence la ligne « en lecture ». `select` => ne notifie que si l'id change.
final currentTrackIdProvider = Provider.autoDispose<String?>((ref) {
  return ref.watch(currentTrackProvider.select((v) => v.valueOrNull?.id));
});

// Playback state provider
final playbackStateProvider = StreamProvider.autoDispose<PlaybackState>((ref) async* {
  final audioHandler = await ref.watch(audioHandlerProvider.future);
  yield* audioHandler.playbackState;
});

// Queue provider
final queueProvider = StreamProvider.autoDispose<List<MediaItem>>((ref) async* {
  final audioHandler = await ref.watch(audioHandlerProvider.future);
  yield audioHandler.fullQueue;
  yield* audioHandler.fullQueueStream;
});

// Is playing provider
final isPlayingProvider = Provider.autoDispose<bool>((ref) {
  final playbackState = ref.watch(playbackStateProvider);
  return playbackState.when(
    data: (state) => state.playing,
    loading: () => false,
    error: (_, _) => false,
  );
});

// Position « en direct » (~5 fois par seconde), lue directement sur le
// lecteur : elle ne dépend plus de playbackState, que le handler ne met à
// jour qu'une fois par seconde pour ménager la notification média.
final _livePositionProvider = StreamProvider.autoDispose<Duration>((ref) async* {
  final audioHandler = await ref.watch(audioHandlerProvider.future);
  yield audioHandler.currentPosition;
  yield* audioHandler.livePositionStream;
});

// Current position provider (même API qu'avant : un simple Duration).
// Pour une barre fine, `ref.watch(currentPositionProvider.select((d) => d.inSeconds))`
// évite de reconstruire le widget 5 fois par seconde.
final currentPositionProvider = Provider.autoDispose<Duration>((ref) {
  return ref.watch(_livePositionProvider).valueOrNull ?? Duration.zero;
});

// Duration provider
final durationProvider = StreamProvider.autoDispose<Duration>((ref) async* {
  final audioHandler = await ref.watch(audioHandlerProvider.future);
  yield* audioHandler.durationStream;
});

// Repeat mode provider
final repeatModeProvider = StreamProvider.autoDispose<PlayerRepeatMode>((ref) async* {
  final audioHandler = await ref.watch(audioHandlerProvider.future);
  yield* audioHandler.repeatModeStream;
});

// Shuffle mode provider
final shuffleModeProvider = StreamProvider.autoDispose<bool>((ref) async* {
  final audioHandler = await ref.watch(audioHandlerProvider.future);
  yield* audioHandler.shuffleModeStream;
});

// Playback error message provider (exposed from MoodAudioHandler.playbackState.errorMessage)
final playbackErrorProvider = Provider.autoDispose<String?>((ref) {
  final playbackState = ref.watch(playbackStateProvider);
  return playbackState.when(
    data: (state) => state.errorMessage,
    loading: () => null,
    error: (_, _) => null,
  );
});