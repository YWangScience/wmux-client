import Foundation

/// Store `token` (Keychain) and `remotePort` (as `SSHTarget.remoteWebPort`); the tunnel stays open.
public struct SSHPairResult: Hashable, Sendable {
    /// `http://127.0.0.1:<local>` — the live tunnel URL.
    public var baseURL: URL
    public var token: String
    public var remotePort: Int
    public var allowInput: Bool
}

/// "Add computer over SSH":
///  1. ssh in (host key must already be trusted — otherwise `SSHError.hostKeyUnknown(fingerprint)`;
///     ask the user, `trustHost(target)`, retry).
///  2. `wmux daemon status --json` (gate), then `wmux web pair --name <deviceName> --json`.
///  3. Open the tunnel to `127.0.0.1:<port>` and redeem the code with `GET /api/pair` through it.
///     The daemon mints over the tunnel because it binds loopback; with `--expose` it refuses
///     (`.insecureTransport`).
/// - Parameter deviceName: must satisfy `DeviceNames.isValid` (prefill with `DeviceNames.defaultForThisMac`).
/// - Throws: `SSHError`, or `WmuxAPIError` when the daemon refused the code (`expired`, …).
public func pairOverSSH(_ target: SSHTarget, deviceName: String, tunnels: SSHTunnelManager = .shared,
                        computerId: String, session: URLSession = WmuxHTTP.shared) async throws -> SSHPairResult {
    guard DeviceNames.isValid(deviceName) else {
        throw SSHError.invalidInput(L10n.t("ssh_err_bad_device_name"))
    }
    guard target.isValid else { throw SSHError.invalidInput(L10n.t("ssh_err_bad_host", target.host)) }
    let remote = RemoteWmux(exec: SystemSSH(target: target, tools: tunnels.tools))
    let pair = try await remote.pair(try await remote.detectShell(), deviceName: deviceName)
    var t = target
    t.remoteWebPort = pair.port
    do {
        let base = try await tunnels.open(computerId: computerId, target: t, remotePort: pair.port)
        let token: String
        do {
            token = try await WmuxClient(endpoint: ServerEndpoint(baseURL: base, token: nil), session: session).pair(code: pair.code).token
        } catch let e as WmuxAPIError {
            if e.status == 403 && e.error == "insecure-transport" {
                throw SSHError.insecureTransport(e.detail ?? L10n.t("ssh_err_insecure_expose"))
            }
            if e.status == 403 && e.error == "host not allowed" {
                throw SSHError.commandFailed(L10n.t("ssh_err_host_header"))
            }
            throw e
        } catch let e as URLError {
throw SSHError.commandFailed(L10n.t("ssh_err_tunnel_not_http", e.localizedDescription))
        }
        return SSHPairResult(baseURL: base, token: token, remotePort: pair.port, allowInput: pair.allowInput)
    } catch {
        tunnels.close(computerId: computerId)
        throw error
    }
}
