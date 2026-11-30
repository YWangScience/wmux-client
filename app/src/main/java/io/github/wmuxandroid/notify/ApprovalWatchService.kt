package io.github.wmuxandroid.notify

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.ServiceCompat
import io.github.wmuxandroid.WmuxApp
import io.github.wmuxandroid.data.Computer
import io.github.wmuxandroid.net.ConnState
import io.github.wmuxandroid.net.FleetEvent
import io.github.wmuxandroid.net.ServerConfig
import io.github.wmuxandroid.net.SessionRow
import io.github.wmuxandroid.net.WmuxApiException
import io.github.wmuxandroid.net.WmuxClient
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.ConcurrentHashMap

/**
 * Opt-in (Settings → "Approval notifications in the background"): while the app is NOT in the
 * foreground, keep `/api/events` open to every paired computer and post a high-priority
 * notification for each pending approval, retracting it when the record resolves or expires.
 * SSH computers go through their tunnel ([io.github.wmuxandroid.data.ConnectionRepository]).
 *
 * Started by [WmuxApp] when the app goes to the background, stopped when it comes back (the
 * in-app streams take over) or the setting is turned off. Foreground-service type `specialUse`:
 * a user-requested, long-lived connection that must not be cut off after a few hours.
 */
class ApprovalWatchService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val watchers = HashMap<String, Job>()
    private lateinit var notifier: ApprovalNotifier
    private val app get() = application as WmuxApp

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        notifier = ApprovalNotifier(this)
        notifier.ensureChannels()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val paired = pairedComputers()
        try {
            ServiceCompat.startForeground(
                this, ApprovalNotifier.SERVICE_NOTIFICATION_ID, notifier.serviceNotification(paired.size),
                if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0,
            )
        } catch (e: Exception) {
            Log.w(TAG, "cannot run in the foreground", e)
            stopSelf()
            return START_NOT_STICKY
        }
        if (!app.settings.backgroundApprovals.value || paired.isEmpty()) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (watchers.isEmpty()) {
            scope.launch {
                app.computers.computers.collect { list -> syncWatchers(list.filter { app.computers.hasToken(it.id) }) }
            }
        }
        return START_NOT_STICKY
    }

    private fun pairedComputers() = app.computers.computers.value.filter { app.computers.hasToken(it.id) }

    private fun syncWatchers(list: List<Computer>) {
        val ids = list.mapTo(HashSet()) { it.id }
        (watchers.keys - ids).forEach { id ->
            watchers.remove(id)?.cancel()
            clearComputer(id)
        }
        list.filter { it.id !in watchers }.forEach { c -> watchers[c.id] = scope.launch { watch(c.id) } }
        if (list.isEmpty()) stopSelf()
    }

    /** One computer: (re)connect forever with backoff; reconcile on every open and approval event. */
    private suspend fun watch(computerId: String) {
        var backoff = 2_000L
        while (true) {
            try {
                val client = WmuxClient(app.connections.endpoint(computerId))
                val ctx = ComputerCtx(computerId, client)
                client.events().collect { ev ->
                    when (ev) {
                        is FleetEvent.Connection -> when (ev.state) {
                            ConnState.OPEN -> {
                                backoff = 2_000L
                                scope.launch { reconcile(ctx, refreshConfig = true) }
                            }
                            ConnState.UNAUTHORIZED, ConnState.CLOSED -> throw StopWatching()
                            else -> Unit
                        }
                        is FleetEvent.Approval -> {
                            if (ApprovalPlan.retracts(ev.info)) {
                                notifier.cancel(computerId, ev.info.approvalId)
                                shown(computerId).remove(ev.info.approvalId)
                            }
                            scope.launch { reconcile(ctx, refreshConfig = false) }
                        }
                        is FleetEvent.Reset -> scope.launch { reconcile(ctx, refreshConfig = true) }
                        else -> Unit
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: StopWatching) {
                clearComputer(computerId)
                return
            } catch (e: WmuxApiException) {
                if (e.status == 401) {
                    clearComputer(computerId)
                    return
                }
            } catch (e: Exception) {
                Log.d(TAG, "watch $computerId: ${e.message}")
            }
            delay(backoff)
            backoff = (backoff * 2).coerceAtMost(60_000L)
        }
    }

    private class StopWatching : Exception()

    private inner class ComputerCtx(val computerId: String, val client: WmuxClient) {
        val lock = Mutex()
        var config: ServerConfig? = null
        var rows: Map<String, SessionRow> = emptyMap()
    }

    /** Fetch the pending list (and pane names) and make the posted notifications match it. */
    private suspend fun reconcile(ctx: ComputerCtx, refreshConfig: Boolean) = ctx.lock.withLock {
        try {
            if (refreshConfig || ctx.config == null) ctx.config = ctx.client.config()
            val pending = ctx.client.approvalList().pending
            val shown = shown(ctx.computerId)
            val diff = ApprovalPlan.diff(pending, shown)
            diff.cancel.forEach { notifier.cancel(ctx.computerId, it); shown.remove(it) }
            if (diff.post.isEmpty()) return@withLock
            if (diff.post.any { it.sessionId !in ctx.rows }) {
                ctx.rows = try { ctx.client.sessions().associateBy { it.id } } catch (e: CancellationException) { throw e } catch (_: Exception) { ctx.rows }
            }
            val computer = app.computers.get(ctx.computerId)
            val aliases = app.computers.paneAliases(ctx.computerId)
            for (a in diff.post) {
                val pane = aliases[a.sessionId] ?: ctx.rows[a.sessionId]?.displayName ?: a.sessionId
                val key = ApprovalNotifier.tag(ctx.computerId, a.id)
                notifier.postApproval(
                    computerId = ctx.computerId,
                    computerName = computer?.name ?: "",
                    paneName = pane,
                    a = a,
                    quickActions = ApprovalPlan.hasQuickActions(a, ctx.config),
                    silent = !alerted.add(key),
                )
                shown.add(a.id)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.d(TAG, "reconcile ${ctx.computerId}: ${e.message}")
        }
    }

    private fun clearComputer(computerId: String) {
        shownByComputer.remove(computerId)?.forEach { notifier.cancel(computerId, it) }
    }

    override fun onDestroy() {
        scope.cancel()
        watchers.clear()
        // Nothing can retract them once we stop: the app (foreground again) shows approvals itself.
        shownByComputer.keys.toList().forEach(::clearComputer)
        super.onDestroy()
    }

    companion object {
        private const val TAG = "ApprovalWatch"

        /** Approvals with a notification up, per computer. */
        private val shownByComputer = ConcurrentHashMap<String, MutableSet<String>>()
        private fun shown(computerId: String): MutableSet<String> =
            shownByComputer.getOrPut(computerId) { ConcurrentHashMap.newKeySet() }

        /** Approvals that already made a sound in this process: later re-posts are silent. */
        private val alerted: MutableSet<String> = ConcurrentHashMap.newKeySet()

        /** The app went to the background: start watching if the user opted in. */
        fun startIfEnabled(context: Context) {
            val app = context.applicationContext as WmuxApp
            if (!app.settings.backgroundApprovals.value) return
            if (app.computers.computers.value.none { app.computers.hasToken(it.id) }) return
            if (!ApprovalNotifier(context).canPost()) return
            try {
                context.startForegroundService(Intent(context, ApprovalWatchService::class.java))
            } catch (e: Exception) {
                // Android 12+ refuses a start from the background outside the short grace period
                // after leaving the foreground (ForegroundServiceStartNotAllowedException).
                Log.w(TAG, "start refused", e)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, ApprovalWatchService::class.java))
        }
    }
}
