import 'package:flutter/services.dart';

/// État de la bulle flottante côté Android.
class GhostBubbleStatus {
  /// Autorisation « Afficher par-dessus les autres applications » accordée.
  final bool permission;

  /// La bulle est activée (elle peut avoir été retirée depuis la bulle
  /// elle-même, d'où la relecture de cet état à chaque retour dans l'app).
  final bool enabled;

  const GhostBubbleStatus({required this.permission, required this.enabled});
}

/// Pilote la bulle flottante (voir GhostBubbleService.kt) : le fantôme reste
/// affiché par-dessus les autres apps, avec précédent / pause / suivant.
class GhostBubbleService {
  static const MethodChannel _channel =
      MethodChannel('com.example.mood_player/bubble');

  static Future<GhostBubbleStatus> status() async {
    try {
      final r = await _channel.invokeMapMethod<String, dynamic>('status');
      return GhostBubbleStatus(
        permission: r?['permission'] == true,
        enabled: r?['enabled'] == true,
      );
    } catch (_) {
      return const GhostBubbleStatus(permission: false, enabled: false);
    }
  }

  /// Ouvre l'écran système où l'utilisateur accorde l'affichage par-dessus
  /// les autres applications.
  static Future<void> requestPermission() async {
    try {
      await _channel.invokeMethod<void>('requestPermission');
    } catch (_) {}
  }

  /// Affiche la bulle. Faux si l'autorisation manque ou si ça échoue.
  static Future<bool> start() async {
    try {
      return await _channel.invokeMethod<bool>('start') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (_) {}
  }

  /// Au lancement de l'app : relance la bulle si elle était activée.
  static Future<void> restore() async {
    try {
      await _channel.invokeMethod<void>('restore');
    } catch (_) {}
  }
}
