package com.example.mood_player

import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.provider.Settings
import androidx.core.content.ContextCompat

/**
 * Écran verrouillé Aura : écoute l'allumage / l'extinction de l'écran et
 * relance MainActivity par-dessus le verrouillage quand une musique joue.
 *
 * Enregistré une seule fois depuis CrashHandlerApplication : le récepteur vit
 * aussi longtemps que le processus (donc tant que la lecture tourne).
 * Les réglages sont dans des SharedPreferences : MainActivity peut ne pas
 * exister au moment où l'écran s'allume.
 */
object LockScreenController {
    const val EXTRA_LOCK = "aura_lock_screen"

    private const val PREFS = "aura_lock_screen"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_PLAYING = "playing"
    private const val KEY_LAST_ACTIVE = "last_active"
    private const val KEY_LYRICS_SIZE = "lyrics_size"

    // Après une pause, l'écran verrouillé Aura reste proposé encore 10 min.
    private const val GRACE_MS = 10 * 60 * 1000L

    interface Listener {
        /** [stillWanted] : faux si le verrouillage n'est plus actif ou si la lecture est finie. */
        fun onScreenOn(stillWanted: Boolean)
        fun onUnlocked()
    }

    @Volatile
    var listener: Listener? = null

    private var registered = false

    fun register(context: Context) {
        if (registered) return
        registered = true
        val app = context.applicationContext
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context, intent: Intent) {
                when (intent.action) {
                    // Écran éteint : on prépare l'écran Aura tout de suite,
                    // pour qu'il soit déjà prêt quand l'écran se rallumera
                    // (sinon il faut ~2 s pour relancer l'app).
                    Intent.ACTION_SCREEN_OFF ->
                        if (shouldShow(ctx, requireLocked = false)) launch(ctx)
                    Intent.ACTION_SCREEN_ON -> {
                        val wanted = shouldShow(ctx, requireLocked = true)
                        listener?.onScreenOn(wanted)
                        if (wanted) launch(ctx)
                    }
                    Intent.ACTION_USER_PRESENT -> listener?.onUnlocked()
                }
            }
        }
        ContextCompat.registerReceiver(
            app, receiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED
        )
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun isEnabled(context: Context): Boolean =
        prefs(context).getBoolean(KEY_ENABLED, false)

    fun setEnabled(context: Context, value: Boolean) {
        prefs(context).edit().putBoolean(KEY_ENABLED, value).apply()
    }

    /** Taille de la carte de paroles : 0 petit, 1 moyen (défaut), 2 grand. */
    fun lyricsSize(context: Context): Int =
        prefs(context).getInt(KEY_LYRICS_SIZE, 1).coerceIn(0, 2)

    fun setLyricsSize(context: Context, value: Int) {
        prefs(context).edit().putInt(KEY_LYRICS_SIZE, value.coerceIn(0, 2)).apply()
    }

    /** Appelé par Dart à chaque changement lecture / pause. */
    fun setPlaying(context: Context, playing: Boolean) {
        prefs(context).edit()
            .putBoolean(KEY_PLAYING, playing)
            .putLong(KEY_LAST_ACTIVE, System.currentTimeMillis())
            .apply()
    }

    fun canDraw(context: Context): Boolean = Settings.canDrawOverlays(context)

    fun isKeyguardLocked(context: Context): Boolean {
        val km = context.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
        return km.isKeyguardLocked
    }

    private fun shouldShow(context: Context, requireLocked: Boolean): Boolean {
        if (!isEnabled(context)) return false
        if (!canDraw(context)) return false
        if (requireLocked && !isKeyguardLocked(context)) return false
        val p = prefs(context)
        val playing = p.getBoolean(KEY_PLAYING, false)
        val last = p.getLong(KEY_LAST_ACTIVE, 0L)
        return playing || (System.currentTimeMillis() - last) < GRACE_MS
    }

    private fun launch(context: Context) {
        try {
            val intent = Intent(context, MainActivity::class.java).apply {
                addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP or
                        Intent.FLAG_ACTIVITY_REORDER_TO_FRONT
                )
                putExtra(EXTRA_LOCK, true)
            }
            context.startActivity(intent)
        } catch (_: Exception) {
            // Démarrage refusé par le système ou la surcouche (MIUI/EMUI) :
            // on laisse simplement le verrouillage normal.
        }
    }
}
