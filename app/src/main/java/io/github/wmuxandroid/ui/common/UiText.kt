package io.github.wmuxandroid.ui.common

import android.content.Context
import androidx.annotation.PluralsRes
import androidx.annotation.StringRes
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext
import io.github.wmuxandroid.R
import io.github.wmuxandroid.net.ApprovalFailure
import io.github.wmuxandroid.net.WmuxApiException
import io.github.wmuxandroid.ssh.HostKeyMismatchException
import io.github.wmuxandroid.ssh.HostKeyUnknownException
import io.github.wmuxandroid.ssh.SshAuthException
import io.github.wmuxandroid.ssh.SshConnectionException
import io.github.wmuxandroid.ssh.WmuxSshException
import java.io.IOException
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import javax.net.ssl.SSLException

/** Text produced in a ViewModel and resolved against resources in the UI (keeps locale switching right). */
sealed interface UiText {
    data class Res(@StringRes val id: Int, val args: List<Any> = emptyList()) : UiText
    data class Raw(val text: String) : UiText
    /** Quantity string; [count] picks the plural form and is also the first format argument. */
    data class Plural(@PluralsRes val id: Int, val count: Int) : UiText

    fun resolve(ctx: Context): String = when (this) {
        is Raw -> text
        is Res -> ctx.getString(id, *args.map { if (it is UiText) it.resolve(ctx) else it }.toTypedArray())
        is Plural -> ctx.resources.getQuantityString(id, count, count)
    }

    companion object {
        fun res(@StringRes id: Int, vararg args: Any): UiText = Res(id, args.toList())
    }
}

@Composable
fun UiText.asString(): String = resolve(LocalContext.current)

/** A refused approval write, localized when the failure has a string resource. */
fun ApprovalFailure.toUiText(): UiText = res?.let { UiText.Res(it, args) } ?: UiText.Raw(message)

/** Network / HTTP / SSH failure → something a person can act on. */
fun Throwable.toUiText(): UiText = when (this) {
    is HostKeyMismatchException -> UiText.res(R.string.ssh_err_host_key_mismatch)
    is HostKeyUnknownException -> UiText.res(R.string.ssh_err_host_key_unknown)
    is SshAuthException -> UiText.res(R.string.ssh_err_auth)
    is SshConnectionException -> UiText.res(R.string.ssh_err_connect, message ?: "")
    is WmuxSshException -> when (kind) {
        WmuxSshException.Kind.WMUX_NOT_FOUND -> UiText.res(R.string.ssh_err_wmux_not_found)
        WmuxSshException.Kind.WEB_NOT_RUNNING -> UiText.res(R.string.ssh_err_web_not_running)
        WmuxSshException.Kind.PAIR_BUSY -> UiText.res(R.string.ssh_err_pair_busy)
        WmuxSshException.Kind.PAIR_UNSUPPORTED -> UiText.res(R.string.ssh_err_pair_unsupported)
        // The daemon's own operator-facing explanation, verbatim (contract §2 insecure-transport).
        WmuxSshException.Kind.INSECURE_TRANSPORT ->
            message?.takeIf { it.isNotBlank() }?.let { UiText.Raw(it) } ?: UiText.res(R.string.ssh_err_insecure)
        WmuxSshException.Kind.COMMAND_FAILED -> UiText.res(R.string.ssh_err_command_failed, message ?: "")
        WmuxSshException.Kind.FORWARDING_REFUSED -> UiText.res(R.string.ssh_err_forwarding_refused)
    }
    is WmuxApiException -> when {
        status == 401 -> UiText.res(
            if (reason == "revoked") R.string.err_revoked else R.string.err_unknown_device,
        )
        status == 403 && (error?.startsWith("read-only") == true) -> UiText.res(R.string.err_read_only)
        detail != null -> UiText.Raw(detail!!)
        else -> UiText.res(R.string.err_http, status, error ?: message ?: "")
    }
    is UnknownHostException -> UiText.res(R.string.err_unknown_host)
    is SocketTimeoutException -> UiText.res(R.string.err_timeout)
    is ConnectException -> UiText.res(R.string.err_connect)
    is SSLException -> UiText.res(R.string.err_tls, message ?: "")
    is IOException -> UiText.res(R.string.err_network, message ?: javaClass.simpleName)
    else -> UiText.Raw(message ?: javaClass.simpleName)
}
