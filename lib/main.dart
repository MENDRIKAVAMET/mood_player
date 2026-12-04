import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'features/debug/crash_log_screen.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'features/shell/main_shell.dart';
import 'providers/theme_provider.dart';
import 'services/crash_log_service.dart';
import 'services/profile_service.dart';
import 'services/storage_service.dart';
import 'services/ui_gate.dart';
import 'services/theme_service.dart';
import 'theme/app_theme.dart';
import 'widgets/lock_screen_host.dart';
import 'widgets/startup_gate.dart';
import 'widgets/update_gate.dart';

/// Every startup step wrapped in a timeout so a hung native call (e.g.
/// Isar.open() on a database left in a bad state by a mid-write crash)
/// can never keep the app on a permanent blank/white screen before
/// runApp() is called.
const _startupStepTimeout = Duration(seconds: 8);

void main() {
  // runZonedGuarded catches anything that slips past try/catch elsewhere
  // (stray async errors, third-party plugin callbacks, etc.) so it's
  // logged instead of silently crashing the whole app.
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();

    // Cache d'images agrandi (défaut : 1000 images / 100 Mo). Les pochettes
    // d'album sont nombreuses et souvent réutilisées : un cache plus gros
    // évite les re-décodages pendant le scroll. 256 Mo est un bon compromis
    // entre fluidité et empreinte RAM sur les téléphones modernes.
    PaintingBinding.instance.imageCache
      ..maximumSize = 1000
      ..maximumSizeBytes = 256 << 20;

    // Mesure des frames lentes : les tâches de fond (pochettes, volume...) se
    // mettent en pause quand l'écran ramène ou défile (voir UiGate).
    UiGate.instance.attach();

    // Route framework-level errors (widget build errors etc.) through the
    // same guarded zone instead of only printing to console and leaving
    // the screen blank.
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      // ignore: avoid_print
      print('FlutterError: ${details.exceptionAsString()}\n${details.stack}');
    };

    // Set system UI overlay style for immersive dark theme
    _applySystemUi();

    // Les quatre étapes de démarrage sont indépendantes (le thème, le profil
    // et le journal de crash lisent de simples fichiers, pas Isar) : on les
    // lance en même temps au lieu de les enchaîner. Chacune garde son propre
    // délai maximum et son propre try/catch, donc le comportement en cas
    // d'échec ne change pas : on atteint toujours runApp().

    // Initialize local storage. This is the step most likely to hang or
    // throw right after a crash mid-write (corrupted/locked database) -
    // catch both so we always reach runApp().
    final storageFuture = () async {
      try {
        await StorageService.initialize().timeout(_startupStepTimeout);
        return null;
      } catch (e, st) {
        // ignore: avoid_print
        print('main: StorageService.initialize failed: $e\n$st');
        return 'Le stockage local n\'a pas pu être initialisé.\n$e';
      }
    }();

    // Couleur de fond choisie par l'utilisateur : chargée AVANT runApp pour
    // que la toute première image ait déjà la bonne couleur. Non bloquant :
    // en cas d'échec on garde le thème d'origine.
    final Future<({bool ok, Color? background})> themeFuture = () async {
      try {
        final background =
            await ThemeService.instance.load().timeout(_startupStepTimeout);
        return (ok: true, background: background);
      } catch (e, st) {
        // ignore: avoid_print
        print('main: theme load failed: $e\n$st');
        return (ok: false, background: null);
      }
    }();

    // If the previous run died from an uncaught (often native) exception,
    // CrashHandlerApplication will have written its stack trace to a file.
    // Surface it here so it can be diagnosed without adb/logcat access.
    final crashFuture = () async {
      try {
        return await CrashLogService.getLastCrashLog()
            .timeout(_startupStepTimeout);
      } catch (e, st) {
        // ignore: avoid_print
        print('main: getLastCrashLog failed: $e\n$st');
        return null;
      }
    }();

    // First launch (or the welcome flow was never finished) - decided
    // once here rather than inside a widget, so there's no flash of the
    // main shell before redirecting to onboarding.
    final onboardingFuture = () async {
      try {
        final profile =
            await ProfileService().load().timeout(_startupStepTimeout);
        return !profile.onboardingCompleted;
      } catch (e, st) {
        // ignore: avoid_print
        print('main: profile load failed: $e\n$st');
        return true;
      }
    }();

    final String? startupError = await storageFuture;
    final theme = await themeFuture;
    final String? crashLog = await crashFuture;
    final bool needsOnboarding = await onboardingFuture;

    if (theme.ok) {
      AppTheme.applyGlass(ThemeService.instance.glass);
      AppTheme.applyBackground(theme.background);
      AppTheme.applyAccent(ThemeService.instance.accent);
      ThemeNotifier.applyLoaded(ThemeService.instance);
      _applySystemUi();
    }

    runApp(ProviderScope(
      child: MyApp(
        crashLog: crashLog,
        startupError: startupError,
        needsOnboarding: needsOnboarding,
      ),
    ));
  }, (error, stackTrace) {
    // ignore: avoid_print
    print('Uncaught zone error: $error\n$stackTrace');
  });
}

