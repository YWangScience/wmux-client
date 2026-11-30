import Foundation

/// The phone contract this client speaks (daemon `PHONE_PROTOCOL_VERSION`). Compare against
/// `ServerConfig.minProtocolVersion`: when ours is lower, show "update the app" and stop.
public let clientProtocolVersion = 1

/// Header carrying the client capability tokens (contract §6).
public let clientCapsHeader = "X-Wmux-Client-Caps"

/// Capability tokens this client understands (contract §6 / Decision forms v2).
public enum ClientCaps {
    public static let terminalPromptAnswer = "terminal-prompt-answer"
    public static let terminalPromptDecline = "terminal-prompt-decline"
    public static let decisionV2 = "decision-v2"
    /// What `WmuxClient` sends by default: it can render and answer every approval shape.
    public static let `default`: [String] = [terminalPromptAnswer, terminalPromptDecline, decisionV2]
}

/// Shared HTTP plumbing.
public enum WmuxHTTP {
    /// Default session. The request (idle) timeout must outlast the SSE `: ping` comment the daemon
    /// writes every 25 s; 90 s tolerates two lost pings before a stream is declared dead and reopened.
    public static let shared: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 90
        cfg.timeoutIntervalForResource = 7 * 24 * 3600
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.waitsForConnectivity = false
        cfg.httpMaximumConnectionsPerHost = 16
        return URLSession(configuration: cfg)
    }()
}

/// Normalise what a user typed or a QR code carried into a base URL string: trim, add `https://`
/// when there is no scheme, drop userinfo / path / query / fragment, lowercase scheme and host.
/// Returns e.g. `https://mac.tail1234.ts.net` or `http://10.0.0.2:7681`.
/// - Throws: `WmuxClientError.invalidAddress` when empty, not http(s), or no host.
public func normalizeBaseURLString(_ input: String) throws -> String {
    var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty else { throw WmuxClientError.invalidAddress("empty server address") }
    let scheme: String
    if let r = s.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) {
        scheme = String(s[r].dropLast(3)).lowercased()
        s = String(s[r.upperBound...])
    } else {
        scheme = "https"
    }
    guard scheme == "http" || scheme == "https" else {
        throw WmuxClientError.invalidAddress("unsupported scheme: \(scheme)")
    }
    var authority = s
    if let end = s.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
        authority = String(s[..<end])
    }
    if let at = authority.lastIndex(of: "@") {
        authority = String(authority[authority.index(after: at)...])
    }
    guard !authority.isEmpty else { throw WmuxClientError.invalidAddress("no host in server address") }
    return "\(scheme)://\(authority.lowercased())"
}

/// `normalizeBaseURLString` as a URL; nil when the input is unusable.
public func normalizeBaseURL(_ raw: String) -> URL? {
    guard let s = try? normalizeBaseURLString(raw), let u = URL(string: s), u.host != nil else { return nil }
    return u
}

/// Client-side failures that are not daemon refusals (those are `WmuxAPIError`).
public enum WmuxClientError: Error, LocalizedError, Equatable, Sendable {
    /// The address cannot be used as a wmux base URL.
    case invalidAddress(String)
    /// A 2xx body that is not what the contract says (proxy page, truncated body, …).
    case unexpectedResponse(String)
    /// The call cannot be made for this record (e.g. a terminal_prompt with no Yes choice).
    case invalidRequest(String)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress(let m): return m
        case .unexpectedResponse(let m): return L10n.t("err_unexpected_response", m)
        case .invalidRequest(let m): return m
        }
    }
}
