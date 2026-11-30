package io.github.wmuxandroid.ssh

import io.github.wmuxandroid.net.ServerEndpoint
import io.github.wmuxandroid.net.WmuxApiException
import io.github.wmuxandroid.net.WmuxClient
import io.github.wmuxandroid.net.WmuxHttp
import kotlinx.coroutines.CancellationException
import okhttp3.OkHttpClient
import java.io.IOException

/**
 * "Add computer over SSH" — the phone-side mirror of the desktop's "Add PC over SSH":
 *
 *  1. SSH in (host key must already be trusted — otherwise [HostKeyUnknownException]).
 *  2. `wmux daemon status --json` (gate: daemon + web running, CLI new enough), then
 *     `wmux web pair --name <deviceName> --json` → `{code, expiresAt, port, allowInput}`.
 *  3. Open the tunnel to `127.0.0.1:<port>` on that SSH session and redeem the code with
 *     `GET /api/pair` through it. The daemon mints over the tunnel because it binds loopback
 *     (default / `--tailscale`); with `--expose` it refuses ([WmuxSshException.Kind.INSECURE_TRANSPORT]).
 *
 * Store [SshPairResult.token] and [SshPairResult.remotePort] (as [SshTarget.remoteWebPort]); the
 * tunnel stays open afterwards for normal use via [SshTunnelManager.open].
 *
 * @param deviceName must match [DeviceNames.PATTERN] (use [DeviceNames.sanitize] to prefill).
 * @throws IllegalArgumentException invalid device name
 * @throws WmuxApiException the daemon refused the code (`expired`, `too many attempts`, …)
 */
suspend fun SshTunnelManager.pairOverSsh(
    computerId: String,
    target: SshTarget,
    deviceName: String,
    okHttp: OkHttpClient = WmuxHttp.default,
): SshPairResult {
    require(DeviceNames.isValid(deviceName)) {
        "device name may use letters, digits, '.', '_' and '-' only (1-48 characters)"
    }
    val session = connectSession(target)
    var handedOver = false
    try {
        val remote = RemoteWmux(session.remoteExec())
        val pair = remote.pair(remote.detectShell(), deviceName)
        handedOver = true
        val baseUrl = open(computerId, target.copy(remoteWebPort = pair.port), session)
        val token = try {
            WmuxClient(ServerEndpoint(baseUrl, null), okHttp).pair(pair.code).token
        } catch (e: WmuxApiException) {
            throw when {
                e.status == 403 && e.error == "insecure-transport" ->
                    WmuxSshException(WmuxSshException.Kind.INSECURE_TRANSPORT, e.detail ?: insecureHint)
                e.status == 403 && e.error == "host not allowed" ->
                    WmuxSshException(WmuxSshException.Kind.COMMAND_FAILED, "wmux web refused the tunnel's Host header (127.0.0.1)")
                else -> e
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: IOException) {
            throw WmuxSshException(
                WmuxSshException.Kind.COMMAND_FAILED,
                "wmux web on that computer did not answer plain HTTP through the SSH tunnel (${e.message}). " +
                    "SSH pairing needs `wmux web` in its default or --tailscale mode, not --tls-cert.",
            )
        }
        return SshPairResult(baseUrl = baseUrl, token = token, remotePort = pair.port, allowInput = pair.allowInput)
    } catch (e: Throwable) {
        if (handedOver) close(computerId) else session.disconnect()
        throw e
    }
}

private const val insecureHint =
    "wmux web on that computer is exposed over plain HTTP (--expose) and refuses to issue a device credential. " +
        "Restart it there without --expose (`wmux web` or `wmux web --tailscale --allow-input`), then retry."
