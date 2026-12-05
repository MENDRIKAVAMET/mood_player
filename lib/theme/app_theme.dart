import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';


/// Type de fond d'écran proposé à l'utilisateur.
enum BackgroundStyle {
  vertical('Origine'),
  diagonal('Diagonale'),
  halo('Halo'),
  bottomGlow('Lueur bas'),
  corner('Coin'),
  solid('Uni');

  final String label;
  const BackgroundStyle(this.label);
}

/// Style des boutons principaux (lecture, classifier, etc.).
enum ButtonStyleKind {
  gradient('Dégradé'),
  solid('Plein'),
  outline('Contour'),
  glass('Verre');

  final String label;
  const ButtonStyleKind(this.label);
}

/// Forme des boutons : ronds ou carrés arrondis.
enum ButtonShapeKind {
  round('Rond'),
  squircle('Carré arrondi');

  final String label;
  const ButtonShapeKind(this.label);
}

/// Taille des boutons principaux (lecture, classifier...).
enum ButtonSizeKind {
  compact('Compact', 0.85),
  normal('Normal', 1.0),
  large('Grand', 1.18);

  final String label;
  final double scale;
  const ButtonSizeKind(this.label, this.scale);
}

/// Disposition des contrôles du grand lecteur.
enum ControlsLayout {
  classic('Classique'),
  grouped('Groupé'),
  split('2 rangées');

  final String label;
  const ControlsLayout(this.label);
}

/// Affichage des libellés de la barre du bas.
enum NavLabelsKind {
  always('Toujours'),
  selected('Actif seul'),
  none('Icônes');

  final String label;
  const NavLabelsKind(this.label);
}

/// Taille du texte de toute l'app (appliquée via MediaQuery.textScaler).
enum TextSizeKind {
  small('Petit', 0.9),
  normal('Normal', 1.0),
  large('Grand', 1.15);

  final String label;
  final double scale;
  const TextSizeKind(this.label, this.scale);
}

/// Densité de la liste des morceaux : [gap] = marge entre deux lignes,
/// [pad] = marge verticale à l'intérieur d'une ligne.
enum ListDensity {
  compact('Serré', 1, 4),
  normal('Normal', 4, 8),
  airy('Aéré', 8, 12);

  final String label;
  final double gap;
  final double pad;
  const ListDensity(this.label, this.gap, this.pad);
}

/// Centralized app theme - all colors, text styles, spacing in one place
class AppTheme {
  // ═══════════════════════════════════════════════════════════════
  // COLORS
  // ═══════════════════════════════════════════════════════════════

  // Palette dérivée directement de l'icône de l'app : un dégradé
  // magenta-violet (#BF00FE) vers indigo (#5D00FF). Tout part de ces deux
  // teintes plutôt que d'un violet générique, pour que l'app et son icône
  // se ressemblent vraiment.
  //
  // Ces couleurs suivent la couleur principale choisie par l'utilisateur
  // (voir [applyAccent]) ; sans choix, ce sont les violets d'origine.
  static const Color _defaultBrandTop = Color(0xFFBF00FE);
  static const Color _defaultBrandBottom = Color(0xFF5D00FF);
  static const Color _defaultBrandMid = Color(0xFF8A00FF);
  static const Color _defaultAccentPrimary = Color(0xFFA855F7);
  static const Color _defaultAccentSecondary = Color(0xFFC94DFF);

  static Color? _customAccent;
  static Color _brandTop = _defaultBrandTop;
  static Color _brandBottom = _defaultBrandBottom;
  static Color _brandMid = _defaultBrandMid;
  static Color _accentPrimary = _defaultAccentPrimary;
  static Color _accentSecondary = _defaultAccentSecondary;

  /// Couleur principale choisie par l'utilisateur, ou null = violet d'origine.
  static Color? get customAccent => _customAccent;

  /// Applique (ou retire, avec null) la couleur principale choisie.
  ///
  /// La couleur est conservée telle quelle pour la teinte, mais sa clarté est
  /// bornée pour rester visible sur le fond sombre et lisible sous du texte
  /// foncé (boutons pleins).
  static void applyAccent(Color? base) {
    _customAccent = base;
    _rebuildPalette();
    _applyAccentColors(base);
  }

