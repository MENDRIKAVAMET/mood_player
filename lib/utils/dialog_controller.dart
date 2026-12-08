import 'package:flutter/widgets.dart';

/// Libère un contrôleur créé pour une boîte de dialogue, une fois celle-ci
/// complètement fermée.
///
/// Pourquoi pas un simple `controller.dispose()` juste après
/// `await showDialog(...)` : le futur du dialogue se termine dès le début de
/// la fermeture, alors que l'animation de sortie (~150 ms) affiche encore le
/// champ de texte. Libérer le contrôleur à ce moment-là provoque l'erreur
/// « A TextEditingController was used after being disposed ». On attend donc
/// la fin de l'animation.
void disposeAfterDialog(ChangeNotifier controller) {
  Future<void>.delayed(const Duration(milliseconds: 500), controller.dispose);
}
