import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/track.dart';
import '../providers/providers.dart';
import 'audio_handler.dart';
import 'storage_service.dart';

/// Recharge le morceau, la position et la file sauvegardés (voir
/// `persistPlaybackState` dans [MoodAudioHandler]) - sans démarrer la
/// lecture : l'utilisateur la relance lui-même.
///
/// Appelée par l'écran de démarrage (StartupGate) AVANT d'afficher l'app,
/// pour que le mini-lecteur soit déjà complet à l'ouverture. Sans effet si
/// un morceau est déjà chargé dans le lecteur, donc sans danger si elle est
/// rappelée ensuite.
///
/// [tracks] : la bibliothèque déjà chargée.
Future<void> restoreLastSession(WidgetRef ref, List<Track> tracks) async {
  if (tracks.isEmpty) return;

  final saved = await StorageService().loadLastPlaybackState();
  if (saved == null) return;

  try {
    final rawIds = saved['trackIds'] as List<dynamic>?;
    final index = saved['index'] as int?;
    final positionMs = saved['positionMs'] as int?;
    if (rawIds == null || index == null || positionMs == null) return;
    if (index < 0 || index >= rawIds.length) return;

    final byId = {for (final t in tracks) t.id: t};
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

/// Décode d'avance la pochette du morceau affiché dans le mini-lecteur,
/// pour qu'elle apparaisse d'un coup (et non après un instant de bloc
/// vide) quand l'app s'affiche.
///
/// Même largeur de décodage que `TrackArtwork` pour une vignette de 48 px
/// (`size * 3`, soit 144), sinon l'image ne serait pas retrouvée dans le
/// cache.
Future<void> precacheMiniPlayerArtwork(
  BuildContext context,
  WidgetRef ref,
) async {
  try {
    final handler = await ref.read(audioHandlerProvider.future);
    final cover = handler.mediaItem.value?.extras?['coverUrl'] as String?;
    if (cover == null || cover.isEmpty) return;
    if (cover.startsWith('http://') || cover.startsWith('https://')) return;
    if (!context.mounted) return;
    await precacheImage(
      ResizeImage(FileImage(File(cover)), width: 144),
      context,
    );
  } catch (_) {
    // Purement cosmétique : on n'empêche jamais le démarrage pour ça.
  }
}