  static void _applyAccentColors(Color? base) {
    if (base == null) {
      _brandTop = _defaultBrandTop;
      _brandBottom = _defaultBrandBottom;
      _brandMid = _defaultBrandMid;
      _accentPrimary = _defaultAccentPrimary;
      _accentSecondary = _defaultAccentSecondary;
      return;
    }
    final hsl = HSLColor.fromColor(Color(base.toARGB32() | 0xFF000000));
    final sat = hsl.saturation.clamp(0.0, 1.0).toDouble();
    final l = hsl.lightness.clamp(0.50, 0.72).toDouble();
    HSLColor shifted(double dh, double sat, double light) => HSLColor.fromAHSL(
        1, (hsl.hue + dh + 360) % 360, sat.clamp(0.0, 1.0).toDouble(),
        light.clamp(0.0, 1.0).toDouble());
    _accentPrimary = shifted(0, sat, l).toColor();
    _accentSecondary = shifted(10, sat, l + 0.08).toColor();
    _brandTop = shifted(12, sat, 0.50).toColor();
    _brandBottom = shifted(-12, sat, 0.50).toColor();
    _brandMid = shifted(0, sat, 0.50).toColor();
  }

  // Styles d'interface choisis par l'utilisateur (fond, boutons). Même
  // principe que les couleurs : statiques appliquées AVANT de changer l'état
  // Riverpod, MyApp reconstruit ensuite tout l'arbre.
  static BackgroundStyle _backgroundStyle = BackgroundStyle.vertical;
  static ButtonStyleKind _buttonStyle = ButtonStyleKind.gradient;
  static ButtonShapeKind _buttonShape = ButtonShapeKind.round;
  static ButtonSizeKind _buttonSize = ButtonSizeKind.normal;
  static ControlsLayout _controlsLayout = ControlsLayout.classic;
  static NavLabelsKind _navLabels = NavLabelsKind.always;
  static TextSizeKind _textSize = TextSizeKind.normal;
  static ListDensity _listDensity = ListDensity.normal;

  static BackgroundStyle get backgroundStyle => _backgroundStyle;
  static ButtonStyleKind get buttonStyle => _buttonStyle;
  static ButtonShapeKind get buttonShape => _buttonShape;
  static ButtonSizeKind get buttonSize => _buttonSize;
  static ControlsLayout get controlsLayout => _controlsLayout;
  static NavLabelsKind get navLabels => _navLabels;
  static TextSizeKind get textSize => _textSize;
  static ListDensity get listDensity => _listDensity;

  /// Applique l'échelle de taille choisie à une dimension de bouton
  /// (diamètre, taille d'icône).
  static double btn(double value) => value * _buttonSize.scale;

  static void applyUiStyle({
    BackgroundStyle? background,
    ButtonStyleKind? button,
    ButtonShapeKind? shape,
    ButtonSizeKind? size,
    ControlsLayout? controls,
    NavLabelsKind? nav,
    TextSizeKind? text,
    ListDensity? density,
  }) {
    if (text != null) _textSize = text;
    if (density != null) _listDensity = density;
    if (controls != null) _controlsLayout = controls;
    if (nav != null) _navLabels = nav;
    if (size != null) _buttonSize = size;
    if (background != null) _backgroundStyle = background;
    if (button != null) _buttonStyle = button;
    if (shape != null) _buttonShape = shape;
  }

  static Color get brandTop => _brandTop;
  static Color get brandBottom => _brandBottom;
  static Color get brandMid => _brandMid;

  // Fonds : dérivés de la couleur de fond choisie par l'utilisateur (voir
  // [ThemePalette]). Sans choix, ce sont les quasi-noirs légèrement teintés
  // de violet d'origine, pour que le dégradé de marque ne flotte pas au-dessus
  // d'un fond qui n'a rien à voir.
  //
  // Ce sont des getters et non des `const` pour pouvoir changer à l'exécution :
  // MyApp force le rafraîchissement de l'arbre quand le choix change.
  static ThemePalette _palette = ThemePalette.standard;
  static Color? _customBackground;

