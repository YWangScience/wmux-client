package io.github.wmuxandroid.notify

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import io.github.wmuxandroid.WmuxApp
import io.github.wmuxandroid.net.ApprovalFailure
import io.github.wmuxandroid.net.Decision
import io.github.wmuxandroid.net.WmuxApiException
import io.github.wmuxandroid.net.WmuxClient
import io.github.wmuxandroid.ui.common.toUiText
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout

/**
 * Approve / Deny from a notification (plain yes/no approvals only). Re-reads the record so the
 * answer goes through the same client calls as the in-app card ([WmuxClient.approve] /
 * [WmuxClient.deny]); a record that is gone or no longer plain just clears the notification.
 */
class ApprovalActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION) return
        val computerId = intent.getStringExtra(ApprovalNotifier.EXTRA_COMPUTER) ?: return
        val approvalId = intent.getStringExtra(ApprovalNotifier.EXTRA_APPROVAL) ?: return
        val decision = intent.getStringExtra(ApprovalNotifier.EXTRA_DECISION)
        val app = context.applicationContext as WmuxApp
        val notifier = ApprovalNotifier(context)
        val pending = goAsync()
        scope.launch {
            var sessionId: String? = null
            try {
                withTimeout(TIMEOUT_MS) {
                    val client = WmuxClient(app.connections.endpoint(computerId))
                    val config = runCatching { client.config() }.getOrNull()
                    val a = client.approvalList().pending.firstOrNull { it.id == approvalId }
                    sessionId = a?.sessionId
                    if (a != null && ApprovalPlan.hasQuickActions(a, config)) {
                        if (decision == Decision.APPROVE.wire) client.approve(a) else client.deny(a)
                    }
                }
                notifier.cancel(computerId, approvalId)
            } catch (e: WmuxApiException) {
                val f = ApprovalFailure.from(e)
                if (f.stillPending) notifier.postFailure(computerId, approvalId, sessionId, f.toUiText().resolve(context))
                else notifier.cancel(computerId, approvalId)
            } catch (e: Exception) {
                Log.w(TAG, "answer failed", e)
                notifier.postFailure(computerId, approvalId, sessionId, e.toUiText().resolve(context))
            } finally {
                pending.finish()
            }
        }
    }

    companion object {
        const val ACTION = "io.github.wmuxandroid.APPROVAL_ACTION"
        private const val TAG = "ApprovalAction"
        /** goAsync() allows ~10 s. */
        private const val TIMEOUT_MS = 9_000L
        private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    }
}
