import 'package:flutter/material.dart';

/// Fond d'écran plein cadre à partir de l'image d'une ambiance : « floutée »
/// par agrandissement d'une image décodée très petite (les images sont en
/// paysage et peu larges, nettes elles seraient très agrandies sur un écran
/// en portrait) sous un voile sombre teinté de [tint], pour que la liste
/// par-dessus reste lisible. [image] doit être décodée en petit
/// (`cacheWidth` ≈ 96).
///
/// À placer en premier dans un `Stack` qui remplit l'écran.
class MoodBackdrop extends StatelessWidget {
  final Widget image;
  final Color tint;

  const MoodBackdrop({super.key, required this.image, required this.tint});

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Pas d'ImageFiltered / flou : un flou plein écran recalculé à chaque
          // image de défilement fait ramer les téléphones d'entrée de gamme.
          // L'image est décodée toute petite par l'appelant puis agrandie :
          // l'agrandissement donne lui-même le flou (même technique que le
          // fond du grand lecteur). RepaintBoundary : elle n'est jamais
          // redessinée pendant que la liste défile par-dessus.
          ClipRect(child: RepaintBoundary(child: image)),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  tint.withValues(alpha: 0.25),
                  Colors.black.withValues(alpha: 0.55),
                  Colors.black.withValues(alpha: 0.88),
                ],
                stops: const [0.0, 0.35, 1.0],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