  /// Couleur de fond choisie par l'utilisateur, ou null = thème d'origine.
  static Color? get customBackground => _customBackground;

  /// Applique (ou retire, avec null) la couleur de fond choisie.
  static void applyBackground(Color? base) {
    _customBackground = base;
    _rebuildPalette();
  }

  // ── Thème Verre ──────────────────────────────────────────────
  // Quand il est actif, tout est en verre : fond vif (dégradé coloré dont la
  // teinte suit la couleur choisie) et surfaces translucides à bord clair,
  // avec un vrai flou sur la barre du bas et le mini-lecteur.
  static bool _glass = false;

  /// Vrai si le thème Verre est actif.
  static bool get glass => _glass;

  static void applyGlass(bool enabled) {
    _glass = enabled;
    _rebuildPalette();
  }

  static void _rebuildPalette() {
    if (_glass) {
      _palette = ThemePalette.glass(_glassHue());
    } else {
      final bg = _customBackground;
      _palette = bg == null ? ThemePalette.standard : ThemePalette.fromBase(bg);
    }
  }

  /// Teinte du fond verre : la couleur de fond choisie si elle est colorée
  /// (un noir ou un gris n'a pas de teinte), sinon la couleur principale,
  /// sinon le violet d'origine.
  static double _glassHue() {
    final bg = _customBackground;
    if (bg != null) {
      final h = HSLColor.fromColor(bg);
      if (h.saturation > 0.15) return h.hue;
    }
    final a = _customAccent;
    if (a != null) return HSLColor.fromColor(a).hue;
    return 275;
  }

