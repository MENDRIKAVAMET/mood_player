import 'package:flutter/material.dart';

import '../services/lock_screen_service.dart';
import '../theme/app_theme.dart';

/// Interrupteur de l'écran verrouillé Aura (Profil). L'état vient d'Android :
/// on le relit à chaque retour dans l'app, car l'autorisation et l'accès aux
/// notifications se donnent dans les réglages système.
class LockScreenTile extends StatefulWidget {
  const LockScreenTile({super.key});

  @override
  State<LockScreenTile> createState() => _LockScreenTileState();
}

class _LockScreenTileState extends State<LockScreenTile>
    with WidgetsBindingObserver {
  LockScreenStatus _status = const LockScreenStatus(
    enabled: false,
    overlay: false,
    notifAccess: false,
  );
  bool _waitingOverlay = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _afterReturn();
  }

  Future<void> _afterReturn() async {
    if (_waitingOverlay) {
      _waitingOverlay = false;
      final s = await LockScreenService.status();
      if (s.overlay) await LockScreenService.setEnabled(true);
    }
    await _refresh();
  }

  Future<void> _refresh() async {
    final s = await LockScreenService.status();
    if (!mounted) return;
    setState(() => _status = s);
  }

  Future<void> _toggle(bool value) async {
    if (!value) {
      await LockScreenService.setEnabled(false);
      await _refresh();
      return;
    }
    final s = await LockScreenService.status();
    if (!s.overlay) {
      if (!mounted) return;
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppTheme.backgroundSecondary,
          title: Text('Autorisation requise', style: AppTheme.titleMedium),
          content: Text(
            'Pour afficher Aura sur l\u2019écran verrouillé quand l\u2019écran '
            's\u2019allume, Android demande l\u2019autorisation « Afficher par-dessus '
            'les autres applications ». Active-la pour Aura, puis reviens ici.\n\n'
            'Sur Xiaomi (MIUI) ou Huawei (EMUI), autorise aussi « Afficher '
            'sur l\u2019écran de verrouillage » et les fenêtres en arrière-plan '
            'dans les permissions d\u2019Aura.',
            style: AppTheme.bodyMedium,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Annuler'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Ouvrir les réglages'),
            ),
          ],
        ),
      );
      if (go == true) {
        _waitingOverlay = true;
        await LockScreenService.requestOverlay();
      }
      return;
    }
    await LockScreenService.setEnabled(true);
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accentPrimary;
    final on = _status.ready;
    return Container(
      padding: const EdgeInsets.all(AppTheme.spacingL),
      decoration: AppTheme.glassDecoration,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppTheme.radiusM),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      accent.withValues(alpha: 0.30),
                      accent.withValues(alpha: 0.10),
                    ],
                  ),
                  border: Border.all(color: accent.withValues(alpha: 0.30)),
                ),
                child: Icon(Icons.lock_clock_rounded, color: accent, size: 23),
              ),
              const SizedBox(width: AppTheme.spacingM),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Écran verrouillé',
                      style: AppTheme.titleMedium
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Quand l\u2019écran s\u2019allume pendant une lecture : '
                      'pochette, paroles, précédent / lecture / suivant et '
                      'notifications. Glisse vers le haut pour déverrouiller.',
                      style: AppTheme.bodySmall
                          .copyWith(color: AppTheme.textTertiary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppTheme.spacingS),
              Switch(
                value: on,
                activeThumbColor: AppTheme.accentPrimary,
                onChanged: _toggle,
              ),
            ],
          ),
          if (on && !_status.notifAccess) ...[
            const SizedBox(height: AppTheme.spacingS),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: LockScreenService.requestNotificationAccess,
                icon: Icon(Icons.notifications_active_rounded,
                    size: 18, color: accent),
                label: Text(
                  'Afficher aussi les notifications des autres apps',
                  style: TextStyle(color: accent),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
