package io.github.wmuxandroid

import android.app.Application
import android.os.SystemClock
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import io.github.wmuxandroid.data.AppSettings
import io.github.wmuxandroid.data.ComputerStore
import io.github.wmuxandroid.data.ConnectionRepository
import io.github.wmuxandroid.notify.ApprovalWatchService
import io.github.wmuxandroid.ssh.HostKeyStore
import io.github.wmuxandroid.ssh.SshKeyManager
import io.github.wmuxandroid.ssh.SshTunnelManager

class WmuxApp : Application() {
    lateinit var computers: ComputerStore
        private set
    lateinit var sshKeys: SshKeyManager
        private set
    lateinit var hostKeys: HostKeyStore
        private set
    lateinit var tunnels: SshTunnelManager
        private set
    lateinit var connections: ConnectionRepository
        private set
    lateinit var settings: AppSettings
        private set

    override fun onCreate() {
        super.onCreate()
        settings = AppSettings(this)
        computers = ComputerStore(this)
        sshKeys = SshKeyManager(this)
        hostKeys = HostKeyStore(this)
        tunnels = SshTunnelManager(this, sshKeys, hostKeys)
        connections = ConnectionRepository(computers, tunnels)
        ProcessLifecycleOwner.get().lifecycle.addObserver(object : DefaultLifecycleObserver {
            private var backgroundedAt = 0L

            override fun onStop(owner: LifecycleOwner) {
                backgroundedAt = SystemClock.elapsedRealtime()
                // Opt-in: watch for approvals while nobody looks at the app (started inside the
                // grace period Android gives an app that just left the foreground).
                ApprovalWatchService.startIfEnabled(this@WmuxApp)
            }

            override fun onStart(owner: LifecycleOwner) {
                // The in-app streams take over.
                ApprovalWatchService.stop(this@WmuxApp)
                val away = SystemClock.elapsedRealtime() - backgroundedAt
                if (backgroundedAt != 0L && away >= RECONNECT_AFTER_BACKGROUND_MS) tunnels.onNetworkChanged()
            }
        })
    }

    private companion object {
        /** Longer than this in the background (screen off, tablet asleep): assume the tunnel's TCP is stale. */
        const val RECONNECT_AFTER_BACKGROUND_MS = 20_000L
    }
}
