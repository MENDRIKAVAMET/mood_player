package com.example.mood_player

import android.app.Notification
import android.content.Context
import android.content.pm.ApplicationInfo
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import androidx.core.app.NotificationManagerCompat

/**
 * Lit les notifications actives pour les afficher sur l'écran verrouillé
 * d'Aura. Ne fonctionne qu'une fois l'« Accès aux notifications » accordé à
 * Aura par l'utilisateur dans les réglages Android.
 *
 * La vie privée du verrouillage système est respectée : une notification
 * « secrète » n'est jamais montrée, et si l'utilisateur a choisi de masquer
 * le contenu sensible sur l'écran verrouillé, seul le nom de l'app apparaît.
 */
class AuraNotificationListener : NotificationListenerService() {

    companion object {
        @Volatile
        private var instance: AuraNotificationListener? = null

        fun isAccessGranted(context: Context): Boolean =
            NotificationManagerCompat.getEnabledListenerPackages(context)
                .contains(context.packageName)

        private fun secureInt(context: Context, key: String, default: Int): Int =
            try {
                Settings.Secure.getInt(context.contentResolver, key, default)
            } catch (_: Exception) {
                default
            }

        /** Retire la notification du système (glissement sur l'écran Aura). */
        fun dismiss(key: String) {
            try {
                instance?.cancelNotification(key)
            } catch (_: Exception) {
            }
        }

        fun snapshot(context: Context): List<Map<String, Any?>> {
            val svc = instance ?: return emptyList()
            // L'utilisateur a désactivé les notifications sur l'écran verrouillé.
            if (secureInt(context, "lock_screen_show_notifications", 1) == 0) {
                return emptyList()
            }
            val hidePrivate =
                secureInt(context, "lock_screen_allow_private_notifications", 1) == 0

            val active = try {
                svc.activeNotifications ?: emptyArray()
            } catch (_: Exception) {
                emptyArray<StatusBarNotification>()
            }

            return active
                .asSequence()
                .filter { sbn -> keep(sbn) }
                .sortedByDescending { it.postTime }
                .take(12)
                .mapNotNull { sbn -> toMap(context, sbn, hidePrivate) }
                .toList()
        }

        private fun keep(sbn: StatusBarNotification): Boolean {
            val n = sbn.notification ?: return false
            if (n.visibility == Notification.VISIBILITY_SECRET) return false
            if (n.category == Notification.CATEGORY_TRANSPORT) return false
            if ((n.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return false
            if (sbn.isOngoing) return false
            return true
        }

        @Suppress("DEPRECATION")
        private fun appLabel(context: Context, sbn: StatusBarNotification): String {
            val info = sbn.notification.extras
                ?.getParcelable<ApplicationInfo>("android.appInfo")
            val label = try {
                info?.loadLabel(context.packageManager)?.toString()
            } catch (_: Exception) {
                null
            }
            return if (!label.isNullOrBlank()) label
            else sbn.packageName.substringAfterLast('.')
        }

        private fun toMap(
            context: Context,
            sbn: StatusBarNotification,
            hidePrivate: Boolean
        ): Map<String, Any?>? {
            val extras = sbn.notification.extras
            val masked = hidePrivate &&
                sbn.notification.visibility != Notification.VISIBILITY_PUBLIC
            val title = if (masked) "" else
                extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString() ?: ""
            val text = if (masked) "Contenu masqué" else
                (extras?.getCharSequence(Notification.EXTRA_TEXT)
                    ?: extras?.getCharSequence(Notification.EXTRA_BIG_TEXT))
                    ?.toString() ?: ""
            if (title.isBlank() && text.isBlank()) return null
            // Texte complet pour l'affichage élargi (BIG_TEXT si l'app en fournit un).
            val long = if (masked) text else
                extras?.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()
                    ?.takeIf { it.isNotBlank() } ?: text
            return mapOf(
                "key" to sbn.key,
                "app" to appLabel(context, sbn),
                "title" to title,
                "text" to text,
                "long" to long,
                "time" to sbn.postTime
            )
        }
    }

    override fun onListenerConnected() {
        instance = this
    }

    override fun onListenerDisconnected() {
        if (instance === this) instance = null
    }
}
