package io.github.wmuxandroid.data

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import io.github.wmuxandroid.net.ServerEndpoint
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json
import java.util.UUID

/** How the app reaches a computer's wmux web server. */
@Serializable
sealed interface Transport {
    /** Straight to [Computer.baseUrl] (Tailscale serve https://….ts.net, or http://100.x:7681). */
    @Serializable
    @SerialName("direct")
    data object Direct : Transport

    /**
     * SSH to [host] and forward a local port to the daemon's loopback web port; the base URL is
     * whatever the tunnel manager hands back for this process. A password (if [authKind] is
     * `password`) is stored encrypted next to the device token.
     */
    @Serializable
    @SerialName("ssh")
    data class Ssh(
        val host: String,
        val port: Int = 22,
        val username: String,
        /** [AUTH_PASSWORD] or [AUTH_KEY]. */
        val authKind: String,
        val keyId: String? = null,
        val remoteWebPort: Int? = null,
    ) : Transport {
        companion object {
            const val AUTH_PASSWORD = "password"
            const val AUTH_KEY = "key"
        }
    }
}

/** One paired wmux computer. The device token is kept separately, encrypted. */
@Serializable
data class Computer(
    val id: String,
    val name: String,
    /** Direct: the base URL. SSH: a display label (`ssh://user@host:port`); the live URL comes from the tunnel. */
    val baseUrl: String,
    val addedAt: Long = System.currentTimeMillis(),
    /** Last selected pane on this computer (restored on reopen). */
    val lastSessionId: String? = null,
    val transport: Transport = Transport.Direct,
) {
    val ssh: Transport.Ssh? get() = transport as? Transport.Ssh
}

/**
 * The list of computers (plain prefs, JSON) and their device tokens (EncryptedSharedPreferences,
 * AES-256 under an Android Keystore master key). A token never leaves this store except to build
 * a [ServerEndpoint].
 */
