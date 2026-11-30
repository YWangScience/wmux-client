package io.github.wmuxandroid.ssh

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network

/**
 * Calls [onChange] when the default network switches (Wi-Fi to cellular, VPN up/down), so tunnels
 * reconnect at once instead of waiting ~45 s for keepalives to time out on a dead TCP connection.
 * Needs `android.permission.ACCESS_NETWORK_STATE`; silently does nothing without it.
 */
internal fun watchNetwork(context: Context, onChange: () -> Unit) {
    val cm = context.applicationContext.getSystemService(ConnectivityManager::class.java) ?: return
    try {
        cm.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
            @Volatile private var current: Network? = null
            @Volatile private var lost = false

            override fun onAvailable(network: Network) {
                val previous = current
                current = network
                // The first callback reports the network we already have; a switch, or coming back
                // after the network was lost (Wi-Fi off/on, out of range), needs a fresh tunnel.
                if ((previous != null && previous != network) || lost) onChange()
                lost = false
            }

            override fun onLost(network: Network) {
                if (network == current) {
                    current = null
                    lost = true
                }
            }
        })
    } catch (_: SecurityException) {
        // No ACCESS_NETWORK_STATE: keepalive + backoff still recover, just slower.
    } catch (_: RuntimeException) {
        // TooManyRequestsException on some OEM builds; same fallback.
    }
}
