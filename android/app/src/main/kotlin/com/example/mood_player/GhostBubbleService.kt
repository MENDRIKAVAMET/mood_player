package com.example.mood_player

import android.animation.ValueAnimator
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import androidx.core.app.NotificationCompat
import java.io.File
import kotlin.math.abs
import kotlin.math.hypot

/**
 * Bulle flottante (façon Messenger) : le fantôme d'humeur reste affiché
 * par-dessus les autres apps, même quand Aura est fermée.
 *
 * - Toucher la bulle ouvre une barre : précédent, lecture/pause, suivant,
 *   ouvrir Aura, fermer.
 * - On la déplace au doigt ; elle se colle au bord de l'écran en lâchant.
 * - Pour la retirer : la glisser sur la croix qui apparaît en bas.
 *
 * Les commandes sont de vraies touches média envoyées à audio_service (comme
 * le widget). L'image et l'état de lecture viennent des mêmes préférences et
 * du même PNG que le widget d'accueil (voir MainActivity, canal « widget »).
 */
class GhostBubbleService : Service() {

    companion object {
        const val PREFS = "aura_bubble"
        const val ACTION_STOP = "com.example.mood_player.BUBBLE_STOP"
        private const val KEY_ENABLED = "enabled"
        private const val KEY_RIGHT = "right"
        private const val KEY_Y = "y"
        private const val CHANNEL = "aura_bubble"
        private const val NOTIF_ID = 4721
        private const val AUTO_COLLAPSE_MS = 4500L

        @Volatile
        private var instance: GhostBubbleService? = null

        fun isEnabled(ctx: Context): Boolean =
            ctx.getSharedPreferences(PREFS, MODE_PRIVATE).getBoolean(KEY_ENABLED, false)

        private fun setEnabled(ctx: Context, value: Boolean) {
            ctx.getSharedPreferences(PREFS, MODE_PRIVATE).edit()
                .putBoolean(KEY_ENABLED, value).apply()
        }

        fun canDraw(ctx: Context): Boolean =
            Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(ctx)

        fun start(ctx: Context) {
            setEnabled(ctx, true)
            val intent = Intent(ctx, GhostBubbleService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                ctx.startForegroundService(intent)
            } else {
                ctx.startService(intent)
            }
        }

        fun stop(ctx: Context) {
            setEnabled(ctx, false)
            ctx.stopService(Intent(ctx, GhostBubbleService::class.java))
        }

        /** Relit l'état de lecture et l'image du fantôme (thread principal). */
        fun refresh() {
            instance?.updateLook()
        }
    }

    private lateinit var wm: WindowManager
    private val handler = Handler(Looper.getMainLooper())

    private var root: LinearLayout? = null
    private var params: WindowManager.LayoutParams? = null
    private var bubble: FrameLayout? = null
    private var ghostView: ImageView? = null
    private var ringDrawable: GradientDrawable? = null
    private var panel: LinearLayout? = null
    private var playButton: ImageButton? = null
    private var trash: FrameLayout? = null
    private var trashParams: WindowManager.LayoutParams? = null

    private var expanded = false
    private var panelOnLeft = false
    private var playing = false
    private var ghostStamp = 0L

    private val collapseRunnable = Runnable { collapse() }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()
    private fun bubbleSize() = dp(56)
    private fun panelWidth() = dp(40) * 5 + dp(12)
    private fun screenW() = resources.displayMetrics.widthPixels
    private fun screenH() = resources.displayMetrics.heightPixels

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Android exige d'appeler startForeground très vite après
        // startForegroundService, même si on s'arrête juste après.
        startAsForeground()