class ComputerStore(context: Context) {
    private val app = context.applicationContext
    private val prefs: SharedPreferences = app.getSharedPreferences("computers", Context.MODE_PRIVATE)
    private val secrets: SharedPreferences = openSecrets(app)
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }
    private val listSer = ListSerializer(Computer.serializer())
    private val aliasSer = MapSerializer(String.serializer(), String.serializer())

    private val _computers = MutableStateFlow(load())
    val computers: StateFlow<List<Computer>> = _computers.asStateFlow()

    fun get(id: String): Computer? = _computers.value.firstOrNull { it.id == id }

    /** The computer opened most recently (reopened on launch). */
    var lastOpenedId: String?
        get() = prefs.getString(KEY_LAST, null)?.takeIf { get(it) != null }
        set(value) { prefs.edit().putString(KEY_LAST, value).apply() }

    fun hasToken(id: String): Boolean = token(id) != null

    /** Terminal font size the user last chose (pinch / A± buttons), shared by all panes. */
    var terminalFontSp: Float
        get() = prefs.getFloat(KEY_FONT, 0f)
        set(value) { prefs.edit().putFloat(KEY_FONT, value).apply() }

    /** Local Fleet order for a computer (see [PaneOrder]); keyed by computer id. */
    fun paneOrder(id: String): PaneOrder =
        decode(orderKey(id)) { json.decodeFromString(PaneOrder.serializer(), it) } ?: PaneOrder()

    fun setPaneOrder(id: String, order: PaneOrder) {
        prefs.edit().putString(orderKey(id), json.encodeToString(PaneOrder.serializer(), order)).apply()
    }

    /** Local pane names (session id → alias) for a computer, shown instead of the daemon's name. */
    fun paneAliases(id: String): Map<String, String> =
        decode(aliasKey(id)) { json.decodeFromString(aliasSer, it) } ?: emptyMap()

    fun setPaneAliases(id: String, aliases: Map<String, String>) {
        prefs.edit().apply {
            if (aliases.isEmpty()) remove(aliasKey(id)) else putString(aliasKey(id), json.encodeToString(aliasSer, aliases))
        }.apply()
    }

    private fun <T> decode(key: String, f: (String) -> T): T? = try {
        prefs.getString(key, null)?.let(f)
    } catch (e: Exception) {
        Log.w(TAG, "$key unreadable; ignoring", e)
        null
    }

    fun token(id: String): String? = secrets.getString(tokenKey(id), null)

    /** Direct computers only; SSH computers resolve through [ConnectionRepository]. */
    fun endpoint(id: String): ServerEndpoint? = get(id)?.let { ServerEndpoint(it.baseUrl, token(it.id)) }

    fun sshPassword(id: String): String? = secrets.getString(sshPwKey(id), null)

    /** Add (or re-pair, same [id]) a computer reached over SSH. */
    @Synchronized
    fun upsertSsh(id: String, name: String, ssh: Transport.Ssh, token: String, password: String?) {
        val label = "ssh://${ssh.username}@${ssh.host}" + if (ssh.port != 22) ":${ssh.port}" else ""
        val list = _computers.value.toMutableList()
        val idx = list.indexOfFirst { it.id == id }
        if (idx >= 0) {
            list[idx] = list[idx].copy(name = name.ifBlank { list[idx].name }, baseUrl = label, transport = ssh)
        } else {
            list += Computer(id = id, name = name.ifBlank { ssh.host }, baseUrl = label, transport = ssh)
        }
        secrets.edit().apply {
            putString(tokenKey(id), token)
            if (password != null && ssh.authKind == Transport.Ssh.AUTH_PASSWORD) putString(sshPwKey(id), password)
            else remove(sshPwKey(id))
        }.apply()
        save(list)
    }

    /** Add a computer, or replace the token of one with the same base URL (re-pair). Returns its id. */
    @Synchronized
    fun upsert(name: String, baseUrl: String, token: String, existingId: String? = null): String {
        val list = _computers.value.toMutableList()
        val idx = list.indexOfFirst { it.id == existingId }
            .takeIf { it >= 0 } ?: list.indexOfFirst { it.baseUrl.equals(baseUrl, ignoreCase = true) }
        val id: String
        if (idx >= 0) {
            id = list[idx].id
            list[idx] = list[idx].copy(name = name.ifBlank { list[idx].name }, baseUrl = baseUrl, transport = Transport.Direct)
        } else {
            id = UUID.randomUUID().toString()
            list += Computer(id = id, name = name.ifBlank { defaultName(baseUrl) }, baseUrl = baseUrl)
        }
        secrets.edit().putString(tokenKey(id), token).apply()
        save(list)
        return id
    }

    @Synchronized
    fun rename(id: String, name: String) = update(id) { it.copy(name = name.trim().ifBlank { it.name }) }

    @Synchronized
    fun setLastSession(id: String, sessionId: String?) {
        if (get(id)?.lastSessionId != sessionId) update(id) { it.copy(lastSessionId = sessionId) }
    }

    @Synchronized
    fun forgetToken(id: String) {
        secrets.edit().remove(tokenKey(id)).apply()
        _computers.value = _computers.value.toList() // nudge observers
    }

    @Synchronized
    fun remove(id: String) {
        secrets.edit().remove(tokenKey(id)).remove(sshPwKey(id)).apply()
        prefs.edit().remove(orderKey(id)).remove(aliasKey(id)).apply()
        save(_computers.value.filterNot { it.id == id })
    }

    private fun update(id: String, f: (Computer) -> Computer) {
        save(_computers.value.map { if (it.id == id) f(it) else it })
    }

    private fun save(list: List<Computer>) {
        prefs.edit().putString(KEY_LIST, json.encodeToString(listSer, list)).apply()
        _computers.value = list
    }

    private fun load(): List<Computer> = try {
        prefs.getString(KEY_LIST, null)?.let { json.decodeFromString(listSer, it) } ?: emptyList()
    } catch (e: Exception) {
        Log.w(TAG, "computer list unreadable; starting empty", e)
        emptyList()
    }

    companion object {
        private const val TAG = "ComputerStore"
        private const val KEY_LIST = "list"
        private const val KEY_LAST = "lastOpened"
        private const val KEY_FONT = "terminalFontSp"
        private const val SECRETS_FILE = "computer_tokens"
        private fun tokenKey(id: String) = "token:$id"
        private fun sshPwKey(id: String) = "sshpw:$id"
        private fun orderKey(id: String) = "paneOrder:$id"
        private fun aliasKey(id: String) = "paneAlias:$id"

        fun defaultName(baseUrl: String): String =
            baseUrl.substringAfter("://").substringBefore('/').substringBefore(':')
                .substringBefore('.').ifBlank { baseUrl }

        private fun openSecrets(ctx: Context): SharedPreferences {
            fun open(): SharedPreferences {
                val key = MasterKey.Builder(ctx).setKeyScheme(MasterKey.KeyScheme.AES256_GCM).build()
                return EncryptedSharedPreferences.create(
                    ctx, SECRETS_FILE, key,
                    EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
                    EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
                )
            }
            return try {
                open()
            } catch (e: Exception) {
                // A keystore reset (e.g. restored backup on a new device) makes the file undecryptable.
                // Tokens are re-obtainable by pairing again, so start over rather than crash.
                Log.w(TAG, "encrypted prefs unreadable; resetting", e)
                ctx.deleteSharedPreferences(SECRETS_FILE)
                open()
            }
        }
    }
}