  /// Surface en verre : voile clair en diagonale, bord lumineux, ombre douce.
  static BoxDecoration _glassBox(double radius,
      {double a = 0.22, double b = 0.07}) {
    return BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Colors.white.withValues(alpha: a),
          Colors.white.withValues(alpha: b),
        ],
      ),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: Colors.white.withValues(alpha: 0.32), width: 1),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.18),
          blurRadius: 24,
          offset: const Offset(0, 8),
        ),
      ],
    );
  }

  static Color get backgroundPrimary => _palette.primary;
  static Color get backgroundSecondary => _palette.secondary;
  static Color get backgroundTertiary => _palette.tertiary;
  static Color get backgroundCard => _palette.card;
  static Color get backgroundCardElevated => _palette.cardElevated;

  /// Halo en haut de l'accueil (bleu-gris d'origine, ou fond choisi).
  static Color get homeGlow => _palette.homeTop;

  // Surfaces translucides : à poser sur un fond dégradé, elles laissent la
  // couleur transparaître au lieu de l'aplatir. C'est ce qui donne de la
  // profondeur sans multiplier les aplats.
  static const Color surfaceGlass = Color(0x14FFFFFF);
  static const Color surfaceGlassStrong = Color(0x1FFFFFFF);
  static Color get surfaceTint => _brandMid.withValues(alpha: 0.10);

  static Color get accentPrimary => _accentPrimary;
  static Color get accentSecondary => _accentSecondary;
  static const Color accentWarm = Color(0xFFFF5FA2);
  static const Color accentSuccess = Color(0xFF10B981);
  static const Color accentWarning = Color(0xFFFF6B35);
  static const Color accentError = Color(0xFFE63946);

  // Text colors
  static const Color textPrimary = Color(0xFFFFFFFF);
  static const Color textSecondary = Color(0xFFBFB3D4);
  // Texte tertiaire : éclairci de #76688F à #8B7EAB puis à #A598C6. Le
  // premier ne passait pas WCAG AA sur le fond quasi-noir (~4.0:1) ; le
  // second passait sur le noir pur (~5:1) mais retombait à ~4.4:1 sur les
  // surfaces plus claires (cartes en verre, fonds violets). #A598C6 reste
  // au-dessus de 4.5:1 (≥ 5.6:1) sur toutes ces surfaces.
  static const Color textTertiary = Color(0xFFA598C6);
  static const Color textInverse = Color(0xFF07040D);

  // Divider / Border — translucides, pour qu'ils se fondent sur n'importe
  // quel fond au lieu de tracer une ligne grise franche.
  static const Color divider = Color(0x1AFFFFFF);
  static const Color border = Color(0x26FFFFFF);

  // ═══════════════════════════════════════════════════════════════
  // DÉGRADÉS
  // ═══════════════════════════════════════════════════════════════

  /// Le dégradé de marque, tel quel (boutons pleins, éléments actifs).
  static LinearGradient get brandGradient => LinearGradient(
    colors: [brandTop, brandBottom],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  /// Fond d'écran : la marque en très faible opacité en haut, qui se fond
  /// dans le noir. Remplace l'ancien bloc bleu-gris plaqué en haut.
  static Gradient get screenGradient => screenGradientFor(_backgroundStyle);

  /// Dégradé de base (vertical) : couleurs et arrêts réutilisés par tous les
  /// styles de fond.
  static LinearGradient get _baseScreen {
    if (_glass) return _palette.screen;
    // Fond d'origine + couleur principale choisie : le halo du haut prend
    // la couleur choisie (sinon il resterait violet).
    if (_customBackground == null && _customAccent != null) {
      return LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          _brandTop.withValues(alpha: 0.24),
          _brandBottom.withValues(alpha: 0.10),
          _palette.primary,
        ],
        stops: const [0.0, 0.22, 0.55],
      );
    }
    return _palette.screen;
  }

  /// Fond d'écran pour un style donné (sert aussi aux aperçus du Thème).
  static Gradient screenGradientFor(BackgroundStyle style) {
    final base = _baseScreen;
    final c = base.colors;
    switch (style) {
      case BackgroundStyle.vertical:
        return base;
      case BackgroundStyle.diagonal:
        return LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: c,
          stops: const [0.0, 0.3, 0.7],
        );
      case BackgroundStyle.halo:
        return RadialGradient(
          center: const Alignment(0, -0.95),
          radius: 0.95,
          colors: c,
          stops: const [0.0, 0.45, 1.0],
        );
      case BackgroundStyle.bottomGlow:
        return LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: c,
          stops: const [0.0, 0.22, 0.55],
        );
      case BackgroundStyle.corner:
        return RadialGradient(
          center: const Alignment(1.0, -1.0),
          radius: 1.25,
          colors: c,
          stops: const [0.0, 0.4, 0.85],
        );
      case BackgroundStyle.solid:
        return LinearGradient(colors: [c.last, c.last]);
    }
  }

  /// Décoration d'un bouton principal (lecture, classifier...) selon le style
  /// et la forme choisis. [size] sert au rayon du carré arrondi des boutons
  /// ronds ; [pill] = bouton large avec texte.
  static BoxDecoration primaryButton({
    double size = 40,
    bool pill = false,
    double glowBlur = 12,
    double glowAlpha = 0.45,
    double glowSpread = 0,
    Border? border,
    ButtonStyleKind? style,
    ButtonShapeKind? shapeKind,
  }) {
    final round = (shapeKind ?? _buttonShape) == ButtonShapeKind.round;
    final BorderRadius? radius = pill
        ? BorderRadius.circular(round ? radiusFull : radiusM)
        : (round ? null : BorderRadius.circular(size * 0.32));
    final shape =
        (radius == null) ? BoxShape.circle : BoxShape.rectangle;

    Color? color;
    Gradient? gradient;
    Border? b = border;
    List<BoxShadow>? shadows;
    switch (style ?? _buttonStyle) {
      case ButtonStyleKind.gradient:
        gradient = brandGradient;
        shadows = [
          BoxShadow(
            color: _accentPrimary.withValues(alpha: glowAlpha),
            blurRadius: glowBlur,
            spreadRadius: glowSpread,
          ),
        ];
      case ButtonStyleKind.solid:
        color = _brandMid;
        shadows = [
          BoxShadow(
            color: _accentPrimary.withValues(alpha: glowAlpha),
            blurRadius: glowBlur,
            spreadRadius: glowSpread,
          ),
        ];
      case ButtonStyleKind.outline:
        color = _accentPrimary.withValues(alpha: 0.14);
        b = Border.all(color: _accentPrimary, width: 1.5);
      case ButtonStyleKind.glass:
        color = Colors.white.withValues(alpha: 0.14);
        b = Border.all(color: Colors.white.withValues(alpha: 0.30), width: 1);
    }

    return BoxDecoration(
      color: color,
      gradient: gradient,
      shape: shape,
      borderRadius: radius,
      border: b,
      boxShadow: shadows,
    );
  }

  /// Bouton secondaire discret (fond blanc translucide), même forme que les
  /// boutons principaux.
  static BoxDecoration subtleButton({double size = 40}) {
    final round = _buttonShape == ButtonShapeKind.round;
    return BoxDecoration(
      color: Colors.white.withValues(alpha: 0.1),
      shape: round ? BoxShape.circle : BoxShape.rectangle,
      borderRadius: round ? null : BorderRadius.circular(size * 0.32),
    );
  }

  /// Surface de carte : un voile clair très léger, en diagonale.
  static const LinearGradient cardGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0x1FFFFFFF), Color(0x0AFFFFFF)],
  );

  // ═══════════════════════════════════════════════════════════════
  // SPACING
  // ═══════════════════════════════════════════════════════════════

  static const double spacingXXS = 2.0;
  static const double spacingXS = 4.0;
  static const double spacingS = 8.0;
  static const double spacingM = 12.0;
  static const double spacingL = 16.0;
  static const double spacingXL = 24.0;
  static const double spacingXXL = 32.0;
  static const double spacingXXXL = 48.0;

  // ═══════════════════════════════════════════════════════════════
  // BORDER RADIUS
  // ═══════════════════════════════════════════════════════════════

  static const double radiusS = 8.0;
  static const double radiusM = 14.0;
  static const double radiusL = 20.0;
  static const double radiusXL = 28.0;
  static const double radiusFull = 999.0;

  // ═══════════════════════════════════════════════════════════════
  // ELEVATIONS / SHADOWS
  // ═══════════════════════════════════════════════════════════════

  static List<BoxShadow> get shadowSmall => [
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.2),
      blurRadius: 8,
      offset: const Offset(0, 2),
    ),
  ];

  static List<BoxShadow> get shadowMedium => [
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.3),
      blurRadius: 16,
      offset: const Offset(0, 4),
    ),
  ];

  static List<BoxShadow> get shadowLarge => [
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.4),
      blurRadius: 32,
      offset: const Offset(0, 8),
    ),
  ];

  static List<BoxShadow> coloredShadow(Color color) => [
    BoxShadow(
      color: color.withValues(alpha: 0.3),
      blurRadius: 40,
      spreadRadius: -4,
      offset: const Offset(0, 8),
    ),
  ];

  // ═══════════════════════════════════════════════════════════════
  // ANIMATION DURATIONS
  // ═══════════════════════════════════════════════════════════════

  static const Duration animFast = Duration(milliseconds: 150);
  static const Duration animNormal = Duration(milliseconds: 250);
  static const Duration animSlow = Duration(milliseconds: 400);
  static const Duration animVerySlow = Duration(milliseconds: 600);
  static const Duration animPageTransition = Duration(milliseconds: 350);

  // ═══════════════════════════════════════════════════════════════
  // TEXT STYLES — Space Grotesk for display/headlines (the app's
  // wordmark and section titles get a bit of character), Inter for
  // body/labels (stays neutral and legible at small sizes/high density).
  // ═══════════════════════════════════════════════════════════════

  // Styles de texte construits UNE fois (ce sont des constantes : les couleurs
  // de texte ne changent pas avec le thème). Avant, chaque accès appelait
  // GoogleFonts, ce qui se répétait des dizaines de fois par image pendant
  // le défilement de la bibliothèque.
  static final TextStyle displayLarge = GoogleFonts.spaceGrotesk(
    fontSize: 34,
    fontWeight: FontWeight.w700,
    color: textPrimary,
    letterSpacing: -0.8,
    height: 1.15,
  );

  static final TextStyle displayMedium = GoogleFonts.spaceGrotesk(
    fontSize: 28,
    fontWeight: FontWeight.w700,
    color: textPrimary,
    letterSpacing: -0.4,
    height: 1.2,
  );

  static final TextStyle headlineLarge = GoogleFonts.spaceGrotesk(
    fontSize: 24,
    fontWeight: FontWeight.w700,
    color: textPrimary,
    letterSpacing: -0.2,
    height: 1.25,
  );

  static final TextStyle headlineMedium = GoogleFonts.spaceGrotesk(
    fontSize: 20,
    fontWeight: FontWeight.w600,
    color: textPrimary,
    height: 1.3,
  );

  static final TextStyle titleLarge = GoogleFonts.inter(
    fontSize: 18,
    fontWeight: FontWeight.w600,
    color: textPrimary,
    height: 1.4,
  );

  static final TextStyle titleMedium = GoogleFonts.inter(
    fontSize: 16,
    fontWeight: FontWeight.w500,
    color: textPrimary,
    height: 1.4,
  );

  static final TextStyle bodyLarge = GoogleFonts.inter(
    fontSize: 16,
    fontWeight: FontWeight.w400,
    color: textSecondary,
    height: 1.5,
  );

  static final TextStyle bodyMedium = GoogleFonts.inter(
    fontSize: 14,
    fontWeight: FontWeight.w400,
    color: textSecondary,
    height: 1.5,
  );

  static final TextStyle bodySmall = GoogleFonts.inter(
    fontSize: 12,
    fontWeight: FontWeight.w400,
    color: textTertiary,
    height: 1.4,
  );

  static final TextStyle labelLarge = GoogleFonts.inter(
    fontSize: 14,
    fontWeight: FontWeight.w600,
    color: textPrimary,
    letterSpacing: 0.5,
    height: 1.4,
  );

  static final TextStyle labelMedium = GoogleFonts.inter(
    fontSize: 12,
    fontWeight: FontWeight.w500,
    color: textSecondary,
    letterSpacing: 0.3,
    height: 1.3,
  );

  static final TextStyle labelSmall = GoogleFonts.inter(
    fontSize: 10,
    fontWeight: FontWeight.w500,
    color: textTertiary,
    letterSpacing: 0.5,
    height: 1.3,
  );

  // ═══════════════════════════════════════════════════════════════
  // DECORATIONS
  // ═══════════════════════════════════════════════════════════════

  /// Carte translucide : un voile clair en dégradé posé sur le fond, au
  /// lieu d'un aplat gris. Le fond de l'écran transparaît, ce qui évite
  /// l'effet « rectangles gris empilés ».
  static BoxDecoration get cardDecoration => _glass
      ? _glassBox(radiusL)
      : BoxDecoration(
    gradient: cardGradient,
    borderRadius: BorderRadius.circular(radiusL),
    border: Border.all(color: border, width: 1),
  );

  /// Variante teintée par une couleur d'ambiance (mood, pochette…).
  static BoxDecoration tintedCardDecoration(Color tint) => _glass
      ? _glassBox(radiusL, a: 0.22, b: 0.07).copyWith(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              tint.withValues(alpha: 0.34),
              Colors.white.withValues(alpha: 0.07),
            ],
          ),
        )
      : BoxDecoration(
    gradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        tint.withValues(alpha: 0.20),
        tint.withValues(alpha: 0.04),
      ],
    ),
    borderRadius: BorderRadius.circular(radiusL),
    border: Border.all(color: tint.withValues(alpha: 0.28), width: 1),
  );

  static BoxDecoration get cardElevatedDecoration => _glass
      ? _glassBox(radiusL, a: 0.30, b: 0.10)
      : BoxDecoration(
    gradient: const LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0x2EFFFFFF), Color(0x14FFFFFF)],
    ),
    borderRadius: BorderRadius.circular(radiusL),
    border: Border.all(color: border, width: 1),
    boxShadow: shadowSmall,
  );

  static BoxDecoration get glassDecoration => _glass
      ? _glassBox(radiusL)
      : BoxDecoration(
    gradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Colors.white.withValues(alpha: 0.14),
        Colors.white.withValues(alpha: 0.04),
      ],
    ),
    borderRadius: BorderRadius.circular(radiusL),
    border: Border.all(color: Colors.white.withValues(alpha: 0.16), width: 1),
  );

  /// The app's signature ambient treatment: a soft indigo-violet glow
  /// that fades to warm coral, used behind the mini player and other
  /// "always-on" surfaces so the app's mood-shifting identity is felt
  /// even when nothing is playing yet. Pass a mood's own color to tint
  /// it toward whatever's currently playing instead.
  static LinearGradient auroraGradient({Color? tint}) => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          (tint ?? accentPrimary).withValues(alpha: 0.22),
          accentSecondary.withValues(alpha: 0.10),
          backgroundCard,
        ],
      );

  // ═══════════════════════════════════════════════════════════════
  // THEME DATA
  // ═══════════════════════════════════════════════════════════════

  static ThemeData get darkTheme {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      scaffoldBackgroundColor: backgroundPrimary,
      primaryColor: accentPrimary,
      colorScheme: ColorScheme.dark(
        primary: accentPrimary,
        secondary: accentSecondary,
        surface: backgroundSecondary,
        error: accentError,
        onPrimary: textInverse,
        onSecondary: textInverse,
        onSurface: textPrimary,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: headlineLarge,
        iconTheme: const IconThemeData(color: textPrimary),
      ),
      cardTheme: CardThemeData(
        color: backgroundCard,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusL),
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: accentPrimary,
        inactiveTrackColor: textTertiary.withValues(alpha: 0.3),
        thumbColor: accentPrimary,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
        trackHeight: 4,
        overlayColor: accentPrimary.withValues(alpha: 0.2),
      ),
      // Contrôles Material « par défaut » (cases à cocher, interrupteurs,
      // boutons texte/pleins, barres de chargement, curseur de saisie) :
      // sans ces entrées, certains gardaient la teinte du thème de base au
      // lieu de la couleur principale choisie par l'utilisateur.
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? accentPrimary : null,
        ),
        checkColor: const WidgetStatePropertyAll(textInverse),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? accentPrimary : null,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? accentPrimary.withValues(alpha: 0.35)
              : null,
        ),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? accentPrimary : null,
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accentPrimary,
        linearTrackColor: accentPrimary.withValues(alpha: 0.2),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: accentPrimary),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accentPrimary,
          foregroundColor: textInverse,
        ),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: accentPrimary,
        selectionHandleColor: accentPrimary,
        selectionColor: accentPrimary.withValues(alpha: 0.35),
      ),
      iconTheme: const IconThemeData(color: textPrimary, size: 24),
      dividerTheme: const DividerThemeData(color: divider, thickness: 1),
      // Thème Verre : boîtes de dialogue, feuilles et menus translucides à
      // bord clair, sans ombre (elle transparaîtrait à travers le verre).
      dialogTheme: _glass
          ? DialogThemeData(
              backgroundColor: backgroundCardElevated,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(radiusXL),
                side: BorderSide(color: Colors.white.withValues(alpha: 0.30)),
              ),
            )
          : null,
      bottomSheetTheme: _glass
          ? BottomSheetThemeData(
              backgroundColor: backgroundSecondary,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(radiusXL)),
                side: BorderSide(color: Colors.white.withValues(alpha: 0.30)),
              ),
            )
          : null,
      popupMenuTheme: _glass
          ? PopupMenuThemeData(
              color: backgroundCardElevated,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(radiusL),
                side: BorderSide(color: Colors.white.withValues(alpha: 0.30)),
              ),
            )
          : null,
    );
  }
}

