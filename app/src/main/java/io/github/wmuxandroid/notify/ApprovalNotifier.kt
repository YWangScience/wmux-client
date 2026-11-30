package io.github.wmuxandroid.notify

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.github.wmuxandroid.MainActivity
import io.github.wmuxandroid.R
import io.github.wmuxandroid.net.Approval
import io.github.wmuxandroid.net.Decision

/** Channels, the service's ongoing notification and one notification per pending approval. */
class ApprovalNotifier(private val context: Context) {
    private val nm = NotificationManagerCompat.from(context)

    fun ensureChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val sys = context.getSystemService(NotificationManager::class.java)
        sys.createNotificationChannel(
            NotificationChannel(CHANNEL_SERVICE, context.getString(R.string.notif_channel_service), NotificationManager.IMPORTANCE_MIN).apply {
                description = context.getString(R.string.notif_channel_service_desc)
                setShowBadge(false)
            },
        )
        sys.createNotificationChannel(
            NotificationChannel(CHANNEL_APPROVALS, context.getString(R.string.notif_channel_approvals), NotificationManager.IMPORTANCE_HIGH).apply {
                description = context.getString(R.string.notif_channel_approvals_desc)
            },
        )
    }

    /** The foreground service's quiet, ongoing notification. */
    fun serviceNotification(computers: Int): Notification =
        NotificationCompat.Builder(context, CHANNEL_SERVICE)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(context.getString(R.string.notif_service_title))
            .setContentText(context.resources.getQuantityString(R.plurals.notif_service_text, computers, computers))
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setOngoing(true)
            .setShowWhen(false)
            .setContentIntent(openIntent(null, null, REQ_SERVICE))
            .build()

    /**
     * Post (or update) the notification for [a]. [quickActions]: Approve / Deny buttons (plain
     * yes/no records only). [silent]: already alerted once in this process — update quietly.
     */
    fun postApproval(
        computerId: String,
        computerName: String,
        paneName: String,
        a: Approval,
        quickActions: Boolean,
        silent: Boolean,
    ) {
        if (!canPost()) return
        val tag = tag(computerId, a.id)
        val text = ApprovalPlan.text(a)
        val b = NotificationCompat.Builder(context, CHANNEL_APPROVALS)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(paneName)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setSubText(computerName)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setSilent(silent)
            .setWhen(a.createdAt.takeIf { it > 0 } ?: System.currentTimeMillis())
            .setShowWhen(true)
            .setGroup(GROUP)
            .setContentIntent(openIntent(computerId, a.sessionId, tag.hashCode()))
        if (a.isCritical) b.setColor(0xFFF85149.toInt())
        if (quickActions) {
            b.addAction(0, context.getString(R.string.approval_approve), actionIntent(computerId, a.id, Decision.APPROVE))
            b.addAction(0, context.getString(R.string.approval_deny), actionIntent(computerId, a.id, Decision.DENY))
        }
        notify(tag, b.build())
    }

    /** Replace an approval's notification with a short failure note (tapping opens the pane). */
    fun postFailure(computerId: String, approvalId: String, sessionId: String?, message: String) {
        if (!canPost()) return
        val tag = tag(computerId, approvalId)
        val n = NotificationCompat.Builder(context, CHANNEL_APPROVALS)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(context.getString(R.string.notif_approve_failed, message))
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setAutoCancel(true)
            .setSilent(true)
            .setGroup(GROUP)
            .setContentIntent(openIntent(computerId, sessionId, tag.hashCode()))
            .build()
        notify(tag, n)
    }

    fun cancel(computerId: String, approvalId: String) = nm.cancel(tag(computerId, approvalId), NOTIFICATION_ID)

    private fun notify(tag: String, n: Notification) {
        try {
            nm.notify(tag, NOTIFICATION_ID, n)
        } catch (_: SecurityException) {
            // Permission revoked between the check and the post.
        }
    }

    fun canPost(): Boolean =
        (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) &&
            nm.areNotificationsEnabled()

    private fun openIntent(computerId: String?, sessionId: String?, requestCode: Int): PendingIntent {
        val i = Intent(context, MainActivity::class.java).apply {
            action = ACTION_OPEN
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            if (computerId != null) putExtra(EXTRA_COMPUTER, computerId)
            if (sessionId != null) putExtra(EXTRA_SESSION, sessionId)
        }
        return PendingIntent.getActivity(context, requestCode, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun actionIntent(computerId: String, approvalId: String, decision: Decision): PendingIntent {
        val i = Intent(context, ApprovalActionReceiver::class.java).apply {
            action = ApprovalActionReceiver.ACTION
            putExtra(EXTRA_COMPUTER, computerId)
            putExtra(EXTRA_APPROVAL, approvalId)
            putExtra(EXTRA_DECISION, decision.wire)
        }
        val code = (tag(computerId, approvalId) + decision.wire).hashCode()
        return PendingIntent.getBroadcast(context, code, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    companion object {
        const val CHANNEL_SERVICE = "background"
        const val CHANNEL_APPROVALS = "approvals"
        const val SERVICE_NOTIFICATION_ID = 1
        private const val NOTIFICATION_ID = 2
        private const val REQ_SERVICE = 1
        private const val GROUP = "approvals"
        const val ACTION_OPEN = "io.github.wmuxandroid.OPEN_PANE"
        const val EXTRA_COMPUTER = "computerId"
        const val EXTRA_SESSION = "sessionId"
        const val EXTRA_APPROVAL = "approvalId"
        const val EXTRA_DECISION = "decision"

        fun tag(computerId: String, approvalId: String) = "approval:$computerId:$approvalId"
    }
}
