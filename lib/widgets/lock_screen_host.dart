import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/lockscreen/lock_screen.dart';
import '../providers/lock_screen_provider.dart';
import '../providers/providers.dart';
import '../services/lock_screen_service.dart';

/// Posé à la racine de l'app (MaterialApp.builder) : quand Android demande
/// l'écran verrouillé, il se dessine PAR-DESSUS tout le reste, donc l'app
/// derrière reste inaccessible tant que le téléphone est verrouillé.
/// Prévient aussi Android quand la lecture démarre ou s'arrête.
class LockScreenHost extends ConsumerWidget {
  final Widget child;

  const LockScreenHost({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<bool>(isPlayingProvider, (previous, next) {
      LockScreenService.setPlaying(next);
    });

    final locked = ref.watch(lockModeProvider);
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (locked) const Positioned.fill(child: LockScreen()),
      ],
    );
  }
}
