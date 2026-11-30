package io.github.wmuxandroid.ui.pair

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.viewModelScope
import io.github.wmuxandroid.R
import io.github.wmuxandroid.WmuxApp
import io.github.wmuxandroid.data.ComputerStore
import io.github.wmuxandroid.data.PairLink
import io.github.wmuxandroid.data.Transport
import io.github.wmuxandroid.ssh.DeviceNames
import io.github.wmuxandroid.ssh.HostKeyUnknownException
import io.github.wmuxandroid.ssh.SshAuth
import io.github.wmuxandroid.ssh.SshKeyInfo
import io.github.wmuxandroid.ssh.SshTarget
import io.github.wmuxandroid.ssh.pairOverSsh
import android.os.Build
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.UUID
import io.github.wmuxandroid.net.ServerEndpoint
import io.github.wmuxandroid.net.WmuxApiException
import io.github.wmuxandroid.net.WmuxClient
import io.github.wmuxandroid.net.WmuxHttp
import io.github.wmuxandroid.ui.common.UiText
import io.github.wmuxandroid.ui.common.toUiText
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class PairForm(
    val url: String = "",
    val code: String = "",
    val name: String = "",
    val busy: Boolean = false,
    val error: UiText? = null,
    /** Extra operator-facing explanation shown under the error (e.g. insecure-transport detail). */
    val errorDetail: String? = null,
    val pairedId: String? = null,
)

data class SshForm(
    val host: String = "",
    val port: String = "22",
    val username: String = "",
    val useKey: Boolean = false,
    val password: String = "",
    val keyId: String? = null,
    /** Optional override when wmux web listens on a non-default port. */
    val remoteWebPort: String = "",
    /** Name shown in this app. */
    val name: String = "",
    /** Name registered in the computer's wmux device roster. */
    val deviceName: String = "",
    val busy: Boolean = false,
    val error: UiText? = null,
    val hostKeyPrompt: HostKeyUnknownException? = null,
    val pairedId: String? = null,
    val pairedReadOnly: Boolean = false,
)

/** Add a computer, or re-pair an existing one (`existingId` nav argument). */
class PairViewModel(app: Application, savedState: SavedStateHandle) : AndroidViewModel(app) {
    private val store = (app as WmuxApp).computers
    val existingId: String? = savedState.get<String>("id")?.takeIf { it.isNotBlank() }

    private val _form = MutableStateFlow(
        store.get(existingId ?: "")?.let { PairForm(url = it.baseUrl, name = it.name) } ?: PairForm(),
    )
    val form: StateFlow<PairForm> = _form.asStateFlow()

    fun setUrl(v: String) = _form.update { it.copy(url = v, error = null, errorDetail = null) }
    fun setCode(v: String) = _form.update { it.copy(code = PairLink.filterCodeInput(v), error = null, errorDetail = null) }
    fun setName(v: String) = _form.update { it.copy(name = v) }

    /** A scanned QR (or pasted link). Returns true when it carried a code, so the caller may pair right away. */
    fun applyScan(raw: String): Boolean {
        return when (val p = PairLink.parse(raw)) {
            is PairLink.Parsed.Phone -> {
                _form.update {
                    it.copy(
                        url = p.baseUrl ?: it.url,
                        code = p.code ?: it.code,
                        error = if (p.code == null) UiText.res(R.string.pair_scan_no_code) else null,
                        errorDetail = null,
                    )
                }
                p.baseUrl != null && p.code != null || (p.code != null && _form.value.url.isNotBlank())
            }
            PairLink.Parsed.ComputerLink -> {
                _form.update { it.copy(error = UiText.res(R.string.pair_scan_computer_link), errorDetail = null) }
                false
            }
            PairLink.Parsed.Invalid -> {
                _form.update { it.copy(error = UiText.res(R.string.pair_scan_invalid), errorDetail = null) }
                false
            }
        }
    }

    fun pair() {
        val f = _form.value
        if (f.busy) return
        val baseUrl = try {
            WmuxHttp.normalizeBaseUrl(f.url)
        } catch (_: IllegalArgumentException) {
            _form.update { it.copy(error = UiText.res(R.string.pair_err_bad_url)) }
            return
        }
        val code = PairLink.normalizeCode(f.code) ?: run {
            _form.update { it.copy(error = UiText.res(R.string.pair_err_bad_code)) }
            return
        }
        _form.update { it.copy(busy = true, error = null, errorDetail = null, url = baseUrl) }
        viewModelScope.launch {
            try {
                val result = WmuxClient(ServerEndpoint(baseUrl, null)).pair(code)
                val name = f.name.trim().ifBlank { ComputerStore.defaultName(baseUrl) }
                val id = store.upsert(name, baseUrl, result.token, existingId)
                _form.update { it.copy(busy = false, pairedId = id) }
            } catch (e: CancellationException) {
                throw e
            } catch (e: WmuxApiException) {
                val (msg, detail) = pairError(e)
                _form.update { it.copy(busy = false, error = msg, errorDetail = detail) }
            } catch (e: Exception) {
                _form.update { it.copy(busy = false, error = e.toUiText(), errorDetail = null) }
            }
        }
    }

    // ── SSH (IP) ────────────────────────────────────────────────────────────────────────

    private val wmux = app as WmuxApp
    private val existingSsh = store.get(existingId ?: "")?.ssh

    private val _ssh = MutableStateFlow(
        SshForm(
            host = existingSsh?.host ?: "",
            port = existingSsh?.port?.toString() ?: "22",
            username = existingSsh?.username ?: "",
            useKey = existingSsh?.authKind == Transport.Ssh.AUTH_KEY,
            keyId = existingSsh?.keyId,
            remoteWebPort = existingSsh?.remoteWebPort?.toString() ?: "",
            name = store.get(existingId ?: "")?.name ?: "",
            deviceName = defaultDeviceName(),
        ),
    )
    val ssh: StateFlow<SshForm> = _ssh.asStateFlow()

