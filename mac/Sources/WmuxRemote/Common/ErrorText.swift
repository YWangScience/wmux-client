import Foundation
import WmuxCore

/// Network / HTTP / SSH failures → something a person can act on (port of Android `toUiText`).
enum ErrorText {
    enum Kind {
        /// SSH first contact: ask the user to confirm the host key.
        case hostKeyUnknown(fingerprint: String)
        /// Retrying will not help (host key changed, login refused, …).
        case fatal
        /// Transient: retry with backoff.
        case retry
    }

    static func classify(_ error: Error) -> Kind {
        if let e = error as? SSHError {
            switch e {
            case let .hostKeyUnknown(fp): return .hostKeyUnknown(fingerprint: fp)
            case .hostKeyChanged, .authFailed, .invalidInput: return .fatal
            default: return .retry
            }
        }
        return .retry
    }

    static func describe(_ error: Error) -> String {
        if let e = error as? WmuxAPIError { return describeAPI(e) }
        if let e = error as? SSHError { return describeSSH(e) }
        if let e = error as? WmuxClientError {
            switch e {
            case .invalidAddress: return L10n.t("pair_err_bad_url")
            default: return e.localizedDescription
            }
        }
        if let e = error as? URLError {
            switch e.code {
            case .cannotFindHost, .dnsLookupFailed: return L10n.t("err_unknown_host")
            case .timedOut: return L10n.t("err_timeout")
            case .cannotConnectToHost, .networkConnectionLost: return L10n.t("err_connect")
            case .notConnectedToInternet: return L10n.t("err_offline")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected,
                 .clientCertificateRequired:
                return L10n.t("err_tls", e.localizedDescription)
            default: return L10n.t("err_network", e.localizedDescription)
            }
        }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain || ns.domain == NSURLErrorDomain {
            return L10n.t("err_network", ns.localizedDescription)
        }
        return error.localizedDescription
    }

    static func describeAPI(_ e: WmuxAPIError) -> String {
        if e.status == 401 { return L10n.t(e.reason == "revoked" ? "err_revoked" : "err_unknown_device") }
        if e.isReadOnly { return L10n.t("err_read_only") }
        if let d = e.detail, !d.isEmpty { return d }
        return L10n.t("err_http", e.status, e.error ?? e.body.map { String($0.prefix(160)) } ?? "")
    }

    /// `SSHError.errorDescription` is already localized (WmuxCore uses the same L10n table).
    static func describeSSH(_ e: SSHError) -> String { e.errorDescription ?? "" }

    /// Contract §2 pairing refusals.
    static func pairError(_ error: Error) -> (String, String?) {
        guard let e = error as? WmuxAPIError else { return (describe(error), nil) }
        switch e.error {
        case "invalid code":
            if let left = e.attemptsLeft { return (L10n.t("pair_err_invalid_left", left), nil) }
            return (L10n.t("pair_err_invalid"), nil)
        case "expired": return (L10n.t("pair_err_expired"), nil)
        case "too many attempts": return (L10n.t("pair_err_too_many"), nil)
        case "insecure-transport": return (L10n.t("pair_err_insecure"), e.detail)
        case "cross-site request refused": return (e.error ?? "", nil)
        default:
            if e.status == 500 { return (L10n.t("pair_err_server"), e.detail) }
            if e.status == 404 { return (L10n.t("pair_err_not_wmux"), nil) }
            if e.status == 429 { return (L10n.t("pair_err_too_many"), nil) }
            return (describeAPI(e), e.detail)
        }
    }
}