/// Barre de navigation système aux couleurs du fond courant.
void _applySystemUi() {
  SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: AppTheme.backgroundPrimary,
    systemNavigationBarIconBrightness: Brightness.light,
  ));
}

class MyApp extends ConsumerStatefulWidget {
  final String? crashLog;
  final String? startupError;
  final bool needsOnboarding;

  /// Tests uniquement : saute l'écran de démarrage et le scan (voir
  /// [StartupGate.skipScan]).
  final bool skipStartupScan;

  const MyApp({
    super.key,
    this.crashLog,
    this.startupError,
    this.needsOnboarding = false,
    this.skipStartupScan = false,
  });

  @override
  ConsumerState<MyApp> createState() => _MyAppState();
}

class _MyAppState extends ConsumerState<MyApp> {
  /// Les couleurs de fond sont lues via `AppTheme.backgroundXxx` (des
  /// getters statiques), pas via `Theme.of(context)` : changer le thème ne
  /// reconstruit donc pas les widgets tout seul. On marque donc tout l'arbre
  /// comme à reconstruire - l'état (navigation, lecture, scroll) est
  /// conservé, seuls les `build()` sont rejoués.
  void _repaintEverything() {
    _applySystemUi();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      void rebuild(Element element) {
        element.markNeedsBuild();
        element.visitChildren(rebuild);
      }

      (context as Element).visitChildren(rebuild);
    });
  }

  @override
  Widget build(BuildContext context) {
    // watch : recalcule `AppTheme.darkTheme` ; listen : force la
    // reconstruction de tout le reste.
    ref.watch(themeProvider);
    ref.listen<ThemeSettings>(themeProvider, (previous, next) {
      if (previous?.background?.toARGB32() != next.background?.toARGB32() ||
          previous?.accent?.toARGB32() != next.accent?.toARGB32() ||
          previous?.backgroundStyle != next.backgroundStyle ||
          previous?.buttonStyle != next.buttonStyle ||
          previous?.buttonShape != next.buttonShape ||
          previous?.buttonSize != next.buttonSize ||
          previous?.controlsLayout != next.controlsLayout ||
          previous?.navLabels != next.navLabels ||
          previous?.textSize != next.textSize ||
          previous?.density != next.density ||
          previous?.glass != next.glass) {
        _repaintEverything();
      }
    });

    Widget home;
    if (widget.crashLog != null) {
      home = CrashLogScreen(log: widget.crashLog!);
    } else if (widget.startupError != null) {
      home = _StartupErrorScreen(message: widget.startupError!);
    } else if (widget.needsOnboarding) {
      home = const OnboardingScreen();
    } else {
      // Écran de démarrage (icône + animation) pendant le scan, puis l'app.
      home = UpdateGate(
        child: StartupGate(
          skipScan: widget.skipStartupScan,
          child: const MainShell(),
        ),
      );
    }

    return MaterialApp(
      title: 'Aura',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      themeMode: ThemeMode.dark,
      // Taille du texte choisie dans Profil > Thème, combinée à celle du
      // système (on la multiplie, on ne l'écrase pas).
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        // Placé à la racine : voit les défilements de TOUTES les listes de
        // l'app et prévient UiGate, qui met alors les tâches de fond en pause.
        return NotificationListener<ScrollNotification>(
          onNotification: (_) {
            UiGate.instance.noteScrollActivity();
            return false;
          },
          child: MediaQuery(
            data: mq.copyWith(
              textScaler: TextScaler.linear(
                mq.textScaler.scale(1.0) * AppTheme.textSize.scale,
              ),
            ),
            // L'écran verrouillé se dessine par-dessus toute l'app.
            child: LockScreenHost(child: child ?? const SizedBox.shrink()),
          ),
        );
      },
      // Pas d'effet d'étirement/lueur au bout des listes (Android 12+).
      scrollBehavior: const _NoOverscrollBehavior(),
      home: home,
    );
  }
}

/// Supprime l'indicateur d'overscroll (étirement flou sur Android 12+,
/// lueur sur les versions antérieures) au bout de toutes les listes.
class _NoOverscrollBehavior extends MaterialScrollBehavior {
  const _NoOverscrollBehavior();

  @override
  Widget buildOverscrollIndicator(
          BuildContext context, Widget child, ScrollableDetails details) =>
      child;
}

/// Shown instead of a blank screen when a startup step (typically local
/// storage) failed or timed out, so there's always something visible and
/// actionable instead of an app that looks dead.
class _StartupErrorScreen extends StatelessWidget {
  final String message;

  const _StartupErrorScreen({required this.message});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.backgroundPrimary,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.error_outline, color: Colors.redAccent, size: 48),
              const SizedBox(height: 16),
              const Text(
                "Échec du démarrage",
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 14),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
