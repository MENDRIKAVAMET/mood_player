import 'dart:async';

import 'package:flutter/services.dart';

/// État de l'écran verrouillé côté Android.
class LockScreenStatus {
  /// L'utilisateur a activé la fonction dans Profil.
  final bool enabled;

  /// Autorisation « Afficher par-dessus les autres applications » (sert à
  /// relancer Aura quand l'écran s'allume).
  final bool overlay;

  /// « Accès aux notifications » accordé : les notifications des autres apps
  /// peuvent alors apparaître sur l'écran verrouillé.
  final bool notifAccess;

  const LockScreenStatus({
    required this.enabled,
    required this.overlay,
    required this.notifAccess,
  });

  bool get ready => enabled && overlay;
}

/// Une notification affichée sur l'écran verrouillé.
class LockNotification {
  final String key;
  final String app;
  final String title;
  final String text;

  /// Texte complet (affichage élargi) ; identique à [text] si l'app n'en fournit pas.
  final String long;
  final DateTime time;

  const LockNotification({
    required this.key,
    required this.app,
    required this.title,
    required this.text,
    required this.long,
    required this.time,
  });

  factory LockNotification.fromMap(Map<dynamic, dynamic> m) {
    return LockNotification(
      key: (m['key'] ?? '') as String,
      app: (m['app'] ?? '') as String,
      title: (m['title'] ?? '') as String,
      text: (m['text'] ?? '') as String,
      long: (m['long'] ?? m['text'] ?? '') as String,
      time: DateTime.fromMillisecondsSinceEpoch(
        (m['time'] as num?)?.toInt() ?? 0,
      ),
    );
  }
}

/// Pilote l'écran verrouillé (voir LockScreenController.kt et MainActivity.kt).
class LockScreenService {
  static const MethodChannel _channel =
      MethodChannel('com.example.mood_player/lockscreen');

  static final StreamController<bool> _events =
      StreamController<bool>.broadcast();
  static bool _handlerSet = false;

  /// `true` quand l'écran verrouillé Aura s'affiche, `false` quand il se ferme.
  static Stream<bool> get lockActiveStream => _events.stream;

  /// À appeler une fois : écoute les événements envoyés par Android.
  static void init() {
    if (_handlerSet) return;
    _handlerSet = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'lockStarted':
          _events.add(true);
        case 'lockEnded':
          _events.add(false);
      }
      return null;
    });
  }

  static Future<LockScreenStatus> status() async {
    try {
      final r = await _channel.invokeMapMethod<String, dynamic>('status');
      return LockScreenStatus(
        enabled: r?['enabled'] == true,
        overlay: r?['overlay'] == true,
        notifAccess: r?['notifAccess'] == true,
      );
    } catch (_) {
      return const LockScreenStatus(
          enabled: false, overlay: false, notifAccess: false);
    }
  }

  static Future<void> setEnabled(bool value) async {
    try {
      await _channel.invokeMethod<void>('setEnabled', value);
    } catch (_) {}
  }

  /// Dit à Android si une musique joue (sert à décider d'afficher l'écran
  /// verrouillé quand l'écran s'allume).
  static Future<void> setPlaying(bool value) async {
    try {
      await _channel.invokeMethod<void>('setPlaying', value);
    } catch (_) {}
  }

  /// Vrai si l'écran verrouillé est déjà affiché (démarrage à froid : le
  /// signal « lockStarted » a pu partir avant que Dart n'écoute).
  static Future<bool> isLockActive() async {
    try {
      return await _channel.invokeMethod<bool>('isLockActive') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> requestOverlay() async {
    try {
      await _channel.invokeMethod<void>('requestOverlay');
    } catch (_) {}
  }

  static Future<void> requestNotificationAccess() async {
    try {
      await _channel.invokeMethod<void>('requestNotificationAccess');
    } catch (_) {}
  }

  static Future<List<LockNotification>> notifications() async {
    try {
      final r = await _channel.invokeListMethod<Map<dynamic, dynamic>>(
        'notifications',
      );
      return (r ?? const <Map<dynamic, dynamic>>[])
          .map(LockNotification.fromMap)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Retire la notification du système (glissement sur l'écran Aura).
  static Future<void> dismissNotification(String key) async {
    try {
      await _channel.invokeMethod<void>('dismissNotification', key);
    } catch (_) {}
  }

  /// Taille de la carte de paroles : 0 petit, 1 moyen, 2 grand.
  static Future<int> lyricsSize() async {
    try {
      return (await _channel.invokeMethod<int>('getLyricsSize') ?? 1)
          .clamp(0, 2);
    } catch (_) {
      return 1;
    }
  }

  static Future<void> setLyricsSize(int value) async {
    try {
      await _channel.invokeMethod<void>('setLyricsSize', value);
    } catch (_) {}
  }

  /// Android affiche lui-même son code / schéma / empreinte. Aura ne voit
  /// jamais le code et ne peut pas déverrouiller sans lui.
  static Future<void> dismissKeyguard() async {
    try {
      await _channel.invokeMethod<void>('dismissKeyguard');
    } catch (_) {}
  }
}
