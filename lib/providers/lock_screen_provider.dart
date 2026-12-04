import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/lock_screen_service.dart';

/// `true` tant que l'écran verrouillé Aura est affiché par-dessus le
/// verrouillage Android.
final lockModeProvider =
    StateNotifierProvider<LockModeNotifier, bool>((ref) => LockModeNotifier());

class LockModeNotifier extends StateNotifier<bool> {
  StreamSubscription<bool>? _sub;

  LockModeNotifier() : super(false) {
    LockScreenService.init();
    _sub = LockScreenService.lockActiveStream.listen((v) => state = v);
    // Démarrage à froid : l'événement a pu partir avant d'être écouté.
    LockScreenService.isLockActive().then((v) {
      if (mounted && v) state = true;
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}