        if (intent?.action == ACTION_STOP) {
            setEnabled(this, false)
            shutDown()
            return START_NOT_STICKY
        }
        if (!isEnabled(this) || !canDraw(this)) {
            shutDown()
            return START_NOT_STICKY
        }
        if (root == null) addBubble()
        updateLook()
        return START_STICKY
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        val p = params ?: return
        collapse()
        snapTo(p, animate = false)
    }

    override fun onDestroy() {
        removeViews()
        instance = null
        super.onDestroy()
    }

    private fun shutDown() {
        removeViews()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }

    // ── Notification obligatoire d'un service au premier plan ─────────

    private fun startAsForeground() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "Bulle flottante", NotificationManager.IMPORTANCE_MIN)
            )
        }
        val stop = PendingIntent.getService(
            this, 1,
            Intent(this, GhostBubbleService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val notification: Notification = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("Bulle Aura active")
            .setContentText("Touche la bulle pour piloter la musique.")
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .setOngoing(true)
            .addAction(0, "Retirer", stop)
            .build()
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIF_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIF_ID, notification)
        }
    }

    // ── Construction de la bulle ──────────────────────────────────────

    private fun overlayType() =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        else
            @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE

    private fun addBubble() {
        val size = bubbleSize()

        val ring = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(Color.parseColor("#E6141018"))
            setStroke(dp(2), Color.parseColor("#C94DFF"))
        }
        ringDrawable = ring

        val ghost = ImageView(this).apply {
            scaleType = ImageView.ScaleType.FIT_CENTER
            setPadding(dp(9), dp(7), dp(9), dp(7))
        }
        ghostView = ghost

        val b = FrameLayout(this).apply {
            background = ring
            elevation = dp(6).toFloat()
            addView(ghost, FrameLayout.LayoutParams(size, size))
            contentDescription = "Bulle Aura"
        }
        b.setOnTouchListener(bubbleTouch())
        bubble = b

        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(6), dp(4), dp(6), dp(4))
            background = GradientDrawable().apply {
                cornerRadius = dp(28).toFloat()
                setColor(Color.parseColor("#F2141018"))
            }
            visibility = View.GONE
        }
        bar.addView(iconButton(R.drawable.ic_widget_prev, "Précédent") {
            sendKey(KeyEvent.KEYCODE_MEDIA_PREVIOUS)
        })
        val play = iconButton(R.drawable.ic_widget_play, "Lecture / pause") {
            // Réponse immédiate : l'état réel arrive de Flutter juste après.
            playing = !playing
            updatePlayIcon()
            sendKey(KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
        }
        playButton = play
        bar.addView(play)
        bar.addView(iconButton(R.drawable.ic_widget_next, "Suivant") {
            sendKey(KeyEvent.KEYCODE_MEDIA_NEXT)
        })
        bar.addView(iconButton(R.drawable.ic_bubble_open, "Ouvrir Aura") {
            collapse()
            packageManager.getLaunchIntentForPackage(packageName)?.let {
                it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                try { startActivity(it) } catch (_: Exception) {}
            }
        })
        bar.addView(iconButton(R.drawable.ic_close, "Retirer la bulle") {
            setEnabled(this, false)
            shutDown()
        })
        panel = bar

        val container = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        root = container
        layoutSides(container)

        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            val right = prefs.getBoolean(KEY_RIGHT, true)
            x = if (right) screenW() - size else 0
            y = prefs.getInt(KEY_Y, screenH() / 3).coerceIn(dp(24), maxY())
        }
        params = lp
        try {
            wm.addView(container, lp)
        } catch (e: Exception) {
            // Permission retirée entre-temps : on abandonne proprement.
            root = null
            params = null
            setEnabled(this, false)
            shutDown()
        }
    }

    private fun iconButton(res: Int, desc: String, onClick: () -> Unit): ImageButton =
        ImageButton(this).apply {
            setImageResource(res)
            setColorFilter(Color.WHITE)
            setBackgroundColor(Color.TRANSPARENT)
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            setPadding(dp(9), dp(9), dp(9), dp(9))
            contentDescription = desc
            layoutParams = LinearLayout.LayoutParams(dp(40), dp(40))
            setOnClickListener {
                onClick()
                scheduleCollapse()
            }
        }

    /** Barre à gauche de la bulle si la bulle est à droite, sinon à droite. */
    private fun layoutSides(container: LinearLayout) {
        container.removeAllViews()
        val b = bubble ?: return
        val bar = panel ?: return
        val barParams = LinearLayout.LayoutParams(panelWidth(), dp(48))
        if (panelOnLeft) {
            barParams.rightMargin = dp(6)
            container.addView(bar, barParams)
            container.addView(b, LinearLayout.LayoutParams(bubbleSize(), bubbleSize()))
        } else {
            barParams.leftMargin = dp(6)
            container.addView(b, LinearLayout.LayoutParams(bubbleSize(), bubbleSize()))
            container.addView(bar, barParams)
        }
    }

    // ── Ouverture / fermeture de la barre ─────────────────────────────

    private fun togglePanel() {
        if (expanded) collapse() else expand()
    }

    private fun expand() {
        val p = params ?: return
        val container = root ?: return
        if (expanded) return
        expanded = true
        panelOnLeft = p.x + bubbleSize() / 2 > screenW() / 2
        layoutSides(container)
        panel?.visibility = View.VISIBLE
        if (panelOnLeft) p.x -= panelWidth() + dp(6)
        wm.updateViewLayout(container, p)
        scheduleCollapse()
    }

    private fun collapse() {
        val p = params ?: return
        val container = root ?: return
        handler.removeCallbacks(collapseRunnable)
        if (!expanded) return
        expanded = false
        panel?.visibility = View.GONE
        if (panelOnLeft) p.x += panelWidth() + dp(6)
        panelOnLeft = false
        layoutSides(container)
        wm.updateViewLayout(container, p)
    }

    private fun scheduleCollapse() {
        handler.removeCallbacks(collapseRunnable)
        handler.postDelayed(collapseRunnable, AUTO_COLLAPSE_MS)
    }

    // ── Glisser, coller au bord, jeter ────────────────────────────────

    private fun maxY() = (screenH() - bubbleSize() - dp(48)).coerceAtLeast(dp(24))

    private fun bubbleTouch(): View.OnTouchListener {
        val slop = ViewConfiguration.get(this).scaledTouchSlop
        var downX = 0f
        var downY = 0f
        var startX = 0
        var startY = 0
        var dragging = false
        return View.OnTouchListener { _, e ->
            val p = params ?: return@OnTouchListener false
            val container = root ?: return@OnTouchListener false
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX
                    downY = e.rawY
                    startX = p.x
                    startY = p.y
                    dragging = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - downX
                    val dy = e.rawY - downY
                    if (!dragging && (abs(dx) > slop || abs(dy) > slop)) {
                        dragging = true
                        collapse()
                        startX = p.x
                        startY = p.y
                        downX = e.rawX
                        downY = e.rawY
                        showTrash()
                    }
                    if (dragging) {
                        p.x = (startX + (e.rawX - downX)).toInt()
                            .coerceIn(0, screenW() - bubbleSize())
                        p.y = (startY + (e.rawY - downY)).toInt().coerceIn(0, screenH() - bubbleSize())
                        wm.updateViewLayout(container, p)
                        setTrashActive(overTrash(p))
                    }
                    true
                }
                MotionEvent.ACTION_UP -> {
                    if (dragging) {
                        val remove = overTrash(p)
                        hideTrash()
                        if (remove) {
                            setEnabled(this, false)
                            shutDown()
                        } else {
                            snapTo(p, animate = true)
                        }
                    } else {
                        togglePanel()
                    }
                    true
                }
                MotionEvent.ACTION_CANCEL -> {
                    if (dragging) {
                        hideTrash()
                        snapTo(p, animate = true)
                    }
                    true
                }
                else -> false
            }
        }
    }

    private fun snapTo(p: WindowManager.LayoutParams, animate: Boolean) {
        val container = root ?: return
        val size = bubbleSize()
        val right = p.x + size / 2 > screenW() / 2
        val targetX = if (right) screenW() - size else 0
        p.y = p.y.coerceIn(dp(24), maxY())
        getSharedPreferences(PREFS, MODE_PRIVATE).edit()
            .putBoolean(KEY_RIGHT, right).putInt(KEY_Y, p.y).apply()
        if (!animate) {
            p.x = targetX
            try { wm.updateViewLayout(container, p) } catch (_: Exception) {}
            return
        }
        ValueAnimator.ofInt(p.x, targetX).apply {
            duration = 180
            addUpdateListener {
                p.x = it.animatedValue as Int
                try { wm.updateViewLayout(container, p) } catch (_: Exception) {}
            }
            start()
        }
    }

    private fun trashCenterX() = screenW() / 2
    private fun trashCenterY() = screenH() - dp(48) - dp(32)

    private fun overTrash(p: WindowManager.LayoutParams): Boolean {
        if (trash == null) return false
        val cx = p.x + bubbleSize() / 2
        val cy = p.y + bubbleSize() / 2
        return hypot((cx - trashCenterX()).toDouble(), (cy - trashCenterY()).toDouble()) < dp(80)
    }

    private fun showTrash() {
        if (trash != null) return
        val circle = FrameLayout(this).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#CC2A2A2A"))
                setStroke(dp(2), Color.parseColor("#80FFFFFF"))
            }
            val icon = ImageView(this@GhostBubbleService).apply {
                setImageResource(R.drawable.ic_close)
                setColorFilter(Color.WHITE)
                setPadding(dp(16), dp(16), dp(16), dp(16))
            }
            addView(icon, FrameLayout.LayoutParams(dp(64), dp(64)))
        }
        val lp = WindowManager.LayoutParams(
            dp(64), dp(64), overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
            y = dp(48)
        }
        try {
            wm.addView(circle, lp)
            trash = circle
            trashParams = lp
        } catch (_: Exception) {}
    }

    private fun setTrashActive(active: Boolean) {
        val t = trash ?: return
        val scale = if (active) 1.3f else 1f
        t.scaleX = scale
        t.scaleY = scale
        (t.background as? GradientDrawable)?.setColor(
            Color.parseColor(if (active) "#E6D93025" else "#CC2A2A2A")
        )
    }

    private fun hideTrash() {
        trash?.let { try { wm.removeView(it) } catch (_: Exception) {} }
        trash = null
        trashParams = null
    }

    private fun removeViews() {
        handler.removeCallbacks(collapseRunnable)
        hideTrash()
        root?.let { try { wm.removeView(it) } catch (_: Exception) {} }
        root = null
        params = null
        expanded = false
    }

    // ── Apparence et commandes ────────────────────────────────────────

    private fun updatePlayIcon() {
        playButton?.setImageResource(
            if (playing) R.drawable.ic_widget_pause else R.drawable.ic_widget_play
        )
    }

    private fun updateLook() {
        val p = getSharedPreferences(AuraWidgetProvider.PREFS, MODE_PRIVATE)
        playing = p.getBoolean("playing", false)
        updatePlayIcon()
        ringDrawable?.setStroke(dp(2), p.getInt("color", Color.parseColor("#C94DFF")))

        val file = File(filesDir, AuraWidgetProvider.GHOST_FILE)
        val img = ghostView ?: return
        if (file.exists()) {
            if (file.lastModified() != ghostStamp) {
                val bmp: Bitmap? = BitmapFactory.decodeFile(file.path)
                if (bmp != null) {
                    img.clearColorFilter()
                    img.setImageBitmap(bmp)
                    ghostStamp = file.lastModified()
                }
            }
        } else {
            // Pas encore de fantôme dessiné : icône de repli.
            img.setImageResource(R.drawable.ic_widget_play)
            img.setColorFilter(Color.WHITE)
        }
    }

    private fun sendKey(keyCode: Int) {
        try {
            AuraWidgetProvider.mediaPending(this, keyCode).send()
        } catch (_: PendingIntent.CanceledException) {
        }
    }
}