    /** Start on the SSH tab when re-pairing an SSH computer. */
    val startOnSsh: Boolean = existingSsh != null

    private val _keys = MutableStateFlow<List<SshKeyInfo>>(emptyList())
    val keys: StateFlow<List<SshKeyInfo>> = _keys.asStateFlow()

    fun refreshKeys() {
        viewModelScope.launch {
            val list = withContext(Dispatchers.IO) { runCatching { wmux.sshKeys.list() }.getOrDefault(emptyList()) }
            _keys.value = list
            _ssh.update { f -> if (f.keyId == null || list.none { it.id == f.keyId }) f.copy(keyId = list.firstOrNull()?.id) else f }
        }
    }

    fun editSsh(f: (SshForm) -> SshForm) = _ssh.update { f(it).copy(error = null) }

    fun pairSsh() {
        val f = _ssh.value
        if (f.busy) return
        val host = f.host.trim()
        val port = f.port.trim().toIntOrNull()
        val remotePort = f.remoteWebPort.trim().takeIf { it.isNotEmpty() }?.toIntOrNull()
        when {
            host.isEmpty() -> return _ssh.update { it.copy(error = UiText.res(R.string.ssh_err_need_host)) }
            port == null || port !in 1..65535 -> return _ssh.update { it.copy(error = UiText.res(R.string.ssh_err_bad_port)) }
            f.remoteWebPort.isNotBlank() && (remotePort == null || remotePort !in 1..65535) ->
                return _ssh.update { it.copy(error = UiText.res(R.string.ssh_err_bad_port)) }
            f.username.isBlank() -> return _ssh.update { it.copy(error = UiText.res(R.string.ssh_err_need_user)) }
            f.useKey && f.keyId == null -> return _ssh.update { it.copy(error = UiText.res(R.string.ssh_err_need_key)) }
            !f.useKey && f.password.isEmpty() -> return _ssh.update { it.copy(error = UiText.res(R.string.ssh_err_need_password)) }
        }
        val id = existingId ?: UUID.randomUUID().toString()
        val transport = Transport.Ssh(
            host = host,
            port = port!!,
            username = f.username.trim(),
            authKind = if (f.useKey) Transport.Ssh.AUTH_KEY else Transport.Ssh.AUTH_PASSWORD,
            keyId = if (f.useKey) f.keyId else null,
            remoteWebPort = remotePort,
        )
        val target = SshTarget(
            host = transport.host,
            port = transport.port,
            username = transport.username,
            auth = if (f.useKey) SshAuth.Key(f.keyId!!, null) else SshAuth.Password(f.password),
            remoteWebPort = remotePort,
        )
        _ssh.update { it.copy(busy = true, error = null, hostKeyPrompt = null) }
        viewModelScope.launch {
            try {
                wmux.connections.close(id)
                val deviceName = DeviceNames.sanitize(f.deviceName.trim(), defaultDeviceName())
                val r = wmux.tunnels.pairOverSsh(id, target, deviceName)
                store.upsertSsh(
                    id = id,
                    name = f.name.trim().ifBlank { host },
                    ssh = transport.copy(remoteWebPort = r.remotePort),
                    token = r.token,
                    password = if (f.useKey) null else f.password,
                )
                _ssh.update { it.copy(busy = false, pairedId = id, pairedReadOnly = !r.allowInput) }
            } catch (e: CancellationException) {
                throw e
            } catch (e: HostKeyUnknownException) {
                _ssh.update { it.copy(busy = false, hostKeyPrompt = e) }
            } catch (e: WmuxApiException) {
                val (msg, _) = pairError(e)
                _ssh.update { it.copy(busy = false, error = msg) }
            } catch (e: Exception) {
                _ssh.update { it.copy(busy = false, error = e.toUiText()) }
            }
        }
    }

    fun trustHostKeyAndRetry() {
        val e = _ssh.value.hostKeyPrompt ?: return
        wmux.hostKeys.trust(e.host, e.port, e.keyType, e.fingerprintSha256)
        _ssh.update { it.copy(hostKeyPrompt = null) }
        pairSsh()
    }

    fun dismissHostKey() = _ssh.update { it.copy(hostKeyPrompt = null) }

    /** wmux device names are `[A-Za-z0-9][A-Za-z0-9._-]{0,47}`: `OPPO Pad Mini` → `OPPO-Pad-Mini`. */
    private fun defaultDeviceName(): String = DeviceNames.sanitize(Build.MODEL ?: "", "android")

    /** Contract §2 403/500 bodies → message (+ verbatim operator detail for insecure-transport). */
    private fun pairError(e: WmuxApiException): Pair<UiText, String?> = when {
        e.error == "invalid code" -> {
            val left = e.attemptsLeft
            (if (left != null) UiText.Plural(R.plurals.pair_err_invalid_left, left) else UiText.res(R.string.pair_err_invalid)) to null
        }
        e.error == "expired" -> UiText.res(R.string.pair_err_expired) to null
        e.error == "too many attempts" -> UiText.res(R.string.pair_err_too_many) to null
        e.error == "insecure-transport" -> UiText.res(R.string.pair_err_insecure) to e.detail
        e.error == "cross-site request refused" -> UiText.Raw(e.error!!) to null
        e.status == 500 -> UiText.res(R.string.pair_err_server) to e.detail
        e.status == 404 -> UiText.res(R.string.pair_err_not_wmux) to null
        e.status == 429 -> UiText.res(R.string.pair_err_too_many) to null
        else -> e.toUiText() to e.detail
    }
}