/// Palette de fonds de l'app, dérivée d'une couleur choisie par l'utilisateur.
///
/// Les textes restent clairs : la couleur choisie est donc assombrie
/// automatiquement jusqu'à ce que la surface la plus claire (cartes
/// surélevées) reste assez sombre pour garder un texte lisible. Le choix
/// de l'utilisateur est conservé tel quel, seul le rendu est limité.
class ThemePalette {
  final Color primary;
  final Color secondary;
  final Color tertiary;
  final Color card;
  final Color cardElevated;
  final Color homeTop;
  final LinearGradient screen;

  const ThemePalette._({
    required this.primary,
    required this.secondary,
    required this.tertiary,
    required this.card,
    required this.cardElevated,
    required this.homeTop,
    required this.screen,
  });

  /// Thème d'origine (quasi-noirs teintés de violet + halo de marque).
  static const ThemePalette standard = ThemePalette._(
    primary: Color(0xFF07040D),
    secondary: Color(0xFF0D0716),
    tertiary: Color(0xFF130B20),
    card: Color(0xFF16102A),
    cardElevated: Color(0xFF1F1738),
    homeTop: Color(0xFF1A1A2E),
    screen: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Color(0x3DBF00FE),
        Color(0x1A5D00FF),
        Color(0xFF07040D),
      ],
      stops: [0.0, 0.22, 0.55],
    ),
  );

  /// Palette du thème Verre : fond vif (dégradé de teintes voisines de
  /// [hue]) sur lequel les surfaces translucides se détachent. Les cartes
  /// sont des voiles blancs ; les feuilles et boîtes de dialogue (secondary,
  /// cardElevated) restent teintées et presque opaques pour la lisibilité.
  factory ThemePalette.glass(double hue) {
    Color hsl(double dh, double s, double l, [double a = 1]) =>
        HSLColor.fromAHSL(a, (hue + dh + 360) % 360, s, l).toColor();
    final top = hsl(-25, 0.75, 0.34);
    final mid = hsl(10, 0.70, 0.22);
    final bottom = hsl(45, 0.65, 0.12);
    return ThemePalette._(
      primary: bottom,
      secondary: hsl(10, 0.50, 0.16, 0.82),
      tertiary: const Color(0x14FFFFFF),
      card: const Color(0x1AFFFFFF),
      cardElevated: hsl(10, 0.45, 0.22, 0.90),
      homeTop: top,
      screen: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [top, mid, bottom],
        stops: const [0.0, 0.45, 1.0],
      ),
    );
  }

  /// Luminance relative maximale de la surface la plus claire. Au-delà, le
  /// texte tertiaire (#8B7EAB) n'est plus assez contrasté dessus.
  static const double _maxElevatedLuminance = 0.03;

  static Color _at(HSLColor c, double l) =>
      c.withLightness(l.clamp(0.0, 1.0).toDouble()).toColor();

  factory ThemePalette.fromBase(Color base) {
    final hsl = HSLColor.fromColor(Color(base.toARGB32() | 0xFF000000));

    // Assombrit la base tant que la surface surélevée (base + 0.075 de
    // clarté) est trop claire pour du texte clair.
    var l = hsl.lightness;
    while (l > 0 &&
        _at(hsl, l + 0.075).computeLuminance() > _maxElevatedLuminance) {
      l -= 0.01;
    }
    if (l < 0) l = 0;

    final primary = _at(hsl, l);
    final elevated = _at(hsl, l + 0.075);

    // Halo de haut d'écran : la teinte choisie, très translucide. Pas de
    // halo pour un gris/noir pur (AMOLED), qui doit rester noir.
    final tinted = hsl.saturation > 0.05;
    final glowTop = tinted
        ? hsl.withLightness(0.42).withAlpha(0.22).toColor()
        : const Color(0x0DFFFFFF);
    final glowMid = tinted
        ? hsl.withLightness(0.42).withAlpha(0.08).toColor()
        : const Color(0x05FFFFFF);

    return ThemePalette._(
      primary: primary,
      secondary: _at(hsl, l + 0.01),
      tertiary: _at(hsl, l + 0.03),
      card: _at(hsl, l + 0.05),
      cardElevated: elevated,
      homeTop: elevated,
      screen: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [glowTop, glowMid, primary],
        stops: const [0.0, 0.22, 0.55],
      ),
    );
  }
}
